///|
fn fixture_with_crcs(
  body : BytesView,
  source : BytesView,
  target : BytesView,
) -> Bytes {
  let out = @buffer.Buffer::Buffer()
  out.write_bytes(body)
  push_u32_le(out, crc32(source))
  push_u32_le(out, crc32(target))
  seal_fixture(out.to_bytes()[:])
}

///|
test "apply all four action kinds at multiple block boundaries" {
  let source = b"ABCDEFGH"
  let target = b"ABxGHDEGHDE"
  let patch = parse(
    fixture_with_crcs(
      b"BPS1\x88\x8b\x82\x00\xff\x84\x81x\x86\x8c\x86\x8b\x8f\x86"[:],
      source[:],
      target[:],
    ),
  )
  for block_bytes in [1, 2, 3, 4, 8, 65536] {
    assert_eq(apply(patch, source, block_bytes~), target)
  }
}

///|
test "overlap uses one seed per block and handles a backwards target delta" {
  let target = b"ababababababa"
  let patch = parse(
    fixture_with_crcs(
      b"BPS1\x80\x8d\x80\x85ab\x9f\x80\x8b\x8d"[:],
      b""[:],
      target[:],
    ),
  )
  assert_eq(apply(patch, b"", block_bytes=1), target)
  assert_eq(apply(patch, b"", block_bytes=5), target)
  let written : Array[Byte] = []
  let mut reads = 0
  let target_store : TargetStore = {
    read: (at, count) => {
      reads += 1
      let offset = at.to_int()
      if count <= 5 && offset + count <= written.length() {
        Ok(Bytes::makei(count, i => written[offset + i]))
      } else {
        Err("invalid read ahead")
      }
    },
    append: bytes => {
      if bytes.length() > 5 {
        Err("write exceeds configured block size")
      } else {
        for byte in bytes {
          written.push(byte)
        }
        Ok(())
      }
    },
  }
  apply_to(patch, Source::from_bytes(b""), target_store, block_bytes=5)
  assert_eq(Bytes::from_array(written), target)
  assert_eq(reads, 3)
}

///|
test "a different same-size source fails before output writes" {
  let patch = parse(
    fixture_with_crcs(b"BPS1\x81\x81\x80\x80"[:], b"a"[:], b"a"[:]),
  )
  let store : TargetStore = {
    read: (_, _) => Err("unexpected read"),
    append: _ => Err("unexpected write"),
  }
  let wrong_crc : Result[Unit, BpsError] = Ok(
    apply_to(patch, Source::from_bytes(b"b"), store),
  ) catch {
    e => Err(e)
  }
  let wrong_size : Result[Unit, BpsError] = Ok(
    apply_to(patch, Source::from_bytes(b"bb"), store),
  ) catch {
    e => Err(e)
  }
  assert_true(wrong_crc is Err(SourceCrc(_, _)))
  assert_true(wrong_size is Err(SourceSize(1UL, 2UL)))
}

///|
test "reject wrong target CRC, failed writes and memory budget overruns" {
  let wrong = parse(
    fixture_with_crcs(b"BPS1\x80\x81\x80\x81x"[:], b""[:], b"y"[:]),
  )
  let store : TargetStore = {
    read: (_, _) => Err("unexpected read"),
    append: _ => Err("no space"),
  }
  let wrong_crc : Result[Bytes, BpsError] = Ok(apply(wrong, b"")) catch {
    e => Err(e)
  }
  let failed_write : Result[Unit, BpsError] = Ok(
    apply_to(wrong, Source::from_bytes(b""), store),
  ) catch {
    e => Err(e)
  }
  let budget : Result[Bytes, BpsError] = Ok(
    apply(wrong, b"", max_target_bytes=0),
  ) catch {
    e => Err(e)
  }
  assert_true(wrong_crc is Err(TargetCrc(_, _)))
  assert_true(failed_write is Err(Io(_)))
  assert_true(budget is Err(Limit(_)))
}
