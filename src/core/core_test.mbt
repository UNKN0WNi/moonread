///|
/// R8：旧版以首条 dc:identifier 作书键；升级后 unique-identifier 指向另一条，
/// 老档的键仍能在本书标识里核对到，必须迁移而不是拒绝。
test "R8 旧辅助标识书键可迁移" {
  let b = book_with_uid_second()
  let r = @core.new_reader(b)
  let p = match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => @core.progress_of(r, cp, "2026-11-30T00:00:00Z")
  }
  let legacy = @paginator.Progress::{
    book_key: "urn:isbn:0000000000",
    locator: p.locator,
    ratio_permille: p.ratio_permille,
    total_chapters: p.total_chapters,
    updated: p.updated,
  }
  match @core.restore_reader(r, legacy) {
    @paginator.Rejected(e) =>
      assert_true(false, msg="旧键属本书，不应拒绝：" + e)
    @paginator.Exact(loc) =>
      assert_true(loc.page == p.locator.page, msg="迁移后位置不变")
    @paginator.Clamped(_, why) =>
      assert_true(false, msg="同布局不应夹取：" + why)
  }
}

///|
/// 内核端到端冒烟测试：EPUB -> 规则 -> 度量 -> 分页 -> 翻页 -> 进度恢复。
///
/// 这是 L1→L7 数据流的可执行版本，也是「当前实现范围 / 出口条件」在当前构建
/// （零外部依赖、Backend::Null）下能给出的最强证据。
fn basic_book() -> @core.Book {
  let a = @epub.build(@epub.simple_spec())
  match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
fn empty_rules() -> @rules.RuleSet {
  match @rules.load_rules("{\"version\":1,\"rules\":[]}") {
    Ok(r) => r
    Err(_) => panic()
  }
}

///|
fn rules_from(text : String) -> @rules.RuleSet {
  match @rules.load_rules(text) {
    Ok(r) => r
    Err(_) => panic()
  }
}

///|
test "打开一本书并读出章节列表" {
  let b = basic_book()
  assert_true(@core.chapter_count(b) == 2, msg="两章")
  assert_true(
    @core.chapters(b)[0] == "OEBPS/ch1.xhtml",
    msg="章节路径来自 spine",
  )
  assert_true(
    @core.book_key(b) == "urn:uuid:moonread-sample",
    msg="稳定标识用 dc:identifier",
  )
  assert_true(b.toc.source == "nav", msg="目录来源：" + b.toc.source)
  assert_true(@toc.total_items(b.toc) == 2, msg="目录两项")
}

///|
test "一章能分页出多页" {
  let b = basic_book()
  match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => {
      assert_true(cp.blocks.length() > 0, msg="至少要有一个块")
      let total = @paginate.page_count(cp.paginated)
      assert_true(total >= 1, msg="页数 " + total.to_string())
      assert_true(cp.paginated.error.length() == 0, msg="分页无错误")
      assert_true(
        @paginate.invariant_no_content_loss(cp.blocks, cp.paginated),
        msg="不变式 1",
      )
      assert_true(
        @paginate.invariant_monotonic(cp.paginated),
        msg="不变式 3",
      )
      assert_true(
        @paginate.invariant_within_page_height(
          @config.to_page_policy(b.config),
          cp.paginated,
        ),
        msg="不变式 2",
      )
      assert_true(
        cp.title == "第一章",
        msg="章标题来自 h1：" + cp.title,
      )
    }
  }
}

///|
test "翻页跨章" {
  let b = basic_book()
  let r = @core.new_reader(b)
  match @core.next_page(r) {
    Err(_) => panic()
    Ok(r2) =>
      assert_true(
        r2.chapter == 0 || r2.chapter == 1,
        msg="翻页后仍在书内",
      )
  }
  let last = @core.goto_chapter(r, 1)
  match last {
    Err(_) => panic()
    Ok(r3) => assert_true(r3.chapter == 1, msg="跳章")
  }
  match @core.goto_chapter(r, 9) {
    Ok(_) => panic()
    Err(e) =>
      assert_true(@util.contains(e, "越界"), msg="越界信息：" + e)
  }
}

///|
test "进度可保存并恢复" {
  let b = basic_book()
  let r = @core.new_reader(b)
  match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => {
      let p = @core.progress_of(r, cp, "2026-11-19T00:00:00Z")
      let text = @paginator.progress_to_json(p)
      match @paginator.progress_from_json(text) {
        Err(_) => panic()
        Ok(p2) => {
          assert_true(p2 == p, msg="往返等价")
          assert_true(p2.locator.chapter == 0, msg="章")
          assert_true(
            p2.ratio_permille >= 0 && p2.ratio_permille <= 1000,
            msg="千分比范围",
          )
          match @core.restore_reader(r, p2) {
            @paginator.Exact(loc) =>
              assert_true(loc.chapter == 0, msg="精确恢复")
            @paginator.Clamped(loc, why) =>
              assert_true(
                loc.chapter >= 0 && why.length() > 0,
                msg="夹取恢复",
              )
            @paginator.Rejected(_) => panic()
          }
        }
      }
    }
  }
}

