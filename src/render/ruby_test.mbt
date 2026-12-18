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

///|
/// ruby 接入度量：块文本只含 base（不含 rt），注音宽度影响行盒数。
test "P2 ruby：块文本不含注音且影响折行" {
  let doc = match
    @xml.parse_document(
      "<html><body><p><ruby>漢<rt>かんじょかんじょ</rt></ruby></p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 20.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let blocks = match @render.measure(@render.Null, req) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(blocks.length() == 1, msg="一个段落块")
  assert_true(
    blocks[0].block.text == "漢",
    msg="块文本只含 base：" + blocks[0].block.text,
  )
  assert_true(
    blocks[0].block.lines > 1,
    msg="长注音加宽后应产生多行，实际 " +
      blocks[0].block.lines.to_string(),
  )
}
