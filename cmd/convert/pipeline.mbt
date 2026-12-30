// The M5 conversion pipeline shared by the CLI. `convert` classifies every
// failure into one of the four exit buckets so `heic2png` never prints a
// stack trace for a picture it simply refuses.

///|
/// Why one input could not be turned into a file, with the exit code attached.
pub(all) enum ConvertError {
  /// The file does not exist / could not be read / could not be written, or
  /// the command line was unusable. Exit 1.
  Input(String)
  /// The container or bitstream declares a profile or feature this port never
  /// decodes: 4:2:2, P/B frames, out-of-range depth, unknown essential
  /// properties, nested or malformed grids. Exit 2.
  Unsupported(String)
  /// A 4:4:4 / 4:2:0 / monochrome, 8..16-bit I frame that malformed or could
  /// not be decoded, or the colour / encoder stage failed. Exit 3.
  Decode(String)
}

///|
pub fn ConvertError::message(self : ConvertError) -> String {
  match self {
    Input(m) | Unsupported(m) | Decode(m) => m
  }
}

///|
pub fn ConvertError::exit_code(self : ConvertError) -> Int32 {
  match self {
    Input(_) => exit_input
    Unsupported(_) => exit_unsupported
    Decode(_) => exit_decode
  }
}

///|
/// The whole pipeline: container → access unit → YUV → RGBA → encoded file.
/// A 9..16-bit source keeps its samples in a 16-bit PNG; `--8bit` converts
/// them down for either encoder. For an 8-bit source `--16bit` widens the
/// bytes into a 16-bit PNG container, as before. JPEG is baseline 8-bit.
pub fn convert(data : Bytes, opts : Options) -> Result[Bytes, ConvertError] {
  if opts.quality < 1 || opts.quality > 100 || opts.jobs < 1 || opts.jobs > 64 {
    return Err(Input("invalid conversion options"))
  }
  if opts.bit8 && opts.bit16 {
    return Err(Input("--8bit and --16bit are mutually exclusive"))
  }
  let file = match @heif.parse(data) {
    Ok(f) => f
    Err(@heif.Unsupported) =>
      return Err(Unsupported("unsupported HEIF container feature"))
    Err(_) => return Err(Input("invalid HEIF container"))
  }
  // The *display* image, not necessarily `pitm`: a file whose `pitm` names a
  // thumbnail (C005) still has a full-size picture, and that is the one an
  // enumerating reader prints first. `heicinfo` keeps the literal `pitm`.
  let item = match file.display_image() {
    Ok(it) => it
    Err(@heif.Unsupported) =>
      return Err(Unsupported("display image uses an unsupported feature"))
    Err(@heif.NoThumbnail) =>
      return Err(Unsupported("thumbnail relation has no thumbnail"))
    Err(@heif.Invalid) => return Err(Decode("no valid display image"))
  }
  let decoded_result = if item.item_type == "grid" {
    decode_grid(file, item)
  } else if item.item_type == "iovl" {
    decode_iovl(file, item)
  } else {
    decode_single_item(file, item.id)
  }
  let decoded = match decoded_result {
    Ok(d) => d
    Err(err) => return Err(err)
  }
  let picture = decoded.frame
  let frame = picture.frame
  // A container `nclx` declaration wins. Otherwise use an explicit VUI
  // colour description from the coded picture: libheif does, and Issue 487
  // declares BT.601 full range that way. When neither declares colour, keep
  // the measured BT.709 limited default; an unspecified transfer is not a
  // declaration and must not disturb the ordinary conformance files. A VUI
  // with an unspecified matrix but `video_full_range_flag=1` still carries
  // the range over (see decode_grid_tile).
  let desc = if item.color.has_nclx {
    @color.ColorDescription::new(
      item.color.matrix,
      item.color.transfer,
      item.color.full_range,
    )
  } else {
    match decoded.color {
      Some(c) => c
      None => @color.ColorDescription::default()
    }
  }
  let crop_rect = match item.aperture {
    None => None
    Some(c) =>
      Some(@image.Crop::new(c.width, c.height, c.horiz_off, c.vert_off))
  }
  let alpha = if item.item_type == "grid" {
    match decode_alpha(file, item) {
      Ok(Some(a)) => Some(a)
      Ok(None) =>
        match decode_grid_alpha(file, item, decoded.tiles) {
          Ok(a) => a
          Err(err) => return Err(err)
        }
      Err(err) => return Err(err)
    }
  } else {
    match decode_alpha(file, item) {
      Ok(a) => a
      Err(err) => return Err(err)
    }
  }
  if alpha is Some(a) &&
    (a.width != item.stored_width || a.height != item.stored_height) {
    return Err(Decode("alpha geometry does not match the colour image"))
  }
  let orientation = @image.Orientation::new(
    item.transform.angle,
    item.transform.mirror,
  )
  let icc = item.color.icc
  // libheif's PNG writer picks RGB or RGBA from the image it hands over: an
  // item that declares no alpha is not written with an opaque alpha channel.
  // The pixel values are the same either way; only IHDR differs.
  let has_alpha = alpha is Some(_)
  let deep = frame.bit_depth_luma > 8 || frame.bit_depth_chroma > 8
  if deep && !opts.bit8 {
    let input : @image.RenderInput16 = {
      y: Bytes::from_array(frame.y),
      u: Bytes::from_array(frame.u),
      v: Bytes::from_array(frame.v),
      width: frame.width,
      height: frame.height,
      bit_depth_luma: frame.bit_depth_luma,
      bit_depth_chroma: frame.bit_depth_chroma,
      sub_sampling_x: frame.sub_sampling_x,
      sub_sampling_y: frame.sub_sampling_y,
      color: desc,
      orientation,
      crop_rect,
      alpha: match alpha {
        None => None
        Some(a) => Some(a.data)
      },
      alpha_depth: match alpha {
        None => 8
        Some(a) => a.bit_depth
      },
      icc,
    }
    let rgba = @image.render16(input) catch {
      @color.UnsupportedMatrix(value) =>
        return Err(Unsupported("colour matrix \{value} is not supported"))
      @color.UnsupportedTransfer(value) =>
        return Err(Unsupported("transfer function \{value} is not supported"))
      _ => return Err(Decode("colour / transform pipeline failed"))
    }
    if opts.format.is_jpeg() {
      let bytes = @jpeg.encode16(rgba, options={ quality: opts.quality, icc, }) catch {
        _ => return Err(Decode("JPEG encoding failed"))
      }
      Ok(bytes)
    } else {
      let bytes = @png.encode16(rgba, options={
        bit_depth: 16,
        compression_level: 6,
        icc,
        has_alpha,
      }) catch {
        _ => return Err(Decode("PNG encoding failed"))
      }
      Ok(bytes)
    }
  } else {
    let alpha8 = match alpha {
      None => None
      Some(a) =>
        if a.bit_depth == 8 {
          Some(a.data)
        } else {
          Some(
            match alpha_downconvert(a.data, a.bit_depth) {
              Ok(data) => data
              Err(_) => return Err(Decode("alpha down-conversion failed"))
            },
          )
        }
    }
    // A deep frame stores big-endian 16-bit samples; the 8-bit colour path
    // expects one byte per sample. Down-convert here rather than handing it
    // the high bytes of the 16-bit plane.
    let y8 = if deep {
      @color.plane16_to_8(Bytes::from_array(frame.y), frame.bit_depth_luma) catch {
        _ => return Err(Decode("luma down-conversion failed"))
      }
    } else {
      Bytes::from_array(frame.y)
    }
    let u8 = if deep {
      @color.plane16_to_8(Bytes::from_array(frame.u), frame.bit_depth_chroma) catch {
        _ => return Err(Decode("chroma down-conversion failed"))
      }
    } else {
      Bytes::from_array(frame.u)
    }
    let v8 = if deep {
      @color.plane16_to_8(Bytes::from_array(frame.v), frame.bit_depth_chroma) catch {
        _ => return Err(Decode("chroma down-conversion failed"))
      }
    } else {
      Bytes::from_array(frame.v)
    }
    let input : @image.RenderInput = {
      y: y8,
      u: u8,
      v: v8,
      width: frame.width,
      height: frame.height,
      sub_sampling_x: frame.sub_sampling_x,
      sub_sampling_y: frame.sub_sampling_y,
      color: desc,
      orientation,
      crop_rect,
      alpha: alpha8,
      icc,
    }
    let rgba = @image.render(input) catch {
      @color.UnsupportedMatrix(value) =>
        return Err(Unsupported("colour matrix \{value} is not supported"))
      @color.UnsupportedTransfer(value) =>
        return Err(Unsupported("transfer function \{value} is not supported"))
      _ => return Err(Decode("colour / transform pipeline failed"))
    }
    if opts.format.is_jpeg() {
      let bytes = @jpeg.encode(rgba, options={ quality: opts.quality, icc, }) catch {
        _ => return Err(Decode("JPEG encoding failed"))
      }
      Ok(bytes)
    } else {
      let bytes = @png.encode(rgba, options={
        bit_depth: if opts.bit16 {
          16
        } else {
          8
        },
        compression_level: 6,
        icc,
        has_alpha,
      }) catch {
        _ => return Err(Decode("PNG encoding failed"))
      }
      Ok(bytes)
    }
  }
}

