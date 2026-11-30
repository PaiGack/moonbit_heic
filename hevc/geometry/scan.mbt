// 6.5.1 tile scan conversion and 6.4.1 neighbour availability for pictures
// split into tiles and/or several slice segments. With a single tile starting
// at CTB 0 the scan is the identity and `simpleAvail` is true, so every call
// reduces to the z-scan address comparison `Geometry::available` already
// performed for the M3 fast path. Nothing here changes that fast path; the
// caller passes the identity maps built by `ScanGeometry::single` there.

///|
/// The 6.5.1 raster-to-tile-scan and tile-to-raster maps plus a tile id per
/// coding tree block, mirroring upstream's `rsToTs` / `tsToRs` / `tileID`.
pub(all) struct ScanGeometry {
  rs_to_ts : Array[Int32]
  ts_to_rs : Array[Int32]
  tile_id : Array[Int32]
  /// Whether 6.4.1's simple availability shortcut applies: one tile, one
  /// slice starting at raster address zero.
  simple : Bool
}

///|
/// The identity scan of one tile (raster address == tile-scan address).
pub fn ScanGeometry::single(n_ctbs : Int32) -> ScanGeometry {
  let rs : Array[Int32] = Array::make(n_ctbs, 0)
  let ts : Array[Int32] = Array::make(n_ctbs, 0)
  let id : Array[Int32] = Array::make(n_ctbs, 0)
  for i in 0..<n_ctbs {
    rs[i] = i
    ts[i] = i
  }
  { rs_to_ts: rs, ts_to_rs: ts, tile_id: id, simple: true, }
}

///|
/// `CtbAddrInPic` -> `CtbAddrInTs` of 6.5.1 and the tile id of each CTB.
/// `col_widths` / `row_heights` are the PPS's integer CTB counts; their sum
/// must equal the picture's CTB grid (checked by the caller).
pub fn ScanGeometry::new(
  ctbs_w : Int32,
  ctbs_h : Int32,
  col_widths : Array[Int32],
  row_heights : Array[Int32],
) -> ScanGeometry? {
  let nc = col_widths.length()
  let nr = row_heights.length()
  if nc < 1 || nr < 1 || nc > ctbs_w || nr > ctbs_h {
    return None
  }
  let col_bd : Array[Int32] = Array::make(nc + 1, 0)
  let row_bd : Array[Int32] = Array::make(nr + 1, 0)
  for i in 0..<nc {
    if col_widths[i] <= 0 {
      return None
    }
    col_bd[i + 1] = col_bd[i] + col_widths[i]
  }
  for i in 0..<nr {
    if row_heights[i] <= 0 {
      return None
    }
    row_bd[i + 1] = row_bd[i] + row_heights[i]
  }
  if col_bd[nc] != ctbs_w || row_bd[nr] != ctbs_h {
    return None
  }
  let n = ctbs_w * ctbs_h
  let rs : Array[Int32] = Array::make(n, 0)
  let ts : Array[Int32] = Array::make(n, 0)
  let id : Array[Int32] = Array::make(n, 0)
  for rs_addr in 0..<n {
    let x = rs_addr % ctbs_w
    let y = rs_addr / ctbs_w
    let mut tx = 0
    let mut ty = 0
    for i in 0..<nc {
      if x >= col_bd[i] {
        tx = i
      }
    }
    for i in 0..<nr {
      if y >= row_bd[i] {
        ty = i
      }
    }
    let mut addr = 0
    for i in 0..<tx {
      addr = addr + row_heights[ty] * col_widths[i]
    }
    for i in 0..<ty {
      addr = addr + ctbs_w * row_heights[i]
    }
    addr = addr + (y - row_bd[ty]) * col_widths[tx] + x - col_bd[tx]
    if addr < 0 || addr >= n {
      return None
    }
    rs[rs_addr] = addr
    ts[addr] = rs_addr
    id[addr] = ty * nc + tx
  }
  Some({ rs_to_ts: rs, ts_to_rs: ts, tile_id: id, simple: false, })
}

///|
/// 6.4.1 neighbour availability. `slice_addr` is the first raster CTB address
/// of the current slice segment, and `ctb_slice` records the independent
/// slice segment address of every raster CTB decoded so far (-1 when it has
/// not been decoded yet). Compared with `Geometry::available`, this also
/// rejects neighbours in another tile or in another slice segment.
pub fn available_in_scan(
  geom : Geometry,
  scan : ScanGeometry,
  ctb_slice : Array[Int32],
  slice_addr : Int32,
  x_curr : Int32,
  y_curr : Int32,
  x_n : Int32,
  y_n : Int32,
) -> Bool {
  if !geom.available(x_curr, y_curr, x_n, y_n) {
    return false
  }
  if scan.simple && slice_addr == 0 {
    return true
  }
  let cw = geom.ctbs_w
  let rs_cur = (y_curr >> geom.ctb_log2) * cw + (x_curr >> geom.ctb_log2)
  let rs_n = (y_n >> geom.ctb_log2) * cw + (x_n >> geom.ctb_log2)
  if rs_cur < 0 ||
    rs_cur >= scan.rs_to_ts.length() ||
    rs_n < 0 ||
    rs_n >= scan.rs_to_ts.length() {
    return false
  }
  if scan.tile_id[scan.rs_to_ts[rs_cur]] != scan.tile_id[scan.rs_to_ts[rs_n]] {
    return false
  }
  rs_n >= 0 && rs_n < ctb_slice.length() && ctb_slice[rs_n] == slice_addr
}
