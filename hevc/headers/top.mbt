///|
/// Slice-layer parsing lands in M2.
///
/// `@hevc` already parses VPS / SPS / PPS in place; this package is where
/// `slice_segment_header()` and its dependent-parameter-set neighbours go, so
/// that `@hevc` keeps owning only the parameter sets. Creating the package in
/// M0 fixes its position in the tree — and the rule that sizes stay `Int64`.
/// A conformance window that leaves no picture behind.
pub suberror Degenerate

///|
/// Width of the picture in luma samples, after conformance cropping.
///
/// The real implementation reads an SPS; this stub exists so the package has
/// one exercised entry point in M0. Widths are `Int64` because that is what
/// every size in the decoder is.
pub fn cropped_width(
  pic_width_in_luma_samples : Int64,
  conf_win_left : Int64,
  conf_win_right : Int64,
) -> Int64 raise Degenerate {
  let width = pic_width_in_luma_samples - (conf_win_left + conf_win_right)
  guard width > 0 else { raise Degenerate }
  width
}
