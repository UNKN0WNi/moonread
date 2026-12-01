///|
/// R10：章序号越界且末章为 0 页时，不能伪造 total_pages=1。
test "R10 越界恢复跳过空章，不伪造页数" {
  let p = @paginator.Progress::{
    book_key: "book",
    locator: @paginator.locator_at(9, 0, 1, ""),
    ratio_permille: 900,
    total_chapters: 3,
    updated: "2026-12-01T00:00:00Z",
  }
  match
    @paginator.restore_anchored(
      p,
      3,
      fn(i : Int32) -> Int32 { if i == 2 { 0 } else { 7 } },
      fn(_i : Int32, _a : String, _o : Int32) -> Int32 { -1 },
    ) {
    @paginator.Clamped(loc, _) => {
      assert_true(loc.chapter == 1, msg="应夹取到最近可读章")
      assert_true(
        loc.total_pages == 7,
        msg="真实页数：" + loc.total_pages.to_string(),
      )
    }
    @paginator.Rejected(_) => assert_true(false, msg="不应拒绝恢复")
    @paginator.Exact(_) =>
      assert_true(false, msg="越界章应给出夹取结果")
  }
}
