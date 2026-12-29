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

///|
/// 整章布局：祖先/跨块 CSS 选择器生效（.chapter p）。
test "P1 Crater：整章布局让祖先选择器生效" {
  let doc = match
    @xml.parse_document(
      "<html><body><div class=\"chapter\"><p>" +
      "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua." +
      "</p></div></body></html>",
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
    css: [".chapter p { font-size: 40px; }"],
  }
  let styled = match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    styled[0].block.lines > plain[0].block.lines,
    msg="祖先选择器应生效：plain=" +
      plain[0].block.lines.to_string() +
      " styled=" +
      styled[0].block.lines.to_string(),
  )
}

///|
/// 行高来自布局树计算样式，而不是配置默认 line_height。
test "P1 Crater：使用实际行高而非配置反推" {
  let doc = match
    @xml.parse_document(
      "<html><body><p id=\"special\">" +
      "One two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen." +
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
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["#special { line-height: 48px; }"],
  }
  let blocks = match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  let b = blocks[0].block
  assert_true(
    b.line_height == 48.0,
    msg="实际行高应为 48，实际 " + b.line_height.to_string(),
  )
  assert_true(@paginate.check_consistent(b) == "", msg="高度与行数一致")
  let opts2 = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { line-height: 24px; }"],
  }
  let plain = match @render.measure_with_options(@render.Crater, req, opts2) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    plain[0].block.line_height == 24.0,
    msg="对照实际行高为 24",
  )
  assert_true(
    b.height > plain[0].block.height,
    msg="实际行高变化应改变块高",
  )
}

///|
/// 标题使用真实 h1/h2 元素与内联标记；作者 CSS 能作用于标题内部。
test "P1 Crater：标题保留真实元素与内联标记" {
  let doc = match
    @xml.parse_document(
      "<html><body><h1>Big <em>heading</em></h1></body></html>",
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
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["h1 { font-size: 20px; line-height: 24px; }"],
  }
  let plain = match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  let opts2 = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["h1 { font-size: 100px; line-height: 100px; }"],
  }
  let styled = match @render.measure_with_options(@render.Crater, req, opts2) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    styled[0].block.height > plain[0].block.height,
    msg="h1 em 内联标记样式应影响标题高度：plain=" +
      plain[0].block.height.to_string() +
      " styled=" +
      styled[0].block.height.to_string(),
  )
  assert_true(
    styled[0].block.text.contains("Big heading"),
    msg="标题文字保留",
  )
}

///|
/// margin 计入块高：p 的上下 margin 折算为额外行盒，文档化契约。
test "P1 Crater：上下 margin 计入块高" {
  let doc = match
    @xml.parse_document(
      "<html><body><p>First line of text that wraps into two lines in a narrow viewport width.</p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 260.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let a = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: ["p { margin: 0; line-height: 24px; }"],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  let b = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: ["p { margin: 12px 0; line-height: 24px; }"],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    b[0].block.height > a[0].block.height,
    msg="margin 应计入块高：no-margin=" +
      a[0].block.height.to_string() +
      " with-margin=" +
      b[0].block.height.to_string(),
  )
}

