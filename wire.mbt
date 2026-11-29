///|
pub suberror BpsError {
  Invalid(Int32, String)
  Limit(String)
  SourceSize(UInt64, UInt64)
  PatchCrc(UInt32, UInt32)
  SourceCrc(UInt32, UInt32)
  TargetCrc(UInt32, UInt32)
  Io(String)
  Incompatible(String)
} derive(Eq)

///|
pub(all) struct Limits {
  patch_bytes : Int32
  metadata_bytes : Int32
  actions : Int32
  source_bytes : UInt64
  target_bytes : UInt64
}

///|
pub fn Limits::default() -> Limits {
  {
    patch_bytes: 64 * 1024 * 1024,
    metadata_bytes: 1024 * 1024,
    actions: 1000000,
    source_bytes: 1UL << 34,
    target_bytes: 1UL << 34,
  }
}

///|
fn Limits::check(self : Limits) -> Unit raise BpsError {
  guard self.patch_bytes >= 19 && self.metadata_bytes >= 0 && self.actions >= 0 else {
    raise Limit("invalid patch, metadata, or action budget")
  }
}

///|
let max_u64 : UInt64 = 0xffffffffffffffffUL

///|
fn read_u32_le(bytes : BytesView, at : Int32) -> UInt32 {
  bytes[at].to_uint() |
  (bytes[at + 1].to_uint() << 8) |
  (bytes[at + 2].to_uint() << 16) |
  (bytes[at + 3].to_uint() << 24)
}

///|
fn push_u32_le(out : @buffer.Buffer, value : UInt32) -> Unit {
  for shift = 0; shift < 32; shift = shift + 8 {
    out.write_byte((value >> shift).to_byte())
  }
}

///|
priv struct Reader {
  limit : Int32
  byte_at : (Int32) -> Byte raise BpsError
  mut pos : Int32
}

///|
fn Reader::skip(self : Reader, length : Int32) -> Int32 raise BpsError {
  guard length >= 0 && length <= self.limit - self.pos else {
    raise Invalid(self.pos, "truncated field")
  }
  let begin = self.pos
  self.pos += length
  begin
}

///|
fn Reader::number(self : Reader) -> UInt64 raise BpsError {
  let start = self.pos
  let mut sum = 0UL
  let mut scale = 1UL
  while self.pos < self.limit {
    let byte = (self.byte_at)(self.pos).to_uint64()
    self.pos += 1
    let digit = byte & 127UL
    guard digit <= (max_u64 - sum) / scale else {
      raise Invalid(start, "variable-length integer overflow")
    }
    sum += digit * scale
    if byte >= 128UL {
      return sum
    }
    guard scale <= max_u64 >> 7 else {
      raise Invalid(start, "variable-length integer overflow")
    }
    scale = scale << 7
    guard scale <= max_u64 - sum else {
      raise Invalid(start, "variable-length integer overflow")
    }
    sum += scale
  }
  raise Invalid(start, "unterminated variable-length integer")
}

///|
fn number_size(value : UInt64) -> Int32 {
  let mut remaining = value
  let mut size = 1
  while remaining >= 128UL {
    remaining = (remaining >> 7) - 1UL
    size += 1
  }
  size
}

///|
fn write_number(out : @buffer.Buffer, value : UInt64) -> Unit {
  let mut remaining = value
  while remaining >= 128UL {
    out.write_byte((remaining & 127UL).to_byte())
    remaining = (remaining >> 7) - 1UL
  }
  out.write_byte((remaining | 128UL).to_byte())
}

///|
fn decode_offset(
  cursor : UInt64,
  code : UInt64,
  at : Int32,
) -> UInt64 raise BpsError {
  let magnitude = code >> 1
  if (code & 1UL) == 1UL {
    guard magnitude <= cursor else {
      raise Invalid(at, "relative offset precedes the input")
    }
    cursor - magnitude
  } else {
    guard magnitude <= max_u64 - cursor else {
      raise Invalid(at, "relative offset overflow")
    }
    cursor + magnitude
  }
}

///|
fn encode_offset(cursor : UInt64, offset : UInt64) -> UInt64? {
  let magnitude = if offset < cursor {
    cursor - offset
  } else {
    offset - cursor
  }
  if magnitude > max_u64 >> 1 {
    None
  } else {
    Some((magnitude << 1) | (if offset < cursor { 1UL } else { 0UL }))
  }
}
