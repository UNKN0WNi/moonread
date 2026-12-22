///|
/// 语料对账探针：`moon run --target native tools/probe <corpus-dir> [<corpus-dir> ...]`
///
/// 每个语料目录下读 `epub/*.epub`，走真实磁盘 -> fzip -> 内核完整链路，
/// 输出紧凑 JSON：{"epub/xxx.epub":{"title":...,"chapters":...,"toc_items":...,"resources":...}}
/// corpus_check.py 用它把 manifest 的期望值与内核实际值对账。

///|
fn die(msg : String) -> Unit {
  eprintln("moonread probe: " + msg)
  @env.exit(2)
}

///|
/// 目录来源为 spine-fallback 时视为 0 项：真实目录优先 nav/NCX，
/// 没有真目录的书不该因为合成目录而假装 TOC 有内容。
fn toc_count(b : @epub.EpubBook) -> Int32 {
  let toc = @toc.from_book(b)
  if toc.source == "spine-fallback" {
    0
  } else {
    @toc.total_items(toc)
  }
}

///|
/// 可见文字的对接面：把每章的块文字按序拼接。定向断言核对的是读者真正
/// 看到的顺序，不是「章节数 / 页数」这类可以被空实现满足的计数。
fn chapter_texts_of(cp : @core.ChapterPages) -> String {
  let mut out = ""
  for b in cp.blocks {
    out = out + b.text
  }
  out
}

///|
/// 章内 DOM 的 [local-name, text] 对。像 internalmarkup 的实体生成
/// `<strong>Bold</strong>` 这类差异，只有节点证据能与字面标签区分。
fn chapter_nodes_of(cp : @core.ChapterPages) -> Array[@jsonio.Json] {
  let out : Array[@jsonio.Json] = []
  for d in @xml.descendants(cp.doc) {
    let text = @util.trim(@xml.text_content(d))
    if text.length() > 0 {
      out.push(
        @jsonio.j_arr([
          @jsonio.j_str(@xml.local_name(d.tag)),
          @jsonio.j_str(text),
        ]),
      )
    }
  }
  out
}

///|
/// 目录的真实目标与标签。统计 toc_items 只能证明「有目录」，
/// 点错文件或错锚点时计数完全一样（T2）。
fn chapter_attrs_of(cp : @core.ChapterPages) -> Array[@jsonio.Json] {
  let out : Array[@jsonio.Json] = []
  for d in @xml.descendants(cp.doc) {
    for kv in d.attrs {
      out.push(
        @jsonio.j_arr([
          @jsonio.j_str(@xml.local_name(d.tag)),
          @jsonio.j_str(kv.0),
          @jsonio.j_str(kv.1),
        ]),
      )
    }
  }
  out
}

///|
/// 锚点页码证据：逐章提取 DOM 里带 @id 的元素，调用内核 page_of_anchor
/// 算出它实际落在第几页（章内页序号，0 起）。REN-03 的锚点回归说明：
/// 只测 page_of_anchor 的单元路径不够，语料级必须能看到「锚点落对页」。
fn chapter_anchor_pages(cp : @core.ChapterPages) -> Array[@jsonio.Json] {
  let out : Array[@jsonio.Json] = []
  let seen : Array[String] = []
  for d in @xml.descendants(cp.doc) {
    match @xml.attr_ci(d, "id") {
      Some(id) => {
        let mut duplicate = false
        for s in seen {
          if s == id {
            duplicate = true
          }
        }
        if id.length() > 0 && !duplicate {
          seen.push(id)
          out.push(
            @jsonio.j_arr([
              @jsonio.j_str(id),
              @jsonio.j_int(@core.page_of_anchor(cp, id)),
            ]),
          )
        }
      }
      None => ()
    }
  }
  out
}

///|
/// 目录证据：分开的标签/目标集合 + 有序的 [level, label, target] 三元组。
/// T01：只分别核对标签集 / 目标集时，把两个条目的目标互换依然全过；
/// 有序三元组把「标签、目标、层级」绑定在同一个条目上，互换或错层都会被发现。
fn toc_evidence(
  b : @core.Book,
) -> (Array[@jsonio.Json], Array[@jsonio.Json], Array[@jsonio.Json]) {
  let labels : Array[@jsonio.Json] = []
  let targets : Array[@jsonio.Json] = []
  let entries : Array[@jsonio.Json] = []
  let toc = @toc.from_book(b.epub)
  if toc.source != "spine-fallback" {
    for it in @toc.depth_first(toc.items) {
      labels.push(@jsonio.j_str(it.label))
      let target = it.path +
        (if it.fragment.length() > 0 { "#" + it.fragment } else { "" })
      targets.push(@jsonio.j_str(target))
      entries.push(
        @jsonio.j_arr([
          @jsonio.j_int(it.level),
          @jsonio.j_str(it.label),
          @jsonio.j_str(target),
        ]),
      )
    }
  }
  (labels, targets, entries)
}

