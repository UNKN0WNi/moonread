/// 渲染后端抽象。
///
/// ## 为什么用枚举而不是 trait
///
/// 接口要求「抽象层提供 `RenderBackend`，未来可替换为别的实现」。本仓库用
/// **枚举 + 单一派发函数**表达：`measure(backend, request)`。
/// 增加一个后端 = 增加一个变体 + 一个分支，编译器会强制所有 `match` 补全，
/// 比 trait 更容易审计，也不依赖工具链的 trait 语法版本。
///
/// ## 依赖方向
///
/// L3 **只允许对 crater 做加法**，且不得依赖 L4。因此本层只接收
/// 「DOM 元素树 + 视口尺寸」，输出「块序列 + 块路径」；
/// 规则引擎（L4）在 `src/core` 里先改写 DOM，再按路径回填断页标记。
///
/// ## 现状
///
/// - `Null`：**确定性测试替身**，不是生产排版后端。零依赖、完全确定，它让
///   分页算法、验收项与全部内核测试在没有 crater 的情况下就能跑通。度量模型
///   是「按显示宽度折行」的近似（汉字记 2、其它记 1，见 `display_width`），
///   图片/表格/figure 高度用经验常量。**不要用它计算真实书的精确页数**——
///   生产排版应走 `Crater`；Null 的价值是让语义与不变量可测、可复现。
/// - `Crater`：真实后端，**尚未接入**。`src/zipio` 只提供 ZIP 解压适配
///   （`hustcer/fzip`），与排版渲染无关；crater 适配代码目前不存在。
///   接入清单见 `docs/RENDER-BACKEND.md`。未接入时 `measure` 返回清晰错误
///   而不是 panic。

///|
/// 一次度量请求。`viewport_width` / `line_height` / `font_size_px` 单位是 CSS px。
#derive(Debug, Eq)
pub(all) struct RenderRequest {
  doc : @xml.Element
  viewport_width : Double
  line_height : Double
  font_size_px : Double
  /// 平均字宽系数（等宽近似）。Null 后端使用；真实后端忽略。
  avg_char_width_ratio : Double
}

///|
/// 度量结果：块 + 它在 DOM 里的结构路径（与 `src/rules` 的路径同构）。
#derive(Debug, Eq)
pub(all) struct MeasuredBlock {
  path : String
  block : @paginate.Block
}

///|
#derive(Debug, Eq)
pub(all) enum Backend {
  /// 确定性近似后端，零外部依赖。
  Null
  /// crater（`mizchi/crater-renderer`）。当前构建里未接入。
  Crater
}

///|
pub fn backend_name(b : Backend) -> String {
  match b {
    Null => "null"
    Crater => "crater"
  }
}

///|
/// 块级标签集合（决定「一段内容算一个块」）。
fn is_block_tag(tag : String) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(tag))
  t == "p" ||
  t == "h1" ||
  t == "h2" ||
  t == "h3" ||
  t == "h4" ||
  t == "h5" ||
  t == "h6" ||
  t == "div" ||
  t == "li" ||
  t == "blockquote" ||
  t == "pre" ||
  t == "figure" ||
  t == "img" ||
  t == "table" ||
  t == "hr" ||
  t == "section" ||
  t == "article" ||
  t == "ol" ||
  t == "ul" ||
  // HTML5 分区与分组元素（REN-03）。`caption` 故意不加：它会让带标题的
  // `<table>` 从叶子块（BKTable）变成被遍历的结构，改变既有表格块模型。
  t == "header" ||
  t == "footer" ||
  t == "nav" ||
  t == "aside" ||
  t == "main" ||
  t == "figcaption" ||
  t == "dl" ||
  t == "dt" ||
  t == "dd" ||
  t == "address" ||
  t == "details" ||
  t == "summary" ||
  t == "caption" ||
  // MathML：整体作为原子块，分数等结构不会被拆到两页（REN-03）。
  t == "math" ||
  // SVG：`svg` 是容器，视觉叶子各自成原子块，纯图形章节才不会零页。
  t == "svg" ||
  is_svg_visual(t)
}

///|
/// SVG 里能画出可见内容的叶子元素。它们是「有画面但无文字」的内容，
/// 必须进入块模型，否则整章会被算成 0 块 0 页。
fn is_svg_visual(t : String) -> Bool {
  t == "rect" ||
  t == "circle" ||
  t == "ellipse" ||
  t == "line" ||
  t == "polygon" ||
  t == "polyline" ||
  t == "path" ||
  t == "image" ||
  t == "use" ||
  t == "text" ||
  t == "foreignobject"
}

///|
/// 元素是否不可见（应被排除出可见块）：
/// - `hidden` 属性（HTML5 全局属性）；
/// - `template` / `script` / `style` / `head` / `title` 的内容不是正文。
/// `aria-hidden="true"` 只影响辅助技术，**不能**删掉视觉可见文字（R2）：
/// 这是 DOM 层的视觉可见性判断，不是 CSS 布局实现，也不是无障碍树。
pub fn is_hidden_element(el : @xml.Element) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(el.tag))
  if t == "template" ||
    t == "script" ||
    t == "style" ||
    t == "head" ||
    t == "title" ||
    t == "noscript" {
    return true
  }
  match @xml.attr_ci(el, "hidden") {
    Some(v) =>
      // `hidden=""` / `hidden="hidden"` 都表示隐藏；`hidden="false"` 不是。
      if @util.ascii_lower(@util.trim(v)) != "false" {
        return true
      }
    None => ()
  }
  // R2：规则 Hide 动作写成 `style="display:none"`，与 hidden 属性同义。
  // 同一 style 里按声明顺序取最后一条 display，避免子串误判。
  match @xml.attr_ci(el, "style") {
    Some(v) => style_hides(v)
    None => false
  }
}

///|
/// CSS display 的最后一次声明为 none 即隐藏。规则链产生的 style 与作者
/// 源码走同一判断，Hide 动作不能再出现「规则命中但正文照排」（R2）。
fn style_hides(style : String) -> Bool {
  // CSS 注释里的 `display:none` 不是声明；`display: none !important` 与
  // `display:none` 同义（REN-03）。
  let cleaned = strip_css_comments(style)
  let mut hidden = false
  for decl in @util.split_char(cleaned, ';') {
    let parts = @util.split_char(decl, ':')
    if parts.length() < 2 {
      continue
    }
    if @util.ascii_lower(@util.trim(parts[0])) == "display" {
      let mut value = parts[1]
      let mut k = 2
      while k < parts.length() {
        value = value + ":" + parts[k]
        k = k + 1
      }
      hidden = is_none_value(value)
    }
  }
  hidden
}

///|
/// `display` 的值是否为 `none`，忽略 `!important` 与首尾空白。
fn is_none_value(raw : String) -> Bool {
  let cs = @util.to_chars(@util.ascii_lower(@util.trim(raw)))
  let bang = @util.to_chars("!important")
  let mut end = cs.length()
  if end >= bang.length() {
    let mut same = true
    let mut i = 0
    while i < bang.length() {
      if cs[end - bang.length() + i] != bang[i] {
        same = false
        break
      }
      i = i + 1
    }
    if same {
      end = end - bang.length()
    }
  }
  let mut j = 0
  while j < end && @util.is_xml_space(cs[j]) {
    j = j + 1
  }
  let mut e = end
  while e > j && @util.is_xml_space(cs[e - 1]) {
    e = e - 1
  }
  if e - j != 4 {
    return false
  }
  cs[j] == 'n' && cs[j + 1] == 'o' && cs[j + 2] == 'n' && cs[j + 3] == 'e'
}

