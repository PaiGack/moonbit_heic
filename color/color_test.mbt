///|
test "BT.709 and BT.601 luma weights differ" {
  let bt709 = @color.ColorMatrix::from_matrix_coefficients(1)
  let bt601 = @color.ColorMatrix::from_matrix_coefficients(5)
  assert_eq(bt709.kr, 13933)
  assert_eq(bt601.kr, 19595)
  assert_eq(bt709.shift, @color.matrix_shift)
}

///|
test "unknown matrix coefficients are reported" {
  assert_true(
    try {
      ignore(@color.ColorMatrix::from_matrix_coefficients(0))
      false
    } catch {
      @color.UnsupportedMatrix(_) => true
      _ => false
    },
  )
}

///|
test "limited-range neutral grey stays grey" {
  // Y=126, U=V=128 in BT.709 limited range is a mid grey. Check the
  // hand-computed value: the matrix is exact, so all three channels agree.
  let m = @color.ColorMatrix::from_matrix_coefficients(1)
  let (r, g, b) = @color.yuv_to_rgb(
    @color.ColorDescription::new(1, 1, false),
    m,
    126,
    128,
    128,
  )
  assert_eq(r, g)
  assert_eq(g, b)
  assert_eq(r, 128)
}

///|
test "full-range black and white hit the rails" {
  let m = @color.ColorMatrix::from_matrix_coefficients(1)
  let d = @color.ColorDescription::new(1, 1, true)
  assert_eq(@color.yuv_to_rgb(d, m, 0, 128, 128), (0, 0, 0))
  assert_eq(@color.yuv_to_rgb(d, m, 255, 128, 128), (255, 255, 255))
}

///|
test "BT.709 primary red" {
  let m = @color.ColorMatrix::from_matrix_coefficients(1)
  let (r, g, b) = @color.yuv_to_rgb(
    @color.ColorDescription::new(1, 1, false),
    m,
    81,
    90,
    240,
  )
  assert_true(r > g + 100)
  assert_true(r > b + 100)
}

///|
test "BT.2020 and BT.709 disagree on the same sample" {
  let d709 = @color.ColorDescription::new(1, 1, false)
  let d2020 = @color.ColorDescription::new(9, 1, false)
  let m709 = @color.ColorMatrix::from_matrix_coefficients(1)
  let m2020 = @color.ColorMatrix::from_matrix_coefficients(9)
  let a = @color.yuv_to_rgb(d709, m709, 100, 80, 170)
  let b = @color.yuv_to_rgb(d2020, m2020, 100, 80, 170)
  assert_true(a != b)
}

///|
test "PQ / HLG map into SDR without going out of range" {
  for c in [0, 64, 128, 192, 255] {
    let pq = @color.apply_transfer(
      @color.ColorDescription::new(1, 16, false),
      c,
    )
    let hlg = @color.apply_transfer(
      @color.ColorDescription::new(1, 18, false),
      c,
    )
    assert_true(pq >= 0 && pq <= 255)
    assert_true(hlg >= 0 && hlg <= 255)
  }
}

///|
test "unsupported transfer is reported" {
  assert_true(
    try {
      ignore(
        @color.apply_transfer(@color.ColorDescription::new(1, 99, false), 128),
      )
      false
    } catch {
      @color.UnsupportedTransfer(_) => true
      _ => false
    },
  )
}

///|
test "4:2:0 upsampling is nearest-neighbour and deterministic" {
  // 2x2 picture: one chroma sample for the whole thing, four luma samples.
  let y = b"\x10\x20\x30\x40"
  let u = b"\x80"
  let v = b"\x80"
  let img = @color.yuv420p_to_rgba8(
    @color.ColorDescription::new(1, 1, false),
    y,
    u,
    v,
    2L,
    2L,
  )
  assert_eq(img.width, 2L)
  assert_eq(img.height, 2L)
  assert_eq(img.data.length(), 16)
  // Every pixel is opaque, and left/right differ only through luma.
  for i in 0..<4 {
    assert_eq(img.data[i * 4 + 3], b'\xFF')
  }
  let (r0, _, _, _) = img.pixel(0L, 0L)
  let (r1, _, _, _) = img.pixel(1L, 0L)
  assert_true(r1 > r0)
}

///|
test "4:4:4 and monochrome planes map without 4:2:0 upsampling" {
  // Full-range BT.709: Y=U=V=128 maps to mid-grey. With 1:1 chroma there
  // is one Cb/Cr sample per pixel, so a 2x2 picture needs four of each.
  let full = @color.ColorDescription::new(1, 1, true)
  let img = @color.yuv420p_to_rgba8(
    full,
    b"\x80\x80\x80\x80",
    b"\x80\x80\x80\x80",
    b"\x80\x80\x80\x80",
    2L,
    2L,
    sub_x=1,
    sub_y=1,
  )
  for i in 0..<4 {
    assert_eq(img.data[i * 4], img.data[i * 4 + 1])
    assert_eq(img.data[i * 4 + 1], img.data[i * 4 + 2])
  }
  // Monochrome has no chroma planes and produces gray RGB from luma alone.
  let gray = @color.yuv420p_to_rgba8(
    full,
    b"\x10\x20\x30\x40",
    b"",
    b"",
    2L,
    2L,
    sub_x=0,
    sub_y=0,
  )
  assert_eq(gray.pixel(0L, 0L).0, 16)
  assert_eq(gray.pixel(1L, 0L).0, 32)
  assert_eq(gray.pixel(0L, 1L).0, 48)
  assert_eq(gray.pixel(1L, 1L).0, 64)
}