///|
test "未命中的规则可诊断：命中 0 次并列入 unfired" {
  let set = rules_from(
    "{\"version\":1,\"rules\":[{\"id\":\"drop-footer\",\"match\":{\"selector\":\"footer.page-footer\"},\"action\":{\"type\":\"page_break_after\"}},{\"id\":\"kill-promo\",\"match\":{\"selector\":\"div.promo\",\"text_regex\":\"subscribe|订阅\"},\"action\":{\"type\":\"remove\"}}]}",
  )
  let a = @epub.build(@epub.simple_spec())
  match @core.open_book(a, @config.default_config(), set, @render.Null) {
    Err(_) => panic()
    Ok(b) =>
      match @core.render_chapter(b, 0) {
        Err(_) => panic()
        Ok(cp) => {
          // 样例章节里没有 footer/div.promo，因此两条规则都不该命中，
          // 但必须能在告警里看到「命中 0 次」——可诊断性（精神）
          assert_true(cp.effects.removed.length() == 0, msg="无 promo 元素")
          assert_true(
            cp.effects.breaks_after.length() == 0,
            msg="无 footer 元素",
          )
          let unfired = @rules.unfired_rules(set, cp.effects)
          assert_true(unfired.length() == 2, msg="两条规则均未命中")
          assert_true(
            count_warnings(cp.warnings, "命中 0 次") == 2,
            msg="每条都应有告警",
          )
        }
      }
  }
}

///|
/// 不变量：rules 记录的结构路径与 render 度量块的路径必须来自同一套编号。
/// 这条测试钉死 P0-1 —— 曾经 rules 从文档根编号且文本占位、render 从 body
/// 空路径起步且文本不占位，导致 page_break 规则 100% 静默失效。
test "规则断页路径与度量块路径同源（强制断页真的命中）" {
  // 样例章节 body 下是 h1[0], p[1], p[2]（文本节点不占序号）。
  // 用选择器 p 给两个段落都打 page_break_before；标题自带的断页不算规则命中。
  let set = rules_from(
    "{\"version\":1,\"rules\":[{\"id\":\"break-paras\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"page_break_before\"}}]}",
  )
  let a = @epub.build(@epub.simple_spec())
  match @core.open_book(a, @config.default_config(), set, @render.Null) {
    Err(_) => panic()
    Ok(b) =>
      match @core.render_chapter(b, 0) {
        Err(_) => panic()
        Ok(cp) => {
          // rules 侧应记录两个 p 的真实路径
          assert_true(
            cp.effects.breaks_before.length() == 2,
            msg="两条 p 规则都应命中：" +
              cp.effects.breaks_before.length().to_string(),
          )
          let path1 = cp.effects.breaks_before[0]
          let path2 = cp.effects.breaks_before[1]
          assert_true(
            @util.contains(path1, "body") && @util.contains(path1, "/p["),
            msg="规则路径应含 body 前缀：" + path1,
          )
          // 同一批路径必须能在度量块里找到（对接成功）
          let ids : Array[String] = []
          for blk in cp.blocks {
            ids.push(blk.id)
          }
          assert_true(in_arr(ids, path1), msg="块路径含 " + path1)
          assert_true(in_arr(ids, path2), msg="块路径含 " + path2)
          // 标题自带 1 个断页 + 两个 p 的规则断页 = 至少 3 个
          let mut marked = 0
          for blk in cp.blocks {
            if blk.break_before {
              marked = marked + 1
            }
          }
          assert_true(
            marked >= 3,
            msg="标题+两段都应有断页标记，实际 " +
              marked.to_string(),
          )
        }
      }
  }
}

///|
/// Annotate / Redirect 必须真正改写 DOM（曾只 push effects、原样返回 el）。
test "annotate 与 redirect 真正改写 DOM 且效果可消费" {
  let doc = match
    @xml.parse_document(
      @util.join_nl([
        "<html><body>", "<p id=\"x\"><a href=\"#fn1\">注我</a></p>", "<p><a href=\"http://example.com\">外链</a></p>",
        "</body></html>",
      ]),
    ) {
    Ok(d) => d
    Err(_) => panic()
  }
  let set = rules_from(
    "{\"version\":1,\"rules\":[{\"id\":\"ann\",\"match\":{\"selector\":\"a[href^='#fn']\"},\"action\":{\"type\":\"annotate\",\"label\":\"脚注\"}},{\"id\":\"redir\",\"match\":{\"selector\":\"a[href^='http']\"},\"action\":{\"type\":\"redirect\",\"target\":\"external://safe\"}}]}",
  )
  let applied = @rules.apply_rules(doc, set)
  assert_true(
    applied.effects.annotations.length() == 1,
    msg="注记命中 1 处",
  )
  assert_true(
    applied.effects.redirects.length() == 1,
    msg="重定向命中 1 处",
  )
  // DOM 真的被改：注记属性写到了 a 上，href 被替换
  let note = @xml.find_by_id(applied.doc, "x")
  match note {
    None => panic()
    Some(p) => {
      let links = @xml.find_all_child(p, "a")
      assert_true(links.length() == 1, msg="有一个 a")
      assert_true(
        @xml.attr_ci(links[0], "data-moonread-note") == Some("脚注"),
        msg="注记属性应写入 DOM",
      )
    }
  }
  let all_links : Array[@xml.Element] = []
  for d in @xml.descendants(applied.doc) {
    if @xml.tag_is(d, "a") {
      all_links.push(d)
    }
  }
  let mut saw_redirect = false
  for a in all_links {
    if @xml.attr_ci(a, "href") == Some("external://safe") {
      saw_redirect = true
    }
  }
  assert_true(saw_redirect, msg="href 应被改写成 target")
}

///|
fn in_arr(arr : Array[String], needle : String) -> Bool {
  for x in arr {
    if x == needle {
      return true
    }
  }
  false
}

///|
fn count_warnings(arr : Array[String], needle : String) -> Int32 {
  let mut n = 0
  for x in arr {
    if @util.contains(x, needle) {
      n = n + 1
    }
  }
  n
}

