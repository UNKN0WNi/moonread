/// Crater 0.19.3 单文件适配器。
///
/// 版本钉死在 `moon.mod`：`mizchi/crater-dom@0.19.3`、
/// `mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`。
/// 本文件是整棵源码树里唯一调用 `@crater_renderer` / `@crater_core` 的地方，
/// 升级 crater 只改这里。
///
/// 接入方式（分页层零改动）：
/// 1. 先用 Null 遍历得到同一套块序列与结构路径（规则断页路径一致）；
/// 2. 把每个块变成带唯一 id 的 HTML 片段，拼成一份文档交给 crater 做
///    HTML5 解析 + CSS 级联 + 真实布局（外部 CSS 走 with_external_css）；
/// 3. 从 crater 布局树按 id 取每个块的盒高度；
/// 4. 文本块高度 → 行盒数（四舍五入 height / line_height），保持
///    `height == lines * line_height` 的分页一致性；
/// 5. 原子块（图/表格/标题）直接采用 crater 高度（0 时回退原估计）。

///|
fn html_escape_text(s : String) -> String {
  let out = StringBuilder()
  for c in @util.to_chars(s) {
    match c {
      '&' => out.write_string("&amp;")
      '<' => out.write_string("&lt;")
      '>' => out.write_string("&gt;")
      _ => out.write_char(c)
    }
  }
  out.to_string()
}

///|
fn html_escape_attr(s : String) -> String {
  let out = StringBuilder()
  for c in @util.to_chars(s) {
    match c {
      '&' => out.write_string("&amp;")
      '<' => out.write_string("&lt;")
      '>' => out.write_string("&gt;")
      '"' => out.write_string("&quot;")
      _ => out.write_char(c)
    }
  }
  out.to_string()
}

///|
fn crater_void_tag(tag : String) -> Bool {
  match @util.ascii_lower(@xml.local_name(tag)) {
    "img"
    | "br"
    | "hr"
    | "meta"
    | "link"
    | "input"
    | "area"
    | "base"
    | "col"
    | "embed"
    | "param"
    | "source"
    | "track"
    | "wbr" => true
    _ => false
  }
}

///|
fn crater_serialize_element(el : @xml.Element, marker : String) -> String {
  let tag = @xml.local_name(el.tag)
  let out = StringBuilder()
  out.write_string("<")
  out.write_string(tag)
  if marker.length() > 0 {
    out.write_string(" id=\"")
    out.write_string(marker)
    out.write_string("\"")
  }
  for kv in el.attrs {
    if @util.ascii_lower(@xml.local_name(kv.0)) == "id" {
      continue
    }
    out.write_string(" ")
    out.write_string(@xml.local_name(kv.0))
    out.write_string("=\"")
    out.write_string(html_escape_attr(kv.1))
    out.write_string("\"")
  }
  out.write_string(">")
  if crater_void_tag(tag) {
    return out.to_string()
  }
  for c in el.children {
    match c {
      @xml.EText(t) => out.write_string(html_escape_text(t))
      @xml.EPi(_, _) => ()
      @xml.EElement(child) =>
        out.write_string(crater_serialize_element(child, ""))
    }
  }
  out.write_string("</")
  out.write_string(tag)
  out.write_string(">")
  out.to_string()
}

///|
fn text_as_html(text : String) -> String {
  let out = StringBuilder()
  for c in @util.to_chars(text) {
    match c {
      '\n' => out.write_string("<br>")
      '&' => out.write_string("&amp;")
      '<' => out.write_string("&lt;")
      '>' => out.write_string("&gt;")
      _ => out.write_char(c)
    }
  }
  out.to_string()
}

///|
fn block_marker(i : Int32) -> String {
  "mr-" + i.to_string()
}

///|
/// Layout id 形如 `p#mr-12` / `h1#title`；取 `#` 后的标记。
fn layout_marker(id : String) -> String? {
  match @util.index_of(id, "#") {
    None => None
    Some(pos) => {
      let cs = @util.to_chars(id)
      if pos + 1 < cs.length() {
        Some(@util.from_chars(@util.slice_chars(cs, pos + 1, cs.length())))
      } else {
        None
      }
    }
  }
}

