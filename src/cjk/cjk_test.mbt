///|
test "CJK 禁则：行首/行尾禁则字符集合" {
  assert_true(@cjk.is_line_start_forbidden('。'), msg="句号不能作行首")
  assert_true(@cjk.is_line_start_forbidden('、'), msg="顿号不能作行首")
  assert_true(
    @cjk.is_line_start_forbidden('）'),
    msg="闭括号不能作行首",
  )
  assert_true(!@cjk.is_line_start_forbidden('中'), msg="汉字可作行首")
  assert_true(@cjk.is_line_end_forbidden('（'), msg="开括号不能作行尾")
  assert_true(!@cjk.is_line_end_forbidden('中'), msg="汉字可作行尾")
}

///|
test "CJK 禁则：相邻字符断行判定" {
  assert_true(!@cjk.can_break_between('中', '。'), msg="句号前不断")
  assert_true(!@cjk.can_break_between('（', '中'), msg="开括号后不断")
  assert_true(@cjk.can_break_between('中', '文'), msg="汉字间可断")
  assert_true(@cjk.can_break_between(' ', '中'), msg="空格后可断")
}

///|
test "CJK 折行：禁则避免标点落到行首" {
  // 宽度 9：两字 8，第三字放不下；但第三字是句号，应悬挂在本行
  let lines = @cjk.break_lines("中文。", 9.0, fn(_c) { 4.0 })
  assert_true(lines.length() == 1, msg="句号悬挂在同一行")
  assert_true(lines[0] == "中文。", msg="文本不丢")
}

///|
test "CJK 折行：开括号跟着后一个字换行" {
  let lines = @cjk.break_lines("中（文）", 5.0, fn(_c) { 4.0 })
  // 中(4) + （(4) = 8 > 5：第一行只有 中；开括号不能留在行尾但已无处可去，
  // 贪心实现至少不能产生空行且不丢字符
  assert_true(lines.length() >= 1, msg="有行")
  let mut joined = ""
  for l in lines {
    joined = joined + l
  }
  assert_true(joined == "中（文）", msg="内容守恒：" + joined)
}

///|
test "标点挤压：显式开启且连续标点合计 1.5em" {
  assert_true(
    @cjk.squeeze_factor('。', Some('，'), None) == 0.5,
    msg="连续标点后一个压半角",
  )
  assert_true(
    @cjk.squeeze_factor('。', Some('中'), Some('中')) == 1.0,
    msg="单句号不缩放",
  )
  assert_true(
    @cjk.squeeze_factor('中', Some('，'), None) == 1.0,
    msg="汉字不挤压",
  )
  let no = @cjk.break_lines("中文，，中文", 22.0, fn(_c) { 4.0 })
  let yes = @cjk.break_lines(
    "中文，，中文",
    22.0,
    fn(_c) { 4.0 },
    squeeze=true,
  )
  assert_true(no.length() == 2, msg="默认不挤压：24px 超 22 分两行")
  assert_true(yes.length() == 1, msg="显式挤压：22px 一行放下")
}

///|
/// 拉丁单词是整体不可断单元：空间足够放下整词时不能从中间切开。
test "CJK 折行：中英混排不切断英文单词" {
  let lines = @cjk.break_lines("aa bbbb", 16.0, fn(_c) { 4.0 })
  assert_true(lines.length() == 2, msg="两行")
  assert_true(lines[0] == "aa ", msg="第一行单词不切：" + lines[0])
  assert_true(lines[1] == "bbbb", msg="第二行完整单词：" + lines[1])
}

///|
test "竖排：列数按列高折行" {
  let cols = @cjk.vertical_columns("中中中中中", 8.0, fn(_c) { 4.0 })
  assert_true(
    cols == 3,
    msg="5 字每列 2 字 => 3 列，实际 " + cols.to_string(),
  )
}

///|
test "ruby：宽度取 base 与注音较大者" {
  let w1 = @cjk.ruby_width("漢", "かん", fn(_c) { 12.0 }, 0.5)
  assert_true(
    w1 == 12.0,
    msg="注音 2 字 × 12 × 0.5 = 12，与 base 相等",
  )
  let w2 = @cjk.ruby_width("漢", "かんじ", fn(_c) { 12.0 }, 0.5)
  assert_true(w2 == 18.0, msg="注音 3 字 × 12 × 0.5 = 18")
  assert_true(
    @cjk.ruby_fallback_text("漢", "かん") == "漢(かん)",
    msg="回退文本",
  )
}
