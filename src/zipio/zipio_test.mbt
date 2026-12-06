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
      // OCF-03：entry_count 是归档条目总数，文本 + 二进制都计入；二进制
      // 不混进 items，单独由 binary_names 记录。
      assert_eq(@container.entry_count(r.archive), 2)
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

///|
fn ints_to_fixed(xs : Array[Int32]) -> FixedArray[Byte] {
  let out = FixedArray::make(xs.length(), b'\x00')
  let mut i = 0
  while i < xs.length() {
    out[i] = xs[i].to_byte()
    i = i + 1
  }
  out
}

///|
/// N1：UTF-16 的 OPF 解码成文本供内核读，但 `read_bytes` 必须给回原字节。
test "N1 文本条目保留原始字节，预算也按原字节计" {
  let payload : Array[Int32] = [0xff, 0xfe]
  for ch in @util.to_chars("<package/>") {
    let cp = @util.char_to_int(ch)
    payload.push(cp & 0xff)
    payload.push(cp >> 8)
  }
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/book.opf", ints_to_fixed(payload)),
  ])
  match @zipio.open_archive_from_bytes("utf16.epub", z, 1048576) {
    Err(e) => assert_true(false, msg=e)
    Ok(r) => {
      match @container.read_bytes(r.archive, "OEBPS/book.opf") {
        Err(e) => assert_true(false, msg=e)
        Ok(b) => {
          assert_true(b.length() == payload.length(), msg="字节数不变")
          assert_true(b[0] == 0xff && b[1] == 0xfe, msg="BOM 仍是原字节")
        }
      }
      match @container.read(r.archive, "OEBPS/book.opf") {
        Ok(t) =>
          assert_true(@util.contains(t, "package"), msg="文本通道仍可读")
        Err(e) => assert_true(false, msg=e)
      }
      assert_eq(r.total_bytes, 20 + payload.length())
    }
  }
}

///|
/// A3：后缀与开头 1 KiB 都不参与文本判定。
test "A3 长版权注释、前导空行与非文本后缀仍进文本通道" {
  let long_comment = "/*" + "x".repeat(1100) + "*/\nbody { color: red; }"
  let leading = "\n".repeat(1025) + "<p>ok</p>"
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/a.css", @fzip.str_to_u8(long_comment)),
    ("OEBPS/b.xhtml", @fzip.str_to_u8(leading)),
    ("OEBPS/c.jpg", @fzip.str_to_u8("<p>xhtml 叫 jpg</p>")),
  ])
  match @zipio.open_archive_from_bytes("a3.epub", z, 1048576) {
    Err(e) => assert_true(false, msg=e)
    Ok(r) => {
      assert_eq(r.text_names.length(), 4)
      match @container.read(r.archive, "OEBPS/a.css") {
        Ok(t) => assert_true(@util.contains(t, "color: red"), msg="CSS 没丢")
        Err(e) => assert_true(false, msg=e)
      }
      match @container.read(r.archive, "OEBPS/c.jpg") {
        Ok(t) =>
          assert_true(
            @util.contains(t, "xhtml"),
            msg="后缀不再决定角色",
          )
        Err(e) => assert_true(false, msg=e)
      }
    }
  }
}

///|
/// A8：mimetype 内容必须精确，尾部换行不能被 trim 放过。
test "A8 mimetype 尾部多一个换行被报告" {
  let z = make_zip([("mimetype", @fzip.str_to_u8("application/epub+zip\n"))])
  match @zipio.open_archive_from_bytes("a8.epub", z, 1048576) {
    Err(e) => assert_true(false, msg=e)
    Ok(r) => {
      let mut hit = false
      for w in r.warnings {
        if @util.contains(w, "精确") {
          hit = true
        }
      }
      assert_true(hit, msg="尾部换行应告警")
    }
  }
}

///|
/// E12：预算参数在任何解压分配之前核验，非法预算立即拒绝。
test "E12 非正预算在解压前拒绝" {
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OEBPS/ch1.xhtml", @fzip.str_to_u8("<p>ok</p>")),
  ])
  match @zipio.open_archive_from_bytes("bad-budget.epub", z, 0) {
    Err(e) => assert_true(@util.contains(e, "预算必须为正"), msg=e)
    Ok(_) => assert_true(false, msg="非正预算不应打开")
  }
}

///|
fn append_ascii(out : Array[Int32], text : String) -> Unit {
  for ch in @util.to_chars(text) {
    out.push(@util.char_to_int(ch))
  }
}

///|
/// OCF-02：XML 声明写明 Shift_JIS / GBK 的多字节文本必须进入文本通道。
test "OCF-02 声明 Shift_JIS 与 GBK 的旧书条目可解码" {
  let sjis : Array[Int32] = []
  append_ascii(sjis, "<?xml version=\"1.0\" encoding=\"Shift_JIS\"?><title>")
  sjis.push(0x93)
  sjis.push(0xfa)
  sjis.push(0x96)
  sjis.push(0x7b)
  sjis.push(0x8c)
  sjis.push(0xea)
  append_ascii(sjis, "</title>")
  let gbk : Array[Int32] = []
  append_ascii(gbk, "<?xml version=\"1.0\" encoding=\"GBK\"?><title>")
  gbk.push(0xd6)
  gbk.push(0xd0)
  gbk.push(0xce)
  gbk.push(0xc4)
  gbk.push(0xb2)
  gbk.push(0xe2)
  gbk.push(0xca)
  gbk.push(0xd4)
  append_ascii(gbk, "</title>")
  let z = make_zip([
    ("mimetype", @fzip.str_to_u8("application/epub+zip")),
    ("OPS/sjis.opf", ints_to_fixed(sjis)),
    ("OPS/gbk.xml", ints_to_fixed(gbk)),
    ("OPS/cover.png", FixedArray::make(4, b'\xff')),
  ])
  match @zipio.open_archive_from_bytes("legacy.epub", z, 1048576) {
    Err(e) => assert_true(false, msg=e)
    Ok(r) => {
      match @container.read(r.archive, "OPS/sjis.opf") {
        Err(e) => assert_true(false, msg="Shift_JIS 条目应可读：" + e)
        Ok(t) => assert_true(@util.contains(t, "日本語"), msg="SJIS：" + t)
      }
      match @container.read(r.archive, "OPS/gbk.xml") {
        Err(e) => assert_true(false, msg="GBK 条目应可读：" + e)
        Ok(t) =>
          assert_true(@util.contains(t, "中文测试"), msg="GBK：" + t)
      }
      // 二进制仍按字节降级，不因新增码表被误当文本。
      assert_eq(r.binary_names.length(), 1)
    }
  }
}