///|
/// M3 refuses some streams on purpose; those are scope refusals (exit 2),
/// everything else is a genuine decode failure (exit 3).
fn decode_failure(err : @decode.DecodeError) -> ConvertError {
  match err {
    UnsupportedProfile =>
      Unsupported("HEVC profile outside 4:4:4 / 4:2:0 / mono, 8..16 bit")
    NotISlice => Unsupported("P / B slices are not decoded (I frames only)")
    NotImplemented => Unsupported("this HEVC frame layout is not implemented")
    UnsupportedTool =>
      Unsupported("this HEVC reconstruction tool is not implemented")
    InvalidStream => Decode("HEVC I-frame decode failed")
  }
}

///|
/// One coded item and the patch of its plane a picture uses. For a single
/// picture the patch is the conformance-windowed SPS rectangle; for a grid it
/// is one cell of the composed canvas.
priv struct DecodedFrame {
  frame : @decode.Yuv420p
  x : Int64
  y : Int64
  width : Int64
  height : Int64
}

///|
/// A composed grid and the individual tiles, kept for per-tile alpha lookup.
priv struct DecodedGrid {
  frame : DecodedFrame
  tiles : Array[DecodedFrame]
  color : @color.ColorDescription?
}

///|
fn validate_config(cfg : @heif.HEVCConfig) -> Result[Unit, ConvertError] {
  // The container's decoder configuration record declares the profile up
  // front. Main / Main 10 / Main Still / RExt all name toolsets this port
  // implements; the depths are checked next, and the SPS remains the authority
  // for what the picture actually is.
  if cfg.profile_idc != 1 &&
    cfg.profile_idc != 2 &&
    cfg.profile_idc != 3 &&
    cfg.profile_idc != 4 {
    return Err(
      Unsupported(
        "HEVC profile_idc \{cfg.profile_idc} (Main / Main 10 / RExt only)",
      ),
    )
  }
  // Monochrome, 4:2:0 and 4:4:4 share this decoder's chroma geometry;
  // 4:2:2 and separate colour planes are still refused by name.
  if cfg.chroma_format != 0 && cfg.chroma_format != 1 && cfg.chroma_format != 3 {
    return Err(
      Unsupported(
        "chroma format \{cfg.chroma_format} (4:2:2 / separate colour planes not supported; 4:2:0 / 4:4:4 / mono only)",
      ),
    )
  }
  if cfg.bit_depth_luma < 8 ||
    cfg.bit_depth_luma > 16 ||
    cfg.bit_depth_chroma < 8 ||
    cfg.bit_depth_chroma > 16 {
    return Err(Unsupported("\{cfg.bit_depth_luma}-bit luma (8..16 bit only)"))
  }
  Ok(())
}

