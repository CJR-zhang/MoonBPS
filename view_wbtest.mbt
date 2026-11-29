///|
fn view_fixture() -> (Patch, Bytes, Bytes) raise BpsError {
  let source = b"XYZ!"
  let target = b"XYZXYZXYZpXYZXYZpXYZXYZp"
  let commands = [
    SourceRead(3UL),
    TargetCopy(0UL, 6UL),
    TargetRead(b"p"[:]),
    TargetCopy(3UL, 14UL),
  ]
  let bytes = encode(signature(source[:]), signature(target[:]), commands[:])
  (parse(bytes), source, target)
}

///|
test "virtual image reads every subrange through nested and overlapping histories" {
  let (patch, source, expected) = view_fixture()
  let options = {
    ..ViewOptions::default(),
    block_bytes: 2,
    max_window_bytes: 32,
  }
  let image = open_view(patch, Source::from_bytes(source), options~)
  for start in 0..<=expected.length() {
    for end in start..<=expected.length() {
      let bytes = image.read({ offset: start.to_uint64(), length: end - start, })
      assert_eq(bytes, expected[start:end].to_owned())
    }
  }
  for window_bytes in [1, 2, 7, 20, 32] {
    image.verify_target(window_bytes~)
  }
}

///|
test "virtual image coalesces overlapping ranges and preserves original order" {
  let bytes = b"0123456789abcdef"
  let script = [SourceRead(bytes.length().to_uint64())]
  let patch = parse(encode(signature(bytes[:]), signature(bytes[:]), script[:]))
  let base = Source::from_bytes(bytes)
  let calls : Array[(UInt64, Int32)] = []
  let source : Source = {
    size: base.size,
    read: (offset, count) => {
      calls.push((offset, count))
      (base.read)(offset, count)
    },
  }
  let image = open_view(patch, source)
  assert_eq(calls, [(0UL, 16)])
  calls.clear()
  let actual = image.read_many([
    { offset: 9UL, length: 1, },
    { offset: 6UL, length: 3, },
    { offset: 16UL, length: 0, },
    { offset: 4UL, length: 4, },
    { offset: 2UL, length: 1, },
  ])
  assert_eq(actual, [b"9", b"678", b"", b"4567", b"2"])
  assert_eq(calls, [(2UL, 1), (4UL, 6)])
}

///|
test "virtual image verifies advertised target checksum only over the complete reconstruction" {
  let source = b""
  let real = b"new-page"
  let commands = [TargetRead(real[:])]
  let patch = parse(
    encode(
      signature(source[:]),
      { size: real.length().to_uint64(), crc: 0U, },
      commands[:],
    ),
  )
  let image = open_view(patch, Source::from_bytes(source))
  assert_eq(image.read({ offset: 4UL, length: 4, }), b"page")
  let result : Result[Unit, BpsError] = Ok(image.verify_target(window_bytes=3)) catch {
    e => Err(e)
  }
  assert_true(result is Err(TargetCrc(_, _)))
}

///|
test "virtual image enforces bounds before starting a partial-storage operation" {
  let (patch, source, _) = view_fixture()
  let options = { ..ViewOptions::default(), max_window_bytes: 5, }
  let image = open_view(patch, Source::from_bytes(source), options~)
  let bad : Result[Bytes, BpsError] = Ok(
    image.read({ offset: max_u64, length: 1, }),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(Incompatible(_)))
  let too_wide : Result[Bytes, BpsError] = Ok(
    image.read({ offset: 0UL, length: 6, }),
  ) catch {
    e => Err(e)
  }
  assert_true(too_wide is Err(Limit(_)))
  let too_many : Result[Array[Bytes], BpsError] = Ok(
    image.read_many([{ offset: 2UL, length: 4, }, { offset: 3UL, length: 2, }]),
  ) catch {
    e => Err(e)
  }
  assert_true(too_many is Err(Limit(_)))
  let wrong_source : Result[VirtualImage, BpsError] = Ok(
    open_view(patch, Source::from_bytes(b"abcd")),
  ) catch {
    e => Err(e)
  }
  assert_true(wrong_source is Err(SourceCrc(_, _)))
}

///|
test "virtual image terminates projection of long history chains at its step budget" {
  let source = b"q"
  let target = Bytes::makei(128, _ => b'q')
  let actions = [SourceRead(1UL)]
  for i in 1..<128 {
    actions.push(TargetCopy((i - 1).to_uint64(), 1UL))
  }
  let patch = parse(
    encode(signature(source[:]), signature(target[:]), actions[:]),
  )
  let options = {
    ..ViewOptions::default(),
    projection: { max_steps: 20, max_pending: 100, },
  }
  let image = open_view(patch, Source::from_bytes(source), options~)
  assert_eq(image.read({ offset: 10UL, length: 1, }), b"q")
  let long : Result[Bytes, BpsError] = Ok(
    image.read({ offset: 127UL, length: 1, }),
  ) catch {
    e => Err(e)
  }
  assert_true(long is Err(Limit(_)))
}

///|
test "virtual image default verification respects a small window budget" {
  let (patch, source, _) = view_fixture()
  let options = { ..ViewOptions::default(), max_window_bytes: 5, }
  let image = open_view(patch, Source::from_bytes(source), options~)
  image.verify_target()
  for window_bytes in [0, 6] {
    let invalid : Result[Unit, BpsError] = Ok(
      image.verify_target(window_bytes~),
    ) catch {
      error => Err(error)
    }
    assert_true(invalid is Err(Limit(_)))
  }
}
