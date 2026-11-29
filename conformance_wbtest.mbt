///|
priv struct CorpusRng {
  mut state : UInt32
}

///|
fn CorpusRng::next(self : CorpusRng, bound : Int32) -> Int32 {
  self.state = self.state * 1664525U + 1013904223U
  ((self.state >> 8) % bound.reinterpret_as_uint()).reinterpret_as_int()
}

///|
priv struct GeneratedScript {
  actions : Array[Action]
  output : Bytes
  metadata : Bytes
}

///|
fn generated_script(
  source : Bytes,
  rng : CorpusRng,
  steps : Int32,
) -> GeneratedScript {
  let output = []
  let actions = []
  for _ in 0..<steps {
    let size = 1 + rng.next(63)
    let opcode = rng.next(4)
    match opcode {
      0 if output.length() < source.length() => {
        let start = output.length()
        let length = block_length((source.length() - start).to_uint64(), size)
        actions.push(SourceRead(length.to_uint64()))
        for i in 0..<length {
          output.push(source[start + i])
        }
      }
      2 if source.length() > 0 => {
        let start = rng.next(source.length())
        let length = block_length((source.length() - start).to_uint64(), size)
        actions.push(SourceCopy(start.to_uint64(), length.to_uint64()))
        for i in 0..<length {
          output.push(source[start + i])
        }
      }
      3 if output.length() > 0 => {
        let ceiling = if rng.next(2) == 0 && output.length() > 3 {
          3
        } else {
          output.length()
        }
        let start = output.length() - 1 - rng.next(ceiling)
        actions.push(TargetCopy(start.to_uint64(), size.to_uint64()))
        // The oracle intentionally replays exactly one byte at a time.
        for i in 0..<size {
          output.push(output[start + i])
        }
      }
      _ => {
        let data = Bytes::makei(size, _ => rng.next(256).to_byte())
        actions.push(TargetRead(data[:]))
        for byte in data {
          output.push(byte)
        }
      }
    }
  }
  {
    actions,
    output: Bytes::from_array(output),
    metadata: Bytes::makei(rng.next(140), _ => rng.next(256).to_byte()),
  }
}

///|
fn generated_patch(
  source : Bytes,
  script : GeneratedScript,
) -> Bytes raise BpsError {
  encode(
    signature(source[:]),
    signature(script.output[:]),
    script.actions[:],
    metadata=script.metadata[:],
  )
}

///|
test "synthetic wire corpus compares both replay paths to a bytewise oracle" {
  let mut kinds_seen = 0
  for seed in 0..<30 {
    let rng : CorpusRng = { state: seed.reinterpret_as_uint(), }
    let source = Bytes::makei(144 + seed * 61, _ => rng.next(256).to_byte())
    let shape = generated_script(source, rng, 35 + seed)
    let data = generated_patch(source, shape)
    let patch = parse(data)
    let counts = patch.counts()
    if counts.source_read > 0 {
      kinds_seen = kinds_seen | 1
    }
    if counts.target_read > 0 {
      kinds_seen = kinds_seen | 2
    }
    if counts.source_copy > 0 {
      kinds_seen = kinds_seen | 4
    }
    if counts.target_copy > 0 {
      kinds_seen = kinds_seen | 8
    }
    assert_eq(patch.to_bytes(), data)
    assert_eq(patch.action_count(), shape.actions.length())
    assert_eq(patch.info().metadata.to_owned(), shape.metadata)
    let cuts = [1 + rng.next(23), 17 + rng.next(49), 129 + rng.next(991)]
    for block_bytes in cuts {
      let streamed = open_patch(Source::from_bytes(data), block_bytes~)
      let target = @buffer.Buffer::Buffer()
      streamed.apply_to(
        Source::from_bytes(source),
        memory_store(target, block_bytes),
        block_bytes~,
      )
      assert_eq(target.to_bytes(), shape.output)
      assert_eq(apply(patch, source, block_bytes~), shape.output)
    }
  }
  assert_eq(kinds_seen, 15)
}

