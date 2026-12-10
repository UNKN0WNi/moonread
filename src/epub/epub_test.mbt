///|
/// EPUB 容器层集成测试（ / 出口条件 / 出口条件的可断言版本）。
fn open_fixture(name : String) -> @epub.EpubBook {
  let specs = @epub.all_fixtures()
  let mut picked : @epub.FixtureSpec? = None
  for kv in specs {
    if kv.0 == name {
      picked = Some(kv.1)
    }
  }
  match picked {
    None => panic()
    Some(sp) =>
      match @epub.open(@epub.build(sp)) {
        Ok(b) => b
        Err(_) => panic()
      }
  }
}

///|
fn open_result(name : String) -> Result[@epub.EpubBook, String] {
  let specs = @epub.all_fixtures()
  let mut picked : @epub.FixtureSpec? = None
  for kv in specs {
    if kv.0 == name {
      picked = Some(kv.1)
    }
  }
  match picked {
    None => Err("没有这个 fixture")
    Some(sp) => @epub.open(@epub.build(sp))
  }
}

///|
fn warning_count(b : @epub.EpubBook, needle : String) -> Int32 {
  let mut n = 0
  for w in b.warnings {
    if @util.contains(w, needle) {
      n = n + 1
    }
  }
  n
}

///|
test "EPUB3 基本书：元数据 / 清单 / spine / 章节 / 目录" {
  let b = open_fixture("epub3-basic")
  assert_true(
    b.metadata.title == "MoonRead 样例",
    msg="标题：" + b.metadata.title,
  )
  assert_true(b.metadata.language == "zh", msg="语言")
  assert_true(@epub.primary_creator(b.metadata) == "MOONBIT", msg="作者")
  assert_true(
    @util.contains(b.metadata.modified, "2026-11-19"),
    msg="dcterms:modified：" + b.metadata.modified,
  )
  assert_true(
    b.opf_path == "OEBPS/content.opf",
    msg="OPF 路径：" + b.opf_path,
  )
  assert_true(b.package_version == "3.0", msg="package version")
  assert_true(b.container_version == "1.0", msg="container version")
  assert_true(
    b.manifest.length() == 4,
    msg="manifest 4 项（nav/ch1/ch2/css）",
  )
  assert_true(b.spine.length() == 2, msg="spine 2 项")
  assert_true(@epub.chapter_paths(b).length() == 2, msg="两章")
  assert_true(
    @epub.chapter_paths(b)[0] == "OEBPS/ch1.xhtml",
    msg="章节顺序即 spine 顺序",
  )
  assert_true(@epub.css_paths(b).length() == 1, msg="一份 CSS")
  assert_true(
    b.warnings.length() == 0,
    msg="规范文档不应有告警：" + @epub.report(b),
  )
}

///|
test "章节正文可读（渲染层输入）" {
  let b = open_fixture("epub3-basic")
  match @epub.read_chapter(b, 0) {
    Err(_) => panic()
    Ok(text) => {
      assert_true(
        @util.contains(text, "Hello from MoonBit."),
        msg="正文含样例段落",
      )
      assert_true(
        @util.contains(text, "<h1>第一章</h1>"),
        msg="正文含标题",
      )
    }
  }
  assert_true(
    match @epub.read_chapter(b, 9) {
      Err(_) => true
      Ok(_) => false
    },
    msg="越界序号返回错误而非 panic",
  )
  assert_true(@epub.read_all_css(b).length() == 1, msg="CSS 源码可读")
}

///|
test "EPUB3 nav 目录树" {
  let b = open_fixture("epub3-basic")
  assert_true(b.nav_toc.length() == 2, msg="两个目录项")
  assert_true(b.nav_toc[0].label == "第一章", msg="目录标题")
  assert_true(b.nav_toc[0].path == "OEBPS/ch1.xhtml", msg="目录路径")
  assert_true(@epub.count_nav_points(b.nav_toc) == 2, msg="无嵌套")
  assert_true(b.ncx_toc.length() == 0, msg="无 NCX")
}

///|
test "EPUB2 + NCX 双支持" {
  let b = open_fixture("epub2-ncx")
  assert_true(b.package_version == "2.0", msg="package version 2.0")
  assert_true(b.ncx_toc.length() == 2, msg="NCX 两项")
  assert_true(b.ncx_toc[1].label == "第二章", msg="NCX 标签")
  assert_true(b.nav_toc.length() == 0, msg="无 nav")
  // spine@toc 指向 NCX，但 NCX 不在 spine 里：它只是目录资源，不是章节（T1）。
  assert_true(@epub.chapter_paths(b).length() == 2, msg="NCX 不计入章节")
  // `dcterms:modified` 是 EPUB 3 的要求：合法 EPUB 2 缺它不该报警（B11）。
  assert_true(
    warning_count(b, "dcterms:modified") == 0,
    msg="EPUB2 缺 modified 不应告警",
  )
}

///|
test "缺 nav：降级可用" {
  let b = open_fixture("no-nav")
  assert_true(@epub.chapter_paths(b).length() == 2, msg="正文仍可读")
  assert_true(b.nav_toc.length() == 0, msg="目录为空")
  assert_true(
    warning_count(b, "properties=nav") == 1,
    msg="应告警缺少 nav",
  )
}

///|
test "缺 container.xml：扫描 *.opf 降级" {
  let b = open_fixture("no-container")
  assert_true(
    b.opf_path == "OEBPS/content.opf",
    msg="扫描定位 OPF：" + b.opf_path,
  )
  assert_true(@epub.chapter_paths(b).length() == 2, msg="章节仍完整")
  assert_true(warning_count(b, "container.xml") >= 1, msg="应告警")
}

///|
test "mimetype 不在首位：告警但不失败" {
  let b = open_fixture("mimetype-last")
  assert_true(warning_count(b, "mimetype") == 1, msg="mimetype 顺序告警")
  assert_true(@epub.chapter_paths(b).length() == 2, msg="仍可阅读")
}

///|
test "spine 引用不存在的 idref：降级保留" {
  let b = open_fixture("broken-idref")
  assert_true(b.spine.length() == 3, msg="三条 itemref")
  assert_true(!b.spine[2].resolved, msg="第三条未解析")
  assert_true(b.spine[2].idref == "ghost", msg="保留 idref 供诊断")
  assert_true(@epub.chapter_paths(b).length() == 2, msg="章节数不受影响")
  assert_true(warning_count(b, "ghost") == 1, msg="告警点名 ghost")
}

///|
test "非法 OPF：返回 Err 且不 panic" {
  match open_result("malformed-opf") {
    Ok(_) => panic()
    Err(e) => assert_true(e.length() > 0, msg="错误信息非空：" + e)
  }
}

///|
test "加密检测：仅提示不解密" {
  let b = open_fixture("encrypted")
  assert_true(b.encryption.encrypted, msg="应检测到加密")
  assert_true(
    @util.contains(b.encryption.schemes, "rsa-oaep"),
    msg="算法登记：" + b.encryption.schemes,
  )
  assert_true(
    @util.contains(b.encryption.message, "不实现解密"),
    msg="提示语",
  )
  assert_true(warning_count(b, "加密") >= 1, msg="告警包含加密")
}

///|
test "封面解析：meta name=cover 与 cover-image" {
  let b = open_fixture("with-cover")
  assert_true(
    b.metadata.cover_path == "OEBPS/cover.png",
    msg="封面路径：" + b.metadata.cover_path,
  )
  assert_true(@epub.image_paths(b).length() == 1, msg="manifest 图片一项")
}

///|
test "无 CSS：css_paths 为空但仍可打开" {
  let b = open_fixture("no-css")
  assert_true(@epub.css_paths(b).length() == 0, msg="无 CSS")
  assert_true(@epub.chapter_paths(b).length() == 2, msg="正文正常")
}

///|
test "标题内实体会被解码" {
  let b = open_fixture("entity-title")
  assert_true(
    b.metadata.title == "带实体 <标记> 的书",
    msg="解码结果：" + b.metadata.title,
  )
}

///|
test "缺作者与语言：分别告警" {
  let b = open_fixture("missing-creator-lang")
  assert_true(warning_count(b, "dc:language") == 1, msg="语言告警")
  assert_true(b.metadata.creators.length() == 0, msg="无作者不报错")
}

///|
test "零章节与三十章" {
  let b0 = open_fixture("zero-chapters")
  assert_true(@epub.chapter_paths(b0).length() == 0, msg="零章")
  assert_true(b0.spine.length() == 0, msg="空 spine")
  assert_true(warning_count(b0, "spine 为空") == 1, msg="空 spine 告警")
  let b30 = open_fixture("thirty-chapters")
  assert_true(@epub.chapter_paths(b30).length() == 30, msg="三十章")
  assert_true(@epub.count_nav_points(b30.nav_toc) == 30, msg="目录三十项")
  assert_true(b30.manifest.length() == 32, msg="nav + 30 章 + css")
}

///|
test "语料集合规模满足 （自建 ≥15）" {
  assert_true(
    @epub.all_fixtures().length() >= 15,
    msg="fixture 数量：" + @epub.all_fixtures().length().to_string(),
  )
}

///|
test "全部 fixture 打开要么成功要么清晰报错，绝不 panic" {
  let mut ok_count = 0
  let mut err_count = 0
  for kv in @epub.all_fixtures() {
    match @epub.open(@epub.build(kv.1)) {
      Ok(_) => ok_count = ok_count + 1
      Err(_) => err_count = err_count + 1
    }
  }
  assert_true(
    ok_count + err_count == @epub.all_fixtures().length(),
    msg="全部覆盖",
  )
  assert_true(
    err_count <= 1,
    msg="最多一个 fixture 应彻底失败（malformed-opf）",
  )
}

///|
test "describe / report 输出可读" {
  let b = open_fixture("epub3-basic")
  assert_true(
    @util.contains(@epub.describe(b), "标题 = MoonRead 样例"),
    msg="describe",
  )
  assert_true(
    @util.contains(@epub.describe(b), "章节数 = 2"),
    msg="章节计数",
  )
  let r = @epub.report(open_fixture("no-nav"))
  assert_true(@util.contains(r, "--- 告警 ---"), msg="report 带告警段")
}

///|
test "严格模式与默认模式的差异被记录" {
  match open_result("no-container") {
    Err(_) => panic()
    Ok(b) =>
      assert_true(
        warning_count(b, "宽松模式") == 1,
        msg="应记录「严格失败后转宽松」：" +
          @util.join_nl(b.warnings),
      )
  }
}

///|
test "guide 解析（EPUB2 遗留）" {
  match @xml.parse_document(opf_with_guide()) {
    Err(_) => panic()
    Ok(root) => {
      let warnings : Array[String] = []
      let g = @epub.parse_guide("OEBPS/content.opf", root, warnings)
      assert_true(g.length() == 2, msg="两条 guide reference")
      assert_true(g[0].typ == "toc", msg="type")
      assert_true(
        g[0].path == "OEBPS/nav.xhtml",
        msg="guide href 按 OPF 路径解析：" + g[0].path,
      )
    }
  }
}