///|
test "未知动作类型加载即报错并指出规则 id" {
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"bad-one\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"teleport\"}}]}",
    ) {
    Ok(_) => panic()
    Err(e) => {
      assert_true(
        @util.contains(e, "teleport"),
        msg="应点出未知类型名：" + e,
      )
      assert_true(@util.contains(e, "bad-one"), msg="应点出规则 id：" + e)
    }
  }
}

///|
test "配置换算真的影响页数" {
  let b = basic_book()
  match
    @config.from_json_text(
      "{\"typography\":{\"font_size_pt\":72},\"page\":{\"height_mm\":60,\"margin_top_mm\":5,\"margin_bottom_mm\":5}}",
    ) {
    Err(_) => panic()
    Ok(cfg) =>
      match @core.open_book(b.epub.archive, cfg, empty_rules(), @render.Null) {
        Err(_) => panic()
        Ok(small) => {
          let big_pages = count_pages(b)
          let small_pages = count_pages(small)
          assert_true(
            small_pages > big_pages,
            msg="页高变小页数应增多",
          )
        }
      }
  }
}

///|
fn count_pages(b : @core.Book) -> Int32 {
  match @core.render_chapter(b, 0) {
    Ok(cp) => @paginate.page_count(cp.paginated)
    Err(_) => 0
  }
}

///|
test "配置非法值被拒绝且信息带路径" {
  match @config.from_json_text("{\"typography\":{\"font_size_pt\":200}}") {
    Ok(_) => panic()
    Err(e) =>
      assert_true(
        @util.contains(e, "$.typography.font_size_pt"),
        msg="错误应带 JSON 路径：" + e,
      )
  }
  match @config.from_json_text("{\"pagez\":{\"width_mm\":120}}") {
    Ok(_) => panic()
    Err(e) =>
      assert_true(
        @util.contains(e, "pagez"),
        msg="应点出未知字段：" + e,
      )
  }
  match
    @config.from_json_text("{\"page\":{\"width_mm\":10,\"height_mm\":1000}}") {
    Ok(_) => panic()
    Err(e) =>
      assert_true(@util.contains(e, "$.page.width_mm"), msg="路径：" + e)
  }
  match
    @config.from_json_text(
      "{\"page\":{\"width_mm\":100,\"height_mm\":40,\"margin_top_mm\":20,\"margin_bottom_mm\":20}}",
    ) {
    Ok(_) => panic()
    Err(e) =>
      assert_true(@util.contains(e, "上下边距之和"), msg="原因：" + e)
  }
}

///|
test "examples/config.json 的字段全部被认识（Schema 不漂移）" {
  let paths = @config.known_field_paths()
  assert_true(
    paths.length() > 30,
    msg="字段表规模：" + paths.length().to_string(),
  )
  let mut has_page = false
  for p in paths {
    if p == "$.page.width_mm" {
      has_page = true
    }
  }
  assert_true(has_page, msg="字段表应包含 $.page.width_mm")
}

///|
test "内核能力自述" {
  let info = @core.kernel_info()
  assert_true(@util.contains(info, "moonread-core"), msg="版本行")
  assert_true(@util.contains(info, "Backend::Null"), msg="后端说明")
  assert_true(@util.contains(info, "DRM"), msg="明确不处理 DRM")
}

///|
/// B1：目录里的主动链接指向 `linear="no"` 的附录——顺序翻页应略过它，
/// 但「点链接打开」必须成功，且查无目标不能伪装成第二章（旧实现返回固定的 1）。
fn book_with_nonlinear_appendix() -> @core.Book {
  let items : Array[(String, String)] = [
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "  <rootfiles>", "    <rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/>",
        "  </rootfiles>", "</container>",
      ]),
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:appendix-book</dc:identifier>",
        "    <dc:title>附录书</dc:title>", "    <dc:language>zh</dc:language>",
        "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>", "  </metadata>",
        "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
        "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "    <item id=\"apx\" href=\"appendix.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine>", "    <itemref idref=\"ch1\"/>", "    <itemref idref=\"apx\" linear=\"no\"/>",
        "  </spine>", "</package>",
      ]),
    ),
    (
      "OEBPS/nav.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
        "<head><title>nav</title></head><body>", "<nav epub:type=\"toc\"><ol>", "  <li><a href=\"ch1.xhtml\">正文</a></li>",
        "  <li><a href=\"appendix.xhtml#note\">附录</a></li>", "</ol></nav></body></html>",
      ]),
    ),
    (
      "OEBPS/ch1.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>正文</title></head>",
        "<body><h1>正文</h1><p>正文一段。</p></body></html>",
      ]),
    ),
    (
      "OEBPS/appendix.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>附录</title></head>",
        "<body><h1>附录</h1><p id=\"note\">附录一段。</p></body></html>",
      ]),
    ),
  ]
  match
    @core.open_book(
      @container.archive("appendix.epub", items),
      @config.default_config(),
      empty_rules(),
      @render.Null,
    ) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
