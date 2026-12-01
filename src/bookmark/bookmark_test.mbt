///|
/// src/bookmark 单元测试（只覆盖 U5 相关的编号语义，其余走集成测试）。
///
/// 测试包是黑盒的，统一用 `@bookmark.` 前缀调用被测接口。
fn bm_loc(chapter : Int32, page : Int32) -> @paginator.Locator {
  @paginator.locator_at(chapter, page, 10, "")
}

///|
fn bm_add(s : @bookmark.Store, label : String, chapter : Int32) -> Int32 {
  @bookmark.add(s, label, "", bm_loc(chapter, 0), "2024-01-01T00:00:00Z")
}

///|
/// U5：编号必须在删除后仍然单调——宿主的增量同步以编号为准，
/// 复用旧编号会让同步方把新书签当成「那条已删的旧书签」。
test "U5 删除最大编号书签再新增不复用旧 ID" {
  let s = @bookmark.new_store("book-a")
  inspect(bm_add(s, "一", 0), content="1")
  inspect(bm_add(s, "二", 0), content="2")
  inspect(bm_add(s, "三", 1), content="3")
  let (after, hit) = @bookmark.remove(s, 3)
  inspect(hit, content="true")
  inspect(@bookmark.count(after), content="2")
  // 关键点：删掉编号最大的那条之后，新编号仍要往前走。
  inspect(bm_add(after, "四", 1), content="4")
  inspect(@bookmark.count(after), content="3")
}

///|
/// U5：计数器随存档一起落盘。进程重启（序列化 → 反序列化）后
/// 仍然不能复用被删掉的编号。
test "U5 计数器随存档往返保留" {
  let s = @bookmark.new_store("book-a")
  let _ = bm_add(s, "一", 0)
  let _ = bm_add(s, "二", 0)
  let (s2, _) = @bookmark.remove(s, 2)
  let back = match @bookmark.from_json_text(@bookmark.to_json_text(s2)) {
    Ok(v) => v
    Err(e) => fail("往返失败：" + e)
  }
  inspect(back.next_serial, content="3")
  inspect(bm_add(back, "三", 0), content="3")
}

///|
/// U5：编号重复的存档原先会被静默载入，之后改名与删除只作用于第一条，
/// 第二条变成不可达数据。载入必须拒绝。
test "U5 载入两条相同 ID 的书签被拒绝" {
  let text = "{\"book_key\":\"k\",\"version\":1,\"next_id\":3,\"items\":[" +
    "{\"id\":1,\"label\":\"A\",\"note\":\"\",\"chapter\":0,\"page\":0,\"total_pages\":1,\"anchor\":\"\",\"created\":\"\"}," +
    "{\"id\":1,\"label\":\"B\",\"note\":\"\",\"chapter\":0,\"page\":1,\"total_pages\":1,\"anchor\":\"\",\"created\":\"\"}]}"
  match @bookmark.from_json_text(text) {
    Ok(_) => fail("重复编号的存档不应载入成功")
    Err(e) =>
      if !e.contains("重复") {
        fail("错误信息应指出编号重复，实际：" + e)
      }
  }
}

///|
/// U5：旧存档没有 `next_id` 字段，按「现有最大编号 + 1」补齐，兼容不破坏。
test "U5 旧存档缺 next_id 时按最大编号补齐" {
  let text = "{\"book_key\":\"k\",\"version\":1,\"items\":[" +
    "{\"id\":4,\"label\":\"A\",\"note\":\"\",\"chapter\":0,\"page\":0,\"total_pages\":1,\"anchor\":\"\",\"created\":\"\"}," +
    "{\"id\":7,\"label\":\"B\",\"note\":\"\",\"chapter\":0,\"page\":1,\"total_pages\":1,\"anchor\":\"\",\"created\":\"\"}]}"
  let s = match @bookmark.from_json_text(text) {
    Ok(v) => v
    Err(e) => fail("旧存档应能载入：" + e)
  }
  inspect(@bookmark.count(s), content="2")
  inspect(s.next_serial, content="8")
  inspect(bm_add(s, "C", 0), content="8")
}

