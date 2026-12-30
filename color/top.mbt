// M4 colour conversion. The arithmetic is integer-exact (fixed-point), like
// the rest of the decoder: every sample is an 8-bit plane value on the way in
// and an 8-bit RGBA sample on the way out.

///|
/// Why a colour description cannot be turned into pixels.
pub suberror ColorError {
  /// `matrix_coefficients` value this port has no matrix for.
  UnsupportedMatrix(Int32)
  /// `transfer_characteristics` value this port has no transfer function for.
  UnsupportedTransfer(Int32)
  /// A picture geometry that cannot be indexed (zero or too large).
  InvalidGeometry
}

///|
/// A colour transform, in the fixed-point form the decoder uses.
///
/// `kr` / `kb` are the luma weights scaled by `1 << shift`; `kg` is
/// `1 - kr - kb`, so the matrix is fully determined by the two of them.
pub(all) struct ColorMatrix {
  /// Weight of Y in R, etc. Scaled by `shift`.
  kr : Int32
  kb : Int32
  shift : Int32
}

///|
/// Fixed-point shift used by the VUI-derived transforms. `kr` / `kb` are
/// stored as `round(K * (1 << shift))`, so a shift of 16 means the weights
/// are 16.16 fixed-point, not the decimal-scaled literals a reader might
/// guess from `0.2126`.
pub let matrix_shift : Int32 = 16

///|
/// Derive the luma weights for a `MatrixCoefficients` value.
///
/// The three matrices HEIC stills actually use (H.273 Table 4). Values 0/2/3
/// and the identity matrices are not RGB output: 0 is GBR, 2 is unspecified,
/// 3 is YCgCo — report them rather than silently picking BT.709.
pub fn ColorMatrix::from_matrix_coefficients(
  matrix_coefficients : Int32,
) -> ColorMatrix raise ColorError {
  match matrix_coefficients {
    1 => { kr: 13933, kb: 4732, shift: matrix_shift, } // BT.709
    5 | 6 => { kr: 19595, kb: 7471, shift: matrix_shift, } // BT.601
    9 => { kr: 17219, kb: 3886, shift: matrix_shift, } // BT.2020 NCL
    _ => raise UnsupportedMatrix(matrix_coefficients)
  }
}

///|
/// Which `colr` / VUI fields the conversion actually honours.
pub(all) struct ColorDescription {
  /// `matrix_coefficients`.
  matrix : Int32
  /// `transfer_characteristics`.
  transfer : Int32
  /// `video_full_range_flag`.
  full_range : Bool
}

///|
/// The default an item with no `nclx` gets: BT.709, limited range.
///
/// A `colr`-less HEIC says nothing about its samples, so this is a decoder
/// policy rather than a guess from the bitstream. libheif 1.23.7 does declare
/// an sRGB default of its own (matrix 6, full range), and applying that here
/// was measured against the reference decoder: it made every 8-bit
/// `unspecified colour` picture worse, not better (C001/C002/C003/C009 went
/// from 42.13 dB to 26.35 dB, C013 43.32 to 24.39, C053 44.47 to 27.90,
/// MIAF007 42.96 to 25.08). libheif does not in fact decode those items with
/// its declared default — its output matches this description, and so does
/// the SPS VUI the items carry — so the observed agreement is what is pinned
/// here. `scripts/ci/psnr.mjs` measures a `colr`-less fixture against an
/// independent BT.709 limited-range reference so this cannot drift silently.
pub fn ColorDescription::default() -> ColorDescription {
  { matrix: 1, transfer: 1, full_range: false, }
}

///|
/// Transfer characteristics that pass through unchanged, on the grounds that
/// the display transfer is already the sRGB-ish one PNG/JPEG expect.
pub fn transfer_is_identity(transfer : Int32) -> Bool {
  // 1 = BT.709, 2 = unspecified, 6 = SMPTE 170M, 13 = sRGB,
  // 14/15 = BT.2020 10/12-bit (same OETF as 1, just a different depth).
  transfer == 1 ||
  transfer == 2 ||
  transfer == 6 ||
  transfer == 13 ||
  transfer == 14 ||
  transfer == 15
}

