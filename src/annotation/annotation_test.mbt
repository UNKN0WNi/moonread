///|
test "P2 批注：增删改查与严格 JSON 往返" {
  let s = @annotation.new_store("book-1")
  let id = @annotation.add(
    s, "OEBPS/ch1.xhtml", "html[0]/body[1]/p[2]", 2, 5, "yellow", "重点", "2026-01-01T00:00:00Z",
  )
  assert_true(id == 1, msg="首条 id=1")
  assert_true(
    @annotation.add(s, "OEBPS/ch1.xhtml", "p", -1, 2, "", "", "") == -1,
    msg="负偏移拒绝",
  )
  assert_true(@annotation.update_note(s, id, "已修订"), msg="更新备注")
  let text = @annotation.to_json_text(s)
  match @annotation.from_json_text(text) {
    Err(e) => assert_true(false, msg="回读失败：" + e)
    Ok(t) => {
      assert_true(t.book_key == "book-1", msg="book_key")
      assert_true(t.items.length() == 1, msg="一条")
      assert_true(t.items[0].note == "已修订", msg="备注保留")
      assert_true(t.items[0].start_offset == 2, msg="偏移保留")
      assert_true(
        @annotation.highlight_text("中文高亮测试", 2, 4) == "高亮",
        msg="高亮切片",
      )
    }
  }
  let (s2, ok) = @annotation.remove(s, id)
  assert_true(ok && @annotation.find(s2, id) is None, msg="删除")
  let id2 = @annotation.add(s2, "OEBPS/ch1.xhtml", "p", 0, 1, "", "", "t")
  assert_true(id2 == 2, msg="id 不复用")
}

///|
test "P2 批注：未知字段与非法范围被拒绝" {
  let bad = "{\"version\":1,\"book_key\":\"b\",\"next_id\":1,\"items\":[{\"id\":1,\"chapter_path\":\"c\",\"block_path\":\"p\",\"start_offset\":5,\"end_offset\":2,\"color\":\"yellow\",\"note\":\"\",\"created\":\"\"}]}"
  assert_true(@annotation.from_json_text(bad) is Err(_), msg="end<start 拒绝")
  let unknown = "{\"version\":1,\"book_key\":\"b\",\"next_id\":1,\"items\":[],\"extra\":1}"
  assert_true(
    @annotation.from_json_text(unknown) is Err(_),
    msg="未知字段拒绝",
  )
}
