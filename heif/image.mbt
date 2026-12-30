///|
/// How a picture is oriented: the `irot` quarter turns and the `imir` axis, in
/// the order MIAF 7.3.6.7 says to apply them.
pub(all) struct Transform {
  /// Quarter turns anticlockwise, 0..=3.
  angle : Int32
  /// `Some(axis)` when an `imir` box is present: 0 mirrors about a vertical
  /// axis, 1 about a horizontal one.
  mirror : Int32?
}

///|
/// What one decoded picture of the file looks like before any decoding: the
/// geometry, the bit depth, the colour description and the decoder
/// configuration the bitstream needs.
///
/// This is the structure M1 delivers. Everything downstream — CABAC, residual
/// reconstruction, YUV to RGB — takes an `ImageItem` plus its payload.
pub(all) struct ImageItem {
  id : Int64
  /// `hvc1`, `grid`, … as the file declares it.
  item_type : String
  /// The stored size, inside any clean aperture the item declares.
  width : Int64
  height : Int64
  /// The size before the aperture: what `ispe` says.
  stored_width : Int64
  stored_height : Int64
  /// The clean aperture in effect, or `None` when the item declares none.
  aperture : CleanAperture?
  /// Luma bit depth, 8 for an 8-bit profile and 10 for Main 10.
  bit_depth : Int32
  chroma_bit_depth : Int32
  /// `chroma_format_idc`: 0 mono, 1 4:2:0, 2 4:2:2, 3 4:4:4.
  chroma_format : Int32
  color : ColorInfo
  /// The `hvcC` record, parameter sets included. A grid has none of its own
  /// and takes its first tile's.
  hvc_c : HEVCConfig?
  /// The item's bytes, exactly as `iloc` addresses them.
  payload : Bytes
  transform : Transform
  /// Set when the picture is a stitch of tiles rather than one coded frame.
  grid : GridInfo?
  /// Set when the picture overlays several images onto one canvas.
  overlay : OverlayInfo?
  /// The item ids of the tiles, when it is a grid or overlay.
  tiles : Array[Int64]
  /// The auxiliary item carrying alpha, when the file has one.
  alpha : Int64?
}

///|
/// Whether an item is a layered HEVC picture.
///
/// A layered item carries an `lhvC` configuration (and its `infe` type is
/// `lhv1`), while its alternate plain `hvc1` item carries `hvcC`. Both refer
/// to the same `iloc` payload: the `hvc1` item is the base layer the official
/// tool prints. We detect layering from the property box, because the primary
/// item of a layered file is often the plain `hvc1` alternate, which can also
/// appear as the item the conversion pipeline decodes.
///
/// Only item types are checked here; the decoder itself decides whether to
/// display layer 0 when it sees higher-layer NALs in the payload.
pub fn HeifFile::is_layered_hevc_item(self : HeifFile, item_id : Int64) -> Bool {
  // The `altr` group tying the `hvc1` and `lhv1` alternatives together is not
  // parsed here, so detect layering from any item in the file: a layered HEIC
  // contains an `lhv1` item with an `lhvC` configuration. The `hvc1` alternate
  // shares the same `iloc` payload, which is what `item_id` decodes.
  if self.meta.items.get(item_id) is None {
    return false
  }
  for id in self.meta.order {
    match self.meta.items.get(id) {
      None => ()
      Some(it) =>
        if it.typ == "lhv1" || it.typ == "lhvc" {
          return true
        } else if self.meta.prop(it, "lhvC") is Some(_) {
          return true
        }
    }
  }
  false
}

///|
/// The item's size the way the file states it, aperture applied.
#warnings("-result_error_return")
fn HeifFile::item_size(
  self : HeifFile,
  it : Item,
) -> Result[(Int64, Int64), HeifError] {
  let ispe = match self.meta.prop(it, "ispe") {
    None => return Err(Invalid)
    Some(p) => p
  }
  if ispe.width <= 0L ||
    ispe.height <= 0L ||
    ispe.width > 1L << 20 ||
    ispe.height > 1L << 20 {
    return Err(Invalid)
  }
  let (sw, sh) = self.subsampling_of(it)
  match self.aperture_of(it, ispe.width, ispe.height, sw, sh) {
    Ok(Some(c)) => Ok((c.width, c.height))
    Ok(None) => Ok((ispe.width, ispe.height))
    Err(err) => Err(err)
  }
}

