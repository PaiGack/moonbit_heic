// MIAF 7.3.6.7 transformations: irot, imir and the clean aperture. These run
// on the RGBA picture after colour conversion, in the order the specification
// mandates: crop first, then rotate, then mirror. The same pixel-moving code
// drives 8-bit (4 bytes/pixel) and 16-bit (8 bytes/pixel) pictures: only the
// stride differs.

///|
/// Why a transformation cannot be applied.
pub suberror TransformError {
  /// A crop rectangle that leaves the picture.
  InvalidCrop
  /// A picture whose size cannot be indexed.
  InvalidGeometry
}

///|
/// The orientation an `irot` / `imir` pair describes.
pub(all) struct Orientation {
  /// Quarter turns anticlockwise, 0..=3.
  angle : Int32
  /// `Some(axis)` for `imir`: 0 = vertical axis, 1 = horizontal axis.
  mirror : Int32?
}

///|
/// A clean aperture in whole pixels, applied before rotation.
pub(all) struct Crop {
  width : Int64
  height : Int64
  x : Int64
  y : Int64
}

///|
fn pixel_byte_size(
  w : Int64,
  h : Int64,
  bpp : Int64,
) -> Int64 raise TransformError {
  if w <= 0L || h <= 0L || w > 16777216L / h || w * h * bpp > 2147483647L {
    raise InvalidGeometry
  }
  w * h * bpp
}

///|
/// The pixel buffer a transform actually moves. `bpp` is 4 for Rgba8 and 8
/// for Rgba16; every offset below is computed in 64 bits and narrowed once.
fn crop_pixels(
  data : Bytes,
  w : Int64,
  h : Int64,
  bpp : Int64,
  rect : Crop,
) -> (Bytes, Int64, Int64) raise TransformError {
  // The pixel structs are pub(all); a caller can build one with a backing
  // buffer shorter than its declared geometry. Never index past the buffer.
  let expected = pixel_byte_size(w, h, bpp)
  if data.length().to_int64() < expected {
    raise InvalidGeometry
  }
  if rect.x < 0L ||
    rect.y < 0L ||
    rect.width <= 0L ||
    rect.height <= 0L ||
    rect.x > w - rect.width ||
    rect.y > h - rect.height {
    raise InvalidCrop
  }
  let out_size = pixel_byte_size(rect.width, rect.height, bpp)
  let out = FixedArray::make(out_size.to_int(), b'\x00')
  for y in 0..<rect.height.to_int() {
    let src = ((rect.y + y.to_int64()) * w + rect.x) * bpp
    let dst = y.to_int64() * rect.width * bpp
    for i in 0..<(rect.width * bpp).to_int() {
      out[dst.to_int() + i] = data[src.to_int() + i]
    }
  }
  (Bytes::from_array(out), rect.width, rect.height)
}

///|
/// Crop an RGBA picture. The rectangle is checked against the stored picture,
/// so a malformed `clap` is reported rather than reading outside the buffer.
pub fn crop(
  image : @color.Rgba8,
  rect : Crop,
) -> @color.Rgba8 raise TransformError {
  let (data, w, h) = crop_pixels(
    image.data,
    image.width,
    image.height,
    4L,
    rect,
  )
  { width: w, height: h, data, }
}

///|
/// Crop a 16-bit RGBA picture.
pub fn crop16(
  image : @color.Rgba16,
  rect : Crop,
) -> @color.Rgba16 raise TransformError {
  let (data, w, h) = crop_pixels(
    image.data,
    image.width,
    image.height,
    8L,
    rect,
  )
  { width: w, height: h, data, }
}

