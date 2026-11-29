///|
test "source checksum uses exact blocks and finishes at the declared size" {
  let bytes = b"123456789"
  let source = Source::from_bytes(bytes)
  let spans : Array[(UInt64, Int32)] = []
  let observed : Source = {
    size: source.size,
    read: (offset, length) => {
      spans.push((offset, length))
      (source.read)(offset, length)
    },
  }
  assert_eq(observed.checksum(block_bytes=4), 0xcbf43926U)
  assert_eq(spans, [(0UL, 4), (4UL, 4), (8UL, 1)])
}

///|
test "source checksum rejects callback short reads and invalid block sizes" {
  let source : Source = { size: 2UL, read: (_, _) => Ok(b"x"), }
  let short : Result[UInt32, BpsError] = Ok(source.checksum()) catch {
    e => Err(e)
  }
  let bad_chunk : Result[UInt32, BpsError] = Ok(source.checksum(block_bytes=0)) catch {
    e => Err(e)
  }
  assert_true(short is Err(Io(_)))
  assert_true(bad_chunk is Err(Limit(_)))
}
