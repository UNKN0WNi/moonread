/// 内核 JSON / 字符串门面。
///
/// 宿主只依赖本文件就能完成「字节 -> 书 -> 目录 / 章节分页 / 锚点落页」
/// 全流程，不需要自己再实现任何 EPUB 解析。所有输出都是确定性 JSON，
/// 可直接用于跨端一致性与 Python/桌面壳对账。

///|
/// 后端名与枚举的互转。未知名字报错，不默默退回 Null。
pub fn backend_from_name(name : String) -> Result[@render.Backend, String] {
  match @util.ascii_lower(@util.trim(name)) {
    "null" => Ok(@render.Null)
    "crater" => Ok(@render.Crater)
    other => Err("未知渲染后端 '" + other + "'，只支持 null / crater")
  }
}

///|
/// 从内存字节打开发书（EPUB / CBZ 共用解压适配）。
pub fn open_book_from_bytes(
  name : String,
  bytes : Bytes,
  cfg : @config.Config,
  rules : @rules.RuleSet,
  backend : @render.Backend,
) -> Result[Book, String] {
  open_book_from_bytes_budget(
    name,
    bytes,
    cfg,
    rules,
    backend,
    @zipio.DEFAULT_BUDGET_BYTES,
  )
}

///|
/// 带显式解压预算的字节打开入口。
pub fn open_book_from_bytes_budget(
  name : String,
  bytes : Bytes,
  cfg : @config.Config,
  rules : @rules.RuleSet,
  backend : @render.Backend,
  budget_bytes : Int32,
) -> Result[Book, String] {
  match @zipio.open_archive_from_bytes(name, bytes, budget_bytes) {
    Err(e) => Err("解压失败：" + e)
    Ok(report) => open_book(report.archive, cfg, rules, backend)
  }
}

///|
/// 全字符串入口：配置、规则与后端名都从文本传入，适合 FFI / WASM / 宿主脚本。
pub fn open_book_from_json(
  name : String,
  bytes : Bytes,
  config_json : String,
  rules_json : String,
  backend_name : String,
) -> Result[Book, String] {
  let cfg = match
    @config.from_json_text(
      if @util.trim(config_json).length() == 0 {
        "{}"
      } else {
        config_json
      },
    ) {
    Err(e) => return Err(e)
    Ok(c) => c
  }
  let rules = match
    @rules.load_rules(
      if @util.trim(rules_json).length() == 0 {
        "{\"version\":1,\"rules\":[]}"
      } else {
        rules_json
      },
    ) {
    Err(e) => return Err(e)
    Ok(r) => r
  }
  let backend = match backend_from_name(backend_name) {
    Err(e) => return Err(e)
    Ok(b) => b
  }
  open_book_from_bytes(name, bytes, cfg, rules, backend)
}

///|
/// WIT `open-book-report` 的无状态单函数门面：字节 + 配置/规则 JSON →
/// 整本书 JSON 报告（不把不可序列化的 `Book` 中间态暴露给宿主）。
pub fn book_report_from_json(
  name : String,
  bytes : Bytes,
  config_json : String,
  rules_json : String,
  backend_name : String,
) -> Result[String, String] {
  match
    open_book_from_json(name, bytes, config_json, rules_json, backend_name) {
    Err(e) => Err(e)
    Ok(b) => Ok(book_report_to_json(b))
  }
}

///|
/// 收集并预处理全书 CSS：解析相对 url、`@font-face`、缺失资源降级告警。
/// 返回（可交给 crater 的 CSS 数组, 告警）。供 Crater 后端与宿主复用。
pub fn css_bundle_for_book(b : Book) -> (Array[String], Array[String]) {
  let sheets : Array[String] = []
  let warnings : Array[String] = []
  for kv in @epub.read_all_css(b.epub) {
    let (rewritten, ws) = @resource.process_css(
      kv.1,
      kv.0,
      fn(p) { @container.has(b.epub.archive, p) },
      false,
    )
    sheets.push(rewritten)
    for w in ws {
      warnings.push(w)
    }
  }
  (sheets, warnings)
}

///|
/// 书的元数据 JSON。
pub fn book_metadata_to_json(b : Book) -> String {
  let md = b.epub.metadata
  let authors : Array[@jsonio.Json] = []
  for c in md.creators {
    authors.push(@jsonio.j_str(c.0))
  }
  let identifiers : Array[@jsonio.Json] = []
  for kv in md.identifiers {
    identifiers.push(@jsonio.j_str(kv.1))
  }
  let languages : Array[@jsonio.Json] = []
  for l in md.languages {
    languages.push(@jsonio.j_str(l))
  }
  @jsonio.encode(
    @jsonio.j_obj([
      ("title", @jsonio.j_str(md.title)),
      ("authors", @jsonio.j_arr(authors)),
      ("languages", @jsonio.j_arr(languages)),
      ("identifiers", @jsonio.j_arr(identifiers)),
      ("book_key", @jsonio.j_str(book_key(b))),
      ("package_version", @jsonio.j_str(b.epub.package_version)),
      ("chapter_count", @jsonio.j_int(chapter_count(b))),
      ("backend", @jsonio.j_str(@render.backend_name(b.backend))),
    ]),
  )
}

