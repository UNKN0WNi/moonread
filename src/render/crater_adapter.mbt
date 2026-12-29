/// Crater 0.19.3 单文件适配器。
///
/// 版本钉死在 `moon.mod`：`mizchi/crater-dom@0.19.3`、
/// `mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`。
/// 本文件是整棵源码树里唯一调用 `@crater_renderer` / `@crater_core` 的地方。
///
/// 接入方式（整章一次布局，分页层零改动）：
/// 1. Null 遍历给出同一套块序列与结构路径（规则断页路径一致）；
/// 2. 把整章 DOM 序列化为完整 HTML（保留祖先/兄弟结构与真实标签、内联标记），
///    给每个待测块写唯一合成 id（`__mr_N`，即真实 id；原 `id` 的 CSS 选择器
///    改写成 `#__mr_N`，特异性不变）；后代锚点 id 保持不变；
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
    | "track"
    // ruby 注音（rt/rp）不进入合成文档：Null 正文不含注音，Crater 侧用
    // inline-block 宽度占位补足注音超出 base 的宽度；同时规避 crater 对
    // 行内盒内 display:none 子元素导致段落行高塌缩的问题。
    | "rt"
    | "rp" => true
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
  metrics : GlyphMetrics
  ruby_scale : Double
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
fn emit_ruby_pad(out : StringBuilder, extra : Double) -> Unit {
  if extra > 0.000001 {
    out.write_string(
      "<span class=\"mr-ruby-pad\" style=\"display:inline-block;height:0;width:",
    )
    out.write_string(extra.to_string())
    out.write_string("px\"></span>")
  }
}

///|
fn emit_ruby_pads(out : StringBuilder, pads : Array[Double]) -> Unit {
  for p in pads {
    emit_ruby_pad(out, p)
  }
}

///|
/// 块边界（内联元素里的 ruby 占位需冒泡到最外层内联元素之后再输出）。
fn is_pad_block_tag(tag : String) -> Bool {
  is_block_tag(tag) ||
  tag == "body" ||
  tag == "html" ||
  tag == "td" ||
  tag == "th" ||
  tag == "tr" ||
  tag == "tbody" ||
  tag == "thead" ||
  tag == "tfoot"
}

///|
/// 输出一个文本段 `[start, end)` 内的子节点，返回更新后的元素子节点序号。
/// 文本段按 `collect_leaf_blocks` 的同一谓词切分：空白的直接文本节点与不带
/// `id` 的行内元素都属于同一段，不在此切断 marker。
///
/// `pad_sink` 为 `Some` 时，内联后代里的 ruby 占位宽度收集到该数组，
/// 由外层最内/最外内联边界统一输出；为 `None` 且 `emit_after_each` 时，
/// 每个直接行内子元素各自冒泡并在其后作为兄弟占位输出。
fn write_crater_run(
  children : Array[@xml.Node],
  start : Int32,
  end : Int32,
  path : String,
  dom : CraterDom,
  out : StringBuilder,
  child_idx : Int32,
  pad_sink : Array[Double]?,
  emit_after_each : Bool,
) -> Unit {
  let mut idx = child_idx
  let mut k = start
  while k < end {
    match children[k] {
      @xml.EPi(_, _) => ()
      @xml.EText(t) => out.write_string(html_escape_text(t))
      @xml.EElement(child) => {
        let cp = @xml.child_path(path, child.tag, idx)
        idx = idx + 1
        if !is_hidden_element(child) {
          match pad_sink {
            Some(sink) => serialize_crater_dom(child, cp, dom, out, Some(sink))
            None =>
              if emit_after_each {
                let pads : Array[Double] = []
                serialize_crater_dom(child, cp, dom, out, Some(pads))
                emit_ruby_pads(out, pads)
              } else {
                serialize_crater_dom(child, cp, dom, out, None)
              }
          }
        }
      }
    }
    k = k + 1
  }
}

