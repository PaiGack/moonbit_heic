// The picture buffer and the top-level decode entry point of M3. Plane sizes
// come from FrameBuffer's audited Int64 arithmetic; decode_i_frame drives the
// full CTU reconstruction chain plus frame-level deblocking and SAO, and
// returns an explicit DecodeError instead of ever trapping on a malformed
// stream or fabricating pixels.

///|
/// Why a frame could not be decoded. Every case is a stream the port refuses
/// on purpose, not a runtime failure: the caller can match on it.
pub(all) enum DecodeError {
  /// A parameter set or slice header the reconstruction cannot use.
  InvalidStream
  /// Not 4:4:4 / 4:2:0 / monochrome at 8..16 bits, the shapes this port accepts.
  UnsupportedProfile
  /// A P or B slice: M3 is I-frame only.
  NotISlice
  /// A frame layout this port does not implement. Multi-slice segments,
  /// dependent segments, tiles and WPP are now decoded by stitching their
  /// CABAC substreams into one picture; the variant is retained for other
  /// unsupported frame layouts.
  NotImplemented
  /// A CTU tool that the reconstruction backend refuses.
  UnsupportedTool
}

///|
/// A planar YUV picture: 4:2:0, 4:4:4 or monochrome. At 8 bits each sample is
/// one byte; for 9..16 bits it is two big-endian bytes, the same layout PNG
/// uses for 16-bit channels. Keeping the byte carrier means the existing
/// byte-exact frame golden tests still read an 8-bit picture verbatim, while
/// a deep picture carries its full sample value without narrowing. Dimensions
/// are Int64 because a picture width is a size, and the planes are sized
/// through FrameBuffer's Int64 arithmetic.
///
/// `chroma_format_idc` follows 7.4.3.2 (0 monochrome, 1 4:2:0, 3 4:4:4);
/// `sub_sampling_x/y` give the chroma plane's horizontal/vertical subsampling
/// relative to luma. The name stays `Yuv420p` so existing callers and tests
/// keep compiling; the fields, not the name, describe the plane geometry.
pub(all) struct Yuv420p {
  y : FixedArray[Byte]
  u : FixedArray[Byte]
  v : FixedArray[Byte]
  width : Int64
  height : Int64
  bit_depth_luma : Int32
  bit_depth_chroma : Int32
  chroma_format_idc : Int32
  sub_sampling_x : Int32
  sub_sampling_y : Int32
}

///|
/// The name the M3 tests and callers use for the same picture type.
pub type Yuv420p8 = Yuv420p

///|
/// Total samples across all three planes, as an Int64. Kept as a size
/// computation so the 32-bit counterexample is visible in the test.
pub fn Yuv420p::total_samples(self : Yuv420p) -> Int64 {
  let sw = self.sub_sampling_x.to_int64()
  let sh = self.sub_sampling_y.to_int64()
  let cw = (self.width + sw - 1L) / sw
  let ch = (self.height + sh - 1L) / sh
  if self.chroma_format_idc == 0 {
    self.width * self.height
  } else {
    self.width * self.height + cw * ch * 2L
  }
}

///|
/// Bytes per sample in the planes: one at 8 bits, two above it.
pub fn Yuv420p::bytes_per_sample(self : Yuv420p) -> Int32 {
  if self.bit_depth_luma > 8 || self.bit_depth_chroma > 8 {
    2
  } else {
    1
  }
}

///|
let max_frame_index : Int64 = 2147483647L

///|
/// An SPS may declare up to 16384x16384, but a tiny crafted header must not
/// be able to force gigabytes of Int32 working planes, RGBA output and PNG
/// encoder copies in an embeddable decoder. Cap luma pixels, total samples
/// and plane bytes separately: 16M luma covers the largest real fixture
/// (4032x3024 = 12.2M) with headroom, while 32M samples / 64 MB bound chroma
/// and 9..16-bit planes too.
let max_frame_pixels : Int64 = 16777216L

///|
let max_frame_samples : Int64 = 33554432L

///|
let max_frame_bytes : Int64 = 67108864L

///|
/// Budget for the three Int32 reconstruction work planes. Together with the
/// output-plane cap this bounds decoder-owned memory independently of input size.
let max_decode_workspace_bytes : Int64 = 201326592L

