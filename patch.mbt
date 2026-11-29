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
/// An immutable buffer and the validated ranges that refer into it.
pub struct Patch {
  priv bytes : Bytes
  priv info : PatchInfo
  priv actions : Array[WireAction]
}

///|
pub fn Patch::info(self : Patch) -> PatchInfo {
  self.info
}

///|
pub fn Patch::byte_size(self : Patch) -> Int32 {
  self.bytes.length()
}

///|
pub fn Patch::action_count(self : Patch) -> Int32 {
  self.actions.length()
}

///|
fn expose_action(action : WireAction, bytes : Bytes) -> Action {
  let { opcode, offset, length, } = action
  match opcode {
    ReadSource => SourceRead(length)
    ReadLiteral =>
      TargetRead(bytes[offset.to_int():offset.to_int() + length.to_int()])
    CopySource => SourceCopy(offset, length)
    CopyTarget => TargetCopy(offset, length)
  }
}

///|
pub fn Patch::action(self : Patch, index : Int32) -> Action? {
  self.actions.get(index).map(action => expose_action(action, self.bytes))
}

///|
pub fn Patch::counts(self : Patch) -> ActionCounts {
  let tally = Tally::new()
  for action in self.actions {
    tally.add(action.opcode)
  }
  tally.freeze()
}

///|
pub fn parse(
  data : Bytes,
  limits~ : Limits = Limits::default(),
) -> Patch raise BpsError {
  let size = data.length()
  let end = check_patch_size(size.to_uint64(), limits)
  guard data[:4] == b"BPS1"[:] else { raise Invalid(0, "expected BPS1 magic") }
  let footer = verify_footer(data[end:], crc32(data[:size - 4]))
  let reader : Reader = { limit: end, byte_at: at => data[at], pos: 4, }
  let layout = read_layout(reader, limits)
  let metadata = data[layout.metadata_at:layout.actions_at]
  let decoder = Decoder::new(reader, layout, limits.actions)
  let actions : Array[WireAction] = []
  while decoder.next() is Some(action) {
    actions.push(action)
  }
  { bytes: data, info: layout.info(metadata, footer), actions, }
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
    Incompatible(detail) => "incompatible patches: \{detail}"
    Io(detail) => "storage error: \{detail}"
  }
}
