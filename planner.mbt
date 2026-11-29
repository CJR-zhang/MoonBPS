///|
pub(all) struct PlannerOptions {
  index_bits : Int32
  source_stride : Int32
  input_bytes : Int32
}

///|
pub fn PlannerOptions::default() -> PlannerOptions {
  { index_bits: 16, source_stride: 1, input_bytes: 64 * 1024 * 1024, }
}

///|
priv struct MatchIndex {
  slots : FixedArray[Int32]
  shift : Int32
}

///|
fn MatchIndex::make(bits : Int32) -> MatchIndex {
  { slots: FixedArray::make(2 << bits, -1), shift: 32 - bits, }
}

///|
fn MatchIndex::key(self : MatchIndex, bytes : BytesView, at : Int32) -> Int32 {
  let word = read_u32_le(bytes, at)
  ((word * 0x9e3779b1U) >> self.shift).reinterpret_as_int() << 1
}

///|
fn MatchIndex::remember(
  self : MatchIndex,
  bytes : BytesView,
  at : Int32,
) -> Unit {
  let key = self.key(bytes, at)
  self.slots[key + 1] = self.slots[key]
  self.slots[key] = at
}

///|
priv struct Pick {
  action : Action
  length : Int32
  gain : Int32
}

///|
fn common_prefix(
  left : BytesView,
  l : Int32,
  right : BytesView,
  r : Int32,
) -> Int32 {
  let end = block_length((left.length() - l).to_uint64(), right.length() - r)
  let mut length = 0
  while length < end && left[l + length] == right[r + length] {
    length += 1
  }
  length
}

///|
fn consider(
  best : Pick?,
  action : Action,
  length : Int32,
  extra : Int32,
) -> Pick? {
  if length == 0 {
    return best
  }
  let gain = length - split_number_size((length - 1).to_uint64(), 2) - extra
  if gain <= 0 || (best is Some(prior) && prior.gain >= gain) {
    best
  } else {
    Some({ action, length, gain, })
  }
}

///|
fn indexed_matches(
  index : MatchIndex,
  history : BytesView,
  output : BytesView,
  pos : Int32,
  cursor : UInt64,
  is_target : Bool,
  previous : Pick?,
) -> Pick? {
  let mut best = previous
  let key = index.key(output, pos)
  for slot in key..<(key + 2) {
    let at = index.slots[slot]
    if at < 0 {
      continue
    }
    let length = common_prefix(history, at, output, pos)
    if length < 4 {
      continue
    }
    let offset = at.to_uint64()
    let delta_width = split_number_size(offset_distance(cursor, offset), 1)
    if is_target {
      best = consider(
        best,
        TargetCopy(offset, length.to_uint64()),
        length,
        delta_width,
      )
    } else {
      best = consider(
        best,
        SourceCopy(offset, length.to_uint64()),
        length,
        delta_width,
      )
    }
  }
  best
}

///|
fn wire_action_size(
  action : Action,
  source_cursor : UInt64,
  target_cursor : UInt64,
) -> Int32 {
  let prefix = split_number_size(action_length(action) - 1UL, 2)
  match action {
    SourceRead(_) => prefix
    TargetRead(literal) => prefix + literal.length()
    SourceCopy(at, _) =>
      prefix + split_number_size(offset_distance(source_cursor, at), 1)
    TargetCopy(at, _) =>
      prefix + split_number_size(offset_distance(target_cursor, at), 1)
  }
}

///|
fn literal_plan(target : BytesView) -> Array[Action] {
  if target.length() == 0 {
    []
  } else {
    [TargetRead(target)]
  }
}

