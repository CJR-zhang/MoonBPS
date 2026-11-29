///|
test "greedy planner detects moved bytes, a literal gap and overlapping repeats" {
  let source = b"abcdefghijklmnopqrstuvwxyz00112233445566778899"
  let target = b"abcdefg!?00112233445566778899abababababababababababababababababababababababababababa"
  let metadata = b"\x00map\xff"
  let bytes = create(source[:], target[:], metadata=metadata[:])
  assert_eq(bytes, create(source[:], target[:], metadata=metadata[:]))
  let patch = parse(bytes)
  let counts = patch.counts()
  assert_true(counts.source_read > 0)
  assert_true(counts.target_read > 0)
  assert_true(counts.source_copy > 0)
  assert_true(counts.target_copy > 0)
  assert_eq(apply(patch, source, block_bytes=7), target)
  assert_true(bytes.length() + 20 < target.length())
  assert_eq(patch.info().metadata.to_owned(), metadata)
}

///|
test "planner falls back to literal under a one-action budget" {
  let source = b"0123456789aaaaaaaaaabbbbbbbbbb"
  let target = b"0123456789bbbbbbbbbb?aaaaaaaaaa"
  let limits = { ..Limits::default(), actions: 1, }
  let patch = parse(create(source[:], target[:], limits~), limits~)
  assert_eq(patch.action_count(), 1)
  assert_eq(patch.counts().target_read, 1)
  assert_eq(apply(patch, source), target)
}

///|
test "planner roundtrips empty and patterned data at several table sizes" {
  for width in [0, 1, 3, 4, 33, 128, 1023, 4097] {
    let source = Bytes::makei(width, i => ((i * 11) ^ (i / 5)).to_byte())
    let target = Bytes::makei(width * 2 + 2, i => {
      if i < width / 2 {
        source[i]
      } else {
        (i % 31 * 7).to_byte()
      }
    })
    let options = { index_bits: 8, source_stride: 3, input_bytes: 10000, }
    assert_eq(
      apply(parse(create(source[:], target[:], options~)), source),
      target,
    )
    assert_eq(apply(parse(create(source[:], b""[:], options~)), source), b"")
  }
}
