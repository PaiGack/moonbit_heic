///|
/// The profiles this port decodes all name the same 4:2:0 toolset; sample
/// depth is a separate capability checked alongside the chroma format.
test "main and main still picture get through" {
  let tu8_sps = @hevc.split_annex_b(tu8)[1].rbsp
  let s = @hevc.parse_sps(tu8_sps)
  assert_eq(s.ptl.profile_idc, 3)
  assert_eq(s.chroma_format_idc, 1)
  assert_eq(s.bit_depth_luma, 8)
  @hevc.check_main_profile(s)
}

///|
fn refused(s : @hevc.SPS) -> (Int32, Int32, Int32)? {
  try {
    @hevc.check_main_profile(s)
    None
  } catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, bit_depth_luma~) =>
      Some((profile_idc, chroma_format_idc, bit_depth_luma))
    _ => None
  }
}

///|
test "main 10 and range extensions are in; out-of-scope shapes are named" {
  let base = @hevc.parse_sps(@hevc.split_annex_b(tu8)[1].rbsp)
  assert_eq(refused({ ..base, ptl: { ..base.ptl, profile_idc: 1, }, }), None)
  assert_eq(refused({ ..base, ptl: { ..base.ptl, profile_idc: 2, }, }), None)
  assert_eq(refused({ ..base, ptl: { ..base.ptl, profile_idc: 4, }, }), None)
  // Every depth from 8 to 16 is a supported 4:2:0 picture.
  for d in 8..<=16 {
    assert_eq(
      refused({ ..base, bit_depth_luma: d, bit_depth_chroma: d, }),
      None,
    )
  }
  // Chroma formats other than 4:2:0, a separate colour plane, depths outside
  // the 8..16 range and unknown profile ids are still refused by name.
  assert_eq(refused({ ..base, chroma_format_idc: 2, }), Some((3, 2, 8)))
  assert_eq(refused({ ..base, bit_depth_luma: 17, }), Some((3, 1, 17)))
  assert_eq(refused({ ..base, bit_depth_chroma: 7, }), Some((3, 1, 8)))
  assert_eq(refused({ ..base, separate_colour_plane: true, }), Some((3, 1, 8)))
  assert_eq(
    refused({ ..base, ptl: { ..base.ptl, profile_idc: 5, }, }),
    Some((5, 1, 8)),
  )
}

///|
test "parse_sps keeps a Main 10 stream's depth" {
  // 10bit_128x128.h265's SPS, which the upstream test set uses to cover Main
  // 10. Upstream decodes it; so does this port.
  let sps = b"\x01\x02\x20\x00\x00\x03\x00\x90\x00\x00\x03\x00\x00\x03\x00\x1e\xa0\x10\x20\x20\x4d\x96\xe9\x6f\x0b\x80\x40\x00\x00\xfa\x00\x00\x1d\x4c\x02"
  let parsed = @hevc.parse_sps(sps)
  assert_eq(parsed.ptl.profile_idc, 2)
  assert_eq(parsed.chroma_format_idc, 1)
  assert_eq(parsed.bit_depth_luma, 10)
  assert_eq(parsed.bit_depth_chroma, 10)
}

///|
test "a 4:2:2 stream is refused by its chroma format" {
  // chroma_format_idc 2, still profile 1: a stream no Main decoder may take.
  let sps = hand_sps(chroma_format=2, bit_depth=8, profile_idc=1)
  let got = try {
    ignore(@hevc.parse_sps(sps))
    None
  } catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, bit_depth_luma~) =>
      Some((profile_idc, chroma_format_idc, bit_depth_luma))
    _ => None
  }
  assert_eq(got, Some((1, 2, 8)))
}

///|
/// A 64x64 SPS with the three fields the profile gate reads set by argument.
/// Everything else is the minimum a Main stream needs.
fn hand_sps(
  chroma_format~ : Int32,
  bit_depth~ : Int32,
  profile_idc~ : Int32,
) -> Bytes {
  let bits : Array[Bool] = []
  let u = fn(v : Int32, n : Int32) {
    for i in 0..<n {
      bits.push(((v >> (n - 1 - i)) & 1) == 1)
    }
  }
  let ue = fn(v : Int32) {
    let mut n = 0
    while (v + 1) >> (n + 1) != 0 {
      n = n + 1
    }
    u(0, n)
    u(v + 1, n + 1)
  }
  u(0, 4) // sps_video_parameter_set_id
  u(0, 3) // sps_max_sub_layers_minus1
  u(1, 1) // temporal_id_nesting
  u(0, 2) // profile_space
  u(0, 1) // tier
  u(profile_idc, 5)
  u(0, 32) // compat flags
  u(1, 1) // progressive source
  u(0, 1) // interlaced source
  u(1, 1) // non-packed
  u(1, 1) // frame only
  u(0, 44) // reserved, and the constraint flags of a profile that has none
  u(60, 8) // level
  ue(0) // sps id
  ue(chroma_format)
  ue(64)
  ue(64)
  u(0, 1) // no conformance window
  ue(bit_depth - 8)
  ue(bit_depth - 8)
  ue(4) // log2_max_poc_lsb_minus4
  u(1, 1) // ordering present
  ue(1)
  ue(0)
  ue(0)
  ue(1) // log2_min_cb_size_minus3
  ue(2) // log2_diff_max_min_cb_size
  ue(0) // log2_min_tb_size_minus2
  ue(2) // log2_diff_max_min_tb_size
  ue(0)
  ue(0)
  u(0, 1) // scaling list
  u(0, 1) // amp
  u(0, 1) // sao
  u(0, 1) // pcm
  ue(0) // short term rps
  u(0, 1) // long term ref pics
  u(1, 1) // temporal mvp
  u(1, 1) // strong intra smoothing
  u(0, 1) // vui
  u(0, 1) // extension
  bits.push(true) // rbsp_stop_one_bit
  while bits.length() % 8 != 0 {
    bits.push(false)
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < bits.length() {
    let mut byte = 0
    for j in 0..<8 {
      byte = (byte << 1) | (if bits[i + j] { 1 } else { 0 })
    }
    out.push(byte.to_byte())
    i = i + 8
  }
  Bytes::from_array(out)
}
