// The M5 conversion pipeline shared by the CLI. `convert` classifies every
// failure into one of the four exit buckets so `heic2png` never prints a
// stack trace for a picture it simply refuses.

///|
/// Why one input could not be turned into a file, with the exit code attached.
pub(all) enum ConvertError {
  /// The file does not exist / could not be read / could not be written, or
  /// the command line was unusable. Exit 1.
  Input(String)
  /// The container or bitstream is a profile this port never decodes:
  /// 4:2:2 / 4:4:4, P/B frames, grid, multi-slice, WPP/tiles. Exit 2.
  Unsupported(String)
  /// A 4:2:0, 8..16-bit I frame that malformed or could not be decoded, or
  /// the colour / encoder stage failed. Exit 3.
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
  let file = match @heif.parse(data) {
    Ok(f) => f
    Err(@heif.Unsupported) =>
      return Err(Unsupported("unsupported HEIF container feature"))
    Err(_) => return Err(Input("invalid HEIF container"))
  }
  let item = match file.primary_image() {
    Ok(it) => it
    Err(_) => return Err(Unsupported("no readable primary image"))
  }
  if item.item_type == "grid" {
    return Err(Unsupported("grid images are not supported by this port"))
  }
  let cfg = match item.hvc_c {
    None =>
      return Err(Unsupported("primary item has no HEVC decoder configuration"))
    Some(c) => c
  }
  // The container's decoder configuration record declares the profile up
  // front. Main / Main 10 / Main Still / RExt all name the same 4:2:0 toolset
  // this port implements; the depths are checked next, and the SPS remains
  // the authority for what the picture actually is.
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
  if cfg.chroma_format != 1 {
    return Err(Unsupported("chroma format \{cfg.chroma_format} (4:2:0 only)"))
  }
  if cfg.bit_depth_luma < 8 ||
    cfg.bit_depth_luma > 16 ||
    cfg.bit_depth_chroma < 8 ||
    cfg.bit_depth_chroma > 16 {
    return Err(Unsupported("\{cfg.bit_depth_luma}-bit luma (8..16 bit only)"))
  }
  let au = @hevc.parse_access_unit(
    item.payload,
    cfg.param_sets,
    cfg.length_size,
    false,
  ) catch {
    @hevc.UnsupportedProfile(profile_idc~, chroma_format_idc~, bit_depth_luma~) =>
      return Err(
        Unsupported(
          "unsupported profile (idc=\{profile_idc}, chroma=\{chroma_format_idc}, depth=\{bit_depth_luma})",
        ),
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
  if au.sps.chroma_format_idc != 1 || au.sps.separate_colour_plane {
    return Err(
      Unsupported("chroma format \{au.sps.chroma_format_idc} (4:2:0 only)"),
    )
  }
  let frame = match @decode.decode_i_frame(au.sps, au.pps, au) {
    Ok(f) => f
    Err(err) => return Err(decode_failure(err))
  }
  let desc = if item.color.has_nclx {
    @color.ColorDescription::new(
      item.color.matrix,
      item.color.transfer,
      item.color.full_range,
    )
  } else if au.sps.matrix_coefficients == 1 ||
    au.sps.matrix_coefficients == 5 ||
    au.sps.matrix_coefficients == 6 ||
    au.sps.matrix_coefficients == 9 {
    @color.ColorDescription::new(
      au.sps.matrix_coefficients,
      au.sps.transfer_characteristics,
      au.sps.full_range,
    )
  } else {
    @color.ColorDescription::default()
  }
  let crop_rect = match item.aperture {
    None => None
    Some(c) =>
      Some(@image.Crop::new(c.width, c.height, c.horiz_off, c.vert_off))
  }
  let alpha = decode_alpha(file, item)
  let orientation = @image.Orientation::new(
    item.transform.angle,
    item.transform.mirror,
  )
  let icc = item.color.icc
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
          Some(alpha_downconvert(a.data, a.bit_depth))
        }
    }
    let input : @image.RenderInput = {
      y: Bytes::from_array(frame.y),
      u: Bytes::from_array(frame.u),
      v: Bytes::from_array(frame.v),
      width: frame.width,
      height: frame.height,
      color: desc,
      orientation,
      crop_rect,
      alpha: alpha8,
      icc,
    }
    let rgba = @image.render(input) catch {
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
    UnsupportedProfile => Unsupported("HEVC profile outside 4:2:0, 8..16 bit")
    NotISlice => Unsupported("P / B slices are not decoded (I frames only)")
    NotImplemented =>
      Unsupported("multi-slice / tiles / WPP are not implemented")
    InvalidStream => Decode("M3 decoder refused the frame")
  }
}

///|
/// The auxiliary alpha plane and the depth of its samples.
priv struct AlphaData {
  data : Bytes
  bit_depth : Int32
}

///|
/// Decode the `auxC` alpha item when the file links one. Its luma plane is
/// the alpha channel; a decode failure simply means no alpha, matching
/// libheif's "auxiliary image is optional" behaviour.
fn decode_alpha(file : @heif.HeifFile, item : @heif.ImageItem) -> AlphaData? {
  let id = match item.alpha {
    None => return None
    Some(a) => a
  }
  let aux = match file.describe_item(id) {
    Ok(a) => a
    Err(_) => return None
  }
  let cfg = match aux.hvc_c {
    None => return None
    Some(c) => c
  }
  let au = @hevc.parse_access_unit(
    aux.payload,
    cfg.param_sets,
    cfg.length_size,
    false,
  ) catch {
    _ => return None
  }
  match @decode.decode_i_frame(au.sps, au.pps, au) {
    Ok(f) =>
      Some({ data: Bytes::from_array(f.y), bit_depth: f.bit_depth_luma, })
    Err(_) => None
  }
}

///|
/// Round a big-endian 16-bit alpha plane down to eight bits for the 8-bit
/// render path. The same factor is used when the colour path widens alpha.
fn alpha_downconvert(data : Bytes, bit_depth : Int32) -> Bytes {
  let max_v : Int64 = (1L << bit_depth) - 1L
  let out = FixedArray::make(data.length() / 2, b'\x00')
  for i in 0..<out.length() {
    let v = (data[i * 2].to_int64() << 8) | data[i * 2 + 1].to_int64()
    out[i] = ((v * 255L + max_v / 2L) / max_v).to_byte()
  }
  Bytes::from_array(out)
}