///|
/// PQ (SMPTE ST 2084) maps a code value to a display-linear light level. The
/// "minimal mapping" this port promises is a fixed 1000-nit peak: invert the
/// PQ EOTF, then clip to 0..1 so the output stays display-referred SDR.
pub fn pq_to_linear(code : Int32) -> Double {
  pq_to_linear_n(code, 1023)
}

///|
/// PQ with the code range taken from the sample depth (1023 at 10 bits).
fn pq_to_linear_n(code : Int32, max_v : Int32) -> Double {
  let n = code.to_double() / max_v.to_double()
  let m1 = 2610.0 / 16384.0
  let m2 = 2523.0 / 4096.0 * 128.0
  let c1 = 3424.0 / 4096.0
  let c2 = 2413.0 / 4096.0 * 32.0
  let c3 = 2392.0 / 4096.0 * 32.0
  let p = @math.pow(n, 1.0 / m2)
  let num = (p - c1).max(0.0)
  let den = c2 - c3 * p
  let linear = @math.pow(num / den, 1.0 / m1)
  (linear * 10.0).min(1.0).max(0.0)
}

///|
/// HLG (ARIB STD-B67) inverse OETF, then the BT.2100 reference EOTF with a
/// 1000-nit system gamma of 1.2. Same "clip to SDR" contract as PQ.
pub fn hlg_to_linear(code : Int32) -> Double {
  hlg_to_linear_n(code, 1023)
}

///|
/// HLG with the code range taken from the sample depth.
fn hlg_to_linear_n(code : Int32, max_v : Int32) -> Double {
  let e = code.to_double() / max_v.to_double()
  let a = 0.17883277
  let b = 0.28466892
  let c = 0.55991073
  let scene = if e <= 0.5 {
    e * e / 3.0
  } else {
    (@math.exp((e - c) / a) + b) / 12.0
  }
  let linear = @math.pow(scene, 1.2)
  linear.min(1.0).max(0.0)
}

///|
/// Apply the transfer characteristic to an 8-bit luma/chroma sample.
///
/// PQ / HLG get the minimal SDR tone map above; everything else is either a
/// pass-through or reported as unsupported, never guessed.
pub fn apply_transfer(
  desc : ColorDescription,
  sample : Int32,
) -> Int32 raise ColorError {
  apply_transfer_to(desc, sample, 255)
}

///|
/// Apply the transfer in the source sample's own range: 0..255 at eight
/// bits, 0..(1<<depth)-1 for a deep picture. The matrix stage below scales
/// to the output depth afterwards.
fn apply_transfer_to(
  desc : ColorDescription,
  sample : Int32,
  max_v : Int32,
) -> Int32 raise ColorError {
  if transfer_is_identity(desc.transfer) {
    return sample
  }
  match desc.transfer {
    16 => (pq_to_linear_n(sample, max_v) * max_v.to_double() + 0.5).to_int()
    18 => (hlg_to_linear_n(sample, max_v) * max_v.to_double() + 0.5).to_int()
    _ => raise UnsupportedTransfer(desc.transfer)
  }
}

///|
/// Clamp an integer-exact sample to 0..255.
fn clamp8(v : Int64) -> Int32 {
  if v < 0L {
    0
  } else if v > 255L {
    255
  } else {
    v.to_int()
  }
}

///|
/// Integer-exact BT.601 full-range YUV→RGB, in the 8.8 fixed-point form a
/// decoder's fast path uses for 8-bit full-range stills.
///
/// `Cb`/`Cr` are centred at 128 and the luma term passes straight through, so
/// there is no range rescaling: this is the `matrix_coefficients = 5/6`,
/// `full_range = 1` case of H.273 and nothing else. Coefficients are
/// `round(256 * 2(1-Kb)) = 454`, `round(256 * 2(1-Kr)) = 359`,
/// `round(256 * 2Kb(1-Kb)/Kg) = 88`, `round(256 * 2Kr(1-Kr)/Kg) = 183`.
///
/// The result differs from the general fixed-point path below by at most one
/// code value, and by exactly one in the code values where the reference
/// rounds the other way (`...51.8` style ties). Only a file that actually
/// declares BT.601 *and* full range may take it: measured against libheif
/// 1.23.7, the dedicated path and the general path agree on 6:1 full range
/// while differing from the reference by ≤1, and no path here agrees with the
/// reference on the streams libheif reads with limited-range BT.709. Keeping
/// the dedicated path is therefore a rounding choice, not the 42 dB gap.
fn yuv601_full_range_8bit(
  y : Int32,
  u : Int32,
  v : Int32,
) -> (Int32, Int32, Int32) {
  let yy = y.to_int64()
  let cb = u.to_int64() - 128L
  let cr = v.to_int64() - 128L
  let r = yy + ((359L * cr + 128L) >> 8)
  let g = yy + ((-88L * cb - 183L * cr + 128L) >> 8)
  let b = yy + ((454L * cb + 128L) >> 8)
  (clamp8(r), clamp8(g), clamp8(b))
}

