///|
/// HEIF grid compositing. The container gives a canvas size and a row-major
/// list of coded tiles; each tile contributes one rectangular patch of its
/// luma/chroma planes. Every offset below stays Int64 — the same 32-bit wrap
/// that would send a single frame outside its allocation would also put a
/// grid tile on the wrong row.

///|
pub suberror GridError {
  /// The grid header, tile count or canvas geometry is inconsistent.
  InvalidGrid
  /// Tiles disagree on size, subsampling or sample depth.
  MismatchedFormat
  /// A tile's declared patch does not fit in its decoded plane.
  InvalidGeometry
}

///|
/// One decoded tile and the rectangle of its plane the grid consumes.
pub(all) struct GridTile {
  frame : Yuv420p
  /// Source origin, already converted from the SPS conformance window.
  x : Int64
  y : Int64
  /// The tile's display size, from `ispe` / `clap`.
  width : Int64
  height : Int64
}

///|
/// Destination byte offset of one patch row, kept as a size computation so a
/// 32-bit build cannot wrap a row past 2 GiB.
fn row_offset(
  x : Int64,
  y : Int64,
  stride : Int64,
  bps : Int64,
  sw : Int64,
  sh : Int64,
) -> Int64 {
  (y / sh * stride + x / sw) * bps
}

///|
fn copy_plane(
  src : FixedArray[Byte],
  dst : FixedArray[Byte],
  sx : Int64,
  sy : Int64,
  dx : Int64,
  dy : Int64,
  w : Int64,
  h : Int64,
  src_width : Int64,
  src_height : Int64,
  dst_width : Int64,
  dst_height : Int64,
  sw : Int64,
  sh : Int64,
  bps : Int64,
) -> Unit raise GridError {
  if sx < 0L ||
    sy < 0L ||
    dx < 0L ||
    dy < 0L ||
    sx % sw != 0L ||
    sy % sh != 0L ||
    sx + w > src_width ||
    sy + h > src_height ||
    dx + w > dst_width ||
    dy + h > dst_height {
    raise InvalidGeometry
  }
  let src_stride = (src_width + sw - 1L) / sw
  let dst_stride = (dst_width + sw - 1L) / sw
  let rows = (h + sh - 1L) / sh
  let cols = (w + sw - 1L) / sw
  if rows * src_stride * bps > src.length().to_int64() ||
    rows * dst_stride * bps > dst.length().to_int64() {
    raise InvalidGeometry
  }
  for row_index in 0..<rows.to_int() {
    let row = row_index.to_int64() * sh
    let so = row_offset(sx, sy + row, src_stride, bps, sw, sh)
    let dst_off = row_offset(dx, dy + row, dst_stride, bps, sw, sh)
    let n = cols * bps
    for i in 0..<n.to_int() {
      dst[dst_off.to_int() + i] = src[so.to_int() + i]
    }
  }
}

