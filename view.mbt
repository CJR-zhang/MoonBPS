///|
pub(all) struct ViewOptions {
  block_bytes : Int32
  max_window_bytes : Int32
  max_actions : Int32
  projection : ComposeOptions
}

///|
pub fn ViewOptions::default() -> ViewOptions {
  {
    block_bytes: default_block_bytes,
    max_window_bytes: 8 * 1024 * 1024,
    max_actions: 100000,
    projection: ComposeOptions::default(),
  }
}

///|
fn ViewOptions::check(self : ViewOptions) -> Unit raise BpsError {
  check_block_size(self.block_bytes)
  self.projection.check()
  guard self.max_window_bytes > 0 &&
    self.max_window_bytes <= memory_target_limit &&
    self.max_actions > 0 else {
    raise Limit("invalid virtual-image window budget")
  }
}

///|
pub(all) struct ByteRange {
  offset : UInt64
  length : Int32
}

///|
/// Random access to the reconstructed bytes with a stable, CRC-checked source.
pub struct VirtualImage {
  priv index : PatchIndex
  priv source : Source
  priv options : ViewOptions
}

///|
pub fn open_view(
  patch : Patch,
  source : Source,
  options~ : ViewOptions = ViewOptions::default(),
) -> VirtualImage raise BpsError {
  options.check()
  check_base(patch.info, source, options.block_bytes)
  { index: PatchIndex::new(patch), source, options, }
}

///|
pub fn VirtualImage::info(self : VirtualImage) -> PatchInfo {
  self.index.patch.info()
}

///|
fn VirtualImage::check_range(
  self : VirtualImage,
  range : ByteRange,
) -> Unit raise BpsError {
  guard range.length >= 0 && range.length <= self.options.max_window_bytes else {
    raise Limit("virtual-image range exceeds the window budget")
  }
  let size = self.info().target_size
  guard range.offset <= size && range.length.to_uint64() <= size - range.offset else {
    raise Incompatible("virtual-image range exceeds the target image")
  }
}

///|
fn Action::projected(self : Action, position : UInt64) -> ReplayCommand {
  let backing = match self {
    SourceRead(_) => FromSource(position)
    TargetRead(literal) => FromLiteral(literal)
    SourceCopy(at, _) => FromSource(at)
    TargetCopy(at, _) => FromHistory(at)
  }
  { backing, length: action_length(self), }
}

///|
fn VirtualImage::project(
  self : VirtualImage,
  range : ByteRange,
) -> Bytes raise BpsError {
  if range.length == 0 {
    return b""
  }
  let rewrite = Rewrite::new(
    self.index,
    self.options.projection,
    self.options.max_actions,
  )
  rewrite.map(range.offset, range.length.to_uint64())
  let result = @buffer.Buffer::Buffer(size_hint=range.length)
  let mut position = 0UL
  let mut step = 0
  ignore(
    replay_body(
      self.source,
      buffer_target(result),
      self.options.block_bytes,
      () => {
        if rewrite.actions.get(step) is Some(action) {
          let command = action.projected(position)
          position += command.length
          step += 1
          Some(command)
        } else {
          None
        }
      },
      (_, _) => {
        raise Io("virtual-image projection contains an unresolved patch range")
      },
    ),
  )
  result.to_bytes()
}

///|
/// Read only the selected target bytes. Use verify_target for the full CRC.
pub fn VirtualImage::read(
  self : VirtualImage,
  range : ByteRange,
) -> Bytes raise BpsError {
  self.check_range(range)
  self.project(range)
}

///|
priv struct PendingRange {
  original : Int32
  start : UInt64
  end : UInt64
}

///|
pub let max_view_ranges : Int32 = 16384

///|
/// Validate the batch, coalesce intersecting ranges, then restore caller order.
/// The sum of all request lengths shares the configured window budget.
pub fn VirtualImage::read_many(
  self : VirtualImage,
  ranges : ArrayView[ByteRange],
) -> Array[Bytes] raise BpsError {
  guard ranges.length() <= max_view_ranges else {
    raise Limit("virtual-image range count exceeded")
  }
  let pending = []
  let mut budget = self.options.max_window_bytes
  for i, range in ranges {
    self.check_range(range)
    guard range.length <= budget else {
      raise Limit("virtual-image batch exceeds the window budget")
    }
    budget -= range.length
    if range.length > 0 {
      pending.push({
        original: i,
        start: range.offset,
        end: range.offset + range.length.to_uint64(),
      })
    }
  }
  pending.sort_by_key(range => range.start)
  let result = Array::make(ranges.length(), b"")
  let mut first = 0
  while first < pending.length() {
    let start = pending[first].start
    let mut end = pending[first].end
    let mut after = first + 1
    while after < pending.length() && pending[after].start <= end {
      if pending[after].end > end {
        end = pending[after].end
      }
      after += 1
    }
    let data = self.project({ offset: start, length: (end - start).to_int(), })
    for i in first..<after {
      let request = pending[i]
      result[request.original] = data[(request.start - start).to_int():(request.end -
      start).to_int()].to_owned()
    }
    first = after
  }
  result
}

///|
/// Verify the full advertised target CRC using bounded windows and no target
/// file. The default window is capped by the view configuration.
/// Sequential apply is preferable when persisting the complete result.
pub fn VirtualImage::verify_target(
  self : VirtualImage,
  window_bytes? : Int32,
) -> Unit raise BpsError {
  let window_bytes = window_bytes.unwrap_or(
    block_length(self.options.max_window_bytes.to_uint64(), default_block_bytes),
  )
  guard window_bytes > 0 && window_bytes <= self.options.max_window_bytes else {
    raise Limit("verification window exceeds the virtual-image budget")
  }
  let info = self.info()
  let mut digest = Crc32::new()
  for offset = 0UL; offset < info.target_size; {
    let length = block_length(info.target_size - offset, window_bytes)
    let bytes = self.project({ offset, length, })
    digest = digest.update(bytes[:])
    continue offset + length.to_uint64()
  }
  check_target_crc(info.target_crc, digest.value())
}
