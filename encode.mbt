///|
pub(all) struct ImageSignature {
  size : UInt64
  crc : UInt32
}

///|
pub fn signature(bytes : BytesView) -> ImageSignature {
  { size: bytes.length().to_uint64(), crc: crc32(bytes), }
}

///|
fn ensure_space(
  out : @buffer.Buffer,
  capacity : Int32,
  count : Int32,
) -> Unit raise BpsError {
  guard count <= capacity - out.length() else {
    raise Limit("patch byte budget exceeded")
  }
}

///|
fn wire_tag(
  length : UInt64,
  opcode : UInt64,
  at : Int32,
) -> UInt64 raise BpsError {
  guard length != 0UL && length - 1UL <= max_u64 >> 2 else {
    raise Invalid(at, "action length is outside the BPS1 wire range")
  }
  ((length - 1UL) << 2) | opcode
}

///|
fn checked_delta(
  cursor : UInt64,
  offset : UInt64,
  at : Int32,
) -> UInt64 raise BpsError {
  match encode_offset(cursor, offset) {
    Some(code) => code
    None => raise Invalid(at, "relative offset is outside the BPS1 wire range")
  }
}

///|
/// Encode a typed script and caller-supplied image signatures. Check that the
/// script fits the declared sizes before writing each action.
pub fn encode(
  source : ImageSignature,
  target : ImageSignature,
  actions : ArrayView[Action],
  metadata~ : BytesView = b""[:],
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  limits.check()
  guard source.size <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard target.size <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  guard metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  guard actions.length() <= limits.actions else {
    raise Limit("action budget exceeded")
  }
  let metadata_size = metadata.length().to_uint64()
  let capacity = limits.patch_bytes - 12
  let out = @buffer.Buffer::Buffer()
  ensure_space(
    out,
    capacity,
    4 +
    number_size(source.size) +
    number_size(target.size) +
    number_size(metadata_size),
  )
  out.write_bytes(b"BPS1"[:])
  write_number(out, source.size)
  write_number(out, target.size)
  write_number(out, metadata_size)
  ensure_space(out, capacity, metadata.length())
  out.write_bytes(metadata)
  let mut position = 0UL
  let mut source_cursor = 0UL
  let mut target_cursor = 0UL
  for action in actions {
    let at = out.length()
    let length = action_length(action)
    guard length <= target.size - position else {
      raise Invalid(at, "action exceeds the declared target size")
    }
    match action {
      SourceRead(_) => {
        check_source_range(source.size, position, length, at)
        let tag = wire_tag(length, 0UL, at)
        ensure_space(out, capacity, number_size(tag))
        write_number(out, tag)
      }
      TargetRead(literal) => {
        let tag = wire_tag(length, 1UL, at)
        let tag_size = number_size(tag)
        ensure_space(out, capacity, tag_size)
        ensure_space(out, capacity - tag_size, literal.length())
        write_number(out, tag)
        out.write_bytes(literal)
      }
      SourceCopy(offset, _) => {
        check_source_range(source.size, offset, length, at)
        let tag = wire_tag(length, 2UL, at)
        let delta = checked_delta(source_cursor, offset, at)
        ensure_space(out, capacity, number_size(tag) + number_size(delta))
        write_number(out, tag)
        write_number(out, delta)
        source_cursor = offset + length
      }
      TargetCopy(offset, _) => {
        check_target_history(position, offset, at)
        let tag = wire_tag(length, 3UL, at)
        let delta = checked_delta(target_cursor, offset, at)
        ensure_space(out, capacity, number_size(tag) + number_size(delta))
        write_number(out, tag)
        write_number(out, delta)
        target_cursor = offset + length
      }
    }
    position += length
  }
  guard position == target.size else {
    raise Invalid(out.length(), "actions do not fill the declared target size")
  }
  push_u32_le(out, source.crc)
  push_u32_le(out, target.crc)
  push_u32_le(out, crc32(out.to_bytes()[:]))
  out.to_bytes()
}

///|
/// Re-encode a validated script. Equivalent deltas use the canonical form.
pub fn Patch::to_bytes(
  self : Patch,
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let { source_size, target_size, source_crc, target_crc, metadata, .. } = self.info
  encode(
    { size: source_size, crc: source_crc, },
    { size: target_size, crc: target_crc, },
    self.actions.map(action => expose_action(action, self.bytes))[:],
    metadata~,
    limits~,
  )
}
