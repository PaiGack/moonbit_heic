///|
test "iloc packs its four size nibbles into one 16-bit word" {
  // version 1, offset/length/base sizes 4, index size 0, one item in idat.
  let iloc : Array[Byte] = [
    0x01, 0x00, 0x00, 0x00, 0x44, 0x40, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x08,
  ]
  let box : Array[Byte] = [
    0x00,
    0x00,
    0x00,
    (iloc.length() + 8).to_byte(),
    b'i',
    b'l',
    b'o',
    b'c',
  ]
  box.append(iloc)
  let meta : Array[Byte] = [0x00, 0x00, 0x00, 0x00]
  meta.append(box)
  let m = parse_meta(Bytes::from_array(meta))
  let item = m.items.get(1L).unwrap()
  assert_eq(item.construction, 0)
  assert_eq(item.extents.length(), 1)
  assert_eq(item.extents[0].off, 0L)
  assert_eq(item.extents[0].len, 8L)
}

///|
test "iovl reads background and signed offsets in reference order" {
  let data : Array[Byte] = [
    0x00, 0x00, 0x00, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00, 0x64, 0x00,
    0x32, 0x00, 0x0A, 0xFF, 0xEC, 0xFF, 0xFB, 0x00, 0x07,
  ]
  let item : Item = {
    id: 1L,
    typ: "iovl",
    content_type: "",
    extents: [{ off: 0L, len: data.length().to_int64(), }],
    construction: 1,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
  let file : HeifFile = {
    ftyp: None,
    meta: {
      primary: 1L,
      order: [1L],
      items: Map([(1L, item)]),
      props: [],
      refs: [],
      idat: Bytes::from_array(data),
    },
    data: b"",
  }
  let o = file.overlay_info(1L, 2).unwrap()
  assert_eq(o.width, 100L)
  assert_eq(o.height, 50L)
  assert_eq(o.background, [1, 2, 3, 4])
  assert_eq(o.offsets, [(10L, -20L), (-5L, 7L)])
}

///|
test "known_property accepts rref as an informative required-reference list" {
  // `rref` says which reference types a reader must support; it does not
  // change how the picture is decoded, so an essential association to it must
  // not mark the item unsupported (C044's primary item carries one).
  assert_true(known_property("rref"))
  assert_false(known_property("pred"))
}

///|
test "an iden derived image is not a top-level display candidate" {
  let coded : Item = {
    id: 1L,
    typ: "hvc1",
    content_type: "",
    extents: [],
    construction: 0,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
  let derived : Item = { ..coded, id: 2L, typ: "iden", }
  let file : HeifFile = {
    ftyp: None,
    meta: {
      primary: 2L,
      order: [1L, 2L],
      items: Map([(1L, coded), (2L, derived)]),
      props: [],
      refs: [{ typ: "dimg", from: 2L, to: [1L], }],
      idat: b"",
    },
    data: b"",
  }
  // `pitm` names the derived item, but conversion must reach the coded image
  // behind it; the literal primary reading is unchanged.
  assert_false(file.is_top_level_item(2L))
  assert_true(file.is_top_level_item(1L))
  // Describe still rejects the derived item for callers that insist on it,
  // because a bare `iden` has no coded payload to hand a decoder.
  assert_true(file.describe_item(2L) is Err(Invalid))
}

///|
test "an item with a pred reference is not a standalone display candidate" {
  let coded : Item = {
    id: 1L,
    typ: "hvc1",
    content_type: "",
    extents: [],
    construction: 0,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
  let predicted : Item = { ..coded, id: 2L, }
  let file : HeifFile = {
    ftyp: None,
    meta: {
      primary: 2L,
      order: [1L, 2L],
      items: Map([(1L, coded), (2L, predicted)]),
      props: [],
      // `pred` from 2 to 1: item 2's pixels depend on item 1's decoded pixels.
      refs: [{ typ: "pred", from: 2L, to: [1L], }],
      idat: b"",
    },
    data: b"",
  }
  assert_false(file.is_top_level_item(2L))
  assert_true(file.is_top_level_item(1L))
}