///|
/// `SubWidthC` and `SubHeightC` of Table 6-1, from the item's decoder
/// configuration — a grid takes its first tile's, as libheif reads it.
fn HeifFile::subsampling_of(self : HeifFile, it : Item) -> (Int64, Int64) {
  let mut cfg = self.meta.prop(it, "hvcC")
  if cfg is None && (it.typ == "grid" || it.typ == "iovl") {
    let tiles = self.meta.refs_to("dimg", it.id)
    if tiles.length() > 0 {
      match self.meta.items.get(tiles[0]) {
        Some(tile) => cfg = self.meta.prop(tile, "hvcC")
        None => ()
      }
    }
  }
  match cfg {
    None => (2L, 2L)
    Some(p) =>
      match p.hvc_c {
        None => (2L, 2L)
        Some(c) =>
          match c.chroma_format {
            0 | 3 => (1L, 1L)
            1 => (2L, 2L)
            _ => (2L, 1L)
          }
      }
  }
}

///|
/// The item's clean aperture, when it has one that lands on the chroma grid.
///
/// An aperture that does not align with the subsampling grid is one a decoder
/// cannot apply without resampling, so it is ignored rather than approximated.
#warnings("-result_error_return")
fn HeifFile::aperture_of(
  self : HeifFile,
  it : Item,
  w : Int64,
  h : Int64,
  sw : Int64,
  sh : Int64,
) -> Result[CleanAperture?, HeifError] {
  let p = match self.meta.prop(it, "clap") {
    None => return Ok(None)
    Some(p) => p
  }
  match crop_rect(p.clap, w, h) {
    None => Err(Invalid)
    Some(c) =>
      if sw <= 0L || sh <= 0L || c.horiz_off % sw != 0L || c.vert_off % sh != 0L {
        Err(Invalid)
      } else {
        Ok(Some(c))
      }
  }
}

///|
fn default_color_info() -> ColorInfo {
  {
    primaries: 2,
    transfer: 2,
    matrix: 2,
    full_range: false,
    icc: None,
    has_nclx: false,
  }
}

///|
/// The colour description of an item.
///
/// The bitstream's VUI declares one, and a `colr` box replaces it whole — but
/// only the `nclx` half does; an ICC profile travels alongside rather than
/// instead. A grid without a description of its own takes its first tile's.
/// `visited` rejects cycles and the depth limit bounds malformed derived-item
/// chains before they can exhaust the native stack.
#warnings("-result_error_return")
fn HeifFile::color_of_visited(
  self : HeifFile,
  it : Item,
  visited : Array[Int64],
) -> Result[ColorInfo, HeifError] {
  if visited.length() >= 64 || visited.contains(it.id) {
    return Err(Invalid)
  }
  visited.push(it.id)
  let ci : ColorInfo = default_color_info()
  let mut nclx = None
  let mut icc = None
  for (index, _) in it.props {
    if index < 0 || index >= self.meta.props.length() {
      continue
    }
    let p = self.meta.props[index]
    if p.typ != "colr" {
      continue
    }
    match p.colr {
      None => ()
      Some(c) => {
        if c.has_nclx {
          nclx = Some(c)
        }
        match c.icc {
          None => ()
          Some(profile) => icc = Some(profile)
        }
      }
    }
  }

  if it.typ == "grid" && (nclx is None || icc is None) {
    for tile in self.meta.refs_to("dimg", it.id) {
      let t = match self.meta.items.get(tile) {
        None => continue
        Some(t) => t
      }
      let tc = match self.color_of_visited(t, visited) {
        Ok(c) => c
        Err(err) => return Err(err)
      }
      if nclx is None && tc.has_nclx {
        nclx = Some(tc)
      }
      match tc.icc {
        None => ()
        Some(profile) => if icc is None { icc = Some(profile) }
      }
    }
  }

  match nclx {
    Some(c) => {
      ci.primaries = c.primaries
      ci.transfer = c.transfer
      ci.matrix = c.matrix
      ci.full_range = c.full_range
      ci.has_nclx = true
    }
    None => ()
  }
  ci.icc = icc
  ignore(visited.pop())
  Ok(ci)
}