///|
/// marker 去冲突：作者 id `__mr_0` / 后代 `__mr_1` 不能污染其他块高度。
test "P1 Crater：合成 marker 不与作者 id 冲突" {
  let mut long = ""
  let mut i = 0
  while i < 60 {
    long = long + "word "
    i = i + 1
  }
  let doc = match
    @xml.parse_document(
      "<html><body><p id=\"__mr_0\">" +
      long +
      "<span id=\"__mr_1\">tail</span></p><p>short</p></body></html>",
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
  assert_true(blocks.length() == 2, msg="两个块")
  assert_true(
    blocks[0].block.lines > blocks[1].block.lines,
    msg="长段行数应大于短段：long=" +
      blocks[0].block.lines.to_string() +
      " short=" +
      blocks[1].block.lines.to_string(),
  )
}

///|
/// P0：`#text` 段是「文本节点 + 不带 id 的行内元素」的整段，Crater 必须把
/// 整段包进同一个 marker span（而不是只包第一个文本节点）。
test "P0 Crater：#text 段包含行内元素时整段被 marker 包裹" {
  let doc = match
    @xml.parse_document(
      "<html><body><div>序章 <em>一</em> 开始了<p>正文</p></div>" +
      "<div><em>只有</em><p>第二段</p></div></body></html>",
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
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: [".mr-text { line-height: 48px; }"],
  }
  let blocks = match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    blocks.length() == 4,
    msg="四个块，实际 " + blocks.length().to_string(),
  )
  let text_blocks : Array[@render.MeasuredBlock] = []
  for m in blocks {
    if @util.ends_with(m.path, "#text") || @util.contains(m.path, "/#text") {
      text_blocks.push(m)
    }
  }
  assert_true(
    text_blocks.length() == 2,
    msg="两个 #text 段，实际 " + text_blocks.length().to_string(),
  )
  assert_true(
    text_blocks[0].block.text == "序章 一 开始了",
    msg="混排段文本：" + text_blocks[0].block.text,
  )
  assert_true(
    text_blocks[1].block.text == "只有",
    msg="单行内元素段文本：" + text_blocks[1].block.text,
  )
  for m in text_blocks {
    assert_true(
      m.block.line_height == 48.0,
      msg="marker span 的 CSS 行高应生效（证明整段被包裹）：" +
        m.path +
        " lh=" +
        m.block.line_height.to_string(),
    )
    assert_true(
      @paginate.check_consistent(m.block) == "",
      msg="块一致：" + @paginate.check_consistent(m.block),
    )
  }
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="可见文本守恒",
  )
}

///|
/// P0：跨多行的 `#text` 段高度必须覆盖全部行，而不是单行盒。
test "P0 Crater：跨多行 #text 段高度覆盖全部行" {
  let mut long = ""
  let mut i = 0
  while i < 12 {
    long = long + "This is a long text run before the block. "
    i = i + 1
  }
  let doc = match
    @xml.parse_document(
      "<html><body><div>" + long + "<p>tail</p></div></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 260.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let blocks = match @render.measure(@render.Crater, req) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(blocks.length() == 2, msg="两个块")
  let text_block = match blocks[0].path.contains("#text") {
    true => blocks[0]
    false => blocks[1]
  }
  assert_true(
    text_block.block.lines >= 2,
    msg="#text 段应折成多行，实际 " +
      text_block.block.lines.to_string(),
  )
  assert_true(
    text_block.block.height >=
    text_block.block.lines.to_double() * text_block.block.line_height - 0.000001,
    msg="高度应覆盖多行：h=" +
      text_block.block.height.to_string() +
      " lines=" +
      text_block.block.lines.to_string(),
  )
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="可见文本守恒",
  )
}

///|
test "P1 metrics：advance_of_text 换行不计宽且取最长行" {
  let m = @render.default_glyph_metrics(16.0, 0.5)
  assert_true(
    @render.advance_of_text(m, "ab\nc") == 16.0,
    msg="最长行 ab=16，换行不计宽度",
  )
}

///|
/// 横排中文默认启用禁则（core 传入 typography.cjk_kinsoku=true）。
test "P2 CJK：横排禁则让行尾标点悬挂" {
  let doc = match
    @xml.parse_document("<html><body><p>中文。</p></body></html>") {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 32.0,
    line_height: 20.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let off = @render.RenderOptions::{
    ..@render.default_render_options(),
    kinsoku: false,
  }
  let on = @render.RenderOptions::{
    ..@render.default_render_options(),
    kinsoku: true,
  }
  let a = match @render.measure_with_options(@render.Null, req, off) {
    Ok(b) => b
    Err(_) => panic()
  }
  let b = match @render.measure_with_options(@render.Null, req, on) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    a[0].block.lines == 2,
    msg="关闭禁则时标点被挤到下一行",
  )
  assert_true(b[0].block.lines == 1, msg="开启禁则时标点悬挂在本行")
}

