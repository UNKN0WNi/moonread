/// `moonread-core`：可嵌入内核门面。
///
/// 本文件是 L1→L7 数据流的**唯一编排点**：
///
/// ```text
/// Archive -> epub.open -> EpubBook
///                         -> toc.from_book
/// 章节 XHTML -> xml.parse -> rules.apply_rules -> render.measure
///                                                  -> paginate.paginate
///                                                  -> 页眉页脚 / 定位
/// ```
///
/// 依赖方向自查：core 依赖 L2 + L3 + L4，**不被它们依赖**；
/// 本包不 import 任何 UI 框架，因此可以整体编成单个 wasm 供宿主嵌入。

///|
/// 打开后的书本。不可变：所有翻页操作返回新的 `Reader`。
#derive(Debug, Eq)
pub(all) struct Book {
  epub : @epub.EpubBook
  toc : @toc.Toc
  config : @config.Config
  rules : @rules.RuleSet
  backend : @render.Backend
  /// 最近一次分页的章号与页数（R11）。**只缓存页数**，不缓存 DOM 与
  /// 告警数组，所以不会把可变内容带出去。
  pages_hint : PageHint
}

///|
/// 分页页数缓存（单条）。
///
/// `step` 每前进一步都要知道「当前章有几页」，而算页数在过去等于把整章
/// 重新解析、重排、分页一遍——2000 字的章按一次键就是几十毫秒（R11）。
/// 页数只由（书, 章, 布局配置）决定，书与配置不变就可以直接复用。
/// 布局配置随 `Book` 走，所以只要用同一个 `Book` 实例就不会串味。
#derive(Debug, Eq)
pub(all) struct PageHint {
  /// 缓存的章号；`valid = false` 时无意义。
  mut chapter : Int32
  mut count : Int32
  mut valid : Bool
  /// 实际发生的整章分页次数与命中次数，供宿主观察成本（也用于回归测试）。
  mut renders : Int32
  mut hits : Int32
  /// 产生该缓存的布局输入（N2）。`Book` 可用结构体更新复制，`pages_hint`
  /// 作为 mut 对象会被两个副本共享；只按章号命中就会把 12 pt 的页数
  /// 当成 24 pt 的页数。把输入一并记下，配置/后端/规则任一变化即失效。
  mut config : @config.Config
  mut backend : @render.Backend
  mut rules : @rules.RuleSet
  /// 跨章页数缓存：step 一次大位移会跨越多章，单条 hint 会让每章都
  /// 重新整章分页。条目数由章数约束，输入变化时在 pages_in_chapter 清空。
  mut counts : Array[(Int32, Int32)]
}

///|
fn new_page_hint(
  cfg : @config.Config,
  backend : @render.Backend,
  rules : @rules.RuleSet,
) -> PageHint {
  PageHint::{
    chapter: -1,
    count: 0,
    valid: false,
    renders: 0,
    hits: 0,
    config: cfg,
    backend,
    rules,
    counts: [],
  }
}

///|
/// 更换阅读配置的公开入口。它会给出**独立的**页数缓存，
/// 不与原 `Book` 共享 mut 状态；直接用结构体更新语法改配置也会被
/// `pages_in_chapter` 的输入核对挡住，不会命中旧页数（N2）。
pub fn with_config(b : Book, cfg : @config.Config) -> Book {
  Book::{
    ..b,
    config: cfg,
    pages_hint: new_page_hint(cfg, b.backend, b.rules),
  }
}

///|
/// （整章分页次数, 缓存命中次数）。同一章内连续翻页时前者不应增长。
pub fn pagination_stats(b : Book) -> (Int32, Int32) {
  (b.pages_hint.renders, b.pages_hint.hits)
}

///|
/// 书签门面：报告指出 bookmark 模块此前只有测试在用，README 宣称的
/// 「书签」能力不在 core API 上。这里把 Store 的增删改查与序列化
/// 原样接到统一入口；落盘仍由宿主负责，内核不碰文件系统。
pub fn new_bookmarks(book_key : String) -> @bookmark.Store {
  @bookmark.new_store(book_key)
}

///|
pub fn add_bookmark(
  store : @bookmark.Store,
  label : String,
  note : String,
  locator : @paginator.Locator,
  created : String,
) -> Int32 {
  @bookmark.add(store, label, note, locator, created)
}

///|
pub fn bookmarks(store : @bookmark.Store) -> Array[@bookmark.Bookmark] {
  store.items
}

///|
pub fn remove_bookmark(
  store : @bookmark.Store,
  id : Int32,
) -> (@bookmark.Store, Bool) {
  @bookmark.remove(store, id)
}

///|
pub fn bookmarks_to_json(store : @bookmark.Store) -> String {
  @bookmark.to_json_text(store)
}

///|
pub fn bookmarks_from_json(text : String) -> Result[@bookmark.Store, String] {
  @bookmark.from_json_text(text)
}

///|
/// 诊断种类。宿主据此区分「内核缺陷」和「正常降级/效果」，不必去解析中文文案。
#derive(Debug, Eq)
pub(all) enum DiagnosticKind {
  /// 不变式失败等内核缺陷，应附带书与配置上报。
  Defect
  /// 输入脏但已恢复，书仍可读。
  Recovery
  /// annotate / redirect 等规则命中后的正常效果。
  Effect
  /// 一般提示（如规则未命中）。
  Info
}