///|
fn find_marker(markers : Array[(String, Int32)], key : String) -> Int32? {
  for kv in markers {
    if kv.0 == key {
      return Some(kv.1)
    }
  }
  None
}

///|
fn collect_crater_heights(
  node : @crater_core.Layout,
  markers : Array[(String, Int32)],
  heights : Array[Double],
) -> Unit {
  match layout_marker(node.id) {
    Some(key) =>
      match find_marker(markers, key) {
        Some(idx) =>
          if idx >= 0 && idx < heights.length() {
            heights[idx] = node.height
          }
        None => ()
      }
    None => ()
  }
  for c in node.children {
    collect_crater_heights(c, markers, heights)
  }
}

///|
fn find_element(
  elements : Array[(String, @xml.Element)],
  path : String,
) -> @xml.Element? {
  for kv in elements {
    if kv.0 == path {
      return Some(kv.1)
    }
  }
  None
}

///|
fn html_for_block(
  b : @paginate.Block,
  marker : String,
  req : RenderRequest,
  elements : Array[(String, @xml.Element)],
) -> String {
  match b.kind {
    @paginate.BKText =>
      if @util.ends_with(b.id, "#text") || @util.contains(b.id, "/#cont") {
        "<p id=\"" +
        marker +
        "\" class=\"mr-block\">" +
        text_as_html(b.text) +
        "</p>"
      } else {
        match find_element(elements, b.id) {
          Some(el) => {
            let t = @util.ascii_lower(@xml.local_name(el.tag))
            if t == "p" || t == "div" || t == "li" || t == "blockquote" {
              crater_serialize_element(el, marker)
            } else {
              "<p id=\"" +
              marker +
              "\" class=\"mr-block\">" +
              text_as_html(b.text) +
              "</p>"
            }
          }
          None =>
            "<p id=\"" +
            marker +
            "\" class=\"mr-block\">" +
            text_as_html(b.text) +
            "</p>"
        }
      }
    @paginate.BKList =>
      match find_element(elements, b.id) {
        Some(el) =>
          if @util.ascii_lower(@xml.local_name(el.tag)) == "li" {
            crater_serialize_element(el, marker)
          } else {
            "<p id=\"" +
            marker +
            "\" class=\"mr-block\">" +
            text_as_html(b.text) +
            "</p>"
          }
        None =>
          "<p id=\"" +
          marker +
          "\" class=\"mr-block\">" +
          text_as_html(b.text) +
          "</p>"
      }
    @paginate.BKHeading => {
      let tag = match find_element(elements, b.id) {
        Some(el) => @util.ascii_lower(@xml.local_name(el.tag))
        None => "h2"
      }
      let scale = if tag == "h1" {
        1.8
      } else if tag == "h2" {
        1.5
      } else if tag == "h3" {
        1.25
      } else {
        1.0
      }
      "<div id=\"" +
      marker +
      "\" class=\"mr-block mr-heading\" style=\"font-size:" +
      (req.font_size_px * scale).to_string() +
      "px;line-height:" +
      (req.line_height * scale).to_string() +
      "px;margin:0;padding:0\">" +
      text_as_html(b.text) +
      "</div>"
    }
    _ =>
      match find_element(elements, b.id) {
        Some(el) => crater_serialize_element(el, marker)
        None => "<div id=\"" + marker + "\" class=\"mr-block\"></div>"
      }
  }
}

///|
fn resize_splittable(
  b : @paginate.Block,
  lines : Int32,
  line_height : Double,
) -> @paginate.Block {
  @paginate.Block::{
    id: b.id,
    text: b.text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height: lines.to_double() * line_height,
    line_height,
    lines,
    splittable: b.splittable,
    break_before: b.break_before,
    break_after: b.break_after,
    chapter_start: b.chapter_start,
    keep_with_next: b.keep_with_next,
  }
}