///|
/// P1：`#id` 选择器改写成 marker id 后特异性不降级，十六进制颜色/注释/
/// url(#fragment) 不被误改。
test "P1 Crater：CSS id 重写保持特异性且不误伤颜色" {
  let mut text = ""
  let mut i = 0
  while i < 30 {
    text = text + "lorem ipsum dolor sit amet "
    i = i + 1
  }
  let doc = match
    @xml.parse_document(
      "<html><body><p id=\"d41d8c\" class=\"huge\">" +
      text +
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
  let base = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: [".huge { font-size: 40px; }"],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  let styled = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: [
        "#d41d8c { font-size: 20px; } .huge { font-size: 40px; } p { color: #d41d8c; } /* #d41d8c */",
      ],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  // `#d41d8c` 特异性 (1,0,0) 高于 `.huge` (0,1,0)：即使写在前面也生效。
  assert_true(
    styled[0].block.lines < base[0].block.lines,
    msg="id 选择器应压过类选择器：styled=" +
      styled[0].block.lines.to_string() +
      " base=" +
      base[0].block.lines.to_string(),
  )
}

///|
/// P1：`@media` 内选择器里的 `#id` 也会被改写。
test "P1 Crater：@media 内的 id 选择器生效" {
  let doc = match
    @xml.parse_document(
      "<html><body><p id=\"box\">One two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen.</p></body></html>",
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
  let plain = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: [],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  let styled = match
    @render.measure_with_options(@render.Crater, req, @render.RenderOptions::{
      ..@render.default_render_options(),
      css: ["@media screen { #box { line-height: 48px; } }"],
    }) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    styled[0].block.line_height == 48.0,
    msg="@media 内 id 选择器应生效，实际行高 " +
      styled[0].block.line_height.to_string() +
      " plain=" +
      plain[0].block.line_height.to_string(),
  )
}

///|
/// 测试辅助：按给定宽度用 Crater 度量首个块的行盒数（p 默认 margin 清零）。
fn measure_crater_lines(html : String, width : Double) -> Int32 {
  let doc = match @xml.parse_document(html) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: width,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => if b.length() > 0 { b[0].block.lines } else { 0 }
    Err(_) => panic()
  }
}

///|
fn measure_crater_height(html : String, width : Double) -> Double {
  let doc = match @xml.parse_document(html) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: width,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  match @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => if b.length() > 0 { b[0].block.height } else { 0.0 }
    Err(_) => panic()
  }
}

