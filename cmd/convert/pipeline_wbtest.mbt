///|
/// The VUI colour fallback: matrix=2 (unspecified) must keep the default
/// matrix but still carry `video_full_range_flag` over. IMG_1034 declares
/// matrix=2/full-range=1; losing the flag drops its PSNR from 44.29 to 28.52
/// dB against the official libheif output.
test "unspecified matrix still carries full-range" {
  let desc = match vui_color_description(2, 2, true) {
    Some(d) => d
    None => abort("matrix=2 with full range must produce a description")
  }
  let default = @color.ColorDescription::default()
  assert_eq(desc.matrix, default.matrix)
  assert_eq(desc.transfer, default.transfer)
  assert_true(desc.full_range)
}

///|
/// The same rule must not accidentally change the limited-range case: an
/// unspecified matrix with full_range=0 stays on the default description.
test "unspecified matrix with limited range stays default" {
  let desc = match vui_color_description(2, 2, false) {
    Some(d) => d
    None => abort("matrix=2 must produce a description")
  }
  let default = @color.ColorDescription::default()
  assert_eq(desc.matrix, default.matrix)
  assert_eq(desc.transfer, default.transfer)
  assert_false(desc.full_range)
}

///|
/// Issue 487 tiles declare BT.601 full range (matrix=6, transfer=6); that
/// declaration must pass through untouched.
test "explicit BT.601 VUI is honoured verbatim" {
  let desc = match vui_color_description(6, 6, true) {
    Some(d) => d
    None => abort("BT.601 VUI must produce a description")
  }
  assert_eq(desc.matrix, 6)
  assert_eq(desc.transfer, 6)
  assert_true(desc.full_range)
}

///|
/// A non-identity transfer is still not a colour declaration this pipeline
/// can act on: the caller keeps its default rather than rendering it.
test "non-identity transfer is not a colour declaration" {
  assert_true(vui_color_description(1, 16, true) is None)
  assert_true(vui_color_description(6, 16, false) is None)
}
