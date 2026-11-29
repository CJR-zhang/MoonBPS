///|
priv enum Opcode {
  ReadSource
  ReadLiteral
  CopySource
  CopyTarget
}

///|
priv struct WireAction {
  opcode : Opcode
  offset : UInt64
  length : UInt64
}

///|
priv struct Tally {
  mut source_read : Int32
  mut target_read : Int32
  mut source_copy : Int32
  mut target_copy : Int32
}

///|
fn Tally::new() -> Tally {
  { source_read: 0, target_read: 0, source_copy: 0, target_copy: 0, }
}

///|
fn Tally::add(self : Tally, opcode : Opcode) -> Unit {
  match opcode {
    ReadSource => self.source_read += 1
    ReadLiteral => self.target_read += 1
    CopySource => self.source_copy += 1
    CopyTarget => self.target_copy += 1
  }
}

///|
fn Tally::freeze(self : Tally) -> ActionCounts {
  {
    source_read: self.source_read,
    target_read: self.target_read,
    source_copy: self.source_copy,
    target_copy: self.target_copy,
  }
}

///|
priv struct Footer {
  source_crc : UInt32
  target_crc : UInt32
  patch_crc : UInt32
}

///|
fn verify_footer(
  bytes : BytesView,
  actual_crc : UInt32,
) -> Footer raise BpsError {
  let patch_crc = read_u32_le(bytes, 8)
  guard patch_crc == actual_crc else { raise PatchCrc(patch_crc, actual_crc) }
  {
    source_crc: read_u32_le(bytes, 0),
    target_crc: read_u32_le(bytes, 4),
    patch_crc,
  }
}

///|
fn check_patch_size(size : UInt64, limits : Limits) -> Int32 raise BpsError {
  limits.check()
  guard size >= 19UL else {
    raise Invalid(0, "patch is shorter than a BPS1 header and footer")
  }
  guard size <= limits.patch_bytes.to_uint64() else {
    raise Limit("patch byte budget exceeded")
  }
  size.to_int() - 12
}

///|
priv struct Layout {
  source_size : UInt64
  target_size : UInt64
  metadata_at : Int32
  actions_at : Int32
}

///|
fn Layout::info(
  self : Layout,
  metadata : BytesView,
  footer : Footer,
) -> PatchInfo {
  {
    source_size: self.source_size,
    target_size: self.target_size,
    metadata,
    source_crc: footer.source_crc,
    target_crc: footer.target_crc,
    patch_crc: footer.patch_crc,
  }
}

///|
fn read_layout(reader : Reader, limits : Limits) -> Layout raise BpsError {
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
  let metadata_at = reader.skip(metadata_size.to_int())
  { source_size, target_size, metadata_at, actions_at: reader.pos, }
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
priv struct Decoder {
  reader : Reader
  layout : Layout
  maximum_actions : Int32
  mut count : Int32
  mut position : UInt64
  mut source_cursor : UInt64
  mut target_cursor : UInt64
}

///|
fn Decoder::new(
  reader : Reader,
  layout : Layout,
  maximum_actions : Int32,
) -> Decoder {
  {
    reader,
    layout,
    maximum_actions,
    count: 0,
    position: 0UL,
    source_cursor: 0UL,
    target_cursor: 0UL,
  }
}

///|
fn Decoder::next(self : Decoder) -> WireAction? raise BpsError {
  let reader = self.reader
  let at = reader.pos
  if self.position == self.layout.target_size {
    guard at == reader.limit else {
      raise Invalid(at, "unexpected bytes after final action")
    }
    return None
  }
  guard self.count < self.maximum_actions else {
    raise Limit("action budget exceeded")
  }
  let (length_code, opcode) = reader.split_number(2)
  guard length_code < self.layout.target_size - self.position else {
    raise Invalid(at, "action exceeds the declared target size")
  }
  let length = length_code + 1UL
  let action = match opcode {
    0UL => {
      check_source_range(self.layout.source_size, self.position, length, at)
      { opcode: ReadSource, offset: self.position, length, }
    }
    1UL => {
      guard length <= (reader.limit - reader.pos).to_uint64() else {
        raise Invalid(at, "truncated target literal")
      }
      let start = reader.skip(length.to_int())
      { opcode: ReadLiteral, offset: start.to_uint64(), length, }
    }
    2UL => {
      let (magnitude, sign) = reader.split_number(1)
      let offset = decode_offset(self.source_cursor, magnitude, sign, at)
      check_source_range(self.layout.source_size, offset, length, at)
      self.source_cursor = offset + length
      { opcode: CopySource, offset, length, }
    }
    _ => {
      let (magnitude, sign) = reader.split_number(1)
      let offset = decode_offset(self.target_cursor, magnitude, sign, at)
      check_target_history(self.position, offset, at)
      self.target_cursor = offset + length
      { opcode: CopyTarget, offset, length, }
    }
  }
  self.position += length
  self.count += 1
  Some(action)
}
