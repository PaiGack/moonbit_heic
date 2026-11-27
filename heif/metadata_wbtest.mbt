///|
fn item(
  id : Int64,
  typ : String,
  content_type : String,
  off : Int64,
  len : Int64,
) -> Item {
  {
    id,
    typ,
    content_type,
    extents: [{ off, len, }],
    construction: 1,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
}

///|
fn metadata_file() -> HeifFile {
  let idat = Bytes::from_array([
    0, 0, 0, 2, 73, 73, 42, 0, 1, 2, 3, 4, 60, 120, 47, 62, 60, 120, 47, 62, 77,
    77, 0, 42, 9, 9, 9, 9, 0, 0, 0, 99, 77, 77, 0, 42, 7,
  ])
  let items : Map[Int64, Item] = Map([
    (1L, item(1L, "hvc1", "", 0L, 0L)),
    (2L, item(2L, "Exif", "", 0L, 12L)),
    (3L, item(3L, "mime", "application/rdf+xml", 12L, 4L)),
    (4L, item(4L, "mime", "application/xml", 16L, 4L)),
    (5L, item(5L, "Exif", "", 20L, 8L)),
    (6L, item(6L, "Exif", "", 28L, 9L)),
  ])
  let meta : Meta = {
    primary: 1L,
    order: [1L, 2L, 3L, 4L, 5L, 6L],
    items,
    props: [],
    refs: [
      { typ: "cdsc", from: 2L, to: [1L], },
      { typ: "cdsc", from: 3L, to: [1L], },
      { typ: "cdsc", from: 4L, to: [1L], },
      { typ: "cdsc", from: 6L, to: [1L], },
    ],
    idat,
  }
  { ftyp: None, meta, data: b"", }
}

///|
test "Exif and XMP are read verbatim from cdsc-linked items" {
  let f = metadata_file()
  let meta = f.metadata_of(1L)
  assert_eq(meta.length(), 3)
  assert_eq(meta[0].id, 2L)
  assert_eq(meta[0].payload, Bytes::from_array([73, 73, 42, 0, 1, 2, 3, 4]))
  assert_eq(meta[1].id, 3L)
  assert_eq(meta[1].payload, b"<x/>")
  // A bad 4-byte offset does not hide a TIFF header that is still there.
  assert_eq(meta[2].payload, Bytes::from_array([77, 77, 0, 42, 7]))
  assert_eq(f.raw_exif(1L).unwrap(), meta[0].payload)
  assert_eq(f.raw_xmp(1L).unwrap(), b"<x/>")
  // Metadata pointing at another picture is not this picture's metadata.
  assert_true(f.raw_exif(2L) is None)
}