///|
/// libheif's `rotate_ccw(90)`: output is (h, w), out(x, y) = in(w-1-y, x).
/// This is the mapping of an `irot` box whose angle byte is 1.
fn rotate_ccw90_pixels(
  data : Bytes,
  w : Int64,
  h : Int64,
  bpp : Int64,
) -> (Bytes, Int64, Int64) {
  let out = FixedArray::make(data.length(), b'\x00')
  for oy in 0..<w.to_int() {
    for ox in 0..<h.to_int() {
      let sx = w - 1L - oy.to_int64()
      let sy = ox.to_int64()
      let s = (sy * w + sx) * bpp
      let d = (oy.to_int64() * h + ox.to_int64()) * bpp
      for c in 0..<bpp.to_int() {
        out[d.to_int() + c] = data[s.to_int() + c]
      }
    }
  }
  (Bytes::from_array(out), h, w)
}

///|
fn rotate180_pixels(
  data : Bytes,
  w : Int64,
  h : Int64,
  bpp : Int64,
) -> (Bytes, Int64, Int64) {
  let out = FixedArray::make(data.length(), b'\x00')
  for y in 0..<h.to_int() {
    for x in 0..<w.to_int() {
      let s = (y.to_int64() * w + x.to_int64()) * bpp
      let d = ((h - 1L - y.to_int64()) * w + w - 1L - x.to_int64()) * bpp
      for c in 0..<bpp.to_int() {
        out[d.to_int() + c] = data[s.to_int() + c]
      }
    }
  }
  (Bytes::from_array(out), w, h)
}

///|
/// libheif's `rotate_ccw(270)`: output is (h, w), out(x, y) = in(y, h-1-x).
/// This is the mapping of an `irot` box whose angle byte is 3.
fn rotate_ccw270_pixels(
  data : Bytes,
  w : Int64,
  h : Int64,
  bpp : Int64,
) -> (Bytes, Int64, Int64) {
  let out = FixedArray::make(data.length(), b'\x00')
  for oy in 0..<w.to_int() {
    for ox in 0..<h.to_int() {
      let sx = oy.to_int64()
      let sy = h - 1L - ox.to_int64()
      let s = (sy * w + sx) * bpp
      let d = (oy.to_int64() * h + ox.to_int64()) * bpp
      for c in 0..<bpp.to_int() {
        out[d.to_int() + c] = data[s.to_int() + c]
      }
    }
  }
  (Bytes::from_array(out), h, w)
}

///|
/// Flip x (left <-> right). libheif calls this the horizontal direction,
/// but an `imir` box with axis=0 selects the other branch below.
fn flip_x_pixels(data : Bytes, w : Int64, h : Int64, bpp : Int64) -> Bytes {
  let out = FixedArray::make(data.length(), b'\x00')
  for y in 0..<h.to_int() {
    for x in 0..<w.to_int() {
      let s = (y.to_int64() * w + x.to_int64()) * bpp
      let d = (y.to_int64() * w + w - 1L - x.to_int64()) * bpp
      for c in 0..<bpp.to_int() {
        out[d.to_int() + c] = data[s.to_int() + c]
      }
    }
  }
  Bytes::from_array(out)
}

///|
/// Flip y (top <-> bottom). libheif calls this the vertical direction;
/// an `imir` box with axis=0 selects it.
fn flip_y_pixels(data : Bytes, w : Int64, h : Int64, bpp : Int64) -> Bytes {
  let out = FixedArray::make(data.length(), b'\x00')
  for y in 0..<h.to_int() {
    for x in 0..<w.to_int() {
      let s = (y.to_int64() * w + x.to_int64()) * bpp
      let d = ((h - 1L - y.to_int64()) * w + x.to_int64()) * bpp
      for c in 0..<bpp.to_int() {
        out[d.to_int() + c] = data[s.to_int() + c]
      }
    }
  }
  Bytes::from_array(out)
}

