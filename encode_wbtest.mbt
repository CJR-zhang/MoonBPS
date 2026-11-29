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
