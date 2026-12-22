///|
test "P1 CSS：rewrite_css_ids 只改选择器并跳过注释/字符串/url/颜色" {
  let pairs = [("d41d8c", "__mr_0"), ("x", "__mr_1")]
  let css = "/* #d41d8c */ p { color: #d41d8c; background: url(#d41d8c); content: \"#d41d8c\"; } #d41d8c, #x { font-size: 20px; } @media screen { #x { line-height: 30px; } }"
  let want = "/* #d41d8c */ p { color: #d41d8c; background: url(#d41d8c); content: \"#d41d8c\"; } #__mr_0, #__mr_1 { font-size: 20px; } @media screen { #__mr_1 { line-height: 30px; } }"
  let got = rewrite_css_ids(css, pairs)
  assert_true(got == want, msg="got: " + got)
}

///|
/// P2 CSS：CSS 转义 id 选择器与 `[id="x"]` 属性选择器也同步改写。
test "P2 CSS：rewrite_css_ids 处理转义 id 与属性选择器" {
  let pairs = [("123", "__mr_0"), ("x", "__mr_1")]
  let css = "#\\31 23 { color: red; } [id=\"x\"] { font-size: 20px; } [id='x'] { line-height: 30px; } [id] { color: blue; } [class=\"x\"] { color: green; } #\\78  { color: pink; }"
  let want = "#__mr_0 { color: red; } [id=\"__mr_1\"] { font-size: 20px; } [id=\"__mr_1\"] { line-height: 30px; } [id] { color: blue; } [class=\"x\"] { color: green; } #__mr_1 { color: pink; }"
  let got = rewrite_css_ids(css, pairs)
  assert_true(got == want, msg="got: " + got)
}

///|
/// P2 Crater：ruby 序列化保留 base、隐藏 rt/rp 语义并在 base 后插入宽度占位。
test "P2 Crater：ruby 序列化插入宽度占位" {
  let doc = match
    @xml.parse_document(
      "<html><body><p><ruby>漢字<rt>かんじょかんじょかんじょ</rt></ruby></p></body></html>",
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let body = match @xml.find_descendant(doc, "body") {
    Some(b) => b
    None => panic()
  }
  let body_path = @xml.path_of_first(doc, "body")
  let dom = CraterDom::{
    elem_markers: Map([]),
    text_queues: Map([]),
    text_pos: Map([]),
    metrics: default_glyph_metrics(16.0, 0.5),
    ruby_scale: 0.5,
  }
  let out = StringBuilder()
  serialize_crater_dom(body, body_path, dom, out)
  let html = out.to_string()
  assert_true(
    html.contains("<span>漢字</span>"),
    msg="ruby 降级为内联 span：" + html,
  )
  assert_true(
    !html.contains("<rt") && !html.contains("<rp"),
    msg="注音 rt/rp 不应进入 Crater 合成文档：" + html,
  )
  assert_true(
    html.contains("</span><span class=\"mr-ruby-pad\"") &&
    html.contains("width:64px") &&
    html.contains("vertical-align:top"),
    msg="占位应作为 ruby span 之后的兄弟节点（注音 12 字 8px=96，base 32，额外 64）：" +
      html,
  )
}

///|
/// P3 CSS：属性选择器保留大小写 flag，引号内空白不参与 trim。
test "P3 CSS：属性选择器保留 flag 且不 trim 引号值" {
  let pairs = [("x", "__mr_1")]
  let css = "[id=\"x\" i] { color: red; } [id=x i] { color: blue; } [id=\" x\"] { color: green; }"
  let want = "[id=\"__mr_1\" i] { color: red; } [id=\"__mr_1\" i] { color: blue; } [id=\" x\"] { color: green; }"
  let got = rewrite_css_ids(css, pairs)
  assert_true(got == want, msg="got: " + got)
}
