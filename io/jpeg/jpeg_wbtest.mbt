///|
test "every standard Huffman symbol gets a 1..16 bit code" {
  for
    (bits, values) in [
      (dc_luma_bits, dc_luma_values),
      (dc_chroma_bits, dc_chroma_values),
      (ac_luma_bits, ac_luma_values),
      (ac_chroma_bits, ac_chroma_values),
    ] {
    let table = HuffTable::build(bits, values)
    let mut total = 0
    for n in bits {
      total += n
    }
    assert_eq(values.length(), total)
    for v in values {
      assert_true(table.lengths[v] >= 1 && table.lengths[v] <= 16)
    }
  }
}

///|
test "coefficient quantisation rounds symmetrically" {
  assert_eq(round_coeff(1.7), 2)
  assert_eq(round_coeff(-1.7), -2)
  assert_eq(round_coeff(0.3), 0)
  assert_eq(round_coeff(-0.3), 0)
  assert_eq(round_coeff(0.5), 1)
  assert_eq(round_coeff(-0.5), -1)
}