///|
/// Apply `irot` (0/1/2/3 quarter turns anticlockwise) then `imir` to a raw
/// pixel buffer. MIAF 7.3.6.7 puts rotation first, mirror second.
///
/// The mappings here are the ones libheif 1.23.6 actually implements: an
/// `irot` byte of 1 is `rotate_ccw(90)` and 3 is `rotate_ccw(270)`; an `imir`
/// byte of 0 is libheif's vertical mirror direction (flip y) and 1 is its
/// horizontal direction (flip x). The axis number names the mirror axis, not
/// the direction the samples travel, so reading it as "0 = flip x" produces
/// an image that only matches the official one after a 180-degree turn.
fn orient_pixels(
  data : Bytes,
  w : Int64,
  h : Int64,
  bpp : Int64,
  orientation : Orientation,
) -> (Bytes, Int64, Int64) raise TransformError {
  let expected = pixel_byte_size(w, h, bpp)
  if data.length().to_int64() < expected ||
    orientation.angle < 0 ||
    orientation.angle > 3 {
    raise InvalidGeometry
  }
  let (turned, tw, th) = match orientation.angle {
    0 => (data, w, h)
    1 => rotate_ccw90_pixels(data, w, h, bpp)
    2 => rotate180_pixels(data, w, h, bpp)
    3 => rotate_ccw270_pixels(data, w, h, bpp)
    _ => raise InvalidGeometry
  }
  match orientation.mirror {
    None => (turned, tw, th)
    Some(axis) =>
      match axis {
        0 => (flip_y_pixels(turned, tw, th, bpp), tw, th)
        1 => (flip_x_pixels(turned, tw, th, bpp), tw, th)
        _ => raise InvalidGeometry
      }
  }
}

///|
/// Apply `irot` then `imir` to an 8-bit RGBA picture.
pub fn orient(
  image : @color.Rgba8,
  orientation : Orientation,
) -> @color.Rgba8 raise TransformError {
  let (data, w, h) = orient_pixels(
    image.data,
    image.width,
    image.height,
    4L,
    orientation,
  )
  { width: w, height: h, data, }
}

///|
/// Apply `irot` then `imir` to a 16-bit RGBA picture.
pub fn orient16(
  image : @color.Rgba16,
  orientation : Orientation,
) -> @color.Rgba16 raise TransformError {
  let (data, w, h) = orient_pixels(
    image.data,
    image.width,
    image.height,
    8L,
    orientation,
  )
  { width: w, height: h, data, }
}

///|
/// Build the pipeline's own `Rgba8` from raw RGBA bytes, for tests and for
/// callers that already have a decoded RGBA buffer.
pub fn rgba8(
  width : Int64,
  height : Int64,
  data : Bytes,
) -> @color.Rgba8 raise TransformError {
  let expected = pixel_byte_size(width, height, 4L)
  if data.length().to_int64() < expected {
    raise InvalidGeometry
  }
  { width, height, data, }
}

///|
/// Build an `Rgba16` from raw big-endian RGBA bytes.
pub fn rgba16(
  width : Int64,
  height : Int64,
  data : Bytes,
) -> @color.Rgba16 raise TransformError {
  let expected = pixel_byte_size(width, height, 8L)
  if data.length().to_int64() < expected {
    raise InvalidGeometry
  }
  { width, height, data, }
}

///|
/// The description of one decoded item: everything the render pipeline needs
/// that is not already in the pixel buffer.
pub(all) struct RenderInput {
  /// The decoded luma/chroma planes and their geometry. For 4:4:4
  /// `sub_sampling_x/y = 1`; for monochrome both are 0. Defaults keep
  /// existing 4:2:0 callers byte-identical.
  y : Bytes
  u : Bytes
  v : Bytes
  width : Int64
  height : Int64
  sub_sampling_x : Int32
  sub_sampling_y : Int32
  /// Colour description from `colr` (or the bitstream's VUI).
  color : @color.ColorDescription
  /// `irot` / `imir`.
  orientation : Orientation
  /// `clap` clean aperture, already in stored-picture coordinates.
  crop_rect : Crop?
  /// `auxC` alpha plane, when the item has one.
  alpha : Bytes?
  /// `colr`/`prof` ICC payload, passed through to PNG `iCCP` / JPEG `APP2`.
  icc : Bytes?
}