///|
/// 以下测试对应复审要求「合法输入与预期解析结果」。
/// 输入是符合 EPUB 3.3 的合法结构，断言语义不丢失。
test "EPUB3 多 dc:title：主标题仍取首个，全部标题与 xml:lang 保留" {
  let b = open_fixture("rich-metadata")
  assert_true(
    b.metadata.titles.length() == 2,
    msg="两个 dc:title：" + b.metadata.titles.length().to_string(),
  )
  assert_true(
    @epub.main_title(b.metadata) == "Rich Metadata Sample",
    msg="主标题=首个 dc:title，符合 EPUB 3.3",
  )
  assert_true(b.metadata.title == "Rich Metadata Sample", msg="旧字段兼容")
  assert_true(
    b.metadata.titles[0].lang == "en",
    msg="首标题 xml:lang：" + b.metadata.titles[0].lang,
  )
  assert_true(
    b.metadata.titles[1].value == "副題サンプル",
    msg="别名标题未被丢弃：" + b.metadata.titles[1].value,
  )
  assert_true(
    b.metadata.titles[1].lang == "ja",
    msg="别名语言：" + b.metadata.titles[1].lang,
  )
  assert_true(
    b.metadata.titles[1].id == "title-alt",
    msg="标题 id 保留供 refines 关联",
  )
}

///|
/// EPUB 3.3「XML conformance」：DOCTYPE 内部实体是合法输入，
/// 标题文本与 xml:lang 属性引用内部实体必须按语义展开，不得丢弃。
test "EPUB3 内部实体标题与命名空间属性：合法输入语义不丢失" {
  let b = open_fixture("internal-entities")
  assert_true(
    b.metadata.title == "内部实体书名：月亮与六便士",
    msg="标题由 &book.title; 展开：" + b.metadata.title,
  )
  assert_true(
    b.metadata.titles[0].lang == "zh",
    msg="xml:lang 由 &book.lang; 展开：" + b.metadata.titles[0].lang,
  )
  // dc:title 带命名空间前缀，按 local name 命中，且实体展开发生在命名空间元素内
  assert_true(
    @epub.main_title(b.metadata) == "内部实体书名：月亮与六便士",
    msg="主标题保持规范语义",
  )
}

///|
test "EPUB3 meta refines：角色/别名/file-as 不再丢失" {
  let b = open_fixture("rich-metadata")
  // 首位作者仍是主作者（文档顺序首个 dc:creator）。
  assert_true(
    @epub.primary_creator(b.metadata) == "MOONBIT",
    msg="主作者=首个 dc:creator",
  )
  // refines 的 role 覆盖：插画师不能被当成作者角色 aut。
  assert_true(
    b.metadata.creators[1].1 == "ill",
    msg="插画师角色：" + b.metadata.creators[1].1,
  )
  assert_true(
    @epub.refine(b.metadata, "creator-main", "role") == "aut",
    msg="主作者 role refines",
  )
  assert_true(
    @epub.refine(b.metadata, "creator-main", "alternate-script") ==
    "著者サンプル",
    msg="作者别名保留：",
  )
  let alt_scripts = @epub.refine_all(
    b.metadata,
    "creator-main",
    "alternate-script",
  )
  assert_true(alt_scripts.length() == 1, msg="别名 refinement 数量")
  assert_true(
    alt_scripts[0].lang == "ja",
    msg="别名 xml:lang 保留：" + alt_scripts[0].lang,
  )
  assert_true(
    @epub.refine(b.metadata, "creator-main", "file-as") == "MOONBIT,",
    msg="file-as 保留（值按元数据惯例 trim）",
  )
}

///|
test "EPUB3 nav：span 分组标题与 hidden 空布尔值语义不丢失" {
  let b = open_fixture("rich-metadata")
  assert_true(b.nav_toc.length() == 1, msg="顶层一个分组节点")
  let group = b.nav_toc[0]
  assert_true(group.is_group, msg="span 节点标记为分组")
  assert_true(
    group.label == "分组：样例章",
    msg="分组标题文字保留：" + group.label,
  )
  assert_true(group.path == "", msg="分组无跳转目标")
  // 分组内：2 章 + 1 个 hidden 分支。
  assert_true(group.children.length() == 3, msg="组内三项")
  assert_true(!group.children[0].hidden, msg="普通章不隐藏")
  assert_true(group.children[2].hidden, msg="hidden=\"\" 被识别为隐藏")
  assert_true(
    group.children[2].label == "隐藏分支",
    msg="隐藏分支文字仍保留（不丢弃语义）",
  )
}

///|
test "EPUB3 富语义书不产生告警（合法输入）" {
  let b = open_fixture("rich-metadata")
  assert_true(
    b.warnings.length() == 0,
    msg="合法书不应降级：" + @epub.report(b),
  )
}

///|
/// 审查 P0-1：foreign content document 的 fallback 链必须进入阅读顺序，
/// 且替换要可见（告警），不能静默丢章。
test "fallback 链：外国内容文档按 fallback 加入章节并告警" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata><dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">T</dc:title></metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"foreign\" href=\"foreign.jpg\" media-type=\"image/jpeg\" fallback=\"ch1\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/><itemref idref=\"foreign\"/></spine>",
    "</package>",
  ])
  let a = @container.archive("fallback.epub", [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml", "<?xml version=\"1.0\"?><container version=\"1.0\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
    ),
    ("OEBPS/content.opf", opf),
  ])
  match @epub.open(a) {
    Err(_) => panic()
    Ok(book) => {
      assert_true(
        @epub.chapter_paths(book).length() == 2,
        msg="fallback 章节不能消失",
      )
      assert_true(
        @epub.chapter_paths(book)[1] == "OEBPS/ch1.xhtml",
        msg="foreign 指向 fallback 的 XHTML",
      )
      assert_true(
        warning_count(book, "fallback") == 1,
        msg="fallback 替换必须告警",
      )
    }
  }
}

///|
/// 审查 P0-2：`image/svg+xml` 是 EPUB 3.3 核心内容文档，可直接进 spine。
test "SVG 内容文档直接进入阅读顺序" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata><dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">T</dc:title></metadata>",
    "  <manifest>", "    <item id=\"svg\" href=\"page.svg\" media-type=\"image/svg+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"svg\"/></spine>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(info.spine.length() == 1, msg="spine 一项")
      assert_true(
        @resource.is_markup_media(info.spine[0].media_type),
        msg="SVG 属于内容文档",
      )
    }
  }
}

///|
/// 审查 P1-3：§C.2 把 epub:type 定义为空白分隔列表。
test "epub:type=\"toc landmarks\" 命中目录而不是地标" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<body>", "<nav epub:type=\"landmarks\"><ol><li><a href=\"a.xhtml\">地标项</a></li></ol></nav>",
    "<nav epub:type=\"toc landmarks\"><ol><li><a href=\"b.xhtml\">目录项</a></li></ol></nav>",
    "</body></html>",
  ])
  match @epub.parse_nav("OEBPS/nav.xhtml", nav) {
    Err(_) => panic()
    Ok((points, _)) => {
      assert_true(points.length() == 1, msg="一项目录")
      assert_true(
        points[0].label == "目录项",
        msg="多值 token 命中：" + points[0].label,
      )
    }
  }
}

///|
/// 复审 R1：OPS 命名空间的前缀只是绑定细节，`o:type` 与 `epub:type` 等价。
test "绑定到 OPS 命名空间的任意前缀都能命中 toc nav" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns:o=\"http://www.idpf.org/2007/ops\">",
    "<body>", "<nav o:type=\"landmarks\"><ol><li><a href=\"a.xhtml\">地标项</a></li></ol></nav>",
    "<nav o:type=\"toc landmarks\"><ol><li><a href=\"b.xhtml\">目录项</a></li></ol></nav>",
    "</body></html>",
  ])
  match @epub.parse_nav("OEBPS/nav.xhtml", nav) {
    Err(_) => panic()
    Ok((points, warnings)) => {
      assert_true(points.length() == 1, msg="一项目录")
      assert_true(
        points[0].label == "目录项",
        msg="前缀绑定命中：" + points[0].label,
      )
      assert_true(warnings.length() == 0, msg="不应有降级告警")
    }
  }
  // 无前缀的普通 type 仍不得被当作 OPS 语义。
  let plain = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html><body>", "<nav type=\"landmarks\"><ol><li><a href=\"a.xhtml\">地标项</a></li></ol></nav>",
    "<nav type=\"toc\"><ol><li><a href=\"b.xhtml\">目录项</a></li></ol></nav>",
    "</body></html>",
  ])
  match @epub.parse_nav("OEBPS/nav.xhtml", plain) {
    Err(_) => panic()
    Ok((points, warnings)) => {
      assert_true(
        points[0].label == "地标项",
        msg="普通 type 不算 OPS 语义",
      )
      assert_true(warnings.length() == 1, msg="给出降级告警")
    }
  }
}

///|
/// 审查 P1-4：EPUB2 遗留封面读 `meta@content`，不是元素文本。
test "EPUB2 封面：meta name=cover content=ITEM-ID 不被第一张图冒充" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>T</dc:title>",
    "    <meta name=\"cover\" content=\"cover-img\"/>", "  </metadata>", "  <manifest>",
    "    <item id=\"other-img\" href=\"other.png\" media-type=\"image/png\"/>", "    <item id=\"cover-img\" href=\"cover.png\" media-type=\"image/png\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) =>
      assert_true(
        info.metadata.cover_path == "OEBPS/cover.png",
        msg="封面路径：" + info.metadata.cover_path,
      )
  }
}

///|
/// 审查 P1-5：`package/@xml:lang` 才是默认语言，不是 metadata 元素的 lang。
test "package@xml:lang 作为 dc:title 的默认语言" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" xml:lang=\"zh-Hant\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>繁体标题</dc:title>",
    "  </metadata>", "  <manifest/>", "  <spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) =>
      assert_true(
        info.metadata.titles[0].lang == "zh-Hant",
        msg="默认语言：" + info.metadata.titles[0].lang,
      )
  }
}

///|
/// 审查 P1-7：多份 NCX 时必须按 `spine/@toc` 选，不能取第一份。
test "EPUB2 spine@toc 指定正确的 NCX" {
  let items = [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml", "<?xml version=\"1.0\"?><container version=\"1.0\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
    ),
    (
      "OEBPS/content.opf",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<package version=\"2.0\" unique-identifier=\"uid\">",
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>T</dc:title></metadata>",
        "  <manifest>", "    <item id=\"ncxA\" href=\"a.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
        "    <item id=\"ncxB\" href=\"b.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
        "  </manifest>", "  <spine toc=\"ncxB\"><itemref idref=\"ncxA\" linear=\"no\"/></spine>",
        "</package>",
      ]),
    ),
    (
      "OEBPS/a.ncx", "<?xml version=\"1.0\"?><ncx><navMap><navPoint><navLabel><text>甲目录</text></navLabel><content src=\"a.xhtml\"/></navPoint></navMap></ncx>",
    ),
    (
      "OEBPS/b.ncx", "<?xml version=\"1.0\"?><ncx><navMap><navPoint><navLabel><text>乙目录</text></navLabel><content src=\"b.xhtml\"/></navPoint></navMap></ncx>",
    ),
  ]
  match @epub.open(@container.archive("two-ncx.epub", items)) {
    Err(_) => panic()
    Ok(b) =>
      assert_true(
        b.ncx_toc.length() == 1 && b.ncx_toc[0].label == "乙目录",
        msg="按 spine@toc 选 NCX",
      )
  }
}

