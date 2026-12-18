///|
/// 字形度量抽象：默认度量与旧显示宽度近似一致。
test "P1 metrics：默认度量保持 CJK 双宽近似" {
  let m = @render.default_glyph_metrics(16.0, 0.5)
  assert_true(@render.advance_of_char(m, 'A') == 8.0, msg="ASCII advance")
  assert_true(@render.advance_of_char(m, '中') == 16.0, msg="CJK advance")
  assert_true(
    @render.lines_with_metrics("中中中中", 40.0, m) == 2,
    msg="4 个汉字 / 每行 40px = 2 行",
  )
  assert_true(
    @render.lines_with_metrics("", 40.0, m) == 1,
    msg="空串至少一行",
  )
}

///|
/// 宿主注入真实 advance（例如 hmtx / measureText）后折行随之变化。
test "P1 metrics：注入逐字符 advance 改变行数" {
  let base = @render.default_glyph_metrics(16.0, 0.5)
  let wide = @render.glyph_metrics_with(base, [("W", 20.0)])
  assert_true(
    @render.lines_with_metrics("WWW", 20.0, wide) == 3,
    msg="每个 W 20px，宽度 20px => 3 行",
  )
  assert_true(
    @render.lines_with_metrics("WWW", 20.0, base) == 2,
    msg="默认 8px 时 2 行",
  )
}

///|
fn long_paragraph_doc() -> @xml.Element {
  let mut text = ""
  let mut i = 0
  while i < 40 {
    text = text + "这是一段用于验证分页行盒的中文文本。"
    i = i + 1
  }
  match
    @xml.parse_document(
      "<html><body><p>" + text + "</p><p>" + text + "</p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
}

///|
/// CJK 选项：禁则/标点挤压 + 竖排模型接入 Null 度量，内容守恒、确定性不变。
test "P2 CJK：measure_with_options 支持禁则与竖排" {
  let doc = long_paragraph_doc()
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 300.0,
    line_height: 20.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let legacy = match @render.measure(@render.Null, req) {
    Ok(b) => b
    Err(_) => panic()
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    kinsoku: true,
    punctuation_squeeze: true,
  }
  let cjk = match @render.measure_with_options(@render.Null, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(cjk.length() == legacy.length(), msg="块数一致")
  for i in 0..<cjk.length() {
    assert_true(
      @paginate.check_consistent(cjk[i].block) == "",
      msg="块一致：block " + i.to_string(),
    )
  }
  let vertical = @render.RenderOptions::{
    ..@render.default_render_options(),
    writing_mode: "vertical-rl",
    viewport_height: 120.0,
    kinsoku: true,
  }
  let v = match @render.measure_with_options(@render.Null, req, vertical) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(v[0].block.lines > 0, msg="竖排产出正行数/列数")
  assert_true(
    @render.invariant_visible_text_preserved(doc, v),
    msg="竖排内容守恒",
  )
}

///|
/// Crater 后端接入：真实布局产出块高度与行盒数，且满足分页一致性。
test "P1 Crater：真实布局度量文本行盒" {
  let doc = match
    @xml.parse_document(
      "<html><body><p>" +
      "Hello crater layout, this paragraph is long enough to wrap over several lines when the viewport is narrow. " +
      "第二段中文也参与真实行盒计算，用于确认中英混排高度非零。" +
      "</p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 300.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let blocks = match @render.measure(@render.Crater, req) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(blocks.length() == 1, msg="一个段落块")
  let b = blocks[0].block
  assert_true(b.splittable, msg="段落可拆")
  assert_true(
    b.lines >= 2,
    msg="窄视口下至少 2 行，实际 " + b.lines.to_string(),
  )
  assert_true(
    @paginate.check_consistent(b) == "",
    msg="高度与 lines*line_height 一致：" + @paginate.check_consistent(b),
  )
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="可见文本不丢",
  )
}

///|
/// Crater 外部 CSS 生效：缩窄段落宽度应增加行盒数。
test "P1 Crater：外部 CSS 参与 with_external_css" {
  let doc = match
    @xml.parse_document(
      "<html><body><p id=\"x\">" +
      "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua." +
      "</p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 400.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let plain = match @render.measure(@render.Crater, req) {
    Ok(b) => b
    Err(_) => panic()
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { font-size: 40px; }"],
  }
  let styled = match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    styled[0].block.lines > plain[0].block.lines,
    msg="放大字号后行数应增加：plain=" +
      plain[0].block.lines.to_string() +
      " styled=" +
      styled[0].block.lines.to_string(),
  )
}
