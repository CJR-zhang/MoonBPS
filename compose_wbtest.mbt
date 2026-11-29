///|
test "compose rebases sliced source copies and keeps downstream metadata" {
  let a = b"abcdefghij"
  let b = b"bcde!?fgh"
  let c = b"fg!b?fgh!"
  let left = parse(
    encode(
      signature(a[:]),
      signature(b[:]),
      [SourceCopy(1UL, 4UL), TargetRead(b"!?"[:]), SourceCopy(5UL, 3UL)],
      metadata=b"first"[:],
    ),
  )
  let right = parse(
    encode(
      signature(b[:]),
      signature(c[:]),
      [
        SourceCopy(6UL, 2UL),
        SourceCopy(4UL, 1UL),
        SourceCopy(0UL, 1UL),
        SourceCopy(5UL, 4UL),
        TargetCopy(2UL, 1UL),
      ],
      metadata=b"\x00last\xff"[:],
    ),
  )
  let result = parse(compose(left, right))
  assert_eq(apply(result, a, block_bytes=2), c)
  assert_eq(result.info().metadata.to_owned(), b"\x00last\xff")
  assert_eq(result.info().source_signature().crc, signature(a[:]).crc)
  assert_eq(result.info().target_signature().crc, signature(c[:]).crc)
}

///|
test "compose periodic histories beginning at a non-zero phase without expanding them" {
  let a = b"abc"
  let b = Bytes::makei(262150, i => a[i % 3])
  let c = Bytes::makei(200007, i => a[(i + 1) % 3])
  let left = parse(
    encode(signature(a[:]), signature(b[:]), [
      SourceRead(3UL),
      TargetCopy(0UL, 262147UL),
    ]),
  )
  let right = parse(
    encode(signature(b[:]), signature(c[:]), [SourceCopy(10UL, 200007UL)]),
  )
  let merged = compose(left, right)
  let patch = parse(merged)
  assert_eq(apply(patch, a, block_bytes=4093), c)
  assert_eq(patch.counts().target_copy, 1)
  assert_true(patch.action_count() <= 3)
  assert_true(merged.length() < 40)
}

///|
test "compose nested overlap and downstream reads across an upstream command boundary" {
  let a = b"XYZ!"
  let b = b"XYZXYZXYZpXYZXYZpXYZXYZp"
  let c = b"ZXYZpXYZXY:YZXYZpX"
  let left = parse(
    encode(signature(a[:]), signature(b[:]), [
      SourceRead(3UL),
      TargetCopy(0UL, 6UL),
      TargetRead(b"p"[:]),
      TargetCopy(3UL, 14UL),
    ]),
  )
  let right = parse(
    encode(signature(b[:]), signature(c[:]), [
      SourceCopy(5UL, 10UL),
      TargetRead(b":"[:]),
      SourceCopy(11UL, 7UL),
    ]),
  )
  assert_eq(apply(left, a), b)
  assert_eq(apply(right, b), c)
  assert_eq(apply(parse(compose(left, right)), a, block_bytes=4), c)
}

///|
test "compose checks intermediate fingerprint and bounds rewriting steps and pending ranges" {
  let a = b"abc"
  let b = b"abcabcabcabcabc"
  let c = b"bcabcabcabca"
  let left = parse(create(a[:], b[:]))
  let right = parse(create(b[:], c[:]))
  let wrong = parse(create(b"wrong"[:], c[:]))
  let incompatible : Result[Bytes, BpsError] = Ok(compose(left, wrong)) catch {
    error => Err(error)
  }
  assert_true(incompatible is Err(Incompatible(_)))
  let options = { max_steps: 1, max_pending: 2, }
  let limited : Result[Bytes, BpsError] = Ok(compose(left, right, options~)) catch {
    error => Err(error)
  }
  assert_true(limited is Err(Limit(_)))
  let limits = { ..Limits::default(), actions: 0, }
  let stops : Result[Bytes, BpsError] = Ok(compose(left, right, limits~)) catch {
    error => Err(error)
  }
  assert_true(stops is Err(Limit(_)))
}

///|
test "compose deterministic computed updates with direct sequential and fused byte equality" {
  for size in [0, 1, 7, 39, 111, 499, 2407] {
    let a = Bytes::makei(size + 5, i => (i % 41 * 37).to_byte())
    let b = Bytes::makei(size + 7, i => a[(i * 5 + 1) % a.length()])
    let c = Bytes::makei(size * 2 + 9, i => {
      if i % 17 != 0 {
        b[(i + 3) % b.length()]
      } else {
        (i + 97).to_byte()
      }
    })
    let left = parse(create(a[:], b[:]))
    let right = parse(create(b[:], c[:]))
    let combined = compose(left, right)
    assert_eq(combined, compose(left, right))
    assert_eq(
      apply(parse(combined), a, block_bytes=17),
      apply(right, apply(left, a)),
    )
    assert_eq(apply(parse(combined), a), c)
  }
}