///|
/// 去掉 CSS 注释 `/* … */`（未闭合的注释按到结尾处理）。
fn strip_css_comments(s : String) -> String {
  let cs = @util.to_chars(s)
  let n = cs.length()
  let out : Array[Char] = []
  let mut i = 0
  while i < n {
    if cs[i] == '/' && i + 1 < n && cs[i + 1] == '*' {
      i = i + 2
      while i + 1 < n && !(cs[i] == '*' && cs[i + 1] == '/') {
        i = i + 1
      }
      i = i + 2
    } else {
      out.push(cs[i])
      i = i + 1
    }
  }
  @util.from_chars(out)
}

///|
fn is_heading(tag : String) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(tag))
  t == "h1" || t == "h2" || t == "h3" || t == "h4" || t == "h5" || t == "h6"
}

///|
fn is_void_tag(tag : String) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(tag))
  t == "img" || t == "hr" || t == "br"
}

///|
pub fn measure(
  b : Backend,
  req : RenderRequest,
) -> Result[Array[MeasuredBlock], String] {
  measure_with_options(b, req, default_render_options())
}

///|
/// 带选项的度量入口：真实字形 advance、CJK 禁则/挤压、竖排与外部 CSS。
/// 默认选项与 `measure` 完全等价（保持历史确定性输出）。
pub fn measure_with_options(
  b : Backend,
  req : RenderRequest,
  opts : RenderOptions,
) -> Result[Array[MeasuredBlock], String] {
  match b {
    Null => measure_null_with(req, opts)
    Crater => crater_measure(req, opts)
  }
}

///|
/// 折行上下文：把旧 `chars_per_line` 近似与新的 options 统一起来。
priv struct LineCtx {
  cpl : Int32
  req_width : Double
  opts : RenderOptions
  metrics : GlyphMetrics
  legacy : Bool
}

///|
fn advance_fn_of(m : GlyphMetrics) -> (Char) -> Double {
  fn(c : Char) -> Double { advance_of_char(m, c) }
}

///|
fn contains_cjk(text : String) -> Bool {
  for c in @util.to_chars(text) {
    if display_width(c) >= 2 {
      return true
    }
  }
  false
}

///|
fn lines_in(ctx : LineCtx, text : String) -> Int32 {
  let use_cjk_rule = ctx.opts.punctuation_squeeze ||
    (ctx.opts.kinsoku && contains_cjk(text))
  if ctx.legacy && !use_cjk_rule {
    return lines_of(text, ctx.cpl)
  }
  if ctx.opts.writing_mode == "vertical-rl" {
    let cap = if ctx.opts.viewport_height > 0.0 {
      ctx.opts.viewport_height
    } else {
      ctx.req_width
    }
    return @cjk.break_lines(
      text,
      cap,
      advance_fn_of(ctx.metrics),
      squeeze=ctx.opts.punctuation_squeeze,
    ).length()
  }
  if use_cjk_rule {
    return @cjk.break_lines(
      text,
      ctx.req_width,
      advance_fn_of(ctx.metrics),
      squeeze=ctx.opts.punctuation_squeeze,
    ).length()
  }
  lines_with_metrics(text, ctx.req_width, ctx.metrics)
}

///| 确定性度量：把 DOM 里的「叶子块」按顺序转成 `paginate.Block`。

///|

///| 折行模型：`chars_per_line = floor(viewport_width / (font_size_px * ratio))`，

///| 行数 = ceil(空白折叠后的码位数 / chars_per_line)。全程整数/有限小数运算，

///|
/// 三端结果一致（native/js/wasm）。
fn measure_null_with(
  req : RenderRequest,
  opts : RenderOptions,
) -> Result[Array[MeasuredBlock], String] {
  if req.viewport_width <= 0.0 {
    return Err(
      "视口宽度必须为正，实际 " + req.viewport_width.to_string(),
    )
  }
  if req.font_size_px <= 0.0 {
    return Err("字号必须为正，实际 " + req.font_size_px.to_string())
  }
  if req.line_height <= 0.0 {
    return Err("行高必须为正，实际 " + req.line_height.to_string())
  }
  let has_metrics = opts.metrics is Some(_)
  if !has_metrics && req.avg_char_width_ratio <= 0.0 {
    return Err(
      "平均字宽系数必须为正，实际 " +
      req.avg_char_width_ratio.to_string(),
    )
  }
  let metrics = match opts.metrics {
    Some(m) => m
    None => default_glyph_metrics(req.font_size_px, req.avg_char_width_ratio)
  }
  let unit = if req.avg_char_width_ratio > 0.0 {
    req.font_size_px * req.avg_char_width_ratio
  } else {
    metrics.default_advance
  }
  let mut chars_per_line = 0
  while (chars_per_line + 1).to_double() * unit <= req.viewport_width {
    chars_per_line = chars_per_line + 1
  }
  let legacy = !has_metrics &&
    !opts.punctuation_squeeze &&
    opts.writing_mode != "vertical-rl"
  if legacy && chars_per_line <= 0 {
    return Err(
      "视口宽度放不下哪怕一个字符（宽度 " +
      req.viewport_width.to_string() +
      " / 字宽 " +
      unit.to_string() +
      "）",
    )
  }
  if !legacy && req.viewport_width <= 0.0 {
    return Err("视口宽度必须为正")
  }
  let ctx = LineCtx::{
    cpl: chars_per_line,
    req_width: req.viewport_width,
    opts,
    metrics,
    legacy,
  }
  let out : Array[MeasuredBlock] = []
  let body = find_body(req.doc)
  // R2：入口容器自身声明 hidden / display:none 时，整章没有可见块。
  if is_hidden_element(body) {
    return Ok(out)
  }
  // 关键：用 body 在**整棵文档**里的真实路径做起点，而不是空串。
  // 否则度量块路径是 p[1]，而 rules 记录的是 body[1]/p[1]，永远匹配不上。
  let body_path = @xml.path_of_first(req.doc, "body")
  collect_leaf_blocks(body, body_path, out, ctx, req.line_height, 0)
  Ok(out)
}

///|
fn find_body(root : @xml.Element) -> @xml.Element {
  match @xml.find_descendant(root, "body") {
    Some(b) => b
    None => root
  }
}

///|
/// 子元素是否切断父元素的「文本段」：遇到列表、块级元素、内部含块级元素的
/// 行内容器或带 `id` 的元素才切断。度量（`collect_leaf_blocks`）与 Crater
/// 适配层（`serialize_crater_dom`）共用这一谓词，避免两个后端的 `#text`
/// 块 marker 映射漂移（P0）。
fn is_ruby_annotation(el : @xml.Element) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(el.tag))
  t == "rt" || t == "rp"
}

///|
/// 与 `text_of` 相同：ruby 注音（`rt`/`rp`）不进入正文可见文本、不切断
/// 文本段、也不产生块（P1）。
fn text_run_boundary(child : @xml.Element) -> Bool {
  is_list_tag(child.tag) ||
  is_block_tag(child.tag) ||
  contains_block_child(child) ||
  @xml.attr_ci(child, "id") != None
}

///| 「叶子块」= 块级元素且其内部不含其它块级元素。这样嵌套结构（div>section>p）