///|
/// Integer-exact YUV→RGB for one triple, with 4:2:0 nearest-neighbour
/// upsampling done by the caller (it hands us the U/V for this pixel).
///
/// Limited range follows H.273: Y in 16..235, C in 16..240 with 128 neutral;
/// full range uses 0..255 for all three. The matrix coefficients are derived
/// from `kr`/`kb` so BT.709 (kr=0.2126) and BT.2020 (kr=0.2627) share one
/// code path. The 8-bit BT.601 full-range case takes the dedicated integer
/// path above instead, so its rounding matches the reference decoder.
pub fn yuv_to_rgb(
  desc : ColorDescription,
  matrix : ColorMatrix,
  y : Int32,
  u : Int32,
  v : Int32,
) -> (Int32, Int32, Int32) {
  // The dedicated path is selected by what the file declares, not by the
  // weights it happens to name: picking it off `kr`/`kb` alone would also
  // catch a caller that passes a description whose matrix field disagrees
  // with the `ColorMatrix` beside it, and silently convert that sample with
  // the wrong range.
  if desc.full_range && (desc.matrix == 5 || desc.matrix == 6) {
    return yuv601_full_range_8bit(y, u, v)
  }
  let (yy, uu, vv) = if desc.full_range {
    (y.to_int64(), u.to_int64() - 128L, v.to_int64() - 128L)
  } else {
    (
      ((y.to_int64() - 16L) * 255L + 109L) / 219L,
      ((u.to_int64() - 128L) * 255L + 112L) / 224L,
      ((v.to_int64() - 128L) * 255L + 112L) / 224L,
    )
  }
  let s = matrix.shift
  let one = 1L << s
  let kr = matrix.kr.to_int64()
  let kb = matrix.kb.to_int64()
  let kg = one - kr - kb
  // R = Y + 2(1-kr)V, B = Y + 2(1-kb)U,
  // G = Y - 2(kr(1-kr)V + kb(1-kb)U)/kg.
  let r = yy + (2L * (one - kr) * vv + (one >> 1)) / one
  let b = yy + (2L * (one - kb) * uu + (one >> 1)) / one
  let g = yy -
    (2L * (kr * (one - kr) * vv + kb * (one - kb) * uu) + (kg >> 1)) /
    (one * kg)
  (clamp8(r), clamp8(g), clamp8(b))
}

///|
/// An 8-bit RGBA picture, row-major, four bytes per pixel.
///
/// Dimensions are `Int64` because a picture width is a size; the backing
/// array is allocated from that size narrowed once to an index.
pub(all) struct Rgba8 {
  width : Int64
  height : Int64
  /// Exactly `width * height * 4` bytes.
  data : Bytes
}

///|
pub fn Rgba8::pixel(
  self : Rgba8,
  x : Int64,
  y : Int64,
) -> (Int32, Int32, Int32, Int32) raise ColorError {
  if x < 0L || y < 0L || x >= self.width || y >= self.height {
    raise InvalidGeometry
  }
  let off = (y * self.width + x) * 4L
  (
    self.data[off.to_int()].to_int(),
    self.data[(off + 1L).to_int()].to_int(),
    self.data[(off + 2L).to_int()].to_int(),
    self.data[(off + 3L).to_int()].to_int(),
  )
}

