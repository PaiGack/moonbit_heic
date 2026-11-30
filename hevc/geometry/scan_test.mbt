// Tests for the 6.5.1 tile scan and the 6.4.1 availability checks that go
// with it. The single-tile identity path is value-for-value what the M3 fast
// path already used; these tests pin the new multi-tile behavior.

///|
test "single-tile scan is the identity" {
  let s = @geometry.ScanGeometry::single(6)
  for i in 0..<6 {
    assert_eq(s.rs_to_ts[i], i)
    assert_eq(s.ts_to_rs[i], i)
    assert_eq(s.tile_id[i], 0)
  }
  assert_true(s.simple)
}

///|
test "tile scan follows 6.5.1 column-major tile order" {
  // 2 columns of widths 2 and 1, 2 rows of heights 1 and 2 on a 3x3 grid.
  let s = @geometry.ScanGeometry::new(3, 3, [2, 1], [1, 2]).unwrap()
  // Raster: 0 1 2 / 3 4 5 / 6 7 8; tile 0 = cols 0-1 row 0 = {0,1},
  // tile 1 = col 2 row 0 = {2}, tile 2 = cols 0-1 rows 1-2 = {3,4,6,7},
  // tile 3 = col 2 rows 1-2 = {5,8}. Tile scan visits each tile in raster
  // order, so the sequence is 0,1 | 2 | 3,4,6,7 | 5,8.
  assert_eq(s.rs_to_ts, [0, 1, 2, 3, 4, 7, 5, 6, 8])
  assert_eq(s.ts_to_rs, [0, 1, 2, 3, 4, 6, 7, 5, 8])
  assert_eq(s.tile_id[0], 0)
  assert_eq(s.tile_id[s.rs_to_ts[2]], 1)
  assert_eq(s.tile_id[s.rs_to_ts[3]], 2)
  assert_eq(s.tile_id[s.rs_to_ts[5]], 3)
}

///|
test "tile geometry rejects inconsistent widths" {
  assert_true(@geometry.ScanGeometry::new(3, 3, [2], [1, 2]) is None)
  assert_true(@geometry.ScanGeometry::new(3, 3, [2, 2], [3]) is None)
}

///|
test "availability rejects a neighbour across a tile boundary" {
  // 8x8 CTBs with four 4x4 tiles, one CTB per tile column/row pair.
  let geom = @geometry.Geometry::new(256L, 256L, 6, 2)
  let scan = @geometry.ScanGeometry::new(4, 4, [2, 2], [2, 2]).unwrap()
  let owners : Array[Int32] = Array::make(16, 0)
  // Current CTB (1,1) raster address 5, left neighbour (0,1) address 4 is in
  // the same tile; the neighbour above-right at (2,0) is in another tile.
  assert_true(@geometry.available_in_scan(geom, scan, owners, 0, 64, 64, 0, 64))
  assert_false(
    @geometry.available_in_scan(geom, scan, owners, 0, 64, 64, 128, 0),
  )
  // A neighbour from a different slice segment is unavailable even when it
  // precedes the current CTB and sits in the same tile.
  owners[4] = 4
  assert_false(
    @geometry.available_in_scan(geom, scan, owners, 5, 64, 64, 0, 64),
  )
}