///|
/// 只产生一个块（最内层的 p），与 CSS 块盒的直觉一致。
fn collect_leaf_blocks(
  el : @xml.Element,
  my_path : String,
  out : Array[MeasuredBlock],
  ctx : LineCtx,
  line_height : Double,
  list_depth : Int32,
) -> Unit {
  let has_block_child = contains_block_child(el)
  let tag_l = @util.ascii_lower(@xml.local_name(el.tag))
  // figure 的图片与图注必须同页：整体作为不可拆块，不拆成两个块。
  if tag_l == "figure" || tag_l == "svg" || tag_l == "math" || tag_l == "table" {
    // 画布、公式与表格（含 caption）是一个不可拆的整体：内部标题/图元不能
    // 被拆成多个可分页块，否则页边界会把一幅图或一张表切到两页（R1/REN-03）。
    out.push(measure_one(el, my_path, ctx, line_height))
    return
  }
  if is_block_tag(el.tag) && !has_block_child {
    out.push(measure_one(el, my_path, ctx, line_height))
    return
  }
  let mut text_idx = 0
  for seg in partition_child_segments(el) {
    match seg {
      ChildSegment::TextRun(start, end, _elem_idx, pending) => {
        flush_text(
          pending,
          el.children,
          start,
          end,
          my_path,
          text_idx,
          out,
          ctx,
          line_height,
        )
        if @util.trim(pending).length() > 0 {
          text_idx = text_idx + 1
        }
      }
      ChildSegment::BlockChild(_pos, child, child_elem_idx) => {
        // R01：DOM 序号包含被隐藏的兄弟。度量路径必须与 `@xml.walk_paths`
        // 一致，否则隐藏段之后的可见段落会拿到 p[0] 而 DOM 是 p[1]。
        let cp = @xml.child_path(my_path, child.tag, child_elem_idx)
        if is_list_tag(child.tag) {
          collect_list(child, cp, out, ctx, line_height, list_depth)
        } else {
          collect_leaf_blocks(child, cp, out, ctx, line_height, list_depth)
        }
      }
    }
  }
}

///|
fn flush_text(
  raw : String,
  children : Array[@xml.Node],
  start : Int32,
  end : Int32,
  parent_path : String,
  text_idx : Int32,
  out : Array[MeasuredBlock],
  ctx : LineCtx,
  line_height : Double,
) -> Unit {
  let trimmed = @util.trim(raw)
  if trimmed.length() > 0 {
    let path = @xml.child_path(parent_path, "#text", text_idx)
    let lines = if slice_has_ruby_tag(children, start, end) {
      let raw_chars : Array[Char] = []
      let raw_extras : Array[Double] = []
      collect_run_visible_chars(
        children,
        start,
        end,
        ctx.metrics,
        ctx.opts.ruby_scale,
        raw_chars,
        raw_extras,
      )
      let (chars, extras) = trim_chars_with_extras(raw_chars, raw_extras)
      let text2 = @util.from_chars(chars)
      if text2 == trimmed && has_positive_extra(extras) {
        lines_in_with_extras(ctx, trimmed, extras)
      } else {
        lines_in(ctx, trimmed)
      }
    } else {
      lines_in(ctx, trimmed)
    }
    out.push(MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.text_block(path, lines, line_height),
        trimmed,
      ),
    })
  }
}

///|
fn contains_block_child(el : @xml.Element) -> Bool {
  let mut found = false
  for c in el.children {
    match c {
      @xml.EElement(e) => if is_block_tag(e.tag) { found = true }
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
  found
}

///|
fn is_list_tag(tag : String) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(tag))
  t == "ol" || t == "ul"
}

///|
/// 列表项按**真实子节点顺序**输出：A、嵌套列表 B、再写 C 时，
/// 块序必须是 A、B、C，而不是把所有文本拼成 AC 再把 B 放到后面。
/// 每条 `li` 的第一个片段带列表标记，嵌套列表之后的续文不再重复编号。
fn emit_list_item(
  li : @xml.Element,
  cp : String,
  out : Array[MeasuredBlock],
  ctx : LineCtx,
  line_height : Double,
  depth : Int32,
  item : Int32,
  ordered : Bool,
) -> Unit {
  let raw_chars : Array[Char] = []
  let raw_extras : Array[Double] = []
  let ruby_metrics : (GlyphMetrics, Double)? = Some(
    (ctx.metrics, ctx.opts.ruby_scale),
  )
  let mut seg = 0
  // 真实元素子节点序号（含隐藏兄弟），用于构造与 `@xml.walk_paths` 一致的
  // 嵌套列表路径；旧实现误用块分段序号 seg（REN-02）。
  let mut child_idx = 0
  for c in li.children {
    match c {
      @xml.EText(t) => append_visible_text(raw_chars, Some(raw_extras), t)
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let this_idx = child_idx
        child_idx = child_idx + 1
        if is_hidden_element(child) || is_ruby_annotation(child) {
          continue
        }
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if is_list_tag(child.tag) {
          flush_list_segment(
            raw_chars, raw_extras, cp, seg, out, ctx, line_height, depth, item, ordered,
          )
          raw_chars.clear()
          raw_extras.clear()
          let nested_cp = @xml.child_path(cp, child.tag, this_idx)
          seg = seg + 1
          collect_list(child, nested_cp, out, ctx, line_height, depth + 1)
        } else if tag == "br" {
          // `text_of(<br>)` 看不到父节点里的 br 标记，这里单独补上（R4）。
          push_visible_char(raw_chars, Some(raw_extras), BR_MARK, 0.0)
        } else if tag == "img" {
          append_visible_text(raw_chars, Some(raw_extras), alt_text(child))
        } else if is_block_tag(child.tag) {
          // R9：li 内两个 p 不能压成 FirstSecond。块级子节点各自成为
          // 一个续段，保留边界与顺序；第一段仍持有列表编号。
          flush_list_segment(
            raw_chars, raw_extras, cp, seg, out, ctx, line_height, depth, item, ordered,
          )
          seg = seg + 1
          raw_chars.clear()
          raw_extras.clear()
          collect_element_visible_chars(
            child,
            ruby_metrics,
            raw_chars,
            Some(raw_extras),
          )
          flush_list_segment(
            raw_chars, raw_extras, cp, seg, out, ctx, line_height, depth, item, ordered,
          )
          seg = seg + 1
          raw_chars.clear()
          raw_extras.clear()
        } else {
          collect_element_visible_chars(
            child,
            ruby_metrics,
            raw_chars,
            Some(raw_extras),
          )
        }
      }
    }
  }
  flush_list_segment(
    raw_chars, raw_extras, cp, seg, out, ctx, line_height, depth, item, ordered,
  )
}

///|
fn flush_list_segment(
  raw_chars : Array[Char],
  raw_extras : Array[Double],
  cp : String,
  seg : Int32,
  out : Array[MeasuredBlock],
  ctx : LineCtx,
  line_height : Double,
  depth : Int32,
  item : Int32,
  ordered : Bool,
) -> Unit {
  let (chars, extras) = normalize_ws_chars(raw_chars, Some(raw_extras), false)
  let text = @util.from_chars(chars)
  if @util.trim(text).length() == 0 {
    return
  }
  let path = if seg == 0 { cp } else { cp + "/#cont" + seg.to_string() }
  // 续文块不重复列表标记，否则一个 li 会被画成多个编号。
  let show_marker = seg == 0
  let lines = if has_positive_extra(extras) {
    lines_in_with_extras(ctx, text, extras)
  } else {
    lines_in(ctx, text)
  }
  let block = @paginate.with_text(
    @paginate.list_block(
      path,
      text,
      lines,
      line_height,
      ordered && show_marker,
      depth,
      if show_marker {
        item
      } else {
        0
      },
    ),
    text,
  )
  out.push(MeasuredBlock::{ path, block, })
}