///|
/// Convert a planar 8-bit picture to RGBA with nearest-neighbour chroma
/// upsampling. `y`, `u`, `v` are the three planes; the chroma planes have
/// `ceil(width/sub_x) * ceil(height/sub_y)` samples each. `sub_x=sub_y=1` is
/// 4:4:4 (1:1 samples, no upsampling); `sub_x=sub_y=0` is monochrome, which
/// produces gray RGB from luma alone. The defaults keep 4:2:0 callers the
/// same byte-for-byte.
///
/// Transfer characteristics are applied to luma before the matrix, which is
/// where PQ/HLG tone mapping belongs (display-referred SDR output).
pub fn yuv420p_to_rgba8(
  desc : ColorDescription,
  y_plane : Bytes,
  u_plane : Bytes,
  v_plane : Bytes,
  width : Int64,
  height : Int64,
  sub_x~ : Int32 = 2,
  sub_y~ : Int32 = 2,
) -> Rgba8 raise ColorError {
  let matrix = ColorMatrix::from_matrix_coefficients(desc.matrix)
  if width <= 0L ||
    height <= 0L ||
    width > 1L << 20 ||
    height > 1L << 20 ||
    sub_x < 0 ||
    sub_x > 2 ||
    sub_y < 0 ||
    sub_y > 2 {
    raise InvalidGeometry
  }
  // Only the three formats the decoder produces are meaningful here: 4:2:0,
  // 4:4:4 and monochrome. A mixed pair (0/2, 2/1, …) would silently resize the
  // chroma plane, so refuse it rather than render a wrong picture.
  if (sub_x == 0) != (sub_y == 0) || (sub_x > 0 && sub_y > 0 && sub_x != sub_y) {
    raise InvalidGeometry
  }
  let mono = sub_x == 0 && sub_y == 0
  let sx = (if mono { 1 } else { sub_x } : Int32).to_int64()
  let sy = (if mono { 1 } else { sub_y } : Int32).to_int64()
  let cw = (width + sx - 1L) / sx
  let ch = (height + sy - 1L) / sy
  let luma_size = width * height
  let chroma_size = cw * ch
  if y_plane.length().to_int64() < luma_size ||
    (
      !mono &&
      (
        u_plane.length().to_int64() < chroma_size ||
        v_plane.length().to_int64() < chroma_size
      )
    ) {
    raise InvalidGeometry
  }
  let out_size = luma_size * 4L
  // A 1<<20 by 1<<20 geometry passes the dimension checks above but its
  // RGBA buffer needs 2^42 bytes. Narrowing before this guard would wrap
  // into a small allocation while the loops below index by the full Int64
  // size, writing out of bounds. The CLI cannot reach it today (the decoder
  // caps total samples at 2^28), but this is a public entry point.
  if out_size > 2147483647L {
    raise InvalidGeometry
  }
  let out = FixedArray::make(out_size.to_int(), b'\x00')
  for y in 0..<height.to_int() {
    let cy = y.to_int64() / sy
    let row = y.to_int64() * width
    let crow = cy * cw
    for x in 0..<width.to_int() {
      let cx = x.to_int64() / sx
      let yi = row + x.to_int64()
      let ci = crow + cx
      let yv = apply_transfer(desc, y_plane[yi.to_int()].to_int())
      let (r, g, b) = if mono {
        let g = yv.clamp(min=0, max=255)
        (g, g, g)
      } else {
        yuv_to_rgb(
          desc,
          matrix,
          yv,
          u_plane[ci.to_int()].to_int(),
          v_plane[ci.to_int()].to_int(),
        )
      }
      let o = yi.to_int() * 4
      out[o] = r.to_byte()
      out[o + 1] = g.to_byte()
      out[o + 2] = b.to_byte()
      out[o + 3] = b'\xFF'
    }
  }
  { width, height, data: Bytes::from_array(out), }
}

///|
/// Compose an alpha plane (8-bit, full-size) into an RGBA picture.
///
/// `auxC` alpha is a monochrome HEVC item; its luma plane is the alpha
/// channel, with the same geometry as the colour picture. A shorter plane is
/// an error rather than a silent partial composite.
pub fn apply_alpha(image : Rgba8, alpha : Bytes) -> Rgba8 raise ColorError {
  let size = image.width * image.height
  // `Rgba8` is pub(all), so a caller can hand over a buffer shorter than the
  // declared geometry. Check the backing buffer before indexing it.
  let needed = size * 4L
  if needed > 2147483647L ||
    image.data.length().to_int64() < needed ||
    alpha.length().to_int64() < size {
    raise InvalidGeometry
  }
  let out = FixedArray::make(needed.to_int(), b'\x00')
  for i in 0..<size.to_int() {
    let o = i * 4
    out[o] = image.data[o]
    out[o + 1] = image.data[o + 1]
    out[o + 2] = image.data[o + 2]
    out[o + 3] = alpha[i]
  }
  { width: image.width, height: image.height, data: Bytes::from_array(out), }
}

