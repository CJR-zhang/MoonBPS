///|
test "serialize canonical wire bytes with signed cursors and binary metadata" {
  let source = b"ABCDEFGH"
  let target = b"ABxGHDEGHDE"
  let script = [
    SourceRead(2UL),
    TargetRead(b"x"[:]),
    SourceCopy(6UL, 2UL),
    SourceCopy(3UL, 2UL),
    TargetCopy(3UL, 4UL),
  ]
  let expected = fixture_with_crcs(
    b"BPS1\x88\x8b\x82\x00\xff\x84\x81x\x86\x8c\x86\x8b\x8f\x86"[:],
    source[:],
    target[:],
  )
  let encoded = encode(
    signature(source[:]),
    signature(target[:]),
    script[:],
    metadata=b"\x00\xff"[:],
  )
  assert_eq(encoded, expected)
  assert_eq(parse(encoded).to_bytes(), expected)
}

///|
test "serialize empty targets and canonicalize negative zero delta" {
  let empty = encode(signature(b"x"[:]), signature(b""[:]), [])
  assert_eq(apply(parse(empty), b"x"), b"")
  let source = b"x"
  let negative_zero = fixture_with_crcs(
    b"BPS1\x81\x81\x80\x82\x81"[:],
    source[:],
    source[:],
  )
  let canonical_zero = fixture_with_crcs(
    b"BPS1\x81\x81\x80\x82\x80"[:],
    source[:],
    source[:],
  )
  assert_eq(parse(negative_zero).to_bytes(), canonical_zero)
}

///|
test "serialize rejects invalid typed scripts and size budgets" {
  let input = signature(b"a"[:])
  let output = signature(b"a"[:])
  for
    actions in [
      [SourceRead(0UL)],
      [SourceCopy(1UL, 1UL)],
      [TargetCopy(0UL, 1UL)],
      [],
    ] {
    let result : Result[Bytes, BpsError] = Ok(encode(input, output, actions[:])) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_, _)))
  }
  let limited = { ..Limits::default(), patch_bytes: 19, }
  let excess : Result[Bytes, BpsError] = Ok(
    encode(input, output, [SourceRead(1UL)], limits=limited),
  ) catch {
    e => Err(e)
  }
  assert_true(excess is Err(Limit(_)))
}

///|
test "wire flags do not consume the size and delta magnitude bits" {
  let reader = buffer_reader(b"\x7a\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x86")
  assert_eq(reader.split_number(2), (max_u64 - 1UL, 2UL))
  let writer = @buffer.Buffer::Buffer()
  write_split_number(writer, max_u64, 0UL, 1)
  assert_eq(writer.to_bytes(), b"\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x82")
  let limits = {
    ..Limits::default(),
    source_bytes: max_u64,
    target_bytes: max_u64,
  }
  let huge = { size: max_u64, crc: 123U, }
  let tiny = { size: 2UL, crc: 456U, }
  let copy_offsets = encode(
    huge,
    tiny,
    [SourceCopy(max_u64 - 1UL, 1UL), SourceCopy(0UL, 1UL)],
    limits~,
  )
  let patch = parse(copy_offsets, limits~)
  assert_true(
    patch.action(0) is Some(SourceCopy(at, 1UL)) && at == max_u64 - 1UL,
  )
  assert_true(patch.action(1) is Some(SourceCopy(0UL, 1UL)))
  let full_width = encode(huge, huge, [SourceRead(max_u64)], limits~)
  let patch = parse(full_width, limits~)
  assert_true(patch.action(0) is Some(SourceRead(size)) && size == max_u64)
}

///|
test "a terminated integer wider than UInt64 is a limit and a missing terminator is invalid" {
  let vector = b"\x00\x7f\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x7e\x82"
  let width : Result[UInt64, BpsError] = Ok(buffer_reader(vector).number()) catch {
    e => Err(e)
  }
  let malformed : Result[UInt64, BpsError] = Ok(
    buffer_reader(vector[:vector.length() - 1].to_owned()).number(),
  ) catch {
    e => Err(e)
  }
  assert_true(width is Err(Limit(_)))
  assert_true(malformed is Err(Invalid(0, _)))
}

///|
test "bounded sink writes are identical to buffered encoding" {
  let literal = Bytes::makei(260, i => (i * 19).to_byte())
  let metadata = Bytes::makei(100, i => (i * 3).to_byte())
  let source = signature(b""[:])
  let target = signature(literal[:])
  let commands = [TargetRead(literal[:])]
  let expected = encode(source, target, commands[:], metadata=metadata[:])
  assert_eq(
    encoded_size(source, target, commands[:], metadata=metadata[:]),
    expected.length(),
  )
  for block_bytes in [1, 2, 15, 257] {
    let output = @buffer.Buffer::Buffer()
    let actual_size = encode_to(
      source,
      target,
      commands[:],
      view => {
        if view.length() > block_bytes {
          Err("sink received an oversized piece")
        } else {
          output.write_bytes(view)
          Ok(())
        }
      },
      metadata=metadata[:],
      block_bytes~,
    )
    assert_eq(actual_size, expected.length())
    assert_eq(output.to_bytes(), expected)
  }
}

///|
test "typed script preflight completes before the first sink callback" {
  let input = signature(b"ab"[:])
  let output = signature(b"cd"[:])
  let mut writes = 0
  let invalid : Result[Int32, BpsError] = Ok(
    encode_to(input, output, [TargetRead(b"c"[:])], _ => {
      writes += 1
      Err("unexpected write")
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(Invalid(_, _)))
  assert_eq(writes, 0)
  let broken : Result[Int32, BpsError] = Ok(
    encode_to(input, output, [TargetRead(b"cd"[:])], _ => {
      writes += 1
      Err("disk full")
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(broken is Err(Io(_)))
  assert_eq(writes, 1)
}
