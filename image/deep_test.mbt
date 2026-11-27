// The 16-bit path uses exactly the same crop/rotate/mirror code as the
// 8-bit path; the only difference is an eight-byte pixel stride.

///|
fn be16(data : Bytes, i : Int32) -> Int32 {
  (data[i].to_int() << 8) | data[i + 1].to_int()
}

///|
fn pattern16() -> @color.Rgba16 raise @image.TransformError {
  let out = FixedArray::make(2 * 2 * 8, b'\x00')
  let vals : Array[Int32] = [1000, 2000, 3000, 4000]
  for p in 0..<4 {
    for c in 0..<4 {
      let v = vals[p] + c
      out[p * 8 + c * 2] = (v >> 8).to_byte()
      out[p * 8 + c * 2 + 1] = (v & 0xFF).to_byte()
    }
  }
  @image.rgba16(2L, 2L, Bytes::from_array(out))
}

///|
test "crop16 keeps both bytes of every channel" {
  let cropped = @image.crop16(pattern16(), @image.Crop::new(1L, 2L, 1L, 0L))
  assert_eq(cropped.data.length(), 2 * 8)
  assert_eq(be16(cropped.data, 0), 2000)
  assert_eq(be16(cropped.data, 8), 4000)
}

///|
test "orient16 mirrors the vertical axis at an eight-byte stride" {
  let turned = @image.orient16(pattern16(), @image.Orientation::new(0, Some(0)))
  assert_eq(be16(turned.data, 0), 2000)
  assert_eq(be16(turned.data, 8), 1000)
  assert_eq(be16(turned.data, 16), 4000)
  assert_eq(be16(turned.data, 24), 3000)
}
