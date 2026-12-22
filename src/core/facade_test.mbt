///|
test "P0 门面：toc_to_json 输出目录树与扁平条目" {
  let b = basic_book()
  let text = @core.toc_to_json(b)
  match @jsonio.parse(text) {
    Err(_) => panic()
    Ok(v) => {
      assert_true(
        @jsonio.obj_get(v, "source") is Some(@jsonio.JStr("nav")),
        msg="source=nav",
      )
      assert_true(
        @jsonio.obj_get(v, "total_items") is Some(@jsonio.JInt(2)),
        msg="total_items=2",
      )
      match @jsonio.obj_get(v, "entries") {
        Some(@jsonio.JArr(xs)) =>
          assert_true(xs.length() == 2, msg="entries 2 项")
        _ => panic()
      }
    }
  }
}

///|
test "P0 门面：chapter_pages_to_json 含文本、页与锚点落页" {
  let b = basic_book()
  match @core.render_chapter(b, 0) {
    Err(_) => panic()
    Ok(cp) => {
      let text = @core.chapter_pages_to_json(cp)
      match @jsonio.parse(text) {
        Err(_) => panic()
        Ok(v) => {
          assert_true(
            @jsonio.obj_get(v, "chapter_path")
            is Some(@jsonio.JStr("OEBPS/ch1.xhtml")),
            msg="chapter_path",
          )
          match @jsonio.obj_get(v, "text") {
            Some(@jsonio.JStr(s)) =>
              assert_true(s.contains("Hello from MoonBit."), msg="含正文")
            _ => panic()
          }
          match @jsonio.obj_get(v, "pages") {
            Some(@jsonio.JArr(pages)) =>
              assert_true(pages.length() >= 1, msg="至少一页")
            _ => panic()
          }
          match @jsonio.obj_get(v, "anchors") {
            Some(@jsonio.JArr(_)) => ()
            _ => panic()
          }
        }
      }
    }
  }
}

///|
test "P0 门面：book_report_to_json 汇总元数据、目录与章节" {
  let b = basic_book()
  let text = @core.book_report_to_json(b)
  match @jsonio.parse(text) {
    Err(_) => panic()
    Ok(v) => {
      match @jsonio.obj_get(v, "metadata") {
        Some(md) =>
          assert_true(
            @jsonio.obj_get(md, "title")
            is Some(@jsonio.JStr("MoonRead 样例")),
            msg="元数据标题",
          )
        _ => panic()
      }
      match @jsonio.obj_get(v, "chapters") {
        Some(@jsonio.JArr(cs)) =>
          assert_true(cs.length() == 2, msg="两章报告")
        _ => panic()
      }
    }
  }
}

///|
test "P0 门面：backend_from_name 严格校验" {
  assert_true(@core.backend_from_name("null") == Ok(@render.Null), msg="null")
  assert_true(
    @core.backend_from_name("Crater") == Ok(@render.Crater),
    msg="crater",
  )
  assert_true(
    @core.backend_from_name("pdf") is Err(_),
    msg="未知后端报错",
  )
}

///|
test "P0 门面：损坏字节打开失败而不 panic" {
  let bad : Bytes = b"\x50\x4b\x03\x04broken"
  assert_true(
    @core.open_book_from_bytes(
      "bad.epub",
      bad,
      @config.default_config(),
      empty_rules(),
      @render.Null,
    )
    is Err(_),
    msg="损坏字节应返回错误",
  )
  assert_true(
    @core.book_report_from_json("bad.epub", bad, "", "", "null") is Err(_),
    msg="book_report_from_json 损坏字节报错",
  )
  assert_true(
    @core.book_report_from_json("bad.epub", bad, "", "", "pdf") is Err(_),
    msg="book_report_from_json 未知后端报错",
  )
}

///|
test "P0 门面：progress JSON 往返" {
  let p = @paginator.make_progress_at(
    "book-1", 1, 2, "html[0]/body[1]/p[2]", 5, 10, "2026-01-01T00:00:00Z",
  )
  let text = @core.progress_to_json(p)
  match @core.progress_from_json(text) {
    Err(_) => panic()
    Ok(q) => {
      assert_true(q.book_key == "book-1", msg="book_key")
      assert_true(q.locator.anchor == "html[0]/body[1]/p[2]", msg="anchor")
    }
  }
}

