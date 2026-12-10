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