///|
/// Decode one `hvc1` item, carrying its conformance/clap rectangle into the
/// caller so a grid can place exactly the samples the item declares, plus the
/// VUI colour description when the stream explicitly has one.
fn decode_grid_tile(
  file : @heif.HeifFile,
  item_id : Int64,
  allow_transform~ : Bool = true,
) -> Result[(DecodedFrame, @color.ColorDescription?), ConvertError] {
  let it = match file.describe_item(item_id) {
    Ok(it) => it
    Err(@heif.Unsupported) =>
      return Err(Unsupported("grid tile \{item_id} is unsupported"))
    Err(_) => return Err(Decode("cannot describe grid tile \{item_id}"))
  }
  if it.item_type == "grid" {
    return Err(Unsupported("nested grid items are not supported"))
  }
  if !allow_transform &&
    (
      it.transform.angle != 0 ||
      it.transform.mirror is Some(_) ||
      it.aperture is Some(_)
    ) {
    return Err(
      Unsupported("grid and overlay tile transforms are not supported"),
    )
  }
  let cfg = match it.hvc_c {
    None => return Err(Unsupported("item \{item_id} has no HEVC configuration"))
    Some(c) => c
  }
  match validate_config(cfg) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  // A layered HEVC item (`lhv1` / `lhvC`) carries the same base-layer picture
  // as its `hvc1` alternate. Display layer 0 and ignore enhancement NALs; the
  // strict parser would refuse those with `UnsupportedLayer`. This is a
  // product decision, not scalable HEVC decoding.
  let layered = file.is_layered_hevc_item(item_id)
  let au = try {
    if layered {
      @hevc.parse_base_layer_access_unit(
        it.payload,
        cfg.param_sets,
        cfg.length_size,
        false,
      )
    } else {
      @hevc.parse_access_unit(
        it.payload,
        cfg.param_sets,
        cfg.length_size,
        false,
      )
    }
  } catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, bit_depth_luma~) =>
      return Err(
        Unsupported(
          "unsupported profile (idc=\{profile_idc}, chroma=\{chroma_format_idc}, depth=\{bit_depth_luma})",
        ),
      )
    @hevc.UnsupportedLayer(nuh_layer_id~) =>
      return Err(
        Unsupported("enhancement layer \{nuh_layer_id} is not supported"),
      )
    _ => return Err(Decode("cannot parse the HEVC access unit"))
  }
  // The SPS is the authority on what the picture actually is; a stale or
  // optimistic hvcC must not let a 4:2:2 or deeper-than-16-bit stream through.
  if au.sps.bit_depth_luma < 8 ||
    au.sps.bit_depth_luma > 16 ||
    au.sps.bit_depth_chroma < 8 ||
    au.sps.bit_depth_chroma > 16 {
    return Err(
      Unsupported("\{au.sps.bit_depth_luma}-bit luma (8..16 bit only)"),
    )
  }
  if (
      au.sps.chroma_format_idc != 0 &&
      au.sps.chroma_format_idc != 1 &&
      au.sps.chroma_format_idc != 3
    ) ||
    au.sps.separate_colour_plane {
    return Err(
      Unsupported(
        "chroma format \{au.sps.chroma_format_idc} (4:2:2 / separate colour planes not supported; 4:2:0 / 4:4:4 / mono only)",
      ),
    )
  }
  let frame = match @decode.decode_i_frame(au.sps, au.pps, au) {
    Ok(f) => f
    Err(err) => return Err(decode_failure(err))
  }
  let sw = au.sps.sub_width_c.to_int64()
  let sh = au.sps.sub_height_c.to_int64()
  let mut x = au.sps.conf_win_left.to_int64() * sw
  let mut y = au.sps.conf_win_top.to_int64() * sh
  match it.aperture {
    None => ()
    Some(c) => {
      x += c.horiz_off
      y += c.vert_off
    }
  }
  let w = it.width
  let h = it.height
  if w <= 0L ||
    h <= 0L ||
    x < 0L ||
    y < 0L ||
    x + w > frame.width ||
    y + h > frame.height {
    return Err(Decode("tile rectangle leaves the decoded picture"))
  }
  let stream_color = vui_color_description(
    au.sps.matrix_coefficients,
    au.sps.transfer_characteristics,
    au.sps.full_range,
  )
  Ok(({ frame, x, y, width: w, height: h, }, stream_color))
}

