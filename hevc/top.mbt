///|
/// Error of an HEVC bitstream that cannot be decoded.
pub suberror Invalid

///|
/// Error of an HEVC bitstream using a feature this port does not implement.
pub suberror Unsupported

///|
/// Error of an access unit that carries an enhancement layer.
///
/// Scalable / multiview HEVC is not implemented. `layer_id` names the layer a
/// NAL belongs to (7.4.1); only layer 0 is the ordinary base-layer picture this
/// port can decode. An enhancement layer is not silently decoded as base —
/// the caller decides whether to display the base layer by filtering before
/// the access unit reaches here.
pub suberror UnsupportedLayer {
  /// The smallest `nuh_layer_id` above zero found in the access unit.
  UnsupportedLayer(nuh_layer_id~ : Int32)
}

///|
/// Error of a bitstream outside the profiles this port decodes: Main,
/// Main 10, Main Still Picture and Range Extensions in 4:2:0, 8..16 bit.
///
/// Separate from `Unsupported` because the two say different things to a
/// caller. `Unsupported` is a feature this port has not written yet;
/// `UnsupportedProfile` is a picture this port will never decode, and it
/// carries the three values that put the bitstream out of scope so the
/// complaint names them instead of leaving a reader to guess.
pub suberror UnsupportedProfile {
  /// `general_profile_idc` of Table A.1, then `chroma_format_idc`, then the
  /// luma sample size: the three values that put a bitstream out of scope.
  UnsupportedProfile(
    profile_idc~ : Int32,
    chroma_format_idc~ : Int32,
    bit_depth_luma~ : Int32,
  )
}

///|
/// The profiles whose 4:2:0 toolset this port decodes: Main (A.3.2), Main 10,
/// Main Still Picture (the same toolset under another id) and Range Extensions.
/// The gate is capability-based as upstream is: profile ids name a toolset,
/// while the sample depth is checked separately below.
let profile_main : Int32 = 1

///|
let profile_main_10 : Int32 = 2

///|
let profile_main_still : Int32 = 3

///|
let profile_range_extensions : Int32 = 4

///|
/// Whether a sequence parameter set stays inside the 4:2:0, 8..16-bit subset
/// this port decodes. A caller that wants to know before parsing a whole
/// picture asks this; `parse_sps` runs it itself and answers with
/// `UnsupportedProfile`.
pub fn check_main_profile(sps : SPS) -> Unit raise Error {
  if sps.ptl.profile_idc != profile_main &&
    sps.ptl.profile_idc != profile_main_10 &&
    sps.ptl.profile_idc != profile_main_still &&
    sps.ptl.profile_idc != profile_range_extensions {
    raise UnsupportedProfile(
      profile_idc=sps.ptl.profile_idc,
      chroma_format_idc=sps.chroma_format_idc,
      bit_depth_luma=sps.bit_depth_luma,
    )
  }
  if sps.chroma_format_idc != 1 {
    raise UnsupportedProfile(
      profile_idc=sps.ptl.profile_idc,
      chroma_format_idc=sps.chroma_format_idc,
      bit_depth_luma=sps.bit_depth_luma,
    )
  }
  // Range Extensions allow a separate colour plane, but 4:0:0 is the only
  // format it applies to, and that has already been refused above.
  if sps.separate_colour_plane {
    raise UnsupportedProfile(
      profile_idc=sps.ptl.profile_idc,
      chroma_format_idc=sps.chroma_format_idc,
      bit_depth_luma=sps.bit_depth_luma,
    )
  }
  // 7.4.3.2 allows 8..16 bits; parse_sps has already rejected anything past
  // 16, so a bad depth here only arrives through a hand-edited SPS value.
  if sps.bit_depth_luma < 8 ||
    sps.bit_depth_luma > 16 ||
    sps.bit_depth_chroma < 8 ||
    sps.bit_depth_chroma > 16 {
    raise UnsupportedProfile(
      profile_idc=sps.ptl.profile_idc,
      chroma_format_idc=sps.chroma_format_idc,
      bit_depth_luma=sps.bit_depth_luma,
    )
  }
}
