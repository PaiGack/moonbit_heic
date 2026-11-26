///|
/// Regression guards for malformed container inputs. These are whitebox
/// tests because the entry points are package-private parsing helpers.

///|
fn empty_meta() -> Meta {
  let items : Map[Int64, Item] = Map([])
  { primary: 0, order: [], items, props: [], refs: [], idat: b"", }
}

///|
test "iloc with all size fields zero is rejected" {
  let m = empty_meta()
  // version 0, sizes=0x00, base=0x00, item_count=0xffff.
  let payload = b"\x00\x00\x00\x00\x00\x00\xff\xff"
  let refused = try {
    ignore(m.parse_iloc(payload))
    false
  } catch {
    _ => true
  }
  // The old parser pushed 65535 extents per item for free: 65535*65535
  // extents from under 400 KB of input.
  assert_true(refused)
}

///|
test "iloc version 2 with a wrapped negative count is rejected" {
  let m = empty_meta()
  let payload = b"\x02\x00\x00\x00\x44\x44\x44\xff\xff\xff\xff"
  let refused = try {
    ignore(m.parse_iloc(payload))
    false
  } catch {
    _ => true
  }
  assert_true(refused)
}

///|
test "a dimg cycle in grid colour inheritance terminates" {
  let a : Item = {
    id: 1L,
    typ: "grid",
    content_type: "",
    extents: [],
    construction: 0,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
  let b : Item = {
    id: 2L,
    typ: "grid",
    content_type: "",
    extents: [],
    construction: 0,
    base_offset: 0L,
    props: [],
    unsupported: false,
  }
  let items : Map[Int64, Item] = Map([(1L, a), (2L, b)])
  let meta : Meta = {
    primary: 1L,
    order: [1L, 2L],
    items,
    props: [],
    refs: [
      { typ: "dimg", from: 1L, to: [2L], },
      { typ: "dimg", from: 2L, to: [1L], },
    ],
    idat: b"",
  }
  let f : HeifFile = { ftyp: None, meta, data: b"01234567", }
  let c = f.color_of(a)
  assert_eq(c.has_nclx, false)
  assert_eq(c.primaries, 2)
}

///|
test "iloc offsets that wrap Int64 are refused" {
  let min : Int64 = -9223372036854775807L - 1L
  let it : Item = {
    id: 1L,
    typ: "hvc1",
    content_type: "",
    extents: [{ off: min, len: 4L, }],
    construction: 0,
    base_offset: min,
    props: [],
    unsupported: false,
  }
  let items : Map[Int64, Item] = Map([(1L, it)])
  let meta : Meta = {
    primary: 1L,
    order: [1L],
    items,
    props: [],
    refs: [],
    idat: b"",
  }
  let f : HeifFile = { ftyp: None, meta, data: b"01234567", }
  // min + min used to wrap to zero and read the file header.
  assert_eq(f.primary_image_offset(), -1L)
  match f.item_payload(1L) {
    Err(Invalid) => ()
    _ => panic()
  }
}