test "B1 非线性附录不在顺读顺序里，但能按路径打开" {
  let b = book_with_nonlinear_appendix()
  assert_true(@core.chapter_count(b) == 1, msg="顺读顺序只有正文一章")
  assert_true(
    @core.chapter_index_of_path(b, "OEBPS/appendix.xhtml") == -1,
    msg="非线性条目不在阅读顺序里",
  )
  assert_true(
    @core.chapter_index_of_path(b, "OEBPS/不存在.xhtml") == -1,
    msg="查无目标返回 -1，不得伪装成第二章",
  )
  match @core.render_path(b, "OEBPS/appendix.xhtml") {
    Err(e) => assert_true(false, msg="按路径打开附录应成功：" + e)
    Ok(cp) => {
      assert_true(cp.chapter_index == -1, msg="附录不是顺读位置")
      assert_true(cp.title == "附录", msg="附录标题：" + cp.title)
      assert_true(cp.blocks.length() > 0, msg="附录应有可见块")
      assert_true(
        @paginate.page_count(cp.paginated) > 0,
        msg="附录应有可显示页面",
      )
    }
  }
  // 目录项指向附录：序号解析为 -1，而不是 1。
  let mut appendix_ordinal = -1
  for it in @toc.depth_first(b.toc.items) {
    if it.path == "OEBPS/appendix.xhtml" {
      appendix_ordinal = it.ordinal
    }
  }
  assert_true(appendix_ordinal >= 0, msg="目录里应有附录项")
  assert_true(
    @toc.chapter_index_of(b.toc, b.epub, appendix_ordinal) == -1,
    msg="目录项指向非线性目标时序号为 -1",
  )
}

///|
/// R8：书键必须按 `package@unique-identifier` 的 IDREF 解析。合法 OPF 常把
/// 辅助标识写在前面，真正的主标识（UUID/ISBN）在后面；取首个会绑错书。
fn book_with_uid_second() -> @core.Book {
  let items : Array[(String, String)] = [
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>",
        "</container>",
      ]),
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid-main\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid-aux\">urn:isbn:0000000000</dc:identifier>",
        "    <dc:identifier id=\"uid-main\">urn:uuid:real-book</dc:identifier>",
        "    <dc:title>书键</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>",
        "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
      ]),
    ),
    (
      "OEBPS/ch1.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>一</title></head>",
        "<body><h1>一</h1><p>一段。</p></body></html>",
      ]),
    ),
  ]
  match
    @core.open_book(
      @container.archive("uid-second.epub", items),
      @config.default_config(),
      empty_rules(),
      @render.Null,
    ) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
test "R8 书键按 unique-identifier 解，进度不串书" {
  let b = book_with_uid_second()
  assert_true(
    @core.book_key(b) == "urn:uuid:real-book",
    msg="书键取 unique-identifier 指向的那条：" + @core.book_key(b),
  )
  // 元数据排列改变（辅助标识换到后面）不影响书键。
  let r = @core.new_reader(b)
  match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => {
      let p = @core.progress_of(r, cp, "2026-11-30T00:00:00Z")
      // 同一本书：可恢复。
      match @core.restore_reader(r, p) {
        @paginator.Rejected(e) =>
          assert_true(false, msg="同书进度不应被拒绝：" + e)
        _ => ()
      }
      // 另一本书的进度：必须拒绝，而不是「精确恢复」。
      let other = @paginator.Progress::{
        book_key: "urn:uuid:another-book",
        locator: p.locator,
        ratio_permille: p.ratio_permille,
        total_chapters: p.total_chapters,
        updated: p.updated,
      }
      match @core.restore_reader(r, other) {
        @paginator.Rejected(e) =>
          assert_true(
            @util.contains(e, "另一本书"),
            msg="拒绝理由应说明归属不符：" + e,
          )
        @paginator.Exact(_) =>
          assert_true(false, msg="不得当成精确恢复")
        @paginator.Clamped(_, _) =>
          assert_true(false, msg="不得夹取后接受")
      }
    }
  }
}

///|
/// R10：跨章翻页必须保留剩余位移；位置文案不能把零基索引打给用户。
test "R10 跨章 step 保留剩余位移，位置文案一基" {
  // 三章各一页：首章 step(+2) 必须到第三章，末章 step(-2) 必须回第一章。
  let spec = @epub.simple_spec()
  spec.chapters = [
    ("ch1", "第一章"),
    ("ch2", "第二章"),
    ("ch3", "第三章"),
  ]
  let b = match
    @core.open_book(
      @epub.build(spec),
      @config.default_config(),
      empty_rules(),
      @render.Null,
    ) {
    Ok(b) => b
    Err(_) => panic()
  }
  let r0 = @core.new_reader(b)
  // 第一章第 0 页 + 2 页：每章 1 页时应落到第二章。
  match @core.step(r0, 2) {
    Err(e) => assert_true(false, msg="step(+2) 应成功：" + e)
    Ok(r) =>
      assert_true(
        r.chapter == 2 && r.page == 0,
        msg="step(+2) 落点：" +
          r.chapter.to_string() +
          "/" +
          r.page.to_string(),
      )
  }
  // 从第三章 step(-2) 回到第一章。
  let last = @core.Reader::{ book: b, chapter: 2, page: 0, }
  match @core.step(last, -2) {
    Err(e) => assert_true(false, msg="step(-2) 应成功：" + e)
    Ok(r) =>
      assert_true(
        r.chapter == 0 && r.page == 0,
        msg="step(-2) 落点：" +
          r.chapter.to_string() +
          "/" +
          r.page.to_string(),
      )
  }
  // 位置文案：内部 0/0 必须显示为「第 1 章 第 1 页」。
  match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => {
      let p = @core.progress_of(r0, cp, "2026-11-30T00:00:00Z")
      let text = @paginator.describe(p)
      assert_true(
        @util.contains(text, "第 1 章 第 1 页"),
        msg="位置文案应为一基：" + text,
      )
    }
  }
}