///|
#warnings("-result_error_return")
fn HeifFile::color_of(
  self : HeifFile,
  it : Item,
) -> Result[ColorInfo, HeifError] {
  self.color_of_visited(it, [])
}

///|
/// The orientation boxes of an item.
fn HeifFile::transform_of(self : HeifFile, it : Item) -> Transform {
  let angle = match self.meta.prop(it, "irot") {
    None => 0
    Some(p) => p.angle
  }
  let mirror = match self.meta.prop(it, "imir") {
    None => None
    Some(p) => Some(p.axis)
  }
  { angle, mirror, }
}

///|
/// Describes an item without decoding it: geometry, bit depth, colour, the
/// decoder configuration and the payload bytes.
///
/// This is the "掏出来" half of M1: everything a decoder needs to be handed,
/// and nothing that would make a reader pay for the media data of a file it
/// only wants the header of.
#warnings("-result_error_return")
pub fn HeifFile::describe_item(
  self : HeifFile,
  item_id : Int64,
) -> Result[ImageItem, HeifError] {
  let it = match self.meta.items.get(item_id) {
    None => return Err(Invalid)
    Some(it) => it
  }
  if it.unsupported {
    return Err(Unsupported)
  }

  let (width, height) = match self.item_size(it) {
    Ok(size) => size
    Err(_) => return Err(Invalid)
  }
  let ispe = match self.meta.prop(it, "ispe") {
    None => return Err(Invalid)
    Some(p) => p
  }
  let (sw, sh) = self.subsampling_of(it)
  let aperture = match self.aperture_of(it, ispe.width, ispe.height, sw, sh) {
    Ok(a) => a
    Err(err) => return Err(err)
  }

  let payload = match self.item_payload(item_id) {
    Ok(p) => p
    Err(err) => return Err(err)
  }

  let cfg = self.meta.prop(it, "hvcC")

  let mut grid = None
  let mut overlay = None
  let mut tiles = []
  if it.typ == "grid" {
    match self.grid_info(item_id) {
      Ok(g) => {
        grid = Some(g)
        tiles = match self.grid_tiles(item_id) {
          Ok(t) => t
          Err(err) => return Err(err)
        }
      }
      Err(err) => return Err(err)
    }
  } else if it.typ == "iovl" {
    tiles = self.meta.refs_to("dimg", item_id)
    guard tiles.length() > 0 else { return Err(Invalid) }
    match self.overlay_info(item_id, tiles.length()) {
      Ok(o) => overlay = Some(o)
      Err(err) => return Err(err)
    }
  }

  let alpha = match self.alpha_of(item_id) {
    Ok(None) => None
    Ok(Some(a)) => Some(a.id)
    Err(err) => return Err(err)
  }

  let item_type = it.typ
  let mut bit_depth = 8
  let mut chroma_bit_depth = 8
  let mut chroma_format = 1
  // A grid carries no configuration of its own; its tiles do, and the first
  // one speaks for all of them.
  let mut config_source = cfg
  if config_source is None &&
    (it.typ == "grid" || it.typ == "iovl") &&
    tiles.length() > 0 {
    match self.meta.items.get(tiles[0]) {
      None => ()
      Some(tile) => config_source = self.meta.prop(tile, "hvcC")
    }
  }
  let mut hvc_config = None
  match cfg {
    None => ()
    Some(p) =>
      match p.hvc_c {
        None => ()
        Some(c) => {
          bit_depth = c.bit_depth_luma
          chroma_bit_depth = c.bit_depth_chroma
          chroma_format = c.chroma_format
          hvc_config = Some(c)
        }
      }
  }
  // The record a caller needs to feed a decoder is the item's own; for a grid
  // it is the first tile's, and `tiles` says where the rest live.
  if hvc_config is None {
    match config_source {
      None => ()
      Some(p) =>
        match p.hvc_c {
          None => ()
          Some(c) => {
            bit_depth = c.bit_depth_luma
            chroma_bit_depth = c.bit_depth_chroma
            chroma_format = c.chroma_format
          }
        }
    }
  }

  Ok({
    id: item_id,
    item_type,
    width,
    height,
    stored_width: ispe.width,
    stored_height: ispe.height,
    aperture,
    bit_depth,
    chroma_bit_depth,
    chroma_format,
    color: match self.color_of(it) {
      Ok(c) => c
      Err(err) => return Err(err)
    },
    hvc_c: hvc_config,
    payload,
    transform: self.transform_of(it),
    grid,
    overlay,
    tiles,
    alpha,
  })
}

