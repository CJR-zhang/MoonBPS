///|
pub(all) struct ImageSignature {
  size : UInt64
  crc : UInt32
} derive(Eq, Hash)

///|
pub fn signature(bytes : BytesView) -> ImageSignature {
  { size: bytes.length().to_uint64(), crc: crc32(bytes), }
}

///|
priv struct EncodeCursor {
  source_size : UInt64
  target_size : UInt64
  mut position : UInt64
  mut source_offset : UInt64
  mut target_offset : UInt64
}

///|
fn EncodeCursor::new(
  source_size : UInt64,
  target_size : UInt64,
) -> EncodeCursor {
  {
    source_size,
    target_size,
    position: 0UL,
    source_offset: 0UL,
    target_offset: 0UL,
  }
}

///|
priv struct EncodedAction {
  length_code : UInt64
  opcode : UInt64
  offset : (UInt64, UInt64)?
  literal : BytesView
}

///|
fn delta_fields(cursor : UInt64, offset : UInt64) -> (UInt64, UInt64) {
  (offset_distance(cursor, offset), if offset < cursor { 1UL } else { 0UL })
}

///|
fn EncodeCursor::next(
  self : EncodeCursor,
  action : Action,
  at : Int32,
) -> EncodedAction raise BpsError {
  let length = action_length(action)
  guard length > 0UL && length <= self.target_size - self.position else {
    raise Invalid(at, "action length is outside the declared target size")
  }
  let mut offset = None
  let mut literal = b""[:]
  let opcode = match action {
    SourceRead(_) => {
      check_source_range(self.source_size, self.position, length, at)
      0UL
    }
    TargetRead(bytes) => {
      literal = bytes
      1UL
    }
    SourceCopy(at_source, _) => {
      check_source_range(self.source_size, at_source, length, at)
      offset = Some(delta_fields(self.source_offset, at_source))
      self.source_offset = at_source + length
      2UL
    }
    TargetCopy(at_target, _) => {
      check_target_history(self.position, at_target, at)
      offset = Some(delta_fields(self.target_offset, at_target))
      self.target_offset = at_target + length
      3UL
    }
  }
  self.position += length
  { length_code: length - 1UL, opcode, offset, literal, }
}

///|
fn EncodedAction::prefix_size(self : EncodedAction) -> Int32 {
  split_number_size(self.length_code, 2) +
  (match self.offset {
    Some((delta, _)) => split_number_size(delta, 1)
    None => 0
  })
}

///|
fn EncodedAction::prefix(self : EncodedAction, out : @buffer.Buffer) -> Unit {
  write_split_number(out, self.length_code, self.opcode, 2)
  if self.offset is Some((delta, flag)) {
    write_split_number(out, delta, flag, 1)
  }
}

///|
fn size_add(
  size : Int32,
  increment : Int32,
  limit : Int32,
) -> Int32 raise BpsError {
  guard increment <= limit - size else {
    raise Limit("patch byte budget exceeded")
  }
  size + increment
}

///|
fn patch_header_size(
  source : UInt64,
  target : UInt64,
  metadata : UInt64,
) -> Int32 {
  4 + number_size(source) + number_size(target) + number_size(metadata)
}

///|
/// Check the script and measure its final wire size without copying metadata
/// or literals. The supplied CRCs describe the source and target images.
pub fn encoded_size(
  source : ImageSignature,
  target : ImageSignature,
  actions : ArrayView[Action],
  metadata~ : BytesView = b""[:],
  limits~ : Limits = Limits::default(),
) -> Int32 raise BpsError {
  limits.check()
  guard source.size <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard target.size <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  guard metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  guard actions.length() <= limits.actions else {
    raise Limit("action budget exceeded")
  }
  let header = patch_header_size(
    source.size,
    target.size,
    metadata.length().to_uint64(),
  )
  let mut size = size_add(12, header, limits.patch_bytes)
  size = size_add(size, metadata.length(), limits.patch_bytes)
  let cursor = EncodeCursor::new(source.size, target.size)
  for action in actions {
    let entry = cursor.next(action, size - 12)
    size = size_add(size, entry.prefix_size(), limits.patch_bytes)
    size = size_add(size, entry.literal.length(), limits.patch_bytes)
  }
  guard cursor.position == target.size else {
    raise Invalid(size - 12, "actions do not fill the declared target size")
  }
  size
}