///|
/// `ol` / `ul` 产出带层级与序号的 BKList 块，不再压平成普通文本块。
fn collect_list(
  el : @xml.Element,
  my_path : String,
  out : Array[MeasuredBlock],
  ctx : LineCtx,
  line_height : Double,
  depth : Int32,
) -> Unit {
  let ordered = @util.ascii_lower(@xml.local_name(el.tag)) == "ol"
  let reversed = ordered && @xml.attr_ci(el, "reversed") is Some(_)
  // `ol start` 指定起点；`reversed` 未给 start 时默认从条目数倒序。
  let li_count = {
    let mut n = 0
    for c in el.children {
      match c {
        @xml.EElement(e) =>
          if @util.ascii_lower(@xml.local_name(e.tag)) == "li" {
            n = n + 1
          }
        @xml.EText(_) => ()
        @xml.EPi(_, _) => ()
      }
    }
    n
  }
  let start = match @xml.attr_ci(el, "start") {
    Some(v) =>
      match @util.parse_int(@util.trim(v)) {
        Some(n) => n
        None => if reversed { li_count } else { 1 }
      }
    None => if reversed { li_count } else { 1 }
  }
  let mut idx = 0
  let mut item = start
  for c in el.children {
    match c {
      @xml.EElement(li) =>
        if @util.ascii_lower(@xml.local_name(li.tag)) == "li" {
          // R01：DOM 序号包含被隐藏的兄弟。隐藏项也要消耗一个下标，否则其后的
          // `<li>` 路径与 `@xml.walk_paths` 失配，锚点与断页规则失效（REN-02）。
          let cp = @xml.child_path(my_path, li.tag, idx)
          idx = idx + 1
          if is_hidden_element(li) {
            continue
          }
          // `li value` 覆盖当前序号。
          let li_item = match @xml.attr_ci(li, "value") {
            Some(v) =>
              match @util.parse_int(@util.trim(v)) {
                Some(n) => n
                None => item
              }
            None => item
          }
          emit_list_item(li, cp, out, ctx, line_height, depth, li_item, ordered)
          item = if reversed { li_item - 1 } else { li_item + 1 }
        } else {
          let cp = @xml.child_path(my_path, li.tag, idx)
          idx = idx + 1
          collect_leaf_blocks(li, cp, out, ctx, line_height, depth + 1)
        }
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
}

///|
fn measure_one(
  el : @xml.Element,
  path : String,
  ctx : LineCtx,
  line_height : Double,
) -> MeasuredBlock {
  let tag = @util.ascii_lower(@xml.local_name(el.tag))
  if tag == "img" {
    let h = attr_length(el, "height", line_height * 8.0)
    // 图片的替代文字进入块文本：读屏 / 文本导出 / 内容不变式都依赖它。
    let label = alt_text(el)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(@paginate.image_block(path, h), label),
    }
  } else if is_svg_visual(tag) || tag == "svg" {
    // SVG 视觉元素没有文字，但确实有画面。给它一个不可拆原子块，
    // 纯图形章节才会有页可显示，而不是 0 块 0 页。
    let h = attr_length(el, "height", line_height * 6.0)
    let label = alt_text(el)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.atomic_block(path, @paginate.BKOther, h),
        label,
      ),
    }
  } else if tag == "hr" {
    MeasuredBlock::{
      path,
      block: @paginate.atomic_block(path, @paginate.BKOther, 1.0),
    }
  } else if is_heading(el.tag) {
    let text = collapsed_text(el)
    let lines = lines_for_el(el, ctx, text)
    let scale = heading_scale(tag)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.heading_block(path, line_height * scale * lines.to_double()),
        text,
      ),
    }
  } else if tag == "table" {
    // 表格由渲染后端整体绘制，但单元格文字必须进入块模型，
    // 否则内容层不变式无法发现表格文字丢失。
    // 行数必须覆盖 tbody / thead / tfoot 里的行：
    // 只找直接子节点 tr 会把两行表当成一行。
    let rows = {
      let acc : Array[@xml.Element] = []
      for d in @xml.descendants(el) {
        if @util.ascii_lower(@xml.local_name(d.tag)) == "tr" {
          acc.push(d)
        }
      }
      acc
    }
    let n = if rows.length() > 0 { rows.length() } else { 1 }
    let text = collapsed_text(el)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.atomic_block(
          path,
          @paginate.BKTable,
          line_height * n.to_double(),
        ),
        text,
      ),
    }
  } else if tag == "figure" {
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.atomic_block(path, @paginate.BKFigure, line_height * 6.0),
        collapsed_text(el),
      ),
    }
  } else if tag == "pre" {
    let text = preserved_text(el)
    let lines = lines_for_el(el, ctx, text)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.text_block(path, lines, line_height),
        text,
      ),
    }
  } else {
    let text = collapsed_text(el)
    let lines = lines_for_el(el, ctx, text)
    MeasuredBlock::{
      path,
      block: @paginate.with_text(
        @paginate.text_block(path, lines, line_height),
        text,
      ),
    }
  }
}

///|
/// 元素内 ruby 的额外宽度：每个 `<ruby>` 的宽度取 base 与注音较大者，
/// 超出 base 的部分累加；用于把 `rt` 注音的影响接入真实行盒数和搜索偏移。
fn ruby_self_extra(
  el : @xml.Element,
  metrics : GlyphMetrics,
  ruby_scale : Double,
) -> Double {
  let (base, ann) = ruby_parts(el)
  if ann.length() == 0 {
    return 0.0
  }
  let rw = ruby_advance(el, metrics, ruby_scale)
  let mut bw = 0.0
  for ch in @util.to_chars(base) {
    bw = bw + advance_of_char(metrics, ch)
  }
  if rw > bw {
    rw - bw
  } else {
    0.0
  }
}