///|
/// P2 Crater：ruby 注音（rt/rp）被隐藏且不按正文排进行盒；超出 base 的
/// 注音宽度用 inline-block 占位与 Null 模型对齐。
test "P2 Crater：ruby 注音不参与行盒且宽度加宽生效" {
  let short_doc = match
    @xml.parse_document(
      "<html><body><p><ruby>漢字漢字<rp>(</rp><rt>かん</rt><rp>)</rp></ruby></p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req_short = @render.RenderRequest::{
    doc: short_doc,
    viewport_width: 70.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let opts_m0 = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  let short = match
    @render.measure_with_options(@render.Crater, req_short, opts_m0) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    short[0].block.text == "漢字漢字",
    msg="块文本只含 base：" + short[0].block.text,
  )
  let plain_70 = measure_crater_lines(
    "<html><body><p>漢字漢字</p></body></html>", 70.0,
  )
  assert_true(
    short[0].block.lines == plain_70,
    msg="短注音/rp 不应撑多行：ruby=" +
      short[0].block.lines.to_string() +
      " plain=" +
      plain_70.to_string(),
  )
  let long_doc = match
    @xml.parse_document(
      "<html><body><p><ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょかんじょかんじょかんじょかんじょかんじょかんじょかんじょ</rt></ruby></p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req_long = @render.RenderRequest::{
    doc: long_doc,
    viewport_width: 300.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let long = match
    @render.measure_with_options(@render.Crater, req_long, opts_m0) {
    Ok(b) => b
    Err(_) => panic()
  }
  let plain_300 = measure_crater_lines(
    "<html><body><p>漢字漢字</p></body></html>", 300.0,
  )
  assert_true(
    long[0].block.lines > plain_300,
    msg="长注音加宽应增加行数：long=" +
      long[0].block.lines.to_string() +
      " plain=" +
      plain_300.to_string(),
  )
  assert_true(
    @render.invariant_visible_text_preserved(long_doc, long),
    msg="可见文本守恒",
  )
}

///|
/// P0/P1-1/P1-2：ruby 与正文混排、多 ruby 交替、内联 display:none/hidden
/// 内容在 Crater 与 Null 下行数一致（crater 0.19.3 对行内盒内的
/// display:none 子元素会塌缩段落高度，因此合成文档直接丢弃 rt/rp 与隐藏子树）。
test "P0 Crater：ruby 混排与内联隐藏行数对齐 Null" {
  let cases = [
    "<html><body><p>前文<span>漢字</span>後文</p></body></html>", "<html><body><p><ruby>漢字漢字<rp>(</rp><rt>かん</rt><rp>)</rp></ruby></p></body></html>",
    "<html><body><p>前文<ruby>漢字漢字<rt>かん</rt></ruby>後文</p></body></html>",
    "<html><body><p>前文<span>漢字<rt>かん</rt></span>後文</p></body></html>",
    "<html><body><p>前文<em>漢字<rt>かん</rt></em>後文</p></body></html>",
    "<html><body><p><ruby>漢<rt>かん</rt></ruby><ruby>字<rt>じ</rt></ruby><ruby>文<rt>ぶん</rt></ruby><ruby>字<rt>じ</rt></ruby><ruby>漢<rt>かん</rt></ruby><ruby>字<rt>じ</rt></ruby><ruby>文<rt>ぶん</rt></ruby><ruby>字<rt>じ</rt></ruby></p></body></html>",
    "<html><body><p>前文<span>漢字<span style=\"display:none\">かん</span></span>後文</p></body></html>",
    "<html><body><p>前文<span hidden=\"\">隠し</span>後文</p></body></html>",
  ]
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  for html in cases {
    let doc = match @xml.parse_document(html) {
      Ok(d) => d
      Err(_) => panic()
    }
    let req = @render.RenderRequest::{
      doc,
      viewport_width: 40.0,
      line_height: 24.0,
      font_size_px: 16.0,
      avg_char_width_ratio: 0.5,
    }
    let null_blocks = match
      @render.measure_with_options(@render.Null, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    let crater_blocks = match
      @render.measure_with_options(@render.Crater, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    assert_true(
      null_blocks.length() == crater_blocks.length(),
      msg="块数一致：" + html,
    )
    for i in 0..<null_blocks.length() {
      assert_true(
        null_blocks[i].block.text == crater_blocks[i].block.text,
        msg="块文本一致：" + html,
      )
      assert_true(
        null_blocks[i].block.lines == crater_blocks[i].block.lines,
        msg="行数一致（" +
          null_blocks[i].block.lines.to_string() +
          " vs " +
          crater_blocks[i].block.lines.to_string() +
          "）：" +
          html,
      )
    }
  }
}

///|
/// P1/P2：长注音（extra>0）与正文混排时，占位作为兄弟节点生效：
/// 视口 100/130/160/300 下行数与 Null 对齐，且窄视口确实因加宽折行。
test "P1 Crater：长注音与正文混排行数对齐 Null" {
  let html = "<html><body><p>前文<ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょ</rt></ruby>後文</p></body></html>"
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  for width in [100.0, 130.0, 160.0, 300.0] {
    let doc = match @xml.parse_document(html) {
      Ok(d) => d
      Err(_) => panic()
    }
    let req = @render.RenderRequest::{
      doc,
      viewport_width: width,
      line_height: 24.0,
      font_size_px: 16.0,
      avg_char_width_ratio: 0.5,
    }
    let null_blocks = match
      @render.measure_with_options(@render.Null, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    let crater_blocks = match
      @render.measure_with_options(@render.Crater, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    assert_true(
      null_blocks[0].block.lines == crater_blocks[0].block.lines,
      msg="宽度 " +
        width.to_string() +
        "：Null=" +
        null_blocks[0].block.lines.to_string() +
        " Crater=" +
        crater_blocks[0].block.lines.to_string(),
    )
  }
}

///|
/// P2：带额外宽度（extra>0）与正文混排的占位确实参与 Crater 折行：
/// 窄视口下比无注音对照多行，宽视口下同样单行。
test "P2 Crater：额外宽度占位影响混排段落折行" {
  let base = "<html><body><p>前文<ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょ</rt></ruby>後文</p></body></html>"
  let plain = "<html><body><p>前文漢字漢字後文</p></body></html>"
  let lines_ruby_130 = measure_crater_lines(base, 130.0)
  let lines_plain_130 = measure_crater_lines(plain, 130.0)
  assert_true(
    lines_ruby_130 > lines_plain_130,
    msg="窄视口长注音应增加行数：ruby=" +
      lines_ruby_130.to_string() +
      " plain=" +
      lines_plain_130.to_string(),
  )
  let lines_ruby_300 = measure_crater_lines(base, 300.0)
  let lines_plain_300 = measure_crater_lines(plain, 300.0)
  assert_true(
    lines_ruby_300 == lines_plain_300 && lines_ruby_300 == 1,
    msg="宽视口应保持单行：ruby=" +
      lines_ruby_300.to_string() +
      " plain=" +
      lines_plain_300.to_string(),
  )
}

///|
/// P1-1：height:0 占位在常规/紧凑行高与放大字号下都不抬高行盒。
test "P1 Crater：height:0 占位同行时不抬高行盒" {
  let with_ruby = "<html><body><p>前文<ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょ</rt></ruby>後文</p></body></html>"
  let plain = "<html><body><p>前文<span>漢字漢字</span>後文</p></body></html>"
  let h_ruby = measure_crater_height(with_ruby, 300.0)
  let h_plain = measure_crater_height(plain, 300.0)
  assert_true(
    h_ruby == h_plain,
    msg="同行占位不应抬高行盒：ruby=" +
      h_ruby.to_string() +
      " plain=" +
      h_plain.to_string(),
  )
  let css_cases = [
    ("p{margin:0;line-height:16px;} p span{font-size:16px;}", 16.0),
    ("p{margin:0;line-height:24px;} p span{font-size:32px;}", 24.0),
  ]
  for item in css_cases {
    let (css, lh) = item
    let opts = @render.RenderOptions::{
      ..@render.default_render_options(),
      css: [css],
    }
    let measure_height = fn(html : String) -> Double {
      let d = match @xml.parse_document(html) {
        Ok(d) => d
        Err(_) => panic()
      }
      let req = @render.RenderRequest::{
        doc: d,
        viewport_width: 300.0,
        line_height: lh,
        font_size_px: 16.0,
        avg_char_width_ratio: 0.5,
      }
      match @render.measure_with_options(@render.Crater, req, opts) {
        Ok(b) => if b.length() > 0 { b[0].block.height } else { 0.0 }
        Err(_) => panic()
      }
    }
    let h1 = measure_height(with_ruby)
    let h2 = measure_height(plain)
    assert_true(
      h1 == h2,
      msg="CSS " +
        css +
        " 下行盒应一致：ruby=" +
        h1.to_string() +
        " plain=" +
        h2.to_string(),
    )
  }
}

///|
/// P1：ruby 独占窄视口时占位换行参与行数，Crater 与 Null 都是 2 行。
test "P1 Crater：ruby 独占窄视口占位参与折行" {
  let html = "<html><body><p><ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょ</rt></ruby></p></body></html>"
  let doc = match @xml.parse_document(html) {
    Ok(d) => d
    Err(_) => panic()
  }
  let req = @render.RenderRequest::{
    doc,
    viewport_width: 100.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  let null_blocks = match
    @render.measure_with_options(@render.Null, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  let crater_blocks = match
    @render.measure_with_options(@render.Crater, req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  assert_true(
    null_blocks[0].block.lines == 2,
    msg="Null 应为 2 行，实际 " + null_blocks[0].block.lines.to_string(),
  )
  assert_true(
    crater_blocks[0].block.lines == 2,
    msg="Crater 应为 2 行，实际 " +
      crater_blocks[0].block.lines.to_string(),
  )
  // 含注音段落与同结构无注音段落相比，行数差不超过 1。
  let plain_html = "<html><body><p><ruby>漢字漢字</ruby></p></body></html>"
  let plain_doc = match @xml.parse_document(plain_html) {
    Ok(d) => d
    Err(_) => panic()
  }
  let plain_req = @render.RenderRequest::{
    doc: plain_doc,
    viewport_width: 100.0,
    line_height: 24.0,
    font_size_px: 16.0,
    avg_char_width_ratio: 0.5,
  }
  let plain_blocks = match
    @render.measure_with_options(@render.Crater, plain_req, opts) {
    Ok(b) => b
    Err(_) => panic()
  }
  let diff = crater_blocks[0].block.lines - plain_blocks[0].block.lines
  assert_true(
    diff <= 1,
    msg="含注音与无注音行数差应 ≤1：annotated=" +
      crater_blocks[0].block.lines.to_string() +
      " plain=" +
      plain_blocks[0].block.lines.to_string(),
  )
}

///|
/// P1：`#text` 段与列表段（含 `/#cont` 续段）的 Null 行数也计入 ruby 注音加宽，
/// 且 Crater 不低于 Null。
test "P1 Null/Crater：#text 与列表段接入注音加宽" {
  let ruby_note = "かんじょかんじょかんじょかんじょ"
  let div_ruby = "<html><body><div>前文<ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby>後文<p>段落</p></div></body></html>"
  let div_plain = "<html><body><div>前文漢字漢字後文<p>段落</p></div></body></html>"
  let li_ruby = "<html><body><ul><li>前文<ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby>後文</li></ul></body></html>"
  let li_plain = "<html><body><ul><li>前文漢字漢字後文</li></ul></body></html>"
  let cont_ruby = "<html><body><ul><li>前文<p>子<ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby></p></li></ul></body></html>"
  let cont_plain = "<html><body><ul><li>前文<p>子漢字漢字</p></li></ul></body></html>"
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  let first_lines = fn(
    html : String,
    width : Double,
    backend : @render.Backend,
    needle : String,
  ) -> Int32 {
    let doc = match @xml.parse_document(html) {
      Ok(d) => d
      Err(_) => panic()
    }
    let req = @render.RenderRequest::{
      doc,
      viewport_width: width,
      line_height: 24.0,
      font_size_px: 16.0,
      avg_char_width_ratio: 0.5,
    }
    let blocks = match @render.measure_with_options(backend, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    for m in blocks {
      if @util.contains(m.path, needle) {
        return m.block.lines
      }
    }
    -1
  }
  for width in [80.0, 130.0, 160.0] {
    let null_ruby = first_lines(div_ruby, width, @render.Null, "#text")
    let null_plain = first_lines(div_plain, width, @render.Null, "#text")
    let crater_ruby = first_lines(div_ruby, width, @render.Crater, "#text")
    assert_true(
      null_ruby > null_plain,
      msg="#text 段注音应增加 Null 行数：w=" +
        width.to_string() +
        " ruby=" +
        null_ruby.to_string() +
        " plain=" +
        null_plain.to_string(),
    )
    assert_true(
      crater_ruby >= null_ruby,
      msg="Crater #text 不低于 Null：w=" +
        width.to_string() +
        " null=" +
        null_ruby.to_string() +
        " crater=" +
        crater_ruby.to_string(),
    )
  }
  for width in [80.0, 100.0, 130.0, 160.0] {
    let null_g = first_lines(li_ruby, width, @render.Null, "li[")
    let null_p = first_lines(li_plain, width, @render.Null, "li[")
    let crater_g = first_lines(li_ruby, width, @render.Crater, "li[")
    assert_true(
      null_g > null_p,
      msg="li 段注音应增加 Null 行数：w=" +
        width.to_string() +
        " ruby=" +
        null_g.to_string() +
        " plain=" +
        null_p.to_string(),
    )
    assert_true(
      crater_g >= null_g,
      msg="Crater li 不低于 Null：w=" +
        width.to_string() +
        " null=" +
        null_g.to_string() +
        " crater=" +
        crater_g.to_string(),
    )
  }
  // w=200 时注音展开后仍可容纳 1 行，只验证 Crater 不低于 Null。
  let null_200 = first_lines(li_ruby, 200.0, @render.Null, "li[")
  let crater_200 = first_lines(li_ruby, 200.0, @render.Crater, "li[")
  assert_true(
    crater_200 >= null_200,
    msg="Crater li 不低于 Null：w=200 null=" +
      null_200.to_string() +
      " crater=" +
      crater_200.to_string(),
  )
  let cont_r = first_lines(cont_ruby, 80.0, @render.Null, "#cont")
  let cont_p = first_lines(cont_plain, 80.0, @render.Null, "#cont")
  assert_true(
    cont_r > cont_p,
    msg="列表续段注音应增加 Null 行数：ruby=" +
      cont_r.to_string() +
      " plain=" +
      cont_p.to_string(),
  )
}

///|
/// P2：ruby 占位从嵌套内联元素（span/em）冒泡到最外层内联元素之后；
/// 文本段里的 `<br/>` 保留硬换行；空 base 的 ruby 不产生单侧占位；
/// li 主段 marker 不再覆盖块级子，`/#cont` 续段明确沿用 Null。
test "P2 Null/Crater：嵌套内联 ruby、文本段 br 与空 base" {
  let ruby_note = "かんじょかんじょかんじょかんじょ"
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    css: ["p { margin: 0; }"],
  }
  let lines_by_needle = fn(
    html : String,
    width : Double,
    backend : @render.Backend,
    needle : String,
  ) -> Int32 {
    let doc = match @xml.parse_document(html) {
      Ok(d) => d
      Err(_) => panic()
    }
    let req = @render.RenderRequest::{
      doc,
      viewport_width: width,
      line_height: 24.0,
      font_size_px: 16.0,
      avg_char_width_ratio: 0.5,
    }
    let blocks = match @render.measure_with_options(backend, req, opts) {
      Ok(b) => b
      Err(_) => panic()
    }
    for m in blocks {
      if @util.contains(m.path, needle) {
        return m.block.lines
      }
    }
    -1
  }
  let p_span = "<html><body><p>前文<span><ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby></span>後文</p></body></html>"
  let p_em = "<html><body><p>前文<em><ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby></em>後文</p></body></html>"
  let p_deep = "<html><body><p>前文<span><em><ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby></em></span>後文</p></body></html>"
  let div_span = "<html><body><div>前文<span><ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby></span>後文<p>段落</p></div></body></html>"
  for html in [p_span, p_em, p_deep] {
    for width in [130.0, 200.0, 300.0] {
      let null_l = lines_by_needle(html, width, @render.Null, "p[")
      let crater_l = lines_by_needle(html, width, @render.Crater, "p[")
      assert_true(
        crater_l == null_l,
        msg="嵌套内联 ruby 不应多算行：w=" +
          width.to_string() +
          " null=" +
          null_l.to_string() +
          " crater=" +
          crater_l.to_string(),
      )
      if width >= 200.0 {
        assert_true(
          null_l == 1,
          msg="宽视口注音仍应 1 行：w=" +
            width.to_string() +
            " null=" +
            null_l.to_string(),
        )
      }
    }
  }
  for width in [130.0, 200.0, 300.0] {
    let null_l = lines_by_needle(div_span, width, @render.Null, "#text")
    let crater_l = lines_by_needle(div_span, width, @render.Crater, "#text")
    assert_true(
      crater_l == null_l,
      msg="#text 段嵌套内联 ruby 不应多算行：w=" +
        width.to_string() +
        " null=" +
        null_l.to_string() +
        " crater=" +
        crater_l.to_string(),
    )
  }
  let div_br = "<html><body><div>前文<br/>後文<p>段落</p></div></body></html>"
  let p_br = "<html><body><p>前文<br/>後文</p></body></html>"
  for width in [130.0, 200.0, 300.0] {
    let null_div = lines_by_needle(div_br, width, @render.Null, "#text")
    let crater_div = lines_by_needle(div_br, width, @render.Crater, "#text")
    assert_true(
      null_div == 2 && crater_div == 2,
      msg="文本段 br 应保留两行：w=" +
        width.to_string() +
        " null=" +
        null_div.to_string() +
        " crater=" +
        crater_div.to_string(),
    )
    let null_p = lines_by_needle(p_br, width, @render.Null, "p[")
    assert_true(
      null_p == 2,
      msg="元素块 br 基线两行：w=" +
        width.to_string() +
        " null=" +
        null_p.to_string(),
    )
  }
  let div_br_ruby = "<html><body><div>前文<ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby><br/>後文<p>段落</p></div></body></html>"
  let null_br_ruby = lines_by_needle(div_br_ruby, 130.0, @render.Null, "#text")
  let crater_br_ruby = lines_by_needle(
    div_br_ruby,
    130.0,
    @render.Crater,
    "#text",
  )
  assert_true(
    crater_br_ruby == null_br_ruby && null_br_ruby >= 2,
    msg="文本段 br+ruby 对齐且至少两行：null=" +
      null_br_ruby.to_string() +
      " crater=" +
      crater_br_ruby.to_string(),
  )
  let div_empty_base = "<html><body><div>前文<ruby><rt>" +
    ruby_note +
    "</rt></ruby>後文<p>段落</p></div></body></html>"
  for width in [130.0, 200.0] {
    let null_l = lines_by_needle(div_empty_base, width, @render.Null, "#text")
    let crater_l = lines_by_needle(
      div_empty_base,
      width,
      @render.Crater,
      "#text",
    )
    assert_true(
      null_l == 1 && crater_l == 1,
      msg="空 base ruby 不产生单侧占位：w=" +
        width.to_string() +
        " null=" +
        null_l.to_string() +
        " crater=" +
        crater_l.to_string(),
    )
  }
  let li_empty_base = "<html><body><ul><li>前文<ruby><rt>" +
    ruby_note +
    "</rt></ruby>後文</li></ul></body></html>"
  for width in [130.0, 160.0, 200.0] {
    let null_l = lines_by_needle(li_empty_base, width, @render.Null, "li[")
    let crater_l = lines_by_needle(li_empty_base, width, @render.Crater, "li[")
    assert_true(
      null_l == 1 && crater_l == 1,
      msg="li 空 base ruby 不应多算：w=" +
        width.to_string() +
        " null=" +
        null_l.to_string() +
        " crater=" +
        crater_l.to_string(),
    )
  }
  let li_ruby_cont = "<html><body><ul><li>前文<ruby>漢字漢字<rt>" +
    ruby_note +
    "</rt></ruby>後文<p>块级子</p></li></ul></body></html>"
  let li_plain_cont = "<html><body><ul><li>前文漢字漢字後文<p>块级子</p></li></ul></body></html>"
  for width in [80.0, 130.0, 160.0, 200.0] {
    let null_main = lines_by_needle(li_ruby_cont, width, @render.Null, "li[")
    let crater_main = lines_by_needle(
      li_ruby_cont,
      width,
      @render.Crater,
      "li[",
    )
    assert_true(
      crater_main <= null_main + 1,
      msg="li 主段不应覆盖块级子：w=" +
        width.to_string() +
        " null=" +
        null_main.to_string() +
        " crater=" +
        crater_main.to_string(),
    )
    let null_cont = lines_by_needle(li_ruby_cont, width, @render.Null, "#cont")
    let crater_cont = lines_by_needle(
      li_ruby_cont,
      width,
      @render.Crater,
      "#cont",
    )
    assert_true(
      null_cont > 0 && crater_cont == null_cont,
      msg="#cont 续段沿用 Null：w=" +
        width.to_string() +
        " null=" +
        null_cont.to_string() +
        " crater=" +
        crater_cont.to_string(),
    )
  }
  for width in [130.0, 160.0, 200.0] {
    let null_main = lines_by_needle(li_plain_cont, width, @render.Null, "li[")
    let crater_main = lines_by_needle(
      li_plain_cont,
      width,
      @render.Crater,
      "li[",
    )
    assert_true(
      crater_main <= null_main + 1,
      msg="无注音 li 主段也不应覆盖块级子：w=" +
        width.to_string() +
        " null=" +
        null_main.to_string() +
        " crater=" +
        crater_main.to_string(),
    )
  }
}