///|
#derive(Debug, Eq)
pub(all) struct Diagnostic {
  kind : DiagnosticKind
  message : String
}

///|
fn push_diagnostic(
  warnings : Array[String],
  diagnostics : Array[Diagnostic],
  kind : DiagnosticKind,
  message : String,
) -> Unit {
  warnings.push(message)
  diagnostics.push(Diagnostic::{ kind, message, })
}

///|
/// 一章的分页结果。
#derive(Debug, Eq)
pub(all) struct ChapterPages {
  chapter_index : Int32
  chapter_path : String
  title : String
  /// 规则改写后的 DOM，供渲染层继续消费。
  doc : @xml.Element
  blocks : Array[@paginate.Block]
  paginated : @paginate.Paginated
  headers : Array[String]
  footers : Array[String]
  effects : @rules.RuleEffects
  /// 原文案，保持既有宿主兼容。
  warnings : Array[String]
  /// 同一批诊断的结构化版本；`warnings[i]` 与 `diagnostics[i]` 一一对应。
  diagnostics : Array[Diagnostic]
  /// 章节内 `<style>` 经 `process_css` 预处理后的 CSS（Crater 外部样式表来源；
  /// 导出器须再过 `sanitize_css` 才能嵌入宿主 DOM）。
  chapter_css : String
}

///|
pub fn open_book(
  a : @container.Archive,
  cfg : @config.Config,
  rules : @rules.RuleSet,
  backend : @render.Backend,
) -> Result[Book, String] {
  match @epub.open(a) {
    Err(e) => Err("打开失败：" + e)
    Ok(epub) => {
      let policy = @config.to_page_policy(cfg)
      if @paginate.content_height(policy) <= 0.0 {
        return Err(
          "配置换算出的内容区高度非正，请检查 page 段",
        )
      }
      Ok(Book::{
        epub,
        toc: @toc.from_book(epub),
        config: cfg,
        rules,
        backend,
        pages_hint: new_page_hint(cfg, backend, rules),
      })
    }
  }
}

///|
pub fn chapters(b : Book) -> Array[String] {
  @epub.chapter_paths(b.epub)
}

///|
pub fn chapter_count(b : Book) -> Int32 {
  @epub.chapter_paths(b.epub).length()
}

///|
/// 章节标题：优先用目录里指向该章的第一项，其次用 `<h1>`，最后用文件名。
pub fn chapter_title(b : Book, index : Int32) -> String {
  let paths = chapters(b)
  if index < 0 || index >= paths.length() {
    return ""
  }
  let path = paths[index]
  let mut from_toc = ""
  for it in @toc.depth_first(b.toc.items) {
    if it.path == path && from_toc.length() == 0 {
      from_toc = it.label
    }
  }
  if from_toc.length() > 0 {
    return from_toc
  }
  // 报告：只为取一个 <h1> 就跑完整管线（规则 + 度量 + 分页 + 页眉页脚）
  // 是浪费；这里只读源码并解析 DOM，不触发排版。
  let text = match @container.read(b.epub.archive, path) {
    Err(_) => return @util.path_basename(path)
    Ok(t) => t
  }
  let (parsed, _) = @xml.parse_document_strict_first(text)
  let doc = match parsed {
    Ok(d) => d
    Err(_) =>
      match @xml.parse_fragment(text, @xml.lenient_options()) {
        Ok(d) => d
        Err(_) => return @util.path_basename(path)
      }
  }
  chapter_title_from(b, path, doc)
}

///|
/// 完整管线：读章 -> 解析 -> 规则 -> 度量 -> 分页 -> 页眉页脚。
pub fn render_chapter(b : Book, index : Int32) -> Result[ChapterPages, String] {
  let paths = chapters(b)
  if index < 0 || index >= paths.length() {
    return Err(
      "章节序号 " +
      index.to_string() +
      " 越界（共 " +
      paths.length().to_string() +
      " 章）",
    )
  }
  render_at(b, index, paths[index])
}

///|
/// 按**归档路径**读取并分页任意章节资源。
///
/// 目录里的主动链接可以指向 `linear="no"` 的附录：顺序翻页应当略过它，
/// 但「点链接打开」必须成功。所以「线性阅读顺序」与「可访问目标」是两件事：
/// 前者是 `chapters()`，后者是这里。路径不在顺序里时
/// `ChapterPages.chapter_index` 为 -1，宿主据此知道这不是顺读位置。
pub fn render_path(b : Book, path : String) -> Result[ChapterPages, String] {
  render_at(b, chapter_index_of_path(b, path), path)
}

///|
/// 路径在阅读顺序里的下标；不在顺序里返回 -1。
/// 旧实现查不到时返回固定的 `1`，把「查无目标」伪装成「第二章」（B1）。
pub fn chapter_index_of_path(b : Book, path : String) -> Int32 {
  let paths = chapters(b)
  let mut i = 0
  while i < paths.length() {
    if paths[i] == path {
      return i
    }
    i = i + 1
  }
  -1
}