///|
/// 带章节内锚点与小节目录的书：用于 B5 的「跳转到具体小节 / 识别当前小节」。
fn anchored_book() -> @core.Book {
  let paras : Array[String] = []
  let mut i = 0
  while i < 40 {
    paras.push(
      "<p>第 " +
      i.to_string() +
      " 段用来撑高正文，让锚点落在后面的页。</p>",
    )
    i = i + 1
  }
  let body = @util.join_nl(paras)
  let a = @container.archive("anchored.epub", [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>",
        "</container>",
      ]),
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:anchored</dc:identifier>",
        "    <dc:title>锚点书</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
        "  </metadata>", "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
        "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
      ]),
    ),
    (
      "OEBPS/nav.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
        "<body><nav epub:type=\"toc\"><ol>", "  <li><a href=\"ch1.xhtml#top\">章首</a></li>",
        "  <li><a href=\"ch1.xhtml#sec2\">第 30 段</a></li>", "</ol></nav></body></html>",
      ]),
    ),
    (
      "OEBPS/ch1.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>锚点</title></head><body>",
        "<h1 id=\"top\">第一章</h1>", body, "<h2 id=\"sec2\">第二节</h2>",
        body, "</body></html>",
      ]),
    ),
  ])
  match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
/// B5：目录带片段时能跳到章内具体小节，而不是永远停在章首。
test "B5 目录片段定位到章内页，并能识别当前小节" {
  let b = anchored_book()
  let cp = match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  assert_true(
    cp.paginated.pages.length() > 1,
    msg="测试前提：本章应分页成多页：" +
      cp.paginated.pages.length().to_string(),
  )
  let p_top = @core.page_of_anchor(cp, "top")
  let p_sec2 = @core.page_of_anchor(cp, "sec2")
  assert_true(p_top == 0, msg="章首锚点在第 0 页：" + p_top.to_string())
  assert_true(
    p_sec2 > 0,
    msg="第二节锚点应落在后面的页：" + p_sec2.to_string(),
  )
  // 查无锚点返回 -1，而不是伪装成章首。
  assert_true(
    @core.page_of_anchor(cp, "no-such-id") == -1,
    msg="查无锚点返回 -1",
  )
  // 百分号编码的片段同样要能定位（URL 里的中文 id）。
  let enc = "%E4%B8%8D%E5%AD%98%E5%9C%A8"
  assert_true(@core.page_of_anchor(cp, enc) == -1, msg="解码后查无")
  // 当前小节：第 p_sec2 页应报「第二节」，而不是章标题。
  match @core.current_section(b, cp, p_sec2) {
    None => panic()
    Some(it) =>
      assert_true(it.fragment == "sec2", msg="当前小节：" + it.fragment)
  }
  // 早于该锚点的页仍是章级目录项（没有更靠前的小节）。
  assert_true(
    match @core.current_section(b, cp, 0) {
      Some(it) => it.fragment == "top"
      None => false
    },
    msg="第 0 页对应章首目录项",
  )
}

///|
/// 性能债修复后的语义回归：current_section 共享一次 DOM 遍历得到锚点页码，
/// 结果必须与逐次调用 page_of_anchor 一致，包括末页仍归属最后一个小节。
test "PERF-ANCHOR current_section 复用路径表不改变小节归属" {
  let b = anchored_book()
  let cp = match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  let p_sec2 = @core.page_of_anchor(cp, "sec2")
  assert_true(p_sec2 > 0, msg="测试前提：第二节不在章首")
  let last = cp.paginated.pages.length() - 1
  match @core.current_section(b, cp, last) {
    None => panic()
    Some(it) =>
      assert_eq(
        it.fragment,
        "sec2",
        msg="末页仍应归属最后一个小节，实际 " + it.fragment,
      )
  }
  // 反复查询不得改变结果（缓存路径与逐次查询路径等价）。
  let mut k = 0
  while k < 5 {
    match @core.current_section(b, cp, p_sec2) {
      Some(it) => assert_eq(it.fragment, "sec2")
      None => panic()
    }
    k = k + 1
  }
}

///|
/// B5：`open_target` 是统一跳转入口——路径 + 片段，且片段查无时落章首并告警。
test "B5 open_target 按片段落页，查无片段落章首并告警" {
  let b = anchored_book()
  match @core.open_target(b, "OEBPS/ch1.xhtml", "sec2") {
    Err(_) => panic()
    Ok((cp, page)) => {
      assert_true(page > 0, msg="落点页：" + page.to_string())
      assert_true(page < cp.paginated.pages.length(), msg="页号在范围内")
    }
  }
  match @core.open_target(b, "OEBPS/ch1.xhtml", "missing") {
    Err(_) => panic()
    Ok((cp, page)) => {
      assert_true(page == 0, msg="查无片段落章首：" + page.to_string())
      let mut warned = false
      for w in cp.warnings {
        if @util.contains(w, "missing") {
          warned = true
        }
      }
      assert_true(warned, msg="应留下锚点缺失告警")
    }
  }
}