///|
priv struct PatchWriter {
  append : (BytesView) -> Result[Unit, String]
  block_bytes : Int32
  mut digest : Crc32
}

///|
fn PatchWriter::write(
  self : PatchWriter,
  data : BytesView,
  hash : Bool,
) -> Unit raise BpsError {
  let mut done = 0
  while done < data.length() {
    let count = block_length(
      (data.length() - done).to_uint64(),
      self.block_bytes,
    )
    let page = data[done:done + count]
    match (self.append)(page) {
      Ok(_) => ()
      Err(detail) => raise Io("patch write: \{detail}")
    }
    if hash {
      self.digest = self.digest.update(page)
    }
    done += count
  }
}

///|
fn PatchWriter::header(
  self : PatchWriter,
  source : UInt64,
  target : UInt64,
  metadata : BytesView,
) -> Int32 raise BpsError {
  let header = @buffer.Buffer::Buffer(size_hint=34)
  header.write_bytes(b"BPS1"[:])
  write_number(header, source)
  write_number(header, target)
  write_number(header, metadata.length().to_uint64())
  self.write(header.to_bytes()[:], true)
  self.write(metadata, true)
  header.length() + metadata.length()
}

///|
fn PatchWriter::footer(
  self : PatchWriter,
  source_crc : UInt32,
  target_crc : UInt32,
) -> Unit raise BpsError {
  let footer = @buffer.Buffer::Buffer(size_hint=8)
  push_u32_le(footer, source_crc)
  push_u32_le(footer, target_crc)
  self.write(footer.to_bytes()[:], true)
  footer.reset()
  push_u32_le(footer, self.digest.value())
  self.write(footer.to_bytes()[:], false)
}

///|
/// Validate before the first write. Keep actions stable while writing into
/// an unpublished sink, then publish the resulting bytes after success.
pub fn encode_to(
  source : ImageSignature,
  target : ImageSignature,
  actions : ArrayView[Action],
  append : (BytesView) -> Result[Unit, String],
  metadata~ : BytesView = b""[:],
  limits~ : Limits = Limits::default(),
  block_bytes~ : Int32 = default_block_bytes,
) -> Int32 raise BpsError {
  check_block_size(block_bytes)
  let size = encoded_size(source, target, actions, metadata~, limits~)
  let writer : PatchWriter = { append, block_bytes, digest: Crc32::new(), }
  let mut at = writer.header(source.size, target.size, metadata)
  let scratch = @buffer.Buffer::Buffer(size_hint=20)
  let cursor = EncodeCursor::new(source.size, target.size)
  for action in actions {
    let entry = cursor.next(action, at)
    scratch.reset()
    entry.prefix(scratch)
    let prefix = scratch.to_bytes()
    writer.write(prefix[:], true)
    writer.write(entry.literal, true)
    at += prefix.length() + entry.literal.length()
  }
  writer.footer(source.crc, target.crc)
  size
}

///|
pub fn encode(
  source : ImageSignature,
  target : ImageSignature,
  actions : ArrayView[Action],
  metadata~ : BytesView = b""[:],
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let output = @buffer.Buffer::Buffer()
  ignore(
    encode_to(
      source,
      target,
      actions,
      bytes => {
        output.write_bytes(bytes)
        Ok(())
      },
      metadata~,
      limits~,
    ),
  )
  output.to_bytes()
}

///|
/// Re-encode a validated script. Equivalent deltas use the canonical form.
pub fn Patch::to_bytes(
  self : Patch,
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  let { source_size, target_size, source_crc, target_crc, metadata, .. } = self.info
  encode(
    { size: source_size, crc: source_crc, },
    { size: target_size, crc: target_crc, },
    self.actions.map(action => expose_action(action, self.bytes))[:],
    metadata~,
    limits~,
  )
}