///|
/// 章节内某个锚点（XHTML 元素的 `@id`）落在第几页；查无返回 -1。
///
/// 目录项常常带片段（`ch1.xhtml#sec2`），旧实现只按「文件」定位，
/// 点进去永远停在章首，也认不出「当前小节」（B5）。
/// 片段在 URL 里可以是百分号编码（`#%E7%AC%AC1%E8%8A%82`），
/// 匹配 `@id` 前要先解码——这是 XHTML id 与 URL 片段之间的必要转换。
pub fn page_of_anchor(cp : ChapterPages, anchor : String) -> Int32 {
  let raw = @util.trim(anchor)
  if raw.length() == 0 {
    return if cp.paginated.pages.length() > 0 { 0 } else { -1 }
  }
  let id = match @util.percent_decode(raw) {
    Ok(v) => v
    Err(_) => raw
  }
  let all = dom_paths(cp)
  match anchor_target(all, raw, id) {
    None => -1
    Some(target) => page_of_target(cp, all, target)
  }
}

///|
/// 单次 DOM 路径表。`page_of_anchor` 与 `current_section` 共享它，避免
/// 「每个目录片段各 walk 一遍整章」——后者在长目录 + 长章节里是 O(T×N)。
fn dom_paths(cp : ChapterPages) -> Array[(String, @xml.Element)] {
  let all : Array[(String, @xml.Element)] = []
  @xml.walk_paths(cp.doc, "", all)
  all
}

///|
/// 在已有路径表里找锚点对应的 DOM 路径；`id` 与原始片段都接受。
fn anchor_target(
  all : Array[(String, @xml.Element)],
  raw : String,
  id : String,
) -> String? {
  for kv in all {
    match @xml.attr_ci(kv.1, "id") {
      Some(v) => if v == id || v == raw { return Some(kv.0) }
      None => ()
    }
  }
  // `a name="…"` 是 HTML 4 的旧锚点写法，EPUB 2 语料里仍常见。
  for kv in all {
    if @xml.tag_is(kv.1, "a") {
      match @xml.attr_ci(kv.1, "name") {
        Some(v) => if v == id || v == raw { return Some(kv.0) }
        None => ()
      }
    }
  }
  None
}

///|
/// 从已解析的 DOM 路径算出落点页；`current_section` 复用同一张路径表。
fn page_of_target(
  cp : ChapterPages,
  all : Array[(String, @xml.Element)],
  target : String,
) -> Int32 {
  let mut block_id = block_for_path(cp, target)
  if block_id.length() == 0 {
    // 空标记（如 <span epub:type="pagebreak" id="p6"/>）没有自己的块，
    // 它标记的是紧随其后的内容：取文档顺序里的下一个块（B5）。
    block_id = block_after_path(cp, all, target)
  }
  if block_id.length() == 0 {
    return -1
  }
  page_of_block_at(cp, block_id, anchor_offset_in_block(all, block_id, target))
}

///|
/// 收集 `el` 中位于 `stop` 路径之前的字符数据。
/// 返回 `(文本, 是否已到达 stop)`；到达后立刻短路，避免把后续内容算进来。
fn append_chars(out : Array[Char], s : String) -> Unit {
  for ch in @util.to_chars(s) {
    out.push(ch)
  }
}

///|
/// 递归版：直接把字符写进共享缓冲，避免每层返回字符串再拼接产生 O(n²) 复制。
fn prefix_before_chars(
  el : @xml.Element,
  stop : String,
  my_path : String,
  out : Array[Char],
) -> Bool {
  let mut idx = 0
  for c in el.children {
    match c {
      @xml.EText(t) => append_chars(out, t)
      @xml.EPi(_, _) => ()
      @xml.EElement(child) => {
        let cp = @xml.child_path(my_path, child.tag, idx)
        idx = idx + 1
        if cp == stop {
          return true
        }
        // R4：隐藏子树没有进入排版，段内偏移不能把它们算进去。
        if @render.is_hidden_element(child) {
          continue
        }
        // PAG-01：`<br>` 与 `<img alt>` 必须按 `text_of` 的口径计入前缀，
        // 否则偏移与折叠后的块文本长度不一致，跨页段落内的锚点页码偏后。
        let tag = @util.ascii_lower(@xml.local_name(child.tag))
        if tag == "br" {
          out.push(' ')
        } else if tag == "img" {
          match @xml.attr_ci(child, "alt") {
            Some(v) => append_chars(out, v)
            None => ()
          }
        } else if prefix_before_chars(child, stop, cp, out) {
          return true
        }
      }
    }
  }
  false
}

///|
/// 收集 `el` 中位于 `stop` 路径之前的字符数据。
/// 返回 `(文本, 是否已到达 stop)`；到达后立刻短路，避免把后续内容算进来。
fn prefix_before(
  el : @xml.Element,
  stop : String,
  my_path : String,
) -> (String, Bool) {
  let out : Array[Char] = []
  let found = prefix_before_chars(el, stop, my_path, out)
  (@util.from_chars(out), found)
}

///|
/// 锚点元素在所属块可见文本中的字符偏移（文档顺序）。
fn anchor_offset_in_block(
  all : Array[(String, @xml.Element)],
  block_path : String,
  target : String,
) -> Int32 {
  for kv in all {
    if kv.0 == block_path {
      let (prefix, _) = prefix_before(kv.1, target, block_path)
      // PAG-01：块文本是空白折叠后的结果（`normalize_ws`），前缀必须按同一
      // 口径折叠，否则「偏移 / 折叠后长度」的比例偏后。
      return @util.utf8_len(@util.collapse_ws(prefix))
    }
  }
  0
}

