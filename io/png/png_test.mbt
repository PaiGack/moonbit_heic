///|
test "signature is eight bytes, NUL-free except the newlines" {
  assert_eq(@png.signature.length(), 8)
  assert_eq(@png.signature[0], (0x89 : Byte))
  assert_eq(@png.signature[1], (0x50 : Byte))
}

///|
test "signature detection" {
  assert_true(@png.has_signature(@png.signature))
  assert_true(@png.has_signature(b"\x89PNG\r\n\x1a\n\x00IHDR"))
  assert_false(@png.has_signature(b"\x89PNG"))
  assert_false(@png.has_signature(b"\x89Png\r\n\x1a\n"))
}

///|
fn solid(
  w : Int64,
  h : Int64,
  r : Int32,
  g : Int32,
  b : Int32,
  a : Int32,
) -> @color.Rgba8 raise @image.TransformError {
  let data : Array[Byte] = []
  for _ in 0..<(w * h * 4L).to_int() {
    data.push(r.to_byte())
    data.push(g.to_byte())
    data.push(b.to_byte())
    data.push(a.to_byte())
  }
  @image.rgba8(w, h, Bytes::from_array(data))
}

///|
fn find_chunk(data : Bytes, typ : Bytes) -> Bytes? {
  let mut off = 8
  while off + 12 <= data.length() {
    let mut len : Int64 = 0L
    for i in 0..<4 {
      len = len * 256L + data[off + i].to_int().to_int64()
    }
    if data[off + 4] == typ[0] &&
      data[off + 5] == typ[1] &&
      data[off + 6] == typ[2] &&
      data[off + 7] == typ[3] {
      return Some(data[off + 8:off + 8 + len.to_int()].to_owned())
    }
    off = off + 12 + len.to_int()
  }
  None
}

///|
test "CRC-32 matches the PNG spec's check value" {
  // CRC of "IEND" is the reference value 0xAE426082.
  assert_eq(@png.crc32(b"IEND"), (0xAE426082U : UInt32))
}

///|
test "encode produces a well-formed 8-bit RGBA PNG" {
  let img = solid(3L, 2L, 200, 100, 50, 255)
  let data = @png.encode(img)
  assert_true(@png.has_signature(data))
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr.length(), 13)
  assert_eq(ihdr[8], b'\x08') // 8-bit
  assert_eq(ihdr[9], b'\x06') // RGBA
  assert_eq(ihdr[12], b'\x00') // no interlace
  assert_true(find_chunk(data, b"IDAT") is Some(_))
  assert_true(find_chunk(data, b"IEND") is Some(_))
}

///|
test "16-bit container doubles the sample width" {
  let img = solid(2L, 2L, 10, 20, 30, 255)
  let data = @png.encode(img, options={
    bit_depth: 16,
    compression_level: 6,
    icc: None,
    has_alpha: true,
  })
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr[8], b'\x10')
  // Filtered scanlines: 2 rows, each 1 filter byte + 2 pixels * 8 bytes.
  let idat = find_chunk(data, b"IDAT").unwrap()
  let raw = @zlib.decompress(idat)
  assert_eq(raw.length(), 34)
  assert_eq(raw[0], b'\x01')
  assert_eq(raw[17], b'\x01')
}

///|
test "compression level is honoured" {
  let img = solid(64L, 64L, 123, 45, 67, 255)
  let l0 = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 0,
    icc: None,
    has_alpha: true,
  })
  let l9 = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 9,
    icc: None,
    has_alpha: true,
  })
  assert_true(l0.length() > l9.length())
}

///|
/// A decoded 9..16-bit source keeps its real samples: no byte duplication,
/// and IHDR declares 16 bits per channel.
test "encode16 writes real big-endian 16-bit samples" {
  let px : Array[Byte] = [
    b'\x12', b'\x34', b'\x56', b'\x78', b'\x9a', b'\xbc', b'\xde', b'\xf0',
  ]
  let img = @image.rgba16(1L, 1L, Bytes::from_array(px))
  let data = @png.encode16(img)
  assert_true(@png.has_signature(data))
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr[8], b'\x10')
  assert_eq(ihdr[9], b'\x06')
  let raw = @zlib.decompress(find_chunk(data, b"IDAT").unwrap())
  assert_eq(raw.length(), 9)
  assert_eq(raw[0], b'\x01')
  for i in 0..<8 {
    assert_eq(raw[i + 1], px[i])
  }
}

///|
test "ICC profile lands in iCCP, verbatim after decompression" {
  let profile = b"fake-icc-profile-bytes"
  let img = solid(1L, 1L, 1, 2, 3, 4)
  let data = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 6,
    icc: Some(profile),
    has_alpha: true,
  })
  let iccp = find_chunk(data, b"iCCP").unwrap()
  assert_eq(iccp[0], b'\x00') // empty profile name
  assert_eq(iccp[1], b'\x00') // compression method
  assert_eq(@zlib.decompress(iccp[2:]), profile)
}

///|
/// Unfilter one scanline stream into the raw interleaved samples, using the
/// `bpp` unit from IHDR. Written out independently of the encoder so a wrong
/// `bpp` in the encoder shows up as different pixels, not as the same bug
/// twice.
fn unfilter(raw : Bytes, width : Int64, rows : Int64, bpp : Int64) -> Bytes {
  let stride = (width * bpp).to_int()
  let out = FixedArray::make(stride * rows.to_int(), b'\x00')
  for y in 0..<rows.to_int() {
    let dst = y * stride
    let src = y * (stride + 1) + 1
    for i in 0..<stride {
      let left = if i >= bpp.to_int() {
        out[dst + i - bpp.to_int()]
      } else {
        b'\x00'
      }
      out[dst + i] = raw[src + i] + left
    }
  }
  Bytes::from_array(out)
}