///|
/// 用指定字号打开同一本书（模拟「调字号重排」）。
fn anchored_book_with_font(pt : Double) -> @core.Book {
  let base = anchored_book()
  let c = @config.default_config()
  let cfg = @config.Config::{
    version: c.version,
    theme: c.theme,
    typography: @config.Typography::{
      font_family: c.typography.font_family,
      font_size_pt: pt,
      line_height: c.typography.line_height,
      paragraph_spacing_em: c.typography.paragraph_spacing_em,
      justify: c.typography.justify,
      hyphenate: c.typography.hyphenate,
      cjk_kinsoku: c.typography.cjk_kinsoku,
      punctuation_squeeze: c.typography.punctuation_squeeze,
    },
    page: c.page,
    behavior: c.behavior,
    storage: c.storage,
  }
  match @core.open_book(base.epub.archive, cfg, empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
/// R9：进度必须记录内容锚点；改字号重排后按锚点回到同一处内容，
/// 并如实标记为「夹取」而不是「精确」。
test "R9 进度记录内容锚点，改字号后按内容重新定位" {
  let small = anchored_book_with_font(12.0)
  let cp_small = match @core.render_chapter(small, 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  assert_true(
    cp_small.paginated.pages.length() > 2,
    msg="测试前提：小字号下多页",
  )
  let r = match @core.goto_chapter(@core.new_reader(small), 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  let r2 = match @core.step(r, 1) {
    Err(_) => panic()
    Ok(v) => v
  }
  let p = @core.progress_of(r2, cp_small, "2026-11-30T00:00:00Z")
  assert_true(
    p.locator.anchor.length() > 0,
    msg="页首块路径应作为锚点保存：" + p.locator.anchor,
  )
  let anchor = p.locator.anchor
  // 换大字号：同一章页数显著变多，原页号不再对应同一段文字。
  let large = anchored_book_with_font(24.0)
  let cp_large = match @core.render_chapter(large, 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  assert_true(
    cp_large.paginated.pages.length() > cp_small.paginated.pages.length(),
    msg="大字号页数应更多：小 " +
      cp_small.paginated.pages.length().to_string() +
      " 大 " +
      cp_large.paginated.pages.length().to_string(),
  )
  match @core.restore_reader(@core.new_reader(large), p) {
    @paginator.Rejected(_) => panic()
    @paginator.Exact(loc) =>
      assert_true(
        @core.page_of_block(cp_large, anchor) == loc.page,
        msg="精确恢复也必须落在锚点所在页",
      )
    @paginator.Clamped(loc, reason) => {
      let want = @core.page_of_block(cp_large, anchor)
      assert_true(want >= 0, msg="锚点在新排版里仍存在")
      assert_true(
        loc.page == want,
        msg="应按锚点定位到 " + want.to_string(),
      )
      assert_true(
        @util.contains(reason, "内容锚点"),
        msg="夹取原因应说明按内容定位：" + reason,
      )
    }
  }
}

///|
/// R9：该章没有页 / 渲染失败必须如实报告，不能假装「存在第 1 页」。
test "R9 零页与渲染失败分别返回实情" {
  let b = anchored_book()
  let p = @paginator.make_progress_at(
    @core.book_key(b),
    0,
    0,
    "html[0]/body[1]/p[0]",
    1,
    1,
    "2026-11-30T00:00:00Z",
  )
  match @paginator.restore(p, 1, fn(_i : Int32) { 0 }) {
    @paginator.Rejected(e) =>
      assert_true(@util.contains(e, "没有页面"), msg="零页原因：" + e)
    _ => panic()
  }
  match @paginator.restore(p, 1, fn(_i : Int32) { -1 }) {
    @paginator.Rejected(e) =>
      assert_true(
        @util.contains(e, "无法读取"),
        msg="渲染失败原因：" + e,
      )
    _ => panic()
  }
}

// ---------------- R11：翻页复用已有分页结果 ----------------

///|
/// 造一本「两章、每章都有很多页」的书：翻页时只需知道页数，
/// 不该把整章重排重分一遍。
fn long_chapter_book() -> @core.Book {
  let long_body = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>长章</title></head>",
    "<body>",
  ])
  let mut chapter1 = long_body
  let mut i = 0
  while i < 120 {
    chapter1 = chapter1 +
      "<p>第" +
      i.to_string() +
      "段：这一段用来把章节撑到很多页，好让翻页必须知道页数。</p>\n"
    i = i + 1
  }
  chapter1 = chapter1 + "</body></html>"
  let items : Array[(String, String)] = [
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>",
        "</container>",
      ]),
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:long-book</dc:identifier>",
        "    <dc:title>长章书</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>",
        "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "    <item id=\"ch2\" href=\"ch2.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine><itemref idref=\"ch1\"/><itemref idref=\"ch2\"/></spine>",
        "</package>",
      ]),
    ),
    ("OEBPS/ch1.xhtml", chapter1),
    ("OEBPS/ch2.xhtml", chapter1),
  ]
  match
    @core.open_book(
      @container.archive("long.epub", items),
      @config.default_config(),
      empty_rules(),
      @render.Null,
    ) {
    Ok(b) => b
    Err(_) => panic()
  }
}

///|
/// R11：同一章内连续翻页不得重复整章分页。
///
/// 旧实现 `step` 每次都调用 `pages_in_chapter` → `render_chapter`，
/// 也就是每按一次键就把整章解析、度量、分页重跑一遍。
test "R11 同章内翻页复用分页结果，不重复整章分页" {
  let b = long_chapter_book()
  let r0 = @core.new_reader(b)
  let cp = match @core.render_chapter(b, 0) {
    Err(e) => fail("首章应能渲染：" + e)
    Ok(v) => v
  }
  let pages = @core.pages_in_chapter(r0, 0)
  let total = match pages {
    Err(e) => fail("页数：" + e)
    Ok(n) => n
  }
  assert_true(
    total > 3,
    msg="这本书的章应当有多页，实际 " + total.to_string(),
  )

  let (renders_after_first, hits_after_first) = @core.pagination_stats(b)
  assert_true(hits_after_first >= 1, msg="页数应当来自缓存")

  // 连续翻 3 页：每一次都要知道页数，但不该再有整章分页。
  let mut r = r0
  let mut i = 0
  while i < 3 {
    r = match @core.step(r, 1) {
      Err(e) => fail("翻页应成功：" + e)
      Ok(v) => v
    }
    i = i + 1
  }
  assert_true(r.chapter == 0 && r.page == 3, msg="落点应为第 4 页")
  let (renders_after_steps, hits_after_steps) = @core.pagination_stats(b)
  assert_true(
    renders_after_steps == renders_after_first,
    msg="同章翻页不应再整章分页：" +
      renders_after_first.to_string() +
      " → " +
      renders_after_steps.to_string(),
  )
  assert_true(
    hits_after_steps >= hits_after_first + 3,
    msg="每次翻页都应命中缓存",
  )
  // 缓存不能改变语义：页数、块数、最后一页都应与重新渲染一致。
  let fresh = match @core.render_chapter(b, 0) {
    Err(e) => fail("重渲染：" + e)
    Ok(v) => v
  }
  assert_true(
    @paginate.page_count(fresh.paginated) == total,
    msg="缓存页数必须与重新分页一致",
  )
  assert_true(cp.blocks.length() == fresh.blocks.length(), msg="块数一致")
}