///|
/// A freshly allocated, zeroed picture buffer for a sequence. This is the
/// part of decode_i_frame that is already byte-exact: the plane sizes come
/// from FrameBuffer (Int64) and are narrowed to allocation indices here.
/// A tiny malicious SPS must not be able to request hundreds of megabytes.
pub fn alloc_frame(sps : @hevc.SPS) -> Result[Yuv420p8, DecodeError] {
  alloc_picture(
    sps.pic_width_in_luma_samples.to_int64(),
    sps.pic_height_in_luma_samples.to_int64(),
    sps.bit_depth_luma,
    sps.bit_depth_chroma,
    chroma_format_idc=sps.chroma_format_idc,
    sub_sampling_x=sps.sub_width_c,
    sub_sampling_y=sps.sub_height_c,
  )
}

///|
/// Allocate a picture with the same Int64 size guards as `alloc_frame`. The
/// subsampling factors default to 4:2:0 for existing callers; the decode path
/// passes the SPS's real geometry. Grid stitching uses it for the composed
/// canvas so a header that claims a 1<<20 by 1<<20 grid is refused before any
/// index is narrowed.
pub fn alloc_picture(
  width : Int64,
  height : Int64,
  bit_depth_luma : Int32,
  bit_depth_chroma : Int32,
  chroma_format_idc~ : Int32 = 1,
  sub_sampling_x~ : Int32 = 2,
  sub_sampling_y~ : Int32 = 2,
) -> Result[Yuv420p, DecodeError] {
  if width <= 0L ||
    height <= 0L ||
    width > max_frame_pixels ||
    height > max_frame_pixels ||
    width > max_frame_pixels / height ||
    bit_depth_luma < 8 ||
    bit_depth_luma > 16 ||
    bit_depth_chroma < 8 ||
    bit_depth_chroma > 16 ||
    sub_sampling_x < 1 ||
    sub_sampling_x > 2 ||
    sub_sampling_y < 1 ||
    sub_sampling_y > 2 ||
    (chroma_format_idc != 0 && chroma_format_idc != 1 && chroma_format_idc != 3) {
    return Err(InvalidStream)
  }
  let fb = FrameBuffer::new(width, height, sub_sampling_x, sub_sampling_y)
  let bps = if bit_depth_luma > 8 || bit_depth_chroma > 8 { 2L } else { 1L }
  // Monochrome has no chroma planes at all: Cb/Cr are empty and only luma is
  // allocated. Keep the size guards on the luma plane (and the theoretical
  // chroma size, so a malformed header cannot smuggle a huge allocation).
  let chroma_size = if chroma_format_idc == 0 { 0L } else { fb.chroma_size }
  if fb.luma_size > max_frame_pixels ||
    fb.total_size() > max_frame_samples ||
    fb.total_size() * bps > max_frame_bytes ||
    fb.luma_size * bps > max_frame_index ||
    chroma_size * bps > max_frame_index {
    return Err(InvalidStream)
  }
  let luma = (fb.luma_size * bps).to_int()
  let chroma = (chroma_size * bps).to_int()
  Ok({
    y: FixedArray::make(luma, b'\x00'),
    u: FixedArray::make(chroma, b'\x00'),
    v: FixedArray::make(chroma, b'\x00'),
    width,
    height,
    bit_depth_luma,
    bit_depth_chroma,
    chroma_format_idc,
    sub_sampling_x,
    sub_sampling_y,
  })
}

