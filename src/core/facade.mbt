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
/// 章内锚点（元素的 `id` / `a@name`）-> 页码（章内 0 起；-1 表示未落页）。
pub fn anchors_to_json(cp : ChapterPages) -> @jsonio.Json {
  let entries : Array[@jsonio.Json] = []
  let seen : Array[String] = []
  let all : Array[(String, @xml.Element)] = []
  @xml.walk_paths(cp.doc, "", all)
  for kv in all {
    match @xml.attr_ci(kv.1, "id") {
      Some(id) =>
        if id.length() > 0 {
          let mut dup = false
          for s in seen {
            if s == id {
              dup = true
            }
          }
          if !dup {
            seen.push(id)
            entries.push(
              @jsonio.j_obj([
                ("id", @jsonio.j_str(id)),
                ("page", @jsonio.j_int(page_of_anchor(cp, id))),
                ("dom_path", @jsonio.j_str(kv.0)),
              ]),
            )
          }
        }
      None => ()
    }
  }
  @jsonio.j_arr(entries)
}

///|
/// 把 DOM 子树序列回 HTML（用于单文件阅读器导出）。只做转义与属性输出，
/// 不改变节点顺序；`<script>` / `<style>` 原样保留文本。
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
fn void_html_tag(tag : String) -> Bool {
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
fn serialize_element(el : @xml.Element) -> String {
  let tag = @xml.local_name(el.tag)
  let out = StringBuilder()
  out.write_string("<")
  out.write_string(tag)
  for kv in el.attrs {
    // 去掉命名空间声明与 xml: 前缀在 HTML 中不必要但保留无害
    out.write_string(" ")
    out.write_string(@xml.local_name(kv.0))
    out.write_string("=\"")
    out.write_string(html_escape_attr(kv.1))
    out.write_string("\"")
  }
  out.write_string(">")
  if void_html_tag(tag) {
    return out.to_string()
  }
  if @util.ascii_lower(tag) == "script" || @util.ascii_lower(tag) == "style" {
    for c in el.children {
      match c {
        @xml.EText(t) => out.write_string(t)
        @xml.EElement(e) => out.write_string(serialize_element(e))
        @xml.EPi(_, _) => ()
      }
    }
  } else {
    out.write_string(serialize_inner(el))
  }
  out.write_string("</")
  out.write_string(tag)
  out.write_string(">")
  out.to_string()
}

///|
fn serialize_inner(el : @xml.Element) -> String {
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
  let mut text = ""
  for b in cp.blocks {
    text = text + b.text
  }
  let (lang, dir) = doc_lang_dir(cp.doc)
  @jsonio.encode(
    @jsonio.j_obj([
      ("chapter_index", @jsonio.j_int(cp.chapter_index)),
      ("chapter_path", @jsonio.j_str(cp.chapter_path)),
      ("title", @jsonio.j_str(cp.title)),
      ("text", @jsonio.j_str(text)),
      ("html", @jsonio.j_str(body_html_of(cp.doc))),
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
