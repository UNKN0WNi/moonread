/// ruby 元素度量辅助（与 CJK 规则配合）：
///
/// `<ruby>漢<rt>かん</rt></ruby>` 的可见排版宽度由 base 与注音中较宽者决定，
/// 而不是简单把 base + annotation 串成一个字符串。文本内容仍由既有 `text_of`
/// 保留注音（可见文本不变式依赖它），这里的辅助函数供宿主/度量后端计算宽度。

///|
/// 只取 base 文本（忽略 rt/rp 子树）。
fn render_base_text(el : @xml.Element) -> String {
  let mut out = ""
  for c in el.children {
    match c {
      @xml.EText(t) => out = out + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if tag != "rt" && tag != "rp" {
          out = out + render_base_text(child)
        }
      }
    }
  }
  out
}

///|
/// 拆分 ruby 元素为（base 文本, 注音文本）。
pub fn ruby_parts(el : @xml.Element) -> (String, String) {
  let mut base = ""
  let mut rt = ""
  for c in el.children {
    match c {
      @xml.EText(t) => base = base + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if tag == "rt" || tag == "rp" {
          if tag == "rt" {
            rt = rt + @util.trim(@xml.text_content(child))
          }
        } else {
          base = base + render_base_text(child)
        }
      }
    }
  }
  (@util.trim(base), @util.trim(rt))
}

///|
/// 计算 ruby 元素的一行排版宽度（base 与注音按 `ruby_scale` 缩放后取较大者）。
pub fn ruby_advance(
  el : @xml.Element,
  metrics : GlyphMetrics,
  ruby_scale : Double,
) -> Double {
  let (base, annotation) = ruby_parts(el)
  @cjk.ruby_width(
    base,
    annotation,
    fn(c) { advance_of_char(metrics, c) },
    ruby_scale,
  )
}

///|
/// ruby 元素在给定行宽下的行盒数（超过一行宽时按整行数向上取整）。
pub fn ruby_lines(
  el : @xml.Element,
  viewport_width : Double,
  metrics : GlyphMetrics,
  ruby_scale : Double,
) -> Int32 {
  if viewport_width <= 0.0 {
    return 1
  }
  let w = ruby_advance(el, metrics, ruby_scale)
  if w <= 0.0 || w <= viewport_width {
    return 1
  }
  let ratio = w / viewport_width
  let floor = ratio.to_int()
  if ratio - floor.to_double() > 0.000000001 {
    floor + 1
  } else {
    floor
  }
}
