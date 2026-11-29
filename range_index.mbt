///|
priv struct PatchIndex {
  patch : Patch
  ends : FixedArray[UInt64]
}

///|
fn PatchIndex::new(patch : Patch) -> PatchIndex {
  let mut position = 0UL
  let ends = FixedArray::makei(patch.actions.length(), index => {
    position += patch.actions[index].length
    position
  })
  { patch, ends, }
}

///|
priv struct Segment {
  start : UInt64
  end : UInt64
  action : WireAction
}

///|
fn PatchIndex::find(self : PatchIndex, offset : UInt64) -> Segment {
  let mut low = 0
  let mut high = self.ends.length()
  while low < high {
    let middle = low + (high - low) / 2
    if self.ends[middle] <= offset {
      low = middle + 1
    } else {
      high = middle
    }
  }
  {
    start: if low == 0 {
      0UL
    } else {
      self.ends[low - 1]
    },
    end: self.ends[low],
    action: self.patch.actions[low],
  }
}

///|
fn shorter(left : UInt64, right : UInt64) -> UInt64 {
  if left < right {
    left
  } else {
    right
  }
}