///|
/// 文档顺序里 `target` 之后的第一个块；用于没有可见内容的空标记。
fn block_after_path(
  cp : ChapterPages,
  all : Array[(String, @xml.Element)],
  target : String,
) -> String {
  let mut pos = -1
  let mut i = 0
  while i < all.length() {
    if all[i].0 == target {
      pos = i
      break
    }
    i = i + 1
  }
  if pos < 0 {
    return ""
  }
  let mut best = ""
  let mut best_pos = all.length() + 1
  for b in cp.blocks {
    let mut j = 0
    while j < all.length() {
      if all[j].0 == b.id {
        if j > pos && j < best_pos {
          best_pos = j
          best = b.id
        }
        break
      }
      j = j + 1
    }
  }
  best
}

///|
/// 块内偏移映射到页：按各片段实际高度占比定位。
/// 跨页段落末尾的锚点要落到末页，而不是该段第一次出现的页（B5）。
fn page_of_block_at(
  cp : ChapterPages,
  block_id : String,
  offset : Int32,
) -> Int32 {
  let mut total_chars = 0
  for b in cp.blocks {
    if b.id == block_id {
      total_chars = @util.utf8_len(b.text)
      break
    }
  }
  if total_chars <= 0 {
    return page_of_block(cp, block_id)
  }
  let mut total_height = 0.0
  for pg in cp.paginated.pages {
    for f in pg.fragments {
      if f.block_id == block_id {
        total_height = total_height + f.height
      }
    }
  }
  if total_height <= 0.0 {
    return page_of_block(cp, block_id)
  }
  // 页首偏移恰好落在上一页片段的末端时，不能算在上一页；用严格小于。
  // 段末偏移则收敛到最后一页，而不是退回块首次出现的页。
  let want = if offset >= total_chars {
    total_height - 0.000001
  } else {
    offset.to_double() / total_chars.to_double() * total_height
  }
  let mut acc = 0.0
  let mut pi = 0
  while pi < cp.paginated.pages.length() {
    for f in cp.paginated.pages[pi].fragments {
      if f.block_id == block_id {
        acc = acc + f.height
        if want < acc {
          return pi
        }
      }
    }
    pi = pi + 1
  }
  page_of_block(cp, block_id)
}

///|
/// 覆盖某个 DOM 路径的块：块路径等于它、在其内部，或是其祖先。
///
/// 块 id 就是 `xml.walk_paths` 的结构路径（`html[0]/body[1]/p[2]`），
/// 所以「锚点落在哪一块」是纯字符串前缀判断，不需要额外的映射表。
fn block_for_path(cp : ChapterPages, path : String) -> String {
  for b in cp.blocks {
    if block_covers(b.id, path) {
      return b.id
    }
  }
  ""
}

///|
fn block_covers(block_id : String, path : String) -> Bool {
  if block_id == path {
    return true
  }
  // 块在锚点内部（锚点是容器）：取块的路径。
  if path.length() == 0 || @util.starts_with(block_id, path + "/") {
    return true
  }
  // 块是锚点的祖先：锚点在这个块里。
  if @util.starts_with(path, block_id + "/") {
    return true
  }
  false
}

///|
/// 某个块 id 落在第几页；查无返回 -1。
pub fn page_of_block(cp : ChapterPages, block_id : String) -> Int32 {
  let mut i = 0
  while i < cp.paginated.pages.length() {
    for f in cp.paginated.pages[i].fragments {
      if f.block_id == block_id {
        return i
      }
    }
    i = i + 1
  }
  -1
}

///|
/// 按「路径 + 片段」打开阅读目标，返回（分页结果，落点页号）。
///
/// 这是目录、guide、地标、脚注等**所有跳转入口**的统一实现：
/// - 路径可以对准 `linear="no"` 的附录（`render_path` 不查阅读顺序）；
/// - 片段先按 `@id` 定位到块，再落到包含该块的页；
/// - 片段查无时落章首并留下告警，而不是静默停在错误位置。
pub fn open_target(
  b : Book,
  path : String,
  fragment : String,
) -> Result[(ChapterPages, Int32), String] {
  match render_path(b, path) {
    Err(e) => Err(e)
    Ok(cp) => {
      let page = page_of_anchor(cp, fragment)
      if page < 0 {
        if @util.trim(fragment).length() > 0 {
          cp.warnings.push(
            "锚点 '" +
            fragment +
            "' 在 " +
            path +
            " 中找不到对应 id，定位到章首",
          )
        }
        let first = if cp.paginated.pages.length() > 0 { 0 } else { -1 }
        return Ok((cp, first))
      }
      Ok((cp, page))
    }
  }
}

