///|
fn buffer_reader(bytes : Bytes) -> Reader {
  { limit: bytes.length(), byte_at: at => bytes[at], pos: 0, }
}

///|
test "IEEE CRC-32 and incremental update" {
  assert_eq(crc32(b""[:]), 0U)
  assert_eq(crc32(b"123456789"[:]), 0xcbf43926U)
  let state = Crc32::new().update(b"1234"[:]).update(b"56789"[:])
  assert_eq(state.value(), 0xcbf43926U)
}

///|
test "BPS variable integers at digit boundaries" {
  let vectors : Array[(UInt64, Bytes)] = [
    (0UL, b"\x80"),
    (127UL, b"\xff"),
    (128UL, b"\x00\x80"),
    (16511UL, b"\x7f\xff"),
    (16512UL, b"\x00\x00\x80"),
    (max_u64, b"\x7f\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x80"),
  ]
  for vector in vectors {
    let (value, expected) = vector
    let writer = @buffer.Buffer::Buffer()
    write_number(writer, value)
    assert_eq(writer.to_bytes(), expected)
    assert_eq(number_size(value), expected.length())
    let reader = buffer_reader(expected)
    assert_eq(reader.number(), value)
    assert_eq(reader.pos, expected.length())
  }
}

///|
test "unterminated and overflowing variable integers" {
  let short = buffer_reader(b"\x00\x7f")
  let overflow = buffer_reader(b"\x7f\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x81")
  let short_error : Result[UInt64, BpsError] = Ok(short.number()) catch {
    e => Err(e)
  }
  let overflow_error : Result[UInt64, BpsError] = Ok(overflow.number()) catch {
    e => Err(e)
  }
  assert_true(short_error is Err(Invalid(0, _)))
  assert_true(overflow_error is Err(Limit(_)))
}

///|
test "signed BPS relative cursor" {
  assert_eq(decode_offset(99UL, 4UL, 1UL, 0), 95UL)
  assert_eq(decode_offset(0UL, 0UL, 1UL, 0), 0UL)
  assert_eq(offset_distance(99UL, 95UL), 4UL)
  assert_eq(offset_distance(99UL, 120UL), 21UL)
  let before_start : Result[UInt64, BpsError] = Ok(
    decode_offset(0UL, 1UL, 1UL, 5),
  ) catch {
    e => Err(e)
  }
  let after_end : Result[UInt64, BpsError] = Ok(
    decode_offset(max_u64, 1UL, 0UL, 7),
  ) catch {
    e => Err(e)
  }
  assert_true(before_start is Err(Invalid(5, _)))
  assert_true(after_end is Err(Invalid(7, _)))
}