///|
fn opf_with_guide() -> String {
  @util.join_nl([
    "<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<package version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata><dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">T</dc:title></metadata>",
    "  <manifest/>", "  <spine/>", "  <guide>", "    <reference type=\"toc\" title=\"目录\" href=\"nav.xhtml\"/>",
    "    <reference type=\"cover\" title=\"封面\" href=\"cover.xhtml\"/>", "  </guide>",
    "</package>",
  ])
}

///|
/// 审查 P2：Repeatable Dublin Core 元素必须全保留，role scheme 不能误判。
test "可重复 Dublin Core 元素全保留，非法 role scheme 不覆盖作者" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>T</dc:title>",
    "    <dc:creator id=\"c1\">A</dc:creator>", "    <meta refines=\"#c1\" property=\"role\" scheme=\"http://example.org/other\">xyz</meta>",
    "    <meta refines=\"#c1\" property=\"role\" scheme=\"marc:relators\">ill</meta>",
    "    <dc:publisher>P1</dc:publisher><dc:publisher>P2</dc:publisher>", "    <dc:description>D1</dc:description><dc:description>D2</dc:description>",
    "    <dc:date>2026-01-01</dc:date><dc:date>2026-02-02</dc:date>", "    <dc:source>S1</dc:source><dc:source>S2</dc:source>",
    "    <dc:type>Text</dc:type><dc:coverage>World</dc:coverage>", "    <dc:relation>R</dc:relation><dc:format>application/xhtml+xml</dc:format>",
    "  </metadata>", "  <manifest/>", "  <spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(
        info.metadata.publishers.length() == 2,
        msg="两个 publisher",
      )
      assert_true(
        info.metadata.descriptions.length() == 2,
        msg="两个 description",
      )
      assert_true(info.metadata.dates.length() == 2, msg="两个 date")
      assert_true(info.metadata.sources.length() == 2, msg="两个 source")
      assert_true(info.metadata.types.length() == 1, msg="dc:type 有槽位")
      assert_true(
        info.metadata.coverages.length() == 1,
        msg="dc:coverage 有槽位",
      )
      assert_true(
        info.metadata.relations.length() == 1,
        msg="dc:relation 有槽位",
      )
      assert_true(
        info.metadata.formats.length() == 1,
        msg="dc:format 有槽位",
      )
      assert_true(
        info.metadata.creators[0].1 == "ill",
        msg="只采纳 MARC scheme 的 role：" + info.metadata.creators[0].1,
      )
    }
  }
}

///|
/// 复审 R2：scheme 必须精确等于 marc:relators，子串命中属于误判。
test "role scheme 子串匹配不再覆盖作者角色" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>T</dc:title>",
    "    <dc:creator id=\"c1\">A</dc:creator>", "    <meta refines=\"#c1\" property=\"role\" scheme=\"http://evil.example/marc:relators\">xyz</meta>",
    "  </metadata>", "  <manifest/>", "  <spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) =>
      assert_true(
        info.metadata.creators[0].1 == "aut",
        msg="非法 scheme 回退默认作者角色：" +
          info.metadata.creators[0].1,
      )
  }
}

///|
/// 审查 P2：EPUB2 `opf:file-as` 应写入 refinements，供宿主查询。
test "EPUB2 opf:file-as 保留在 refinements 中" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:opf=\"http://www.idpf.org/2007/opf\">",
    "    <dc:title>T</dc:title>", "    <dc:creator id=\"c1\" opf:file-as=\"DOE, John\">John Doe</dc:creator>",
    "  </metadata>", "  <manifest/>", "  <spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) =>
      assert_true(
        @epub.refine(info.metadata, "c1", "file-as") == "DOE, John",
        msg="file-as 可查询",
      )
  }
}

///|
/// 创作者偏好虽可忽略，也应在元数据中可查询。
test "rendition:layout 与 rendition:flow 不再被丢弃" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>T</dc:title>",
    "    <meta property=\"rendition:layout\">pre-paginated</meta>", "    <meta property=\"rendition:flow\">scrolled-continuous</meta>",
    "  </metadata>", "  <manifest/>", "  <spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(
        info.metadata.rendition_layout == "pre-paginated",
        msg="layout",
      )
      assert_true(
        info.metadata.rendition_flow == "scrolled-continuous",
        msg="flow",
      )
    }
  }
}

///|
/// 本轮驳回核心（外来命名空间同名入口）：OPF 元数据里 x:title 绑定到外来 URI，
/// 不得冒充 dc:title 进入 titles / 覆盖主标题；合法 dc:title 仍被解析。
test "外来命名空间同名 title 不污染 dc 元数据" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"", "            xmlns:x=\"urn:foreign\">",
    "    <dc:title>真标题</dc:title>", "    <x:title>外来污染</x:title>",
    "  </metadata>", "  <manifest/><spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(
        info.metadata.title == "真标题",
        msg="主标题取合法 dc:title：" + info.metadata.title,
      )
      assert_true(
        info.metadata.titles.length() == 1,
        msg="外来 title 不计入",
      )
      let mut hit = 0
      for w in info.warnings {
        if @util.contains(w, "外来命名空间") {
          hit = hit + 1
        }
      }
      assert_true(hit >= 1, msg="外来同名入口应给告警")
    }
  }
}

///|
/// §1.1 守卫覆盖面：标准词汇按 URI 识别，不只是 dc 词汇。
/// 大写外来前缀 X 绑定 urn:foreign 时，meta/manifest item/spine itemref
/// 以及 dc:rights / dc:subject 的同名入口都不得污染合法语义。
test "OPF 标准词汇守卫覆盖 meta/manifest/spine/rights/subject" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" xmlns:X=\"urn:foreign\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:moonread-test</dc:identifier>",
    "    <dc:title>真标题</dc:title>", "    <dc:language>zh</dc:language>", "    <dc:rights>合法权利</dc:rights>",
    "    <dc:subject>合法主题</dc:subject>", "    <X:rights>外来权利</X:rights>",
    "    <X:subject>外来主题</X:subject>", "    <X:meta property=\"dcterms:modified\">外来修改时间</X:meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <X:item id=\"evil\" href=\"evil.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine>", "    <itemref idref=\"ch1\"/>", "    <X:itemref idref=\"evil\"/>",
    "  </spine>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(
        info.metadata.title == "真标题",
        msg="主标题未被污染",
      )
      assert_true(
        info.metadata.modified == "",
        msg="外来 meta 不写 modified",
      )
      assert_true(
        info.metadata.rights.length() == 1 &&
        info.metadata.rights[0] == "合法权利",
        msg="外来 rights 被忽略",
      )
      assert_true(
        info.metadata.subjects.length() == 1 &&
        info.metadata.subjects[0] == "合法主题",
        msg="外来 subject 被忽略",
      )
      assert_true(
        info.manifest.length() == 1,
        msg="外来 item 不进 manifest，实际：" +
          info.manifest.length().to_string(),
      )
      assert_true(
        info.spine.length() == 1,
        msg="外来 itemref 不进 spine，实际：" +
          info.spine.length().to_string(),
      )
      let mut hit = 0
      for w in info.warnings {
        if @util.contains(w, "外来命名空间") {
          hit = hit + 1
        }
      }
      assert_true(
        hit >= 5,
        msg="每类外来入口都应有告警，实际：" + hit.to_string(),
      )
    }
  }
}

///|
/// 容器层同样按 URI 识别：外来 metadata / manifest / spine 不得冒充标准容器。
test "OPF 容器元素外来命名空间被忽略" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" xmlns:X=\"urn:foreign\">",
    "  <X:metadata><dc:title xmlns:dc=\"http://purl.org/dc/elements/1.1/\">污染</dc:title></X:metadata>",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:moonread-test</dc:identifier>",
    "    <dc:title>真标题</dc:title>", "    <dc:language>zh</dc:language>", "  </metadata>",
    "  <X:manifest><X:item id=\"evil\"/></X:manifest>", "  <manifest><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>",
    "  <X:spine><X:itemref idref=\"evil\"/></X:spine>", "  <spine><itemref idref=\"ch1\"/></spine>",
    "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(_) => panic()
    Ok(info) => {
      assert_true(
        info.metadata.title == "真标题",
        msg="外来 metadata 未被采用",
      )
      assert_true(
        info.manifest.length() == 1,
        msg="外来 manifest 未被采用",
      )
      assert_true(info.spine.length() == 1, msg="外来 spine 未被采用")
    }
  }
}

///|
/// 根元素身份同样是 {URI}local name：`x:package` 绑定到外来 URI 时应报错。
test "OPF 根元素外来命名空间被拒绝" {
  let opf = "<package xmlns=\"urn:foreign\" version=\"3.0\"/>"
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Ok(_) => panic()
    Err(e) =>
      assert_true(
        @util.contains(e, "OPF 命名空间"),
        msg="应指出根元素命名空间错误：" + e,
      )
  }
}

///|
/// nav 的 epub:type 前缀也区分大小写：外来 X 绑定 urn:foreign 时
/// `X:type="toc"` 不算 OPS 语义；合法大小写前缀（O:）仍必须命中。
test "nav 前缀按大小写原样匹配，外来大写前缀不冒充 OPS" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"", "  xmlns:O=\"http://www.idpf.org/2007/ops\" xmlns:X=\"urn:foreign\">",
    "<body>", "<nav X:type=\"toc\"><ol><li><a href=\"evil.xhtml\">外来</a></li></ol></nav>",
    "<nav O:type=\"toc\"><ol><li><a href=\"ch1.xhtml\">合法</a></li></ol></nav>",
    "</body></html>",
  ])
  match @epub.parse_nav("OEBPS/nav.xhtml", nav) {
    Err(_) => panic()
    Ok((points, _)) => {
      assert_true(points.length() == 1, msg="只取 OPS 前缀的 nav")
      assert_true(points[0].path == "OEBPS/ch1.xhtml", msg="合法章节路径")
    }
  }
}

///|
/// 实体声明内的参数实体引用违反 XML 1.0 §2.8 WFC「PEs in Internal Subset」，
/// 不是合法输入：strict 解析 OPF 必须报错并点名该约束；lenient 按脏输入
/// 恢复，标题不丢失。两种结果都与声明一致，见 §2.10 输入输出对照。
test "实体声明内的参数实体引用：OPF strict 报错、lenient 恢复" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<!DOCTYPE package [", "  <!ENTITY % book.name \"月亮与六便士\">",
    "  <!ENTITY book.title \"内部实体书名：%book.name;\">", "]>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>&book.title;</dc:title>",
    "  </metadata>", "  <manifest/><spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Ok(_) => panic()
    Err(e) =>
      assert_true(
        @util.contains(e, "PEs in Internal Subset"),
        msg="strict 应报告 WFC：" + e,
      )
  }
  match @epub.parse_opf("OEBPS/content.opf", opf, true) {
    Err(e) => assert_true(false, msg="lenient 应恢复：" + e)
    Ok(info) =>
      assert_true(
        info.metadata.title == "内部实体书名：月亮与六便士",
        msg="lenient 恢复后的标题：" + info.metadata.title,
      )
  }
}