///|
/// The picture the file is *about*: `pitm`, described.
///
/// A file whose primary item is a thumbnail is not one this port tries to
/// second-guess — `pitm` is authoritative. What the thumbnail relation buys is
/// `thumbnail_of`, so a caller that wants the small one asks for it by name.
#warnings("-result_error_return")
pub fn HeifFile::primary_image(self : HeifFile) -> Result[ImageItem, HeifError] {
  let it = match self.primary_item() {
    Ok(it) => it
    Err(err) => return Err(err)
  }
  self.describe_item(it.id)
}

///|
/// The picture a *conversion* should show: `pitm` when it is a picture of its
/// own, otherwise the first one the file has in `iinf` order.
///
/// `heif-convert` walks every top-level image of the file; this port writes
/// one picture, so what it needs is the one an enumerating reader would print
/// first. A thumbnail or an alpha plane is never that picture — it is a part
/// of another item, shown at the wrong size or with the wrong channels.
///
/// A derived `iden` item is not a picture of its own either: it is an
/// identity transformation of its `dimg` source with optional crop/rotation
/// properties, and this port has no derived-image render path. An item with a
/// `pred` reference likewise depends on another item's decoded pixels, which
/// this port cannot apply. Such items are skipped; a file whose only picture
/// is one of them gets an accurate error rather than a silently mis-oriented
/// image.
///
/// `pitm` still wins whenever it is a picture of its own, so a file that
/// declares its subject keeps it. When it names a thumbnail (C005's `pitm` is
/// a 128x72 preview), an `iden`, or is missing, the first displayable coded
/// image stands in. `primary_image` keeps the literal `pitm` reading for
/// `heicinfo`; this is the reading the conversion entry wants.
#warnings("-result_error_return")
pub fn HeifFile::display_image(self : HeifFile) -> Result[ImageItem, HeifError] {
  let prim = self.meta.primary
  if self.is_top_level_item(prim) {
    return self.describe_item(prim)
  }
  for id in self.meta.order {
    if self.is_top_level_item(id) {
      return self.describe_item(id)
    }
  }
  Err(Invalid)
}

///|
/// Whether the item is a picture in its own right: present, and not a
/// thumbnail, an auxiliary plane, or an `iden` derived image.
///
/// An `iden` item is an identity transform of a `dimg` source with optional
/// crop/rotation properties. This port has no derived-image render path, so
/// treating one as a standalone coded picture would silently ignore its
/// transform. It is skipped the same way a thumbnail is.
fn HeifFile::is_top_level_item(self : HeifFile, id : Int64) -> Bool {
  let it = match self.meta.items.get(id) {
    None => return false
    Some(it) => it
  }
  if it.typ == "iden" {
    return false
  }
  for r in self.meta.refs {
    if is_display_only(r.typ) && r.from == id {
      return false
    }
  }
  true
}

///|
/// The relations that mark an item as display-only rather than a picture of
/// its own.
///
/// `thmb` runs from a thumbnail to the picture it depicts, `auxl` from an
/// auxiliary plane (alpha, depth, gain map) to the picture it belongs to, and
/// `pred` from an image predicted from another one to its reference: in all
/// three the source is a part no viewer shows on its own. `dimg` is
/// deliberately not one of them — a grid tile or an overlay layer is a
/// complete picture, so `pitm` may name one.
fn is_display_only(typ : BoxType) -> Bool {
  typ == "thmb" || typ == "auxl" || typ == "pred"
}
