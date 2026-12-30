///|
fn tile(value : Byte, w : Int64, h : Int64, depth : Int32) -> GridTile {
  let luma = FixedArray::make(w.to_int() * h.to_int(), value)
  let chroma = FixedArray::make(
    ((w + 1L) / 2L).to_int() * ((h + 1L) / 2L).to_int(),
    value,
  )
  {
    frame: {
      y: luma,
      u: chroma,
      v: chroma,
      width: w,
      height: h,
      bit_depth_luma: depth,
      bit_depth_chroma: depth,
      chroma_format_idc: 1,
      sub_sampling_x: 2,
      sub_sampling_y: 2,
    },
    x: 0L,
    y: 0L,
    width: w,
    height: h,
  }
}

///|
test "a 2x2 grid places each tile on its own cell" {
  let tiles = [
    tile(b'\x01', 2L, 2L, 8),
    tile(b'\x02', 2L, 2L, 8),
    tile(b'\x03', 2L, 2L, 8),
    tile(b'\x04', 2L, 2L, 8),
  ]
  let out = stitch_grid(tiles, 2, 2, 4L, 4L).unwrap()
  assert_eq(out.width, 4L)
  assert_eq(out.height, 4L)
  let want : Array[Int32] = [1, 1, 2, 2, 1, 1, 2, 2, 3, 3, 4, 4, 3, 3, 4, 4]
  for i in 0..<want.length() {
    assert_eq(out.y[i].to_int(), want[i])
  }
}

///|
test "the last grid row and column are clipped to the canvas" {
  let tiles = [
    tile(b'\x01', 2L, 2L, 8),
    tile(b'\x02', 2L, 2L, 8),
    tile(b'\x03', 2L, 2L, 8),
    tile(b'\x04', 2L, 2L, 8),
  ]
  let out = stitch_grid(tiles, 2, 2, 3L, 3L).unwrap()
  let want : Array[Int32] = [1, 1, 2, 1, 1, 2, 3, 3, 4]
  for i in 0..<want.length() {
    assert_eq(out.y[i].to_int(), want[i])
  }
}

///|
test "grid row offsets stay Int64 where a 32-bit stride would wrap" {
  let stride : Int64 = 1L << 31
  assert_eq(row_offset(0L, 3L, stride, 1L, 1L, 1L), 6442450944L)
}

///|
test "monochrome and 4:4:4 grids preserve their chroma geometry" {
  let mono : GridTile = {
    frame: {
      y: FixedArray::make(4, b'\x01'),
      u: FixedArray::make(0, b'\x00'),
      v: FixedArray::make(0, b'\x00'),
      width: 2L,
      height: 2L,
      bit_depth_luma: 8,
      bit_depth_chroma: 8,
      chroma_format_idc: 0,
      sub_sampling_x: 1,
      sub_sampling_y: 1,
    },
    x: 0L,
    y: 0L,
    width: 2L,
    height: 2L,
  }
  let mono_out = stitch_grid([mono], 1, 1, 2L, 2L).unwrap()
  assert_eq(mono_out.chroma_format_idc, 0)
  assert_eq(mono_out.u.length(), 0)

  let full : GridTile = {
    frame: {
      y: FixedArray::make(4, b'\x01'),
      u: FixedArray::make(4, b'\x02'),
      v: FixedArray::make(4, b'\x03'),
      width: 2L,
      height: 2L,
      bit_depth_luma: 8,
      bit_depth_chroma: 8,
      chroma_format_idc: 3,
      sub_sampling_x: 1,
      sub_sampling_y: 1,
    },
    x: 0L,
    y: 0L,
    width: 2L,
    height: 2L,
  }
  let full_out = stitch_grid([full], 1, 1, 2L, 2L).unwrap()
  assert_eq(full_out.chroma_format_idc, 3)
  assert_eq(full_out.u.length(), 4)
  assert_eq(full_out.v.length(), 4)
}

///|
test "a grid refuses missing tiles and mixed sample depths" {
  let two = [tile(b'\x01', 2L, 2L, 8), tile(b'\x02', 2L, 2L, 8)]
  assert_true(stitch_grid(two, 2, 2, 4L, 4L) is Err(InvalidGrid))
  let deep = tile(b'\x01', 2L, 2L, 10)
  let mixed = [
    tile(b'\x01', 2L, 2L, 8),
    tile(b'\x02', 2L, 2L, 8),
    tile(b'\x03', 2L, 2L, 8),
    deep,
  ]
  assert_true(stitch_grid(mixed, 2, 2, 4L, 4L) is Err(MismatchedFormat))
}
