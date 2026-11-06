///|
/// A size or shift that cannot be represented where it is headed: an `Int64`
/// size that will not fit the 32-bit `Int` allocation index, a zero or
/// negative divisor, a shift amount the 64-bit carrier cannot hold.
///
/// This is the part `Int64` did not remove. Carrying sizes as `Int64` fixed
/// the arithmetic — no wrap mid-expression — but MoonBit's `Int` is still 32
/// bits and is what arrays are indexed with. Everything left in this package
/// is about that boundary, and about refusing bad input at it.
pub(all) suberror Overflow

///|
/// Widest value a 32-bit `Int` survives a round trip through.
pub let int_max : Int64 = 2147483647L

///|
/// Narrowest value a 32-bit `Int` survives a round trip through.
pub let int_min : Int64 = -2147483648L