///|
/// Build a colour description from a tile's SPS VUI fields.
///
/// A non-identity transfer is not a colour declaration libheif can act on in
/// this pipeline, so the caller keeps its default instead. Otherwise an
/// explicit VUI is honoured. The one exception is `matrix_coefficients = 2`
/// (unspecified), which cannot build a transform: the default matrix is used
/// instead, but `video_full_range_flag` is independent of the matrix and is
/// still carried over. IMG_1034 declares matrix=2/full-range=1; dropping the
/// flag would feed full-range samples through the limited-range expansion and
/// cost ~16 dB.
fn vui_color_description(
  matrix : Int32,
  transfer : Int32,
  full_range : Bool,
) -> @color.ColorDescription? {
  if !@color.transfer_is_identity(transfer) {
    None
  } else if matrix == 2 {
    let d = @color.ColorDescription::default()
    Some(@color.ColorDescription::new(d.matrix, d.transfer, full_range))
  } else {
    Some(@color.ColorDescription::new(matrix, transfer, full_range))
  }
}

///|
fn decode_single_item(
  file : @heif.HeifFile,
  item_id : Int64,
) -> Result[DecodedGrid, ConvertError] {
  match decode_grid_tile(file, item_id) {
    Ok((tile, color)) => Ok({ frame: tile, tiles: [], color, })
    Err(err) => Err(err)
  }
}