///|
test "generated patch pairs compose and support random windows against independent byte results" {
  for seed in 0..<24 {
    let rng : CorpusRng = { state: (seed * 91 + 30).reinterpret_as_uint(), }
    let source = Bytes::makei(23 + seed * 79, _ => rng.next(256).to_byte())
    let first = generated_script(source, rng, 20 + seed)
    let second = generated_script(first.output, rng, 13 + seed)
    let upstream = parse(generated_patch(source, first))
    let downstream = parse(generated_patch(first.output, second))
    let encoded = compose(upstream, downstream)
    let fused = parse(encoded)
    let want = second.output
    assert_eq(fused.info().metadata.to_owned(), second.metadata)
    assert_eq(apply(fused, source, block_bytes=31), want)
    let view = open_view(fused, Source::from_bytes(source))
    for _ in 0..<17 {
      let at = rng.next(want.length())
      let count = block_length(
        (want.length() - at).to_uint64(),
        1 + rng.next(37),
      )
      assert_eq(
        view.read({ offset: at.to_uint64(), length: count, }),
        want[at:at + count].to_owned(),
      )
    }
    view.verify_target(window_bytes=71)
  }
}

///|
fn error_for_loaded(data : Bytes) -> BpsError? {
  try {
    ignore(parse(data))
    None
  } catch {
    error => Some(error)
  }
}

///|
fn error_for_stream(data : Bytes, block_bytes : Int32) -> BpsError? {
  try {
    ignore(open_patch(Source::from_bytes(data), block_bytes~))
    None
  } catch {
    error => Some(error)
  }
}

///|
test "all truncations and fixed bit changes agree on errors between both decoders" {
  let source = b"wide blocks exact"
  let rng : CorpusRng = { state: 704U, }
  let script = generated_script(source, rng, 6)
  let bytes = generated_patch(source, script)
  for i in 0..<bytes.length() {
    let shortened = bytes[:i].to_owned()
    let bad = error_for_loaded(shortened)
    assert_true(bad is Some(_))
    assert_true(error_for_stream(shortened, 5) == bad)
    let flipped = Bytes::makei(bytes.length(), n => {
      if n == i {
        bytes[n] ^ b'\x10'
      } else {
        bytes[n]
      }
    })
    let mutated = error_for_loaded(flipped)
    assert_true(mutated is Some(_))
    assert_true(error_for_stream(flipped, 19) == mutated)
  }
}

///|
test "checksum-valid malformed operands cannot cause a storage read into the CRC footer" {
  let bodies = [
    b"BPS1\x81\x81\x80\x82\x83\x00\x00\x00\x00\x00\x00\x00\x00", b"BPS1\x81\x81\x80\x82\x00\x00\x00\x00\x00\x00\x00\x00",
    b"BPS1\x81\x82\x80\x84\x00\x00\x00\x00\x00\x00\x00\x00", b"BPS1\x81\x81\x81\x00\x00\x00\x00\x00\x00\x00\x00",
    b"BPS1\x81\x81\x80\x83\x80\x00\x00\x00\x00\x00\x00\x00\x00", b"BPS1\x83\x81\x80\x88\x00\x00\x00\x00\x00\x00\x00\x00",
  ]
  for body in bodies {
    let input = seal_fixture(body[:])
    let result = error_for_loaded(input)
    assert_true(result is Some(Invalid(_, _)))
    assert_true(error_for_stream(input, 1) == result)
  }
}

///|
test "generators and stream writer agree on the same complete image signatures" {
  for distinct in 0..<19 {
    let rng : CorpusRng = { state: (37 + distinct).reinterpret_as_uint(), }
    let input = Bytes::makei(67 + distinct * 24, _ => rng.next(256).to_byte())
    let target = Bytes::makei(distinct * 31 + 74, i => {
      if i < input.length() && i % (13 + distinct) > 3 {
        input[i]
      } else {
        rng.next(256).to_byte()
      }
    })
    let memory = parse(create(input[:], target[:]))
    let linear = parse(
      linear_bytes(Source::from_bytes(input), Source::from_bytes(target)),
    )
    assert_eq(
      memory.info().source_signature().size,
      linear.info().source_signature().size,
    )
    assert_eq(
      memory.info().source_signature().crc,
      linear.info().source_signature().crc,
    )
    assert_eq(
      memory.info().target_signature().size,
      linear.info().target_signature().size,
    )
    assert_eq(
      memory.info().target_signature().crc,
      linear.info().target_signature().crc,
    )
    assert_eq(apply(memory, input), target)
    assert_eq(apply(linear, input), target)
  }
}
