///|
let crc_table : FixedArray[UInt32] = FixedArray::makei(256, index => {
  let mut value = index.reinterpret_as_uint()
  for _ in 0..<8 {
    value = (value >> 1) ^ (if (value & 1U) == 1U { 0xedb88320U } else { 0U })
  }
  value
})

///|
pub struct Crc32 {
  state : UInt32
}

///|
pub fn Crc32::new() -> Crc32 {
  { state: 0xffffffffU, }
}

///|
pub fn Crc32::update(self : Crc32, data : BytesView) -> Crc32 {
  let mut state = self.state
  for byte in data {
    let index = ((state ^ byte.to_uint()) & 255U).reinterpret_as_int()
    state = crc_table[index] ^ (state >> 8)
  }
  { state, }
}

///|
pub fn Crc32::value(self : Crc32) -> UInt32 {
  self.state ^ 0xffffffffU
}

///|
pub fn crc32(data : BytesView) -> UInt32 {
  Crc32::new().update(data).value()
}
