///|
/// U6：四套读取入口对同一批边界输入给出一致结论。
///
/// 每个 `test` 覆盖族一类输入，用例表在 `cases.mbt` 里，断言只在这里。
/// 失败时把「哪个入口、哪条用例、实际错误信息」一起打出来。

///|
fn expect_no_failure(bad : Array[String], what : String) -> Unit raise {
  if bad.length() > 0 {
    fail(
      what +
      " 有 " +
      bad.length().to_string() +
      " 处不符合预期：" +
      @boundary.report(bad),
    )
  }
}

///|
test "U6 根值不是对象时四个入口一致报错" {
  let cases = @boundary.root_cases()
  expect_no_failure(@boundary.run_reject(cases, "config"), "配置根值")
  expect_no_failure(@boundary.run_reject(cases, "rules"), "规则根值")
  expect_no_failure(@boundary.run_reject(cases, "progress"), "进度根值")
  expect_no_failure(@boundary.run_reject(cases, "bookmark"), "书签根值")
}

///|
test "U6 分节写成字符串或 null 时不静默套默认值" {
  expect_no_failure(
    @boundary.run_reject(@boundary.section_cases(), "config"),
    "配置分节",
  )
}

///|
test "U6 重复键在四个入口都报错" {
  let cases = @boundary.duplicate_key_cases()
  expect_no_failure(@boundary.run_reject(cases, "config"), "配置重复键")
  expect_no_failure(@boundary.run_reject(cases, "rules"), "规则重复键")
  expect_no_failure(@boundary.run_reject(cases, "progress"), "进度重复键")
  expect_no_failure(@boundary.run_reject(cases, "bookmark"), "书签重复键")
}

///|
test "U6 超出 Int32 的整数不回绕" {
  expect_no_failure(
    @boundary.run_reject(@boundary.overflow_cases(), "config"),
    "配置整数越界",
  )
  // 进度与书签里的整数走同一条解析路径，取一个真实字段验证。
  match
    @bookmark.load_progress(
      "{\"book_key\":\"k\",\"chapter\":4294967297,\"page\":0,\"total_pages\":1,\"anchor\":\"\"}",
    ) {
    Ok(_) => fail("进度 chapter 越界应被拒绝")
    Err(e) =>
      if !e.contains("超出 Int32 范围") {
        fail("错误信息应说明整数越界，实际：" + e)
      }
  }
  match
    @bookmark.from_json_text(
      "{\"book_key\":\"k\",\"version\":1,\"next_id\":4294967297,\"items\":[]}",
    ) {
    Ok(_) => fail("书签 next_id 越界应被拒绝")
    Err(e) =>
      if !e.contains("超出 Int32 范围") {
        fail("错误信息应说明整数越界，实际：" + e)
      }
  }
}

///|
fn check_int(text : String, want : Int32) -> Unit raise {
  match @boundary.json_int(text) {
    Ok(Some(v)) =>
      if v != want {
        fail(
          "'" +
          text +
          "' 应解析为 " +
          want.to_string() +
          "，实际 " +
          v.to_string(),
        )
      }
    Ok(None) => fail("'" + text + "' 应能按整数取出")
    Err(e) => fail("'" + text + "' 应可解析：" + e)
  }
}

///|
test "U6 整数边界值本身仍然可用" {
  check_int("2147483647", 2147483647)
  check_int("-2147483647", -2147483647)
  check_int("0", 0)
  check_int("-0", 0)
  // JSON 文法本身就不允许前导零：这是语法错误，不等到范围校验。
  match @boundary.json_parse("000000000000007") {
    Ok(_) => fail("前导零应按 JSON 文法被拒绝")
    Err(e) =>
      if !e.contains("前导零") {
        fail("错误信息应说明前导零，实际：" + e)
      }
  }
}

///|
test "U6 合法写法照旧通过（严格不等于全拒绝）" {
  expect_no_failure(
    @boundary.run_accept(@boundary.valid_cases(), "config"),
    "配置合法写法",
  )
}