///|
/// Compose `rows * cols` tiles onto a `width` by `height` canvas. The last
/// row and column may extend past the canvas; they are clipped, never scaled.
#warnings("-result_error_return")
pub fn stitch_grid(
  tiles : Array[GridTile],
  rows : Int32,
  cols : Int32,
  width : Int64,
  height : Int64,
) -> Result[Yuv420p, GridError] {
  if rows <= 0 ||
    cols <= 0 ||
    width <= 0L ||
    height <= 0L ||
    width > 1L << 20 ||
    height > 1L << 20 ||
    tiles.length().to_int64() != rows.to_int64() * cols.to_int64() {
    return Err(InvalidGrid)
  }
  let first = tiles[0]
  let tw = first.width
  let th = first.height
  let bps = first.frame.bytes_per_sample().to_int64()
  if tw <= 0L ||
    th <= 0L ||
    tw * cols.to_int64() < width ||
    th * rows.to_int64() < height ||
    (cols.to_int64() - 1L) * tw >= width ||
    (rows.to_int64() - 1L) * th >= height {
    return Err(InvalidGrid)
  }
  let out = match
    alloc_picture(
      width,
      height,
      first.frame.bit_depth_luma,
      first.frame.bit_depth_chroma,
      chroma_format_idc=first.frame.chroma_format_idc,
      sub_sampling_x=first.frame.sub_sampling_x,
      sub_sampling_y=first.frame.sub_sampling_y,
    ) {
    Ok(out) => out
    Err(_) => return Err(InvalidGrid)
  }
  for i in 0..<tiles.length() {
    let tile = tiles[i]
    if tile.width != tw ||
      tile.height != th ||
      tile.frame.bit_depth_luma != out.bit_depth_luma ||
      tile.frame.bit_depth_chroma != out.bit_depth_chroma ||
      tile.frame.chroma_format_idc != out.chroma_format_idc ||
      tile.frame.sub_sampling_x != out.sub_sampling_x ||
      tile.frame.sub_sampling_y != out.sub_sampling_y {
      return Err(MismatchedFormat)
    }
    let row = i.to_int64() / cols.to_int64()
    let col = i.to_int64() % cols.to_int64()
    let dx = col * tw
    let dy = row * th
    if dx >= width || dy >= height {
      continue
    }
    let cw = tw.min(width - dx)
    let ch = th.min(height - dy)
    copy_plane(
      tile.frame.y,
      out.y,
      tile.x,
      tile.y,
      dx,
      dy,
      cw,
      ch,
      tile.frame.width,
      tile.frame.height,
      width,
      height,
      1L,
      1L,
      bps,
    ) catch {
      _ => return Err(InvalidGeometry)
    }
    if out.chroma_format_idc != 0 {
      let sw = out.sub_sampling_x.to_int64()
      let sh = out.sub_sampling_y.to_int64()
      copy_plane(
        tile.frame.u,
        out.u,
        tile.x,
        tile.y,
        dx,
        dy,
        cw,
        ch,
        tile.frame.width,
        tile.frame.height,
        width,
        height,
        sw,
        sh,
        bps,
      ) catch {
        _ => return Err(InvalidGeometry)
      }
      copy_plane(
        tile.frame.v,
        out.v,
        tile.x,
        tile.y,
        dx,
        dy,
        cw,
        ch,
        tile.frame.width,
        tile.frame.height,
        width,
        height,
        sw,
        sh,
        bps,
      ) catch {
        _ => return Err(InvalidGeometry)
      }
    }
  }
  Ok(out)
}

///|
/// Fill a plane with the overlay's neutral background. The `iovl` background
/// is 16-bit RGB; the only case the conformance files use is black, but the
/// conversion is kept general with BT.709 limited-range coefficients.
fn fill_background(
  plane : FixedArray[Byte],
  bg : Int32,
  chroma : Bool,
  bit_depth : Int32,
  bps : Int64,
) -> Unit {
  let level = if chroma {
    let c = 128.0 + bg.to_double() * 224.0 / 65535.0 - 112.0
    (c * (1L << (bit_depth - 8)).to_double()).round().to_int()
  } else {
    let y = 16.0 + bg.to_double() * 219.0 / 65535.0
    (y * (1L << (bit_depth - 8)).to_double()).round().to_int()
  }
  let value = level.clamp(min=0, max=(1 << bit_depth) - 1)
  if bps == 1L {
    let byte = value.to_byte()
    for i in 0..<plane.length() {
      plane[i] = byte
    }
  } else {
    for i in 0..<(plane.length() / 2) {
      plane[i * 2] = (value >> 8).to_byte()
      plane[i * 2 + 1] = (value & 255).to_byte()
    }
  }
}