///|
/// 合法位置的参数实体：内部子集只有 `<!ENTITY % n "v">` 声明，以及声明之间的
/// `%d;` 引用（intSubset → DeclSep）。strict 必须接受。注意正文用到的实体
/// 声明在 `%d;` **之前**——按 XML 1.0 §5.1，未读取的参数实体引用之后的声明
/// 不得处理。
test "仅声明与声明之间的参数实体：OPF strict 接受" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<!DOCTYPE package [", "  <!ENTITY % unused \"片段\">",
    "  <!ENTITY % d '<!ENTITY ghost \"x\">'>", "  <!ENTITY book.title \"合法内部实体书名\">",
    "  %d;", "]>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>&book.title;</dc:title>",
    "  </metadata>", "  <manifest/><spine/>", "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(e) =>
      assert_true(false, msg="合法位置的参数实体应被接受：" + e)
    Ok(info) =>
      assert_true(
        info.metadata.title == "合法内部实体书名",
        msg="标题：" + info.metadata.title,
      )
  }
}

///|
/// 案例 D 的磁盘夹具：外来大写前缀同名入口排在合法 dc:title 之前，
/// 打开整本 EPUB 后主标题、章节与清单仍取合法入口。
test "案例 D 夹具：外来命名空间同名入口不污染真实 EPUB" {
  let b = open_fixture("semantic-namespace-foreign")
  assert_true(
    b.metadata.title == "MoonRead 样例",
    msg="主标题未被外来 title 覆盖",
  )
  assert_true(
    b.metadata.modified == "2026-11-19T00:00:00Z",
    msg="modified 取合法 meta",
  )
  assert_true(b.manifest.length() == 4, msg="外来 item 不进 manifest")
  assert_true(
    @epub.chapter_paths(b).length() == 2,
    msg="外来 itemref 不进阅读顺序",
  )
  assert_true(
    warning_count(b, "外来命名空间") >= 1,
    msg="忽略外来入口要告警",
  )
}

///|
/// 案例 E3 的磁盘夹具（非良构输入的恢复样例）：OPF 在实体声明内引用参数实体，
/// 违反 WFC「PEs in Internal Subset」。`open` 先 strict 失败、再 lenient 重试：
/// 书仍可读、标题不丢，并带一条点名该约束的降级告警。
test "案例 E3 夹具：实体声明内的参数实体引用被 strict 拒绝后 lenient 恢复" {
  let b = open_fixture("semantic-param-entity")
  assert_true(
    b.metadata.title == "内部实体书名：月亮与六便士",
    msg="lenient 恢复后的标题：" + b.metadata.title,
  )
  assert_true(@epub.chapter_paths(b).length() == 2, msg="章节不丢失")
  assert_true(
    warning_count(b, "PEs in Internal Subset") >= 1,
    msg="降级告警应点名被违反的良构约束",
  )
}

///|
fn array_has_str(xs : Array[String], want : String) -> Bool {
  for x in xs {
    if x == want {
      return true
    }
  }
  false
}

///|
/// B2：nav 项的可见内容可以是嵌入资源（`<a><img alt="Illustrations"/></a>`），
/// 也可以由 `<base href>` 改写相对引用的解析基址。旧实现两样都丢：
/// 标签为空、路径解析到 nav 所在目录。
test "B2 nav：图片替代文本作标签，base href 改写解析基址" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<head><title>Book</title><base href=\"Text/\"/></head><body>", "<nav epub:type=\"toc\"><ol>",
    "  <li><a href=\"appendix.xhtml#note\"><img src=\"../fig.png\" alt=\"Appendix\"/></a></li>",
    "  <li><a href=\"ch1.xhtml\"><img src=\"../fig.png\"/></a></li>", "</ol></nav></body></html>",
  ])
  match @epub.parse_nav("OPS/nav.xhtml", nav) {
    Err(e) => assert_true(false, msg="nav 应解析成功：" + e)
    Ok((points, _)) => {
      assert_true(points.length() == 2, msg="两项目录")
      assert_true(
        points[0].label == "Appendix",
        msg="图片 alt 作标签：" + points[0].label,
      )
      assert_true(
        points[0].path == "OPS/Text/appendix.xhtml",
        msg="base href 参与解析：" + points[0].path,
      )
      assert_true(points[0].fragment == "note", msg="片段保留")
      // 无 alt / 无文字时退到文件名以外的空标签，但不 panic，路径依然可解析。
      assert_true(
        points[1].path == "OPS/Text/ch1.xhtml",
        msg="第二项路径：" + points[1].path,
      )
    }
  }
}

///|
/// B2：文件型 `<base href="Text/ch.xhtml">` 下，纯锚点指向 ch.xhtml，
/// 相对链接相对 Text/ 解析，不能拼成 ch.xhtml/appendix.xhtml。
test "B2 文件型 base href 的锚点与相对路径" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<head><title>Book</title><base href=\"Text/ch.xhtml\"/></head><body>", "<nav epub:type=\"toc\"><ol>",
    "  <li><a href=\"#entry\">Entry</a></li>", "  <li><a href=\"appendix.xhtml\">Appendix</a></li>",
    "</ol></nav></body></html>",
  ])
  match @epub.parse_nav("OPS/nav.xhtml", nav) {
    Err(e) => assert_true(false, msg="nav 应解析成功：" + e)
    Ok((points, _)) => {
      assert_true(points.length() == 2, msg="两项目录")
      assert_true(
        points[0].path == "OPS/Text/ch.xhtml",
        msg="纯锚点按文件基址：" + points[0].path,
      )
      assert_true(points[0].fragment == "entry", msg="片段保留")
      assert_true(
        points[1].path == "OPS/Text/appendix.xhtml",
        msg="相对路径按基址目录：" + points[1].path,
      )
    }
  }
}

///|
/// EPUB-02：`<base href>` 的根 / 上跳 / 当前目录写法与空 `href` 都要落到
/// 有效基址，不能因为规范化成归档根 "" 而被静默跳过。
test "EPUB-02 base href 根、上跳、当前目录与空引用" {
  let cases : Array[(String, String, String)] = [
    ("../", "OEBPS/nav.xhtml", "ch1.xhtml"),
    ("/", "OEBPS/nav.xhtml", "ch1.xhtml"),
    (".", "OEBPS/nav.xhtml", "OEBPS/ch1.xhtml"),
  ]
  for c in cases {
    let nav = @util.join_nl([
      "<?xml version=\"1.0\"?>",
      "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
      "<head><base href=\"" +
      c.0 +
      "\"/></head><body><nav epub:type=\"toc\"><ol>",
      "<li><a href=\"ch1.xhtml\">第一章</a></li>",
      "</ol></nav></body></html>",
    ])
    match @epub.parse_nav(c.1, nav) {
      Err(e) => assert_true(false, msg="nav 应解析成功：" + e)
      Ok((points, _)) =>
        assert_true(
          points.length() == 1 && points[0].path == c.2,
          msg="base=" + c.0 + " 的路径应为 " + c.2,
        )
    }
  }
  let nav_empty = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<head><base href=\"Text/ch.xhtml\"/></head><body><nav epub:type=\"toc\"><ol>",
    "<li><a href=\"\">回到基址文档</a></li>", "</ol></nav></body></html>",
  ])
  match @epub.parse_nav("OPS/nav.xhtml", nav_empty) {
    Err(e) => assert_true(false, msg=e)
    Ok((points, _)) =>
      assert_true(
        points.length() == 1 && points[0].path == "OPS/Text/ch.xhtml",
        msg="空 href 指向有效基址文档",
      )
  }
}

///|
/// B2：图文混排标签按内容顺序合并文字与 img 的替代文本。
test "B2 图文混排标签保留替代文本" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<body><nav epub:type=\"toc\"><ol>", "  <li><a href=\"plate.xhtml\">Plate <img alt=\"XII\"/> Illustration</a></li>",
    "</ol></nav></body></html>",
  ])
  match @epub.parse_nav("OPS/nav.xhtml", nav) {
    Err(e) => assert_true(false, msg="nav 应解析成功：" + e)
    Ok((points, _)) =>
      assert_true(
        points[0].label == "Plate XII Illustration",
        msg="顺序合并：" + points[0].label,
      )
  }
}

///|
/// B3：`properties` / `fallback` / `epub:type` 都是空白分隔列表，空白可以是
/// 字符引用写出的 TAB（`nav&#x9;svg`）。旧实现只按空格切，整份 nav 消失。
test "B3 properties 里的字符引用空白同样分词" {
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
        "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:tab-props</dc:identifier>",
        "    <dc:title>分词汇总</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>",
        "  </metadata>", "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav&#x9;svg\"/>",
        "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
        "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
      ]),
    ),
    (
      "OEBPS/nav.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
        "<head><title>nav</title></head><body>", "<nav epub:type=\"toc&#x9;landmarks\"><ol><li><a href=\"ch1.xhtml\">正文</a></li></ol></nav>",
        "</body></html>",
      ]),
    ),
    (
      "OEBPS/ch1.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>正文</title></head>",
        "<body><h1>正文</h1><p>一段。</p></body></html>",
      ]),
    ),
  ]
  match @epub.open(@container.archive("tab-props.epub", items)) {
    Err(e) => assert_true(false, msg="应打开成功：" + e)
    Ok(b) => {
      let mut nav_props : Array[String] = []
      for it in b.manifest {
        if it.id == "nav" {
          nav_props = it.properties
        }
      }
      assert_true(
        array_has_str(nav_props, "nav"),
        msg="properties 应切出 nav",
      )
      assert_true(
        array_has_str(nav_props, "svg"),
        msg="properties 应切出 svg",
      )
      assert_true(
        b.nav_toc.length() == 1,
        msg="tab 分隔的 epub:type 仍应命中目录",
      )
    }
  }
}

///|
/// 最小归档：只给 container + OPF + 一个章节，其余按需补。
fn open_custom(
  name : String,
  opf : String,
  extra : Array[(String, String)],
) -> @epub.EpubBook {
  let items : Array[(String, String)] = [
    (
      "META-INF/container.xml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
        "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>",
        "</container>",
      ]),
    ),
    ("OEBPS/content.opf", opf),
    (
      "OEBPS/ch1.xhtml",
      @util.join_nl([
        "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>一</title></head>",
        "<body><h1>一</h1><p>一段。</p></body></html>",
      ]),
    ),
  ]
  for e in extra {
    items.push(e)
  }
  match @epub.open(@container.archive(name, items)) {
    Err(_) => panic()
    Ok(b) => b
  }
}

///|
fn png_bytes_placeholder() -> String {
  "\u{89}PNG\r\n\u{1a}\n"
}

///|
/// B11：没有声明封面的书不能把正文第一张图当成封面；只有「推测」是独立的。
test "B11 未声明封面：cover_path 为空，推测单独记录" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:no-cover</dc:identifier>",
    "    <dc:title>无封面</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"temp\" href=\"fig.png\" media-type=\"image/png\"/>", "  </manifest>",
    "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("no-cover.epub", opf, [
    ("OEBPS/fig.png", png_bytes_placeholder()),
  ])
  assert_true(
    b.metadata.cover_path == "",
    msg="未声明封面时 cover_path 为空",
  )
  assert_true(
    b.metadata.cover_guess == "OEBPS/fig.png",
    msg="推测单独记录：" + b.metadata.cover_guess,
  )
}

///|
/// B11：EPUB 3 两个封面机制并存时按版本取 `properties="cover-image"`，
/// 而不是先命中的旧 `meta name="cover"`。
test "B11 EPUB3 默认取 properties 封面" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:two-covers</dc:identifier>",
    "    <dc:title>双封面</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "    <meta name=\"cover\" content=\"old-img\"/>", "  </metadata>", "  <manifest>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"old-img\" href=\"old.png\" media-type=\"image/png\"/>", "    <item id=\"new-img\" href=\"new.png\" media-type=\"image/png\" properties=\"cover-image\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("two-covers.epub", opf, [
    ("OEBPS/old.png", png_bytes_placeholder()),
    ("OEBPS/new.png", png_bytes_placeholder()),
  ])
  assert_true(
    b.metadata.cover_path == "OEBPS/new.png",
    msg="EPUB3 应取 properties 声明：" + b.metadata.cover_path,
  )
}