///|
/// 元素内 ruby 的额外宽度：每个 `<ruby>` 的宽度取 base 与注音较大者，
/// 超出 base 的部分累加；用于把 `rt` 注音的影响接入真实行盒数和搜索偏移。
fn ruby_extra_advance(
  el : @xml.Element,
  metrics : GlyphMetrics,
  ruby_scale : Double,
) -> Double {
  if is_hidden_element(el) || is_ruby_annotation(el) {
    return 0.0
  }
  let mut extra = 0.0
  if @util.ascii_lower(@xml.local_name(el.tag)) == "ruby" {
    extra = extra + ruby_self_extra(el, metrics, ruby_scale)
  }
  for c in el.children {
    match c {
      @xml.EElement(child) =>
        extra = extra + ruby_extra_advance(child, metrics, ruby_scale)
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
  extra
}

///|

///|
/// 收集一个元素自身的可见文本与 ruby 额外宽度；与 `collect_visible_chars`
/// 的区别是：当 `el` 本身是 `<ruby>` 时也补上它自己的注音加宽（直接调用
/// `collect_visible_chars(el)` 只遍历子节点，会漏掉外层 ruby）。
fn collect_element_visible_chars(
  el : @xml.Element,
  ruby_metrics : (GlyphMetrics, Double)?,
  chars : Array[Char],
  extras : Array[Double]?,
) -> Unit {
  let start_len = chars.length()
  collect_visible_chars(el, ruby_metrics, chars, extras)
  match (ruby_metrics, extras) {
    (Some((metrics, scale)), Some(ex)) =>
      if @util.ascii_lower(@xml.local_name(el.tag)) == "ruby" &&
        chars.length() > start_len {
        let extra = ruby_self_extra(el, metrics, scale)
        if extra > 0.0 {
          let last = ex.length() - 1
          ex[last] = ex[last] + extra
        }
      }
    _ => ()
  }
}

///|
fn push_visible_char(
  chars : Array[Char],
  extras : Array[Double]?,
  c : Char,
  extra : Double,
) -> Unit {
  chars.push(c)
  match extras {
    Some(e) => e.push(extra)
    None => ()
  }
}

///|
fn append_visible_text(
  chars : Array[Char],
  extras : Array[Double]?,
  s : String,
) -> Unit {
  for ch in @util.to_chars(s) {
    push_visible_char(chars, extras, ch, 0.0)
  }
}

///|
/// 单一可见文本收集实现（`text_of`、ruby 加宽折行共用）：与 `text_of` 同构；
/// `ruby_metrics = Some((metrics, scale))` 且携带 `extras` 时，ruby 注音超出
/// base 的宽度按位置附加在该 ruby base 的最后一个字符上（不整体堆到首行）。
fn collect_visible_chars(
  el : @xml.Element,
  ruby_metrics : (GlyphMetrics, Double)?,
  chars : Array[Char],
  extras : Array[Double]?,
) -> Unit {
  for c in el.children {
    match c {
      @xml.EText(t) => append_visible_text(chars, extras, t)
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        if is_hidden_element(child) || is_ruby_annotation(child) {
          continue
        }
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if tag == "br" {
          push_visible_char(chars, extras, BR_MARK, 0.0)
        } else if tag == "pre" {
          append_visible_text(chars, extras, raw_text(child))
        } else if tag == "img" {
          append_visible_text(chars, extras, alt_text(child))
        } else if tag == "ruby" {
          let start_len = chars.length()
          collect_visible_chars(child, ruby_metrics, chars, extras)
          match (ruby_metrics, extras) {
            (Some((metrics, scale)), Some(ex)) =>
              if chars.length() > start_len {
                let extra = ruby_self_extra(child, metrics, scale)
                if extra > 0.0 {
                  let last = ex.length() - 1
                  ex[last] = ex[last] + extra
                }
              }
            _ => ()
          }
        } else if tag == "td" || tag == "th" {
          push_visible_char(chars, extras, ' ', 0.0)
          collect_visible_chars(child, ruby_metrics, chars, extras)
        } else {
          collect_visible_chars(child, ruby_metrics, chars, extras)
        }
      }
    }
  }
}

///|
/// 单一空白归一化实现（`normalize_ws` 与 ruby 额外宽度路径共用）。
fn normalize_ws_chars(
  raw : Array[Char],
  raw_extras : Array[Double]?,
  preserve : Bool,
) -> (Array[Char], Array[Double]) {
  let chars : Array[Char] = []
  let extras : Array[Double] = []
  let mut pending_space = false
  let mut started = false
  let mut i = 0
  while i < raw.length() {
    let c = raw[i]
    let ex = match raw_extras {
      Some(xs) => if i < xs.length() { xs[i] } else { 0.0 }
      None => 0.0
    }
    if c == BR_MARK {
      chars.push('\n')
      extras.push(0.0)
      pending_space = false
      started = true
    } else if preserve && c == '\n' {
      chars.push('\n')
      extras.push(0.0)
      pending_space = false
      started = true
    } else if !preserve && @util.is_xml_space(c) {
      if started {
        pending_space = true
      }
    } else {
      if pending_space {
        chars.push(' ')
        extras.push(0.0)
        pending_space = false
      }
      chars.push(c)
      extras.push(ex)
      started = true
    }
    i = i + 1
  }
  (chars, extras)
}

///|
fn normalize_ws_with_extras(
  raw : Array[Char],
  raw_extras : Array[Double],
  preserve : Bool,
) -> (Array[Char], Array[Double]) {
  normalize_ws_chars(raw, Some(raw_extras), preserve)
}

///|
fn lines_for_el(el : @xml.Element, ctx : LineCtx, text : String) -> Int32 {
  let extra = ruby_extra_advance(el, ctx.metrics, ctx.opts.ruby_scale)
  if extra <= 0.000001 {
    return lines_in(ctx, text)
  }
  // 有 ruby 加宽时走同一条 `break_lines` 路径（禁则/词边界/挤压一致），
  // 额外宽度按字符位置注入 advance，而不是整块加到首行。
  let raw_chars : Array[Char] = []
  let raw_extras : Array[Double] = []
  collect_visible_chars(
    el,
    Some((ctx.metrics, ctx.opts.ruby_scale)),
    raw_chars,
    Some(raw_extras),
  )
  let preserve = @util.ascii_lower(@xml.local_name(el.tag)) == "pre"
  let (chars, extras) = normalize_ws_with_extras(
    raw_chars, raw_extras, preserve,
  )
  if chars.length() == 0 {
    return 1
  }
  lines_in_with_extras(ctx, @util.from_chars(chars), extras)
}

///|
fn heading_scale(tag : String) -> Double {
  if tag == "h1" {
    1.8
  } else if tag == "h2" {
    1.5
  } else if tag == "h3" {
    1.25
  } else {
    1.0
  }
}

///|
/// 递归提取可见文本：`<br>` 贡献换行，`<pre>` 子树保留原始空白。
fn text_of(el : @xml.Element) -> String {
  let chars : Array[Char] = []
  collect_visible_chars(el, None, chars, None)
  @util.from_chars(chars)
}

///|
/// 完全不折叠的递归文本（`<pre>` 用）。
fn raw_text(el : @xml.Element) -> String {
  let mut out = ""
  for c in el.children {
    match c {
      @xml.EText(t) => out = out + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let t = @util.ascii_lower(@xml.local_name(child.tag))
        if is_hidden_element(child) || t == "rt" || t == "rp" {
          // R2：pre 内同样统一可见性；隐藏的后代与 ruby 注音不进入正文。
          ()
        } else if t == "br" {
          out = out + "\n"
        } else {
          out = out + raw_text(child)
        }
      }
    }
  }
  out
}

///|
/// HTML 空白折叠：连续空白折叠为一个空格，首尾空白丢弃；`<br>` 保留换行。
pub fn collapsed_text(el : @xml.Element) -> String {
  normalize_ws(text_of(el), false)
}

///|
/// `<pre>` 的空白保留路径。
pub fn preserved_text(el : @xml.Element) -> String {
  normalize_ws(raw_text(el), true)
}

///|
/// `<br>` 在文本收集阶段的占位符。它是**显式换行**，必须在空白折叠后
/// 仍保留；源码里的普通换行则应按 HTML 空白规则折成空格。
const BR_MARK : Char = '\u{FFFF}'

///|
fn normalize_ws(raw : String, preserve : Bool) -> String {
  let cs = @util.to_chars(raw)
  let (out, _) = normalize_ws_chars(cs, None, preserve)
  @util.from_chars(out)
}

