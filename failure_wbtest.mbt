///|
test "a streaming replay stops on a literal read failure and can restart with a fresh sink" {
  let old = b"source-header"
  let literal = b"new-payload"
  let data = encode(signature(old[:]), signature(b"sournew-payload"[:]), [
    SourceRead(4UL),
    TargetRead(literal[:]),
  ])
  let stable = Source::from_bytes(data)
  let mut fault_enabled = false
  let mapped : Source = {
    size: stable.size,
    read: (offset, length) => {
      // The first literal begins immediately after two one-byte tags.
      if fault_enabled && offset == 9UL && length == 3 {
        Err("injected literal read failure")
      } else {
        (stable.read)(offset, length)
      }
    },
  }
  let patch = open_patch(mapped, block_bytes=3)
  let partial = @buffer.Buffer::Buffer()
  fault_enabled = true
  let once : Result[Unit, BpsError] = Ok(
    patch.apply_to(
      Source::from_bytes(old),
      memory_store(partial, 3),
      block_bytes=3,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(once is Err(Io(_)))
  assert_eq(partial.to_bytes(), b"sour")
  fault_enabled = false
  let restored = @buffer.Buffer::Buffer()
  patch.apply_to(
    Source::from_bytes(old),
    memory_store(restored, 3),
    block_bytes=3,
  )
  assert_eq(restored.to_bytes(), b"sournew-payload")
}

///|
test "target history short reads propagate after only the completed prefix" {
  let old = b""
  let desired = b"abcabcabc"
  let data = encode(signature(old[:]), signature(desired[:]), [
    TargetRead(b"abc"[:]),
    TargetCopy(0UL, 6UL),
  ])
  let patch = open_patch(Source::from_bytes(data), block_bytes=3)
  let output = @buffer.Buffer::Buffer()
  let target : TargetStore = {
    read: (_, _) => Ok(b"ab"),
    append: bytes => {
      output.write_bytes(bytes)
      Ok(())
    },
  }
  let result : Result[Unit, BpsError] = Ok(
    patch.apply_to(Source::from_bytes(old), target),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(Io(_)))
  assert_eq(output.to_bytes(), b"abc")
}

///|
test "linear second-pass read failure leaves a patch sink without a valid footer" {
  let old = Source::from_bytes(b"")
  let plain = Source::from_bytes(b"literal bytes")
  let mut first = true
  let new : Source = {
    size: plain.size,
    read: (at, count) => {
      if first {
        first = false
        (plain.read)(at, count)
      } else {
        Err("injected write-phase read failure")
      }
    },
  }
  let staged = @buffer.Buffer::Buffer()
  let result : Result[Int32, BpsError] = Ok(
    create_linear_to(old, new, bytes => {
      staged.write_bytes(bytes)
      Ok(())
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(Io(_)))
  assert_true(staged.length() > 0 && staged.length() < 19)
  assert_true(error_for_loaded(staged.to_bytes()) is Some(Invalid(_, _)))
}

///|
test "patch, action, metadata and input size limits accept exact boundaries" {
  let source = b"ab"
  let target = b"abc"
  let metadata = b"0123456789"
  let script = [SourceRead(2UL), TargetRead(b"c"[:])]
  let size = encoded_size(
    signature(source[:]),
    signature(target[:]),
    script[:],
    metadata=metadata[:],
  )
  let limits : Limits = {
    patch_bytes: size,
    actions: 2,
    metadata_bytes: metadata.length(),
    source_bytes: 2UL,
    target_bytes: 3UL,
  }
  let bytes = encode(
    signature(source[:]),
    signature(target[:]),
    script[:],
    metadata=metadata[:],
    limits~,
  )
  assert_eq(bytes.length(), size)
  let streamed = open_patch(Source::from_bytes(bytes), limits~)
  assert_eq(streamed.action_count(), 2)
  let shrunk = [
    { ..limits, patch_bytes: size - 1, },
    { ..limits, actions: 1, },
    { ..limits, metadata_bytes: metadata.length() - 1, },
    { ..limits, source_bytes: 1UL, },
    { ..limits, target_bytes: 2UL, },
  ]
  for limits in shrunk {
    let buffered : Result[Patch, BpsError] = Ok(parse(bytes, limits~)) catch {
      e => Err(e)
    }
    let streamed : Result[PatchStream, BpsError] = Ok(
      open_patch(Source::from_bytes(bytes), limits~),
    ) catch {
      e => Err(e)
    }
    assert_true(buffered is Err(Limit(_)))
    assert_true(streamed is Err(Limit(_)))
  }
}

///|
test "a virtual range at the end of an empty target and an empty chain preserve zero length" {
  let source = b"ab"
  let left = parse(encode(signature(source[:]), signature(b""[:]), []))
  let right = parse(
    encode(signature(b""[:]), signature(b""[:]), [], metadata=b"end"[:]),
  )
  let result = parse(compose(left, right))
  let image = open_view(result, Source::from_bytes(source))
  assert_eq(image.read({ offset: 0UL, length: 0, }), b"")
  assert_eq(image.read_many([{ offset: 0UL, length: 0, }]), [b""])
  assert_eq(image.info().metadata.to_owned(), b"end")
  assert_eq(apply(result, source), b"")
  image.verify_target()
}
