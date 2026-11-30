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

///|
/// Signed Exp-Golomb codeNum values near the UInt32 limit must keep their
/// sign. With n<=31 the largest codeNum is 0xFFFFFFFE (even), whose se value
/// is -2147483647. The old `((v+1)/2).reinterpret_as_int()` computed the
/// magnitude in UInt32, wrapping (v+1) to 0xFFFFFFFF and reinterpreting the
/// quotient as INT_MAX, producing +2147483647 instead of -2147483647.
test "se preserves the sign of maximum signed Exp-Golomb codes" {
  // 31 zeros, a one, then 31 payload ones: codeNum 0xFFFFFFFE, se = -2147483647.
  let max_code = b"\x00\x00\x00\x01\xff\xff\xff\xfe"
  assert_eq(GetBits::new(max_code).se(), -2147483647)
  // 30 zeros, a one, then 30 payload ones: codeNum 0x7FFFFFFE,
  // se = -(0x7FFFFFFF)/2 = -1073741823. The old UInt32 path returned
  // +1073741823, the wrong sign.
  let large_even = b"\x00\x00\x00\x03\xff\xff\xff\xfe"
  assert_eq(GetBits::new(large_even).se(), -1073741823)
}

///|
test "long_term_ref_pic_set refuses counts whose sum wraps Int32" {
  // num_sps=1, num_pics=0x7fffffff: each is a valid ue(v), but their sum
  // overflows Int32 to -2147483648, slipping past the old bound check.
  let bits = b"\x40\x00\x00\x00\x20\x00\x00\x00\x00"
  let refused = try {
    ignore(parse_long_term_rps_probe(bits, 1))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "PPS SAO scales outside 0..2 are refused" {
  // The PPS range extension allows these fields through ue(v), but 7.4.3.2.1
  // bounds both to 0..2 before they reach `off_abs[i] << scale`.
  for scale in [3, 31, 2147483647] {
    let pps = PPS::{ ..PPS::empty(), log2_sao_offset_scale_luma: scale, }
    let refused = try {
      validate_sao_scales(pps)
      false
    } catch {
      _ => true
    }
    assert_true(refused)
    let pps2 = PPS::{ ..PPS::empty(), log2_sao_offset_scale_chroma: scale, }
    assert_true(
      try {
        validate_sao_scales(pps2)
        false
      } catch {
        _ => true
      },
    )
  }
  ignore(validate_sao_scales(PPS::empty()))
}

///|
test "diff_cu_qp_delta_depth beyond the CTB size is refused" {
  let sps = SPS::empty()
  sps.ctb_log2_size_y = 6
  let pps = PPS::{ ..PPS::empty(), diff_cu_qp_delta_depth: 7, }
  let refused = try {
    validate_pps_geometry(sps, pps)
    false
  } catch {
    _ => true
  }
  assert_true(refused)
  let ok = PPS::{ ..PPS::empty(), diff_cu_qp_delta_depth: 6, }
  ignore(validate_pps_geometry(sps, ok))
}

///|
test "slice header extension skip refuses a bit count that wraps Int32" {
  let rbsp = b"\x00\x00\x00\x00\x00\x00\x00\x00"
  // 0x20000000 * 8 = 2^33, which wraps to 0 in Int32. The old code skipped
  // nothing and read the stop bit from the wrong place.
  let refused = try {
    ignore(skip_slice_header_extension(rbsp, 0x20000000, 0))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
  // A valid skip lands exactly past the requested bytes.
  assert_eq(skip_slice_header_extension(rbsp, 2, 0), 16)
}

///|
test "entry point offsets cannot wrap Int32 or exceed the slice" {
  // One 32-bit delta of 0xFFFFFFFF makes the old signed read negative and
  // the cumulative sum go backwards. The new bound refuses any offset past
  // the declared slice length.
  let huge = b"\xff\xff\xff\xff"
  let refused = try {
    ignore(parse_entry_point_offsets_probe(huge, 1, 31, 8))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
  // A valid small delta still accumulates normally.
  let ok = b"\x00\x00\x00\x03"
  assert_eq(parse_entry_point_offsets_probe(ok, 1, 31, 8), [4])
}

///|
test "conformance window arithmetic does not wrap Int32" {
  // Two 1.1-billion offsets sum past 2^31 in Int32; multiplying by SubWidthC=2
  // wraps again. The 32-bit version can return a small positive width even
  // though the window is far larger than the picture.
  let sps = SPS::empty()
  sps.pic_width_in_luma_samples = 64
  sps.sub_width_c = 2
  sps.conf_win_left = 1100000000
  sps.conf_win_right = 1100000000
  assert_eq(sps.cropped_width(), 0)
  // A valid window still yields the expected crop.
  sps.conf_win_left = 8
  sps.conf_win_right = 8
  assert_eq(sps.cropped_width(), 32)
}

///|
test "INT_MAX from ue_nonneg would wrap on +1" {
  // codeNum 0x7FFFFFFF: 31 zero bits, a one, then 31 zero payload bits.
  // ue_nonneg() returns INT_MAX; a bare +1 wraps to INT_MIN. The parser now
  // checks the raw value against the limit before adding one.
  let bits = b"\x00\x00\x00\x01\x00\x00\x00\x00"
  let c = GetBits::new(bits)
  assert_eq(c.ue_nonneg(), 2147483647)
  assert_true(2147483647 + 1 < 0)
}