///|
fn toc_item_json(it : @toc.TocItem) -> @jsonio.Json {
  let children : Array[@jsonio.Json] = []
  for c in it.children {
    children.push(toc_item_json(c))
  }
  @jsonio.j_obj([
    ("label", @jsonio.j_str(it.label)),
    ("path", @jsonio.j_str(it.path)),
    ("fragment", @jsonio.j_str(it.fragment)),
    ("href", @jsonio.j_str(it.href)),
    ("level", @jsonio.j_int(it.level)),
    ("ordinal", @jsonio.j_int(it.ordinal)),
    ("hidden", @jsonio.j_bool(it.hidden)),
    ("is_group", @jsonio.j_bool(it.is_group)),
    ("children", @jsonio.j_arr(children)),
  ])
}

///|
/// 目录树 JSON：`source` + 嵌套 `items`（同时给出 depth-first 的扁平 `entries`，
/// 方便只消费一层的宿主）。
pub fn toc_to_json(b : Book) -> String {
  let items : Array[@jsonio.Json] = []
  for it in b.toc.items {
    items.push(toc_item_json(it))
  }
  let flat : Array[@jsonio.Json] = []
  for it in @toc.depth_first(b.toc.items) {
    let target = it.path +
      (if it.fragment.length() > 0 { "#" + it.fragment } else { "" })
    flat.push(
      @jsonio.j_obj([
        ("level", @jsonio.j_int(it.level)),
        ("label", @jsonio.j_str(it.label)),
        ("target", @jsonio.j_str(target)),
        ("path", @jsonio.j_str(it.path)),
        ("fragment", @jsonio.j_str(it.fragment)),
        ("hidden", @jsonio.j_bool(it.hidden)),
        ("is_group", @jsonio.j_bool(it.is_group)),
      ]),
    )
  }
  @jsonio.encode(
    @jsonio.j_obj([
      ("source", @jsonio.j_str(b.toc.source)),
      ("total_items", @jsonio.j_int(@toc.total_items(b.toc))),
      ("items", @jsonio.j_arr(items)),
      ("entries", @jsonio.j_arr(flat)),
    ]),
  )
}

///|
fn block_kind_name(k : @paginate.BlockKind) -> String {
  match k {
    @paginate.BKText => "text"
    @paginate.BKHeading => "heading"
    @paginate.BKImage => "image"
    @paginate.BKFigure => "figure"
    @paginate.BKList => "list"
    @paginate.BKTable => "table"
    @paginate.BKOther => "other"
  }
}

///|
/// 预计算的「块 -> 各页片段高度」索引：锚点/搜索命中定位时避免每次都
/// 全量遍历 pages/fragments（O(1) 建表 + 按块小列表查页）。
priv struct BlockPageIndex {
  pages : Map[String, Array[(Int32, Double)]]
  chars : Map[String, Int32]
}

///|
fn build_block_page_index(cp : ChapterPages) -> BlockPageIndex {
  let pages : Map[String, Array[(Int32, Double)]] = Map([])
  let chars : Map[String, Int32] = Map([])
  for b in cp.blocks {
    chars.set(b.id, @util.utf8_len(b.text))
  }
  let mut pi = 0
  while pi < cp.paginated.pages.length() {
    for f in cp.paginated.pages[pi].fragments {
      match pages.get(f.block_id) {
        Some(list) => list.push((pi, f.height))
        None => pages.set(f.block_id, [(pi, f.height)])
      }
    }
    pi = pi + 1
  }
  BlockPageIndex::{ pages, chars, }
}

///|
fn page_of_block_at_indexed(
  idx : BlockPageIndex,
  block_id : String,
  offset : Int32,
) -> Int32 {
  match idx.pages.get(block_id) {
    None => -1
    Some(list) =>
      if list.length() == 0 {
        -1
      } else {
        let mut total_height = 0.0
        for kv in list {
          total_height = total_height + kv.1
        }
        if total_height <= 0.0 {
          return list[0].0
        }
        let total_chars = match idx.chars.get(block_id) {
          Some(n) => n
          None => 0
        }
        if total_chars <= 0 {
          return list[0].0
        }
        // 页首偏移恰好落在上一页片段末端时不能算在上一页；段末收敛到末页。
        let want = if offset >= total_chars {
          total_height - 0.000001
        } else {
          offset.to_double() / total_chars.to_double() * total_height
        }
        let mut acc = 0.0
        for kv in list {
          acc = acc + kv.1
          if want < acc {
            return kv.0
          }
        }
        list[list.length() - 1].0
      }
  }
}

///|
fn anchor_offset_in_block_map(
  path_map : Map[String, @xml.Element],
  block_path : String,
  target : String,
) -> Int32 {
  match path_map.get(block_path) {
    Some(el) => {
      let (prefix, _) = prefix_before(el, target, block_path)
      @util.utf8_len(@util.collapse_ws(prefix))
    }
    None => 0
  }
}

///|
priv struct BlockCoverMap {
  exact : Map[String, String]
  prefix : Map[String, String]
}

///|
fn build_block_cover_map(cp : ChapterPages) -> BlockCoverMap {
  let exact : Map[String, String] = Map([])
  let prefix : Map[String, String] = Map([])
  for b in cp.blocks {
    exact.set(b.id, b.id)
    let cs = @util.to_chars(b.id)
    let mut i = 0
    while i < cs.length() {
      let mut j = i
      while j < cs.length() && cs[j] != '/' {
        j = j + 1
      }
      let key = @util.slice_string(b.id, 0, j)
      if prefix.get(key) is None {
        prefix.set(key, b.id)
      }
      i = j + 1
    }
  }
  BlockCoverMap::{ exact, prefix, }
}