///|
/// 字符的**显示宽度**，单位是「半个汉字宽的 ASCII 字符」：
/// ASCII 与拉丁记 1，CJK / 全角记 2。`avg_char_width_ratio=0.5` 时，
/// `chars_per_line` 表示一行能放多少个 ASCII 单位，因此汉字必须记 2，
/// 否则一段 3000 字的中文会被算成一半的行数、页数低估约 2 倍。
///
/// 这是 Backend::Null 的确定性近似（不是真实字体度量）；覆盖常见 CJK 区间，
/// 组合音标与 emoji 按 1 处理，保持四端完全一致。
pub fn display_width(c : Char) -> Int32 {
  let cp = @util.char_to_int(c)
  // 韩文字母 / CJK 部首符号注音 / 韩文音节 / CJK 兼容表意 /
  // 竖排标点 / CJK 兼容形式 / 全角 ASCII / 全角符号 / emoji / CJK 扩展 B..F
  let wide = (cp >= 0x1100 && cp <= 0x115f) ||
    (cp >= 0x2e80 && cp <= 0xa4cf && cp != 0x303f) ||
    (cp >= 0xac00 && cp <= 0xd7a3) ||
    (cp >= 0xf900 && cp <= 0xfaff) ||
    (cp >= 0xfe10 && cp <= 0xfe19) ||
    (cp >= 0xfe30 && cp <= 0xfe6f) ||
    (cp >= 0xff00 && cp <= 0xff60) ||
    (cp >= 0xffe0 && cp <= 0xffe6) ||
    (cp >= 0x1f300 && cp <= 0x1f64f) ||
    (cp >= 0x20000 && cp <= 0x3fffd)
  if wide {
    2
  } else {
    1
  }
}

///|
/// 行数：至少 1 行（空文本也占一行，与 CSS 对空段落的行为一致）。
/// 按显示宽度折行（汉字记 2），而不是按码位个数——见 `display_width`。
pub fn lines_of(text : String, chars_per_line : Int32) -> Int32 {
  if chars_per_line <= 0 {
    return 1
  }
  let cs = @util.to_chars(text)
  if cs.length() == 0 {
    1
  } else {
    let mut lines = 1
    let mut used = 0
    for c in cs {
      if c == '\n' {
        // `<br>` 与 `<pre>` 的显式换行：结束当前行，另起一行。
        lines = lines + 1
        used = 0
      } else {
        let w = display_width(c)
        if used + w > chars_per_line {
          lines = lines + 1
          used = 0
        }
        used = used + w
      }
    }
    lines
  }
}

///|
/// 视觉元素的替代文本：`alt` → `aria-label` → 子元素 `<title>` → 元素内文本。
/// 图形章节和 `a > img` 的块文本都靠它，避免「有画面但零文字」。
fn alt_text(el : @xml.Element) -> String {
  match @xml.attr_ci(el, "alt") {
    Some(v) => if @util.trim(v).length() > 0 { return @util.trim(v) }
    None => ()
  }
  match @xml.attr_ci(el, "aria-label") {
    Some(v) => if @util.trim(v).length() > 0 { return @util.trim(v) }
    None => ()
  }
  for c in @xml.child_elements(el) {
    if @util.ascii_lower(@xml.local_name(c.tag)) == "title" {
      let t = @util.trim(@xml.text_content(c))
      if t.length() > 0 {
        return t
      }
    }
  }
  collapsed_text(el)
}

///|
fn attr_length(el : @xml.Element, name : String, dflt : Double) -> Double {
  match @xml.attr_ci(el, name) {
    None => dflt
    Some(v) => {
      let digits = strip_px_suffix(v)
      match @util.parse_double(digits) {
        Some(d) => if d > 0.0 { d } else { dflt }
        None => dflt
      }
    }
  }
}

///|
fn strip_px_suffix(v : String) -> String {
  let lower = @util.ascii_lower(@util.trim(v))
  if @util.ends_with(lower, "px") {
    @util.slice_string(lower, 0, @util.to_chars(lower).length() - 2)
  } else if @util.ends_with(lower, "pt") {
    @util.slice_string(lower, 0, @util.to_chars(lower).length() - 2)
  } else if @util.ends_with(lower, "em") {
    @util.slice_string(lower, 0, @util.to_chars(lower).length() - 2)
  } else {
    lower
  }
}

///|
/// 块序列的总高度，用于测试与诊断。
pub fn total_height(blocks : Array[MeasuredBlock]) -> Double {
  let mut s = 0.0
  for m in blocks {
    s = s + m.block.height
  }
  s
}

///|
/// 把规则给出的断页意图落到**块**上。
///
/// 规则可以命中的是任意元素（`section`、`div`），而分页只认叶子块。
/// 旧实现要求块路径与断页路径**完全相等**，给容器元素设断页时
/// 「命中计数」增加了、页面上却毫无变化（U4）。
///
/// 现在的语义：
/// - `break-before`：容器下第一个块之前断页；
/// - `break-after`：容器下最后一个块之后断页。
pub fn apply_break_marks(
  blocks : Array[MeasuredBlock],
  breaks_before : Array[String],
  breaks_after : Array[String],
) -> Array[@paginate.Block] {
  let out : Array[@paginate.Block] = []
  for m in blocks {
    out.push(m.block)
  }
  for p in breaks_before {
    match first_block_under(blocks, p) {
      Some(i) => out[i] = @paginate.with_break_before(out[i])
      None => ()
    }
  }
  for p in breaks_after {
    match last_block_under(blocks, p) {
      Some(i) => out[i] = @paginate.with_break_after(out[i])
      None => ()
    }
  }
  out
}

///|
/// 块是否被该路径覆盖：等于它本身，或位于它内部（块路径是它的后代）。
fn block_under(block_path : String, target : String) -> Bool {
  if block_path == target {
    return true
  }
  target.length() > 0 && @util.starts_with(block_path, target + "/")
}

