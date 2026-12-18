///|
test "P2 ruby：拆分 base/注音并按较宽者度量" {
  let doc = match
    @xml.parse_document(
      "<html><body><p><ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp></ruby></p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let ruby = match @xml.find_descendant(doc, "ruby") {
    Some(r) => r
    None => panic()
  }
  let (base, ann) = @render.ruby_parts(ruby)
  assert_true(base == "漢", msg="base：" + base)
  assert_true(ann == "かん", msg="注音：" + ann)
  let m = @render.default_glyph_metrics(16.0, 0.5)
  let w = @render.ruby_advance(ruby, m, 0.5)
  // base=16, 注音 2 字 × 16 × 0.5 = 16 -> 16
  assert_true(w == 16.0, msg="宽度取较大者，实际 " + w.to_string())
  assert_true(
    @render.ruby_lines(ruby, 100.0, m, 0.5) == 1,
    msg="一行的 ruby",
  )
}
