/// Crater 0.19.3 单文件适配器。
///
/// 版本钉死在 `moon.mod`：`mizchi/crater-dom@0.19.3`、
/// `mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`。
/// 本文件是整棵源码树里唯一调用 `@crater_renderer` / `@crater_core` 的地方。
///
/// 接入方式（整章一次布局，分页层零改动）：
/// 1. Null 遍历给出同一套块序列与结构路径（规则断页路径一致）；
/// 2. 把整章 DOM 序列化为完整 HTML（保留祖先/兄弟结构与真实标签、内联标记），
///    给每个待测块写唯一合成 id（`__mr_N`），原 `id` 挪到 `data-mr-id`；
///    后代锚点 id 保持不变；
/// 3. crater 一次性解析 + CSS 级联 + 布局（外部 CSS 走
///    `render_to_node_and_layout_with_external_css`），同时拿到 Node 树上的
///    计算样式（真实 line-height）与 Layout 树上的几何；
/// 4. 文本块按「实际行高」把含上下 margin 的块高折算为整数行盒；
///    原子块采用 border-box + margin 高度（margin 计入块高，已写入契约文档）；
/// 5. 标题/列表/表格使用真实元素与内联标记，不再用硬编码缩放的合成 div。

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
  match tag {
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
fn layout_drop_tag(tag : String) -> Bool {
  match tag {
    "script"
    | "style"
    | "head"
    | "title"
    | "meta"
    | "link"
    | "template"
    | "noscript"
    | "iframe"
    | "object"
    | "embed"
    | "applet"
    | "audio"
    | "video"
    | "canvas"
    | "base"
    | "param"
    | "source"
    | "track" => true
    _ => false
  }
}

///|
fn layout_attr_name(raw : String) -> String? {
  let low = @util.ascii_lower(raw)
  if @util.starts_with(low, "xmlns") || @util.starts_with(low, "on") {
    return None
  }
  if low == "xml:lang" || low == "lang" {
    return Some("lang")
  }
  if low == "epub:type" {
    return Some("data-epub-type")
  }
  if low == "xlink:href" {
    return Some("href")
  }
  if @util.contains(low, ":") {
    return None
  }
  Some(raw)
}

///|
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
fn choose_marker_prefix(elements : Array[(String, @xml.Element)]) -> String {
  let mut prefix = "__mr_"
  while true {
    let mut clash = false
    for kv in elements {
      for a in kv.1.attrs {
        if @util.ascii_lower(@xml.local_name(a.0)) == "id" &&
          @util.starts_with(a.1, prefix) {
          clash = true
        }
      }
    }
    if !clash {
      return prefix
    }
    prefix = prefix + "_"
  }
  prefix
}

///|
priv struct CraterDom {
  elem_markers : Map[String, String]
  text_queues : Map[String, Array[String]]
  text_pos : Map[String, Int32]
}

///|
fn last_slash(s : String) -> Int32 {
  let cs = @util.to_chars(s)
  let mut i = cs.length() - 1
  while i >= 0 {
    if cs[i] == '/' {
      return i
    }
    i = i - 1
  }
  -1
}

///|
fn write_layout_attrs(
  el : @xml.Element,
  marker : String?,
  out : StringBuilder,
) -> Unit {
  match marker {
    Some(m) => {
      out.write_string(" id=\"")
      out.write_string(m)
      out.write_string("\"")
      match @xml.attr_ci(el, "id") {
        Some(orig) =>
          if orig.length() > 0 {
            out.write_string(" data-mr-id=\"")
            out.write_string(html_escape_attr(orig))
            out.write_string("\"")
          }
        None => ()
      }
    }
    None =>
      match @xml.attr_ci(el, "id") {
        Some(orig) =>
          if orig.length() > 0 {
            out.write_string(" id=\"")
            out.write_string(html_escape_attr(orig))
            out.write_string("\"")
          }
        None => ()
      }
  }
  for kv in el.attrs {
    let low = @util.ascii_lower(kv.0)
    if low == "id" {
      continue
    }
    match layout_attr_name(kv.0) {
      Some(name) => {
        out.write_string(" ")
        out.write_string(name)
        out.write_string("=\"")
        out.write_string(html_escape_attr(kv.1))
        out.write_string("\"")
      }
      None => ()
    }
  }
}

///|
fn serialize_crater_dom(
  el : @xml.Element,
  path : String,
  dom : CraterDom,
  out : StringBuilder,
) -> Unit {
  let tag_out = @xml.local_name(el.tag)
  let tag = @util.ascii_lower(tag_out)
  if layout_drop_tag(tag) {
    return
  }
  out.write_string("<")
  out.write_string(tag_out)
  write_layout_attrs(el, dom.elem_markers.get(path), out)
  out.write_string(">")
  if crater_void_tag(tag) {
    return
  }
  let mut child_idx = 0
  for c in el.children {
    match c {
      @xml.EText(t) =>
        if @util.trim(t).length() > 0 {
          match dom.text_queues.get(path) {
            Some(q) => {
              let pos = match dom.text_pos.get(path) {
                Some(p) => p
                None => 0
              }
              if pos < q.length() {
                let marker = q[pos]
                dom.text_pos.set(path, pos + 1)
                out.write_string("<span id=\"")
                out.write_string(marker)
                out.write_string("\" class=\"mr-text\">")
                out.write_string(html_escape_text(t))
                out.write_string("</span>")
              } else {
                out.write_string(html_escape_text(t))
              }
            }
            None => out.write_string(html_escape_text(t))
          }
        } else {
          out.write_string(html_escape_text(t))
        }
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let cp = @xml.child_path(path, child.tag, child_idx)
        child_idx = child_idx + 1
        serialize_crater_dom(child, cp, dom, out)
      }
    }
  }
  out.write_string("</")
  out.write_string(tag_out)
  out.write_string(">")
}

