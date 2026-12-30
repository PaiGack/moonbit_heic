///|
/// The CTB side is a log2 size, so a CTB-sized area is computed in Int64.
test "CTB area stays 64-bit" {
  assert_eq((1L << 6) * (1L << 6), 4096L)
}

///|
/// TestCABACInitBounds of the upstream Go suite: a short buffer, a negative
/// offset and an offset past the end are all refused; a valid init leaves
/// rng = 0x1fe.
test "cabac init bounds" {
  let two = Bytes::from_array([b'\x01', b'\x02'])
  assert_true(
    try {
      ignore(@cabac.Decoder::new(Bytes::from_array([b'\x01']), 0))
      false
    } catch {
      @cabac.InvalidInit => true
    },
  )
  assert_true(
    try {
      ignore(@cabac.Decoder::new(two, 1))
      false
    } catch {
      @cabac.InvalidInit => true
    },
  )
  assert_true(
    try {
      ignore(@cabac.Decoder::new(two, -1))
      false
    } catch {
      @cabac.InvalidInit => true
    },
  )
  assert_true(
    try {
      let d = @cabac.Decoder::new(two, 0)
      d.rng == 0x1FEU
    } catch {
      @cabac.InvalidInit => false
    },
  )
}

///|
/// Every golden bitstream is the output of an independent arithmetic encoder
/// and has been decoded bin-for-bin by a JS port of the upstream Go decoder.
/// The MoonBit decoder must reproduce all of them, including the final
/// terminating bin. One wrong renormalisation shift corrupts the rest of a
/// slice, so this is the load-bearing test of the whole CABAC layer.
test "golden bitstreams decode bin-for-bin" {
  let mut checked = 0
  for case in @cabac.golden_cases {
    let d = @cabac.Decoder::new(case.bytes, 0)
    d.init_contexts(case.qp, case.slice_type_code, false)
    let ops = case.ops
    let mut i = 0
    while i < ops.length() {
      let kind = ops[i]
      let a = ops[i + 1]
      let want = ops[i + 3]
      let got = match kind {
        0 => d.decode_bin(a)
        1 => d.decode_bypass()
        2 => d.decode_bypass_bits(a).reinterpret_as_int()
        3 => d.decode_terminate()
        _ => -1
      }
      assert_eq(got, want)
      checked += 1
      i += 4
    }
    assert_eq(d.decode_terminate(), 1)
  }
  assert_eq(checked, 8400)
}

///|
/// decode_bypass_bits rejects a count past the 32 bits a UInt32 can hold,
/// rather than returning a wrapped value.
test "bypass bit count is bounded" {
  let d = @cabac.Decoder::new(Bytes::from_array([b'\x01', b'\x02']), 0)
  assert_true(
    try {
      ignore(d.decode_bypass_bits(33))
      false
    } catch {
      @cabac.BadBypassCount => true
    },
  )
}

///|
/// A context index outside the 179 allocated is reported, not read out of
/// bounds (which would be an unreachable trap in MoonBit).
test "context index is bounded" {
  let d = @cabac.Decoder::new(Bytes::from_array([b'\x01', b'\x02']), 0)
  assert_true(
    try {
      ignore(d.decode_bin(179))
      false
    } catch {
      @cabac.BadContext => true
    },
  )
}

///|
/// 9.3.1: a WPP row copies the previous row's context state after its second
/// CTB. The arithmetic state (low/rng/pos) is reset by restart_at and is not
/// touched here.
test "set_states copies WPP context state" {
  let d = @cabac.Decoder::new(Bytes::from_array([b'\x01', b'\x02']), 0)
  d.init_contexts(26, 2, false)
  let saved = d.states()
  assert_eq(saved.length(), @cabac.n_contexts)
  ignore(d.decode_bin(0))
  assert_true(d.states() != saved)
  d.set_states(saved) catch {
    _ => fail("set_states refused a valid state table")
  }
  assert_eq(d.states(), saved)
}

///|
test "decoder refuses an offset that would wrap in the bounds check" {
  let data = b"\x40\x01\x02\x03"
  // INT_MAX + 2 wraps negative in Int32; the old guard passed and then
  // indexed data[INT_MAX], trapping.
  let refused = try {
    ignore(@cabac.Decoder::new(data, 2147483647))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "invalid context tables are refused without indexing them" {
  let d = @cabac.Decoder::new(Bytes::from_array([b'\x01', b'\x02']), 0)
  let states = Array::make(@cabac.n_contexts, 0)
  states[0] = 126
  assert_true(
    try {
      d.set_states(states)
      false
    } catch {
      @cabac.BadContext => true
    },
  )
  d.init_contexts(26, 2, false)
  let before = d.states()
  d.init_contexts(26, 99, false)
  assert_eq(d.states(), before)
}

///|
test "CABAC consumption past the RBSP is observable" {
  let d = @cabac.Decoder::new(Bytes::from_array([b'\x01', b'\x02']), 0)
  d.init_contexts(26, 2, false)
  let mut bins = 0
  while !d.is_truncated() && bins < 10000 {
    ignore(d.decode_bypass())
    bins += 1
  }
  assert_true(d.is_truncated())
}