///|
fn same_color(
  a : @color.ColorDescription?,
  b : @color.ColorDescription?,
) -> Bool {
  match (a, b) {
    (None, None) | (Some(_), None) | (None, Some(_)) => true
    (Some(a), Some(b)) =>
      a.matrix == b.matrix &&
      a.transfer == b.transfer &&
      a.full_range == b.full_range
  }
}

///|
/// Decode every `dimg` tile in raster order and blit it onto the grid canvas.
fn decode_grid(
  file : @heif.HeifFile,
  item : @heif.ImageItem,
) -> Result[DecodedGrid, ConvertError] {
  let g = match item.grid {
    None => return Err(Unsupported("grid item has no grid payload"))
    Some(g) => g
  }
  if item.tiles.length() == 0 {
    return Err(Decode("grid has no tiles"))
  }
  if item.aperture is None &&
    (item.stored_width != g.width || item.stored_height != g.height) {
    return Err(Decode("grid canvas does not match ispe"))
  }
  let tiles : Array[DecodedFrame] = []
  let mut stream_color : @color.ColorDescription? = None
  for id in item.tiles {
    match decode_grid_tile(file, id, allow_transform=false) {
      Ok((t, c)) => {
        if !same_color(stream_color, c) {
          return Err(
            Unsupported("derived image tiles declare conflicting colours"),
          )
        }
        tiles.push(t)
        if stream_color is None {
          stream_color = c
        }
      }
      Err(err) => return Err(err)
    }
  }
  let patches : Array[@decode.GridTile] = []
  for t in tiles {
    patches.push({
      frame: t.frame,
      x: t.x,
      y: t.y,
      width: t.width,
      height: t.height,
    })
  }
  let stitched = match
    @decode.stitch_grid(patches, g.rows, g.cols, g.width, g.height) {
    Ok(frame) => frame
    Err(_) => return Err(Decode("grid tiles could not be stitched"))
  }
  Ok({
    frame: {
      frame: stitched,
      x: 0L,
      y: 0L,
      width: stitched.width,
      height: stitched.height,
    },
    tiles,
    color: stream_color,
  })
}

