///|
test "P2 配置：多栏 / 孤行寡行 / 书写模式解析并进入策略" {
  let text = "{\"page\":{\"columns\":2,\"column_gap_mm\":6,\"orphan_min\":3,\"widow_min\":4,\"writing_mode\":\"vertical-rl\"}}"
  let cfg = match @config.from_json_text(text) {
    Ok(c) => c
    Err(e) => {
      assert_true(false, msg="配置应合法：" + e)
      panic()
    }
  }
  assert_true(cfg.page.columns == 2, msg="columns=2")
  assert_true(cfg.page.orphan_min == 3, msg="orphan_min=3")
  assert_true(cfg.page.widow_min == 4, msg="widow_min=4")
  assert_true(cfg.page.writing_mode == "vertical-rl", msg="writing_mode")
  let p = @config.to_page_policy(cfg)
  assert_true(p.columns == 2, msg="策略 columns")
  assert_true(p.orphan_min == 3 && p.widow_min == 4, msg="策略孤行/寡行")
  assert_true(
    @paginate.column_width(p) < @paginate.content_width(p),
    msg="多栏单栏宽度小于总宽",
  )
}

///|
test "P2 配置：多栏间距过大或无效应报错" {
  let bad = "{\"page\":{\"width_mm\":120,\"margin_inner_mm\":12,\"margin_outer_mm\":12,\"columns\":4,\"column_gap_mm\":40}}"
  assert_true(
    @config.from_json_text(bad) is Err(_),
    msg="栏间距过大拒绝",
  )
  assert_true(
    @config.from_json_text("{\"page\":{\"columns\":5}}") is Err(_),
    msg="columns>4 拒绝",
  )
  assert_true(
    @config.from_json_text("{\"page\":{\"orphan_min\":0}}") is Err(_),
    msg="orphan_min<1 拒绝",
  )
  assert_true(
    @config.from_json_text("{\"page\":{\"writing_mode\":\"sideways\"}}")
    is Err(_),
    msg="未知 writing_mode 拒绝",
  )
}
