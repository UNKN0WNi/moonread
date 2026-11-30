///|
/// fzip 适配器测试：内存造 ZIP -> 真实解压 -> Archive。
/// 覆盖 mimetype 首位、文本 UTF-8 解码、二进制降级、坏输入不 panic。

///|
fn make_zip(entries : Array[(String, FixedArray[Byte])]) -> Bytes {
  let fixed = @fzip.zip_sync(entries)
  Bytes::from_array(fixed.exact_view())
}

///|
test "fzip 解压：mimetype 首位 + 文本条目" {
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/content.opf", @fzip.str_to_u8("<?xml version=\"1.0\"?><package/>")),
    ("OEBPS/ch.xhtml", @fzip.str_to_u8("<p>你好，世界</p>")),
  ])
  match @zipio.open_archive_from_bytes("sample.epub", z, 1048576) {
    Err(_) => panic()
    Ok(r) => {
      assert_eq(@container.entry_count(r.archive), 3)
      assert_true(@container.mimetype_is_first(r.archive))
      match @container.read(r.archive, "OEBPS/ch.xhtml") {
        Err(_) => panic()
        Ok(text) => assert_eq(text, "<p>你好，世界</p>")
      }
      assert_eq(r.total_bytes > 0, true)
    }
  }
}

///|
test "fzip 解压：二进制条目降级不进 Archive" {
  let img = FixedArray::make(8, b'\xff')
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/Images/cover.jpg", img),
  ])
  match @zipio.open_archive_from_bytes("sample.epub", z, 1048576) {
    Err(_) => panic()
    Ok(r) => {
      assert_eq(@container.entry_count(r.archive), 1)
      assert_eq(r.binary_names.length(), 1)
      assert_eq(r.binary_names[0], "OEBPS/Images/cover.jpg")
    }
  }
}

///|
test "fzip 解压：非 ZIP 输入返回 Err 不 panic" {
  let junk = Bytes::from_array(@fzip.str_to_u8("not a zip").exact_view())
  match @zipio.open_archive_from_bytes("junk.epub", junk, 1048576) {
    Ok(_) => panic()
    Err(e) => assert_true(@util.contains(e, "fzip"))
  }
}

///|
/// A7：解压总量超出预算时，过去是 `break` —— 归档只剩前半本却仍返回 Ok，
/// 用户的观感是「第一章能读、第二章凭空消失」，而书级告警为空。
/// 缺章属于内容丢失，只能整体失败。
test "A7 预算不足时整体失败，不交出缺章的半本书" {
  let ch1 = "<p>" + "a".repeat(60) + "</p>"
  let ch2 = "<p>" + "b".repeat(60) + "</p>"
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/ch1.xhtml", @fzip.str_to_u8(ch1)),
    ("OEBPS/ch2.xhtml", @fzip.str_to_u8(ch2)),
  ])
  // mimetype 20 + ch1 67 = 87 字节；ch2 再要 67 字节，预算 100 装不下。
  match @zipio.open_archive_from_bytes("half.epub", z, 100) {
    Ok(r) =>
      fail(
        "预算不足应整体失败，实际返回了 " +
        @container.entry_count(r.archive).to_string() +
        " 条（缺章被当成正常打开）",
      )
    Err(e) => {
      assert_true(
        @util.contains(e, "超出预算"),
        msg="应说明超预算：" + e,
      )
      assert_true(
        @util.contains(e, "budget_bytes"),
        msg="应指出可调参数：" + e,
      )
    }
  }
  // 预算够用时不受影响：同样三章全部可读。
  match @zipio.open_archive_from_bytes("half.epub", z, 1000) {
    Err(e) => fail("预算充足时应能打开：" + e)
    Ok(r) => {
      assert_eq(@container.entry_count(r.archive), 3)
      assert_eq(r.total_bytes, 20 + 67 + 67)
    }
  }
}

///|
/// A7 的第二道防线：`container` 构造期即便被截断，也必须显式说出
/// 「归档不完整」，不能让调用方以为拿到的是完整归档。
test "A7 构造期截断有显式标记" {
  let items = [
    ("a.txt", "aaaaaaaaaa"),
    ("b.txt", "bbbbbbbbbb"),
    ("c.txt", "cccccccccc"),
  ]
  let (a, w, cut) = @container.build_checked("t", items, 15)
  assert_eq(cut, true, msg="应报告截断")
  assert_eq(@container.entry_count(a), 1, msg="只收下第一条")
  let mut said = false
  for x in w {
    if @util.contains(x, "不完整") {
      said = true
    }
  }
  assert_true(said, msg="告警应说明归档不完整")
  let (a2, _, cut2) = @container.build_checked("t", items, 30)
  assert_eq(cut2, false, msg="预算刚好够时不算截断")
  assert_eq(@container.entry_count(a2), 3)
}