///|
fn css_ident_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '-'
}

///|
/// 被标记块的原 `id` 从 `id=` 移到 `data-mr-id=`；CSS 中对应 `#id` 选择器
/// 同步改写成 `[data-mr-id="id"]`，避免作者样式因 marker 去冲突而失效。
fn rewrite_css_ids(css : String, pairs : Array[(String, String)]) -> String {
  if pairs.length() == 0 {
    return css
  }
  let cs = @util.to_chars(css)
  let n = cs.length()
  let out = StringBuilder()
  let mut i = 0
  while i < n {
    if cs[i] == '#' {
      let mut j = i + 1
      while j < n && css_ident_char(cs[j]) {
        j = j + 1
      }
      if j > i + 1 {
        let id = @util.from_chars(@util.slice_chars(cs, i + 1, j))
        let mut found = false
        for kv in pairs {
          if kv.0 == id {
            found = true
          }
        }
        if found {
          out.write_string("[data-mr-id=\"")
          out.write_string(id)
          out.write_string("\"]")
          i = j
          continue
        }
      }
    }
    out.write_char(cs[i])
    i = i + 1
  }
  out.to_string()
}

///|
priv struct CraterBoxInfo {
  height : Double
  margin_top : Double
  margin_bottom : Double
  padding_top : Double
  padding_bottom : Double
  border_top : Double
  border_bottom : Double
}

///|
fn finite(v : Double) -> Double {
  if v == v && v > -1000000000.0 && v < 1000000000.0 {
    v
  } else {
    0.0
  }
}

///|
fn collect_node_line_heights(
  node : @crater_node.Node,
  out : Map[String, Double],
) -> Unit {
  match layout_marker(node.id) {
    Some(m) => out.set(m, finite(node.style.line_height))
    None => ()
  }
  for c in node.children {
    collect_node_line_heights(c, out)
  }
}

