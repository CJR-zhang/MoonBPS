///|
/// Hosts must keep the bytes stable and satisfy exact reads at the given offset.
pub(all) struct Source {
  size : UInt64
  read : (UInt64, Int32) -> Result[Bytes, String]
}

///|
pub fn Source::from_bytes(bytes : Bytes) -> Source {
  {
    size: bytes.length().to_uint64(),
    read: (at, length) => {
      if at <= bytes.length().to_uint64() &&
        length >= 0 &&
        length.to_uint64() <= bytes.length().to_uint64() - at {
        Ok(bytes[at.to_int():at.to_int() + length].to_owned())
      } else {
        Err("memory source read exceeds input")
      }
    },
  }
}

///|
/// append must preserve the exact bytes and make them readable immediately.
/// Writes go to an unpublished target. Publish only if apply_to succeeds.
pub(all) struct TargetStore {
  read : (UInt64, Int32) -> Result[Bytes, String]
  append : (BytesView) -> Result[Unit, String]
}

///|
pub let default_block_bytes : Int32 = 64 * 1024

///|
pub let max_block_bytes : Int32 = 16 * 1024 * 1024

///|
fn check_block_size(block_bytes : Int32) -> Unit raise BpsError {
  guard block_bytes > 0 && block_bytes <= max_block_bytes else {
    raise Limit("block size must be in 1..\{max_block_bytes}")
  }
}

///|
fn read_exact(
  read : (UInt64, Int32) -> Result[Bytes, String],
  location : String,
  offset : UInt64,
  length : Int32,
) -> Bytes raise BpsError {
  match read(offset, length) {
    Ok(bytes) => {
      guard bytes.length() == length else {
        raise Io(
          "\{location} short read at \{offset}: wanted \{length}, got \{bytes.length()}",
        )
      }
      bytes
    }
    Err(detail) => raise Io("\{location} read at \{offset}: \{detail}")
  }
}

///|
fn block_length(remaining : UInt64, block_bytes : Int32) -> Int32 {
  if remaining < block_bytes.to_uint64() {
    remaining.to_int()
  } else {
    block_bytes
  }
}

///|
/// Scan the source without keeping all of it in MoonBit memory.
pub fn Source::checksum(
  self : Source,
  block_bytes~ : Int32 = default_block_bytes,
) -> UInt32 raise BpsError {
  check_block_size(block_bytes)
  let mut offset = 0UL
  let mut digest = Crc32::new()
  while offset < self.size {
    let count = block_length(self.size - offset, block_bytes)
    let bytes = read_exact(self.read, "source", offset, count)
    digest = digest.update(bytes[:])
    offset += count.to_uint64()
  }
  digest.value()
}
