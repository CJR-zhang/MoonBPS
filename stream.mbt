///|
/// Validated shape, footer, and metadata backed by a stable range reader.
/// The full script and literal payload are never retained.
pub struct PatchStream {
  priv patch : Source
  priv info : PatchInfo
  priv layout : Layout
  priv body_end : Int32
  priv action_counts : ActionCounts
  priv count : Int32
  priv patch_block_bytes : Int32
}

///|
pub fn PatchStream::info(self : PatchStream) -> PatchInfo {
  self.info
}

///|
pub fn PatchStream::byte_size(self : PatchStream) -> Int32 {
  self.patch.size.to_int()
}

///|
pub fn PatchStream::counts(self : PatchStream) -> ActionCounts {
  self.action_counts
}

///|
pub fn PatchStream::action_count(self : PatchStream) -> Int32 {
  self.count
}

///|
fn range_bytes(
  source : Source,
  location : String,
  start : UInt64,
  size : Int32,
  block_bytes : Int32,
) -> Bytes raise BpsError {
  if size <= block_bytes {
    return if size == 0 {
      b""
    } else {
      read_exact(source.read, location, start, size)
    }
  }
  let out = @buffer.Buffer::Buffer(size_hint=size)
  for done = 0; done < size; {
    let length = block_length((size - done).to_uint64(), block_bytes)
    let bytes = read_exact(
      source.read,
      location,
      start + done.to_uint64(),
      length,
    )
    out.write_bytes(bytes[:])
    continue done + length
  }
  out.to_bytes()
}

///|
fn cached_reader(
  source : Source,
  start : Int32,
  end : Int32,
  block_bytes : Int32,
) -> Reader {
  let mut page_start = -1
  let mut page = b""
  {
    limit: end,
    pos: start,
    byte_at: at => {
      if page_start < 0 || at < page_start || at - page_start >= page.length() {
        let available = block_length((end - at).to_uint64(), block_bytes)
        page = read_exact(source.read, "patch", at.to_uint64(), available)
        page_start = at
      }
      page[at - page_start]
    },
  }
}

///|
fn prefix_crc(
  source : Source,
  end : UInt64,
  block_bytes : Int32,
) -> UInt32 raise BpsError {
  let mut digest = Crc32::new()
  for at = 0UL; at < end; {
    let length = block_length(end - at, block_bytes)
    let bytes = read_exact(source.read, "patch", at, length)
    digest = digest.update(bytes[:])
    continue at + length.to_uint64()
  }
  digest.value()
}

///|
/// Validate a bounded patch stream before doing anything with a target store.
pub fn open_patch(
  patch : Source,
  block_bytes~ : Int32 = default_block_bytes,
  limits~ : Limits = Limits::default(),
) -> PatchStream raise BpsError {
  check_block_size(block_bytes)
  let body_end = check_patch_size(patch.size, limits)
  guard range_bytes(patch, "patch", 0UL, 4, block_bytes) == b"BPS1" else {
    raise Invalid(0, "expected BPS1 magic")
  }
  let footer_bytes = range_bytes(
    patch,
    "patch",
    body_end.to_uint64(),
    12,
    block_bytes,
  )
  let footer = verify_footer(
    footer_bytes[:],
    prefix_crc(patch, patch.size - 4UL, block_bytes),
  )
  let reader = cached_reader(patch, 4, body_end, block_bytes)
  let layout = read_layout(reader, limits)
  let metadata = range_bytes(
    patch,
    "patch",
    layout.metadata_at.to_uint64(),
    layout.actions_at - layout.metadata_at,
    block_bytes,
  )
  let decoder = Decoder::new(reader, layout, limits.actions)
  let tally = Tally::new()
  while decoder.next() is Some(action) {
    tally.add(action.opcode)
  }
  {
    patch,
    info: layout.info(metadata[:], footer),
    layout,
    body_end,
    action_counts: tally.freeze(),
    count: decoder.count,
    patch_block_bytes: block_bytes,
  }
}

///|
/// Replay a validated stream. The underlying patch and source must remain
/// stable from validation through replay. The replay block size bounds source
/// and target callbacks. Patch reads also retain the limit used at open time.
pub fn PatchStream::apply_to(
  self : PatchStream,
  source : Source,
  target : TargetStore,
  block_bytes~ : Int32 = default_block_bytes,
) -> Unit raise BpsError {
  check_block_size(block_bytes)
  let patch_block_bytes = if self.patch_block_bytes < block_bytes {
    self.patch_block_bytes
  } else {
    block_bytes
  }
  let reader = cached_reader(
    self.patch,
    self.layout.actions_at,
    self.body_end,
    patch_block_bytes,
  )
  let decoder = Decoder::new(reader, self.layout, self.count)
  run_replay(
    self.info,
    source,
    target,
    block_bytes,
    () => decoder.next().map(action => action.replay()),
    (at, count) => {
      range_bytes(self.patch, "patch literal", at, count, patch_block_bytes)[:]
    },
  )
}