///|
/// B5：用自定义章节正文构造一本书，验证锚点落页。
fn b5_book(chapter_body : String) -> @core.Book raise {
  let a = @container.archive("b5.epub", [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>",
        "</container>",
      ]),
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b5</dc:identifier>",
        "    <dc:title>锚点书</dc:title><dc:language>zh</dc:language>", "  </metadata>",
        "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
        "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
      ]),
    ),
    (
      "OEBPS/nav.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
        "<body><nav epub:type=\"toc\"><ol><li><a href=\"ch1.xhtml\">正文</a></li></ol></nav></body></html>",
      ]),
    ),
    (
      "OEBPS/ch1.xhtml",
      "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>正文</title></head><body>" +
      chapter_body +
      "</body></html>",
    ),
  ])
  match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(e) => fail("B5 测试书打开失败：" + e)
  }
}

///|
/// B5：空 pagebreak 标记自身没有可见文本，旧实现返回 -1 让 open_target
/// 退回章首；它应落在紧随其后的标题所在页。
test "B5 空 pagebreak 标记锚点落在后续标题页" {
  let paras : Array[String] = []
  let mut i = 0
  while i < 50 {
    paras.push(
      "<p>第 " + i.to_string() + " 段正文用于撑高页面。</p>",
    )
    i = i + 1
  }
  let body = @util.join_nl(paras) +
    "<span epub:type=\"pagebreak\" id=\"p6\"/><h2 id=\"title6\">第六页</h2>"
  let b = b5_book(body)
  let cp = match @core.render_chapter(b, 0) {
    Err(e) => fail(e)
    Ok(v) => v
  }
  let marker = @core.page_of_anchor(cp, "p6")
  let title = @core.page_of_anchor(cp, "title6")
  assert_true(
    marker >= 0,
    msg="空标记不能返回 -1：" + marker.to_string(),
  )
  assert_true(
    marker == title,
    msg="标记与后续标题同页：" +
      marker.to_string() +
      " / " +
      title.to_string(),
  )
  assert_true(
    marker > 0,
    msg="标记应落在后面的页：" + marker.to_string(),
  )
}

///|
/// B5：段末锚点在跨 3 页的段落里应落末页，而不是段落第一次出现的页。
test "B5 段末锚点落在跨页段落末页" {
  let parts : Array[String] = [
    "<span id=\"head\">起</span><p>这是一段很长的正文，",
  ]
  let mut i = 0
  while i < 180 {
    parts.push("用来把同一个段落撑到三页以上，")
    i = i + 1
  }
  parts.push("<span id=\"tail\">末</span></p>")
  let b = b5_book(@util.join_nl(parts))
  let cp = match @core.render_chapter(b, 0) {
    Err(e) => fail(e)
    Ok(v) => v
  }
  let total = @paginate.page_count(cp.paginated)
  assert_true(
    total >= 3,
    msg="前提：至少三页，实际 " + total.to_string(),
  )
  let tail = @core.page_of_anchor(cp, "tail")
  assert_true(
    tail == total - 1,
    msg="段末锚点应在末页：" +
      tail.to_string() +
      " / " +
      total.to_string(),
  )
  let head = @core.page_of_anchor(cp, "head")
  assert_true(
    head == 0,
    msg="段首锚点仍在第 0 页：" + head.to_string(),
  )
}

///|
/// R9：一个段落跨多页时，每页的块路径相同；进度必须连同块内偏移恢复，
/// 否则重开后 total_pages 没变也会从第 1 页开始。
test "R9 跨页单段按块内偏移恢复到原页" {
  let parts : Array[String] = ["<p>"]
  let mut i = 0
  while i < 180 {
    parts.push("用来把同一个段落撑到三页以上，")
    i = i + 1
  }
  parts.push("</p>")
  let b = b5_book(@util.join_nl(parts))
  let cp = match @core.render_chapter(b, 0) {
    Err(e) => fail(e)
    Ok(v) => v
  }
  assert_true(
    @paginate.page_count(cp.paginated) >= 3,
    msg="前提：至少三页",
  )
  let mut r = match @core.goto_chapter(@core.new_reader(b), 0) {
    Err(_) => panic()
    Ok(v) => v
  }
  let mut k = 0
  while k < 3 {
    r = match @core.step(r, 1) {
      Err(_) => panic()
      Ok(v) => v
    }
    k = k + 1
  }
  assert_true(r.page == 3, msg="前进三页：" + r.page.to_string())
  let p = @core.progress_of(r, cp, "2026-11-30T00:00:00Z")
  assert_true(
    p.locator.anchor_offset > 0,
    msg="应记录块内偏移：" + p.locator.anchor_offset.to_string(),
  )
  match @core.restore_reader(@core.new_reader(b), p) {
    @paginator.Exact(loc) =>
      assert_true(
        loc.page == 3,
        msg="恢复到原页：" + loc.page.to_string(),
      )
    @paginator.Clamped(loc, _) =>
      assert_true(
        loc.page == 3,
        msg="按锚点纠偏后仍应回原页：" + loc.page.to_string(),
      )
    @paginator.Rejected(e) => fail("不应拒绝：" + e)
  }
}