///|
/// SEC：门面 html 字段是已清洗静态 HTML（XSS 回归）。
test "SEC 门面：html 字段清洗 script/事件/javascript/SVG 主动元素" {
  let a = @container.archive("evil.epub", [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml", "<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
    ),
    (
      "OEBPS/content.opf", "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"uid\">urn:uuid:evil</dc:identifier><dc:title>Evil</dc:title><dc:language>en</dc:language><meta property=\"dcterms:modified\">2026-01-01T00:00:00Z</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"ch1\"/></spine></package>",
    ),
    (
      "OEBPS/nav.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol><li><a href=\"ch1.xhtml\">Ch</a></li></ol></nav></body></html>",
    ),
    (
      "OEBPS/ch1.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p onclick=\"alert(1)\" style=\"color:red\">安全正文<a name=\"legacy-anchor\"></a><a href=\"javascript:alert(1)\">link</a><img src=\"javascript:alert(1)\" onerror=\"alert(2)\" alt=\"pic\"/></p><script>alert(3)</script><style>body{display:none}</style><svg onload=\"alert(4)\"><script>alert(5)</script><foreignObject><p>x</p></foreignObject><image href=\"javascript:alert(6)\"/></svg></body></html>",
    ),
  ])
  let b = match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
  let cp = match @core.render_chapter(b, 0) {
    Ok(c) => c
    Err(_) => panic()
  }
  let text = @core.chapter_pages_to_json(cp)
  let html = match @jsonio.parse(text) {
    Ok(v) =>
      match @jsonio.obj_get(v, "html") {
        Some(@jsonio.JStr(h)) => h
        _ => panic()
      }
    Err(_) => panic()
  }
  for
    bad in [
      "<script", "javascript:", "alert(", "onclick", "onerror", "onload", "<foreignobject",
      "<foreignObject", "<style", "display:none", "onload",
    ] {
    assert_true(
      !@util.contains(html, bad),
      msg="不得含 " + bad + "：" + html,
    )
  }
  assert_true(html.contains("安全正文"), msg="正常正文保留：" + html)
  assert_true(
    html.contains("href=\"#\""),
    msg="危险 href 降级为 #：" + html,
  )
  let anchors = match @jsonio.parse(text) {
    Ok(v) =>
      match @jsonio.obj_get(v, "anchors") {
        Some(@jsonio.JArr(xs)) => xs
        _ => []
      }
    Err(_) => []
  }
  let mut found_legacy = false
  for an in anchors {
    if an is @jsonio.JObj(kvs) {
      for kv in kvs {
        if kv.0 == "id" && kv.1 is @jsonio.JStr(s) && s == "legacy-anchor" {
          found_legacy = true
        }
      }
    }
  }
  assert_true(found_legacy, msg="a@name 锚点也进入 anchors")
}

///|
/// P2：章节内 `<style>` 经 process_css 收集到 chapter_css（Crater 外部 CSS /
/// 导出器 sanitize_css 来源）；内联 style 属性保留安全排版声明并剔除脚本式内容。
test "P2 门面：章节 style 收集与内联 style 属性清洗" {
  let a = @container.archive("css.epub", [
    ("mimetype", "application/epub+zip"),
    (
      "META-INF/container.xml", "<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>",
    ),
    (
      "OEBPS/content.opf", "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"uid\">urn:uuid:css</dc:identifier><dc:title>CSS</dc:title><dc:language>zh</dc:language><meta property=\"dcterms:modified\">2026-01-01T00:00:00Z</meta></metadata><manifest><item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/><item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"ch1\"/></spine></package>",
    ),
    (
      "OEBPS/nav.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><body><nav epub:type=\"toc\"><ol><li><a href=\"ch1.xhtml\">Ch</a></li></ol></nav></body></html>",
    ),
    (
      "OEBPS/ch1.xhtml", "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Ch</title><style>@import url(evil.css); p{font-weight:700}</style></head><body><p style=\"color:red; behavior:url(x); width:expression(alert(1)); background-image:url(javascript:alert(2))\">正文</p><img src=\"https://example.com/pic.png\" alt=\"remote\"/></body></html>",
    ),
  ])
  let b = match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
  let cp = match @core.render_chapter(b, 0) {
    Ok(c) => c
    Err(_) => panic()
  }
  assert_true(
    cp.chapter_css.contains("font-weight:700"),
    msg="章节 style 应收集：" + cp.chapter_css,
  )
  assert_true(
    !cp.chapter_css.contains("@import"),
    msg="@import 应被 process_css 剥离：" + cp.chapter_css,
  )
  let mut warned = false
  for w in cp.warnings {
    if w.contains("@import") {
      warned = true
    }
  }
  assert_true(warned, msg="@import 剥离应有 Recovery 告警")
  let text = @core.chapter_pages_to_json(cp)
  let html = match @jsonio.parse(text) {
    Ok(v) =>
      match @jsonio.obj_get(v, "html") {
        Some(@jsonio.JStr(h)) => h
        _ => panic()
      }
    Err(_) => panic()
  }
  assert_true(
    html.contains("style=\"color:red\""),
    msg="安全内联 style 应保留：" + html,
  )
  assert_true(
    html.contains("src=\"https://example.com/pic.png\""),
    msg="https 图片 URL 应保留（不再被 :// 一概拒绝）：" + html,
  )
  for bad in ["behavior", "expression", "javascript:", "<style"] {
    assert_true(!html.contains(bad), msg="不得含 " + bad + "：" + html)
  }
  let has_css_field = match @jsonio.parse(text) {
    Ok(v) =>
      match @jsonio.obj_get(v, "chapter_css") {
        Some(@jsonio.JStr(s)) => s.contains("font-weight:700")
        _ => false
      }
    Err(_) => false
  }
  assert_true(has_css_field, msg="章节 JSON 暴露 chapter_css 字段")
}

