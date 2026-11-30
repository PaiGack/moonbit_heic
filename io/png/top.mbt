// PNG encoder for M4. The chunk layer is ours so that 16-bit containers and
// ICC profiles are under our control; the DEFLATE stream comes from MoonBit
// core's `compress/zlib`, which also supplies the zlib framing PNG requires.

///|
/// The eight bytes every PNG stream starts with.
pub let signature : Bytes = b"\x89PNG\r\n\x1a\n"

///|
/// Whether `data` starts with the PNG signature.
pub fn has_signature(data : Bytes) -> Bool {
  guard data.length() >= 8 else { return false }
  for i in 0..<8 {
    guard data[i] == signature[i] else { return false }
  }
  true
}

///|
/// Why a picture cannot be written as PNG.
pub suberror PngError {
  /// A zero or unindexable dimension, or a buffer that is too short.
  InvalidImage
}

///|
/// Options for the encoder. `bit_depth` is 8 or 16; `icc` is the raw profile
/// payload from a `colr`/`prof` box, carried verbatim into `iCCP`.
///
/// `has_alpha` picks the IHDR colour type: `true` writes 6 (RGBA) and reads
/// four channels per pixel from the buffer, `false` writes 2 (RGB) and reads
/// three, so the caller must hand over exactly that layout. The default keeps
/// the historical RGBA behaviour for existing callers.
pub(all) struct EncodeOptions {
  bit_depth : Int32
  /// DEFLATE level 0..=9, passed to core zlib.
  compression_level : Int32
  icc : Bytes?
  has_alpha : Bool
}

///|
pub fn EncodeOptions::default() -> EncodeOptions {
  { bit_depth: 8, compression_level: 6, icc: None, has_alpha: true, }
}

///|
/// CRC-32 (IEEE 802.3) over a byte sequence. PNG uses the standard reflected
/// polynomial; MoonBit core's CRC32 is internal, so the table-free loop lives
/// here (a small, auditable 8-bit shift per byte).
pub fn crc32(data : Bytes) -> UInt32 {
  let mut crc : UInt32 = 0xFFFFFFFFU
  for byte in data {
    let mut c = crc ^ byte.to_uint()
    for _ in 0..<8 {
      c = if (c & 1U) != 0U { (c >> 1) ^ 0xEDB88320U } else { c >> 1 }
    }
    crc = c
  }
  crc ^ 0xFFFFFFFFU
}

///|
fn u32be(value : UInt32) -> Bytes {
  let out = FixedArray::make(4, b'\x00')
  out[0] = (value >> 24).land(0xFFU).to_byte()
  out[1] = (value >> 16).land(0xFFU).to_byte()
  out[2] = (value >> 8).land(0xFFU).to_byte()
  out[3] = value.land(0xFFU).to_byte()
  Bytes::from_array(out)
}

///|
fn chunk(typ : Bytes, data : Bytes) -> Bytes {
  // Compute the CRC over type+data without first building a second full-size
  // copy: crc32 takes a Bytes, so concatenate once and reuse it for both the
  // CRC and the emitted chunk. The old code copied `data` twice, which for
  // an iCCP carrying a large profile could double the peak allocation.
  let body = typ + data
  let parts : Array[Byte] = []
  for b in u32be(data.length().reinterpret_as_uint()) {
    parts.push(b)
  }
  for b in body {
    parts.push(b)
  }
  for b in u32be(crc32(body)) {
    parts.push(b)
  }
  Bytes::from_array(parts)
}