///|
/// Compose `iovl` layers onto one canvas. Each layer keeps its own decoded
/// rectangle and is placed at the signed offset from the overlay payload;
/// layers later in the list cover earlier ones, and parts outside the canvas
/// are clipped. 4:2:0 chroma cannot represent odd offsets, so those are
/// rejected rather than silently shifted by half a chroma sample.
#warnings("-result_error_return")
pub fn stitch_overlay(
  tiles : Array[GridTile],
  offsets : Array[(Int64, Int64)],
  width : Int64,
  height : Int64,
  background : Array[Int32],
) -> Result[Yuv420p, GridError] {
  if width <= 0L ||
    height <= 0L ||
    width > 1L << 20 ||
    height > 1L << 20 ||
    tiles.length() != offsets.length() ||
    tiles.length() == 0 {
    return Err(InvalidGrid)
  }
  let first = tiles[0]
  let bps = first.frame.bytes_per_sample().to_int64()
  let out = match
    alloc_picture(
      width,
      height,
      first.frame.bit_depth_luma,
      first.frame.bit_depth_chroma,
      chroma_format_idc=first.frame.chroma_format_idc,
      sub_sampling_x=first.frame.sub_sampling_x,
      sub_sampling_y=first.frame.sub_sampling_y,
    ) {
    Ok(out) => out
    Err(_) => return Err(InvalidGrid)
  }
  if background.length() >= 3 {
    let r = background[0]
    let g = background[1]
    let b = background[2]
    let y16 = (0.2126 * r.to_double() +
    0.7152 * g.to_double() +
    0.0722 * b.to_double()).to_int()
    let u16 = (-0.114572 * r.to_double() -
    0.385428 * g.to_double() +
    0.5 * b.to_double() +
    128.0).to_int()
    let v16 = (0.5 * r.to_double() -
    0.454153 * g.to_double() -
    0.045847 * b.to_double() +
    128.0).to_int()
    fill_background(out.y, y16, false, out.bit_depth_luma, bps)
    if out.chroma_format_idc != 0 {
      fill_background(out.u, u16, true, out.bit_depth_chroma, bps)
      fill_background(out.v, v16, true, out.bit_depth_chroma, bps)
    }
  }
  for i in 0..<tiles.length() {
    let tile = tiles[i]
    if tile.frame.bit_depth_luma != out.bit_depth_luma ||
      tile.frame.bit_depth_chroma != out.bit_depth_chroma {
      return Err(MismatchedFormat)
    }
    let (raw_dx, raw_dy) = offsets[i]
    let sx0 = tile.x + (if raw_dx < 0L { -raw_dx } else { 0L })
    let sy0 = tile.y + (if raw_dy < 0L { -raw_dy } else { 0L })
    let dx = raw_dx.max(0L)
    let dy = raw_dy.max(0L)
    let cw = (tile.width - (sx0 - tile.x)).min(width - dx)
    let ch = (tile.height - (sy0 - tile.y)).min(height - dy)
    if cw <= 0L || ch <= 0L || sx0 < tile.x || sy0 < tile.y {
      continue
    }
    if out.chroma_format_idc != 0 &&
      (
        dx % out.sub_sampling_x.to_int64() != 0L ||
        dy % out.sub_sampling_y.to_int64() != 0L ||
        sx0 % out.sub_sampling_x.to_int64() != 0L ||
        sy0 % out.sub_sampling_y.to_int64() != 0L
      ) {
      return Err(InvalidGeometry)
    }
    copy_plane(
      tile.frame.y,
      out.y,
      sx0,
      sy0,
      dx,
      dy,
      cw,
      ch,
      tile.frame.width,
      tile.frame.height,
      width,
      height,
      1L,
      1L,
      bps,
    ) catch {
      _ => return Err(InvalidGeometry)
    }
    if out.chroma_format_idc != 0 {
      let sw = out.sub_sampling_x.to_int64()
      let sh = out.sub_sampling_y.to_int64()
      copy_plane(
        tile.frame.u,
        out.u,
        sx0,
        sy0,
        dx,
        dy,
        cw,
        ch,
        tile.frame.width,
        tile.frame.height,
        width,
        height,
        sw,
        sh,
        bps,
      ) catch {
        _ => return Err(InvalidGeometry)
      }
      copy_plane(
        tile.frame.v,
        out.v,
        sx0,
        sy0,
        dx,
        dy,
        cw,
        ch,
        tile.frame.width,
        tile.frame.height,
        width,
        height,
        sw,
        sh,
        bps,
      ) catch {
        _ => return Err(InvalidGeometry)
      }
    }
  }
  Ok(out)
}