///|
fn first_block_under(blocks : Array[MeasuredBlock], target : String) -> Int32? {
  let mut i = 0
  while i < blocks.length() {
    if block_under(blocks[i].path, target) {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn last_block_under(blocks : Array[MeasuredBlock], target : String) -> Int32? {
  let mut found : Int32? = None
  let mut i = 0
  while i < blocks.length() {
    if block_under(blocks[i].path, target) {
      found = Some(i)
    }
    i = i + 1
  }
  found
}

///| `is_void_tag` 目前只用于文档说明与后续真实后端的分支；这里显式引用一次，

///|
/// 避免「写了但没用」的告警在 `--deny-warn` 下阻断 CI。
pub fn void_tag_names() -> Array[String] {
  let out : Array[String] = []
  for n in ["img", "hr", "br"] {
    if is_void_tag(n) {
      out.push(n)
    }
  }
  out
}

///|
/// 内容层不变式：块的可见文字必须**完整且有序**地等于源文档可见文字。
///
/// 旧实现只要求「每个非空白字符在结果里至少出现同样多次」，于是
/// First/Middle/Last 删掉 Middle 仍通过，删光全部输出也通过（T3）。
/// 中间版本改成「每块文本是当前游标之后的连续子串」，能挡住错序与
/// 等高替换，但仍不检查**尾部遗漏**：删掉中段、删光输出照样通过。
///
/// 现在按完整内容核对：源侧用与度量侧相同的可见性规则生成期望串，
/// 输出侧按块顺序拼接；两边统一折叠空白后必须**逐字相等**。
/// 这一口径明确建模三类「源里没有、渲染才出现」的内容：
/// - 图片：`alt` 是它进入可见文本的唯一表示（`text_of` / `measure_one` 共用）；
/// - `<br>` / `<pre>` 换行：只作为内容分隔符，折叠为单个空格；
/// - 列表序号：不属于 `Block.text`，由 `list_ordered` / `list_index` 承载，
///   另按 `start` / `value` / `reversed` 从 DOM 独立重算后比对。
pub fn invariant_visible_text_preserved(
  doc : @xml.Element,
  blocks : Array[MeasuredBlock],
) -> Bool {
  let body = find_body(doc)
  // R6：两侧统一「块之间有边界」的规则。源码侧在块级子元素处插入边界
  // 标记，输出侧按块顺序用空格连接；缩进空白与缺失空白都不会误报，
  // 真正删段仍会失败。
  let expected = canonical_content(expected_visible_text(body))
  let mut joined = ""
  for b in blocks {
    if joined.length() > 0 {
      joined = joined + " "
    }
    joined = joined + b.block.text
  }
  if canonical_content(joined) != expected {
    return false
  }
  list_indices_preserved(body, blocks)
}

///|
/// 不变式专用的期望文本：与度量侧（`collect_leaf_blocks` / `collect_list` /
/// `measure_one`）**同构**，只在真正产生独立度量块的位置插入边界标记。
///
/// 旧实现在**所有**元素之后无条件追加 `BLOCK_MARK`，于是
/// `<p><em>hel</em>lo</p>` 的期望串变成 `hel lo`，与 `measure_one` 的
/// `hello` 不等，对合法章节误报不变式失败；表格单元格与多段 `figure` /
/// `table` 同样必然失败（REN-01）。现在：
/// - 作为叶子块被度量的元素（figure / svg / math / 无块子节点的块级元素）
///   整体取与 `measure_one` 同源的文本，内部不再插边界；
/// - 列表按条目与嵌套结构取边界；
/// - 其余元素逐子节点递归，只有块级与列表子节点前后才有边界。
fn expected_visible_text(el : @xml.Element) -> String {
  let mut out = ""
  for c in el.children {
    match c {
      @xml.EText(t) => out = out + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        if is_hidden_element(child) || is_ruby_annotation(child) {
          continue
        }
        if is_list_tag(child.tag) {
          out = out + BLOCK_MARK.to_string()
          out = out + expected_list_text(child)
          out = out + BLOCK_MARK.to_string()
        } else if is_leaf_block_element(child) {
          out = out + BLOCK_MARK.to_string()
          out = out + leaf_expected_text(child)
          out = out + BLOCK_MARK.to_string()
        } else {
          out = out + BLOCK_MARK.to_string()
          out = out + expected_visible_text(child)
          out = out + BLOCK_MARK.to_string()
        }
      }
    }
  }
  out
}

///|
/// 与 `collect_leaf_blocks` 的叶子判定保持一致：figure / svg / math 永远整体
/// 成块；其余块级元素在没有块子节点时才是叶子块。
fn is_leaf_block_element(el : @xml.Element) -> Bool {
  let t = @util.ascii_lower(@xml.local_name(el.tag))
  if t == "figure" || t == "svg" || t == "math" || t == "table" {
    return true
  }
  is_block_tag(el.tag) && !contains_block_child(el)
}

///|
/// 叶子块的期望文本，与 `measure_one` 逐分支同源。
fn leaf_expected_text(el : @xml.Element) -> String {
  let t = @util.ascii_lower(@xml.local_name(el.tag))
  if t == "img" || t == "svg" || is_svg_visual(t) {
    alt_text(el)
  } else if t == "hr" {
    ""
  } else if t == "pre" {
    raw_text(el)
  } else {
    text_of(el)
  }
}

///|
/// 列表的期望文本，与 `collect_list` 同构：每个 `li` 是一个带边界的条目，
/// 列表里的其它元素子节点按 `collect_leaf_blocks` 递归。
fn expected_list_text(list : @xml.Element) -> String {
  let mut out = ""
  for c in list.children {
    match c {
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        if is_hidden_element(child) {
          continue
        }
        if @util.ascii_lower(@xml.local_name(child.tag)) == "li" {
          out = out + BLOCK_MARK.to_string()
          out = out + expected_list_item_text(child)
          out = out + BLOCK_MARK.to_string()
        } else {
          out = out + BLOCK_MARK.to_string()
          out = out + expected_visible_text(child)
          out = out + BLOCK_MARK.to_string()
        }
      }
    }
  }
  out
}

///|
/// `li` 的期望文本，与 `emit_list_item` 同构：嵌套列表与块级子节点各自成段，
/// 内联子节点并入当前条目文本。
fn expected_list_item_text(li : @xml.Element) -> String {
  let mut out = ""
  for c in li.children {
    match c {
      @xml.EText(t) => out = out + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        if is_hidden_element(child) || is_ruby_annotation(child) {
          continue
        }
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if is_list_tag(child.tag) {
          out = out + BLOCK_MARK.to_string()
          out = out + expected_list_text(child)
          out = out + BLOCK_MARK.to_string()
        } else if tag == "br" {
          out = out + BR_MARK.to_string()
        } else if tag == "img" {
          out = out + alt_text(child)
        } else if is_block_tag(child.tag) {
          // `emit_list_item` 对块级子节点取 `text_of(child)` 作为独立续段。
          out = out + BLOCK_MARK.to_string()
          out = out + text_of(child)
          out = out + BLOCK_MARK.to_string()
        } else {
          out = out + text_of(child)
        }
      }
    }
  }
  out
}

///|
/// 块边界标记。它只在不变式内部使用，不进入 DOM 或输出文本。
const BLOCK_MARK : Char = '\u{fffe}'

///|
/// 空白统一折叠：`<br>`、`<pre>` 换行与块边界都只是内容分隔，不参与
/// 内容比对。「可见文字是否丢」与「硬换行是否保住」（`lines_of`）分别验收。
fn canonical_content(raw : String) -> String {
  let cs = @util.to_chars(raw)
  let out : Array[Char] = []
  let mut pending_space = false
  let mut i = 0
  while i < cs.length() {
    let c = cs[i]
    if c == BR_MARK || c == BLOCK_MARK || @util.is_xml_space(c) {
      pending_space = true
    } else {
      if pending_space {
        out.push(' ')
        pending_space = false
      }
      out.push(c)
    }
    i = i + 1
  }
  // 块边界标记会产生首尾空格；输出侧各块的文本已经裁过首尾，
  // 两侧统一裁掉，避免把缩进当成内容差异（R6）。
  @util.trim(@util.from_chars(out))
}