///|
fn block_for_path_map(m : BlockCoverMap, target : String) -> String {
  // 目标本身是块（或块在目标容器内部）
  match m.prefix.get(target) {
    Some(id) => return id
    None => ()
  }
  // 目标是某块内部的后代（如 p[0] 内的 span 锚点）：向上找块祖先
  let cs = @util.to_chars(target)
  let mut end = cs.length()
  while end > 0 {
    let mut slash = end - 1
    while slash >= 0 && cs[slash] != '/' {
      slash = slash - 1
    }
    if slash < 0 {
      break
    }
    end = slash
    let key = @util.slice_string(target, 0, end)
    match m.exact.get(key) {
      Some(id) => return id
      None => ()
    }
  }
  ""
}

///|
fn page_of_target_indexed(
  cp : ChapterPages,
  all : Array[(String, @xml.Element)],
  path_map : Map[String, @xml.Element],
  covers : BlockCoverMap,
  index : BlockPageIndex,
  target : String,
) -> Int32 {
  let mut block_id = block_for_path_map(covers, target)
  if block_id.length() == 0 {
    block_id = block_after_path(cp, all, target)
  }
  if block_id.length() == 0 {
    return -1
  }
  let off = anchor_offset_in_block_map(path_map, block_id, target)
  page_of_block_at_indexed(index, block_id, off)
}

///|
/// 章内锚点（元素的 `id` / `a@name`）-> 页码（章内 0 起；-1 表示未落页）。
/// 单次遍历 DOM、预计算块页索引，避免每个锚点重复 O(n) 遍历。
pub fn anchors_to_json(cp : ChapterPages) -> @jsonio.Json {
  let entries : Array[@jsonio.Json] = []
  let seen : Array[String] = []
  let records : Array[(String, String)] = []
  let all : Array[(String, @xml.Element)] = []
  let path_map : Map[String, @xml.Element] = Map([])
  @xml.walk_paths(cp.doc, "", all)
  for kv in all {
    path_map.set(kv.0, kv.1)
    let mut found_id = ""
    match @xml.attr_ci(kv.1, "id") {
      Some(id) => if id.length() > 0 { found_id = id }
      None => ()
    }
    if found_id.length() == 0 && @xml.tag_is(kv.1, "a") {
      match @xml.attr_ci(kv.1, "name") {
        Some(name) => if name.length() > 0 { found_id = name }
        None => ()
      }
    }
    if found_id.length() > 0 {
      let mut dup = false
      for s in seen {
        if s == found_id {
          dup = true
        }
      }
      if !dup {
        seen.push(found_id)
        records.push((found_id, kv.0))
      }
    }
  }
  let index = build_block_page_index(cp)
  let covers = build_block_cover_map(cp)
  for rec in records {
    entries.push(
      @jsonio.j_obj([
        ("id", @jsonio.j_str(rec.0)),
        (
          "page",
          @jsonio.j_int(
            page_of_target_indexed(cp, all, path_map, covers, index, rec.1),
          ),
        ),
        ("dom_path", @jsonio.j_str(rec.1)),
      ]),
    )
  }
  @jsonio.j_arr(entries)
}