///|
fn probe_file(
  path : String,
  key : String,
  backend : @render.Backend,
) -> (String, @jsonio.Json) {
  let raw = @fs.read_file_to_bytes(path) catch {
    _ => {
      die("无法读取 " + path)
      panic()
    }
  }
  let archive = @zipio.open_archive_from_bytes(
    path,
    raw,
    @zipio.DEFAULT_BUDGET_BYTES,
  )
  // 故意损坏的 fixture（如 malformed-opf）用全零结果表达「打开失败」，
  // 让它和 manifest 里的零期望值对账，而不是让整个探针退出。
  // 同时保留错误文本：失败原因不能再被压成同一个空对象。
  let book : Result[@core.Book, String] = match archive {
    Err(e) => Err(e)
    Ok(a) =>
      match
        @core.open_book(
          a.archive,
          @config.default_config(),
          empty_rules(),
          backend,
        ) {
        Err(e) => Err(e)
        Ok(b) => Ok(b)
      }
  }
  let fields = match book {
    Err(open_error) =>
      [
        ("title", @jsonio.j_str("")),
        ("chapters", @jsonio.j_int(0)),
        ("toc_items", @jsonio.j_int(0)),
        ("resources", @jsonio.j_int(0)),
        ("cover", @jsonio.j_str("")),
        ("title_lang", @jsonio.j_str("")),
        ("publishers", @jsonio.j_arr([])),
        ("creator_role", @jsonio.j_str("")),
        ("chapters_failed", @jsonio.j_int(0)),
        ("chapters_empty", @jsonio.j_int(0)),
        ("pages_total", @jsonio.j_int(0)),
        ("chapter_pages", @jsonio.j_arr([])),
        ("chapter_lines", @jsonio.j_arr([])),
        ("chapter_texts", @jsonio.j_arr([])),
        ("chapter_nodes", @jsonio.j_arr([])),
        ("toc_labels", @jsonio.j_arr([])),
        ("toc_targets", @jsonio.j_arr([])),
        ("toc_entries", @jsonio.j_arr([])),
        ("chapter_attrs", @jsonio.j_arr([])),
        ("chapter_titles", @jsonio.j_arr([])),
        ("anchor_pages", @jsonio.j_arr([])),
        ("modified", @jsonio.j_str("")),
        ("open_error", @jsonio.j_str(open_error)),
      ]
    Ok(b) => {
      let publishers : Array[@jsonio.Json] = []
      for p in b.epub.metadata.publishers {
        publishers.push(@jsonio.j_str(p))
      }
      let title_lang = if b.epub.metadata.titles.length() > 0 {
        b.epub.metadata.titles[0].lang
      } else {
        ""
      }
      // 逐章真实读取 + 分页：只数 spine 会让「打开后 0 页」蒙混过关。
      let paths = @epub.chapter_paths(b.epub)
      let chapter_pages : Array[@jsonio.Json] = []
      let chapter_lines : Array[@jsonio.Json] = []
      let chapter_texts : Array[@jsonio.Json] = []
      let chapter_nodes : Array[@jsonio.Json] = []
      let chapter_attrs : Array[@jsonio.Json] = []
      let chapter_titles : Array[@jsonio.Json] = []
      let anchor_pages : Array[@jsonio.Json] = []
      let mut failed = 0
      let mut empty = 0
      let mut pages_total = 0
      let mut i = 0
      while i < paths.length() {
        match @core.render_chapter(b, i) {
          Ok(cp) => {
            let pages = @paginate.page_count(cp.paginated)
            pages_total = pages_total + pages
            if pages == 0 {
              empty = empty + 1
            }
            chapter_pages.push(
              @jsonio.j_obj([
                ("i", @jsonio.j_int(i)),
                ("blocks", @jsonio.j_int(cp.blocks.length())),
                ("pages", @jsonio.j_int(pages)),
              ]),
            )
            let mut total_lines = 0
            for blk in cp.blocks {
              total_lines = total_lines + blk.lines
            }
            chapter_lines.push(@jsonio.j_int(total_lines))
            chapter_texts.push(@jsonio.j_str(chapter_texts_of(cp)))
            chapter_nodes.push(@jsonio.j_arr(chapter_nodes_of(cp)))
            chapter_attrs.push(@jsonio.j_arr(chapter_attrs_of(cp)))
            chapter_titles.push(@jsonio.j_str(@core.chapter_title(b, i)))
            anchor_pages.push(@jsonio.j_arr(chapter_anchor_pages(cp)))
          }
          Err(e) => {
            failed = failed + 1
            chapter_pages.push(
              @jsonio.j_obj([
                ("i", @jsonio.j_int(i)),
                ("error", @jsonio.j_str(e)),
              ]),
            )
            chapter_lines.push(@jsonio.j_int(0))
            chapter_texts.push(@jsonio.j_str(""))
            chapter_nodes.push(@jsonio.j_arr([]))
            chapter_attrs.push(@jsonio.j_arr([]))
            chapter_titles.push(@jsonio.j_str(""))
            anchor_pages.push(@jsonio.j_arr([]))
          }
        }
        i = i + 1
      }
      let (toc_labels, toc_targets, toc_entries) = toc_evidence(b)
      [
        ("title", @jsonio.j_str(b.epub.metadata.title)),
        ("chapters", @jsonio.j_int(paths.length())),
        ("toc_items", @jsonio.j_int(toc_count(b.epub))),
        ("resources", @jsonio.j_int(b.epub.manifest.length())),
        ("cover", @jsonio.j_str(b.epub.metadata.cover_path)),
        ("title_lang", @jsonio.j_str(title_lang)),
        ("publishers", @jsonio.j_arr(publishers)),
        (
          "creator_role",
          @jsonio.j_str(
            if b.epub.metadata.creators.length() > 0 {
              b.epub.metadata.creators[0].1
            } else {
              ""
            },
          ),
        ),
        ("chapters_failed", @jsonio.j_int(failed)),
        ("chapters_empty", @jsonio.j_int(empty)),
        ("pages_total", @jsonio.j_int(pages_total)),
        ("chapter_pages", @jsonio.j_arr(chapter_pages)),
        ("chapter_lines", @jsonio.j_arr(chapter_lines)),
        ("chapter_texts", @jsonio.j_arr(chapter_texts)),
        ("chapter_nodes", @jsonio.j_arr(chapter_nodes)),
        ("toc_labels", @jsonio.j_arr(toc_labels)),
        ("toc_targets", @jsonio.j_arr(toc_targets)),
        ("toc_entries", @jsonio.j_arr(toc_entries)),
        ("chapter_attrs", @jsonio.j_arr(chapter_attrs)),
        ("chapter_titles", @jsonio.j_arr(chapter_titles)),
        ("anchor_pages", @jsonio.j_arr(anchor_pages)),
        ("modified", @jsonio.j_str(b.epub.metadata.modified)),
        ("open_error", @jsonio.j_str("")),
      ]
    }
  }
  (key, @jsonio.j_obj(fields))
}

