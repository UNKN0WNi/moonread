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