///|
/// `decode_i_frame(sps, pps, au)` of the M3 deliverable.
///
/// Validates the profile, rejects any non-I slice, sizes the output planes,
/// then drives the CTU quadtree / TU / PU syntax loop over the access unit's
/// slices (`hevc/ctu`), one CABAC substream per slice segment, tile and WPP
/// row. That loop reads the CABAC bins in the order 7.3.8 prescribes
/// and calls `reconstruct_block` once per transform unit; the DSP layers below
/// it (dequantisation, 2D inverse transform, all 35 intra prediction modes,
/// reference-sample smoothing, chroma QP, residual coefficient syntax, CABAC)
/// are byte-exact checked in `hevc/recon`, `hevc/residual`, `hevc/cabac`,
/// `hevc/geometry` and `hevc/reconstruct`. The working planes are Int32
/// samples and are copied into the returned picture at the end: one byte
/// per sample at 8 bits, two big-endian bytes above it.
///
/// Scope: I slices, single-threaded, but the full slice framing -- multiple
/// slice segments, tiles, WPP. Every Main-profile tool is wired: SAO (7.3.8.3
/// / 8.7.3), scaling lists (7.4.5 / 8.6.3), PCM (7.3.8.7), transform skip,
/// transquant bypass and cu_chroma_qp_offset. `ctu_frame_input` derives those
/// switches; tiles/WPP streams become a tile scan table and per-row entry
/// points rather than being refused. Frame-level deblocking (8.7.2) and SAO
/// (8.7.3) are both wired: the CTU walk records the real TU/PU boundary state
/// and per-CTB SAO parameters, `deblock_frame` then `sao_frame_components`
/// filter the reconstructed picture before it is copied into the returned
/// bytes. A malformed bin or a bad geometry returns `DecodeError` rather than
/// reaching an unchecked array index, so a corrupt stream never traps.
///
pub fn decode_i_frame(
  sps : @hevc.SPS,
  pps : @hevc.PPS,
  au : @hevc.AccessUnit,
) -> Result[Yuv420p8, DecodeError] {
  if sps.pic_width_in_luma_samples <= 0 ||
    sps.pic_height_in_luma_samples <= 0 ||
    sps.pic_width_in_luma_samples > 16384 ||
    sps.pic_height_in_luma_samples > 16384 ||
    sps.extended_precision {
    return Err(UnsupportedProfile)
  }
  @hevc.check_main_profile(sps) catch {
    _ => return Err(UnsupportedProfile)
  }
  if sps.bit_depth_luma < 8 ||
    sps.bit_depth_luma > 16 ||
    sps.bit_depth_chroma < 8 ||
    sps.bit_depth_chroma > 16 ||
    (
      sps.chroma_format_idc != 0 &&
      sps.chroma_format_idc != 1 &&
      sps.chroma_format_idc != 3
    ) ||
    sps.separate_colour_plane {
    return Err(UnsupportedProfile)
  }
  let pixels = sps.pic_width_in_luma_samples.to_int64() *
    sps.pic_height_in_luma_samples.to_int64()
  if pixels > max_frame_pixels || pixels * 12L > max_decode_workspace_bytes {
    return Err(InvalidStream)
  }
  if pps.sps_id != sps.id {
    return Err(InvalidStream)
  }
  if au.slices.length() == 0 {
    return Err(InvalidStream)
  }
  for s in au.slices {
    if s.header.slice_type.code() != 2 {
      return Err(NotISlice)
    }
  }
  let slice = au.slices[0].header
  if slice.dependent_slice_segment {
    return Err(InvalidStream)
  }
  let frame = match alloc_frame(sps) {
    Ok(f) => f
    Err(e) => return Err(e)
  }
  let input = match ctu_frame_input(sps, pps, slice, au.slices[0].nal.rbsp) {
    Ok(v) => v
    Err(_) => return Err(InvalidStream)
  }
  let ctbs_w = input.params.ctbs_w
  let ctbs_h = input.params.ctbs_h
  let n_ctbs = ctbs_w * ctbs_h
  let scan = if pps.tiles_enabled {
    let cols : Array[Int32] = []
    let rows : Array[Int32] = []
    for v in pps.col_widths_in_ctbs {
      cols.push(v.to_int())
    }
    for v in pps.row_heights_in_ctbs {
      rows.push(v.to_int())
    }
    match @geometry.ScanGeometry::new(ctbs_w, ctbs_h, cols, rows) {
      Some(g) => g
      None => return Err(InvalidStream)
    }
  } else {
    @geometry.ScanGeometry::single(n_ctbs)
  }
  let simple = !pps.tiles_enabled &&
    !pps.entropy_coding_sync &&
    au.slices.length() == 1
  let mut frame_state = @ctu.CtuFrameState::new(
    sps.pic_width_in_luma_samples,
    sps.pic_height_in_luma_samples,
    n_ctbs,
    simple,
  )
  frame_state = { ..frame_state, scan, }
  // Working planes are Int32 samples over the whole 0..(1<<depth)-1 range;
  // the picture bytes are filled from them once the CTU loop is done.
  let bps = frame.bytes_per_sample()
  let luma : Array[Int32] = Array::make(frame.y.length() / bps, 0)
  let chroma : Array[Int32] = Array::make(frame.u.length() / bps, 0)
  let chroma2 : Array[Int32] = Array::make(frame.v.length() / bps, 0)
  let planes : @ctu.CtuPlanes = {
    y: luma,
    cb: chroma,
    cr: chroma2,
    stride_y: frame.width.to_int(),
    stride_c: ((frame.width + frame.sub_sampling_x.to_int64() - 1L) /
    frame.sub_sampling_x.to_int64()).to_int(),
  }
  // 7.3.8.1 / 9.3.1: each slice segment is a CABAC substream. Independent
  // segments reseed contexts; a dependent one carries the previous arithmetic
  // and context state. Tile and WPP entry points are converted from escaped
  // NAL byte counts to RBSP indices before the CTU loop restarts CABAC.
  let mut state : @ctu.CtuFrameState = frame_state
  let mut dep_contexts : Array[Int32]? = None
  let mut last_ts = -1
  let mut seen_first = false
  for s in au.slices {
    let h0 = s.header
    // 7.3.6.1: a dependent slice segment repeats none of the slice's
    // parameters. Inherit them from the preceding independent segment,
    // keeping only its own address, entry points and data offset.
    let h = if h0.dependent_slice_segment {
      {
        ..au.slices[0].header,
        slice_segment_address: h0.slice_segment_address,
        entry_point_offsets: h0.entry_point_offsets,
        data_offset: h0.data_offset,
        first_slice_segment_in_pic: h0.first_slice_segment_in_pic,
        dependent_slice_segment: true,
        nal_type: h0.nal_type,
        pps_id: h0.pps_id,
        no_output_of_prior_pics: h0.no_output_of_prior_pics,
      }
    } else {
      h0
    }
    let off = h0.data_offset.to_int()
    if off < 0 || off + 2 > s.nal.rbsp.length() {
      return Err(InvalidStream)
    }
    let rbsp = s.nal.rbsp
    let dec = @cabac.Decoder::new(rbsp, off) catch {
      _ => return Err(InvalidStream)
    }
    let starts : Array[@ctu.Substream] = []
    let base = s.nal.nal_offset(off)
    starts.push(@ctu.Substream::{ offset: off, tile_start: true, })
    for ep in h.entry_point_offsets {
      let raw = base + ep
      let rbsp_off = s.nal.rbsp_offset(raw)
      if rbsp_off < off || rbsp_off + 2 > rbsp.length() {
        return Err(InvalidStream)
      }
      starts.push(@ctu.Substream::{ offset: rbsp_off, tile_start: false, })
    }
    let input = match ctu_frame_input(sps, pps, h, rbsp) {
      Ok(v) => v
      Err(_) => return Err(InvalidStream)
    }
    let mut p = input.params
    let start_ts = scan.rs_to_ts[h.slice_segment_address.to_int()]
    if (!seen_first && start_ts != 0) || (seen_first && start_ts <= last_ts) {
      return Err(InvalidStream)
    }
    seen_first = true
    last_ts = start_ts
    p = {
      ..p,
      start_ts,
      entropy_coding_sync: pps.entropy_coding_sync,
      simple_avail: simple,
      slice_lf_across: h.loop_filter_across,
    }
    let carry = if h.dependent_slice_segment { dep_contexts } else { None }
    state = match
      @ctu.decode_ctu_range(
        dec,
        input.geom,
        p,
        planes,
        input.config,
        state,
        starts,
        carry,
        h.cabac_init,
        !h.dependent_slice_segment,
      ) {
      Ok(st) => st
      Err(UnsupportedTool) => return Err(UnsupportedTool)
      Err(_) => return Err(InvalidStream)
    }
    dep_contexts = state.wpp_contexts
  }
  if state.ctb_slice.length() < n_ctbs {
    return Err(InvalidStream)
  }
  for owner in state.ctb_slice {
    if owner < 0 {
      return Err(InvalidStream)
    }
  }
  let deblock = state.deblock
  // 8.7.2 / 8.7.3: loop filters may not cross a closed tile or slice
  // boundary. The CTU walk recorded the per-CTB slice owner and each
  // segment's loop_filter_across flag; compare the two sides of every
  // 8-sample edge and every SAO neighbour through the tile scan.
  let edge_ok = fn(px : Int32, py : Int32, qx : Int32, qy : Int32) -> Bool {
    let prs = (py >> sps.ctb_log2_size_y) * ctbs_w + (px >> sps.ctb_log2_size_y)
    let qrs = (qy >> sps.ctb_log2_size_y) * ctbs_w + (qx >> sps.ctb_log2_size_y)
    if prs < 0 || prs >= n_ctbs || qrs < 0 || qrs >= n_ctbs {
      return false
    }
    if prs == qrs {
      return true
    }
    if !pps.loop_filter_across_tiles &&
      state.scan.tile_id[state.scan.rs_to_ts[prs]] !=
      state.scan.tile_id[state.scan.rs_to_ts[qrs]] {
      return false
    }
    let a = state.ctb_slice[prs]
    let b = state.ctb_slice[qrs]
    if a == b {
      return true
    }
    // slice_lf is indexed by the independent slice-segment address.
    if b >= 0 && b < state.slice_lf.length() {
      state.slice_lf[b]
    } else {
      true
    }
  }
  // 8.7.2 frame-level deblocking: the CTU walk recorded the real 4x4-raster
  // TU/PU boundaries, per-block QP and noFilter, so filter exactly the edges
  // the upstream deblock() filters. The pure kernels behind deblock_frame are
  // byte-exact checked in hevc/loopfilter; this is the first time the decode
  // path drives them over a whole reconstructed picture. A stream with
  // deblocking disabled skips the pass (it is a no-op for those streams,
  // asserted byte for byte against the upstream reference YUV).
  let lf = loop_filter_params(slice, bit_depth=sps.bit_depth_luma)
  let fst = match
    @loopfilter.filter_state_from_blocks(
      input.params.width,
      input.params.height,
      sps.ctb_log2_size_y,
      deblock.intra,
      deblock.cbf,
      deblock.tu_v,
      deblock.tu_h,
      deblock.pu_v,
      deblock.pu_h,
      deblock.qp_y,
      deblock.no_filter,
    ) {
    Ok(v) => v
    Err(_) => return Err(InvalidStream)
  }
  match
    @loopfilter.deblock_frame(
      { y: luma, cb: chroma, cr: chroma2, },
      fst,
      slice.qp_y,
      lf.beta_off_div2,
      lf.tc_off_div2,
      lf.deblocking_disabled,
      bit_depth_luma=sps.bit_depth_luma,
      bit_depth_chroma=sps.bit_depth_chroma,
      edge_ok~,
      sub_width_c=sps.sub_width_c,
      sub_height_c=sps.sub_height_c,
      chroma_array_type=sps.chroma_format_idc,
    ) {
    Ok(_) => ()
    Err(_) => return Err(InvalidStream)
  }
  // 8.7.3 SAO: the CTU walk parsed one 7.3.8.3 syntax per CTB (three
  // component parameter sets). Convert the syntax-layer params into the
  // loop-filter shape and apply them over the deblocked picture. The source
  // copy inside sao_frame reads the exact pixels deblocking left.
  let sao : Array[Array[@loopfilter.SaoParams]] = []
  for ctb in state.sao {
    let comps : Array[@loopfilter.SaoParams] = []
    for p in ctb {
      comps.push({
        type_idx: p.type_idx,
        class: p.class_,
        band: p.band,
        offset: p.offset,
      })
    }
    sao.push(comps)
  }
  match
    @loopfilter.sao_frame_components(
      { y: luma, cb: chroma, cr: chroma2, },
      fst,
      sao,
      input.sao_luma,
      input.sao_chroma,
      bit_depth_luma=sps.bit_depth_luma,
      bit_depth_chroma=sps.bit_depth_chroma,
      edge_ok~,
      sub_width_c=sps.sub_width_c,
      sub_height_c=sps.sub_height_c,
      chroma_array_type=sps.chroma_format_idc,
    ) {
    Ok(_) => ()
    Err(_) => return Err(InvalidStream)
  }
  // Narrow only at the picture boundary. The reconstruction kernels clip to
  // the component depth, but a malformed stream must still not be able to
  // write a sample larger than the declared depth into a 16-bit plane.
  let max_y = (1 << sps.bit_depth_luma) - 1
  let max_c = (1 << sps.bit_depth_chroma) - 1
  if bps == 1 {
    for i in 0..<luma.length() {
      frame.y[i] = luma[i].to_byte()
    }
    for i in 0..<chroma.length() {
      frame.u[i] = chroma[i].to_byte()
    }
    for i in 0..<chroma2.length() {
      frame.v[i] = chroma2[i].to_byte()
    }
  } else {
    for i in 0..<luma.length() {
      write_be(frame.y, i, clip_i32(luma[i], 0, max_y))
    }
    for i in 0..<chroma.length() {
      write_be(frame.u, i, clip_i32(chroma[i], 0, max_c))
    }
    for i in 0..<chroma2.length() {
      write_be(frame.v, i, clip_i32(chroma2[i], 0, max_c))
    }
  }
  Ok(frame)
}

///|
fn clip_i32(v : Int32, lo : Int32, hi : Int32) -> Int32 {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

///|
fn write_be(plane : FixedArray[Byte], i : Int32, v : Int32) -> Unit {
  plane[i * 2] = ((v >> 8) & 0xFF).to_byte()
  plane[i * 2 + 1] = (v & 0xFF).to_byte()
}
