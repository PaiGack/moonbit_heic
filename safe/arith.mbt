///|
/// Ceiling division for `Int64` sizes, matching upstream's `(a + b - 1) / b`
/// without ever forming the intermediate sum. A zero or negative divisor is
/// reported rather than trapping: a malformed dimension is refused instead of
/// silently becoming a bogus plane size.
///
/// Plain `+ - * /` on `Int64` need no wrapper — the operands are already
/// 64-bit, so those expressions cannot wrap at 2^31. What `Int64` does not
/// give you is a checked divide, and that is all this file keeps.
pub fn div_ceil(a : Int64, b : Int64) -> Int64 raise Overflow {
  guard b > 0L && a >= 0L else { raise Overflow }
  let (q, r) = (a / b, a % b)
  if r == 0L {
    q
  } else {
    q + 1L
  }
}
