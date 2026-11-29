///|
fn linear_bytes(
  source : Source,
  target : Source,
  options~ : LinearOptions = LinearOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let out = @buffer.Buffer::Buffer()
  let written = create_linear_to(
    source,
    target,
    bytes => {
      guard bytes.length() > 0 && bytes.length() <= options.block_bytes else {
        return Err("oversized patch write")
      }
      out.write_bytes(bytes)
      Ok(())
    },
    metadata=b"\xfflinear\x00"[:],
    options~,
    limits~,
  )
  guard written == out.length() else { abort("linear size mismatch") }
  out.to_bytes()
}

///|
test "linear scanner keeps runs continuous across blocks and signs the source suffix" {
  let source = b"00000000:abcdefghijklmnop!::::::::::::::::::"
  let target = b"00000000:abcd+fghijklmnop!?new"
  let s = Source::from_bytes(source)
  let t = Source::from_bytes(target)
  let result = linear_bytes(s, t)
  for block_bytes in [1, 2, 7, 14, 29, 65536] {
    let options = { block_bytes, minimum_match: 8, }
    let source_reads = []
    let target_reads = []
    let patch_bytes = linear_bytes(
      measured_source(source, source_reads, block_bytes),
      measured_source(target, target_reads, block_bytes),
      options~,
    )
    assert_eq(result, patch_bytes)
    let patch = parse(patch_bytes)
    assert_eq(patch.info().source_crc, signature(source[:]).crc)
    assert_eq(patch.info().target_crc, signature(target[:]).crc)
    assert_eq(patch.info().metadata.to_owned(), b"\xfflinear\x00")
    assert_eq(patch.counts().source_read, 2)
    assert_eq(patch.counts().target_read, 2)
    assert_eq(apply(patch, source), target)
    assert_true(source_reads.all(count => count <= block_bytes))
    assert_true(target_reads.all(count => count <= block_bytes))
  }
}

///|
test "linear scanner handles appended data or either file empty" {
  let cases = [
    (b"0123456789", b"0123456789 xy"),
    (b"0123456789", b""),
    (b"", b"0123456789"),
    (b"", b""),
  ]
  for pair in cases {
    let (source, target) = pair
    let options = { block_bytes: 3, minimum_match: 1, }
    let bytes = linear_bytes(
      Source::from_bytes(source),
      Source::from_bytes(target),
      options~,
    )
    let patch = parse(bytes)
    assert_eq(apply(patch, source, block_bytes=5), target)
  }
}

///|
test "linear plan falls back to one literal under tight action or byte cost budgets" {
  let source = Source::from_bytes(b"012345678901234567890123456789")
  let target_bytes = b"01234567890123X567890123456789z"
  let target = Source::from_bytes(target_bytes)
  let limits = { ..Limits::default(), actions: 1, }
  let data = linear_bytes(source, target, limits~)
  let patch = parse(data)
  assert_eq(patch.action_count(), 1)
  assert_eq(patch.counts().target_read, 1)
  assert_eq(apply(patch, b"012345678901234567890123456789"), target_bytes)

  let source = Source::from_bytes(b"axa")
  let target = Source::from_bytes(b"bxb")
  let opts = { block_bytes: 2, minimum_match: 1, }
  let limit = { ..Limits::default(), patch_bytes: 31, }
  let data = linear_bytes(source, target, options=opts, limits=limit)
  assert_eq(data.length(), 31)
  assert_eq(parse(data).action_count(), 1)
}

///|
test "large positional stream handles a mostly unchanged asset without holding its bytes" {
  let total = 2 * 1024 * 1024 + 17
  let change = 1024 * 1024 + 5
  let block_bytes = 4093
  let mk_source = fn(changed) {
    let reader : Source = {
      size: total.to_uint64(),
      read: (at, count) => {
        if count > block_bytes || at + count.to_uint64() > total.to_uint64() {
          Err("outside synthetic range")
        } else {
          Ok(
            Bytes::makei(count, i => {
              let absolute = at.to_int() + i
              if changed && at.to_int() <= change && absolute == change {
                b'X'
              } else {
                (absolute % 251).to_byte()
              }
            }),
          )
        }
      },
    }
    reader
  }
  let options = { block_bytes, minimum_match: 8, }
  let old = mk_source(false)
  let expected = mk_source(true)
  let patch_bytes = linear_bytes(old, expected, options~)
  assert_true(patch_bytes.length() < 48)
  let patch = open_patch(Source::from_bytes(patch_bytes), block_bytes~)
  let mut position = 0UL
  let target : TargetStore = {
    read: (_, _) => Err("linear replay does not need target history"),
    append: bytes => {
      match (expected.read)(position, bytes.length()) {
        Ok(data) if data[:] == bytes => {
          position += bytes.length().to_uint64()
          Ok(())
        }
        _ => Err("synthetic target differs")
      }
    },
  }
  patch.apply_to(old, target, block_bytes~)
  assert_eq(position, total.to_uint64())
}

///|
test "linear preflight rejects invalid bounds and short reads before touching sink" {
  let source : Source = { size: 30UL, read: (_, _) => Ok(b"missing"), }
  let target = Source::from_bytes(b"test")
  let mut writes = 0
  let sink = fn(_) {
    writes += 1
    Ok(())
  }
  let bad : Result[Int32, BpsError] = Ok(create_linear_to(source, target, sink)) catch {
    e => Err(e)
  }
  assert_true(bad is Err(Io(_)))
  let limits = { ..Limits::default(), actions: 0, }
  let limited : Result[Int32, BpsError] = Ok(
    create_linear_to(source, target, sink, limits~),
  ) catch {
    e => Err(e)
  }
  assert_true(limited is Err(Limit(_)))
  assert_eq(writes, 0)
}
