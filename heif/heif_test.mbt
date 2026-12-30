///|
test "full box header splits version and flags" {
  let header = @heif.read_full_box_header(0x00000000U)
  assert_eq(header.version, 0)
  assert_eq(header.flags, 0)
  let header = @heif.read_full_box_header(0x01000001U)
  assert_eq(header.version, 1)
  assert_eq(header.flags, 1)
  let header = @heif.read_full_box_header(0xFF123456U)
  assert_eq(header.version, 255)
  assert_eq(header.flags, 0x123456)
}

///|
test "box type stays a four-character string" {
  let box : @heif.BoxType = "meta"
  assert_eq(box, "meta")
}

///|
test "each_box walks a flat list and keeps payload offsets" {
  let data = b"\x00\x00\x00\x0cftypisom" + b"\x00\x00\x00\x08free"
  let walk = @heif.each_box(data, 0L)
  assert_true(walk.is_clean())
  assert_eq(walk.boxes.length(), 2)
  assert_eq(walk.boxes[0].typ, "ftyp")
  assert_eq(walk.boxes[0].payload.length(), 4)
  assert_eq(walk.boxes[0].offset, 8L)
  assert_eq(walk.boxes[1].typ, "free")
}

///|
test "each_box reads a 64-bit size" {
  // size == 1 means a largesize follows the type.
  let data = b"\x00\x00\x00\x01ftyp" +
    b"\x00\x00\x00\x00\x00\x00\x00\x18" +
    b"isomisom"
  let walk = @heif.each_box(data, 0L)
  assert_true(walk.is_clean())
  assert_eq(walk.boxes.length(), 1)
  assert_eq(walk.boxes[0].typ, "ftyp")
  // 24 - 16 header bytes.
  assert_eq(walk.boxes[0].payload.length(), 8)
}

///|
test "each_box reads size 0 as the rest of the container" {
  let data = b"\x00\x00\x00\x00mdat" + b"\xde\xad\xbe\xef"
  let walk = @heif.each_box(data, 0L)
  assert_true(walk.is_clean())
  assert_eq(walk.boxes.length(), 1)
  assert_eq(walk.boxes[0].payload.length(), 4)
}

///|
test "each_box reports a truncation instead of trapping" {
  // Declares 64 bytes, carries 4.
  let data = b"\x00\x00\x00\x40mdat" + b"\xde\xad\xbe\xef"
  let walk = @heif.each_box(data, 0L)
  assert_false(walk.is_clean())
  assert_eq(walk.boxes.length(), 0)
}

///|
test "each_box rejects a size smaller than its own header" {
  let data = b"\x00\x00\x00\x04mdat" +
    b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let walk = @heif.each_box(data, 0L)
  assert_false(walk.is_clean())
}

///|
test "each_box skips a uuid box without naming it" {
  let data = b"\x00\x00\x00\x18uuid" +
    b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let walk = @heif.each_box(data, 0L)
  assert_true(walk.is_clean())
  assert_eq(walk.boxes.length(), 0)
}

///|
test "display_image never returns a tile of a grid" {
  let f = @heif.parse(fixtures("grid.heic")).unwrap()
  let img = f.display_image().unwrap()
  // The grid is the item nothing derives from; its four tiles are `dimg`.
  assert_eq(img.item_type, "grid")
  assert_eq(img.tiles.length(), 4)
}

///|
test "display_image on a file with no items is an error, not a trap" {
  let f = @heif.parse(fixtures("minimal.heic")).unwrap()
  // The one item is a thumbnail of a picture that is not in the file, so
  // there is nothing to show.
  let meta = f.meta
  let refs : Array[@heif.ItemRef] = [{ typ: "thmb", from: 1L, to: [7L], }]
  let empty : @heif.HeifFile = {
    ftyp: None,
    meta: {
      primary: 1L,
      order: meta.order,
      items: meta.items,
      props: meta.props,
      refs,
      idat: meta.idat,
    },
    data: f.data,
  }
  assert_true(empty.display_image() is Err(@heif.Invalid))
}