///|
/// 当前**小节**：本章目录项里「锚点已越过、且最靠后」的那一项。
///
/// `toc.current_item` 只能按文件回答「当前是哪一章」；带片段的合法目录
/// （`ch1.xhtml#sec3`）需要能回答「当前是哪一节」，否则每节都显示章标题（B5）。
pub fn current_section(
  b : Book,
  cp : ChapterPages,
  page : Int32,
) -> @toc.TocItem? {
  // 旧实现对每个带片段的目录项调用 page_of_anchor，而后者每次都
  // walk_paths 整章 DOM。这里只遍历一次，缓存片段 -> 页码后再选小节。
  let all = dom_paths(cp)
  let cache : Array[(String, Int32)] = []
  let candidates : Array[(@toc.TocItem, Int32)] = []
  for it in @toc.depth_first(b.toc.items) {
    if it.path != cp.chapter_path || it.fragment.length() == 0 {
      continue
    }
    let raw = @util.trim(it.fragment)
    let id = match @util.percent_decode(raw) {
      Ok(v) => v
      Err(_) => raw
    }
    let mut cached : Int32? = None
    for kv in cache {
      if kv.0 == id || kv.0 == raw {
        cached = Some(kv.1)
        break
      }
    }
    let p = match cached {
      Some(v) => v
      None => {
        let computed = match anchor_target(all, raw, id) {
          None => -1
          Some(target) => page_of_target(cp, all, target)
        }
        cache.push((id, computed))
        computed
      }
    }
    if p >= 0 && p <= page {
      candidates.push((it, p))
    }
  }
  let mut best : @toc.TocItem? = None
  let mut best_page = -1
  for (it, p) in candidates {
    // 同页多个小节时取目录顺序中靠后的那一个（更贴近当前位置）。
    if p >= best_page {
      best_page = p
      best = Some(it)
    }
  }
  best
}

///|
fn render_at(
  b : Book,
  index : Int32,
  path : String,
) -> Result[ChapterPages, String] {
  let warnings : Array[String] = []
  let diagnostics : Array[Diagnostic] = []
  let text = match @container.read(b.epub.archive, path) {
    Err(e) => return Err("章节读取失败：" + e)
    Ok(t) => t
  }
  // X4：合法章节必须走 strict；只有 strict 失败才降级，且降级诊断要可见。
  let (parsed, strict_diagnostic) = @xml.parse_document_strict_first(text)
  match strict_diagnostic {
    Some(e) =>
      push_diagnostic(
        warnings,
        diagnostics,
        Recovery,
        "章节 XML 未通过严格良构检查，已宽松恢复：" + e,
      )
    None => ()
  }
  let raw_doc = match parsed {
    Err(e) => {
      push_diagnostic(
        warnings,
        diagnostics,
        Recovery,
        "章节 XML 解析失败，按片段宽松重试：" + e,
      )
      match @xml.parse_fragment(text, @xml.lenient_options()) {
        Err(e2) => return Err("章节无法解析：" + e2)
        Ok(frag) => frag
      }
    }
    Ok(d) => d
  }
  let applied = @rules.apply_rules(raw_doc, b.rules)
  let policy = @config.to_page_policy(b.config)
  let css_sheets : Array[String] = []
  let css_warnings : Array[String] = []
  if b.backend == @render.Crater {
    let (sheets, ws) = css_bundle_for_book(b)
    for s in sheets {
      css_sheets.push(s)
    }
    for w in ws {
      css_warnings.push(w)
    }
  }
  // 章节正文内的 <style> 也是书籍排版语义：收集后走同一 process_css 预处理，
  // 作为外部 CSS 交给 Crater，并暴露到 ChapterPages.chapter_css 供导出器
  //（经 sanitize_css 清洗后嵌入）。安全清洗后的 html 字段仍不内联 <style>。
  let (chapter_css, chapter_css_warnings) = process_chapter_css(
    b,
    applied.doc,
    path,
  )
  for w in chapter_css_warnings {
    css_warnings.push(w)
  }
  if chapter_css.length() > 0 {
    css_sheets.push(chapter_css)
  }
  let opts = @render.RenderOptions::{
    ..@render.default_render_options(),
    writing_mode: b.config.page.writing_mode,
    viewport_height: @paginate.content_height(policy),
    kinsoku: b.config.typography.cjk_kinsoku,
    punctuation_squeeze: b.config.typography.punctuation_squeeze,
    css: css_sheets,
  }
  let req = @render.RenderRequest::{
    doc: applied.doc,
    viewport_width: @paginate.column_width(policy),
    line_height: @config.line_height_px(b.config),
    font_size_px: @config.pt_to_px(b.config.typography.font_size_pt),
    avg_char_width_ratio: 0.5,
  }
  let measured = match @render.measure_with_options(b.backend, req, opts) {
    Err(e) => return Err("度量失败：" + e)
    Ok(m) => m
  }
  for w in css_warnings {
    push_diagnostic(warnings, diagnostics, Recovery, w)
  }
  let blocks = @render.apply_break_marks(
    measured,
    applied.effects.breaks_before,
    applied.effects.breaks_after,
  )
  let marked = mark_chapter_start(blocks)
  let result = @paginate.paginate(marked, policy)
  if result.error.length() > 0 {
    return Err("分页失败：" + result.error)
  }
  // 标题与 `chapter_title()` 必须用同一规则：目录 label → h1 → 文件名。
  // 旧实现这里只读 h1，导致目录为 Read、正文只有普通段落的书出现空标题，
  // 而页眉/命令行另一套规则却显示 Read。
  let title = chapter_title_from(b, path, applied.doc)
  let footers = @paginate.page_footers(policy, result, title)
  let headers = @paginate.page_headers(policy, result, title)
  for u in @rules.unfired_rules(b.rules, applied.effects) {
    push_diagnostic(
      warnings,
      diagnostics,
      Info,
      "规则 '" + u + "' 在本章命中 0 次",
    )
  }
  // 消费 annotate/redirect 的效果：这两个动作已真正改写 DOM，
  // 这里把命中结果暴露到 warnings，宿主与诊断脚本才能看到（曾是全仓零消费）。
  for ann in applied.effects.annotations {
    push_diagnostic(
      warnings,
      diagnostics,
      Effect,
      "注记 " + ann.0 + " => " + ann.1,
    )
  }
  for red in applied.effects.redirects {
    push_diagnostic(
      warnings,
      diagnostics,
      Effect,
      "重定向 " + red.0 + ": " + red.1 + " => " + red.2,
    )
  }
  if !@paginate.invariant_no_pagination_loss(marked, result) {
    push_diagnostic(
      warnings,
      diagnostics,
      Defect,
      "不变式 no_pagination_loss（分页高度守恒）未通过——这是缺陷，请附带本书与配置上报",
    )
  }
  if !@render.invariant_visible_text_preserved(applied.doc, measured) {
    push_diagnostic(
      warnings,
      diagnostics,
      Defect,
      "不变式 visible_text_preserved（正文可见字符不丢失）未通过——这是缺陷，请附带本书与配置上报",
    )
  }
  for id in @paginate.oversized_unbreakable_blocks(marked, policy) {
    push_diagnostic(
      warnings,
      diagnostics,
      Defect,
      "块 '" +
      id +
      "' 是不可拆块且高度超过整页内容区，已独占一页但仍会溢出；请缩短标题或调大页面",
    )
  }
  if !@paginate.invariant_monotonic(result) {
    push_diagnostic(
      warnings,
      diagnostics,
      Defect,
      "不变式 3（单调）未通过——这是缺陷，请附带本书与配置上报",
    )
  }
  // 记下页数：下一步翻页就不必把整章再分一遍（R11）。
  // 连同布局输入一起记下：结构体更新复制出的 Book 共享这个 mut 对象，
  // 配置变了必须按新输入重排（N2）。
  b.pages_hint.renders = b.pages_hint.renders + 1
  b.pages_hint.config = b.config
  b.pages_hint.backend = b.backend
  b.pages_hint.rules = b.rules
  if index >= 0 {
    b.pages_hint.chapter = index
    b.pages_hint.count = @paginate.page_count(result)
    b.pages_hint.valid = true
  }
  Ok(ChapterPages::{
    chapter_index: index,
    chapter_path: path,
    title,
    doc: applied.doc,
    blocks: marked,
    paginated: result,
    headers,
    footers,
    effects: applied.effects,
    warnings,
    diagnostics,
    chapter_css,
  })
}

