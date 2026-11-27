// Whole-picture byte-exact checks for the 10- and 12-bit 4:2:0 fixtures.
// deep_golden.mbt comes from the REAL upstream Go decoder; the MoonBit path
// must reproduce every big-endian 16-bit sample of Y, Cb and Cr.

///|
fn same_bytes(actual : FixedArray[Byte], expected : BytesView) -> Bool {
  if actual.length() != expected.length() {
    return false
  }
  for i in 0..<actual.length() {
    if actual[i] != expected[i] {
      return false
    }
  }
  true
}

///|
test "decode_i_frame reproduces upstream 10-bit and 12-bit YUV" {
  for c in @decode.deep_frame_cases {
    let au = @hevc.parse_access_unit(c.stream, [], 4, true)
    assert_eq(au.sps.chroma_format_idc, 1)
    assert_eq(au.sps.bit_depth_luma, c.bit_depth_luma)
    assert_eq(au.sps.bit_depth_chroma, c.bit_depth_chroma)
    let frame = match @decode.decode_i_frame(au.sps, au.pps, au) {
      Ok(f) => f
      Err(_) => fail("\{c.name}: decode_i_frame failed")
    }
    assert_eq(frame.width, c.width.to_int64())
    assert_eq(frame.height, c.height.to_int64())
    assert_eq(frame.bytes_per_sample(), 2)
    let luma = c.width * c.height * 2
    let chroma = (c.width + 1) / 2 * ((c.height + 1) / 2) * 2
    assert_true(same_bytes(frame.y, c.yuv[:luma]))
    assert_true(same_bytes(frame.u, c.yuv[luma:luma + chroma]))
    assert_true(same_bytes(frame.v, c.yuv[luma + chroma:]))
  }
}
