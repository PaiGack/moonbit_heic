///|
/// The one-way door from `Int64` sizes to the 32-bit `Int` that MoonBit's
/// arrays and `FixedArray::make` are indexed with. Reporting `Overflow`
/// instead of an unchecked `Int64::to_int()` is what stops a picture too large
/// to allocate from wrapping into a negative index — the bug this package was
/// originally created for. Carrying sizes as `Int64` fixed the arithmetic; it
/// did not widen the `Int` that indexes memory.
pub fn narrow(value : Int64) -> Int32 raise Overflow {
  if value > int_max || value < int_min {
    raise Overflow
  }
  value.to_int()
}

///|
/// `1 << bits` as a mask, computed in 64 bits so `bits = 31` is a positive
/// mask instead of MoonBit's negative `Int`. A shift the 64-bit carrier
/// cannot hold is reported rather than producing a garbage mask.
pub fn bit_mask(bits : Int32) -> Int64 raise Overflow {
  guard bits >= 0 && bits <= 62 else { raise Overflow }
  (1L << bits) - 1L
}

///|
/// Shift left with the shift amount checked. MoonBit's `<<` on an out-of-range
/// count is not the 64-bit widening upstream Go gets for free; refuse it.
pub fn shl(value : Int64, bits : Int32) -> Int64 raise Overflow {
  guard bits >= 0 && bits <= 63 else { raise Overflow }
  value << bits
}
