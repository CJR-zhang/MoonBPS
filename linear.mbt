///|
pub(all) struct LinearOptions {
  block_bytes : Int32
  minimum_match : Int32
}

///|
pub fn LinearOptions::default() -> LinearOptions {
  { block_bytes: default_block_bytes, minimum_match: 8, }
}

///|
priv enum Run {
  Match(UInt64)
  NewBytes(UInt64, UInt64)
}

///|
priv struct LinearScan {
  runs : Array[Run]
  max_runs : Int32
  min_match : UInt64
  mut literal : UInt64
  mut streak : UInt64?
  mut abandoned : Bool
}

///|
fn LinearScan::new(max_runs : Int32, min_match : Int32) -> LinearScan {
  {
    runs: [],
    max_runs,
    min_match: min_match.to_uint64(),
    literal: 0UL,
    streak: None,
    abandoned: false,
  }
}

///|
fn LinearScan::keep(self : LinearScan, run : Run) -> Unit {
  if self.runs.length() >= self.max_runs {
    self.abandoned = true
    self.runs.clear()
  } else if !self.abandoned {
    self.runs.push(run)
  }
}

///|
fn LinearScan::flush_match(self : LinearScan, end : UInt64) -> Unit {
  if self.streak is Some(start) {
    let width = end - start
    if width >= self.min_match {
      if start > self.literal {
        self.keep(NewBytes(self.literal, start - self.literal))
      }
      self.keep(Match(width))
      self.literal = end
    }
    self.streak = None
  }
}

///|
fn LinearScan::observe(self : LinearScan, at : UInt64, same : Bool) -> Unit {
  if !self.abandoned {
    if same {
      if self.streak is None {
        self.streak = Some(at)
      }
    } else {
      self.flush_match(at)
    }
  }
}

///|
fn LinearScan::finish(self : LinearScan, end : UInt64) -> Unit {
  self.flush_match(end)
  if end > self.literal {
    self.keep(NewBytes(self.literal, end - self.literal))
  }
}

///|
fn scan_inputs(
  source : Source,
  target : Source,
  scan : LinearScan,
  block_bytes : Int32,
) -> (UInt32, UInt32) raise BpsError {
  let mut digest_source = Crc32::new()
  let mut digest_target = Crc32::new()
  for at = 0UL; at < target.size; {
    let width = block_length(target.size - at, block_bytes)
    let after = read_exact(target.read, "target", at, width)
    digest_target = digest_target.update(after[:])
    if at < source.size {
      let comparable = block_length(source.size - at, width)
      let before = read_exact(source.read, "source", at, comparable)
      digest_source = digest_source.update(before[:])
      if !scan.abandoned {
        for i in 0..<comparable {
          scan.observe(at + i.to_uint64(), before[i] == after[i])
        }
      }
      if comparable != width {
        scan.flush_match(at + comparable.to_uint64())
      }
    } else {
      scan.flush_match(at)
    }
    continue at + width.to_uint64()
  }
  for at = shorter(target.size, source.size); at < source.size; {
    let width = block_length(source.size - at, block_bytes)
    let bytes = read_exact(source.read, "source", at, width)
    digest_source = digest_source.update(bytes[:])
    continue at + width.to_uint64()
  }
  scan.finish(target.size)
  (digest_source.value(), digest_target.value())
}

///|
fn linear_size(
  runs : ArrayView[Run],
  overhead : Int32,
  limit : Int32,
) -> Int32? {
  let mut size = overhead
  for run in runs {
    let (length, literal) = match run {
      Match(length) => (length, 0UL)
      NewBytes(_, length) => (length, length)
    }
    let prefix = split_number_size(length - 1UL, 2)
    if prefix > limit - size {
      return None
    }
    size += prefix
    if literal > (limit - size).to_uint64() {
      return None
    }
    size += literal.to_int()
  }
  Some(size)
}

///|
fn choose_runs(
  scan : LinearScan,
  length : UInt64,
  overhead : Int32,
  limit : Int32,
) -> (Array[Run], Int32) raise BpsError {
  let fallback = if length == 0UL { [] } else { [NewBytes(0UL, length)] }
  let chosen = if scan.abandoned { fallback } else { scan.runs }
  let custom = linear_size(chosen[:], overhead, limit)
  let simple = linear_size(fallback[:], overhead, limit)
  match (custom, simple) {
    (Some(bytes), Some(single)) =>
      if bytes <= single {
        (chosen, bytes)
      } else {
        (fallback, single)
      }
    (Some(bytes), None) => (chosen, bytes)
    (None, Some(single)) => (fallback, single)
    (None, None) => raise Limit("patch byte budget exceeded")
  }
}

///|
/// Scan two stable range readers and emit a standard BPS1 patch. Retain offsets
/// of changed regions and reread their literal bytes when writing the script.
pub fn create_linear_to(
  source : Source,
  target : Source,
  append : (BytesView) -> Result[Unit, String],
  metadata~ : BytesView = b""[:],
  options~ : LinearOptions = LinearOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Int32 raise BpsError {
  limits.check()
  check_block_size(options.block_bytes)
  guard options.minimum_match >= 1 else {
    raise Limit("minimum match must be positive")
  }
  guard source.size <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard target.size <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  guard limits.actions > 0 || target.size == 0UL else {
    raise Limit("action budget exceeded")
  }
  guard metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  let overhead = size_add(
    12 +
    patch_header_size(source.size, target.size, metadata.length().to_uint64()),
    metadata.length(),
    limits.patch_bytes,
  )

  let scan = LinearScan::new(limits.actions, options.minimum_match)
  let (source_crc, target_crc) = scan_inputs(
    source,
    target,
    scan,
    options.block_bytes,
  )
  let (runs, size) = choose_runs(
    scan,
    target.size,
    overhead,
    limits.patch_bytes,
  )
  let writer : PatchWriter = {
    append,
    block_bytes: options.block_bytes,
    digest: Crc32::new(),
  }
  ignore(writer.header(source.size, target.size, metadata))
  let scratch = @buffer.Buffer::Buffer(size_hint=10)
  for run in runs {
    scratch.reset()
    match run {
      Match(length) => {
        write_split_number(scratch, length - 1UL, 0UL, 2)
        writer.write(scratch.to_bytes()[:], true)
      }
      NewBytes(offset, length) => {
        write_split_number(scratch, length - 1UL, 1UL, 2)
        writer.write(scratch.to_bytes()[:], true)
        for done = 0UL; done < length; {
          let count = block_length(length - done, options.block_bytes)
          let bytes = read_exact(
            target.read,
            "target literal",
            offset + done,
            count,
          )
          writer.write(bytes[:], true)
          continue done + count.to_uint64()
        }
      }
    }
  }
  writer.footer(source_crc, target_crc)
  size
}