///|
fn empty_rules() -> @rules.RuleSet {
  match @rules.load_rules("{\"version\":1,\"rules\":[]}") {
    Ok(r) => r
    Err(e) => {
      die("内置空规则集加载失败：" + e)
      panic()
    }
  }
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    die(
      "用法：moon run --target native tools/probe <corpus-dir> [<corpus-dir> ...]",
    )
  }
  let fields : Array[(String, @jsonio.Json)] = []
  let mut backend = @render.Null
  let mut i = 1
  let empty : ArrayView[String] = []
  while i < args.length() {
    if args[i] == "--crater" {
      backend = @render.Crater
      i = i + 1
      continue
    }
    // 语料目录里的 .epub 放在 `epub/`（自建夹具）或 `books/`（复核样本）下。
    // 两种布局都要能跑，不能为了目录名去复制文件。
    let epub_dir = args[i] + "/epub"
    let books_dir = args[i] + "/books"
    let epub_names = @fs.read_dir(epub_dir) catch { _ => empty }
    if epub_names.length() > 0 {
      for name in epub_names {
        if @util.ends_with(name, ".epub") {
          fields.push(
            probe_file(epub_dir + "/" + name, "epub/" + name, backend),
          )
        }
      }
    } else {
      let book_names = @fs.read_dir(books_dir) catch { _ => empty }
      if book_names.length() == 0 {
        die("无法列目录 " + epub_dir + " 或 " + books_dir)
      }
      for name in book_names {
        if @util.ends_with(name, ".epub") {
          fields.push(
            probe_file(books_dir + "/" + name, "books/" + name, backend),
          )
        }
      }
    }
    i = i + 1
  }
  println(@jsonio.encode(@jsonio.j_obj(fields)))
}