///|
fn resize_atomic(b : @paginate.Block, height : Double) -> @paginate.Block {
  @paginate.Block::{
    id: b.id,
    text: b.text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height,
    line_height: b.line_height,
    lines: b.lines,
    splittable: b.splittable,
    break_before: b.break_before,
    break_after: b.break_after,
    chapter_start: b.chapter_start,
    keep_with_next: b.keep_with_next,
  }
}

///|
/// Crater 真实度量入口（只被 `measure_with_options` 的 `Crater` 分支调用）。
pub fn crater_measure(
  req : RenderRequest,
  opts : RenderOptions,
) -> Result[Array[MeasuredBlock], String] {
  // 1) 同一套块序列 / 结构路径（规则断页与锚点身份保持一致）
  let base = match measure_null_with(req, opts) {
    Ok(b) => b
    Err(e) => return Err(e)
  }
  if base.length() == 0 {
    return Ok(base)
  }
  // 2) 拼出带唯一 id 的单文档 HTML
  let elements : Array[(String, @xml.Element)] = []
  @xml.walk_paths(req.doc, "", elements)
  let parts = StringBuilder()
  parts.write_string(
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>",
  )
  let markers : Array[(String, Int32)] = []
  let used_ids : Array[String] = []
  let mut i = 0
  while i < base.length() {
    let mut marker = block_marker(i)
    // 块对应元素带 @id 时保留它（CSS #id 选择器与锚点身份都依赖它）
    match find_element(elements, base[i].block.id) {
      Some(el) =>
        match @xml.attr_ci(el, "id") {
          Some(orig) =>
            if orig.length() > 0 {
              let mut dup = false
              for u in used_ids {
                if u == orig {
                  dup = true
                }
              }
              if !dup {
                marker = orig
                used_ids.push(orig)
              }
            }
          None => ()
        }
      None => ()
    }
    markers.push((marker, i))
    parts.write_string(html_for_block(base[i].block, marker, req, elements))
    i = i + 1
  }
  parts.write_string("</body></html>")
  // 3) crater 布局（外部 CSS 走 with_external_css）
  let base_css = "html,body{margin:0;padding:0;width:" +
    req.viewport_width.to_string() +
    "px;font-size:" +
    req.font_size_px.to_string() +
    "px;line-height:" +
    req.line_height.to_string() +
    "px;}" +
    ".mr-block{margin:0;padding:0;} .mr-heading{margin:0;padding:0;}"
  let css : Array[String] = [base_css]
  for s in opts.css {
    css.push(s)
  }
  let ctx = @crater_renderer.RenderContext::{
    ..@crater_renderer.RenderContext::default(),
    viewport_width: req.viewport_width,
    viewport_height: 100000.0,
    root_font_size: req.font_size_px,
  }
  let layout = @crater_renderer.render_with_external_css(
    parts.to_string(),
    ctx,
    css,
  )
  let heights : Array[Double] = Array::make(base.length(), -1.0)
  collect_crater_heights(layout, markers, heights)
  // 4) 回填高度 / 行盒数
  let out : Array[MeasuredBlock] = []
  let mut j = 0
  while j < base.length() {
    let m = base[j]
    let b = m.block
    let h = heights[j]
    let adjusted = match b.kind {
      @paginate.BKText | @paginate.BKList =>
        if b.splittable && h > 0.0 {
          let ratio = h / req.line_height
          let floor = ratio.to_int()
          let mut lines = if ratio - floor.to_double() >= 0.5 {
            floor + 1
          } else {
            floor
          }
          if lines < 1 {
            lines = 1
          }
          resize_splittable(b, lines, req.line_height)
        } else {
          b
        }
      _ => if h > 0.0 { resize_atomic(b, h) } else { b }
    }
    out.push(MeasuredBlock::{ path: m.path, block: adjusted, })
    j = j + 1
  }
  Ok(out)
}
