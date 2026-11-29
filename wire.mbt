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
/// Read the low flag bits separately, allowing a 64-bit magnitude even for
/// tags that carry two opcode bits. Scan to the terminator on width overflow.
fn Reader::split_number(
  self : Reader,
  flag_bits : Int32,
) -> (UInt64, UInt64) raise BpsError {
  let start = self.pos
  guard start < self.limit else {
    raise Invalid(start, "unterminated variable-length integer")
  }
  let first = (self.byte_at)(start).to_uint64()
  self.pos += 1
  let flags = first & ((1UL << flag_bits) - 1UL)
  let mut sum = (first & 127UL) >> flag_bits
  if first >= 128UL {
    return (sum, flags)
  }
  let mut scale = 128UL >> flag_bits
  sum += scale
  let mut overflow = false
  while self.pos < self.limit {
    let byte = (self.byte_at)(self.pos).to_uint64()
    self.pos += 1
    let digit = byte & 127UL
    if !overflow {
      if digit > (max_u64 - sum) / scale {
        overflow = true
      } else {
        sum += digit * scale
      }
    }
    if byte >= 128UL {
      guard !overflow else {
        raise Limit("variable-length integer exceeds UInt64 at byte \{start}")
      }
      return (sum, flags)
    }
    if !overflow {
      if scale > (max_u64 - sum) >> 7 {
        overflow = true
      } else {
        scale = scale << 7
        sum += scale
      }
    }
  }
  raise Invalid(start, "unterminated variable-length integer")
}

///|
fn Reader::number(self : Reader) -> UInt64 raise BpsError {
  let (value, _) = self.split_number(0)
  value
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
fn split_number_size(magnitude : UInt64, flag_bits : Int32) -> Int32 {
  let rest = magnitude >> (7 - flag_bits)
  if rest == 0UL {
    1
  } else {
    1 + number_size(rest - 1UL)
  }
}

///|
fn write_split_number(
  out : @buffer.Buffer,
  magnitude : UInt64,
  flags : UInt64,
  flag_bits : Int32,
) -> Unit {
  let rest = magnitude >> (7 - flag_bits)
  let low = ((magnitude << flag_bits) & 127UL) | flags
  if rest == 0UL {
    out.write_byte((low | 128UL).to_byte())
  } else {
    out.write_byte(low.to_byte())
    write_number(out, rest - 1UL)
  }
}

///|
fn decode_offset(
  cursor : UInt64,
  magnitude : UInt64,
  sign : UInt64,
  at : Int32,
) -> UInt64 raise BpsError {
  if sign == 1UL {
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
fn offset_distance(cursor : UInt64, offset : UInt64) -> UInt64 {
  if offset < cursor {
    cursor - offset
  } else {
    offset - cursor
  }
}
