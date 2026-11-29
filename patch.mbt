///|
/// Copy offsets in this API are absolute. The codec translates wire deltas.
pub(all) enum Action {
  SourceRead(UInt64)
  TargetRead(BytesView)
  SourceCopy(UInt64, UInt64)
  TargetCopy(UInt64, UInt64)
}

///|
pub(all) struct PatchInfo {
  source_size : UInt64
  target_size : UInt64
  metadata : BytesView
  source_crc : UInt32
  target_crc : UInt32
  patch_crc : UInt32
}

///|
pub(all) struct ActionCounts {
  source_read : Int32
  target_read : Int32
  source_copy : Int32
  target_copy : Int32
}

///|
/// Only the parser can construct an executable patch.
pub struct Patch {
  priv info : PatchInfo
  priv actions : Array[Action]
}

///|
pub fn Patch::info(self : Patch) -> PatchInfo {
  self.info
}

///|
pub fn Patch::action_count(self : Patch) -> Int32 {
  self.actions.length()
}

///|
pub fn Patch::action(self : Patch, index : Int32) -> Action? {
  self.actions.get(index)
}

///|
pub fn Patch::counts(self : Patch) -> ActionCounts {
  let mut source_read = 0
  let mut target_read = 0
  let mut source_copy = 0
  let mut target_copy = 0
  for action in self.actions {
    match action {
      SourceRead(_) => source_read += 1
      TargetRead(_) => target_read += 1
      SourceCopy(_, _) => source_copy += 1
      TargetCopy(_, _) => target_copy += 1
    }
  }
  { source_read, target_read, source_copy, target_copy, }
}

///|
fn check_source_range(
  size : UInt64,
  offset : UInt64,
  length : UInt64,
  at : Int32,
) -> Unit raise BpsError {
  guard offset <= size && length <= size - offset else {
    raise Invalid(at, "source action exceeds the declared source size")
  }
}

///|
fn check_target_history(
  position : UInt64,
  offset : UInt64,
  at : Int32,
) -> Unit raise BpsError {
  guard offset < position else {
    raise Invalid(at, "target copy must start in already written output")
  }
}

///|
pub fn parse(
  data : Bytes,
  limits~ : Limits = Limits::default(),
) -> Patch raise BpsError {
  limits.check()
  let size = data.length()
  guard size >= 19 else {
    raise Invalid(0, "patch is shorter than a BPS1 header and footer")
  }
  guard size <= limits.patch_bytes else {
    raise Limit("patch byte budget exceeded")
  }
  guard data[:4] == b"BPS1"[:] else { raise Invalid(0, "expected BPS1 magic") }
  let footer = size - 12
  let expected_crc = read_u32_le(data[:], size - 4)
  let actual_crc = crc32(data[:size - 4])
  guard expected_crc == actual_crc else {
    raise PatchCrc(expected_crc, actual_crc)
  }
  let reader = { data: data[:footer], pos: 4, }
  let source_size = reader.number()
  let target_size = reader.number()
  let metadata_size = reader.number()
  guard source_size <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard target_size <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  guard metadata_size <= limits.metadata_bytes.to_uint64() else {
    raise Limit("metadata byte budget exceeded")
  }
  let metadata = reader.take(metadata_size.to_int())
  let actions : Array[Action] = []
  let mut position = 0UL
  let mut source_cursor = 0UL
  let mut target_cursor = 0UL
  while position < target_size {
    guard actions.length() < limits.actions else {
      raise Limit("action budget exceeded")
    }
    let at = reader.pos
    let tag = reader.number()
    let length = (tag >> 2) + 1UL
    guard length <= target_size - position else {
      raise Invalid(at, "action exceeds the declared target size")
    }
    let action = match tag & 3UL {
      0UL => {
        check_source_range(source_size, position, length, at)
        SourceRead(length)
      }
      1UL => {
        guard length <= (reader.data.length() - reader.pos).to_uint64() else {
          raise Invalid(at, "truncated target literal")
        }
        TargetRead(reader.take(length.to_int()))
      }
      2UL => {
        let offset = decode_offset(source_cursor, reader.number(), at)
        check_source_range(source_size, offset, length, at)
        source_cursor = offset + length
        SourceCopy(offset, length)
      }
      _ => {
        let offset = decode_offset(target_cursor, reader.number(), at)
        check_target_history(position, offset, at)
        target_cursor = offset + length
        TargetCopy(offset, length)
      }
    }
    actions.push(action)
    position += length
  }
  guard reader.pos == footer else {
    raise Invalid(reader.pos, "unexpected bytes after final action")
  }
  {
    info: {
      source_size,
      target_size,
      metadata,
      source_crc: read_u32_le(data[:], footer),
      target_crc: read_u32_le(data[:], footer + 4),
      patch_crc: expected_crc,
    },
    actions,
  }
}

///|
pub fn BpsError::message(self : BpsError) -> String {
  match self {
    Invalid(at, detail) => "invalid BPS1 data at byte \{at}: \{detail}"
    Limit(detail) => "resource limit: \{detail}"
    SourceSize(expected, actual) =>
      "source size mismatch: expected \{expected}, got \{actual}"
    PatchCrc(expected, actual) =>
      "patch CRC-32 mismatch: expected \{expected}, got \{actual}"
    SourceCrc(expected, actual) =>
      "source CRC-32 mismatch: expected \{expected}, got \{actual}"
    TargetCrc(expected, actual) =>
      "target CRC-32 mismatch: expected \{expected}, got \{actual}"
    Io(detail) => "storage error: \{detail}"
  }
}
