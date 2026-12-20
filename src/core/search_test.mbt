///|
test "P2 搜索：跨章命中并定位到页与块" {
  let b = basic_book()
  let hits = @core.search_book(b, "MoonBit", 10)
  assert_true(hits.length() >= 1, msg="至少一个命中")
  let h = hits[0]
  assert_true(h.chapter_index == 0, msg="命中第一章")
  assert_true(h.page == 0, msg="落在第 0 页")
  assert_true(h.block_path.length() > 0, msg="带块路径")
  assert_true(
    h.start_offset >= 0 && h.end_offset > h.start_offset,
    msg="偏移合法",
  )
  assert_true(
    h.snippet.contains("MoonBit"),
    msg="片段包含关键词：" + h.snippet,
  )
  let hits2 = @core.search_book(b, "第二章", 10)
  assert_true(hits2.length() >= 1, msg="跨章搜索到第二章")
  assert_true(hits2[0].chapter_index == 1, msg="第二章索引")
  let json = @core.search_to_json(b, "MoonBit", 1)
  match @jsonio.parse(json) {
    Ok(@jsonio.JArr(xs)) => assert_true(xs.length() == 1, msg="limit=1 生效")
    _ => panic()
  }
  assert_true(
    @core.search_book(b, "", 10).length() == 0,
    msg="空查询返回空",
  )
}

///|
test "P2 批注：门面序列化与页码换算" {
  let b = basic_book()
  let cp = match @core.render_chapter(b, 0) {
    Ok(c) => c
    Err(_) => panic()
  }
  let block = cp.blocks[0]
  let store = @core.new_annotations("book-1")
  let id = @core.add_annotation(
    store,
    cp.chapter_path,
    block.id,
    0,
    1,
    "yellow",
    "笔记",
    "2026-01-01T00:00:00Z",
  )
  assert_true(id == 1, msg="批注 id")
  let items = @core.annotations(store)
  assert_true(items.length() == 1, msg="一条批注")
  let pg = @core.annotation_page(cp, items[0])
  assert_true(pg == 0, msg="批注落在第 0 页，实际 " + pg.to_string())
  let text = @core.annotations_to_json(store)
  match @core.annotations_from_json(text) {
    Err(e) => assert_true(false, msg="回读失败：" + e)
    Ok(s2) =>
      assert_true(@core.annotations(s2).length() == 1, msg="回读一条")
  }
  let (s3, hit) = @core.remove_annotation(store, id)
  assert_true(hit && @core.annotations(s3).length() == 0, msg="删除")
}

///|
test "P2 搜索：大小写与 Unicode NFC/NFD 归一化" {
  let spec = @epub.simple_spec()
  spec.chapters = [("ch1", "Café")]
  let a = @epub.build(spec)
  let b = match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
  let hits = @core.search_book(b, "cafe\u{301}", 10)
  assert_true(hits.length() >= 1, msg="NFD 查询应命中 NFC 文本")
  assert_true(
    hits[0].end_offset - hits[0].start_offset == 4,
    msg="命中偏移映射回原文 4 字符：实际 " +
      (hits[0].end_offset - hits[0].start_offset).to_string(),
  )
  assert_true(
    hits[0].snippet.contains("Café"),
    msg="片段保留原文：" + hits[0].snippet,
  )
  let upper = @core.search_book(b, "CAFÉ", 10)
  assert_true(upper.length() >= 1, msg="大小写折叠命中")
  let sensitive = @core.search_book_with(b, "café", 10, @core.SearchOptions::{
    case_sensitive: true,
    normalize: true,
  })
  assert_true(
    sensitive.length() == 0,
    msg="区分大小写时不命中小写查询",
  )
}

///|
/// Hangul 预组合（가）与分解 Jamo（가）互搜；映射偏移回到原文。
test "P2 搜索：Hangul 预组合与分解形式互搜" {
  let spec = @epub.simple_spec()
  spec.chapters = [("ch1", "가나다")]
  let a = @epub.build(spec)
  let b = match
    @core.open_book(a, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b) => b
    Err(_) => panic()
  }
  let decomp = "\u{1100}\u{1161}"
  let hits = @core.search_book(b, decomp, 10)
  assert_true(
    hits.length() >= 1,
    msg="分解 Jamo 查询应命中预组合文本",
  )
  assert_true(
    hits[0].end_offset - hits[0].start_offset == 1,
    msg="命中映射回原文 1 字符：实际 " +
      (hits[0].end_offset - hits[0].start_offset).to_string(),
  )
  let spec2 = @epub.simple_spec()
  spec2.chapters = [("ch1", "\u{1100}\u{1161}\u{1102}\u{1161}")]
  let a2 = @epub.build(spec2)
  let b2 = match
    @core.open_book(a2, @config.default_config(), empty_rules(), @render.Null) {
    Ok(b2) => b2
    Err(_) => panic()
  }
  let hits2 = @core.search_book(b2, "가", 10)
  assert_true(hits2.length() >= 1, msg="预组合查询应命中分解文本")
  assert_true(
    hits2[0].end_offset - hits2[0].start_offset == 2,
    msg="命中映射回原文 2 个 Jamo：实际 " +
      (hits2[0].end_offset - hits2[0].start_offset).to_string(),
  )
}
