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
    ) {
    Ok(out) => out
    Err(_) => return Err(InvalidGrid)
  }
  for i in 0..<tiles.length() {
    let tile = tiles[i]
    if tile.width != tw ||
      tile.height != th ||
      tile.frame.bit_depth_luma != out.bit_depth_luma ||
      tile.frame.bit_depth_chroma != out.bit_depth_chroma {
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
      2L,
      2L,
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
      2L,
      2L,
      bps,
    ) catch {
      _ => return Err(InvalidGeometry)
    }
  }
  Ok(out)
}