///|
/// 章节标题的统一规则：目录里指向该章的第一项 → `<h1>` → 文件名。
/// `chapter_title()` 与 `render_chapter()` 共用，避免两处答案不一致。
fn chapter_title_from(b : Book, path : String, doc : @xml.Element) -> String {
  for it in @toc.depth_first(b.toc.items) {
    if it.path == path && @util.trim(it.label).length() > 0 {
      return @util.trim(it.label)
    }
  }
  match @xml.find_descendant(doc, "h1") {
    None => @util.path_basename(path)
    Some(h) => {
      let t = @util.trim(@xml.text_content(h))
      if t.length() > 0 {
        t
      } else {
        @util.path_basename(path)
      }
    }
  }
}

///|
/// 每章第一块标记为章节起始，让 `break_after_chapter_start` 生效。
fn mark_chapter_start(
  blocks : Array[@paginate.Block],
) -> Array[@paginate.Block] {
  let out : Array[@paginate.Block] = []
  let mut first = true
  for b in blocks {
    if first {
      out.push(@paginate.with_chapter_start(b))
      first = false
    } else {
      out.push(b)
    }
  }
  out
}

// ---------------- Reader：可变的阅读会话 ----------------

///| 阅读会话状态。全部字段不可变语义：每次翻页返回新值（便于宿主做

///|
/// 时间旅行调试与撤销，也让 不变式 4「幂等」在会话层同样成立）。
#derive(Debug, Eq)
pub(all) struct Reader {
  book : Book
  chapter : Int32
  page : Int32
}

///|
pub fn new_reader(b : Book) -> Reader {
  Reader::{ book: b, chapter: 0, page: 0, }
}

///|
pub fn reader_chapter_count(r : Reader) -> Int32 {
  chapter_count(r.book)
}

///|
/// 当前章的页数。
///
/// 页数只由（书, 章, 布局配置）决定，同一 `Book` 实例上重复询问没有必要
/// 重新分页：`step` 每按一次键都会问一次，旧实现因此把整章重排重分一遍，
/// 2000 字的章就是几十毫秒的翻页延迟（R11）。命中缓存时不会重新渲染。
pub fn pages_in_chapter(r : Reader, index : Int32) -> Result[Int32, String] {
  let hint = r.book.pages_hint
  // 章号相同还不够：布局输入变化后旧页数必须失效（N2）。
  let inputs_same = hint.config == r.book.config &&
    hint.backend == r.book.backend &&
    hint.rules == r.book.rules
  if !inputs_same {
    hint.counts = []
    hint.valid = false
  }
  if hint.valid && hint.chapter == index && inputs_same {
    hint.hits = hint.hits + 1
    return Ok(hint.count)
  }
  for kv in hint.counts {
    if kv.0 == index {
      hint.hits = hint.hits + 1
      return Ok(kv.1)
    }
  }
  match render_chapter(r.book, index) {
    Err(e) => Err(e)
    Ok(cp) => {
      let count = @paginate.page_count(cp.paginated)
      hint.counts.push((index, count))
      Ok(count)
    }
  }
}

