///|
fn sample(w : Int64, h : Int64) -> @color.Rgba8 raise @image.TransformError {
  let data : Array[Byte] = []
  for y in 0..<h.to_int() {
    for x in 0..<w.to_int() {
      data.push((y * 10 + x).to_byte())
      data.push(b'\x00')
      data.push(b'\x00')
      data.push(b'\xFF')
    }
  }
  @image.rgba8(w, h, Bytes::from_array(data))
}

///|
test "clean aperture crops the requested rectangle" {
  let img = sample(4L, 3L)
  let c = @image.crop(img, { width: 2L, height: 2L, x: 1L, y: 1L, })
  assert_eq(c.width, 2L)
  assert_eq(c.height, 2L)
  assert_eq(c.pixel(0L, 0L), img.pixel(1L, 1L))
  assert_eq(c.pixel(1L, 1L), img.pixel(2L, 2L))
}

///|
test "a crop that leaves the picture is refused" {
  let img = sample(4L, 3L)
  assert_true(
    try {
      ignore(@image.crop(img, { width: 4L, height: 3L, x: 2L, y: 0L, }))
      false
    } catch {
      @image.InvalidCrop => true
      _ => false
    },
  )
}

///|
test "orientation refuses short buffers and invalid angles" {
  let short : @color.Rgba8 = { width: 2L, height: 2L, data: b"\x00", }
  assert_true(
    try {
      ignore(@image.orient(short, { angle: 1, mirror: None, }))
      false
    } catch {
      @image.InvalidGeometry => true
      @image.InvalidCrop => false
    },
  )
  let img = sample(2L, 2L)
  assert_true(
    try {
      ignore(@image.orient(img, { angle: 4, mirror: None, }))
      false
    } catch {
      @image.InvalidGeometry => true
      @image.InvalidCrop => false
    },
  )
}

///|
test "RGBA constructors reject overflowing geometry" {
  let max = 9223372036854775807L
  assert_true(
    try {
      ignore(@image.rgba8(max, max, b""))
      false
    } catch {
      @image.InvalidGeometry => true
      @image.InvalidCrop => false
    },
  )
}

///|
test "irot=1 swaps dimensions and rotates anticlockwise" {
  let img = sample(3L, 2L)
  let r = @image.orient(img, { angle: 1, mirror: None, })
  assert_eq(r.width, 2L)
  assert_eq(r.height, 3L)
  // libheif's rotate_ccw(90): out(x,y) = in(w-1-y, x).
  assert_eq(r.pixel(0L, 0L), img.pixel(2L, 0L))
  assert_eq(r.pixel(0L, 2L), img.pixel(0L, 0L))
}

///|
test "irot=2 is a 180 turn and irot=3 is 90 clockwise" {
  let img = sample(3L, 2L)
  let r180 = @image.orient(img, { angle: 2, mirror: None, })
  assert_eq(r180.pixel(0L, 0L), img.pixel(2L, 1L))
  let r270 = @image.orient(img, { angle: 3, mirror: None, })
  assert_eq(r270.width, 2L)
  assert_eq(r270.pixel(0L, 0L), img.pixel(0L, 1L))
}

///|
test "imir follows the rotation, not the other way around" {
  let img = sample(3L, 2L)
  // irot=1 puts in(2,0) at out(0,0); axis=0 is a flip in y, so out(0,0)
  // ends up holding in(0,0) — the bottom-left corner of the rotated picture.
  let r = @image.orient(img, { angle: 1, mirror: Some(0), })
  assert_eq(r.pixel(0L, 0L), img.pixel(0L, 0L))
  assert_eq(r.pixel(1L, 0L), img.pixel(0L, 1L))
  assert_eq(r.pixel(0L, 2L), img.pixel(2L, 0L))
}

///|
test "four quarter turns are the identity" {
  let img = sample(5L, 3L)
  let mut cur = img
  for _ in 0..<4 {
    cur = @image.orient(cur, { angle: 1, mirror: None, })
  }
  assert_eq(cur.width, img.width)
  assert_eq(cur.height, img.height)
  assert_eq(cur.data, img.data)
}

///|
test "crop allocation size stays 64-bit" {
  // 50000 x 50000 x 4 wraps a 32-bit Int to 1410065408; Int64 does not.
  // The SPS bounds real pictures to 16384, so this is a counterexample,
  // not a size a HEIC file can reach.
  let size = 50000L * 50000L * 4L
  assert_eq(size, 10000000000L)
  assert_eq(size.to_int(), 1410065408)
}