///|
/// B13：`metadata.modified` 只认**全书级**（无 refines）的那条。
/// 旧实现取首个同名 property，把章节的修改时间当成全书时间。
test "B13 全书 modified 忽略带 refines 的资源级声明" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:modified</dc:identifier>",
    "    <dc:title>时间</dc:title><dc:language>zh</dc:language>", "    <meta refines=\"#ch1\" property=\"dcterms:modified\">2001-01-01T00:00:00Z</meta>",
    "    <meta property=\"dcterms:modified\">2024-06-01T00:00:00Z</meta>", "  </metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("modified.epub", opf, [])
  assert_true(
    b.metadata.modified == "2024-06-01T00:00:00Z",
    msg="全书时间：" + b.metadata.modified,
  )
}

///|
/// B4：一个 nav 文档里的 `toc` / `page-list` / `landmarks` 都要能查到。
///
/// 旧实现只把 `epub:type=toc` 那棵留下，纸书页码表与地标整棵消失，
/// 而 EPUB 3.3 把 page-list 定为 SHOULD、landmarks 定为 MAY。
test "B4 nav 分类型列表：page-list 与 landmarks 不丢" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<head><title>导航</title></head><body>", "  <nav epub:type=\"toc\" aria-label=\"目录\"><ol><li><a href=\"ch1.xhtml\">第一章</a></li></ol></nav>",
    "  <nav epub:type=\"page-list\" hidden=\"\"><ol>", "    <li><a href=\"ch1.xhtml#p1\">1</a></li>",
    "    <li><a href=\"ch1.xhtml#p2\">2</a></li>", "  </ol></nav>", "  <nav epub:type=\"landmarks\"><h2>地标</h2><ol>",
    "    <li><a epub:type=\"bodymatter\" href=\"ch1.xhtml\">正文</a></li>", "  </ol></nav>",
    "</body></html>",
  ])
  match @epub.parse_nav_sections("OEBPS/nav.xhtml", nav) {
    Err(_) => panic()
    Ok((sections, warnings)) => {
      assert_true(warnings.length() == 0, msg="规范文档无告警")
      assert_true(
        sections.length() == 3,
        msg="三份列表：" + sections.length().to_string(),
      )
      let pages = @epub.nav_section_of(sections, "page-list")
      assert_true(pages.length() == 2, msg="页码表两项")
      assert_true(pages[1].fragment == "p2", msg="页码项保留片段")
      let marks = @epub.nav_section_of(sections, "landmarks")
      assert_true(marks.length() == 1, msg="地标一项")
      assert_true(marks[0].href == "ch1.xhtml", msg="地标保留原始 href")
      assert_true(
        marks[0].purpose == "bodymatter",
        msg="地标链接自身的用途：" + marks[0].purpose,
      )
    }
  }
}

///|
/// B4：landmarks 的用途写在链接自己身上；NCX 同一条目可带多种语言的标签，
/// 语言按 navLabel -> navPoint -> 文档 继承。
test "B4 地标用途与 NCX 多语言标签" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<body><nav epub:type=\"landmarks\"><ol>", "  <li><a epub:type=\"cover bodymatter\" xml:lang=\"de\" href=\"ch1.xhtml\">Start</a></li>",
    "</ol></nav></body></html>",
  ])
  match @epub.parse_nav_sections("OEBPS/nav.xhtml", nav) {
    Err(e) => assert_true(false, msg=e)
    Ok((sections, _)) => {
      let marks = @epub.nav_section_of(sections, "landmarks")
      assert_true(marks.length() == 1, msg="一项地标")
      assert_true(
        marks[0].purpose == "cover bodymatter",
        msg="链接用途：" + marks[0].purpose,
      )
      assert_true(
        marks[0].labels[0].lang == "de",
        msg="链接语言：" + marks[0].labels[0].lang,
      )
    }
  }
  let ncx = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\" xml:lang=\"en\">",
    "<navMap><navPoint id=\"n1\">", "  <navLabel xml:lang=\"en\"><text>Chapter</text></navLabel>",
    "  <navLabel xml:lang=\"fr\"><text>Chapitre</text></navLabel>", "  <content src=\"ch1.xhtml\"/>",
    "</navPoint></navMap></ncx>",
  ])
  match @epub.parse_ncx_sections("OEBPS/toc.ncx", ncx) {
    Err(e) => assert_true(false, msg=e)
    Ok((sections, _)) => {
      let map = @epub.nav_section_of(sections, "navMap")
      assert_true(map.length() == 1, msg="一项目录")
      assert_true(map[0].label == "Chapter", msg="首选标签")
      assert_true(map[0].labels.length() == 2, msg="两种语言都保留")
      assert_true(
        map[0].labels[0].lang == "en" && map[0].labels[1].lang == "fr",
        msg="语言保留：" + map[0].labels[1].lang,
      )
    }
  }
}

///|
/// B4：NCX 的 `pageList` 与 `navList` 与 `navMap` 一样要保留。
test "B4 NCX 的 pageList 与 navList 不丢" {
  let ncx = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\">",
    "<head><meta name=\"dtb:uid\" content=\"x\"/></head><docTitle><text>书</text></docTitle>",
    "<navMap><navPoint id=\"n1\"><navLabel><text>第一章</text></navLabel><content src=\"ch1.xhtml\"/></navPoint></navMap>",
    "<pageList><navLabel><text>页码</text></navLabel>", "<pageTarget id=\"p1\" type=\"normal\" value=\"1\"><navLabel><text>1</text></navLabel><content src=\"ch1.xhtml#p1\"/></pageTarget>",
    "</pageList>", "<navList><navLabel><text>插图</text></navLabel>", "<navTarget id=\"f1\"><navLabel><text>图一</text></navLabel><content src=\"ch1.xhtml#fig1\"/></navTarget>",
    "</navList>", "</ncx>",
  ])
  match @epub.parse_ncx_sections("OEBPS/toc.ncx", ncx) {
    Err(_) => panic()
    Ok((sections, _)) => {
      let map = @epub.nav_section_of(sections, "navMap")
      assert_true(map.length() == 1, msg="navMap 一项")
      let pages = @epub.nav_section_of(sections, "pageList")
      assert_true(pages.length() == 1, msg="pageList 一项")
      assert_true(
        pages[0].fragment == "p1",
        msg="页码片段：" + pages[0].fragment,
      )
      let lists = @epub.nav_section_of(sections, "navList")
      assert_true(lists.length() == 1, msg="navList 一项")
      assert_true(
        lists[0].label == "图一",
        msg="navList 标签：" + lists[0].label,
      )
    }
  }
}

///|
/// B5：两个 guide 入口指向同一文件的不同锚点，不能塌成一条。
test "B5 guide 保留片段：同文件的 text 与 bibliography 各是一条" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:guide</dc:identifier>",
    "    <dc:title>指南</dc:title><dc:language>zh</dc:language>", "  </metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "  <guide>", "    <reference type=\"text\" title=\"正文\" href=\"ch1.xhtml#top\"/>",
    "    <reference type=\"bibliography\" title=\"参考\" href=\"ch1.xhtml#bib\"/>",
    "  </guide>", "</package>",
  ])
  let b = open_custom("guide.epub", opf, [])
  assert_true(
    b.guide.length() == 2,
    msg="两条入口：" + b.guide.length().to_string(),
  )
  assert_true(
    b.guide[0].fragment == "top",
    msg="首条片段：" + b.guide[0].fragment,
  )
  assert_true(
    b.guide[1].fragment == "bib",
    msg="次条片段：" + b.guide[1].fragment,
  )
  assert_true(b.guide[1].path == "OEBPS/ch1.xhtml", msg="路径相同")
  assert_true(
    b.guide[1].href == "ch1.xhtml#bib",
    msg="保留原始 href：" + b.guide[1].href,
  )
}

///|
/// B6：EPUB 3 没有 `epub:type=toc` 时不能拿任意 nav 顶替、遮住可用的 NCX。
test "B6 缺 toc nav 时优先用 NCX，而不是第一个 nav" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b6</dc:identifier>",
    "    <dc:title>缺 toc</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
    "    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine toc=\"ncx\"><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<body><nav epub:type=\"landmarks\"><ol><li><a href=\"ch1.xhtml\">正文</a></li></ol></nav></body></html>",
  ])
  let ncx = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\">",
    "<navMap><navPoint><navLabel><text>来自 NCX</text></navLabel><content src=\"ch1.xhtml\"/></navPoint></navMap>",
    "</ncx>",
  ])
  let b = open_custom("b6.epub", opf, [
    ("OEBPS/nav.xhtml", nav),
    ("OEBPS/toc.ncx", ncx),
  ])
  assert_true(b.toc_source == "ncx", msg="采纳来源：" + b.toc_source)
  assert_true(b.nav_toc.length() == 0, msg="landmarks 不得冒充目录")
  assert_true(b.ncx_toc.length() == 1, msg="NCX 目录可用")
  assert_true(
    b.ncx_toc[0].label == "来自 NCX",
    msg="目录标签：" + b.ncx_toc[0].label,
  )
  assert_true(@epub.landmarks(b).length() == 1, msg="地标仍可查询")
}

///|
/// B7：OPF 2.0.1 要求兼容旧式 `dc-metadata` / `x-metadata` 包装。
///
/// 旧实现只读 `metadata` 的直接子元素，被包装的 dc 元素全部丢失，
/// 一本合法的书报「缺标题/缺作者/缺语言/缺标识」，EPUB2 的覆盖 meta 也读不到。
test "B7 旧式 dc-metadata / x-metadata 包装内的元数据不丢" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"BookId\">",
    "  <metadata>", "    <dc-metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
    "      <dc:title>旧式包装</dc:title>", "      <dc:creator opf:role=\"aut\" xmlns:opf=\"http://www.idpf.org/2007/opf\">老作者</dc:creator>",
    "      <dc:language>zh</dc:language>", "      <dc:identifier id=\"BookId\">urn:uuid:legacy</dc:identifier>",
    "    </dc-metadata>", "    <x-metadata>", "      <meta name=\"cover\" content=\"cover-img\"/>",
    "    </x-metadata>", "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"cover-img\" href=\"cover.png\" media-type=\"image/png\"/>", "  </manifest>",
    "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("legacy-meta.epub", opf, [
    ("OEBPS/cover.png", png_bytes_placeholder()),
  ])
  assert_true(
    b.metadata.title == "旧式包装",
    msg="标题：" + b.metadata.title,
  )
  assert_true(b.metadata.language == "zh", msg="语言")
  assert_true(@epub.primary_creator(b.metadata) == "老作者", msg="作者")
  assert_true(
    b.metadata.unique_identifier == "urn:uuid:legacy",
    msg="标识：" + b.metadata.unique_identifier,
  )
  assert_true(
    b.metadata.cover_path == "OEBPS/cover.png",
    msg="x-metadata 里的封面声明生效：" + b.metadata.cover_path,
  )
  assert_true(
    warning_count(b, "缺少 dc:title") == 0,
    msg="不应报缺标题",
  )
}