///|
test "display_image prefers pitm when it names a top-level image" {
  let f = @heif.parse(fixtures("grid.heic")).unwrap()
  // The grid is `pitm`, and the four `dimg` references run from it, so the
  // grid itself is the top-level item and is returned as declared.
  assert_eq(f.meta.primary, 1L)
  let img = f.display_image().unwrap()
  assert_eq(img.id, 1L)
  assert_eq(img.item_type, "grid")
  assert_eq(img.tiles.length(), 4)
}

///|
test "display_image steps over a thumbnail that pitm points at" {
  let data = fixtures("thumb.heic")
  let f = @heif.parse(data).unwrap()
  // The `thmb` reference runs from the thumbnail (2) to the picture (1), so
  // the thumbnail is the derived item and 1 the top-level one.
  assert_eq(f.thumbnail_of(1L).unwrap().id, 2L)
  assert_eq(f.display_image().unwrap().id, 1L)
  // Point `pitm` at the thumbnail: the literal reading follows it, the
  // display reading reaches past it to the picture it depicts.
  let mutated = data.to_array()
  let at = pitm_id_offset(data)
  mutated[at] = b'\x00'
  mutated[at + 1] = b'\x02'
  let f2 = @heif.parse(Bytes::from_array(mutated)).unwrap()
  assert_eq(f2.meta.primary, 2L)
  assert_eq(f2.primary_image().unwrap().id, 2L)
  let img = f2.display_image().unwrap()
  assert_eq(img.id, 1L)
  assert_eq(img.width, 320L)
}

///|
test "display_image takes the first top-level image when pitm names none" {
  let data = fixtures("thumb.heic")
  // `pitm` version 0 carries a 2-byte item id; zero names no item at all.
  let mutated = data.to_array()
  let at = pitm_id_offset(data)
  mutated[at] = b'\x00'
  mutated[at + 1] = b'\x00'
  let f = @heif.parse(Bytes::from_array(mutated)).unwrap()
  assert_eq(f.meta.primary, 0L)
  assert_true(f.primary_image() is Err(_))
  assert_eq(f.display_image().unwrap().id, 1L)
}

///|
test "display_image skips an alpha plane" {
  let f = @heif.parse(fixtures("alpha.heic")).unwrap()
  // Item 2 is the alpha plane: its `auxl` reference runs from 2 to item 1,
  // so 2 is derived and 1 is the picture.
  assert_eq(f.alpha_of(1L).unwrap().unwrap().id, 2L)
  let img = f.display_image().unwrap()
  assert_eq(img.id, 1L)
  assert_eq(img.alpha, Some(2L))
}

///|
test "display_image reaches the grid tiles only through the grid" {
  let f = @heif.parse(fixtures("grid.heic")).unwrap()
  let img = f.display_image().unwrap()
  // Every tile is the target of a `dimg`, so none of them is top level.
  for tile in img.tiles {
    assert_true(f.describe_item(tile) is Ok(_))
  }
  assert_eq(img.item_type, "grid")
}

///|
test "display_image on a file with no top-level item is an error, not a trap" {
  let f = @heif.parse(fixtures("minimal.heic")).unwrap()
  // Make the only item an alpha plane of a picture that is not in the file:
  // nothing is left that a converter could show.
  let meta = f.meta
  let refs : Array[@heif.ItemRef] = [{ typ: "auxl", from: 1L, to: [99L], }]
  let starved : @heif.HeifFile = {
    ftyp: None,
    meta: {
      primary: 0L,
      order: meta.order,
      items: meta.items,
      props: meta.props,
      refs,
      idat: meta.idat,
    },
    data: f.data,
  }
  assert_true(starved.display_image() is Err(@heif.Invalid))
}

///|
/// The byte offset of the item id `pitm` declares.
///
/// `Meta` keeps the parsed value but not where it came from, so a test that
/// wants to rewrite `pitm` has to find the field in the file.
fn pitm_id_offset(data : Bytes) -> Int32 {
  // The box is `size(4) type(4) version+flags(4) id(2)`: the id is eight
  // bytes after the type.
  let at = find_sub(data, b"pitm")
  guard at >= 0 else { panic() }
  at + 8
}

///|
test "each_box flags a trailing fragment shorter than a box header" {
  let data = b"\x00\x00\x00\x0cftypisom" + b"\xde\xad\xbe"
  let walk = @heif.each_box(data, 0L)
  assert_false(walk.is_clean())
  assert_eq(walk.boxes.length(), 1)
}
