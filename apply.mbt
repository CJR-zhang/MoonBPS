///|
pub let memory_target_limit : Int32 = 128 * 1024 * 1024

///|
fn append_block(target : TargetStore, bytes : BytesView) -> Unit raise BpsError {
  match (target.append)(bytes) {
    Ok(_) => ()
    Err(detail) => raise Io("target write: \{detail}")
  }
}

///|
fn action_length(action : Action) -> UInt64 {
  match action {
    SourceRead(length) | SourceCopy(_, length) | TargetCopy(_, length) => length
    TargetRead(bytes) => bytes.length().to_uint64()
  }
}

///|
priv enum ReplayBacking {
  FromSource(UInt64)
  FromPatch(UInt64)
  FromLiteral(BytesView)
  FromHistory(UInt64)
}

///|
priv struct ReplayCommand {
  backing : ReplayBacking
  length : UInt64
}

///|
fn WireAction::replay(self : WireAction) -> ReplayCommand {
  let backing = match self.opcode {
    ReadSource | CopySource => FromSource(self.offset)
    ReadLiteral => FromPatch(self.offset)
    CopyTarget => FromHistory(self.offset)
  }
  { backing, length: self.length, }
}

///|
fn check_base(
  info : PatchInfo,
  source : Source,
  block_bytes : Int32,
) -> Unit raise BpsError {
  guard source.size == info.source_size else {
    raise SourceSize(info.source_size, source.size)
  }
  let actual = source.checksum(block_bytes~)
  guard actual == info.source_crc else {
    raise SourceCrc(info.source_crc, actual)
  }
}

///|
fn check_target_crc(expected : UInt32, actual : UInt32) -> Unit raise BpsError {
  guard actual == expected else { raise TargetCrc(expected, actual) }
}

///|
fn read_history(
  target : TargetStore,
  offset : UInt64,
  distance : UInt64,
  count : Int32,
) -> BytesView raise BpsError {
  // A constant positive lag makes overlap periodic within a block.
  let seed_count = block_length(distance, count)
  let seed = read_exact(target.read, "target history", offset, seed_count)
  if seed_count == count {
    seed[:]
  } else {
    Bytes::makei(count, i => seed[i % seed_count])[:]
  }
}

///|
fn replay_body(
  source : Source,
  target : TargetStore,
  block_bytes : Int32,
  next : () -> ReplayCommand? raise BpsError,
  literal : (UInt64, Int32) -> BytesView raise BpsError,
) -> UInt32 raise BpsError {
  let mut position = 0UL
  let mut target_crc = Crc32::new()
  while next() is Some(command) {
    let mut done = 0UL
    while done < command.length {
      let count = block_length(command.length - done, block_bytes)
      let chunk = match command.backing {
        FromSource(at) => read_exact(source.read, "source", at + done, count)[:]
        FromPatch(at) => literal(at + done, count)
        FromLiteral(bytes) => bytes[done.to_int():done.to_int() + count]
        FromHistory(at) => read_history(target, at + done, position - at, count)
      }
      target_crc = target_crc.update(chunk)
      append_block(target, chunk)
      done += count.to_uint64()
    }
    position += command.length
  }
  target_crc.value()
}

///|
fn run_replay(
  info : PatchInfo,
  source : Source,
  target : TargetStore,
  block_bytes : Int32,
  next : () -> ReplayCommand? raise BpsError,
  literal : (UInt64, Int32) -> BytesView raise BpsError,
) -> Unit raise BpsError {
  check_base(info, source, block_bytes)
  let actual_target = replay_body(source, target, block_bytes, next, literal)
  check_target_crc(info.target_crc, actual_target)
}

///|
/// Apply a parsed patch to an empty staging store. Commit it only on success.
/// Both the source scan and the replay use at most block_bytes per callback.
pub fn apply_to(
  patch : Patch,
  source : Source,
  target : TargetStore,
  block_bytes~ : Int32 = default_block_bytes,
) -> Unit raise BpsError {
  check_block_size(block_bytes)
  let mut index = 0
  run_replay(
    patch.info,
    source,
    target,
    block_bytes,
    () => {
      let next = patch.actions.get(index)
      index += 1
      next.map(action => action.replay())
    },
    (at, count) => patch.bytes[at.to_int():at.to_int() + count],
  )
}

///|
fn buffer_target(output : @buffer.Buffer) -> TargetStore {
  {
    read: (at, count) => {
      let written = output.view()
      if at <= written.length().to_uint64() &&
        count <= written.length() - at.to_int() {
        let offset = at.to_int()
        Ok(Bytes::makei(count, i => written[offset + i]))
      } else {
        Err("memory target read exceeds written history")
      }
    },
    append: data => {
      output.write_bytes(data)
      Ok(())
    },
  }
}

///|
pub fn apply(
  patch : Patch,
  source : Bytes,
  block_bytes~ : Int32 = default_block_bytes,
  max_target_bytes~ : Int32 = memory_target_limit,
) -> Bytes raise BpsError {
  guard max_target_bytes >= 0 &&
    patch.info.target_size <= max_target_bytes.to_uint64() else {
    raise Limit("in-memory target budget exceeded")
  }
  let output = @buffer.Buffer::Buffer(
    size_hint=block_length(patch.info.target_size, default_block_bytes),
  )
  apply_to(
    patch,
    Source::from_bytes(source),
    buffer_target(output),
    block_bytes~,
  )
  output.to_bytes()
}
