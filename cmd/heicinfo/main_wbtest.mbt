///|
test "heicinfo accepts --exif and --xmp before the paths" {
  match parse_args(["--exif", "a.heic", "--xmp", "b.heic"]) {
    Ok(Some(opts)) => {
      assert_eq(opts.paths, ["a.heic", "b.heic"])
      assert_true(opts.show_exif)
      assert_true(opts.show_xmp)
    }
    _ => abort("expected parsed options")
  }
}

///|
test "the one-line summary reports raw metadata sizes" {
  let color : @heif.ColorInfo = {
    primaries: 1,
    transfer: 13,
    matrix: 6,
    full_range: true,
    icc: None,
    has_nclx: true,
  }
  let img : @heif.ImageItem = {
    id: 1L,
    item_type: "hvc1",
    width: 2L,
    height: 2L,
    stored_width: 2L,
    stored_height: 2L,
    aperture: None,
    bit_depth: 8,
    chroma_bit_depth: 8,
    chroma_format: 1,
    color,
    hvc_c: None,
    payload: b"1234",
    transform: { angle: 0, mirror: None, },
    grid: None,
    overlay: None,
    tiles: [],
    alpha: None,
  }
  let meta : Array[@heif.Metadata] = [
    {
      kind: @heif.Exif,
      id: 2L,
      payload: Bytes::from_array([73, 73, 42, 0, 1, 2, 3, 4]),
    },
    { kind: @heif.Xmp, id: 3L, payload: b"<x/>", },
  ]
  let line = summarize(img, meta)
  assert_true(line.contains("exif 8B"))
  assert_true(line.contains("xmp 4B"))
  assert_eq(hex(Bytes::from_array([0, 15, 255])), "000fff")
}

///|
test "weight scales large Int64 byte counts without Int32 overflow" {
  // 300_000_000 * 10 exceeds Int32::MAX; the old Int32 version printed a
  // negative size here.
  assert_eq(weight(300000000L), "286.1MB")
  assert_eq(weight(2147483647L), "2047.9MB")
  assert_eq(weight(1048576L), "1.0MB")
  assert_eq(weight(1536L), "1.5KB")
  assert_eq(weight(1023L), "1023B")
}