///|
/// 生成序号也要保真：`ol@start`、`li@value`、`reversed` 与嵌套层级都在
/// DOM 里，块侧只留 `list_ordered` / `list_index`。两边按同一顺序比对，
/// 序号被压平或复制时不能靠正文文字蒙混过去。
fn list_indices_preserved(
  body : @xml.Element,
  blocks : Array[MeasuredBlock],
) -> Bool {
  let want : Array[Int32] = []
  collect_list_indices(body, want)
  let got : Array[Int32] = []
  for b in blocks {
    // R8：`list_ordered` 已表示这段带编号；`ol start="-1"` 的 -1、0
    // 也是合法序号，不能再按 > 0 过滤。
    if b.block.list_ordered {
      got.push(b.block.list_index)
    }
  }
  if want.length() != got.length() {
    return false
  }
  let mut i = 0
  while i < want.length() {
    if want[i] != got[i] {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 按渲染器的 `collect_list` / `emit_list_item` 顺序重算应出现的序号。
/// 只有首个片段（`emit_list_item` 的 `seg == 0`）带标记，因此首段为空的
/// `li`（只有嵌套列表）不登记序号。
fn collect_list_indices(el : @xml.Element, out : Array[Int32]) -> Unit {
  if is_hidden_element(el) {
    return
  }
  let tag = @util.ascii_lower(@xml.local_name(el.tag))
  if tag == "ol" {
    let items : Array[@xml.Element] = []
    for c in el.children {
      match c {
        @xml.EElement(li) =>
          if @util.ascii_lower(@xml.local_name(li.tag)) == "li" {
            items.push(li)
          }
        @xml.EText(_) => ()
        @xml.EPi(_, _) => ()
      }
    }
    let reversed = @xml.attr_ci(el, "reversed") is Some(_)
    let fallback = if reversed { items.length() } else { 1 }
    let start = match @xml.attr_ci(el, "start") {
      Some(v) =>
        match @util.parse_int(@util.trim(v)) {
          Some(n) => n
          None => fallback
        }
      None => fallback
    }
    let mut item = start
    for li in items {
      if is_hidden_element(li) {
        continue
      }
      if list_first_segment_has_text(li) {
        let li_item = match @xml.attr_ci(li, "value") {
          Some(v) =>
            match @util.parse_int(@util.trim(v)) {
              Some(n) => n
              None => item
            }
          None => item
        }
        out.push(li_item)
        item = if reversed { li_item - 1 } else { li_item + 1 }
      }
      // R7：嵌套列表序号按文档顺序紧跟所属 li；实测块也是这样交错的。
      for c in li.children {
        match c {
          @xml.EElement(child) => collect_list_indices(child, out)
          @xml.EText(_) => ()
          @xml.EPi(_, _) => ()
        }
      }
    }
  }
  for c in el.children {
    match c {
      @xml.EElement(child) =>
        if @util.ascii_lower(@xml.local_name(child.tag)) != "li" {
          collect_list_indices(child, out)
        }
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
}

///|
/// 与 `emit_list_item` 的首段收集保持一致：遇到嵌套列表即停，
/// 图片取 alt、`<br>` 取硬换行占位符，隐藏子树跳过。
fn list_first_segment_has_text(li : @xml.Element) -> Bool {
  let mut buf = ""
  for c in li.children {
    match c {
      @xml.EText(t) => buf = buf + t
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        if is_hidden_element(child) || is_ruby_annotation(child) {
          continue
        }
        if is_list_tag(child.tag) {
          break
        }
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if tag == "br" {
          buf = buf + BR_MARK.to_string()
        } else if tag == "img" {
          buf = buf + alt_text(child)
        } else {
          buf = buf + text_of(child)
        }
      }
    }
  }
  @util.trim(normalize_ws(buf, false)).length() > 0
}

///|
/// 子节点切分结果：`collect_leaf_blocks`（Null 度量）与
/// `write_crater_children`（Crater 序列化）共用同一份切分，避免两套 pending
/// 累积逻辑漂移。`TextRun` 的字段是 `(起始子下标, 结束子下标, 起始元素序号,
/// 该段可见文本)`；`BlockChild` 是 `(子节点位置, 元素, 元素序号)`。
priv enum ChildSegment {
  TextRun(Int32, Int32, Int32, String)
  BlockChild(Int32, @xml.Element, Int32)
}

///|
fn partition_child_segments(el : @xml.Element) -> Array[ChildSegment] {
  let children = el.children
  let n = children.length()
  let out : Array[ChildSegment] = []
  let mut i = 0
  let mut elem_idx = 0
  let mut run_start = 0
  let mut run_elem_idx = 0
  let mut pending = ""
  while i < n {
    match children[i] {
      @xml.EPi(_, _) => i = i + 1
      @xml.EText(t) => {
        // 保留原始空白：相邻行内元素之间的空格只有留在 pending 里才不会
        // 把 "A B" 压成 "AB"；纯空白块在 flush_text 处自然被丢掉。
        pending = pending + t
        i = i + 1
      }
      @xml.EElement(child) => {
        let this_idx = elem_idx
        elem_idx = elem_idx + 1
        if is_hidden_element(child) || is_ruby_annotation(child) {
          // 不可见元素 / ruby 注音不产生文本、不切断 pending。
          i = i + 1
        } else if text_run_boundary(child) {
          if run_start < i {
            out.push(ChildSegment::TextRun(run_start, i, run_elem_idx, pending))
          }
          out.push(ChildSegment::BlockChild(i, child, this_idx))
          pending = ""
          i = i + 1
          run_start = i
          run_elem_idx = elem_idx
        } else {
          pending = pending + text_of(child)
          i = i + 1
        }
      }
    }
  }
  if run_start < n {
    out.push(ChildSegment::TextRun(run_start, n, run_elem_idx, pending))
  }
  out
}

///|
fn has_positive_extra(extras : Array[Double]) -> Bool {
  for e in extras {
    if e > 0.000001 {
      return true
    }
  }
  false
}

///|
/// 带逐字符额外宽度的折行路径（与 `lines_for_el` 的 ruby 分支共用）。
fn lines_in_with_extras(
  ctx : LineCtx,
  text : String,
  extras : Array[Double],
) -> Int32 {
  if text.length() == 0 {
    return 1
  }
  let cap = if ctx.opts.writing_mode == "vertical-rl" {
    if ctx.opts.viewport_height > 0.0 {
      ctx.opts.viewport_height
    } else {
      ctx.req_width
    }
  } else {
    ctx.req_width
  }
  @cjk.break_lines_with_extras(
    text,
    cap,
    advance_fn_of(ctx.metrics),
    extras,
    squeeze=ctx.opts.punctuation_squeeze,
  ).length()
}

///|
/// 按 `@util.trim` 的 XML 空白规则裁掉首尾字符，同时保持 extras 对齐。
fn trim_chars_with_extras(
  chars : Array[Char],
  extras : Array[Double],
) -> (Array[Char], Array[Double]) {
  let n = chars.length()
  let mut a = 0
  while a < n && @util.is_xml_space(chars[a]) {
    a = a + 1
  }
  let mut b = n
  while b > a && @util.is_xml_space(chars[b - 1]) {
    b = b - 1
  }
  let out_chars : Array[Char] = []
  let out_extras : Array[Double] = []
  let mut i = a
  while i < b {
    out_chars.push(chars[i])
    out_extras.push(if i < extras.length() { extras[i] } else { 0.0 })
    i = i + 1
  }
  (out_chars, out_extras)
}

///|
fn el_has_ruby_tag(el : @xml.Element) -> Bool {
  if is_hidden_element(el) || is_ruby_annotation(el) {
    return false
  }
  if @util.ascii_lower(@xml.local_name(el.tag)) == "ruby" {
    return true
  }
  for c in el.children {
    match c {
      @xml.EElement(child) => if el_has_ruby_tag(child) { return true }
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
  false
}

///|
fn slice_has_ruby_tag(
  children : Array[@xml.Node],
  start : Int32,
  end : Int32,
) -> Bool {
  let mut k = start
  while k < end {
    match children[k] {
      @xml.EElement(child) => if el_has_ruby_tag(child) { return true }
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
    k = k + 1
  }
  false
}

///|
/// 为 `#text[N]` 段收集与块文本逐字符对齐的 ruby 额外宽度。
fn collect_run_visible_chars(
  children : Array[@xml.Node],
  start : Int32,
  end : Int32,
  metrics : GlyphMetrics,
  ruby_scale : Double,
  chars : Array[Char],
  extras : Array[Double],
) -> Unit {
  let mut k = start
  while k < end {
    match children[k] {
      @xml.EPi(_, _) => ()
      @xml.EText(t) => append_visible_text(chars, Some(extras), t)
      @xml.EElement(child) =>
        if !is_hidden_element(child) && !is_ruby_annotation(child) {
          collect_element_visible_chars(
            child,
            Some((metrics, ruby_scale)),
            chars,
            Some(extras),
          )
        }
    }
    k = k + 1
  }
}