///|
/// B7：DTBook 与 OEB 1.2 文档也是标准内容文档，必须进入阅读顺序。
test "B7 DTBook 与 x-oeb1-document 进入章节列表" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:title>DTBook</dc:title><dc:language>zh</dc:language>",
    "    <dc:identifier id=\"uid\">urn:uuid:dtbook</dc:identifier>", "  </metadata>",
    "  <manifest>", "    <item id=\"d\" href=\"book.xml\" media-type=\"application/x-dtbook+xml\"/>",
    "    <item id=\"o\" href=\"old.html\" media-type=\"text/x-oeb1-document\"/>",
    "  </manifest>", "  <spine><itemref idref=\"d\"/><itemref idref=\"o\"/></spine>",
    "</package>",
  ])
  let dtbook = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<dtbook xmlns=\"http://www.daisy.org/z3986/2005/dtbook/\" version=\"2005-3\">",
    "<book><bodymatter><level1><h1>DAISY 标题</h1><p>DTBook 正文。</p></level1></bodymatter></book>",
    "</dtbook>",
  ])
  let oeb = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html><body><h1>旧文档</h1><p>OEB 正文。</p></body></html>",
  ])
  let b = open_custom("dtbook.epub", opf, [
    ("OEBPS/book.xml", dtbook),
    ("OEBPS/old.html", oeb),
  ])
  let paths = @epub.chapter_paths(b)
  assert_true(paths.length() == 2, msg="两章：" + paths.length().to_string())
  assert_true(paths[0] == "OEBPS/book.xml", msg="DTBook 在阅读顺序里")
  assert_true(paths[1] == "OEBPS/old.html", msg="OEB1 文档在阅读顺序里")
  assert_true(
    warning_count(b, "无可用 fallback") == 0,
    msg="标准内容文档不该走 fallback 告警",
  )
}

///|
/// B8：多语言、dir、id、空白折叠与语言继承都要保留在有序记录里。
test "B8 DC 记录：多语言 / dir / id / 空白折叠 / 语言继承" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" xml:lang=\"zh\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xml:lang=\"en\">",
    "    <dc:identifier id=\"uid\">urn:uuid:b8</dc:identifier>", "    <dc:title id=\"t1\" dir=\"rtl\">Part\t\t\tOne</dc:title>",
    "    <dc:title id=\"t2\" xml:lang=\"fr\">Deuxième</dc:title>", "    <dc:title id=\"t3\" xml:lang=\"\">无语言</dc:title>",
    "    <dc:language>zh</dc:language>", "    <dc:language>en</dc:language>", "    <dc:language>fr</dc:language>",
    "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>", "  </metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("b8.epub", opf, [])
  let md = b.metadata
  assert_true(
    md.title == "Part One",
    msg="内部连续空白折叠成一个空格：" + md.title,
  )
  assert_true(md.languages.length() == 3, msg="三种语言都要保留")
  assert_true(md.languages[2] == "fr", msg="第三个语言")
  assert_true(md.titles.length() == 3, msg="三个标题")
  assert_true(md.titles[0].dir == "rtl", msg="dir 随记录保留")
  assert_true(
    md.titles[0].lang == "en",
    msg="继承 metadata@xml:lang：" + md.titles[0].lang,
  )
  assert_true(
    md.titles[1].lang == "fr",
    msg="元素自身 xml:lang 覆盖继承：" + md.titles[1].lang,
  )
  assert_true(
    md.titles[2].lang == "",
    msg="xml:lang=\"\" 显式重置为空：" + md.titles[2].lang,
  )
  let recs = @epub.dc_records(md, "language")
  assert_true(recs.length() == 3, msg="语言也有记录")
}

///|
/// B8：EPUB 2 的 OPF 命名空间前缀改名后限定属性仍要命中；
/// `package/@dir=rtl` 要沿继承链传给未单独标注的元数据。
test "B8 OPF2 前缀改名与 package@dir 继承" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<o:package xmlns:o=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"uid\" dir=\"rtl\">",
    "  <o:metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b8</dc:identifier>",
    "    <dc:title>前缀</dc:title><dc:language>zh</dc:language>", "    <dc:creator o:role=\"ill\" o:file-as=\"Plate, XII\">插画师</dc:creator>",
    "    <o:meta name=\"cover\" content=\"cover\"/>", "  </o:metadata>", "  <o:manifest><o:item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></o:manifest>",
    "  <o:spine><o:itemref idref=\"ch1\"/></o:spine>", "</o:package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, true) {
    Err(e) => assert_true(false, msg="OPF2 应可解析：" + e)
    Ok(info) => {
      let creators = @epub.dc_records(info.metadata, "creator")
      assert_true(creators.length() == 1, msg="一位 creator")
      assert_true(
        creators[0].role == "ill",
        msg="别名前缀的 role：" + creators[0].role,
      )
      assert_true(
        creators[0].file_as == "Plate, XII",
        msg="别名前缀的 file-as：" + creators[0].file_as,
      )
      assert_true(
        creators[0].dir == "rtl",
        msg="继承包方向：" + creators[0].dir,
      )
      assert_true(
        info.metadata.metas.length() > 0 && info.metadata.metas[0].dir == "rtl",
        msg="meta 同样继承方向",
      )
    }
  }
}

///|
/// B9：`role` 的词表身份按 URI 判定，合法别名前缀与无 scheme 写法都要生效。
test "B9 role：无 scheme 与别名前缀都按 MARC relators 解析" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b9</dc:identifier>",
    "    <dc:title>角色</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "    <dc:creator id=\"a1\">文字作者</dc:creator>", "    <meta refines=\"#a1\" property=\"role\">aut</meta>",
    "    <dc:creator id=\"a2\">插画师</dc:creator>", "    <meta refines=\"#a2\" property=\"role\" scheme=\"m:relators\" xmlns:m=\"http://id.loc.gov/vocabulary/\">ill</meta>",
    "    <dc:contributor id=\"a3\">译者</dc:contributor>", "    <meta refines=\"#a3\" property=\"role\" scheme=\"marc:relators\">trl</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("b9.epub", opf, [])
  let md = b.metadata
  assert_true(md.creators.length() == 2, msg="两位 creator")
  assert_true(
    md.creators[1].1 == "ill",
    msg="别名前缀的 ill 不被写成 aut：" + md.creators[1].1,
  )
  let a1 = @epub.dc_records(md, "creator")
  assert_true(a1.length() == 2, msg="creator 记录两条")
  assert_true(a1[1].role == "ill", msg="记录里的角色：" + a1[1].role)
  assert_true(a1[1].role_declared, msg="角色由出版物声明")
  let contrib = @epub.dc_records(md, "contributor")
  assert_true(
    contrib[0].role == "trl",
    msg="contributor 的 MARC 角色：" + contrib[0].role,
  )
}

///|
/// B9：大写前缀必须原样保留才能按 EPUB 词汇映射展开；同名 XML 命名空间
/// 与 `package@prefix` 共存时以 EPUB 词汇为准。
test "B9 大写 MARC 前缀与同名前缀共存" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" prefix=\"M: http://id.loc.gov/vocabulary/\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:M=\"urn:foreign\">",
    "    <dc:identifier id=\"uid\">urn:uuid:b9upper</dc:identifier>", "    <dc:title>角色</dc:title><dc:language>zh</dc:language>",
    "    <dc:creator id=\"a1\">作者</dc:creator>", "    <dc:creator id=\"a2\">插画师</dc:creator>",
    "    <meta refines=\"#a2\" property=\"role\" scheme=\"M:relators\">ill</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let md = open_custom("b9-upper.epub", opf, []).metadata
  let creators = @epub.dc_records(md, "creator")
  assert_true(creators.length() == 2, msg="两位 creator")
  assert_true(
    creators[0].role != "ill",
    msg="未声明角色的作者不应继承插画师角色：" +
      creators[0].role,
  )
  assert_true(
    creators[1].role == "ill",
    msg="大写前缀的插画师不能被写成 aut：" + creators[1].role,
  )
}

///|
/// B10：书系、无障碍、关联元数据、media-overlay 与 page-spread 都要保真。
test "B10 通用 meta/link 与清单属性保真" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b10</dc:identifier>",
    "    <dc:title>书系书</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "    <meta property=\"belongs-to-collection\" id=\"c01\">月球三部曲</meta>",
    "    <meta refines=\"#c01\" property=\"group-position\">2</meta>", "    <meta property=\"schema:accessibilitySummary\">含图片，正文可读。</meta>",
    "    <meta property=\"schema:accessibilityFeature\">structuralNavigation</meta>",
    "    <meta property=\"schema:accessibilityFeature\">alternativeText</meta>",
    "    <link rel=\"record\" href=\"meta/onix.xml\" media-type=\"application/xml\"/>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\" media-overlay=\"smil1\"/>",
    "    <item id=\"smil1\" href=\"ch1.smil\" media-type=\"application/smil+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\" properties=\"page-spread-left\"/></spine>",
    "</package>",
  ])
  let b = open_custom("b10.epub", opf, [
    ("OEBPS/ch1.smil", @util.join_nl(["<?xml version=\"1.0\"?>", "<smil/>"])),
    (
      "OEBPS/meta/onix.xml",
      @util.join_nl(["<?xml version=\"1.0\"?>", "<records/>"]),
    ),
  ])
  let md = b.metadata
  let (name, pos) = @epub.collection_of(md)
  assert_true(name == "月球三部曲", msg="书系名：" + name)
  assert_true(pos == "2", msg="书系序号：" + pos)
  assert_true(
    @epub.accessibility_summary(md) == "含图片，正文可读。",
    msg="无障碍摘要",
  )
  assert_true(
    @epub.accessibility_features(md).length() == 2,
    msg="两条无障碍特性",
  )
  assert_true(
    @epub.link_hrefs(md, "record").length() == 1,
    msg="record 关联元数据",
  )
  match @epub.find_item_by_id(b, "ch1") {
    None => panic()
    Some(it) =>
      assert_true(
        it.media_overlay == "smil1",
        msg="media-overlay：" + it.media_overlay,
      )
  }
  assert_true(
    b.spine[0].properties.length() == 1,
    msg="itemref properties 保留",
  )
  assert_true(
    b.spine[0].properties[0] == "page-spread-left",
    msg="page-spread token",
  )
}

///|
/// B10：`sc:` 是 `schema:` 的等价前缀；通用记录保留属性值的原始大小写；
/// `<link hreflang>` 描述目标语言，不能被包语言覆盖。
test "B10 等价前缀、大小写保真与 hreflang" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" xml:lang=\"en\" prefix=\"sc: http://schema.org/\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b10alias</dc:identifier>",
    "    <dc:title>别名</dc:title><dc:language>en</dc:language>", "    <meta property=\"sc:accessibilitySummary\">With images.</meta>",
    "    <meta property=\"sc:accessibilityFeature\">alternativeText</meta>", "    <link rel=\"record\" href=\"record.xhtml\" hreflang=\"de\"/>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let md = open_custom("b10-alias.epub", opf, []).metadata
  assert_true(
    @epub.accessibility_summary(md) == "With images.",
    msg="sc: 别名命中快捷查询：" + @epub.accessibility_summary(md),
  )
  assert_true(
    @epub.accessibility_features(md).length() == 1,
    msg="sc: 别名命中多值查询",
  )
  assert_true(
    md.metas.length() > 0 && md.metas[0].property == "sc:accessibilitySummary",
    msg="通用记录保留原始大小写：" +
      (if md.metas.length() > 0 { md.metas[0].property } else { "" }),
  )
  assert_true(md.links.length() == 1, msg="一条关联记录")
  assert_true(
    md.links[0].lang == "de",
    msg="目标语言保留 hreflang：" + md.links[0].lang,
  )
}