///|
///
/// Decode every `dimg` layer and place it at the offset declared by the
/// `iovl` payload. The overlay has no geometry of its own beyond its canvas.
fn decode_iovl(
  file : @heif.HeifFile,
  item : @heif.ImageItem,
) -> Result[DecodedGrid, ConvertError] {
  let o = match item.overlay {
    None => return Err(Unsupported("iovl item has no overlay payload"))
    Some(o) => o
  }
  if item.tiles.length() == 0 {
    return Err(Decode("overlay has no input images"))
  }
  if item.aperture is None &&
    (item.stored_width != o.width || item.stored_height != o.height) {
    return Err(Decode("overlay canvas does not match ispe"))
  }
  for id in item.tiles {
    match file.alpha_of(id) {
      Ok(None) => ()
      Ok(Some(_)) =>
        return Err(Unsupported("per-layer overlay alpha is not supported"))
      Err(@heif.Unsupported) =>
        return Err(Unsupported("overlay alpha is unsupported"))
      Err(@heif.Invalid) =>
        return Err(Decode("invalid overlay alpha association"))
      Err(@heif.NoThumbnail) => ()
    }
  }
  let tiles : Array[DecodedFrame] = []
  let mut stream_color : @color.ColorDescription? = None
  for id in item.tiles {
    match decode_grid_tile(file, id, allow_transform=false) {
      Ok((t, c)) => {
        if !same_color(stream_color, c) {
          return Err(
            Unsupported("derived image tiles declare conflicting colours"),
          )
        }
        tiles.push(t)
        if stream_color is None {
          stream_color = c
        }
      }
      Err(err) => return Err(err)
    }
  }
  let patches : Array[@decode.GridTile] = []
  for t in tiles {
    patches.push({
      frame: t.frame,
      x: t.x,
      y: t.y,
      width: t.width,
      height: t.height,
    })
  }
  let stitched = match
    @decode.stitch_overlay(patches, o.offsets, o.width, o.height, o.background) {
    Ok(frame) => frame
    Err(_) => return Err(Decode("overlay layers could not be composed"))
  }
  Ok({
    frame: {
      frame: stitched,
      x: 0L,
      y: 0L,
      width: stitched.width,
      height: stitched.height,
    },
    tiles,
    color: stream_color,
  })
}

///|
/// A grid's alpha is either one full-size `auxl` item (handled by
/// `decode_alpha`) or one alpha item per colour tile. The latter is the MIAF
/// layout; a missing or mismatched alpha tile means "no alpha", but a tile
/// that is declared and fails to decode must not silently become opaque.
fn decode_grid_alpha(
  file : @heif.HeifFile,
  item : @heif.ImageItem,
  color_tiles : Array[DecodedFrame],
) -> Result[AlphaData?, ConvertError] {
  let g = match item.grid {
    None => return Ok(None)
    Some(g) => g
  }
  if color_tiles.length() != item.tiles.length() {
    return Ok(None)
  }
  let patches : Array[@decode.GridTile] = []
  for i in 0..<item.tiles.length() {
    let id = match file.alpha_of(item.tiles[i]) {
      Ok(None) => return Ok(None)
      Ok(Some(a)) => a.id
      Err(@heif.Unsupported) =>
        return Err(Unsupported("grid alpha item is unsupported"))
      Err(@heif.NoThumbnail) => return Ok(None)
      Err(@heif.Invalid) => return Err(Decode("invalid grid alpha association"))
    }
    let tile = match decode_grid_tile(file, id, allow_transform=false) {
      Ok((t, _)) => t
      Err(err) => return Err(err)
    }
    let color = color_tiles[i]
    if tile.width != color.width ||
      tile.height != color.height ||
      tile.x != color.x ||
      tile.y != color.y {
      return Ok(None)
    }
    patches.push({
      frame: tile.frame,
      x: tile.x,
      y: tile.y,
      width: tile.width,
      height: tile.height,
    })
  }
  match @decode.stitch_grid(patches, g.rows, g.cols, g.width, g.height) {
    Ok(frame) =>
      Ok(
        Some({
          data: Bytes::from_array(frame.y),
          bit_depth: frame.bit_depth_luma,
          width: frame.width,
          height: frame.height,
        }),
      )
    Err(_) => Err(Decode("cannot stitch grid alpha"))
  }
}

