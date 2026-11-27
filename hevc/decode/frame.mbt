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
  /// Not Main 8-bit 4:2:0, the one profile this port accepts.
  UnsupportedProfile
  /// A P or B slice: M3 is I-frame only.
  NotISlice
  /// Framing this single-thread I-frame port does not implement: multi-slice
  /// stitching, dependent slice segments, entry points, tiles and WPP. Every
  /// other Main-profile coding tool is wired and byte-exact checked.
  NotImplemented
}

///|
/// A planar 4:2:0 picture. At 8 bits each sample is one byte; for 9..16 bits
/// it is two big-endian bytes, the same layout PNG uses for 16-bit channels.
/// Keeping the byte carrier means the existing byte-exact frame golden tests
/// still read an 8-bit picture verbatim, while a deep picture carries its
/// full sample value without narrowing. Dimensions are Int64 because a
/// picture width is a size, and the planes are sized through FrameBuffer's
/// Int64 arithmetic.
pub(all) struct Yuv420p {
  y : FixedArray[Byte]
  u : FixedArray[Byte]
  v : FixedArray[Byte]
  width : Int64
  height : Int64
  bit_depth_luma : Int32
  bit_depth_chroma : Int32
}

///|
/// The name the M3 tests and callers use for the same picture type.
pub type Yuv420p8 = Yuv420p

///|
/// Total samples across all three planes, as an Int64. Kept as a size
/// computation so the 32-bit counterexample is visible in the test.
pub fn Yuv420p::total_samples(self : Yuv420p) -> Int64 {
  let cw = (self.width + 1L) / 2L
  let ch = (self.height + 1L) / 2L
  self.width * self.height + cw * ch * 2L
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
/// The old guard was 256 MB of samples; keep that bound on sample count and
/// allow twice the byte budget for a deep picture.
let max_frame_samples : Int64 = 268435456L

///|
let max_frame_bytes : Int64 = 536870912L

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
  )
}

///|
/// Allocate a 4:2:0 picture with the same Int64 size guards as `alloc_frame`.
/// Grid stitching uses it for the composed canvas so a header that claims a
/// 1<<20 by 1<<20 grid is refused before any index is narrowed.
pub fn alloc_picture(
  width : Int64,
  height : Int64,
  bit_depth_luma : Int32,
  bit_depth_chroma : Int32,
) -> Result[Yuv420p, DecodeError] {
  if width <= 0L ||
    height <= 0L ||
    bit_depth_luma < 8 ||
    bit_depth_luma > 16 ||
    bit_depth_chroma < 8 ||
    bit_depth_chroma > 16 {
    return Err(InvalidStream)
  }
  let fb = FrameBuffer::new(width, height, 2, 2)
  let bps = if bit_depth_luma > 8 || bit_depth_chroma > 8 { 2L } else { 1L }
  if fb.total_size() > max_frame_samples ||
    fb.total_size() * bps > max_frame_bytes ||
    fb.luma_size * bps > max_frame_index ||
    fb.chroma_size * bps > max_frame_index {
    return Err(InvalidStream)
  }
  let luma = (fb.luma_size * bps).to_int()
  let chroma = (fb.chroma_size * bps).to_int()
  Ok({
    y: FixedArray::make(luma, b'\x00'),
    u: FixedArray::make(chroma, b'\x00'),
    v: FixedArray::make(chroma, b'\x00'),
    width,
    height,
    bit_depth_luma,
    bit_depth_chroma,
  })
}

///|
/// `decode_i_frame(sps, pps, au)` of the M3 deliverable.
///
/// Validates the profile, rejects any non-I slice, sizes the output planes,
/// then drives the CTU quadtree / TU / PU syntax loop over the single slice
/// (`hevc/ctu`). That loop reads the CABAC bins in the order 7.3.8 prescribes
/// and calls `reconstruct_block` once per transform unit; the DSP layers below
/// it (dequantisation, 2D inverse transform, all 35 intra prediction modes,
/// reference-sample smoothing, chroma QP, residual coefficient syntax, CABAC)
/// are byte-exact checked in `hevc/recon`, `hevc/residual`, `hevc/cabac`,
/// `hevc/geometry` and `hevc/reconstruct`. The working planes are Int32
/// samples and are copied into the returned picture at the end: one byte
/// per sample at 8 bits, two big-endian bytes above it.
///
/// Scope: a single slice, single tile, no WPP (the Issue's single-thread
/// lock). Every other Main-profile tool is wired: SAO (7.3.8.3 / 8.7.3),
/// scaling lists (7.4.5 / 8.6.3), PCM (7.3.8.7), transform skip, transquant
/// bypass and cu_chroma_qp_offset. `ctu_frame_input` derives those switches;
/// tiles/WPP streams are refused. Frame-level deblocking (8.7.2) and SAO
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
  if sps.bit_depth_luma < 8 ||
    sps.bit_depth_luma > 16 ||
    sps.bit_depth_chroma < 8 ||
    sps.bit_depth_chroma > 16 ||
    sps.chroma_format_idc != 1 ||
    sps.separate_colour_plane {
    return Err(UnsupportedProfile)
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
  // Single slice, single tile: M3's CTU loop decodes the first I slice's
  // RBSP into the picture. A second slice is a separate CABAC substream this
  // increment does not stitch, so refuse it before allocating a picture.
  if au.slices.length() != 1 {
    return Err(NotImplemented)
  }
  let slice = au.slices[0].header
  if slice.dependent_slice_segment ||
    pps.tiles_enabled ||
    pps.entropy_coding_sync {
    return Err(NotImplemented)
  }
  let frame = match alloc_frame(sps) {
    Ok(f) => f
    Err(e) => return Err(e)
  }
  let input = match ctu_frame_input(sps, pps, slice, au.slices[0].nal.rbsp) {
    Ok(v) => v
    Err(_) => return Err(NotImplemented)
  }
  let dec = @cabac.Decoder::new(input.slice_data, 0) catch {
    _ => return Err(InvalidStream)
  }
  // 9.3.2.2: contexts are seeded from SliceQpY and the I slice row.
  dec.init_contexts(input.qp_y, 2, slice.cabac_init)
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
    stride_c: ((frame.width + 1L) / 2L).to_int(),
  }
  let state = match
    @ctu.decode_ctu_frame(dec, input.geom, input.params, planes, input.config) {
    Ok(state) => state
    Err(_) => return Err(InvalidStream)
  }
  let deblock = state.deblock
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