///|
/// 从当前 marker 队列取下一个 `#text` marker（按 `collect_leaf_blocks` 的
/// 非空文本段计数）。
fn take_text_marker(queue : Array[String]?, qpos : Int32) -> (String?, Int32) {
  match queue {
    Some(q) =>
      if qpos < q.length() {
        (Some(q[qpos]), qpos + 1)
      } else {
        (None, qpos)
      }
    None => (None, qpos)
  }
}

///|
/// 与 `collect_leaf_blocks` 共用 `partition_child_segments` 的同一份切分：
/// 每个非空文本段消费一个 `#text[N]` marker，并把**整段**（文本节点与
/// 不带 id 的行内元素）包进同一个 marker span。
fn write_crater_children(
  el : @xml.Element,
  path : String,
  dom : CraterDom,
  out : StringBuilder,
  pad_sink : Array[Double]?,
) -> Unit {
  let children = el.children
  let queue = dom.text_queues.get(path)
  let mut qpos = match dom.text_pos.get(path) {
    Some(p) => p
    None => 0
  }
  for seg in partition_child_segments(el) {
    match seg {
      ChildSegment::TextRun(start, end, elem_idx, pending) => {
        let (marker, next_pos) = if @util.trim(pending).length() > 0 {
          take_text_marker(queue, qpos)
        } else {
          (None, qpos)
        }
        qpos = next_pos
        match marker {
          Some(m) => {
            out.write_string("<span id=\"")
            out.write_string(m)
            out.write_string("\" class=\"mr-text\">")
            match pad_sink {
              Some(sink) => {
                write_crater_run(
                  children,
                  start,
                  end,
                  path,
                  dom,
                  out,
                  elem_idx,
                  Some(sink),
                  false,
                )
                out.write_string("</span>")
              }
              None => {
                let pads : Array[Double] = []
                write_crater_run(
                  children,
                  start,
                  end,
                  path,
                  dom,
                  out,
                  elem_idx,
                  Some(pads),
                  false,
                )
                out.write_string("</span>")
                emit_ruby_pads(out, pads)
              }
            }
          }
          None =>
            match pad_sink {
              Some(sink) =>
                write_crater_run(
                  children,
                  start,
                  end,
                  path,
                  dom,
                  out,
                  elem_idx,
                  Some(sink),
                  false,
                )
              None =>
                write_crater_run(
                  children,
                  start,
                  end,
                  path,
                  dom,
                  out,
                  elem_idx,
                  None,
                  true,
                )
            }
        }
      }
      ChildSegment::BlockChild(_pos, child, child_elem_idx) => {
        let cp = @xml.child_path(path, child.tag, child_elem_idx)
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if is_pad_block_tag(tag) {
          serialize_crater_dom(child, cp, dom, out, None)
        } else {
          match pad_sink {
            Some(sink) => serialize_crater_dom(child, cp, dom, out, Some(sink))
            None => {
              let pads : Array[Double] = []
              serialize_crater_dom(child, cp, dom, out, Some(pads))
              emit_ruby_pads(out, pads)
            }
          }
        }
      }
    }
  }
  dom.text_pos.set(path, qpos)
}

