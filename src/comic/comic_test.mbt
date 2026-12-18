///|
/// 漫画模块回归：报告指出 `spreads` 的 RTL 顺序与自己的规则相反，
/// 且此前零调用、零测试。这里锁定「自然阅读序」语义。

///|
fn comic_book(n : Int32) -> @comic.ComicBook {
  let pages : Array[@comic.ComicPage] = []
  let mut i = 0
  while i < n {
    pages.push(@comic.ComicPage::{
      path: "p" + i.to_string() + ".jpg",
      index: i,
      width_hint: 1.0,
      height_hint: 1.0,
    })
    i = i + 1
  }
  @comic.ComicBook::{ key: "rtl.epub", pages, skipped: [], warnings: [], }
}

///|
test "RTL 双页配对保持自然阅读序（右页在前）" {
  let b = comic_book(4)
  let policy = @comic.SpreadPolicy::{
    mode: Double,
    rtl: true,
    wide_ratio_threshold: 1.4,
    cover_alone: false,
  }
  let s = @comic.spreads(b, policy)
  assert_eq(s.length(), 2)
  assert_eq(s[0].pages.length(), 2)
  assert_true(s[0].pages[0] == 0 && s[0].pages[1] == 1, msg="右页在前")
  assert_true(
    s[1].pages[0] == 2 && s[1].pages[1] == 3,
    msg="后续配对同样不倒序",
  )
}

///|
/// P2 漫画：PNG / JPEG / WebP 头解析得到真实宽高。
test "P2 图像头：PNG/JPEG/WebP 尺寸解析" {
  let png : Array[Int32] = [
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49,
    0x48, 0x44, 0x52, 0x00, 0x00, 0x02, 0x80, 0x00, 0x00, 0x01, 0xe0,
  ]
  assert_true(
    @comic.image_dimensions(png) == Some((640.0, 480.0)),
    msg="PNG 640x480",
  )
  let jpg : Array[Int32] = [
    0xff, 0xd8, 0xff, 0xc0, 0x00, 0x11, 0x08, 0x01, 0xe0, 0x02, 0x80, 0x03, 0x01,
    0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01, 0xff, 0xd9,
  ]
  assert_true(
    @comic.image_dimensions(jpg) == Some((640.0, 480.0)),
    msg="JPEG SOF0 640x480",
  )
  let vp8x : Array[Int32] = [
    0x52, 0x49, 0x46, 0x46, 0x12, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56,
    0x50, 0x38, 0x58, 0x0a, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7f, 0x02,
    0x00, 0xdf, 0x01, 0x00,
  ]
  assert_true(
    @comic.image_dimensions(vp8x) == Some((640.0, 480.0)),
    msg="WebP VP8X 640x480",
  )
  let vp8l : Array[Int32] = [
    0x52, 0x49, 0x46, 0x46, 0x12, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56,
    0x50, 0x38, 0x4c, 0x0a, 0x00, 0x00, 0x00, 0x2f, 0x7f, 0xc2, 0x77, 0x00,
  ]
  assert_true(
    @comic.image_dimensions(vp8l) == Some((640.0, 480.0)),
    msg="WebP VP8L 640x480",
  )
  assert_true(
    @comic.image_dimensions([0, 1, 2]) is None,
    msg="截断输入返回 None",
  )
}

///|
/// P2 漫画：open 从归档字节回填 width_hint/height_hint，宽图被识别为跨页。
test "P2 漫画：open 解析页图尺寸并驱动跨页策略" {
  let png_wide : Array[Int32] = [
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49,
    0x48, 0x44, 0x52, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x02, 0xd0,
  ]
  let png_tall : Array[Int32] = [
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49,
    0x48, 0x44, 0x52, 0x00, 0x00, 0x02, 0x80, 0x00, 0x00, 0x04, 0x00,
  ]
  let a = @container.archive_with_binaries("book.cbz", [], [
    ("001.png", png_wide),
    ("002.png", png_tall),
  ])
  let b = @comic.open(a)
  assert_true(b.pages.length() == 2, msg="两页")
  assert_true(
    @comic.page_at(b, 0) is Some({ width_hint, height_hint, .. }) &&
    width_hint == 1024.0 &&
    height_hint == 720.0,
    msg="第一页尺寸回填",
  )
  let policy = @comic.SpreadPolicy::{
    mode: Double,
    rtl: true,
    wide_ratio_threshold: 1.4,
    cover_alone: false,
  }
  let s = @comic.spreads(b, policy)
  assert_true(s.length() == 2, msg="宽图独占一个展示单元")
  assert_true(s[0].is_single_full, msg="跨页图标记")
}