///|
/// Build a colour description from the fields an `nclx` box carries.
pub fn ColorDescription::new(
  matrix : Int32,
  transfer : Int32,
  full_range : Bool,
) -> ColorDescription {
  { matrix, transfer, full_range, }
}

///|
/// Widen an 8-bit RGBA picture to a 16-bit-per-channel one by replicating the
/// byte into both halves of the 16-bit sample (PNG's rule for 8→16bit).
///
/// The 16-bit container is selected by the CLI `--16bit` flag or by a 9..16-bit
/// source; `pixi` does not trigger widening.
pub fn Rgba8::to_rgba16(self : Rgba8) -> Bytes raise ColorError {
  let out_len = self.data.length().to_int64() * 2L
  let declared = self.width * self.height * 8L
  if out_len > 2147483647L || declared > 2147483647L {
    raise InvalidGeometry
  }
  let out = FixedArray::make(out_len.to_int(), b'\x00')
  for i in 0..<self.data.length() {
    out[i * 2] = self.data[i]
    out[i * 2 + 1] = self.data[i]
  }
  Bytes::from_array(out)
}

///|
/// A 16-bit-per-channel RGBA picture, row-major, four big-endian 16-bit
/// channels per pixel (eight bytes). PNG's 16-bit colour type 6 uses exactly
/// this layout, so the encoder can consume the bytes without a second copy.
/// A 10/12/14-bit source is scaled to the full 16-bit output range, matching
/// the upstream `image.NRGBA64` result.
pub(all) struct Rgba16 {
  width : Int64
  height : Int64
  /// Exactly `width * height * 8` bytes.
  data : Bytes
}

///|
fn read_be16(data : Bytes, i : Int32) -> Int32 {
  (data[i].to_int() << 8) | data[i + 1].to_int()
}

///|
/// A plane may be eight bits even when the picture as a whole is deep:
/// bit_depth_luma_minus8 and bit_depth_chroma_minus8 are independent in
/// 7.4.3.2. The byte carrier widens the shallow plane at its own sample
/// boundary.
fn read_sample(data : Bytes, i : Int32, bit_depth : Int32) -> Int32 {
  if bit_depth == 8 {
    data[i].to_int()
  } else {
    read_be16(data, i * 2)
  }
}

///|
fn put_be16(out : FixedArray[Byte], off : Int32, v : Int32) -> Unit {
  out[off] = ((v >> 8) & 0xFF).to_byte()
  out[off + 1] = (v & 0xFF).to_byte()
}

///|
fn round_div(a : Int64, b : Int64) -> Int64 {
  (a + b / 2L) / b
}

///|
fn clamp_to(v : Int64, hi : Int64) -> Int32 {
  if v < 0L {
    0
  } else if v > hi {
    hi.to_int()
  } else {
    v.to_int()
  }
}