///|
fn serialize_crater_dom(
  el : @xml.Element,
  path : String,
  dom : CraterDom,
  out : StringBuilder,
  pad_sink : Array[Double]?,
) -> Unit {
  if is_hidden_element(el) {
    return
  }
  let tag_out = @xml.local_name(el.tag)
  let tag = @util.ascii_lower(tag_out)
  if layout_drop_tag(tag) {
    return
  }
  // Crater 对 `<ruby>` 有专用布局；序列化降级为普通内联 `<span>`，
  // `rt/rp` 在 layout_drop_tag 中直接丢弃（避免 crater 行内盒内
  // display:none 子元素导致段落行高塌缩）。注音超出 base 的宽度不在
  // ruby span 内部输出，而是冒泡到最外层内联元素之后作为兄弟占位
  // （嵌在 span/em 内部会打乱 crater 行内布局并系统性多算行数）。
  let out_tag = if tag == "ruby" { "span" } else { tag_out }
  out.write_string("<")
  out.write_string(out_tag)
  write_layout_attrs(el, dom.elem_markers.get(path), out)
  out.write_string(">")
  if crater_void_tag(tag) {
    return
  }
  write_crater_children(el, path, dom, out, pad_sink)
  out.write_string("</")
  out.write_string(out_tag)
  out.write_string(">")
  if tag == "ruby" {
    let extra = ruby_self_extra(el, dom.metrics, dom.ruby_scale)
    if extra > 0.000001 {
      match pad_sink {
        Some(sink) => sink.push(extra)
        None => emit_ruby_pad(out, extra)
      }
    }
  }
}

///|
fn css_ident_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '-' ||
  @util.char_to_int(c) >= 0x80
}

///|
fn copy_css_quoted(
  cs : Array[Char],
  n : Int32,
  start : Int32,
  quote : Char,
  out : StringBuilder,
) -> Int32 {
  let mut j = start
  out.write_char(cs[j])
  j = j + 1
  while j < n {
    let c = cs[j]
    if c == '\\' && j + 1 < n {
      out.write_char(c)
      out.write_char(cs[j + 1])
      j = j + 2
    } else {
      out.write_char(c)
      j = j + 1
      if c == quote {
        break
      }
    }
  }
  j
}

///|
fn is_url_open(cs : Array[Char], i : Int32) -> Bool {
  let n = cs.length()
  if i + 3 >= n {
    return false
  }
  if i > 0 && css_ident_char(cs[i - 1]) {
    return false
  }
  let u = cs[i]
  let r = cs[i + 1]
  let l = cs[i + 2]
  (u == 'u' || u == 'U') &&
  (r == 'r' || r == 'R') &&
  (l == 'l' || l == 'L') &&
  cs[i + 3] == '('
}

///|
/// 原样复制 `url(...)`（含引号与转义），绝不改写其中的 `#fragment`。
fn copy_css_url(
  cs : Array[Char],
  n : Int32,
  start : Int32,
  out : StringBuilder,
) -> Int32 {
  let mut j = start
  while j < start + 4 && j < n {
    out.write_char(cs[j])
    j = j + 1
  }
  let mut quote : Char? = None
  while j < n {
    let c = cs[j]
    match quote {
      Some(q) =>
        if c == '\\' && j + 1 < n {
          out.write_char(c)
          out.write_char(cs[j + 1])
          j = j + 2
        } else {
          out.write_char(c)
          j = j + 1
          if c == q {
            quote = None
          }
        }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
          out.write_char(c)
          j = j + 1
        } else if c == ')' {
          out.write_char(c)
          j = j + 1
          return j
        } else {
          out.write_char(c)
          j = j + 1
        }
    }
  }
  j
}

///|
fn is_grouping_at_rule(name : String) -> Bool {
  name == "media" ||
  name == "supports" ||
  name == "layer" ||
  name == "container" ||
  name == "scope" ||
  name == "document"
}