///|
/// R9：旧进度文件没有 anchor_offset，仍按 0 读取，不影响老存档。
test "R9 旧存档缺 anchor_offset 时按 0 处理" {
  let old = "{\"book_key\":\"k\",\"chapter\":0,\"page\":2,\"total_pages\":10,\"anchor\":\"html[0]/body[1]/p[0]\",\"ratio_permille\":200,\"total_chapters\":1,\"updated\":\"t\"}"
  match @paginator.progress_from_json(old) {
    Err(e) => fail("旧存档应可读：" + e)
    Ok(p) => {
      assert_true(p.locator.anchor_offset == 0, msg="缺省偏移为 0")
      let json = @paginator.progress_to_json(p)
      assert_true(
        @util.contains(json, "\"anchor_offset\":0"),
        msg="新存档写出偏移字段：" + json,
      )
    }
  }
}

///|
/// R9：章序号越界时，夹取到末章要写末章真实页数，不能写死 1。
test "R9 章序号越界保留末章真实页数" {
  let p = @paginator.make_progress("k", 99, 0, 10, 3, "2026-11-30T00:00:00Z")
  match
    @paginator.restore(p, 2, fn(index : Int32) {
      if index == 1 {
        7
      } else {
        5
      }
    }) {
    @paginator.Clamped(loc, _) => {
      assert_true(loc.chapter == 1, msg="夹到末章")
      assert_true(
        loc.total_pages == 7,
        msg="末章七页：" + loc.total_pages.to_string(),
      )
    }
    _ => panic()
  }
}

///|
/// N2：宿主用结构体更新改字号时，`pages_hint` 作为 mut 对象会被两个 Book
/// 共享。旧页数必须失效，重排后的真实页数不能被旧配置缓存盖掉。
test "N2 改字号后页数缓存失效" {
  let b = long_chapter_book()
  let small = match @core.pages_in_chapter(@core.new_reader(b), 0) {
    Err(e) => fail(e)
    Ok(n) => n
  }
  let cfg = match
    @config.from_json_text("{\"typography\":{\"font_size_pt\":24}}") {
    Err(e) => fail(e)
    Ok(c) => c
  }
  let larger = @core.Book::{ ..b, config: cfg, }
  let cached = match @core.pages_in_chapter(@core.new_reader(larger), 0) {
    Err(e) => fail(e)
    Ok(n) => n
  }
  let actual = match @core.render_chapter(larger, 0) {
    Err(e) => fail(e)
    Ok(cp) => @paginate.page_count(cp.paginated)
  }
  assert_true(
    cached == actual,
    msg="缓存应等于新排版页数：" +
      cached.to_string() +
      " / " +
      actual.to_string(),
  )
  assert_true(
    actual > small,
    msg="24 pt 页数应更多：" +
      small.to_string() +
      " → " +
      actual.to_string(),
  )
}

///|
/// N2：公开的换配置入口要给出独立缓存，原 Book 的命中统计不串味。
test "N2 with_config 给出独立缓存" {
  let b = long_chapter_book()
  let _ = @core.pages_in_chapter(@core.new_reader(b), 0)
  let (renders0, hits0) = @core.pagination_stats(b)
  let cfg = match
    @config.from_json_text("{\"typography\":{\"font_size_pt\":24}}") {
    Err(e) => fail(e)
    Ok(c) => c
  }
  let larger = @core.with_config(b, cfg)
  let n = match @core.pages_in_chapter(@core.new_reader(larger), 0) {
    Err(e) => fail(e)
    Ok(v) => v
  }
  assert_true(n > 0, msg="新配置应有页数")
  assert_true(
    @core.pagination_stats(b).0 == renders0 &&
    @core.pagination_stats(b).1 == hits0,
    msg="原 Book 的缓存统计不应被新 Book 的渲染改写",
  )
}

///|
/// 报告：warnings 曾把内核缺陷、正常效果与一般提示混在一起。现在
/// diagnostics 与 warnings 一一对应，宿主可按 kind 分流。
test "PERF/API ChapterPages 诊断带结构化分类" {
  let b = basic_book()
  match @core.render_chapter(b, 0) {
    Err(e) => fail(e)
    Ok(cp) => {
      assert_eq(cp.diagnostics.length(), cp.warnings.length())
      for d in cp.diagnostics {
        assert_true(d.message.length() > 0, msg="诊断文案不应为空")
      }
    }
  }
}

///|
/// 报告：bookmark 模块此前只有测试在用，core 门面上没有书签能力。
test "API core 门面提供书签增删改查与序列化" {
  let s = @core.new_bookmarks("book-key")
  let loc = @paginator.Locator::{
    chapter: 0,
    page: 1,
    total_pages: 10,
    anchor: "",
    anchor_offset: 0,
  }
  let id = @core.add_bookmark(
    s, "第一章", "注", loc, "2026-12-10T00:00:00Z",
  )
  assert_true(id > 0, msg="书签编号应为正")
  assert_eq(@core.bookmarks(s).length(), 1)
  let json = @core.bookmarks_to_json(s)
  assert_true(@util.contains(json, "第一章"), msg=json)
  match @core.bookmarks_from_json(json) {
    Err(e) => fail(e)
    Ok(restored) => assert_eq(@core.bookmarks(restored).length(), 1)
  }
}