///|
test "alpha composition replaces the alpha byte only" {
  let img = @color.yuv420p_to_rgba8(
    @color.ColorDescription::new(1, 1, false),
    b"\x80",
    b"\x80",
    b"\x80",
    1L,
    1L,
  )
  let with_alpha = @color.apply_alpha(img, b"\x40")
  assert_eq(with_alpha.pixel(0L, 0L), (130, 130, 130, 64))
}

///|
test "RGBA allocation size is computed in 64 bits" {
  // 50000 x 50000 x 4 = 1e10 bytes: a 32-bit Int wraps to 1410065408.
  // Int64 keeps the true size. The decoder never sees a picture this big:
  // the SPS bounds both dimensions to 16384, so this is only a
  // counterexample pinning why the arithmetic is Int64.
  let w = 50000L
  let h = 50000L
  let size = w * h * 4L
  assert_eq(size, 10000000000L)
  assert_eq(w.to_int() * h.to_int() * 4, 1410065408) // 32-bit counterexample
}

///|
test "a short colour plane is refused, not read past its end" {
  assert_true(
    try {
      ignore(
        @color.yuv420p_to_rgba8(
          @color.ColorDescription::new(1, 1, false),
          b"\x80",
          b"",
          b"",
          2L,
          2L,
        ),
      )
      false
    } catch {
      @color.InvalidGeometry => true
      _ => false
    },
  )
}

///|
test "to_rgba16 refuses a widened size that would wrap Int32" {
  let img : @color.Rgba8 = { width: 16384L, height: 16384L, data: b"", }
  assert_true(
    try {
      ignore(img.to_rgba16())
      false
    } catch {
      @color.InvalidGeometry => true
      _ => false
    },
  )
  let wrapped : Int32 = 16384 * 16384 * 4 * 2
  assert_eq(wrapped, -2147483648)
}

///|
/// The 8-bit BT.601 full-range path is a dedicated integer formula, not the
/// general fixed-point one. Pin it value by value against a literal
/// transcription of the formula so a change in either path is visible.
fn yuv601_full_range_reference(
  y : Int32,
  u : Int32,
  v : Int32,
) -> (Int32, Int32, Int32) {
  let clip = fn(v : Int32) -> Int32 {
    if v < 0 {
      0
    } else if v > 255 {
      255
    } else {
      v
    }
  }
  let cb = u - 128
  let cr = v - 128
  let r = clip(y + ((359 * cr + 128) >> 8))
  let g = clip(y + ((-88 * cb - 183 * cr + 128) >> 8))
  let b = clip(y + ((454 * cb + 128) >> 8))
  (r, g, b)
}

///|
test "8-bit 601 full range matches the integer formula exactly" {
  let d = @color.ColorDescription::new(6, 1, true)
  let m = @color.ColorMatrix::from_matrix_coefficients(6)
  // Black, white, neutral grey, the four saturated corners, and a few
  // mid-tone combinations that exercise both signs of Cb/Cr.
  let triples = [
    (0, 128, 128), // black
    (255, 128, 128), // white
    (126, 128, 128), // neutral mid grey
    (81, 90, 240), // saturated red
    (145, 54, 34), // saturated green
    (41, 240, 110), // saturated blue
    (16, 128, 128), // near-black luma
    (235, 128, 128), // near-white luma
    (128, 0, 0), // extreme Cb
    (128, 0, 255), // extreme Cr
    (128, 255, 255), // extreme Cb+Cr
    (200, 60, 200),
    (60, 200, 60),
    (100, 100, 100),
    (100, 160, 160),
  ]
  for t in triples {
    let (y, u, v) = t
    assert_eq(
      @color.yuv_to_rgb(d, m, y, u, v),
      yuv601_full_range_reference(y, u, v),
    )
  }
}

///|
test "8-bit 601 full range is dense: every YUV corner is the formula" {
  // Sweep a coarse cube so an accidental switch to the general path (which
  // rounds differently by up to one code value) is caught, not just probed.
  let d = @color.ColorDescription::new(6, 1, true)
  let m = @color.ColorMatrix::from_matrix_coefficients(6)
  for y in [0, 33, 128, 222, 255] {
    for u in [0, 33, 128, 222, 255] {
      for v in [0, 33, 128, 222, 255] {
        assert_eq(
          @color.yuv_to_rgb(d, m, y, u, v),
          yuv601_full_range_reference(y, u, v),
        )
      }
    }
  }
}