///|
/// P2：WIT 无状态存储包装（JSON 进 / JSON 出）与门面行为一致。
test "P2 门面：WIT 无状态 JSON 薄包装" {
  let empty = @core.bookmarks_new_json("book-1")
  assert_true(empty.contains("book-1"), msg="书签空存储：" + empty)
  let added = match
    @core.bookmarks_add_json(
      empty, "第一章", "笔记", 0, 0, 5, "html[0]/body[1]/p[0]", 0, "2026-01-01T00:00:00Z",
    ) {
    Err(_) => panic()
    Ok(s) => s
  }
  assert_true(
    added.contains("\"label\":\"第一章\"") &&
    added.contains("\"anchor\":\"html[0]/body[1]/p[0]\"") &&
    added.contains("\"total_pages\":5"),
    msg="新增书签 JSON（含 total_pages）：" + added,
  )
  let removed = match @core.bookmarks_remove_json(added, 1) {
    Err(_) => panic()
    Ok(s) => s
  }
  assert_true(
    removed.contains("\"items\":[]"),
    msg="删除后空表：" + removed,
  )
  assert_true(
    @core.bookmarks_add_json("{bad", "x", "", 0, 0, 0, "", 0, "") is Err(_),
    msg="坏 JSON 报错",
  )
  // P1-3：负下标必须拒绝且不能把 store 写坏（仍可解析）。
  for bad_args in [(-1, 0, 1, 0), (0, -1, 1, 0), (0, 0, -1, 0), (0, 0, 1, -1)] {
    let (ch, pg, tp, off) = bad_args
    assert_true(
      @core.bookmarks_add_json(empty, "x", "", ch, pg, tp, "", off, "")
      is Err(_),
      msg="负下标应报错",
    )
  }
  match @core.bookmarks_from_json(empty) {
    Err(_) => panic()
    Ok(_) => ()
  }
  let ann0 = @core.annotations_new_json("book-1")
  let ann1 = match
    @core.annotations_add_json(
      ann0, "OEBPS/ch1.xhtml", "html[0]/body[1]/p[0]", 0, 2, "yellow", "注", "2026-01-01T00:00:00Z",
    ) {
    Err(_) => panic()
    Ok(s) => s
  }
  assert_true(
    ann1.contains("\"block_path\":\"html[0]/body[1]/p[0]\""),
    msg="新增批注 JSON：" + ann1,
  )
  assert_true(
    @core.annotations_add_json(ann1, "", "p", 0, 1, "", "", "") is Err(_),
    msg="非法批注参数报错",
  )
  let ann2 = match @core.annotations_remove_json(ann1, 1) {
    Err(_) => panic()
    Ok(s) => s
  }
  assert_true(ann2.contains("\"items\":[]"), msg="删除批注后空表")
  let p = @paginator.make_progress_at(
    "book-1", 0, 0, "html[0]/body[1]/p[0]", 1, 1, "2026-01-01T00:00:00Z",
  )
  let described = match
    @core.progress_describe_json(@core.progress_to_json(p)) {
    Err(_) => panic()
    Ok(s) => s
  }
  assert_true(
    described.contains("第 1 章") && described.contains("第 1 页"),
    msg="进度描述：" + described,
  )
  assert_true(
    @core.progress_describe_json("{bad") is Err(_),
    msg="坏进度 JSON 报错",
  )
}
