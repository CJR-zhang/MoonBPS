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
/// Apply a parsed patch to an empty staging store. Commit it only on success.
/// Both the source scan and the replay use at most block_bytes per callback.
pub fn apply_to(
  patch : Patch,
  source : Source,
  target : TargetStore,
  block_bytes~ : Int32 = default_block_bytes,
) -> Unit raise BpsError {
  check_block_size(block_bytes)
  let info = patch.info
  guard source.size == info.source_size else {
    raise SourceSize(info.source_size, source.size)
  }
  let actual_source_crc = source.checksum(block_bytes~)
  guard actual_source_crc == info.source_crc else {
    raise SourceCrc(info.source_crc, actual_source_crc)
  }

  let mut position = 0UL
  let mut target_crc = Crc32::new()
  for action in patch.actions {
    let length = action_length(action)
    let mut done = 0UL
    while done < length {
      let count = block_length(length - done, block_bytes)
      let chunk = match action {
        SourceRead(_) =>
          read_exact(source.read, "source", position + done, count)[:]
        SourceCopy(offset, _) =>
          read_exact(source.read, "source", offset + done, count)[:]
        TargetRead(literal) => literal[done.to_int():done.to_int() + count]
        TargetCopy(offset, _) => {
          // The cursor trails the output by a constant positive distance.
          let distance = position - offset
          let seed_count = block_length(distance, count)
          let seed = read_exact(
            target.read,
            "target history",
            offset + done,
            seed_count,
          )
          if seed_count == count {
            seed[:]
          } else {
            Bytes::makei(count, i => seed[i % seed_count])[:]
          }
        }
      }
      target_crc = target_crc.update(chunk)
      append_block(target, chunk)
      done += count.to_uint64()
    }
    position += length
  }
  let actual_target_crc = target_crc.value()
  guard actual_target_crc == info.target_crc else {
    raise TargetCrc(info.target_crc, actual_target_crc)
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
  // The same replay path powers file backed hosts and in-memory callers.
  let output = @buffer.Buffer::Buffer(
    size_hint=block_length(patch.info.target_size, default_block_bytes),
  )
  let target : TargetStore = {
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
  apply_to(patch, Source::from_bytes(source), target, block_bytes~)
  output.to_bytes()
}
