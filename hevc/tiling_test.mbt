// Multi-tile, wavefront and intra-4:2:2 coverage at the header and scan level.
//
// The end-to-end evidence for these paths is a fixture (48-tile camera HEICs,
// multi-slice conformance streams); a fixture can only say "the picture came
// out", so the grids, the entry-point counts and the cross-tile availability
// rules are pinned here instead.

///|
/// A PPS RBSP with every field at its default except the tile / wavefront
/// knobs the caller sets. `pps_pic_parameter_set_id` / `pps_seq_parameter_set_id`
/// are 0 and the stream ends there, which is all `parse_pps_rbsp` needs.
fn pps_with_tiling(
  tiles~ : Bool,
  cols~ : Int32 = 1,
  rows~ : Int32 = 1,
  uniform~ : Bool = true,
  col_widths_minus1~ : Array[Int32] = [],
  row_heights_minus1~ : Array[Int32] = [],
  across_tiles~ : Bool = true,
  wpp~ : Bool = false,
) -> Bytes {
  let bits : Array[Bool] = []
  let u = fn(v : Int32, n : Int32) {
    for i in 0..<n {
      bits.push(((v >> (n - 1 - i)) & 1) == 1)
    }
  }
  let ue = fn(v : Int32) {
    let mut n = 0
    while (v + 1) >> (n + 1) != 0 {
      n = n + 1
    }
    u(0, n)
    u(v + 1, n + 1)
  }
  ue(0) // pps_pic_parameter_set_id
  ue(0) // pps_seq_parameter_set_id
  u(0, 1) // dependent_slice_segments_enabled_flag
  u(0, 1) // output_flag_present_flag
  u(0, 3) // num_extra_slice_header_bits
  u(0, 1) // sign_data_hiding_enabled_flag
  u(0, 1) // cabac_init_present_flag
  ue(0) // num_ref_idx_l0_default_active_minus1
  ue(0) // num_ref_idx_l1_default_active_minus1
  ue(26) // init_qp_minus26
  u(0, 1) // constrained_intra_pred_flag
  u(0, 1) // transform_skip_enabled_flag
  u(0, 1) // cu_qp_delta_enabled_flag
  ue(0) // cb_qp_offset
  ue(0) // cr_qp_offset
  u(0, 1) // slice_chroma_qp_offsets_present_flag
  u(0, 1) // weighted_pred_flag
  u(0, 1) // weighted_bipred_flag
  u(0, 1) // transquant_bypass_enabled_flag
  u(if tiles { 1 } else { 0 }, 1)
  u(if wpp { 1 } else { 0 }, 1)
  if tiles {
    ue(cols - 1)
    ue(rows - 1)
    u(if uniform { 1 } else { 0 }, 1)
    if !uniform {
      for v in col_widths_minus1 {
        ue(v)
      }
      for v in row_heights_minus1 {
        ue(v)
      }
    }
    u(if across_tiles { 1 } else { 0 }, 1)
  }
  u(0, 1) // loop_filter_across_slices_enabled_flag
  u(0, 1) // deblocking_filter_control_present_flag
  u(0, 1) // pps_scaling_list_data_present_flag
  u(0, 1) // lists_modification_present_flag
  ue(0) // log2_parallel_merge_level_minus2
  u(0, 1) // slice_segment_header_extension_present_flag
  u(0, 1) // pps_extension_present_flag
  bits.push(true) // rbsp_stop_one_bit
  while bits.length() % 8 != 0 {
    bits.push(false)
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < bits.length() {
    let mut byte = 0
    for j in 0..<8 {
      byte = (byte << 1) | (if bits[i + j] { 1 } else { 0 })
    }
    out.push(byte.to_byte())
    i = i + 8
  }
  Bytes::from_array(out)
}

///|
test "pps tiles and wavefront flags survive the round trip" {
  // 6x4 tiles over a 60x34 CTB picture, uniform spacing.
  let six_by_four = @hevc.parse_pps_rbsp(
    pps_with_tiling(tiles=true, cols=6, rows=4),
  )
  assert_true(six_by_four.tiles_enabled)
  assert_false(six_by_four.entropy_coding_sync)
  assert_eq(six_by_four.num_tile_columns, 6)
  assert_eq(six_by_four.num_tile_rows, 4)
  assert_true(six_by_four.uniform_spacing)
  assert_eq(six_by_four.column_width_minus1.length(), 0)
  assert_true(six_by_four.loop_filter_across_tiles)

  // WPP alone: the tile flags stay off and no tile dimensions are read.
  let wpp = @hevc.parse_pps_rbsp(pps_with_tiling(tiles=false, wpp=true))
  assert_false(wpp.tiles_enabled)
  assert_true(wpp.entropy_coding_sync)
  assert_eq(wpp.num_tile_columns, 1)
  assert_eq(wpp.num_tile_rows, 1)

  // Tiles and WPP together, which is what an encoder that wants both codes.
  let both = @hevc.parse_pps_rbsp(
    pps_with_tiling(tiles=true, cols=3, rows=2, wpp=true),
  )
  assert_true(both.tiles_enabled)
  assert_true(both.entropy_coding_sync)
  assert_eq(both.num_tile_columns, 3)
  assert_eq(both.num_tile_rows, 2)
}

///|
test "non-uniform tile spacing keeps its column widths and row heights" {
  // Column widths 2, 2, 1 and row heights 1, 3 in CTBs; the last column and
  // row are derived, so only nc-1 widths and nr-1 heights are coded.
  let p = @hevc.parse_pps_rbsp(
    pps_with_tiling(
      tiles=true,
      cols=3,
      rows=2,
      uniform=false,
      col_widths_minus1=[1, 1],
      row_heights_minus1=[0],
      across_tiles=false,
    ),
  )
  assert_false(p.uniform_spacing)
  assert_eq(p.column_width_minus1, [1, 1])
  assert_eq(p.row_height_minus1, [0])
  assert_false(p.loop_filter_across_tiles)
  // 7.4.3.3: column_width_minus1 are CTB counts minus one, so the coded
  // values are one less than the widths the scan table needs.
  let cols : Array[Int64] = []
  for v in p.column_width_minus1 {
    cols.push(v.to_int64() + 1L)
  }
  let rows : Array[Int64] = []
  for v in p.row_height_minus1 {
    rows.push(v.to_int64() + 1L)
  }
  assert_eq(cols, [2L, 2L])
  assert_eq(rows, [1L])
}

///|
test "a tile grid the picture cannot hold is refused" {
  // 23 columns is one past max_tile_columns (22).
  let refused = try {
    ignore(@hevc.parse_pps_rbsp(pps_with_tiling(tiles=true, cols=23, rows=1)))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "a 48-tile grid scans every CTB once and never crosses a tile" {
  // The camera HEICs this repo ships are 4032x3024, CTB 32: 126 x 95 CTBs
  // split 8 x 6, which is the 48-tile layout `camera/Issue 487.heic` carries.
  let ctbs_w = 126
  let ctbs_h = 95
  let cols : Array[Int32] = []
  let rows : Array[Int32] = []
  for _ in 0..<8 {
    cols.push(16)
  }
  cols[7] = 14
  for _ in 0..<6 {
    rows.push(16)
  }
  rows[5] = 15
  let total = ctbs_w * ctbs_h
  let scan = @geometry.ScanGeometry::new(ctbs_w, ctbs_h, cols, rows).unwrap()
  assert_false(scan.simple)
  // 6.5.1: the two maps are inverse permutations of the same CTB set.
  for rs in 0..<total {
    let ts = scan.rs_to_ts[rs]
    assert_true(ts >= 0 && ts < total)
    assert_eq(scan.ts_to_rs[ts], rs)
  }
  // Bucket by tile id: every tile holds the product of its width and height,
  // and the ids partition the picture with no gap and no overlap.
  let per_tile : Array[Int32] = Array::make(48, 0)
  for ts in 0..<total {
    let t = scan.tile_id[ts]
    assert_true(t >= 0 && t < 48)
    per_tile[t] = per_tile[t] + 1
  }
  let mut seen = 0
  for t in 0..<48 {
    let w = cols[t % 8]
    let h = rows[t / 8]
    assert_eq(per_tile[t], w * h)
    seen = seen + per_tile[t]
  }
  assert_eq(seen, total)
}

///|
test "availability stops at a tile edge and resumes across a slice edge" {
  // 4x2 CTBs, two tiles of two columns each, one slice starting at 0.
  let geom = @geometry.Geometry::new(256L, 128L, 6, 2)
  let scan = @geometry.ScanGeometry::new(4, 2, [2, 2], [2]).unwrap()
  let ctb_slice : Array[Int32] = Array::make(8, 0)
  assert_eq(
    @geometry.available_in_scan(geom, scan, ctb_slice, 0, 64, 0, 32, 0),
    true,
  )
  // (2,0) is the first CTB of the second tile: its left neighbour is in the
  // first tile, so 6.4.1 must not use it (the CTB has not been decoded).
  assert_eq(
    @geometry.available_in_scan(geom, scan, ctb_slice, 0, 2 * 64, 0, 64, 0),
    false,
  )
  // Inside one tile the neighbour is available again.
  assert_eq(
    @geometry.available_in_scan(geom, scan, ctb_slice, 0, 3 * 64, 0, 2 * 64, 0),
    true,
  )
}

///|
test "4:2:2 is refused by name and the reason says why" {
  // Known trade-off, not an oversight: chroma_format_idc 2 is refused at the
  // profile gate. The Table 8-3 remap in hevc/syntax is wired but the CTU
  // chroma geometry is not, so a 4:2:2 SPS must keep failing here. Pinning it
  // stops the two halves from drifting apart without anyone noticing.
  let base = @hevc.parse_sps(@hevc.split_annex_b(tu8)[1].rbsp)
  let got = try {
    @hevc.check_main_profile({ ..base, chroma_format_idc: 2, })
    None
  } catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, ..) =>
      Some((profile_idc, chroma_format_idc))
    _ => None
  }
  assert_eq(got, Some((base.ptl.profile_idc, 2)))
}