///|
/// The 8..16-bit counterpart of `RenderInput`. The three planes and alpha
/// carry big-endian 16-bit samples whenever the source is deeper than 8 bits.
pub(all) struct RenderInput16 {
  y : Bytes
  u : Bytes
  v : Bytes
  width : Int64
  height : Int64
  bit_depth_luma : Int32
  bit_depth_chroma : Int32
  sub_sampling_x : Int32
  sub_sampling_y : Int32
  color : @color.ColorDescription
  orientation : Orientation
  crop_rect : Crop?
  alpha : Bytes?
  alpha_depth : Int32
  icc : Bytes?
}

///|
/// Render a decoded item to an RGBA picture, applying the transformations in
/// MIAF 7.3.6.7 order: clean aperture, colour conversion, alpha, then the
/// rotation/mirror pair.
pub fn render(input : RenderInput) -> @color.Rgba8 raise Error {
  let mut img = @color.yuv420p_to_rgba8(
    input.color,
    input.y,
    input.u,
    input.v,
    input.width,
    input.height,
    sub_x=input.sub_sampling_x,
    sub_y=input.sub_sampling_y,
  )
  let mut alpha = input.alpha
  if input.crop_rect is Some(rect) && alpha is Some(a) {
    alpha = Some(
      crop_aux(a, input.width, input.height, 1L, rect) catch {
        _ => raise InvalidGeometry
      },
    )
  }
  match input.crop_rect {
    None => ()
    Some(rect) => img = crop(img, rect)
  }
  match alpha {
    None => ()
    Some(a) => img = @color.apply_alpha(img, a)
  }
  orient(img, input.orientation)
}

///|
/// Render a deep decoded item to a 16-bit RGBA picture.
pub fn render16(input : RenderInput16) -> @color.Rgba16 raise Error {
  let mut img = @color.yuv420p_to_rgba16(
    input.color,
    input.y,
    input.u,
    input.v,
    input.width,
    input.height,
    input.bit_depth_luma,
    input.bit_depth_chroma,
    sub_x=input.sub_sampling_x,
    sub_y=input.sub_sampling_y,
  )
  let mut alpha = input.alpha
  if input.crop_rect is Some(rect) && alpha is Some(a) {
    let bpp = if input.alpha_depth == 8 { 1L } else { 2L }
    alpha = Some(
      crop_aux(a, input.width, input.height, bpp, rect) catch {
        _ => raise InvalidGeometry
      },
    )
  }
  match input.crop_rect {
    None => ()
    Some(rect) => img = crop16(img, rect)
  }
  match alpha {
    None => ()
    Some(a) => img = @color.apply_alpha16(img, a, input.alpha_depth)
  }
  orient16(img, input.orientation)
}

///|
/// Build a `ColorDescription` from the `colr` box fields. Without `nclx` the
/// item declares no colour at all, so the decoder's default description
/// applies. An ICC-only `colr` is not a matrix declaration either: it is
/// carried through to the output container verbatim, uninterpreted.
pub fn color_from_colr(
  matrix : Int32,
  transfer : Int32,
  full_range : Bool,
  has_nclx : Bool,
) -> @color.ColorDescription {
  if has_nclx {
    @color.ColorDescription::new(matrix, transfer, full_range)
  } else {
    @color.ColorDescription::default()
  }
}

///|
pub fn Crop::new(width : Int64, height : Int64, x : Int64, y : Int64) -> Crop {
  { width, height, x, y, }
}

///|
pub fn Orientation::new(angle : Int32, mirror : Int32?) -> Orientation {
  { angle, mirror, }
}

///|
/// Crop a full-size auxiliary plane (alpha) to the same clean aperture as
/// the colour picture before compositing. `bpp` is 1 for 8-bit alpha and 2
/// for 9..16-bit alpha. The aperture is defined in stored-picture pixels,
/// so it must be applied to the alpha plane as well.
pub fn crop_aux(
  data : Bytes,
  width : Int64,
  height : Int64,
  bpp : Int64,
  rect : Crop,
) -> Bytes raise TransformError {
  let (cropped, _, _) = crop_pixels(data, width, height, bpp, rect)
  cropped
}
