///|
fn seal_fixture(body : BytesView) -> Bytes {
  let out = @buffer.Buffer::Buffer()
  out.write_bytes(body)
  push_u32_le(out, crc32(out.to_bytes()[:]))
  out.to_bytes()
}

///|
test "all four actions and independent relative cursors" {
  // source ABCDEFGH; target ABxGHDEGHDE
  let fixture = seal_fixture(
    b"BPS1\x88\x8b\x82\x00\xff\x84\x81x\x86\x8c\x86\x8b\x8f\x86\x00\x00\x00\x00\x00\x00\x00\x00"[:],
  )
  let patch = parse(fixture)
  assert_eq(patch.info().source_size, 8UL)
  assert_eq(patch.info().target_size, 11UL)
  assert_eq(patch.info().metadata.to_owned(), b"\x00\xff")
  assert_eq(patch.action_count(), 5)
  assert_eq(patch.counts().source_copy, 2)
  assert_true(patch.action(0) is Some(SourceRead(2UL)))
  assert_true(patch.action(1) is Some(TargetRead(_)))
  assert_true(patch.action(2) is Some(SourceCopy(6UL, 2UL)))
  assert_true(patch.action(3) is Some(SourceCopy(3UL, 2UL)))
  assert_true(patch.action(4) is Some(TargetCopy(3UL, 4UL)))
  assert_true(patch.action(5) is None)
}

///|
test "empty BPS1 document has no commands" {
  let patch = parse(
    seal_fixture(b"BPS1\x80\x80\x80\x00\x00\x00\x00\x00\x00\x00\x00"[:]),
  )
  assert_eq(patch.info().target_size, 0UL)
  assert_eq(patch.info().source_crc, 0U)
  assert_eq(patch.action_count(), 0)
}

///|
test "reject extra bytes, source overrun, empty history and truncated literals" {
  let fixtures = [
    b"BPS1\x80\x80\x80\x84\x00\x00\x00\x00\x00\x00\x00\x00", b"BPS1\x80\x81\x80\x80\x00\x00\x00\x00\x00\x00\x00\x00",
    b"BPS1\x80\x81\x80\x83\x80\x00\x00\x00\x00\x00\x00\x00\x00", b"BPS1\x80\x81\x80\x81\x00\x00\x00\x00\x00\x00\x00\x00",
  ]
  for fixture in fixtures {
    let invalid : Result[Patch, BpsError] = Ok(parse(seal_fixture(fixture[:]))) catch {
      e => Err(e)
    }
    assert_true(invalid is Err(Invalid(_, _)))
  }
}

///|
test "patch checksum and limits are evaluated before execution" {
  let fixture = seal_fixture(
    b"BPS1\x81\x81\x81z\x80\x00\x00\x00\x00\x00\x00\x00\x00"[:],
  )
  let invalid : Result[Patch, BpsError] = Ok(
    parse(fixture[:fixture.length() - 1].to_owned()),
  ) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(PatchCrc(_, _)))
  let limits = { ..Limits::default(), metadata_bytes: 0, }
  let exceeded : Result[Patch, BpsError] = Ok(parse(fixture, limits~)) catch {
    e => Err(e)
  }
  assert_true(exceeded is Err(Limit(_)))
}
