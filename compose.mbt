///|
pub(all) struct ComposeOptions {
  max_steps : Int32
  max_pending : Int32
}

///|
pub fn ComposeOptions::default() -> ComposeOptions {
  { max_steps: 4000000, max_pending: 16384, }
}

///|
fn ComposeOptions::check(self : ComposeOptions) -> Unit raise BpsError {
  guard self.max_steps > 0 &&
    self.max_pending > 0 &&
    self.max_pending <= 1000000 else {
    raise Limit("invalid patch composition work budget")
  }
}

///|
pub fn PatchInfo::source_signature(self : PatchInfo) -> ImageSignature {
  { size: self.source_size, crc: self.source_crc, }
}

///|
pub fn PatchInfo::target_signature(self : PatchInfo) -> ImageSignature {
  { size: self.target_size, crc: self.target_crc, }
}

///|
priv enum MappingJob {
  MapRange(UInt64, UInt64)
  RepeatResult(UInt64, UInt64)
}

///|
priv struct Rewrite {
  upstream : PatchIndex
  options : ComposeOptions
  maximum_actions : Int32
  actions : Array[Action]
  pending : Array[MappingJob]
  mut position : UInt64
  mut steps : Int32
}

///|
fn Rewrite::new(
  upstream : PatchIndex,
  options : ComposeOptions,
  maximum_actions : Int32,
) -> Rewrite {
  {
    upstream,
    options,
    maximum_actions,
    actions: [],
    pending: [],
    position: 0UL,
    steps: 0,
  }
}

///|
fn Rewrite::step(self : Rewrite) -> Unit raise BpsError {
  guard self.steps < self.options.max_steps else {
    raise Limit("patch composition step budget exceeded")
  }
  self.steps += 1
}

///|
fn Rewrite::schedule(self : Rewrite, job : MappingJob) -> Unit raise BpsError {
  guard self.pending.length() < self.options.max_pending else {
    raise Limit("patch composition pending-range budget exceeded")
  }
  self.pending.push(job)
}

///|
fn Rewrite::emit(self : Rewrite, action : Action) -> Unit raise BpsError {
  guard self.actions.length() < self.maximum_actions else {
    raise Limit("patch composition action budget exceeded")
  }
  self.actions.push(action)
  self.position += action_length(action)
}

///|
fn Rewrite::source(
  self : Rewrite,
  at : UInt64,
  length : UInt64,
) -> Unit raise BpsError {
  if at == self.position {
    self.emit(SourceRead(length))
  } else {
    self.emit(SourceCopy(at, length))
  }
}

///|
fn Rewrite::expand(
  self : Rewrite,
  segment : Segment,
  at : UInt64,
  count : UInt64,
) -> Unit raise BpsError {
  let distance = segment.start - segment.action.offset
  let phase = (at - segment.start) % distance
  let seed = shorter(count, distance)
  let before_wrap = shorter(seed, distance - phase)
  // A complete period in the new target can seed the rest of this range.
  if seed < count {
    self.schedule(RepeatResult(self.position, count - seed))
  }
  if before_wrap < seed {
    self.schedule(MapRange(segment.action.offset, seed - before_wrap))
  }
  self.schedule(MapRange(segment.action.offset + phase, before_wrap))
}

///|
fn Rewrite::map(
  self : Rewrite,
  at : UInt64,
  length : UInt64,
) -> Unit raise BpsError {
  self.schedule(MapRange(at, length))
  while self.pending.pop() is Some(job) {
    self.step()
    match job {
      RepeatResult(position, count) => self.emit(TargetCopy(position, count))
      MapRange(start, remaining) => {
        let segment = self.upstream.find(start)
        let count = shorter(remaining, segment.end - start)
        if count < remaining {
          self.schedule(MapRange(start + count, remaining - count))
        }
        let offset = segment.action.offset + (start - segment.start)
        match segment.action.opcode {
          ReadSource | CopySource => self.source(offset, count)
          ReadLiteral => {
            let bytes = self.upstream.patch.bytes
            self.emit(
              TargetRead(
                bytes[offset.to_int():offset.to_int() + count.to_int()],
              ),
            )
          }
          CopyTarget => self.expand(segment, start, count)
        }
      }
    }
  }
}