///|
test "the 601 integer path is clipped, never wrapped" {
  let d = @color.ColorDescription::new(6, 1, true)
  let m = @color.ColorMatrix::from_matrix_coefficients(6)
  // Y=255 with the largest Cr push would land above 255; Y=0 with the
  // largest negative push below 0. Both must clip, not wrap around.
  let (r, _, _) = @color.yuv_to_rgb(d, m, 255, 128, 255)
  assert_eq(r, 255)
  let (r2, _, _) = @color.yuv_to_rgb(d, m, 0, 128, 0)
  assert_eq(r2, 0)
}

///|
test "no-nclx default is BT.709 limited range" {
  // Pinned by measurement against libheif 1.23.7, not by reading its
  // `set_sRGB_defaults()`: an 8-bit item without `colr` decodes to BT.709
  // limited-range samples, and reading it as 601 full range costs ~16 dB on
  // every such conformance file (C001 42.13 -> 26.35, C013 43.32 -> 24.39).
  let d = @color.ColorDescription::default()
  assert_eq(d.matrix, 1)
  assert_eq(d.transfer, 1)
  assert_false(d.full_range)
  assert_eq(@color.apply_transfer(d, 200), 200)
}

///|
test "BT.709 full range does not take the 601 integer path" {
  // The dedicated path is 601-only; BT.709 must still use the general one.
  let d = @color.ColorDescription::new(1, 1, true)
  let m = @color.ColorMatrix::from_matrix_coefficients(1)
  let a = @color.yuv_to_rgb(d, m, 100, 60, 200)
  let b = yuv601_full_range_reference(100, 60, 200)
  assert_true(a != b)
}

///|
test "the 601 integer path keys off the declared matrix, not the weights" {
  // A description that says BT.709 while a BT.601 `ColorMatrix` is handed in
  // beside it must not be converted with the BT.601 full-range formula: the
  // path is chosen by what the file declares, so the two inputs cannot
  // disagree about the range silently.
  let declared709 = @color.ColorDescription::new(1, 1, true)
  let m601 = @color.ColorMatrix::from_matrix_coefficients(6)
  let m709 = @color.ColorMatrix::from_matrix_coefficients(1)
  // Same declaration, two matrices: the general path must answer differently,
  // while the 601 integer formula would answer the same for both.
  assert_true(
    @color.yuv_to_rgb(declared709, m601, 100, 60, 200) !=
    @color.yuv_to_rgb(declared709, m709, 100, 60, 200),
  )
  // Matrix 5 (BT.470BG) shares the 601 weights, so it does take the path.
  let declared5 = @color.ColorDescription::new(5, 1, true)
  assert_eq(
    @color.yuv_to_rgb(declared5, m601, 100, 60, 200),
    yuv601_full_range_reference(100, 60, 200),
  )
}

///|
test "plane16_to_8 scales deep samples to their own depth" {
  // 10-bit samples stored big-endian: 0, 512 (half), 1023 (full).
  let data = b"\x00\x00\x02\x00\x03\xff"
  assert_eq(@color.plane16_to_8(data, 10).to_array(), [0, 128, 255])
}

///|
test "apply_alpha16 requires two bytes per pixel for deep alpha" {
  let img = @color.Rgba16::{
    width: 2,
    height: 1,
    data: Bytes::from_array(Array::make(16, b'\x00')),
  }
  // A 10-bit alpha plane must carry 2*2 = 4 bytes; 2 bytes would make
  // read_be16 read past the end.
  let short = b"\x00\x00"
  assert_true(
    try {
      ignore(@color.apply_alpha16(img, short, 10))
      false
    } catch {
      _ => true
    },
  )
  let ok = b"\x00\x00\x03\xff"
  assert_true(
    try {
      ignore(@color.apply_alpha16(img, ok, 10))
      true
    } catch {
      _ => false
    },
  )
}

///|
test "apply_alpha refuses a pixel buffer shorter than its declared geometry" {
  let short8 = @color.Rgba8::{
    width: 2,
    height: 2,
    data: Bytes::from_array(Array::make(4, b'\x00')),
  }
  assert_true(
    try {
      ignore(@color.apply_alpha(short8, b"\x00\x00\x00\x00"))
      false
    } catch {
      _ => true
    },
  )
  let short16 = @color.Rgba16::{
    width: 2,
    height: 2,
    data: Bytes::from_array(Array::make(8, b'\x00')),
  }
  assert_true(
    try {
      ignore(@color.apply_alpha16(short16, b"\x00\x00\x00\x00", 10))
      false
    } catch {
      _ => true
    },
  )
  // 32-bit counterexample: 65536*65536*4 wraps to 0 in Int32.
  assert_eq(65536 * 65536 * 4, 0)
}