///|
/// B12：远程字体不再以空字符串出现在 `font_paths()`，位置类型可查。
test "B12 远程/内嵌条目不给归档路径，位置类型可区分" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b12</dc:identifier>",
    "    <dc:title>字体</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"local\" href=\"fonts/a.woff2\" media-type=\"font/woff2\"/>",
    "    <item id=\"remote\" href=\"https://cdn.example.com/b.woff2\" media-type=\"font/woff2\"/>",
    "    <item id=\"inline\" href=\"data:font/woff2;base64,AAAA\" media-type=\"font/woff2\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("b12.epub", opf, [("OEBPS/fonts/a.woff2", "wOF2")])
  let fonts = @epub.font_paths(b)
  assert_true(fonts.length() == 1, msg="只有归档内的字体有路径")
  assert_true(
    fonts[0] == "OEBPS/fonts/a.woff2",
    msg="字体路径：" + fonts[0],
  )
  for f in fonts {
    assert_true(f.length() > 0, msg="font_paths 不得含空串")
  }
  match @epub.find_item_by_id(b, "remote") {
    None => panic()
    Some(it) => {
      assert_true(it.location == "remote", msg="远程位置：" + it.location)
      assert_true(it.path == "", msg="远程条目没有归档路径")
      assert_true(
        it.href == "https://cdn.example.com/b.woff2",
        msg="原始 href 仍在 manifest：" + it.href,
      )
    }
  }
  match @epub.find_item_by_id(b, "inline") {
    None => panic()
    Some(it) => assert_true(it.location == "inline", msg="内嵌位置")
  }
  assert_true(@epub.remote_items(b).length() == 1, msg="远程条目可枚举")
}

///|
/// B9：OPF 的 `prefix` 属性（EPUB 3.3 §7.2）与 `xmlns` 是两套机制。
/// 合法书常写 `prefix="m: http://id.loc.gov/vocabulary/"` 再 `scheme="m:relators"`。
test "B9 package/@prefix 声明的词表前缀同样生效" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" prefix=\"m: http://id.loc.gov/vocabulary/\" xml:lang=\"en\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:b9b</dc:identifier>",
    "    <dc:title>别名</dc:title><dc:language>en</dc:language>", "    <dc:creator id=\"ill\">Painter</dc:creator>",
    "    <meta refines=\"#ill\" property=\"role\" scheme=\"m:relators\">ill</meta>",
    "    <meta property=\"dcterms:modified\">2026-11-30T00:00:00Z</meta>", "  </metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("b9b.epub", opf, [])
  assert_true(
    b.metadata.creators[0].1 == "ill",
    msg="prefix 属性声明的别名解析：" + b.metadata.creators[0].1,
  )
}

// ---------------- A9：字体混淆 ≠ 内容加密 ----------------

///|
fn opf_with_font(font_href : String) -> String {
  @util.join_nl([
    "<?xml version=\"1.0\"?>",
    "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
    "    <dc:identifier id=\"uid\">urn:uuid:obfuscated</dc:identifier>",
    "    <dc:title>混淆字体书</dc:title>",
    "    <dc:language>zh</dc:language>",
    "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>",
    "  </metadata>",
    "  <manifest>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"font1\" href=\"" +
    font_href +
    "\" media-type=\"font/otf\"/>",
    "  </manifest>",
    "  <spine><itemref idref=\"ch1\"/></spine>",
    "</package>",
  ])
}

///|
fn encryption_xml(entries : Array[(String, String)]) -> String {
  let lines : Array[String] = [
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"",
    "            xmlns:enc=\"http://www.w3.org/2001/04/xmlenc#\">",
  ]
  for e in entries {
    lines.push("  <enc:EncryptedData>")
    lines.push("    <enc:EncryptionMethod Algorithm=\"" + e.0 + "\"/>")
    lines.push("    <enc:CipherData>")
    lines.push("      <enc:CipherReference URI=\"" + e.1 + "\"/>")
    lines.push("    </enc:CipherData>")
    lines.push("  </enc:EncryptedData>")
  }
  lines.push("</encryption>")
  @util.join_nl(lines)
}

///|
/// A9：只混淆了一个字体的开放 EPUB 过去会报「整本文档加密、内核不解密」，
/// 用户以为读不了；实际正文完全可读，只是字形错乱。
test "A9 只有字体混淆时不报整本加密，并给出字体路径" {
  let b = open_custom("font-only.epub", opf_with_font("Fonts/x.otf"), [
    (
      "META-INF/encryption.xml",
      encryption_xml([
        ("http://www.idpf.org/2008/embedding", "OEBPS/Fonts/x.otf"),
      ]),
    ),
    ("OEBPS/Fonts/x.otf", "OTTO"),
  ])
  assert_eq(b.encryption.encrypted, false, msg="字体混淆不算内容加密")
  assert_eq(b.encryption.entries.length(), 1)
  assert_eq(b.encryption.entries[0].kind, "obfuscation")
  assert_eq(b.encryption.entries[0].path, "OEBPS/Fonts/x.otf")
  // 正文照常可读。
  assert_eq(@epub.chapter_paths(b).length(), 1)
  // 宿主能拿到具体字体路径。
  let fonts = @epub.obfuscated_fonts(b)
  assert_eq(fonts.length(), 1)
  assert_eq(fonts[0], "OEBPS/Fonts/x.otf")
  assert_true(
    @epub.is_font_obfuscated(b, "OEBPS/Fonts/x.otf"),
    msg="按路径可查",
  )
  assert_true(
    !@epub.is_font_obfuscated(b, "OEBPS/Fonts/y.otf"),
    msg="未命中的路径不算",
  )
  assert_eq(@epub.encrypted_paths(b).length(), 0)
  assert_true(
    @util.contains(b.encryption.message, "混淆"),
    msg="提示语应说明混淆：" + b.encryption.message,
  )
  assert_true(
    !@util.contains(b.encryption.message, "文档声明加密"),
    msg="不应报整本加密：" + b.encryption.message,
  )
}

///|
/// A9：Adobe 的 `#RC` 同样是字体混淆，大小写不同也要认。
test "A9 Adobe 字体混淆算法也识别" {
  let b = open_custom("font-adobe.epub", opf_with_font("Fonts/y.otf"), [
    (
      "META-INF/encryption.xml",
      encryption_xml([("http://ns.adobe.com/pdf/enc#RC", "OEBPS/Fonts/y.otf")]),
    ),
    ("OEBPS/Fonts/y.otf", "OTTO"),
  ])
  assert_eq(b.encryption.encrypted, false)
  assert_eq(@epub.obfuscated_fonts(b).length(), 1)
}

///|
/// A9：字体混淆与真正的内容加密要分别报告，不能混成一句话。
test "A9 内容加密与字体混淆分别报告" {
  let b = open_custom("mixed-enc.epub", opf_with_font("Fonts/x.otf"), [
    (
      "META-INF/encryption.xml",
      encryption_xml([
        ("http://www.w3.org/2001/04/xmlenc#aes128-cbc", "OEBPS/ch1.xhtml"),
        ("http://www.idpf.org/2008/embedding", "OEBPS/Fonts/x.otf"),
      ]),
    ),
    ("OEBPS/Fonts/x.otf", "OTTO"),
  ])
  assert_eq(b.encryption.encrypted, true, msg="有内容加密")
  assert_eq(@epub.encrypted_paths(b).length(), 1)
  assert_eq(@epub.encrypted_paths(b)[0], "OEBPS/ch1.xhtml")
  assert_eq(@epub.obfuscated_fonts(b).length(), 1)
  assert_true(
    @util.contains(b.encryption.message, "不实现解密"),
    msg="提示语含解密说明：" + b.encryption.message,
  )
  assert_true(
    @util.contains(b.encryption.message, "混淆"),
    msg="提示语同时含字体混淆：" + b.encryption.message,
  )
  assert_true(
    @util.contains(b.encryption.schemes, "aes128-cbc") &&
    @util.contains(b.encryption.schemes, "embedding"),
    msg="scheme 合集：" + b.encryption.schemes,
  )
}

///|
/// X8：OCF 与 NCX 的标准词汇按展开名识别，根元素换成无关命名空间必须失败。
test "X8 container 与 NCX 的根命名空间被校验" {
  let rf = "<rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles>"
  let good_container = "<container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" version=\"1.0\">" +
    rf +
    "</container>"
  let bad_container = "<container xmlns=\"urn:wrong\" version=\"1.0\">" +
    rf +
    "</container>"
  match @epub.parse_container(good_container, false) {
    Ok(_) => ()
    Err(e) => assert_true(false, msg=e)
  }
  match @epub.parse_container(bad_container, false) {
    Err(e) => assert_true(@util.contains(e, "container"), msg=e)
    Ok(_) => assert_true(false, msg="外来容器命名空间不应通过")
  }
  let ncx_body = "<navMap><navPoint id=\"n1\" playOrder=\"1\"><navLabel><text>章</text></navLabel><content src=\"ch1.xhtml\"/></navPoint></navMap>"
  let good_ncx = "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\">" +
    ncx_body +
    "</ncx>"
  let bad_ncx = "<ncx xmlns=\"urn:wrong\" version=\"2005-1\">" +
    ncx_body +
    "</ncx>"
  match @epub.parse_ncx_sections("toc.ncx", good_ncx) {
    Ok(_) => ()
    Err(e) => assert_true(false, msg=e)
  }
  match @epub.parse_ncx_sections("toc.ncx", bad_ncx) {
    Err(e) => assert_true(@util.contains(e, "NCX"), msg=e)
    Ok(_) => assert_true(false, msg="外来 NCX 命名空间不应通过")
  }
}

///|
/// E02：自定义前缀绑定到 schema.org 时快捷查询必须命中；
/// 同名前缀绑定到外来词表时不能靠字面拼写冒充摘要。
test "E02 词表身份按展开 URL 判定" {
  let good = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" prefix=\"s: http://schema.org/\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:e02good</dc:identifier>",
    "    <dc:title>自定义前缀</dc:title><dc:language>zh</dc:language>", "    <meta property=\"s:accessibilitySummary\">自定义词表绑定</meta>",
    "  </metadata>", "  <manifest><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>",
    "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  assert_true(
    @epub.accessibility_summary(open_custom("e02-good.epub", good, []).metadata) ==
    "自定义词表绑定",
    msg="schema.org 的自定义前缀应命中",
  )
  let foreign = @util.replace_all(
    good, "s: http://schema.org/", "s: urn:foreign",
  )
  assert_true(
    @epub.accessibility_summary(
      open_custom("e02-foreign.epub", foreign, []).metadata,
    ) ==
    "",
    msg="外来词表不应冒充 schema.org",
  )
}