///|
fn compose_script(
  upstream : Patch,
  downstream : Patch,
  options : ComposeOptions,
  limits : Limits,
) -> (Array[Action], Int32) raise BpsError {
  limits.check()
  options.check()
  let first = upstream.info()
  let second = downstream.info()
  guard first.target_size == second.source_size &&
    first.target_crc == second.source_crc else {
    raise Incompatible(
      "patches disagree on the size or CRC-32 of their intermediate image",
    )
  }
  guard first.source_size <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard second.target_size <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  guard second.metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  let rewrite = Rewrite::new(PatchIndex::new(upstream), options, limits.actions)
  for action in downstream.actions {
    rewrite.step()
    match action.opcode {
      ReadSource | CopySource => rewrite.map(action.offset, action.length)
      ReadLiteral => rewrite.emit(expose_action(action, downstream.bytes))
      CopyTarget => rewrite.emit(TargetCopy(action.offset, action.length))
    }
  }
  (rewrite.actions, rewrite.steps)
}

///|
fn compose_counted(
  upstream : Patch,
  downstream : Patch,
  options : ComposeOptions,
  limits : Limits,
) -> (Bytes, Int32) raise BpsError {
  let (script, steps) = compose_script(upstream, downstream, options, limits)
  let encoded = encode(
    upstream.info.source_signature(),
    downstream.info.target_signature(),
    script[:],
    metadata=downstream.info.metadata,
    limits~,
  )
  (encoded, steps)
}

///|
/// Compose A→B and B→C into A→C using patch ranges and published fingerprints.
/// The downstream metadata describes the final image and is retained.
pub fn compose(
  upstream : Patch,
  downstream : Patch,
  options~ : ComposeOptions = ComposeOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let (encoded, _) = compose_counted(upstream, downstream, options, limits)
  encoded
}

///|
/// Compose and emit a standard patch without buffering its serialized bytes.
pub fn compose_to(
  upstream : Patch,
  downstream : Patch,
  append : (BytesView) -> Result[Unit, String],
  options~ : ComposeOptions = ComposeOptions::default(),
  limits~ : Limits = Limits::default(),
  block_bytes~ : Int32 = default_block_bytes,
) -> Int32 raise BpsError {
  let (script, _) = compose_script(upstream, downstream, options, limits)
  encode_to(
    upstream.info.source_signature(),
    downstream.info.target_signature(),
    script[:],
    append,
    metadata=downstream.info.metadata,
    limits~,
    block_bytes~,
  )
}

///|
fn compose_chain_prefix(
  patch_count : Int32,
  read_patch : (Int32) -> Patch raise BpsError,
  options : ComposeOptions,
  limits : Limits,
) -> (Patch, Patch, ComposeOptions) raise BpsError {
  limits.check()
  options.check()
  guard patch_count >= 2 else {
    raise Incompatible("patch composition requires at least two patches")
  }
  guard patch_count - 1 <= options.max_steps else {
    raise Limit("patch composition step budget exceeded")
  }
  let mut upstream = read_patch(0)
  let mut remaining = options.max_steps
  for index in 1..<(patch_count - 1) {
    guard remaining > 0 else {
      raise Limit("patch composition step budget exceeded")
    }
    let downstream = read_patch(index)
    let (encoded, steps) = compose_counted(
      upstream,
      downstream,
      { ..options, max_steps: remaining, },
      limits,
    )
    remaining -= if steps == 0 { 1 } else { steps }
    upstream = parse(encoded, limits~)
  }
  guard remaining > 0 else {
    raise Limit("patch composition step budget exceeded")
  }
  (upstream, read_patch(patch_count - 1), { ..options, max_steps: remaining, })
}

///|
/// Compose an ordered chain of at least two patches and retain the last metadata.
/// Generated intermediate patches share the limits and chain-wide step budget.
pub fn compose_chain(
  patches : ArrayView[Patch],
  options~ : ComposeOptions = ComposeOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let (upstream, downstream, options) = compose_chain_prefix(
    patches.length(),
    index => patches[index],
    options,
    limits,
  )
  compose(upstream, downstream, options~, limits~)
}

///|
/// Read patches successively by zero-based index and stream the final patch.
/// The callback supplies validated patches. Adjacent sizes and CRC fields are
/// checked as the chain is folded. All folds are checked before the first
/// append. Apply the result against the actual source to verify its output CRC.
pub fn compose_chain_to(
  patch_count : Int32,
  read_patch : (Int32) -> Patch raise BpsError,
  append : (BytesView) -> Result[Unit, String],
  options~ : ComposeOptions = ComposeOptions::default(),
  limits~ : Limits = Limits::default(),
  block_bytes~ : Int32 = default_block_bytes,
) -> Int32 raise BpsError {
  check_block_size(block_bytes)
  let (upstream, downstream, options) = compose_chain_prefix(
    patch_count, read_patch, options, limits,
  )
  compose_to(upstream, downstream, append, options~, limits~, block_bytes~)
}