///|
/// PNG filter type 1 (Sub): each byte is stored as the difference from the
/// byte `bpp` positions to its left. Filtering is what makes DEFLATE useful
/// on a gradient; type 0 (None) would also be valid, just larger.
///
/// `bpp` is the *filter unit* of PNG 1.2 §9.2: three bytes for 8-bit RGB,
/// four for 8-bit RGBA, and twice those for 16-bit. Every byte of a unit is
/// in the same channel, so the left neighbour is always `bpp` back — a fixed
/// `x < 4` guard would corrupt RGB, where it would reach into the previous
/// pixel's third channel.
fn filter_sub(data : BytesView, width : Int64, bpp : Int64) -> Bytes {
  // PNG scanlines are: one filter byte, then `width * bpp` sample bytes.
  let stride = width * bpp
  let rows = data.length().to_int64() / stride
  let out = FixedArray::make((rows * (stride + 1L)).to_int(), b'\x00')
  for y in 0..<rows.to_int() {
    let src = y.to_int64() * stride
    let dst = y.to_int64() * (stride + 1L)
    out[dst.to_int()] = b'\x01'
    for i in 0..<stride.to_int() {
      let cur = data[(src + i.to_int64()).to_int()]
      let left = if i.to_int64() < bpp {
        b'\x00'
      } else {
        data[(src + i.to_int64() - bpp).to_int()]
      }
      out[(dst + 1L + i.to_int64()).to_int()] = cur - left
    }
  }
  Bytes::from_array(out)
}

///|
/// Bytes per channel — 1 at 8 bits, 2 at 16 bits. Only `encode` uses it to
/// split 16-bit samples into their two halves.
fn pixel_unit(bit_depth : Int32) -> Int64 {
  if bit_depth == 16 {
    2L
  } else {
    1L
  }
}

///|
/// Bytes per pixel in the source buffer: four channels for RGBA, three for
/// RGB, doubled at 16 bits per channel. This is also PNG's filter unit.
fn pixel_bytes(bit_depth : Int32, has_alpha : Bool) -> Int64 {
  let channels = if has_alpha { 4L } else { 3L }
  channels * pixel_unit(bit_depth)
}

///|
/// Build the scanline stream for a raw interleaved buffer of `width * height`
/// pixels whose every channel is the same width, so the source stride and
/// PNG's filter unit coincide. PNG 16-bit samples are big-endian: an 8-bit
/// source is widened by byte replication, while a deep source passes its real
/// 16-bit samples straight through.
fn scanlines(
  data : Bytes,
  width : Int64,
  height : Int64,
  pixel_bytes : Int64,
) -> Bytes raise PngError {
  let expected = width * height * pixel_bytes
  if expected <= 0L ||
    expected > 2147483647L ||
    data.length().to_int64() < expected {
    raise InvalidImage
  }
  filter_sub(data[:expected.to_int()], width, pixel_bytes)
}