///|
pub fn goto_chapter(r : Reader, index : Int32) -> Result[Reader, String] {
  let n = chapter_count(r.book)
  if n == 0 {
    return Err("本书没有可阅读的章节")
  }
  if index < 0 || index >= n {
    return Err(
      "章节序号 " +
      index.to_string() +
      " 越界（共 " +
      n.to_string() +
      " 章）",
    )
  }
  Ok(Reader::{ book: r.book, chapter: index, page: 0, })
}

///|
/// 前进/后退一页，跨章自动滚动。
pub fn step(r : Reader, delta : Int32) -> Result[Reader, String] {
  let n = chapter_count(r.book)
  if n == 0 {
    return Err("本书没有可阅读的章节")
  }
  let mut ch = r.chapter
  let mut pg = r.page + delta
  let mut attempt = 0
  while attempt < 4096 {
    attempt = attempt + 1
    if pg < 0 {
      if ch == 0 {
        return Err("已在书首")
      }
      ch = ch - 1
      match pages_in_chapter(r, ch) {
        Err(e) => return Err(e)
        Ok(total) => {
          if total == 0 {
            continue
          }
          // 保留**剩余位移**：`-2` 从上一章末页再往前一页，而不是停在末页。
          pg = total + pg
          if pg >= total {
            pg = total - 1
          }
        }
      }
    } else {
      match pages_in_chapter(r, ch) {
        Err(e) => return Err(e)
        Ok(total) => {
          if pg < total {
            return Ok(Reader::{ book: r.book, chapter: ch, page: pg, })
          }
          if ch + 1 >= n {
            return Err("已在书尾")
          }
          // 保留**剩余位移**：`+2` 跨过整章后应落在下一章的第 2 页。
          pg = pg - total
          ch = ch + 1
        }
      }
    }
  }
  Err("翻页循环保护被触发（超过 4096 次尝试）")
}

///|
pub fn next_page(r : Reader) -> Result[Reader, String] {
  step(r, 1)
}

///|
pub fn prev_page(r : Reader) -> Result[Reader, String] {
  step(r, -1)
}

///|
/// 当前页的可见内容标识（块 id 列表），供宿主决定画什么。
pub fn block_ids_on_page(
  cp : ChapterPages,
  page_index : Int32,
) -> Array[String] {
  let out : Array[String] = []
  if cp.paginated.error.length() > 0 {
    return out
  }
  if page_index < 0 || page_index >= cp.paginated.pages.length() {
    return out
  }
  for f in cp.paginated.pages[page_index].fragments {
    out.push(f.block_id)
  }
  out
}

///|
/// 当前页。越界时返回清晰错误而不是 panic。
pub fn current_page(
  r : Reader,
  cp : ChapterPages,
) -> Result[@paginate.Page, String] {
  let total = cp.paginated.pages.length()
  if total == 0 {
    return Err("本章没有产出任何页")
  }
  if r.page < 0 || r.page >= total {
    return Err(
      "页序号 " +
      r.page.to_string() +
      " 越界（本章共 " +
      total.to_string() +
      " 页）",
    )
  }
  Ok(cp.paginated.pages[r.page])
}

///|
/// 当前位置 -> 定位符 + 进度。
pub fn progress_of(
  r : Reader,
  cp : ChapterPages,
  updated : String,
) -> @paginator.Progress {
  // 记录页首块的路径作为**内容锚点**：只存页号时，改字号后「第 2 页」
  // 已经不是同一段文字，恢复会跳到无关位置（R9）。
  let ids = block_ids_on_page(cp, r.page)
  let anchor = if ids.length() > 0 { ids[0] } else { "" }
  @paginator.make_progress_at_offset(
    book_key(r.book),
    r.chapter,
    r.page,
    anchor,
    anchor_offset_on_page(cp, r.page, anchor),
    cp.paginated.pages.length(),
    chapter_count(r.book),
    updated,
  )
}

///|
/// 页首在该块内的字符偏移：按该块此前各页片段的高度占比折算。
/// 一个跨页段落的每一页都记着同一个块路径，只有偏移能区分它们（R9）。
pub fn anchor_offset_on_page(
  cp : ChapterPages,
  page_index : Int32,
  block_id : String,
) -> Int32 {
  let mut total_height = 0.0
  let mut before = 0.0
  let mut i = 0
  while i < cp.paginated.pages.length() {
    for f in cp.paginated.pages[i].fragments {
      if f.block_id == block_id {
        total_height = total_height + f.height
        if i < page_index {
          before = before + f.height
        }
      }
    }
    i = i + 1
  }
  if total_height <= 0.0 {
    return 0
  }
  let mut chars = 0
  for b in cp.blocks {
    if b.id == block_id {
      chars = @util.utf8_len(b.text)
      break
    }
  }
  // 向上取整：页首偏移必须严格大于此前各页的高度折算值，
  // 否则严格小于比较会把它算回上一页。
  let raw = before / total_height * chars.to_double()
  let floor = raw.to_int()
  if raw > floor.to_double() {
    floor + 1
  } else {
    floor
  }
}