///|
/// U5：存档里的计数器小于现有最大编号（宿主手写或旧数据）时以最大编号为准，
/// 否则会立刻发出一个已存在的编号。
test "U5 存档计数器偏小时被纠正" {
  let text = "{\"book_key\":\"k\",\"version\":1,\"next_id\":2,\"items\":[" +
    "{\"id\":9,\"label\":\"A\",\"note\":\"\",\"chapter\":0,\"page\":0,\"total_pages\":1,\"anchor\":\"\",\"created\":\"\"}]}"
  let s = match @bookmark.from_json_text(text) {
    Ok(v) => v
    Err(e) => fail("应能载入：" + e)
  }
  inspect(bm_add(s, "B", 0), content="10")
}

///|
/// U5：`next_id` 字段本身也要校验类型与符号，否则 0 或负数会漏进编号空间。
test "U5 非法 next_id 被拒绝" {
  let mk = fn(field : String) {
    "{\"book_key\":\"k\",\"version\":1," + field + ",\"items\":[]}"
  }

  match @bookmark.from_json_text(mk("\"next_id\":0")) {
    Ok(_) => fail("next_id = 0 不应通过")
    Err(_) => ()
  }
  match @bookmark.from_json_text(mk("\"next_id\":\"9\"")) {
    Ok(_) => fail("next_id 为字符串不应通过")
    Err(_) => ()
  }
}

///|
/// R5：段内偏移随书签存档往返，旧档缺省 0。
test "R5 anchor_offset 随存档往返" {
  let s = @bookmark.new_store("book")
  let loc = @paginator.locator_at_offset(0, 2, 9, "tail", 300)
  let id = @bookmark.add(s, "书签", "", loc, "2026-12-01T00:00:00Z")
  let text = @bookmark.to_json_text(s)
  assert_true(text.contains("\"anchor_offset\":300"), msg=text)
  match @bookmark.from_json_text(text) {
    Err(e) => assert_true(false, msg=e)
    Ok(back) => {
      let b = @bookmark.find(back, id).unwrap()
      assert_true(b.locator.anchor_offset == 300, msg="偏移应保留")
    }
  }
  let old = "{\"book_key\":\"book\",\"version\":1,\"next_id\":2,\"items\":[{\"id\":1,\"label\":\"书签\",\"note\":\"\",\"chapter\":0,\"page\":2,\"total_pages\":9,\"anchor\":\"tail\",\"created\":\"2026-12-01T00:00:00Z\"}]}"
  match @bookmark.from_json_text(old) {
    Err(e) => assert_true(false, msg="旧档仍应可读：" + e)
    Ok(back) =>
      assert_true(
        @bookmark.find(back, id).unwrap().locator.anchor_offset == 0,
        msg="旧档缺省 0",
      )
  }
}

///|
/// R11：编号到达 Int32 上限后进入耗尽状态，不再发出重复 id。
test "R11 编号耗尽不再重复分配" {
  let s = @bookmark.new_store("book")
  let max = @paginator.locator_at(0, 0, 1, "")
  let id = @bookmark.add(s, "末号", "", max, "2026-12-01T00:00:00Z")
  assert_true(id == 1, msg="起始编号")
  // 公开字段允许宿主构造接近耗尽的状态。
  s.items[0] = @bookmark.Bookmark::{ ..s.items[0], id: 2147483647, }
  s.next_serial = 2147483647
  assert_true(
    @bookmark.add(s, "超号", "", max, "2026-12-01T00:00:00Z") == -1,
    msg="耗尽后应拒绝新增",
  )
  assert_true(s.items.length() == 1, msg="不应写出重复 id")
  let text = @bookmark.to_json_text(s)
  assert_true(
    text.contains("\"exhausted\":true"),
    msg="耗尽状态应持久化",
  )
}