///|
/// 被标记块改用合成 `id`（marker 本身是真实 id）后，把 CSS **选择器**里的
/// `#原id` 改写成 `#marker`：
/// - 仍是 id 选择器，特异性 `(1,0,0)` 不变（不再降级成属性选择器）；
/// - 只在选择器上下文改写，跳过注释、字符串与 `url(...)`，不会误伤
///   `color:#d41d8c` 之类的十六进制颜色；
/// - 支持 `@media` 等分组 at-rule 内部的选择器。
fn rewrite_css_ids(css : String, pairs : Array[(String, String)]) -> String {
  if pairs.length() == 0 {
    return css
  }
  let table : Map[String, String] = Map([])
  for kv in pairs {
    if table.get(kv.0) is None {
      table.set(kv.0, kv.1)
    }
  }
  let cs = @util.to_chars(css)
  let n = cs.length()
  let out = StringBuilder()
  let mut i = 0
  let mut in_selector = true
  let stack : Array[Bool] = []
  let mut at_rule = ""
  while i < n {
    let c = cs[i]
    if c == '/' && i + 1 < n && cs[i + 1] == '*' {
      out.write_string("/*")
      i = i + 2
      while i < n {
        if cs[i] == '*' && i + 1 < n && cs[i + 1] == '/' {
          out.write_string("*/")
          i = i + 2
          break
        }
        out.write_char(cs[i])
        i = i + 1
      }
      continue
    }
    if c == '"' || c == '\'' {
      i = copy_css_quoted(cs, n, i, c, out)
      continue
    }
    if is_url_open(cs, i) {
      i = copy_css_url(cs, n, i, out)
      continue
    }
    if c == '@' && in_selector {
      let mut j = i + 1
      let name_chars : Array[Char] = []
      while j < n && css_ident_char(cs[j]) {
        name_chars.push(cs[j])
        j = j + 1
      }
      let name = @util.ascii_lower(@util.from_chars(name_chars))
      if name.length() > 0 {
        at_rule = name
      }
      while i < j {
        out.write_char(cs[i])
        i = i + 1
      }
      continue
    }
    if c == '{' {
      stack.push(in_selector)
      if in_selector {
        in_selector = is_grouping_at_rule(at_rule)
      } else {
        in_selector = false
      }
      at_rule = ""
      out.write_char(c)
      i = i + 1
      continue
    }
    if c == '}' {
      in_selector = match stack.pop() {
        Some(v) => v
        None => true
      }
      at_rule = ""
      out.write_char(c)
      i = i + 1
      continue
    }
    if c == ';' {
      at_rule = ""
      out.write_char(c)
      i = i + 1
      continue
    }
    if c == '[' && in_selector {
      let next_i = rewrite_css_attr_selector(cs, i, table, out)
      if next_i >= 0 {
        i = next_i
        continue
      }
    }
    if c == '#' && in_selector {
      let (j, id) = css_consume_ident(cs, i + 1)
      if j > i + 1 {
        match table.get(id) {
          Some(marker) => {
            out.write_char('#')
            out.write_string(marker)
            i = j
            continue
          }
          None => ()
        }
      }
    }
    out.write_char(c)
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
/// 取块路径对应的 DOM 主体元素：`#text[N]` 归父元素，其余（含 `/#contN`）
/// 原样返回；`/#cont` 无元素 marker，查询不到时由调用方回退 Null。
fn ruby_path_subject(path : String) -> String {
  if @util.contains(path, "#text") {
    let slash = last_slash(path)
    if slash > 0 {
      return @util.slice_string(path, 0, slash)
    } else {
      return ""
    }
  }
  path
}

///|
/// 块内是否含「注音宽于 base」的 ruby：Crater 对注音宽度只能做位置相关的
/// 兄弟占位近似，因此这类块的行数需以 Null 的 `break_lines_with_extras`
/// 模型作为下限（尤其中间/段末/独占位置的折行差异）。
fn block_has_ruby_extra(
  path : String,
  path_map : Map[String, @xml.Element],
  metrics : GlyphMetrics,
  ruby_scale : Double,
) -> Bool {
  match path_map.get(ruby_path_subject(path)) {
    Some(el) => ruby_extra_advance(el, metrics, ruby_scale) > 0.000001
    None => false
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
  let elements : Array[(String, @xml.Element)] = []
  @xml.walk_paths(req.doc, "", elements)
  let path_map : Map[String, @xml.Element] = Map([])
  for kv in elements {
    path_map.set(kv.0, kv.1)
  }
  let prefix = choose_marker_prefix(elements)
  let elem_markers : Map[String, String] = Map([])
  let text_queues : Map[String, Array[String]] = Map([])
  let marker_by_block : Map[Int32, String] = Map([])
  let orig_ids : Array[(String, String)] = []
  let mut counter = 0
  let mut bi = 0
  while bi < base.length() {
    let path = base[bi].block.id
    if @util.contains(path, "#text") {
      // `flush_text` 产出的路径是 `.../#text[N]`（带序号），marker 归入父元素
      // 的文本段队列，由序列化器按同一段边界消费。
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
      // li 含块级子节点时，`<li>` 的 box 会包含块级子内容；主段 marker
      // 改挂到 li 首个文本段的 marker span（同 `#text` 队列），只度量
      // li 自身的行内内容，避免把块级子高度算进主块。
      let wrap_li_main = match path_map.get(path) {
        Some(el) =>
          @util.ascii_lower(@xml.local_name(el.tag)) == "li" &&
          contains_block_child(el)
        None => false
      }
      if wrap_li_main {
        match text_queues.get(path) {
          Some(q) => q.push(m)
          None => text_queues.set(path, [m])
        }
      } else {
        elem_markers.set(path, m)
        match path_map.get(path) {
          Some(el) =>
            match @xml.attr_ci(el, "id") {
              Some(orig) => if orig.length() > 0 { orig_ids.push((orig, m)) }
              None => ()
            }
          None => ()
        }
      }
      marker_by_block.set(bi, m)
    }
    bi = bi + 1
  }
  // 2) 整章 DOM 一次序列化
  let metrics = match opts.metrics {
    Some(m) => m
    None => default_glyph_metrics(req.font_size_px, req.avg_char_width_ratio)
  }
  let dom = CraterDom::{
    elem_markers,
    text_queues,
    text_pos: Map([]),
    metrics,
    ruby_scale: opts.ruby_scale,
  }
  let parts = StringBuilder()
  parts.write_string(
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head>",
  )
  match @xml.find_descendant(req.doc, "body") {
    Some(body) => {
      let body_path = @xml.path_of_first(req.doc, "body")
      serialize_crater_dom(body, body_path, dom, parts, None)
    }
    None => serialize_crater_dom(req.doc, "", dom, parts, None)
  }
  parts.write_string("</html>")
  // 3) 基础排版参数 + 书内 CSS（标记改写的 #id 同步转换）
  // Crater 侧 ruby 与 Null 模型对齐：注音（rt/rp）不显示、不参与行盒；
  // 超出 base 的注音宽度由序列化时插入的 inline-block 占位补充。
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
                  let mut lines = lines_from_total_height(total, lh)
                  if lines > 0 {
                    if block_has_ruby_extra(
                        m.path,
                        path_map,
                        metrics,
                        opts.ruby_scale,
                      ) &&
                      m.block.lines > lines {
                      lines = m.block.lines
                    }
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

///|
fn css_is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\u{000C}'
}

///|
fn css_is_hex_digit(c : Char) -> Bool {
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

///|
fn css_hex_value(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    @util.char_to_int(c) - @util.char_to_int('0')
  } else if c >= 'a' && c <= 'f' {
    @util.char_to_int(c) - @util.char_to_int('a') + 10
  } else {
    @util.char_to_int(c) - @util.char_to_int('A') + 10
  }
}

///|
/// 读取 CSS 转义（`cs[i] == '\\'`），返回（下一位置, 解码字符）。
fn css_read_escape(cs : Array[Char], i : Int32) -> (Int32, Char?) {
  let n = cs.length()
  let mut j = i + 1
  if j >= n {
    return (j, None)
  }
  if css_is_hex_digit(cs[j]) {
    let mut cp = 0
    let mut count = 0
    while j < n && count < 6 && css_is_hex_digit(cs[j]) {
      cp = cp * 16 + css_hex_value(cs[j])
      j = j + 1
      count = count + 1
    }
    if j < n && css_is_ws(cs[j]) {
      j = j + 1
    }
    let ch = match @util.codepoint_to_char(cp) {
      Some(c) => Some(c)
      None => Some('\u{FFFD}')
    }
    (j, ch)
  } else if cs[j] == '\n' {
    (j + 1, None)
  } else {
    (j + 1, Some(cs[j]))
  }
}

///|
/// 读取一个 CSS 标识符（含转义），返回（结束位置, 解码后的标识符）。
fn css_consume_ident(cs : Array[Char], start : Int32) -> (Int32, String) {
  let out : Array[Char] = []
  let mut j = start
  while j < cs.length() {
    let c = cs[j]
    if c == '\\' && j + 1 < cs.length() {
      let (next, ch) = css_read_escape(cs, j)
      match ch {
        Some(x) => out.push(x)
        None => ()
      }
      j = next
    } else if css_ident_char(c) {
      out.push(c)
      j = j + 1
    } else {
      break
    }
  }
  (j, @util.from_chars(out))
}

///|
fn css_attr_close(cs : Array[Char], start : Int32) -> Int32 {
  let n = cs.length()
  let mut j = start + 1
  let mut quote : Char? = None
  while j < n {
    let c = cs[j]
    match quote {
      Some(q) => {
        if c == '\\' && j + 1 < n {
          j = j + 2
          continue
        }
        if c == q {
          quote = None
        }
      }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
        } else if c == ']' {
          return j
        }
    }
    j = j + 1
  }
  -1
}

///|
/// 把 `[id="x"]` / `[id='x']` / `[id=x]` 里的原 id 改成 marker id；
/// 其它属性选择器返回 -1 交给通用复制。
fn rewrite_css_attr_selector(
  cs : Array[Char],
  start : Int32,
  table : Map[String, String],
  out : StringBuilder,
) -> Int32 {
  let close = css_attr_close(cs, start)
  if close < 0 {
    return -1
  }
  let mut a = start + 1
  while a < close && css_is_ws(cs[a]) {
    a = a + 1
  }
  let (name_end, name) = css_consume_ident(cs, a)
  if @util.ascii_lower(name) != "id" {
    return -1
  }
  let mut p = name_end
  while p < close && css_is_ws(cs[p]) {
    p = p + 1
  }
  if p >= close || cs[p] != '=' {
    return -1
  }
  p = p + 1
  while p < close && css_is_ws(cs[p]) {
    p = p + 1
  }
  if p >= close {
    return -1
  }
  let val_chars : Array[Char] = []
  if cs[p] == '"' || cs[p] == '\'' {
    let q = cs[p]
    p = p + 1
    while p < close {
      if cs[p] == '\\' && p + 1 < close {
        let (next, ch) = css_read_escape(cs, p)
        match ch {
          Some(x) => val_chars.push(x)
          None => ()
        }
        p = next
      } else if cs[p] == q {
        p = p + 1
        break
      } else {
        val_chars.push(cs[p])
        p = p + 1
      }
    }
  } else {
    while p < close {
      if css_is_ws(cs[p]) {
        break
      }
      if cs[p] == '\\' && p + 1 < close {
        let (next, ch) = css_read_escape(cs, p)
        match ch {
          Some(x) => val_chars.push(x)
          None => ()
        }
        p = next
      } else {
        val_chars.push(cs[p])
        p = p + 1
      }
    }
  }
  // 引号内空白是有意义的（`[id=" x"]` 不应匹配 x）；无引号在空白处收尾；
  // 尾部 ` i`/` s` 等 flag 原样保留，不能被吞掉。
  let value = @util.from_chars(val_chars)
  let suffix = @util.from_chars(@util.slice_chars(cs, p, close))
  match table.get(value) {
    Some(marker) => {
      out.write_string("[id=\"")
      out.write_string(marker)
      out.write_string("\"")
      out.write_string(suffix)
      out.write_string("]")
      close + 1
    }
    None => -1
  }
}