///|
/// Layout: signature, IHDR, optional iCCP, IDAT, IEND. Colour type 6 (RGBA)
/// or 2 (RGB), bit depth 8 or 16, chosen by `options.has_alpha`; `data` must
/// already be interleaved in that layout. `iCCP` stores the profile name plus
/// a zero byte and the zlib-compressed profile, exactly as PNG 1.2 §11.3.3.3
/// specifies.
fn encode_raw(
  width : Int64,
  height : Int64,
  bit_depth : Int32,
  data : Bytes,
  options : EncodeOptions,
) -> Bytes raise PngError {
  if width <= 0L ||
    height <= 0L ||
    width > 1L << 20 ||
    height > 1L << 20 ||
    (bit_depth != 8 && bit_depth != 16) {
    raise InvalidImage
  }
  let level = options.compression_level.clamp(min=0, max=9)
  let colour_type : Byte = if options.has_alpha { b'\x06' } else { b'\x02' }
  let out : Array[Byte] = []
  for b in signature {
    out.push(b)
  }
  let ihdr = FixedArray::make(13, b'\x00')
  let w : UInt32 = width.to_int().reinterpret_as_uint()
  let h : UInt32 = height.to_int().reinterpret_as_uint()
  let iw = u32be(w)
  let ih = u32be(h)
  for i in 0..<4 {
    ihdr[i] = iw[i]
    ihdr[4 + i] = ih[i]
  }
  ihdr[8] = bit_depth.to_byte()
  ihdr[9] = colour_type // 6: RGBA, 2: RGB
  ihdr[10] = b'\x00' // compression: DEFLATE
  ihdr[11] = b'\x00' // filter: adaptive (we emit Sub)
  ihdr[12] = b'\x00' // interlace: none
  for b in chunk(b"IHDR", Bytes::from_array(ihdr)) {
    out.push(b)
  }
  match options.icc {
    None => ()
    Some(profile) => {
      // A HEIF `colr`/`prof` box is attacker-controlled and has no size cap.
      // PNG's iCCP chunk carries a 32-bit length but a profile we cannot
      // encode is refused rather than amplified into several Int32-sized
      // allocations. 16 MiB matches the JPEG APP2 segment limit below.
      if profile.length() > 16 * 1024 * 1024 {
        raise InvalidImage
      }
      // Profile name: an empty name is legal, so the payload is a single NUL,
      // a zero compression method byte, then the compressed profile.
      let iccp : Array[Byte] = [b'\x00', b'\x00']
      let compressed = @zlib.compress(profile, strategy=@flate.Standard(level~))
      for b in compressed {
        iccp.push(b)
      }
      for b in chunk(b"iCCP", Bytes::from_array(iccp)) {
        out.push(b)
      }
    }
  }
  let bpp = pixel_bytes(bit_depth, options.has_alpha)
  let raw = scanlines(data, width, height, bpp)
  let idat = @zlib.compress(raw, strategy=@flate.Standard(level~))
  for b in chunk(b"IDAT", idat) {
    out.push(b)
  }
  for b in chunk(b"IEND", b"") {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
/// Drop the alpha channel of an interleaved RGBA buffer. `unit` is the bytes
/// per channel (1 or 2), so 16-bit samples keep both halves of each sample.
fn drop_alpha(
  data : Bytes,
  pixels : Int64,
  unit : Int64,
) -> Bytes raise PngError {
  let source = pixels * 4L * unit
  let out_size = pixels * 3L * unit
  if out_size > 2147483647L || data.length().to_int64() < source {
    raise InvalidImage
  }
  let out = FixedArray::make(out_size.to_int(), b'\x00')
  for i in 0..<pixels.to_int() {
    let src = i.to_int64() * 4L * unit
    let dst = i.to_int64() * 3L * unit
    for c in 0..<(3L * unit).to_int() {
      out[(dst + c.to_int64()).to_int()] = data[(src + c.to_int64()).to_int()]
    }
  }
  Bytes::from_array(out)
}

///|
/// Encode an 8-bit RGBA picture to PNG. `bit_depth: 16` widens every byte
/// into two identical bytes, preserving the picture's values.
///
/// With `has_alpha: false` the picture is written as colour type 2: the alpha
/// channel is dropped from the output container, but the three colour channels
/// stay byte-identical, so the decoded pixels are unchanged.
pub fn encode(
  image : @color.Rgba8,
  options~ : EncodeOptions = EncodeOptions::default(),
) -> Bytes raise PngError {
  if options.bit_depth != 8 && options.bit_depth != 16 {
    raise InvalidImage
  }
  let widened = if options.bit_depth == 16 {
    image.to_rgba16() catch {
      _ => raise InvalidImage
    }
  } else {
    image.data
  }
  let data = if options.has_alpha {
    widened
  } else {
    drop_alpha(
      widened,
      image.width * image.height,
      pixel_unit(options.bit_depth),
    )
  }
  encode_raw(image.width, image.height, options.bit_depth, data, options)
}

///|
/// Encode a real 16-bit RGBA picture. This is the path every 9..16-bit HEVC
/// source takes: the samples are the decoder's own, scaled to 16 bits, and
/// the IHDR declares colour type 6 at 16 bits per channel — or 2 with
/// `has_alpha: false`, where the alpha sample is dropped and the three colour
/// samples are written unchanged.
pub fn encode16(
  image : @color.Rgba16,
  options~ : EncodeOptions = EncodeOptions::default(),
) -> Bytes raise PngError {
  let data = if options.has_alpha {
    image.data
  } else {
    drop_alpha(image.data, image.width * image.height, 2L)
  }
  encode_raw(image.width, image.height, 16, data, options)
}
