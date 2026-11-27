///|
/// Metadata items are not pictures: they live in `meta` beside the image and
/// point at the picture they describe with a `cdsc` item reference. Keeping
/// their payload verbatim is the job of this layer — Exif's TIFF header offset
/// is the one byte-level detail the container defines, XMP is already a packet.

///|
pub(all) enum MetadataKind {
  Exif
  Xmp
}

///|
/// One metadata item associated with a picture.
pub(all) struct Metadata {
  kind : MetadataKind
  /// The item id, useful when a file carries two packets of one kind.
  id : Int64
  /// Exif: the TIFF payload after the 4-byte header offset. XMP: the packet
  /// exactly as the item stores it.
  payload : Bytes
}

///|
let xmp_content_type : String = "application/rdf+xml"

///|
/// The TIFF magic an Exif item's 4-byte header offset points at.
fn is_tiff(data : Bytes, at : Int64) -> Bool {
  if at < 0L || at + 4L > data.length().to_int64() {
    return false
  }
  let i = at.to_int()
  (
    data[i] == b'I' &&
    data[i + 1] == b'I' &&
    data[i + 2] == b'\x2a' &&
    data[i + 3] == b'\x00'
  ) ||
  (
    data[i] == b'M' &&
    data[i + 1] == b'M' &&
    data[i + 2] == b'\x00' &&
    data[i + 3] == b'\x2a'
  )
}

///|
fn exif_payload(data : Bytes) -> Bytes? {
  if data.length() < 4 {
    return None
  }
  let offset = (data[0].to_int64() << 24) |
    (data[1].to_int64() << 16) |
    (data[2].to_int64() << 8) |
    data[3].to_int64()
  if is_tiff(data, 4L + offset) {
    return Some(
      data
      .exact_view(start=(4L + offset).to_int(), end=data.length())
      .to_owned(),
    )
  }
  // A writer that got the offset wrong still leaves a readable TIFF header
  // behind it; libheif scans for it rather than dropping the metadata.
  for i in 4..<data.length() {
    if is_tiff(data, i.to_int64()) {
      return Some(data.exact_view(start=i, end=data.length()).to_owned())
    }
  }
  None
}

///|
/// All metadata items describing `item_id`, in the order they appear in the
/// file. A file without a primary image cannot express the `cdsc` relation, so
/// it hands up its metadata unconditionally, as the upstream decoder does.
pub fn HeifFile::metadata_of(
  self : HeifFile,
  item_id : Int64,
) -> Array[Metadata] {
  let out : Array[Metadata] = []
  for id in self.meta.order {
    let it = match self.meta.items.get(id) {
      None => continue
      Some(it) => it
    }
    if it.unsupported {
      continue
    }
    let kind = if it.typ == "Exif" && it.content_type == "" {
      Exif
    } else if it.typ == "mime" && it.content_type == xmp_content_type {
      Xmp
    } else {
      continue
    }
    if self.meta.primary != 0L &&
      !self.meta.refs_to("cdsc", it.id).contains(item_id) {
      continue
    }
    let raw = match self.item_payload(it.id) {
      Ok(raw) => raw
      Err(_) => continue
    }
    match kind {
      Exif =>
        match exif_payload(raw) {
          None => ()
          Some(tiff) => out.push({ kind, id: it.id, payload: tiff, })
        }
      Xmp => out.push({ kind, id: it.id, payload: raw, })
    }
  }
  out
}

///|
/// The raw TIFF payload of the Exif item describing `item_id`, if any.
pub fn HeifFile::raw_exif(self : HeifFile, item_id : Int64) -> Bytes? {
  for m in self.metadata_of(item_id) {
    if m.kind is Exif {
      return Some(m.payload)
    }
  }
  None
}

///|
/// The raw XMP packet of the item describing `item_id`, if any.
pub fn HeifFile::raw_xmp(self : HeifFile, item_id : Int64) -> Bytes? {
  for m in self.metadata_of(item_id) {
    if m.kind is Xmp {
      return Some(m.payload)
    }
  }
  None
}