///|
/// Pick commands by byte savings. The tables have two positions per bucket.
/// Target matches may extend past the current position when the bytes repeat.
pub fn plan(
  source : BytesView,
  target : BytesView,
  options~ : PlannerOptions = PlannerOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Array[Action] raise BpsError {
  limits.check()
  guard options.index_bits >= 8 &&
    options.index_bits <= 20 &&
    options.source_stride >= 1 &&
    options.source_stride <= 65536 &&
    options.input_bytes >= 0 &&
    options.input_bytes <= 256 * 1024 * 1024 else {
    raise Limit("invalid planner options")
  }
  guard source.length() <= options.input_bytes &&
    target.length() <= options.input_bytes else {
    raise Limit("planner input byte budget exceeded")
  }
  guard source.length().to_uint64() <= limits.source_bytes else {
    raise Limit("source byte budget exceeded")
  }
  guard target.length().to_uint64() <= limits.target_bytes else {
    raise Limit("target byte budget exceeded")
  }
  if target.length() == 0 {
    return []
  }
  guard limits.actions > 0 else { raise Limit("action budget exceeded") }

  let source_index = MatchIndex::make(options.index_bits)
  let target_index = MatchIndex::make(options.index_bits)
  for at = 0; at <= source.length() - 4; at = at + options.source_stride {
    source_index.remember(source, at)
  }

  let actions : Array[Action] = []
  let mut position = 0
  let mut literal_start = 0
  let mut indexed_until = 0
  let mut source_cursor = 0UL
  let mut target_cursor = 0UL
  let mut body_bytes = 0
  let literal_bytes = wire_action_size(TargetRead(target), 0UL, 0UL)
  while position < target.length() {
    while indexed_until < position && indexed_until <= target.length() - 4 {
      target_index.remember(target, indexed_until)
      indexed_until += 1
    }
    let mut best = None
    if position < source.length() {
      let length = common_prefix(source, position, target, position)
      best = consider(best, SourceRead(length.to_uint64()), length, 0)
    }
    if position <= target.length() - 4 {
      best = indexed_matches(
        source_index, source, target, position, source_cursor, false, best,
      )
      best = indexed_matches(
        target_index, target, target, position, target_cursor, true, best,
      )
    }
    match best {
      None => position += 1
      Some(pick) => {
        let needed = if literal_start < position { 2 } else { 1 }
        if needed > limits.actions - actions.length() {
          return literal_plan(target)
        }
        if literal_start < position {
          let literal = TargetRead(target[literal_start:position])
          body_bytes += wire_action_size(literal, source_cursor, target_cursor)
          actions.push(literal)
        }
        body_bytes += wire_action_size(
          pick.action,
          source_cursor,
          target_cursor,
        )
        if body_bytes >= literal_bytes {
          return literal_plan(target)
        }
        actions.push(pick.action)
        match pick.action {
          SourceCopy(at, length) => source_cursor = at + length
          TargetCopy(at, length) => target_cursor = at + length
          _ => ()
        }
        position += pick.length
        literal_start = position
      }
    }
  }
  if literal_start < position {
    let literal = TargetRead(target[literal_start:position])
    if actions.length() >= limits.actions ||
      wire_action_size(literal, source_cursor, target_cursor) >
      literal_bytes - body_bytes {
      return literal_plan(target)
    }
    actions.push(literal)
  }
  actions
}

///|
pub fn create(
  source : BytesView,
  target : BytesView,
  metadata~ : BytesView = b""[:],
  options~ : PlannerOptions = PlannerOptions::default(),
  limits~ : Limits = Limits::default(),
) -> Bytes raise BpsError {
  guard metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  let actions = plan(source, target, options~, limits~)
  encode(signature(source), signature(target), actions[:], metadata~, limits~)
}

///|
/// Generate a patch into a bounded sink after choosing the typed actions.
pub fn create_to(
  source : BytesView,
  target : BytesView,
  append : (BytesView) -> Result[Unit, String],
  metadata~ : BytesView = b""[:],
  options~ : PlannerOptions = PlannerOptions::default(),
  limits~ : Limits = Limits::default(),
  block_bytes~ : Int32 = default_block_bytes,
) -> Int32 raise BpsError {
  guard metadata.length() <= limits.metadata_bytes else {
    raise Limit("metadata byte budget exceeded")
  }
  let actions = plan(source, target, options~, limits~)
  encode_to(
    signature(source),
    signature(target),
    actions[:],
    append,
    metadata~,
    limits~,
    block_bytes~,
  )
}