///|
/// The auxiliary alpha plane and the depth of its samples.
priv struct AlphaData {
  data : Bytes
  bit_depth : Int32
  width : Int64
  height : Int64
}

///|
/// Decode the `auxC` alpha item when the file links one. Its luma plane is
/// the alpha channel; a decode failure simply means no alpha, matching
/// libheif's "auxiliary image is optional" behaviour.
fn decode_alpha_item(
  file : @heif.HeifFile,
  id : Int64,
) -> Result[AlphaData, ConvertError] {
  let aux = match file.describe_item(id) {
    Ok(a) => a
    Err(@heif.Unsupported) =>
      return Err(Unsupported("alpha item \{id} is unsupported"))
    Err(_) => return Err(Decode("cannot describe alpha item \{id}"))
  }
  if aux.transform.angle != 0 ||
    aux.transform.mirror is Some(_) ||
    aux.aperture is Some(_) {
    return Err(
      Unsupported("alpha item transforms and clean apertures are not supported"),
    )
  }
  let cfg = match aux.hvc_c {
    None =>
      return Err(Unsupported("alpha item \{id} has no HEVC configuration"))
    Some(c) => c
  }
  match validate_config(cfg) {
    Ok(_) => ()
    Err(err) => return Err(err)
  }
  let au = @hevc.parse_access_unit(
    aux.payload,
    cfg.param_sets,
    cfg.length_size,
    false,
  ) catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, bit_depth_luma~) =>
      return Err(
        Unsupported(
          "alpha item unsupported profile (idc=\{profile_idc}, chroma=\{chroma_format_idc}, depth=\{bit_depth_luma})",
        ),
      )
    _ => return Err(Decode("cannot parse the alpha access unit"))
  }
  if au.sps.bit_depth_luma < 8 ||
    au.sps.bit_depth_luma > 16 ||
    (
      au.sps.chroma_format_idc != 0 &&
      au.sps.chroma_format_idc != 1 &&
      au.sps.chroma_format_idc != 3
    ) ||
    au.sps.separate_colour_plane {
    return Err(
      Unsupported("alpha item outside 4:4:4 / 4:2:0 / mono, 8..16 bit"),
    )
  }
  let f = match @decode.decode_i_frame(au.sps, au.pps, au) {
    Ok(f) => f
    Err(err) => return Err(decode_failure(err))
  }
  Ok({
    data: Bytes::from_array(f.y),
    bit_depth: f.bit_depth_luma,
    width: f.width,
    height: f.height,
  })
}

///|
fn decode_alpha(
  file : @heif.HeifFile,
  item : @heif.ImageItem,
) -> Result[AlphaData?, ConvertError] {
  let id = match item.alpha {
    None => return Ok(None)
    Some(a) => a
  }
  match decode_alpha_item(file, id) {
    Ok(a) => Ok(Some(a))
    Err(err) => Err(err)
  }
}

///|
/// Round a big-endian 16-bit alpha plane down to eight bits for the 8-bit
/// render path. The same factor is used when the colour path widens alpha.
fn alpha_downconvert(
  data : Bytes,
  bit_depth : Int32,
) -> Result[Bytes, ConvertError] {
  if bit_depth < 9 || bit_depth > 16 || data.length() % 2 != 0 {
    return Err(Decode("alpha down-conversion failed"))
  }
  let max_v : Int64 = (1L << bit_depth) - 1L
  let out = FixedArray::make(data.length() / 2, b'\x00')
  for i in 0..<out.length() {
    let v = (data[i * 2].to_int64() << 8) | data[i * 2 + 1].to_int64()
    out[i] = ((v * 255L + max_v / 2L) / max_v).to_byte()
  }
  Ok(Bytes::from_array(out))
}
