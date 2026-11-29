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

///|
test "compose a three-hop history through a sequential patch reader" {
  let a = b"abcd"
  let b = b"abcdabcdab!"
  let c = b"bcdab!XYXYXYXY"
  let d = b"b!XYXYXY?XYXYXY"
  let patches = [
    parse(
      encode(
        signature(a[:]),
        signature(b[:]),
        [SourceRead(4UL), TargetCopy(0UL, 6UL), TargetRead(b"!"[:])],
        metadata=b"first"[:],
      ),
    ),
    parse(
      encode(
        signature(b[:]),
        signature(c[:]),
        [SourceCopy(5UL, 6UL), TargetRead(b"XY"[:]), TargetCopy(6UL, 6UL)],
        metadata=b"second"[:],
      ),
    ),
    parse(
      encode(
        signature(c[:]),
        signature(d[:]),
        [SourceCopy(4UL, 8UL), TargetRead(b"?"[:]), TargetCopy(2UL, 6UL)],
        metadata=b"\x00final\xff"[:],
      ),
    ),
  ]
  let result = @buffer.Buffer::Buffer()
  let reads = []
  let chunks = []
  let written = compose_chain_to(
    patches.length(),
    index => {
      reads.push(index)
      patches[index]
    },
    chunk => {
      chunks.push(chunk.length())
      result.write_bytes(chunk)
      Ok(())
    },
    block_bytes=3,
  )
  assert_eq(reads, [0, 1, 2])
  assert_true(chunks.all(size => size <= 3))
  let bytes = result.to_bytes()
  assert_eq(written, bytes.length())
  assert_eq(bytes, compose_chain(patches[:]))
  assert_eq(compose_chain(patches[:2]), compose(patches[0], patches[1]))
  let fused = parse(bytes)
  assert_true(fused.info().source_signature() == signature(a[:]))
  assert_true(fused.info().target_signature() == signature(d[:]))
  assert_eq(fused.info().metadata.to_owned(), b"\x00final\xff")
  assert_eq(apply(fused, a, block_bytes=5), d)
}

///|
test "compose chain rejects a late CRC mismatch before calling the output sink" {
  let a = b"abc"
  let b = b"abc!"
  let c = b"abc!!"
  let wrong = b"xyz!!"
  let patches = [
    parse(create(a[:], b[:])),
    parse(create(b[:], c[:])),
    parse(create(wrong[:], b[:])),
  ]
  let reads = []
  let mut writes = 0
  let failed : Result[Int32, BpsError] = Ok(
    compose_chain_to(
      patches.length(),
      index => {
        reads.push(index)
        patches[index]
      },
      _ => {
        writes += 1
        Ok(())
      },
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(failed is Err(Incompatible(_)))
  assert_eq(reads, [0, 1, 2])
  assert_eq(writes, 0)
}

///|
test "compose chain enforces one step budget across its folds" {
  let source = signature(b"a"[:])
  let patch = parse(encode(source, source, [SourceRead(1UL)]))
  let options = { max_steps: 3, max_pending: 4, }
  let pair = compose(patch, patch, options~)
  assert_eq(apply(parse(pair), b"a"), b"a")
  let failed : Result[Bytes, BpsError] = Ok(
    compose_chain([patch, patch, patch], options~),
  ) catch {
    error => Err(error)
  }
  assert_true(failed is Err(Limit(_)))
  let exact = { ..options, max_steps: 4, }
  assert_eq(
    apply(parse(compose_chain([patch, patch, patch], options=exact)), b"a"),
    b"a",
  )
}