///|
/// The four `irot` angles against libheif 1.23.6's `rotate_ccw()`, verified
/// against `libheif/image/pixelimage.cc`: its 90-degree branch writes
/// `out(y, x) = in(x, w-1-y)` and its 270-degree branch writes
/// `out(y, x) = in(h-1-x, y)` (the loop variable `x` is the output column).
/// In the `(x, y)` notation used here that means angle=1 is
/// `out(x,y) = in(w-1-y, x)` and angle=3 is `out(x,y) = in(y, h-1-x)`.
/// The source is an antisymmetric 4x2 ladder, so a swapped 90/270 pair
/// cannot pass.
test "irot angles match the official rotate_ccw mapping" {
  let img = sample(4L, 2L)
  let r90 = @image.orient(img, { angle: 1, mirror: None, })
  assert_eq(r90.width, 2L)
  assert_eq(r90.height, 4L)
  for x in 0..<2 {
    for y in 0..<4 {
      assert_eq(
        r90.pixel(x.to_int64(), y.to_int64()),
        img.pixel(3L - y.to_int64(), x.to_int64()),
      )
    }
  }
  let r270 = @image.orient(img, { angle: 3, mirror: None, })
  assert_eq(r270.width, 2L)
  assert_eq(r270.height, 4L)
  for x in 0..<2 {
    for y in 0..<4 {
      assert_eq(
        r270.pixel(x.to_int64(), y.to_int64()),
        img.pixel(y.to_int64(), 1L - x.to_int64()),
      )
    }
  }
  // A swapped pair would make these two the same picture.
  assert_true(r90.pixel(0L, 0L) != r270.pixel(0L, 0L))
}

///|
/// `Box_imir::parse()` in libheif 1.23.6 maps axis=0 to its *vertical*
/// mirror direction and axis=1 to *horizontal*. `mirror_inplace(vertical)`
/// flips y, `mirror_inplace(horizontal)` flips x. The axis number names the
/// mirror axis, not the direction the samples travel. C042 is the real-world
/// counterexample: its axis=0 box matched the official image only when the
/// project output was additionally flipped in y.
test "imir axis 0 flips y and axis 1 flips x" {
  let img = sample(4L, 3L)
  let flip_y = @image.orient(img, { angle: 0, mirror: Some(0), })
  assert_eq(flip_y.width, 4L)
  assert_eq(flip_y.height, 3L)
  for x in 0..<4 {
    for y in 0..<3 {
      assert_eq(
        flip_y.pixel(x.to_int64(), y.to_int64()),
        img.pixel(x.to_int64(), 2L - y.to_int64()),
      )
    }
  }
  let flip_x = @image.orient(img, { angle: 0, mirror: Some(1), })
  assert_eq(flip_x.width, 4L)
  assert_eq(flip_x.height, 3L)
  for x in 0..<4 {
    for y in 0..<3 {
      assert_eq(
        flip_x.pixel(x.to_int64(), y.to_int64()),
        img.pixel(3L - x.to_int64(), y.to_int64()),
      )
    }
  }
  assert_true(flip_x.data != flip_y.data)
}

///|
/// All four angles crossed with both mirror axes: the pair has to compose as
/// `mirror(rotate)`, never `rotate(mirror)`.
test "every irot angle composes with both imir axes" {
  let img = sample(4L, 3L)
  for angle in 0..<4 {
    let turned = @image.orient(img, { angle, mirror: None, })
    for axis in 0..<2 {
      let both = @image.orient(img, { angle, mirror: Some(axis), })
      let expected = @image.orient(turned, { angle: 0, mirror: Some(axis), })
      assert_eq(both.width, expected.width)
      assert_eq(both.height, expected.height)
      assert_eq(both.data, expected.data)
    }
  }
}

///|
test "crop_aux extracts the aperture region of an alpha plane" {
  // 4x1 alpha plane; crop columns 1..2. The extracted bytes must come from
  // the offset region, not the top-left of the source.
  let data = b"\x00\x10\x20\x30"
  let rect = @image.Crop::new(2, 1, 1, 0)
  assert_eq(@image.crop_aux(data, 4, 1, 1, rect).to_array(), [16, 32])
}