///|
/// Integer-exact YUV→RGB for any sample depth. H.273's limited-range
/// constants scale with the source depth (16/219/128/224), and the matrix
/// works in output units so a deep source fills the 16-bit output range.
fn yuv_to_rgb_scaled(
  desc : ColorDescription,
  matrix : ColorMatrix,
  y : Int32,
  u : Int32,
  v : Int32,
  depth_y : Int32,
  depth_c : Int32,
  out_max : Int32,
) -> (Int32, Int32, Int32) {
  let sy : Int64 = 1L << (depth_y - 8)
  let sc : Int64 = 1L << (depth_c - 8)
  let max_y : Int64 = (1L << depth_y) - 1L
  let max_c : Int64 = (1L << depth_c) - 1L
  let out : Int64 = out_max.to_int64()
  let (yy, uu, vv) = if desc.full_range {
    (
      round_div(y.to_int64() * out, max_y),
      round_div((u.to_int64() - 128L * sc) * out, max_c),
      round_div((v.to_int64() - 128L * sc) * out, max_c),
    )
  } else {
    (
      round_div((y.to_int64() - 16L * sy) * out, 219L * sy),
      round_div((u.to_int64() - 128L * sc) * out, 224L * sc),
      round_div((v.to_int64() - 128L * sc) * out, 224L * sc),
    )
  }
  let s = matrix.shift
  let one : Int64 = 1L << s
  let kr = matrix.kr.to_int64()
  let kb = matrix.kb.to_int64()
  let kg = one - kr - kb
  let r = yy + round_div(2L * (one - kr) * vv, one)
  let b = yy + round_div(2L * (one - kb) * uu, one)
  let g = yy -
    round_div(2L * (kr * (one - kr) * vv + kb * (one - kb) * uu), one * kg)
  (clamp_to(r, out), clamp_to(g, out), clamp_to(b, out))
}

///|
/// Convert a deep planar picture to 16-bit RGBA. The planes carry
/// big-endian 16-bit samples, so this is the direct continuation of the
/// decoder output and of PNG's 16-bit colour type 6. `sub_x/sub_y` follow
/// `yuv420p_to_rgba8`: 1/1 is 4:4:4, 0/0 is monochrome.
pub fn yuv420p_to_rgba16(
  desc : ColorDescription,
  y_plane : Bytes,
  u_plane : Bytes,
  v_plane : Bytes,
  width : Int64,
  height : Int64,
  bit_depth_luma : Int32,
  bit_depth_chroma : Int32,
  sub_x~ : Int32 = 2,
  sub_y~ : Int32 = 2,
) -> Rgba16 raise ColorError {
  let matrix = ColorMatrix::from_matrix_coefficients(desc.matrix)
  if width <= 0L ||
    height <= 0L ||
    width > 1L << 20 ||
    height > 1L << 20 ||
    bit_depth_luma < 8 ||
    bit_depth_luma > 16 ||
    bit_depth_chroma < 8 ||
    bit_depth_chroma > 16 ||
    sub_x < 0 ||
    sub_x > 2 ||
    sub_y < 0 ||
    sub_y > 2 {
    raise InvalidGeometry
  }
  // Only the three formats the decoder produces are meaningful here: 4:2:0,
  // 4:4:4 and monochrome. A mixed pair (0/2, 2/1, …) would silently resize the
  // chroma plane, so refuse it rather than render a wrong picture.
  if (sub_x == 0) != (sub_y == 0) || (sub_x > 0 && sub_y > 0 && sub_x != sub_y) {
    raise InvalidGeometry
  }
  let mono = sub_x == 0 && sub_y == 0
  let sx = (if mono { 1 } else { sub_x } : Int32).to_int64()
  let sy = (if mono { 1 } else { sub_y } : Int32).to_int64()
  let cw = (width + sx - 1L) / sx
  let ch = (height + sy - 1L) / sy
  let luma_size = width * height
  let chroma_size = cw * ch
  let luma_bytes = if bit_depth_luma > 8 { 2L } else { 1L }
  let chroma_bytes = if bit_depth_chroma > 8 { 2L } else { 1L }
  if y_plane.length().to_int64() < luma_size * luma_bytes ||
    (
      !mono &&
      (
        u_plane.length().to_int64() < chroma_size * chroma_bytes ||
        v_plane.length().to_int64() < chroma_size * chroma_bytes
      )
    ) {
    raise InvalidGeometry
  }
  let out_size = luma_size * 8L
  if out_size > 2147483647L {
    raise InvalidGeometry
  }
  let out = FixedArray::make(out_size.to_int(), b'\x00')
  let max_y = (1 << bit_depth_luma) - 1
  for y in 0..<height.to_int() {
    let cy = y.to_int64() / sy
    let row = y.to_int64() * width
    let crow = cy * cw
    for x in 0..<width.to_int() {
      let cx = x.to_int64() / sx
      let yi = (row + x.to_int64()).to_int()
      let ci = (crow + cx).to_int()
      let yv = apply_transfer_to(
        desc,
        read_sample(y_plane, yi, bit_depth_luma),
        max_y,
      )
      let (r, g, b) = if mono {
        // At 16 bits `yv * 65535` overflows Int32 for any sample above
        // 32767. Scale in Int64 and clamp to the 16-bit output range.
        let g = clamp_to(yv.to_int64() * 65535L / max_y.to_int64(), 65535L)
        (g, g, g)
      } else {
        yuv_to_rgb_scaled(
          desc,
          matrix,
          yv,
          read_sample(u_plane, ci, bit_depth_chroma),
          read_sample(v_plane, ci, bit_depth_chroma),
          bit_depth_luma,
          bit_depth_chroma,
          65535,
        )
      }
      let o = yi * 8
      put_be16(out, o, r)
      put_be16(out, o + 2, g)
      put_be16(out, o + 4, b)
      put_be16(out, o + 6, 65535)
    }
  }
  { width, height, data: Bytes::from_array(out), }
}