///|
fn collect_layout_boxes(
  node : @crater_core.Layout,
  out : Map[String, CraterBoxInfo],
) -> Unit {
  match layout_marker(node.id) {
    Some(m) =>
      out.set(m, CraterBoxInfo::{
        height: finite(node.height),
        margin_top: finite(node.margin.top),
        margin_bottom: finite(node.margin.bottom),
        padding_top: finite(node.padding.top),
        padding_bottom: finite(node.padding.bottom),
        border_top: finite(node.border.top),
        border_bottom: finite(node.border.bottom),
      })
    None => ()
  }
  for c in node.children {
    collect_layout_boxes(c, out)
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
fn lines_from_total_height(total : Double, line_height : Double) -> Int32 {
  if total <= 0.0 || line_height <= 0.0 {
    return 0
  }
  let ratio = total / line_height
  let floor = ratio.to_int()
  let mut lines = if ratio - floor.to_double() >= 0.5 {
    floor + 1
  } else {
    floor
  }
  if lines < 1 {
    lines = 1
  }
  lines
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
  let elements : Array[(String, @xml.Element)] = []
  @xml.walk_paths(req.doc, "", elements)
  let prefix = choose_marker_prefix(elements)
  let elem_markers : Map[String, String] = Map([])
  let text_queues : Map[String, Array[String]] = Map([])
  let marker_by_block : Map[Int32, String] = Map([])
  let orig_ids : Array[(String, String)] = []
  let mut counter = 0
  let mut bi = 0
  while bi < base.length() {
    let path = base[bi].block.id
    if @util.ends_with(path, "#text") {
      let slash = last_slash(path)
      let parent = if slash > 0 {
        @util.slice_string(path, 0, slash)
      } else {
        ""
      }
      let m = prefix + counter.to_string()
      counter = counter + 1
      match text_queues.get(parent) {
        Some(q) => q.push(m)
        None => text_queues.set(parent, [m])
      }
      marker_by_block.set(bi, m)
    } else if @util.contains(path, "/#cont") {
      ()
    } else {
      let m = prefix + counter.to_string()
      counter = counter + 1
      elem_markers.set(path, m)
      marker_by_block.set(bi, m)
      match find_element(elements, path) {
        Some(el) =>
          match @xml.attr_ci(el, "id") {
            Some(orig) => if orig.length() > 0 { orig_ids.push((orig, m)) }
            None => ()
          }
        None => ()
      }
    }
    bi = bi + 1
  }
  // 2) 整章 DOM 一次序列化
  let dom = CraterDom::{ elem_markers, text_queues, text_pos: Map([]), }
  let parts = StringBuilder()
  parts.write_string(
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head>",
  )
  match @xml.find_descendant(req.doc, "body") {
    Some(body) => {
      let body_path = @xml.path_of_first(req.doc, "body")
      serialize_crater_dom(body, body_path, dom, parts)
    }
    None => serialize_crater_dom(req.doc, "", dom, parts)
  }
  parts.write_string("</html>")
  // 3) 基础排版参数 + 书内 CSS（标记改写的 #id 同步转换）
  let base_css = "html,body{margin:0;padding:0;} body{width:" +
    req.viewport_width.to_string() +
    "px;font-size:" +
    req.font_size_px.to_string() +
    "px;line-height:" +
    req.line_height.to_string() +
    "px;}"
  let css : Array[String] = [base_css]
  for s in opts.css {
    css.push(rewrite_css_ids(s, orig_ids))
  }
  let ctx = @crater_renderer.RenderContext::{
    ..@crater_renderer.RenderContext::default(),
    viewport_width: req.viewport_width,
    viewport_height: 100000.0,
    root_font_size: req.font_size_px,
  }
  let (node_root, layout) = @crater_renderer.render_to_node_and_layout_with_external_css(
    parts.to_string(),
    ctx,
    css,
  )
  let line_heights : Map[String, Double] = Map([])
  collect_node_line_heights(node_root, line_heights)
  let boxes : Map[String, CraterBoxInfo] = Map([])
  collect_layout_boxes(layout, boxes)
  // 4) 回填高度 / 行盒数（使用布局树计算出的实际 line-height）
  let out : Array[MeasuredBlock] = []
  let mut j = 0
  while j < base.length() {
    let m = base[j]
    let b = m.block
    let adjusted = match marker_by_block.get(j) {
      None => b
      Some(marker) =>
        match boxes.get(marker) {
          None => b
          Some(box) => {
            let content_h = box.height -
              box.padding_top -
              box.padding_bottom -
              box.border_top -
              box.border_bottom
            let margin_sum = box.margin_top + box.margin_bottom
            match b.kind {
              @paginate.BKText | @paginate.BKList =>
                if b.splittable {
                  let lh = match line_heights.get(marker) {
                    Some(v) => if v > 0.0 { v } else { req.line_height }
                    None => req.line_height
                  }
                  let total = content_h + margin_sum
                  let lines = lines_from_total_height(total, lh)
                  if lines > 0 {
                    resize_splittable(b, lines, lh)
                  } else {
                    b
                  }
                } else {
                  let h = box.height + margin_sum
                  if h > 0.0 {
                    resize_atomic(b, h)
                  } else {
                    b
                  }
                }
              _ => {
                let h = box.height + margin_sum
                if h > 0.0 {
                  resize_atomic(b, h)
                } else {
                  b
                }
              }
            }
          }
        }
    }
    out.push(MeasuredBlock::{ path: m.path, block: adjusted, })
    j = j + 1
  }
  Ok(out)
}