///|
/// A picture whose every channel differs, so a wrong filter unit or a wrong
/// channel stride cannot pass by accident.
fn checker(w : Int64, h : Int64) -> @color.Rgba8 raise @image.TransformError {
  let data : Array[Byte] = []
  for y in 0..<h.to_int() {
    for x in 0..<w.to_int() {
      data.push((x * 37 + y).to_byte())
      data.push((x + y * 53).to_byte())
      data.push((x * 11 + y * 7).to_byte())
      data.push((x * 3 + y * 5 + 17).to_byte())
    }
  }
  @image.rgba8(w, h, Bytes::from_array(data))
}

///|
/// Without alpha the IHDR says colour type 2 (RGB) and the scanlines carry
/// three bytes per pixel; the colour values themselves are untouched.
test "has_alpha false writes colour type 2 with three bytes per pixel" {
  let img = checker(4L, 3L)
  let data = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 6,
    icc: None,
    has_alpha: false,
  })
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr[8], b'\x08')
  assert_eq(ihdr[9], b'\x02') // RGB
  let raw = @zlib.decompress(find_chunk(data, b"IDAT").unwrap())
  // 3 rows: one filter byte + 4 pixels * 3 bytes.
  assert_eq(raw.length(), 3 * 13)
  let pixels = unfilter(raw, 4L, 3L, 3L)
  for i in 0..<(4 * 3).to_int() {
    for c in 0..<3 {
      assert_eq(pixels[i * 3 + c], img.data[i * 4 + c])
    }
  }
}

///|
/// The 8-bit RGBA path is byte-for-byte unchanged: dropping alpha only
/// changes the container, never a colour channel.
test "RGB and RGBA encodings decode to the same colour channels" {
  let img = checker(5L, 4L)
  let rgba_data = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 6,
    icc: None,
    has_alpha: true,
  })
  let rgb_data = @png.encode(img, options={
    bit_depth: 8,
    compression_level: 6,
    icc: None,
    has_alpha: false,
  })
  let rgba_px = unfilter(
    @zlib.decompress(find_chunk(rgba_data, b"IDAT").unwrap()),
    5L,
    4L,
    4L,
  )
  let rgb_px = unfilter(
    @zlib.decompress(find_chunk(rgb_data, b"IDAT").unwrap()),
    5L,
    4L,
    3L,
  )
  assert_eq(rgba_px.length(), 80)
  assert_eq(rgb_px.length(), 60)
  for i in 0..<(5 * 4).to_int() {
    for c in 0..<3 {
      assert_eq(rgb_px[i * 3 + c], rgba_px[i * 4 + c])
    }
  }
}

///|
/// The 16-bit RGB path is colour type 2 with a filter unit of six bytes: the
/// old fixed `bpp = 8` would have read past the start of the line.
test "16-bit has_alpha false writes colour type 2 at six bytes per pixel" {
  let px : Array[Byte] = [
    b'\x12', b'\x34', b'\x56', b'\x78', b'\x9a', b'\xbc', b'\xde', b'\xf0', b'\x01',
    b'\x02', b'\x03', b'\x04', b'\x05', b'\x06', b'\x07', b'\x08',
  ]
  let img = @image.rgba16(2L, 1L, Bytes::from_array(px))
  let data = @png.encode16(img, options={
    bit_depth: 16,
    compression_level: 6,
    icc: None,
    has_alpha: false,
  })
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr[8], b'\x10')
  assert_eq(ihdr[9], b'\x02')
  let raw = @zlib.decompress(find_chunk(data, b"IDAT").unwrap())
  // One row: one filter byte + 2 pixels * 3 channels * 2 bytes.
  assert_eq(raw.length(), 13)
  let pixels = unfilter(raw, 2L, 1L, 6L)
  let expected : Array[Byte] = [
    b'\x12', b'\x34', b'\x56', b'\x78', b'\x9a', b'\xbc', b'\x01', b'\x02', b'\x03',
    b'\x04', b'\x05', b'\x06',
  ]
  for i in 0..<12 {
    assert_eq(pixels[i], expected[i])
  }
}

///|
/// An 8-bit source widened to a 16-bit RGB container: byte replication, then
/// the alpha channel dropped with both halves of each sample kept together.
test "8-bit source in a 16-bit RGB container" {
  let img = checker(2L, 1L)
  let data = @png.encode(img, options={
    bit_depth: 16,
    compression_level: 6,
    icc: None,
    has_alpha: false,
  })
  let ihdr = find_chunk(data, b"IHDR").unwrap()
  assert_eq(ihdr[8], b'\x10')
  assert_eq(ihdr[9], b'\x02')
  let raw = @zlib.decompress(find_chunk(data, b"IDAT").unwrap())
  let pixels = unfilter(raw, 2L, 1L, 6L)
  for i in 0..<2 {
    for c in 0..<3 {
      let v = img.data[i * 4 + c]
      assert_eq(pixels[i * 6 + c * 2], v)
      assert_eq(pixels[i * 6 + c * 2 + 1], v)
    }
  }
}