///|
/// E03：`role` 的 scheme 必须展开为完整 URL 再按 relators 词表判定；
/// 词表根下的语言词表不能把 `eng` 收成作者角色。
test "E03 词表根不能冒充 relators" {
  let build = fn(
    prefix : String,
    scheme : String,
    role : String,
  ) -> @epub.EpubBook {
    let opf = @util.join_nl([
      "<?xml version=\"1.0\"?>",
      "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\" prefix=\"" +
      prefix +
      "\">",
      "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
      "    <dc:identifier id=\"uid\">urn:uuid:e03</dc:identifier>",
      "    <dc:title>角色</dc:title><dc:language>en</dc:language>",
      "    <dc:creator id=\"who\">Someone</dc:creator>",
      "    <meta refines=\"#who\" property=\"role\" scheme=\"" +
      scheme +
      "\">" +
      role +
      "</meta>",
      "  </metadata>",
      "  <manifest><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>",
      "  <spine><itemref idref=\"ch1\"/></spine>",
      "</package>",
    ])
    open_custom("e03.epub", opf, [])
  }
  let lang = build(
    "lang: http://id.loc.gov/vocabulary/iso639-2", "lang:relators", "eng",
  )
  assert_true(
    lang.metadata.creators[0].1 == "aut",
    msg="语言词表不应给作者角色",
  )
  let marc = build("m: http://id.loc.gov/vocabulary/", "m:relators", "ill")
  assert_true(
    marc.metadata.creators[0].1 == "ill",
    msg="合法 relators 仍生效",
  )
}

///|
/// E04/E05：landmarks 链接自己声明的 OPS 前缀生效，标签语言沿
/// 根 -> nav -> li -> a 继承，且近层声明可以覆盖。
test "E04/E05 landmarks 局部前缀与语言继承" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xml:lang=\"ar\">",
    "<body><nav epub:type=\"landmarks\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><ol>",
    "  <li><a href=\"ch1.xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" epub:type=\"bodymatter\" xml:lang=\"ar-EG\">正文</a></li>",
    "  <li><a href=\"ch2.xhtml\" epub:type=\"bodymatter\">附录</a></li>", "</ol></nav></body></html>",
  ])
  match @epub.parse_nav_sections("nav.xhtml", nav) {
    Err(e) => assert_true(false, msg=e)
    Ok(res) => {
      let points = res.0[0].points
      assert_true(points.length() == 2, msg="两条 landmarks")
      assert_true(
        points[0].purpose == "bodymatter",
        msg="局部前缀应生效",
      )
      assert_true(
        points[0].labels[0].lang == "ar-EG",
        msg="近层语言：" + points[0].labels[0].lang,
      )
      assert_true(
        points[1].labels[0].lang == "ar",
        msg="上层语言继承：" + points[1].labels[0].lang,
      )
    }
  }
}

///|
/// E10：字体混淆 URI 按 OCF 根解析时要能找到二进制条目。
test "E10 根目录下的二进制字体可被识别" {
  let enc = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" xmlns:enc=\"http://www.w3.org/2001/04/xmlenc#\">",
    "  <enc:EncryptedData><enc:EncryptionMethod Algorithm=\"http://www.idpf.org/2008/embedding\"/>",
    "    <enc:CipherData><enc:CipherReference URI=\"font.otf\"/></enc:CipherData></enc:EncryptedData>",
    "</encryption>",
  ])
  let a = @container.archive_with_binaries(
    "root-font.epub",
    [("META-INF/encryption.xml", enc)],
    [("font.otf", [0x4f, 0x54, 0x54, 0x4f])],
  )
  let info = @epub.detect_encryption(a, "OEBPS/content.opf")
  assert_true(info.entries.length() == 1, msg="识别一条混淆记录")
  assert_true(
    info.entries[0].path == "font.otf",
    msg="路径：" + info.entries[0].path,
  )
}

///|
/// E11：文本与二进制共用重名索引，第二条同名二进制必须告警。
test "E11 二进制重名必须告警" {
  let (_, warnings, cut) = @container.build_checked_with_binaries(
    "dup.epub",
    [("a.txt", "first")],
    [("font.otf", [1]), ("font.otf", [2]), ("a.txt", [3])],
    1024,
  )
  assert_true(!cut, msg="预算足够")
  let mut count = 0
  for w in warnings {
    if @util.contains(w, "重复条目名") {
      count = count + 1
    }
  }
  assert_true(
    count == 2,
    msg="二进制同名与文本同名都应告警：" + count.to_string(),
  )
}

///|
/// EPUB-05：重复 OPF 结构要告警，bindings 要解析，多条 cover meta 要逐条找可用项。
test "EPUB-05 重复结构、bindings 与多条封面 meta" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:epub05</dc:identifier>",
    "    <dc:title>封面测试</dc:title><dc:language>zh</dc:language>", "    <meta name=\"cover\" content=\"missing\"/>",
    "    <meta name=\"cover\" content=\"cover2\"/>", "  </metadata>", "  <metadata><dc:title>重复元数据</dc:title></metadata>",
    "  <manifest>", "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"cover2\" href=\"cover2.png\" media-type=\"image/png\"/>", "  </manifest>",
    "  <manifest/>", "  <spine><itemref idref=\"ch1\"/></spine>", "  <spine/>", "  <bindings><mediaType media-type=\"application/mathml+xml\" handler=\"math\"/></bindings>",
    "</package>",
  ])
  let b = open_custom("epub05.epub", opf, [])
  assert_eq(b.bindings.length(), 1, msg="bindings 不应丢失")
  assert_eq(
    @epub.binding_handler_for(b, "application/mathml+xml; charset=utf-8"),
    "math",
    msg="媒体类型参数不应影响 handler 查询",
  )
  assert_eq(
    b.metadata.cover_path,
    "OEBPS/cover2.png",
    msg="取第一条可用封面",
  )
  let mut dup_count = 0
  for w in b.warnings {
    if @util.contains(w, "出现多个 <") {
      dup_count = dup_count + 1
    }
  }
  assert_true(dup_count >= 3, msg="metadata/manifest/spine 重复都应告警")
}

///|
/// EPUB-05：外来命名空间的 dc-metadata 包装不能冒充 OPF 遗留包装展开。
test "EPUB-05 外来 dc-metadata 包装不得注入元数据" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:x=\"urn:foreign\">",
    "    <x:dc-metadata><dc:title>外来标题</dc:title></x:dc-metadata>", "  </metadata>",
    "  <manifest><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>",
    "  <spine><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let b = open_custom("epub05-ns.epub", opf, [])
  assert_eq(
    b.metadata.title,
    "",
    msg="外来包装内的标题不能进入 OPF 元数据",
  )
}

///|
/// EPUB-07：加密声明元素必须绑定到 xmlenc 命名空间；strict 失败按加密保守处理。
test "EPUB-07 加密声明的命名空间守卫与 strict 重解析" {
  let foreign = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<encryption xmlns=\"urn:foreign\">", "  <EncryptedData><EncryptionMethod Algorithm=\"urn:evil\"/></EncryptedData>",
    "</encryption>",
  ])
  let a_foreign = @container.archive("foreign-enc.epub", [
    ("META-INF/encryption.xml", foreign),
  ])
  let info_foreign = @epub.detect_encryption(a_foreign, "OEBPS/content.opf")
  assert_eq(
    info_foreign.encrypted,
    false,
    msg="外来命名空间不能声明加密",
  )
  assert_eq(info_foreign.entries.length(), 0)

  let malformed = "<?xml version=\"1.0\"?><encryption><EncryptedData>"
  let a_bad = @container.archive("bad-enc.epub", [
    ("META-INF/encryption.xml", malformed),
  ])
  let info_bad = @epub.detect_encryption(a_bad, "OEBPS/content.opf")
  assert_eq(
    info_bad.encrypted,
    true,
    msg="strict 失败必须保守按加密处理",
  )
  assert_true(
    @util.contains(info_bad.message, "严格良构"),
    msg="诊断应说明 strict 失败：" + info_bad.message,
  )
}

///|
/// 报告 P2：目录型 `<base href="Text/">` 只改相对链接的解析目录，
/// 纯锚点仍指当前 nav 文档，不能被解成目录路径。
test "P2 目录型 base href 下纯锚点仍指当前文档" {
  let nav = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\">",
    "<head><title>Book</title><base href=\"Text/\"/></head><body>", "<nav epub:type=\"toc\"><ol>",
    "  <li><a href=\"#entry\">Entry</a></li>", "</ol></nav></body></html>",
  ])
  match @epub.parse_nav("OPS/nav.xhtml", nav) {
    Err(e) => assert_true(false, msg="nav 应解析成功：" + e)
    Ok((points, _)) => {
      assert_eq(points.length(), 1)
      assert_true(
        points[0].path == "OPS/nav.xhtml",
        msg="纯锚点路径被目录型 base 改写：" + points[0].path,
      )
      assert_true(points[0].fragment == "entry", msg="片段应保留")
    }
  }
}

///|
/// 报告 P3/P4/P5：properties 大小写、media-type 缺失去告警并回退、
/// spine 重复 idref 去重并告警。
test "P3-P5 OPF 解析兼容与告警修复" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:report</dc:identifier>",
    "    <dc:title>报告</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-12-10T00:00:00Z</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"NAV\"/>",
    "    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml; charset=utf-8\"/>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\"/>", "  </manifest>", "  <spine toc=\"ncx\"><itemref idref=\"ch1\"/><itemref idref=\"ch1\"/></spine>",
    "</package>",
  ])
  match @epub.parse_opf("OEBPS/content.opf", opf, false) {
    Err(e) => assert_true(false, msg="OPF 应解析成功：" + e)
    Ok(info) => {
      let mut nav_ok = false
      let mut mt = ""
      for m in info.manifest {
        if m.id == "nav" && @epub.has_prop(m, "nav") {
          nav_ok = true
        }
        if m.id == "ch1" {
          mt = m.media_type
        }
      }
      assert_true(nav_ok, msg="properties=NAV 应被小写识别")
      assert_true(
        mt == "application/xhtml+xml",
        msg="缺 media-type 应按扩展名回退：" + mt,
      )
      assert_eq(info.spine.length(), 1, msg="重复 idref 应去重")
      let mut hit = 0
      for w in info.warnings {
        if @util.contains(w, "缺少 media-type") ||
          @util.contains(w, "重复 idref") {
          hit = hit + 1
        }
      }
      assert_true(hit >= 2, msg="两类违规都应告警：" + hit.to_string())
    }
  }
}

///|
/// 报告 P3：带 `; charset=utf-8` 参数的 NCX media-type 不应让整棵目录丢失。
test "P3 带媒体类型参数的 NCX 目录仍可用" {
  let opf = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "    <dc:identifier id=\"uid\">urn:uuid:ncx-param</dc:identifier>",
    "    <dc:title>参数</dc:title><dc:language>zh</dc:language>", "    <meta property=\"dcterms:modified\">2026-12-10T00:00:00Z</meta>",
    "  </metadata>", "  <manifest>", "    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml; charset=utf-8\"/>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "  </manifest>", "  <spine toc=\"ncx\"><itemref idref=\"ch1\"/></spine>", "</package>",
  ])
  let ncx = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\">",
    "<navMap><navPoint><navLabel><text>参数目录</text></navLabel><content src=\"ch1.xhtml\"/></navPoint></navMap>",
    "</ncx>",
  ])
  let b = open_custom("ncx-param.epub", opf, [("OEBPS/toc.ncx", ncx)])
  assert_true(b.toc_source == "ncx", msg="采纳来源：" + b.toc_source)
  assert_true(b.ncx_toc.length() == 1, msg="NCX 不应整棵丢失")
}