///|
/// Compose a full-size alpha plane into a 16-bit RGBA picture. The alpha
/// item may itself be 8-bit; its samples are widened to the 16-bit range.
pub fn apply_alpha16(
  image : Rgba16,
  alpha : Bytes,
  bit_depth : Int32,
) -> Rgba16 raise ColorError {
  let size = image.width * image.height
  // 8-bit alpha uses one byte per pixel; 9..16-bit alpha uses two. The
  // scales were swapped, so a valid 8-bit plane was rejected while a short
  // deep plane passed and `read_be16(alpha, i*2)` read past the buffer.
  let bytes_per_pixel = if bit_depth == 8 { 1L } else { 2L }
  let needed = size * 8L
  if (bit_depth != 8 && (bit_depth < 9 || bit_depth > 16)) ||
    needed > 2147483647L ||
    image.data.length().to_int64() < needed ||
    alpha.length().to_int64() < size * bytes_per_pixel {
    raise InvalidGeometry
  }
  let out = FixedArray::make(needed.to_int(), b'\x00')
  let max_v : Int64 = (1L << bit_depth) - 1L
  for i in 0..<size.to_int() {
    let o = i * 8
    let a = if bit_depth == 8 {
      alpha[i].to_int64() * 257L
    } else {
      round_div(read_be16(alpha, i * 2).to_int64() * 65535L, max_v)
    }
    for c in 0..<6 {
      out[o + c] = image.data[o + c]
    }
    put_be16(out, o + 6, clamp_to(a, 65535L))
  }
  { width: image.width, height: image.height, data: Bytes::from_array(out), }
}

///|
/// Down-convert a 16-bit RGBA picture to eight bits (JPEG's input format).
/// The rounding is the same round-half-up used when widening, so an 8-bit
/// source round-trips through the 16-bit path unchanged.
pub fn Rgba16::to_rgba8(self : Rgba16) -> Rgba8 raise ColorError {
  let declared = self.width * self.height * 4L
  if declared > 2147483647L || self.data.length().to_int64() < declared * 2L {
    raise InvalidGeometry
  }
  let out = FixedArray::make(declared.to_int(), b'\x00')
  for i in 0..<declared.to_int() {
    out[i] = round_div(read_be16(self.data, i * 2).to_int64() * 255L, 65535L).to_byte()
  }
  { width: self.width, height: self.height, data: Bytes::from_array(out), }
}

///|
/// Down-convert a big-endian 16-bit sample plane to 8 bits by rounding to
/// the source sample's own depth. Used by the CLI's `--8bit` path: a deep
/// frame carries two bytes per sample, so handing those bytes directly to
/// `yuv420p_to_rgba8` reads the high byte of the first N samples instead of
/// the N samples themselves.
pub fn plane16_to_8(data : Bytes, bit_depth : Int32) -> Bytes raise ColorError {
  if bit_depth < 9 || bit_depth > 16 || data.length() % 2 != 0 {
    raise InvalidGeometry
  }
  let max_v : Int64 = (1L << bit_depth) - 1L
  let out = FixedArray::make(data.length() / 2, b'\x00')
  for i in 0..<out.length() {
    let v = (data[i * 2].to_int64() << 8) | data[i * 2 + 1].to_int64()
    out[i] = round_div(v * 255L, max_v).to_byte()
  }
  Bytes::from_array(out)
}
