// 9.3.1 substream framing. The CTU loop visits CTBs in tile-scan order,
// restarting CABAC at each tile / wavefront-row entry point and at the end of
// a slice segment. The arithmetic state (and when applicable the context
// states) carries across dependent slice segments; tiles reinitialise the
// contexts and WPP rows copy the state saved after the previous row's second
// CTB. The single-slice/no-tools fast path stays byte-for-byte unchanged.

///|
/// One CABAC substream: the byte offset into the slice RBSP and the flags
/// describing how its contexts start.
pub(all) struct Substream {
  offset : Int32
  /// A tile boundary always reinitialises the contexts (9.3.1).
  tile_start : Bool
}

///|
/// Collects the substream start offsets of one slice segment. Entry point
/// offsets are cumulative byte counts from the first byte of slice data,
/// expressed in the escaped NAL payload and converted to RBSP indices by the
/// caller. The first substream always starts at `data_offset`.
pub fn substream_starts(
  data_offset : Int32,
  start_offsets : Array[Int32],
) -> Array[Substream] {
  let out : Array[Substream] = []
  out.push({ offset: data_offset, tile_start: true, })
  for off in start_offsets {
    out.push({ offset: off, tile_start: false, })
  }
  out
}

///|
/// The byte offset of the substream that follows the one indexed `index`,
/// or -1 when the current substream runs to the end of the slice data.
pub fn next_substream_offset(starts : Array[Substream], index : Int32) -> Int32 {
  if index + 1 >= starts.length() {
    -1
  } else {
    starts[index + 1].offset
  }
}