///|
test "U6 字段类型不符时报路径" {
  match @config.from_json_text("{\"version\":\"1\"}") {
    Ok(_) => fail("version 写成字符串应被拒绝")
    Err(e) =>
      if !e.contains("$.version 必须是整数") {
        fail("错误信息应带路径，实际：" + e)
      }
  }
  match @config.from_json_text("{\"page\":{\"width_mm\":\"wide\"}}") {
    Ok(_) => fail("宽度写成字符串应被拒绝")
    Err(e) =>
      if !e.contains("$.page.width_mm 必须是数值") {
        fail("错误信息应带路径，实际：" + e)
      }
  }
  match @config.from_json_text("{\"typography\":{\"justify\":\"yes\"}}") {
    Ok(_) => fail("布尔字段写成字符串应被拒绝")
    Err(e) =>
      if !e.contains("$.typography.justify 必须是布尔") {
        fail("错误信息应带路径，实际：" + e)
      }
  }
  match @config.from_json_text("{\"theme\":{\"background\":\"red-ish\"}}") {
    Ok(_) => fail("颜色写成单词应被拒绝")
    Err(e) =>
      if !e.contains("#rgb") {
        fail("错误信息应说明颜色格式，实际：" + e)
      }
  }
}

///|
test "U6 未知字段报错，下划线开头视为注释" {
  match @config.from_json_text("{\"pgae\":{}}") {
    Ok(_) => fail("字段拼错应被拒绝")
    Err(e) =>
      if !e.contains("未知字段") || !e.contains("pgae") {
        fail("错误信息应指出未知字段，实际：" + e)
      }
  }
  match @config.from_json_text("{\"page\":{\"width\":120}}") {
    Ok(_) => fail("分节字段拼错应被拒绝")
    Err(e) =>
      if !e.contains("$.page") || !e.contains("width") {
        fail("错误信息应带路径与字段名，实际：" + e)
      }
  }
  match @config.from_json_text("{\"_comment\":\"随手记\",\"version\":1}") {
    Ok(_) => ()
    Err(e) => fail("下划线开头的键是注释，应被忽略：" + e)
  }
}

///|
test "U6 进度与书签缺必填字段时报路径" {
  match @bookmark.load_progress("{}") {
    Ok(_) => fail("进度缺 book_key 应被拒绝")
    Err(e) =>
      if !e.contains("book_key") {
        fail("错误信息应指出缺 book_key，实际：" + e)
      }
  }
  match @bookmark.from_json_text("{\"book_key\":\"k\"}") {
    Ok(_) => fail("书签缺 items 应被拒绝")
    Err(e) =>
      if !e.contains("items") {
        fail("错误信息应指出缺 items，实际：" + e)
      }
  }
  match @bookmark.from_json_text("{\"book_key\":\"k\",\"items\":{}}") {
    Ok(_) => fail("书签 items 不是数组应被拒绝")
    Err(e) =>
      if !e.contains("必须是数组") {
        fail("错误信息应说明类型，实际：" + e)
      }
  }
}

///|
test "U6 规则 ID 重复与空字符串被拒绝" {
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[" +
      "{\"id\":\"dup\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}}," +
      "{\"id\":\"dup\",\"match\":{\"selector\":\"div\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(set) =>
      fail(
        "重复 id 应被拒绝，实际加载了 " +
        set.rules.length().to_string() +
        " 条",
      )
    Err(e) =>
      if !e.contains("重复") || !e.contains("dup") {
        fail("错误信息应指出重复的 id，实际：" + e)
      }
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"   \",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(_) => fail("空白 id 应被拒绝")
    Err(_) => ()
  }
}

///|
test "U6 嵌套深度上限仍生效" {
  let mut text = ""
  let mut i = 0
  while i < 200 {
    text = text + "["
    i = i + 1
  }
  match @boundary.json_parse(text) {
    Ok(_) => fail("200 层嵌套应被拒绝")
    Err(e) =>
      if !e.contains("128") {
        fail("错误信息应说明嵌套过深，实际：" + e)
      }
  }
}

///|
/// U6：配置 schema 的 font_family / data_dir 都有 minLength:1。
test "U6 配置空串字段被拒绝" {
  match @config.from_json_text("{\"typography\":{\"font_family\":\"\"}}") {
    Err(_) => ()
    Ok(_) => panic()
  }
  match @config.from_json_text("{\"storage\":{\"data_dir\":\"\"}}") {
    Err(_) => ()
    Ok(_) => panic()
  }
}