///|
/// 书的稳定标识：EPUB 用第一个 dc:identifier，退化用 OPF 路径。

///|
/// 书的稳定标识：`package@unique-identifier` 指向的标识值 → 首个标识 → OPF 路径。
/// 旧实现永远取首个 `dc:identifier`，OPF 指向第二条时进度会绑错书（R8）。
pub fn book_key(b : Book) -> String {
  let md = b.epub.metadata
  if md.unique_identifier.length() > 0 {
    md.unique_identifier
  } else if md.identifiers.length() > 0 {
    md.identifiers[0].1
  } else {
    b.epub.opf_path
  }
}

///|
/// 旧版以首条 `dc:identifier` 作书键；升级后 `unique-identifier` 指向另一条，
/// 老档的键仍能在本书的标识集合里找到。用它核对并迁移，避免读者丢进度（R8）。
fn is_legacy_book_key(b : Book, old_key : String) -> Bool {
  if old_key.length() == 0 {
    return false
  }
  for kv in b.epub.metadata.identifiers {
    if kv.1 == old_key {
      return true
    }
  }
  false
}

///|
/// 恢复期间的整章结果缓存。两个回调（页数、块路径落点）过去各自
/// render_chapter 一遍，同一章被解析+分页两次。
fn cached_pages(
  b : Book,
  cache : Array[ChapterPages?],
  index : Int32,
) -> ChapterPages? {
  if index < 0 || index >= cache.length() {
    return None
  }
  match cache[index] {
    Some(cp) => Some(cp)
    None =>
      match render_chapter(b, index) {
        Err(_) => None
        Ok(cp) => {
          cache[index] = Some(cp)
          Some(cp)
        }
      }
  }
}

///|
/// 恢复进度。内容变化时按 `paginator.restore` 的规则夹取。
pub fn restore_reader(
  r : Reader,
  p : @paginator.Progress,
) -> @paginator.Restore {
  // 进度带书键：来自另一本书的进度不能被当成「精确恢复」（R8）。
  let key = book_key(r.book)
  let mut effective = p
  if p.book_key.length() > 0 && p.book_key != key {
    if is_legacy_book_key(r.book, p.book_key) {
      // 键命中本书的旧标识：迁到当前键，宿主下次保存即写入新值。
      effective = @paginator.Progress::{
        book_key: key,
        locator: p.locator,
        ratio_permille: p.ratio_permille,
        total_chapters: p.total_chapters,
        updated: p.updated,
      }
    } else {
      return @paginator.Rejected(
        "进度属于另一本书（进度：" +
        p.book_key +
        "，本书：" +
        key +
        "）",
      )
    }
  }
  // 读取/渲染失败用 -1 表达「不知道」，与「本章 0 页」区分开：
  // 旧实现两者都返回 0，恢复逻辑据此报「存在第 1 页」（R9）。
  let n = chapter_count(r.book)
  let cache : Array[ChapterPages?] = Array::make(n, None)
  @paginator.restore_anchored(
    effective,
    n,
    fn(index : Int32) -> Int32 {
      match cached_pages(r.book, cache, index) {
        Some(cp) => @paginate.page_count(cp.paginated)
        None => -1
      }
    },
    // 锚点是**块路径**（`render` 的结构路径），不是 XHTML id：
    // 重排只改变块落在哪一页，不改变块路径，所以按块路径就能回到同一段文字。
    fn(index : Int32, anchor : String, offset : Int32) -> Int32 {
      match cached_pages(r.book, cache, index) {
        Some(cp) => page_of_block_at(cp, anchor, offset)
        None => -1
      }
    },
  )
}

///|
/// 内核版本与能力矩阵，供宿主在启动时做一次能力协商。
pub fn kernel_info() -> String {
  @util.join_nl([
    "moonread-core 0.1.0", "后端：Backend::Null（确定性度量）/ Backend::Crater（需外部依赖）",
    "容器：EPUB2 spine+NCX / EPUB3 全量 / CBZ", "不处理：DRM 解密、PDF、音视频",
  ])
}

///|
/// 收集章节内 `<style>` 元素的文本（正文与 head 均可），按文档顺序拼接。
fn collect_chapter_style_text(doc : @xml.Element) -> String {
  let out = StringBuilder()
  let mut first = true
  for d in @xml.descendants(doc) {
    if @util.ascii_lower(@xml.local_name(d.tag)) == "style" {
      let t = @xml.text_content(d)
      if @util.trim(t).length() > 0 {
        if !first {
          out.write_string("\n")
        }
        first = false
        out.write_string(t)
      }
    }
  }
  out.to_string()
}

///|
fn process_chapter_css(
  b : Book,
  doc : @xml.Element,
  path : String,
) -> (String, Array[String]) {
  let raw = collect_chapter_style_text(doc)
  if @util.trim(raw).length() == 0 {
    return ("", [])
  }
  @resource.process_css(
    raw,
    path,
    fn(p) { @container.has(b.epub.archive, p) },
    false,
  )
}
