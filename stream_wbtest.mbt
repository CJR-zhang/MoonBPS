///|
fn measured_source(
  bytes : Bytes,
  sizes : Array[Int32],
  budget : Int32,
) -> Source {
  let input = Source::from_bytes(bytes)
  {
    size: input.size,
    read: (at, count) => {
      sizes.push(count)
      if count > budget {
        Err("block limit exceeded")
      } else {
        (input.read)(at, count)
      }
    },
  }
}

///|
fn memory_store(buffer : @buffer.Buffer, budget : Int32) -> TargetStore {
  {
    read: (at, count) => {
      if count > budget ||
        at > buffer.length().to_uint64() ||
        count > buffer.length() - at.to_int() {
        Err("invalid target read")
      } else {
        let view = buffer.view()
        Ok(Bytes::makei(count, i => view[at.to_int() + i]))
      }
    },
    append: bytes => {
      if bytes.length() > budget {
        Err("invalid target write")
      } else {
        buffer.write_bytes(bytes)
        Ok(())
      }
    },
  }
}

///|
test "stream wire parser and replay agree with in-memory codec across all cuts" {
  let old = b"ABCDEFGH"
  let literal = Bytes::makei(429, i => i.to_byte())
  let metadata = Bytes::makei(203, i => (i * 7).to_byte())
  let expected = @buffer.Buffer::Buffer()
  expected.write_bytes(b"AB"[:])
  expected.write_bytes(literal[:])
  expected.write_bytes(b"GHDEGHDE"[:])
  let expected = expected.to_bytes()
  let script = [
    SourceRead(2UL),
    TargetRead(literal[:]),
    SourceCopy(6UL, 2UL),
    SourceCopy(3UL, 2UL),
    TargetCopy(431UL, 4UL),
  ]
  let data = encode(
    signature(old[:]),
    signature(expected[:]),
    script[:],
    metadata=metadata[:],
  )
  for block_bytes in [1, 2, 3, 7, 31, 129, 512] {
    let patch_reads = []
    let source_reads = []
    let patch = open_patch(
      measured_source(data, patch_reads, block_bytes),
      block_bytes~,
    )
    let memory = parse(data)
    assert_eq(patch.action_count(), memory.action_count())
    assert_eq(patch.byte_size(), data.length())
    assert_eq(patch.counts().source_copy, 2)
    assert_eq(patch.counts().target_copy, 1)
    assert_eq(patch.info().metadata.to_owned(), metadata)
    let output = @buffer.Buffer::Buffer()
    patch.apply_to(
      measured_source(old, source_reads, block_bytes),
      memory_store(output, block_bytes),
      block_bytes~,
    )
    assert_eq(output.to_bytes(), expected)
    assert_true(patch_reads.all(count => count > 0 && count <= block_bytes))
    assert_true(source_reads.all(count => count > 0 && count <= block_bytes))
  }
}

///|
test "a streaming source that short reads aborts while scanning the patch" {
  let data = encode(signature(b"hello"[:]), signature(b"hello"[:]), [
    SourceRead(5UL),
  ])
  let stable = Source::from_bytes(data)
  let short : Source = {
    size: stable.size,
    read: (at, count) => {
      if at == 8UL {
        (stable.read)(at, count - 1)
      } else {
        (stable.read)(at, count)
      }
    },
  }
  let result : Result[PatchStream, BpsError] = Ok(
    open_patch(short, block_bytes=4),
  ) catch {
    err => Err(err)
  }
  assert_true(result is Err(Io(_)))
}

///|
test "stream validation applies action budget and verifies the exact footer boundary" {
  let invalid = seal_fixture(
    b"BPS1\x80\x80\x80\x80\x00\x00\x00\x00\x00\x00\x00\x00"[:],
  )
  let malformed : Result[PatchStream, BpsError] = Ok(
    open_patch(Source::from_bytes(invalid), block_bytes=2),
  ) catch {
    err => Err(err)
  }
  assert_true(malformed is Err(Invalid(7, _)))
  let actual = encode(signature(b"a"[:]), signature(b"a"[:]), [SourceRead(1UL)])
  let limits = { ..Limits::default(), actions: 0, }
  let limited : Result[PatchStream, BpsError] = Ok(
    open_patch(Source::from_bytes(actual), limits~),
  ) catch {
    err => Err(err)
  }
  assert_true(limited is Err(Limit(_)))
}

///|
test "stream validates 64-bit declared images without allocating source or target" {
  let source_signature = { size: 6UL << 30, crc: 0x12345678U, }
  let target_signature = { size: 5UL << 30, crc: 0x87654321U, }
  let data = encode(source_signature, target_signature, [
    SourceCopy(1UL << 30, 5UL << 30),
  ])
  let patch = open_patch(Source::from_bytes(data), block_bytes=3)
  assert_eq(patch.info().source_size, 6UL << 30)
  assert_eq(patch.info().target_size, 5UL << 30)
  assert_eq(patch.action_count(), 1)
}

///|
test "stream patch read cap does not shrink source and target blocks" {
  let source = b"ABCDEFGHIJKLMNOPQRST"
  let literal = b"literal-part"
  let expected = b"ABCDEFGHIJKLMNOPQRSTliteral-partABCDEFGHIJKLMNOPQRST"
  let commands = [
    SourceRead(20UL),
    TargetRead(literal[:]),
    TargetCopy(0UL, 20UL),
  ]
  let data = encode(signature(source[:]), signature(expected[:]), commands[:])
  let patch_reads = []
  let source_reads = []
  let writes = []
  let patch = open_patch(measured_source(data, patch_reads, 3), block_bytes=3)
  let output = @buffer.Buffer::Buffer()
  let base = memory_store(output, 8)
  let target : TargetStore = {
    read: base.read,
    append: bytes => {
      writes.push(bytes.length())
      (base.append)(bytes)
    },
  }
  patch.apply_to(
    measured_source(source, source_reads, 8),
    target,
    block_bytes=8,
  )
  assert_eq(output.to_bytes(), expected)
  assert_true(patch_reads.all(count => count > 0 && count <= 3))
  assert_eq(source_reads, [8, 8, 4, 8, 8, 4])
  assert_eq(writes, [8, 8, 4, 8, 4, 8, 8, 4])
}
