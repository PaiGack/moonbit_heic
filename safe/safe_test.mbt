///|
/// Run `f` and report whether it raised `@safe.Overflow` rather than some
/// other error.
fn raises(f : () -> Unit raise @safe.Overflow) -> Bool {
  try {
    f()
    false
  } catch {
    @safe.Overflow => true
  }
}

///|
/// `Int64` arithmetic no longer needs a wrapper: the plain operators are the
/// contract. These counterexamples pin down what the 32-bit version used to
/// do, so nobody reintroduces an `Int` size by accident.
test "Int64 arithmetic does not wrap at 2^31" {
  assert_eq(100000L * 100000L, 10000000000L)
  assert_eq(100000 * 100000, 1410065408)
  assert_eq(2147483647L + 1L, 2147483648L)
  assert_eq(2147483647 + 1, -2147483648)
  assert_eq(-2147483648L - 1L, -2147483649L)
  assert_eq(46341L * 46341L, 2147488281L)
  assert_eq(-1L * 9223372036854775807L, -9223372036854775807L)
}

///|
test "@safe.narrow keeps the full 32-bit range" {
  assert_eq(@safe.narrow(@safe.int_max), 2147483647)
  assert_eq(@safe.narrow(@safe.int_min), -2147483648)
  assert_eq(@safe.narrow(0L), 0)
}

///|
test "@safe.narrow reports overflow just past the range" {
  for value in [2147483648L, -2147483649L, 1L << 40, -(1L << 40)] {
    assert_true(
      raises(fn() raise @safe.Overflow { ignore(@safe.narrow(value)) }),
    )
  }
}

///|
/// A CTB-sized allocation must be refused before the size becomes a negative
/// array index. This is the boundary `Int64` alone cannot guard.
test "@safe.narrow refuses an allocation size past 2^31" {
  // 50000 * 50000 * 4 fits in Int64 but not in an Int allocation index.
  let out_size = 50000L * 50000L * 4L
  assert_eq(out_size, 10000000000L)
  assert_true(
    raises(fn() raise @safe.Overflow { ignore(@safe.narrow(out_size)) }),
  )
}

///|
test "@safe.div_ceil rounds up like upstream (a+b-1)/b" {
  assert_eq(@safe.div_ceil(0L, 4L), 0L)
  assert_eq(@safe.div_ceil(1L, 4L), 1L)
  assert_eq(@safe.div_ceil(4L, 4L), 1L)
  assert_eq(@safe.div_ceil(5L, 4L), 2L)
  // The sum never wraps, so huge operands are fine.
  assert_eq(@safe.div_ceil(9223372036854775807L, 2L), 4611686018427387904L)
  assert_true(
    raises(fn() raise @safe.Overflow { ignore(@safe.div_ceil(1L, 0L)) }),
  )
  assert_true(
    raises(fn() raise @safe.Overflow { ignore(@safe.div_ceil(-1L, 4L)) }),
  )
}

///|
test "@safe.bit_mask covers the 31-bit case Go gets for free" {
  assert_eq(@safe.bit_mask(0), 0L)
  assert_eq(@safe.bit_mask(1), 1L)
  assert_eq(@safe.bit_mask(8), 255L)
  assert_eq(@safe.bit_mask(30), 1073741823L)
  // `1 << 31` is negative as an Int; the mask must not be.
  assert_eq(@safe.bit_mask(31), 2147483647L)
  assert_eq(@safe.bit_mask(32), 4294967295L)
  assert_true(raises(fn() raise @safe.Overflow { ignore(@safe.bit_mask(63)) }))
  assert_true(raises(fn() raise @safe.Overflow { ignore(@safe.bit_mask(-1)) }))
}

///|
test "@safe.shl agrees with the 64-bit reading" {
  assert_eq(@safe.shl(1L, 0), 1L)
  assert_eq(@safe.shl(1L, 30), 1073741824L)
  assert_eq(@safe.shl(1L, 31), 2147483648L)
  assert_eq(@safe.shl(1L, 63), -9223372036854775808L)
  assert_true(raises(fn() raise @safe.Overflow { ignore(@safe.shl(1L, 64)) }))
  assert_true(raises(fn() raise @safe.Overflow { ignore(@safe.shl(1L, -1)) }))
}
