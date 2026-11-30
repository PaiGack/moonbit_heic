// 10-bit samples use the same H.273 limited-range constants as 8-bit ones,
// just scaled by 4, and the RGB result fills the 16-bit container.

///|
fn be16(data : Bytes, i : Int32) -> Int32 {
  (data[i].to_int() << 8) | data[i + 1].to_int()
}

///|
fn grey_plane(v : Int32, n : Int32) -> Bytes {
  let out = FixedArray::make(n * 2, b'\x00')
  for i in 0..<n {
    out[i * 2] = (v >> 8).to_byte()
    out[i * 2 + 1] = (v & 0xFF).to_byte()
  }
  Bytes::from_array(out)
}

///|
test "10-bit limited-range grey, black and white become 16-bit RGBA" {
  // 10-bit is the H.273 limited-range constants scaled by 4; the description
  // is spelled out rather than defaulted so the assertion keeps testing the
  // limited-range arithmetic instead of whatever the no-nclx default is.
  let desc = @color.ColorDescription::new(1, 1, false)
  let y = grey_plane(512, 4)
  let c = grey_plane(512, 2)
  let grey = @color.yuv420p_to_rgba16(desc, y, c, c, 2, 2, 10, 10)
  assert_eq(grey.width, 2L)
  assert_eq(grey.height, 2L)
  assert_eq(grey.data.length(), 2 * 2 * 8)
  for i in 0..<4 {
    let o = i * 8
    assert_eq(be16(grey.data, o), 33516)
    assert_eq(be16(grey.data, o + 2), 33516)
    assert_eq(be16(grey.data, o + 4), 33516)
    assert_eq(be16(grey.data, o + 6), 65535)
  }
  let black = @color.yuv420p_to_rgba16(
    desc,
    grey_plane(64, 4),
    c,
    c,
    2,
    2,
    10,
    10,
  )
  assert_eq(be16(black.data, 0), 0)
  let white = @color.yuv420p_to_rgba16(
    desc,
    grey_plane(940, 4),
    c,
    c,
    2,
    2,
    10,
    10,
  )
  assert_eq(be16(white.data, 0), 65535)
}

///|
/// bit_depth_luma and bit_depth_chroma are independent in 7.4.3.2.
test "a 10-bit luma plane accepts 8-bit chroma" {
  let desc = @color.ColorDescription::new(1, 1, false)
  let y = grey_plane(512, 4)
  let c = b"\x80\x80"
  let grey = @color.yuv420p_to_rgba16(desc, y, c, c, 2, 2, 10, 8)
  assert_eq(be16(grey.data, 0), 33516)
  assert_eq(be16(grey.data, 2), 33516)
}

///|
test "16-bit alpha is composited, then rounded to 8-bit JPEG samples" {
  let desc = @color.ColorDescription::new(1, 1, false)
  let y = grey_plane(512, 1)
  let c = grey_plane(512, 1)
  let grey = @color.yuv420p_to_rgba16(desc, y, c, c, 1, 1, 10, 10)
  let alpha = grey_plane(1023, 1)
  let with_alpha = @color.apply_alpha16(grey, alpha, 10)
  assert_eq(be16(with_alpha.data, 6), 65535)
  let eight = with_alpha.to_rgba8()
  assert_eq(eight.data[0], 130)
  assert_eq(eight.data[3], 255)
}

///|
test "16-bit monochrome scales without Int32 overflow" {
  let desc = @color.ColorDescription::new(1, 1, true)
  // Full-range 16-bit mono at 40000: the old Int32 `yv * 65535` wrapped
  // negative and wrote a wrong grey value.
  let y = grey_plane(40000, 1)
  let grey = @color.yuv420p_to_rgba16(
    desc,
    y,
    b"",
    b"",
    1,
    1,
    16,
    16,
    sub_x=0,
    sub_y=0,
  )
  let g = be16(grey.data, 0)
  assert_true(g > 30000)
  assert_true(g <= 65535)
  assert_eq(be16(grey.data, 2), g)
  assert_eq(be16(grey.data, 4), g)
}