///|
/// `html` 字段的安全语义：**已清洗的静态 HTML**（无 script/style/主动元素、
/// 无 on* 事件属性、无 javascript:/可执行 data: URL）。宿主可以直接插入 DOM；
/// 需要原始 XHTML 源码请从归档读取，不通过本字段。
/// 序列化器采用与导出器一致的白名单：DROP 元素整棵丢弃，未知元素只保留子节点，
/// 属性按 allowlist 输出，SVG/MathML 去掉主动元素与危险 URL。
/// 注意：内联 `style` 属性只保证**脚本安全**（剔除 expression/behavior/
/// javascript:/危险 url），不保证**版式安全**——`position:fixed` 覆盖层、
/// 远程跟踪 `url(https://…)` 等仍可能保留；需要外壳隔离的宿主/导出器应在
/// 容器或导出阶段再做更严格的 CSS 白名单（如 `tools/render_html.py` 的
/// `sanitize_css`）。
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
fn html_drop_tag(tag : String) -> Bool {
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
fn svg_active_tag(tag : String) -> Bool {
  match tag {
    "script"
    | "handler"
    | "foreignobject"
    | "animate"
    | "animatetransform"
    | "animatecolor"
    | "animatemotion"
    | "set"
    | "discard"
    | "style"
    | "annotation-xml" => true
    _ => false
  }
}

///|
fn html_keep_tag(tag : String) -> Bool {
  match tag {
    "h1"
    | "h2"
    | "h3"
    | "h4"
    | "h5"
    | "h6"
    | "p"
    | "div"
    | "blockquote"
    | "pre"
    | "ul"
    | "ol"
    | "li"
    | "dl"
    | "dt"
    | "dd"
    | "table"
    | "caption"
    | "thead"
    | "tbody"
    | "tfoot"
    | "tr"
    | "td"
    | "th"
    | "figure"
    | "figcaption"
    | "hr"
    | "section"
    | "article"
    | "header"
    | "footer"
    | "aside"
    | "main"
    | "nav"
    | "a"
    | "em"
    | "strong"
    | "i"
    | "b"
    | "u"
    | "s"
    | "span"
    | "sup"
    | "sub"
    | "code"
    | "kbd"
    | "samp"
    | "mark"
    | "q"
    | "cite"
    | "abbr"
    | "time"
    | "small"
    | "big"
    | "ruby"
    | "rt"
    | "rp"
    | "bdi"
    | "bdo"
    | "br"
    | "img" => true
    _ => false
  }
}

///|
fn html_void_tag(tag : String) -> Bool {
  match tag {
    "br"
    | "hr"
    | "img"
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
fn strip_url_control_chars(url : String) -> String {
  let cs = @util.to_chars(url)
  let n = cs.length()
  let mut a = 0
  while a < n && @util.char_to_int(cs[a]) <= 0x20 {
    a = a + 1
  }
  let mut b = n
  while b > a && @util.char_to_int(cs[b - 1]) <= 0x20 {
    b = b - 1
  }
  let out = StringBuilder()
  let mut i = a
  while i < b {
    let c = cs[i]
    if c != '\t' && c != '\n' && c != '\r' {
      out.write_char(c)
    }
    i = i + 1
  }
  out.to_string()
}

///|
fn url_scheme(u : String) -> String {
  let cs = @util.to_chars(u)
  let mut i = 0
  while i < cs.length() {
    let c = cs[i]
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '-' ||
      c == '.'
    if !ok {
      break
    }
    i = i + 1
  }
  if i > 0 && i < cs.length() && cs[i] == ':' {
    @util.ascii_lower(@util.slice_string(u, 0, i + 1))
  } else {
    ""
  }
}

///|
fn safe_data_image(url : String) -> Bool {
  let lower = @util.ascii_lower(url)
  if !@util.starts_with(lower, "data:") {
    return false
  }
  let rest = @util.slice_string(lower, 5, @util.to_chars(lower).length())
  let head = match @util.index_of(rest, ",") {
    Some(i) => @util.slice_string(rest, 0, i)
    None => rest
  }
  let mime = match @util.index_of(head, ";") {
    Some(i) => @util.slice_string(head, 0, i)
    None => head
  }
  let m = @util.trim(mime)
  m == "image/png" ||
  m == "image/jpeg" ||
  m == "image/gif" ||
  m == "image/webp" ||
  m == "image/x-icon" ||
  m == "image/bmp"
}

///|
fn safe_url(url : String) -> Bool {
  let u = @util.ascii_lower(strip_url_control_chars(url))
  if u.length() == 0 || @util.starts_with(u, "#") {
    return true
  }
  if @util.starts_with(u, "data:") {
    return safe_data_image(u)
  }
  // 远程栅格图片是合法书籍内容（`https://` / `http://`），不执行脚本；
  // 其它带协议的 URL 仍拒绝。
  let scheme = url_scheme(u)
  if scheme == "http:" || scheme == "https:" {
    return true
  }
  if @util.contains(u, "://") || @util.starts_with(u, "//") {
    return false
  }
  let first = match @util.index_of(u, "/") {
    Some(i) => @util.slice_string(u, 0, i)
    None => u
  }
  !@util.contains(first, ":")
}

///|
fn safe_nav_href(href : String) -> String {
  let u = strip_url_control_chars(href)
  if u.length() == 0 {
    return ""
  }
  if @util.starts_with(u, "#") {
    return u
  }
  let scheme = url_scheme(u)
  if scheme.length() == 0 {
    return if @util.starts_with(u, "//") { "#" } else { u }
  }
  if scheme == "http:" || scheme == "https:" || scheme == "mailto:" {
    u
  } else {
    "#"
  }
}

///|
fn safe_attr_output_name(raw : String) -> String? {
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
  if @util.contains(low, ":") {
    return None
  }
  match low {
    "id"
    | "dir"
    | "class"
    | "start"
    | "value"
    | "colspan"
    | "rowspan"
    | "scope"
    | "reversed"
    | "title"
    | "datetime"
    | "aria-label"
    | "aria-hidden"
    | "role"
    | "headers"
    | "abbr"
    | "cite"
    | "style" => Some(low)
    _ => None
  }
}

///|
fn html_common_attrs(el : @xml.Element) -> String {
  let out = StringBuilder()
  let seen : Array[String] = []
  for kv in el.attrs {
    match safe_attr_output_name(kv.0) {
      Some(key) => {
        let mut dup = false
        for s in seen {
          if s == key {
            dup = true
          }
        }
        if !dup {
          let value = if key == "style" {
            sanitize_style_attr(kv.1)
          } else {
            kv.1
          }
          if key == "style" && value.length() == 0 {
            continue
          }
          seen.push(key)
          out.write_string(" ")
          out.write_string(key)
          out.write_string("=\"")
          out.write_string(html_escape_attr(value))
          out.write_string("\"")
        }
      }
      None => ()
    }
  }
  out.to_string()
}

///|
fn serialize_svg_element(el : @xml.Element) -> String {
  let tag = @util.ascii_lower(@xml.local_name(el.tag))
  if svg_active_tag(tag) {
    return ""
  }
  let out = StringBuilder()
  out.write_string("<")
  out.write_string(tag)
  for kv in el.attrs {
    let raw = @util.ascii_lower(kv.0)
    if @util.starts_with(raw, "xmlns") || @util.starts_with(raw, "on") {
      continue
    }
    if raw == "style" {
      let v = sanitize_style_attr(kv.1)
      if v.length() > 0 {
        out.write_string(" style=\"")
        out.write_string(html_escape_attr(v))
        out.write_string("\"")
      }
      continue
    }
    if raw == "href" || raw == "src" || @util.ends_with(raw, ":href") {
      if safe_url(kv.1) {
        let key = if @util.ends_with(raw, ":href") || raw == "href" {
          "href"
        } else {
          "src"
        }
        out.write_string(" ")
        out.write_string(key)
        out.write_string("=\"")
        out.write_string(html_escape_attr(kv.1))
        out.write_string("\"")
      }
      continue
    }
    if @util.contains(raw, ":") {
      continue
    }
    out.write_string(" ")
    out.write_string(@xml.local_name(kv.0))
    out.write_string("=\"")
    out.write_string(html_escape_attr(kv.1))
    out.write_string("\"")
  }
  out.write_string(">")
  for c in el.children {
    match c {
      @xml.EText(t) => out.write_string(html_escape_text(t))
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => out.write_string(serialize_svg_element(child))
    }
  }
  out.write_string("</")
  out.write_string(tag)
  out.write_string(">")
  out.to_string()
}

///|
fn serialize_html_children(el : @xml.Element) -> String {
  let out = StringBuilder()
  for c in el.children {
    match c {
      @xml.EText(t) => out.write_string(html_escape_text(t))
      @xml.EPi(_, _) => ()
      @xml.EElement(e) => out.write_string(serialize_element(e))
    }
  }
  out.to_string()
}

///|
fn serialize_element(el : @xml.Element) -> String {
  let tag = @util.ascii_lower(@xml.local_name(el.tag))
  if html_drop_tag(tag) || svg_active_tag(tag) {
    return ""
  }
  if tag == "svg" || tag == "math" {
    return serialize_svg_element(el)
  }
  if !html_keep_tag(tag) {
    // 未知/不允许的标签不输出标签本身，只保留已清洗的子节点
    return serialize_html_children(el)
  }
  let out = StringBuilder()
  out.write_string("<")
  out.write_string(tag)
  out.write_string(html_common_attrs(el))
  if tag == "a" {
    match @xml.attr_ci(el, "href") {
      Some(h) => {
        let mut s = safe_nav_href(h)
        if s.length() == 0 {
          s = "#"
        }
        out.write_string(" href=\"")
        out.write_string(html_escape_attr(s))
        out.write_string("\"")
      }
      None => ()
    }
  } else if tag == "img" {
    match @xml.attr_ci(el, "alt") {
      Some(a) => {
        out.write_string(" alt=\"")
        out.write_string(html_escape_attr(a))
        out.write_string("\"")
      }
      None => ()
    }
    match @xml.attr_ci(el, "src") {
      Some(src) =>
        if safe_url(src) {
          out.write_string(" src=\"")
          out.write_string(html_escape_attr(src))
          out.write_string("\"")
        }
      None => ()
    }
  }
  out.write_string(">")
  if html_void_tag(tag) {
    return out.to_string()
  }
  out.write_string(serialize_html_children(el))
  out.write_string("</")
  out.write_string(tag)
  out.write_string(">")
  out.to_string()
}

///|
fn serialize_inner(el : @xml.Element) -> String {
  serialize_html_children(el)
}

///|
fn body_html_of(doc : @xml.Element) -> String {
  match @xml.find_descendant(doc, "body") {
    Some(body) => serialize_inner(body)
    None => serialize_inner(doc)
  }
}

///|
fn doc_lang_dir(doc : @xml.Element) -> (String, String) {
  let lang = @xml.attr_or_empty(doc, "lang")
  let dir = @xml.attr_or_empty(doc, "dir")
  (lang, dir)
}

///|
/// 一章分页结果 JSON：正文文本、块、页、片段、页眉页脚、锚点落页与诊断。
pub fn chapter_pages_to_json(cp : ChapterPages) -> String {
  let blocks : Array[@jsonio.Json] = []
  for b in cp.blocks {
    blocks.push(
      @jsonio.j_obj([
        ("id", @jsonio.j_str(b.id)),
        ("text", @jsonio.j_str(b.text)),
        ("kind", @jsonio.j_str(block_kind_name(b.kind))),
        ("lines", @jsonio.j_int(b.lines)),
        ("height", @jsonio.JNum(b.height)),
        ("splittable", @jsonio.j_bool(b.splittable)),
      ]),
    )
  }
  let pages : Array[@jsonio.Json] = []
  for pg in cp.paginated.pages {
    let frags : Array[@jsonio.Json] = []
    for f in pg.fragments {
      frags.push(
        @jsonio.j_obj([
          ("block_id", @jsonio.j_str(f.block_id)),
          ("kind", @jsonio.j_str(block_kind_name(f.kind))),
          ("y", @jsonio.JNum(f.y)),
          ("height", @jsonio.JNum(f.height)),
          ("continues", @jsonio.j_bool(f.continues)),
          ("is_continuation", @jsonio.j_bool(f.is_continuation)),
          ("seq", @jsonio.j_int(f.seq)),
          ("column", @jsonio.j_int(f.column)),
        ]),
      )
    }
    pages.push(
      @jsonio.j_obj([
        ("index", @jsonio.j_int(pg.index)),
        ("used", @jsonio.JNum(pg.used)),
        ("fragments", @jsonio.j_arr(frags)),
      ]),
    )
  }
  let headers : Array[@jsonio.Json] = []
  for h in cp.headers {
    headers.push(@jsonio.j_str(h))
  }
  let footers : Array[@jsonio.Json] = []
  for f in cp.footers {
    footers.push(@jsonio.j_str(f))
  }
  let diags : Array[@jsonio.Json] = []
  for d in cp.diagnostics {
    let kind = match d.kind {
      Defect => "defect"
      Recovery => "recovery"
      Effect => "effect"
      Info => "info"
    }
    diags.push(
      @jsonio.j_obj([
        ("kind", @jsonio.j_str(kind)),
        ("message", @jsonio.j_str(d.message)),
      ]),
    )
  }
  // 块文本用换行分隔，避免相邻块单词粘连（如 Read + Example）
  let mut text = ""
  for b in cp.blocks {
    if b.text.length() > 0 {
      if text.length() > 0 {
        text = text + "\n"
      }
      text = text + b.text
    }
  }
  let (lang, dir) = doc_lang_dir(cp.doc)
  @jsonio.encode(
    @jsonio.j_obj([
      ("chapter_index", @jsonio.j_int(cp.chapter_index)),
      ("chapter_path", @jsonio.j_str(cp.chapter_path)),
      ("title", @jsonio.j_str(cp.title)),
      ("text", @jsonio.j_str(text)),
      ("html", @jsonio.j_str(body_html_of(cp.doc))),
      ("chapter_css", @jsonio.j_str(cp.chapter_css)),
      ("lang", @jsonio.j_str(lang)),
      ("dir", @jsonio.j_str(dir)),
      ("page_count", @jsonio.j_int(cp.paginated.pages.length())),
      ("blocks", @jsonio.j_arr(blocks)),
      ("pages", @jsonio.j_arr(pages)),
      ("headers", @jsonio.j_arr(headers)),
      ("footers", @jsonio.j_arr(footers)),
      ("anchors", anchors_to_json(cp)),
      ("diagnostics", @jsonio.j_arr(diags)),
    ]),
  )
}

///|
/// 整本书报告 JSON：元数据 + 目录 + 逐章分页（含锚点落页）。
/// 某章失败时该章记录 `error` 字段，不影响其余章节。
pub fn book_report_to_json(b : Book) -> String {
  let md = json_of_text(book_metadata_to_json(b))
  let toc = json_of_text(toc_to_json(b))
  let chapters_arr : Array[@jsonio.Json] = []
  let n = chapter_count(b)
  let mut i = 0
  while i < n {
    match render_chapter(b, i) {
      Ok(cp) => chapters_arr.push(json_of_text(chapter_pages_to_json(cp)))
      Err(e) =>
        chapters_arr.push(
          @jsonio.j_obj([
            ("chapter_index", @jsonio.j_int(i)),
            ("chapter_path", @jsonio.j_str(chapters(b)[i])),
            ("error", @jsonio.j_str(e)),
          ]),
        )
    }
    i = i + 1
  }
  let css_arr : Array[@jsonio.Json] = []
  for kv in @epub.read_all_css(b.epub) {
    css_arr.push(
      @jsonio.j_obj([
        ("path", @jsonio.j_str(kv.0)),
        ("text", @jsonio.j_str(kv.1)),
      ]),
    )
  }
  @jsonio.encode(
    @jsonio.j_obj([
      ("metadata", md),
      ("toc", toc),
      ("chapters", @jsonio.j_arr(chapters_arr)),
      ("css", @jsonio.j_arr(css_arr)),
      (
        "warnings",
        @jsonio.j_obj([
          ("epub", j_str_array(b.epub.warnings)),
          ("toc", j_str_array(b.toc.warnings)),
        ]),
      ),
    ]),
  )
}

///|
fn json_of_text(text : String) -> @jsonio.Json {
  match @jsonio.parse(text) {
    Ok(v) => v
    Err(_) => @jsonio.JNull
  }
}

///|
fn j_str_array(xs : Array[String]) -> @jsonio.Json {
  let out : Array[@jsonio.Json] = []
  for x in xs {
    out.push(@jsonio.j_str(x))
  }
  @jsonio.j_arr(out)
}

///|
/// 用户批注门面（与 rules 的 annotate 规则动作区分）。
pub fn new_annotations(book_key : String) -> @annotation.Store {
  @annotation.new_store(book_key)
}

///|
pub fn add_annotation(
  store : @annotation.Store,
  chapter_path : String,
  block_path : String,
  start_offset : Int32,
  end_offset : Int32,
  color : String,
  note : String,
  created : String,
) -> Int32 {
  @annotation.add(
    store, chapter_path, block_path, start_offset, end_offset, color, note, created,
  )
}

///|
pub fn annotations(store : @annotation.Store) -> Array[@annotation.Annotation] {
  store.items
}

///|
pub fn remove_annotation(
  store : @annotation.Store,
  id : Int32,
) -> (@annotation.Store, Bool) {
  @annotation.remove(store, id)
}

///|
pub fn annotations_to_json(store : @annotation.Store) -> String {
  @annotation.to_json_text(store)
}

///|
pub fn annotations_from_json(
  text : String,
) -> Result[@annotation.Store, String] {
  @annotation.from_json_text(text)
}

///|
/// 批注当前落在哪一页（重排后由块路径 + 偏移重新换算；不匹配章返回 -1）。
pub fn annotation_page(cp : ChapterPages, a : @annotation.Annotation) -> Int32 {
  if cp.chapter_path != a.chapter_path {
    return -1
  }
  page_of_block_at(cp, a.block_path, a.start_offset)
}

///|
/// 进度序列化别名（实际实现仍在 `src/paginator`，门面统一出口）。
pub fn progress_to_json(p : @paginator.Progress) -> String {
  @paginator.progress_to_json(p)
}

///|
pub fn progress_from_json(text : String) -> Result[@paginator.Progress, String] {
  @paginator.progress_from_json(text)
}

///|
/// 剥离内联 style 中的 CSS 注释（不碰字符串）。
fn strip_inline_style_comments(s : String) -> String {
  let cs = @util.to_chars(s)
  let out = StringBuilder()
  let mut i = 0
  let mut quote : Char? = None
  while i < cs.length() {
    let c = cs[i]
    match quote {
      Some(q) =>
        if c == '\\' && i + 1 < cs.length() {
          out.write_char(c)
          out.write_char(cs[i + 1])
          i = i + 2
        } else {
          out.write_char(c)
          i = i + 1
          if c == q {
            quote = None
          }
        }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
          out.write_char(c)
          i = i + 1
        } else if c == '/' && i + 1 < cs.length() && cs[i + 1] == '*' {
          i = i + 2
          while i + 1 < cs.length() && !(cs[i] == '*' && cs[i + 1] == '/') {
            i = i + 1
          }
          i = i + 2
        } else {
          out.write_char(c)
          i = i + 1
        }
    }
  }
  out.to_string()
}

///|
/// 按分号拆内联声明（引号与括号内的分号不拆）。
fn split_inline_style_decls(text : String) -> Array[String] {
  let cs = @util.to_chars(text)
  let out : Array[String] = []
  let buf : Array[Char] = []
  let mut i = 0
  let mut quote : Char? = None
  let mut paren = 0
  while i < cs.length() {
    let c = cs[i]
    match quote {
      Some(q) => {
        buf.push(c)
        if c == '\\' && i + 1 < cs.length() {
          buf.push(cs[i + 1])
          i = i + 2
          continue
        }
        if c == q {
          quote = None
        }
      }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
          buf.push(c)
        } else if c == '(' {
          paren = paren + 1
          buf.push(c)
        } else if c == ')' {
          if paren > 0 {
            paren = paren - 1
          }
          buf.push(c)
        } else if c == ';' && paren == 0 {
          out.push(@util.from_chars(buf))
          buf.clear()
        } else {
          buf.push(c)
        }
    }
    i = i + 1
  }
  out.push(@util.from_chars(buf))
  out
}

///|
fn style_prop_is_script(prop : String) -> Bool {
  prop == "behavior" ||
  prop == "-ms-behavior" ||
  prop == "-moz-binding" ||
  prop == "-webkit-binding" ||
  prop == "binding" ||
  prop == "expression"
}

///|
/// 内联 style 值里的 `url(...)` 必须通过 `safe_url`（不执行脚本、不放过危险 data）。
fn style_value_urls_safe(value : String) -> Bool {
  let cs = @util.to_chars(value)
  let n = cs.length()
  let mut i = 0
  while i < n {
    let prev = if i > 0 { cs[i - 1] } else { ' ' }
    let prev_is_ident = (prev >= 'a' && prev <= 'z') ||
      (prev >= 'A' && prev <= 'Z') ||
      (prev >= '0' && prev <= '9')
    if i + 3 < n &&
      (cs[i] == 'u' || cs[i] == 'U') &&
      (cs[i + 1] == 'r' || cs[i + 1] == 'R') &&
      (cs[i + 2] == 'l' || cs[i + 2] == 'L') &&
      cs[i + 3] == '(' &&
      !prev_is_ident {
      let mut j = i + 4
      while j < n && (cs[j] == ' ' || cs[j] == '\t') {
        j = j + 1
      }
      let mut quote : Char? = None
      if j < n && (cs[j] == '"' || cs[j] == '\'') {
        quote = Some(cs[j])
        j = j + 1
      }
      let start = j
      while j < n {
        let c = cs[j]
        match quote {
          Some(q) => {
            if c == '\\' && j + 1 < n {
              j = j + 2
              continue
            }
            if c == q {
              break
            }
          }
          None => if c == ')' { break }
        }
        j = j + 1
      }
      let raw = @util.from_chars(@util.slice_chars(cs, start, j))
      let url = @util.trim(raw)
      if url.length() > 0 && !safe_url(url) {
        return false
      }
      if j < n && quote is Some(_) {
        while j < n && cs[j] != ')' {
          j = j + 1
        }
      }
      i = j + 1
      continue
    }
    i = i + 1
  }
  true
}

///|
/// 清洗内联 `style` 属性：去掉脚本式属性/表达式/危险 URL，保留常规排版声明。
/// 只保证脚本安全，不保证版式安全（见 `chapter_pages_to_json` 的 html 契约）。
fn sanitize_style_attr(raw : String) -> String {
  let cleaned = strip_inline_style_comments(raw)
  let kept : Array[String] = []
  for decl in split_inline_style_decls(cleaned) {
    let d = @util.trim(decl)
    if d.length() == 0 {
      continue
    }
    match @util.index_of(d, ":") {
      None => ()
      Some(ci) => {
        let d_chars = @util.to_chars(d)
        let prop_raw = @util.slice_string(d, 0, ci)
        let val_raw = @util.slice_string(d, ci + 1, d_chars.length())
        let prop = @util.ascii_lower(
          @util.trim(css_decode_escapes_for_check(prop_raw)),
        )
        let value = @util.trim(val_raw)
        if prop.length() > 0 && value.length() > 0 {
          if style_prop_is_script(prop) {
            continue
          }
          let decoded_value = css_decode_escapes_for_check(value)
          let low = @util.ascii_lower(decoded_value)
          if @util.contains(low, "expression(") ||
            @util.contains(low, "expression (") ||
            @util.contains(low, "javascript:") ||
            @util.contains(low, "@import") {
            continue
          }
          if style_value_urls_safe(decoded_value) {
            kept.push(prop + ":" + value)
          }
        }
      }
    }
  }
  let out = StringBuilder()
  let mut k = 0
  while k < kept.length() {
    if k > 0 {
      out.write_char(';')
    }
    out.write_string(kept[k])
    k = k + 1
  }
  out.to_string()
}

///|
fn style_hex_digit(c : Char) -> Bool {
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

///|
fn style_hex_value(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    @util.char_to_int(c) - @util.char_to_int('0')
  } else if c >= 'a' && c <= 'f' {
    @util.char_to_int(c) - @util.char_to_int('a') + 10
  } else {
    @util.char_to_int(c) - @util.char_to_int('A') + 10
  }
}

///|
/// 为安全检测解码 CSS 转义（输出仍保留原写法）。
fn css_decode_escapes_for_check(s : String) -> String {
  let cs = @util.to_chars(s)
  let out = StringBuilder()
  let mut i = 0
  while i < cs.length() {
    let c = cs[i]
    if c == '\\' && i + 1 < cs.length() {
      let mut j = i + 1
      if style_hex_digit(cs[j]) {
        let mut cp = 0
        let mut count = 0
        while j < cs.length() && count < 6 && style_hex_digit(cs[j]) {
          cp = cp * 16 + style_hex_value(cs[j])
          j = j + 1
          count = count + 1
        }
        if j < cs.length() &&
          (
            cs[j] == ' ' ||
            cs[j] == '\t' ||
            cs[j] == '\n' ||
            cs[j] == '\r' ||
            cs[j] == '\u{000C}'
          ) {
          j = j + 1
        }
        match @util.codepoint_to_char(cp) {
          Some(ch) => out.write_char(ch)
          None => out.write_char('\u{FFFD}')
        }
        i = j
      } else if cs[j] == '\n' {
        i = j + 1
      } else {
        out.write_char(cs[j])
        i = j + 1
      }
    } else {
      out.write_char(c)
      i = i + 1
    }
  }
  out.to_string()
}

// ---------------- JSON 进 / JSON 出薄包装（WIT / FFI 对齐） ----------------

///|
/// `bookmarks-new`：返回空书签存储的严格 JSON。
pub fn bookmarks_new_json(book_key : String) -> String {
  bookmarks_to_json(new_bookmarks(book_key))
}

///|
/// `bookmarks-add`：store-json 进、store-json 出。
pub fn bookmarks_add_json(
  store_json : String,
  label : String,
  note : String,
  chapter : Int32,
  page : Int32,
  total_pages : Int32,
  anchor : String,
  offset : Int32,
  created : String,
) -> Result[String, String] {
  // 与 bookmarks_from_json 的负数校验对称：坏下标一旦写进存档，整份 store
  // 会因 from_json 拒绝而自锁（连 remove 都无法读回）。
  if chapter < 0 || page < 0 || total_pages < 0 || offset < 0 {
    return Err(
      "书签定位参数必须是非负整数（chapter/page/total_pages/offset）",
    )
  }
  let store = match bookmarks_from_json(store_json) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  let loc = @paginator.locator_at_offset(
    chapter, page, total_pages, anchor, offset,
  )
  let id = add_bookmark(store, label, note, loc, created)
  if id < 0 {
    return Err("书签编号空间耗尽，无法新增")
  }
  Ok(bookmarks_to_json(store))
}

///|
/// `bookmarks-remove`：store-json 进、store-json 出；id 不存在时保持幂等。
pub fn bookmarks_remove_json(
  store_json : String,
  id : Int32,
) -> Result[String, String] {
  let store = match bookmarks_from_json(store_json) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  let (next, _hit) = remove_bookmark(store, id)
  Ok(bookmarks_to_json(next))
}

///|
/// `annotations-new`：返回空批注存储的严格 JSON。
pub fn annotations_new_json(book_key : String) -> String {
  annotations_to_json(new_annotations(book_key))
}

///|
/// `annotations-add`：store-json 进、store-json 出。
pub fn annotations_add_json(
  store_json : String,
  chapter_path : String,
  block_path : String,
  start_offset : Int32,
  end_offset : Int32,
  color : String,
  note : String,
  created : String,
) -> Result[String, String] {
  let store = match annotations_from_json(store_json) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  let id = add_annotation(
    store, chapter_path, block_path, start_offset, end_offset, color, note, created,
  )
  if id < 0 {
    return Err("批注参数非法（路径为空或偏移越界）")
  }
  Ok(annotations_to_json(store))
}

///|
/// `annotations-remove`：store-json 进、store-json 出；id 不存在时保持幂等。
pub fn annotations_remove_json(
  store_json : String,
  id : Int32,
) -> Result[String, String] {
  let store = match annotations_from_json(store_json) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  let (next, _hit) = remove_annotation(store, id)
  Ok(annotations_to_json(next))
}

///|
/// `progress-describe`：进度 JSON 解析校验后返回人类可读位置文本。
pub fn progress_describe_json(text : String) -> Result[String, String] {
  match progress_from_json(text) {
    Err(e) => Err(e)
    Ok(p) => Ok(@paginator.describe(p))
  }
}
