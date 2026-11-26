///|
/// Whitebox guards for unsigned Exp-Golomb values that do not fit in Int32.

///|
/// Exp-Golomb codeNum 2^31: 31 zeroes, a one, then the 31-bit payload 1.
fn ue_int32_overflow_bits() -> Bytes {
  let bits : Array[Int32] = []
  for _ in 0..<31 {
    bits.push(0)
  }
  bits.push(1)
  for _ in 0..<30 {
    bits.push(0)
  }
  bits.push(1)
  let out : Array[Byte] = []
  let mut byte = 0
  let mut used = 0
  for bit in bits {
    byte = byte * 2 + bit
    used = used + 1
    if used == 8 {
      out.push(byte.to_byte())
      byte = 0
      used = 0
    }
  }
  if used > 0 {
    out.push((byte << (8 - used)).to_byte())
  }
  Bytes::from_array(out)
}

///|
test "ue_nonneg refuses a value that would reinterpret as negative" {
  let c = GetBits::new(ue_int32_overflow_bits())
  let refused = try {
    ignore(c.ue_nonneg())
    false
  } catch {
    Invalid => true
    _ => false
  }
  // The old code saw INT_MIN here and slipped past every `> limit` check.
  assert_true(refused)
}

///|
test "ordinary ue values still decode through ue_nonneg" {
  // codeNum 5 is 00110 (two zeroes, a one, payload 10), packed as 0x30.
  let c = GetBits::new(b"\x30\x00")
  assert_eq(c.ue_nonneg(), 5)
}
