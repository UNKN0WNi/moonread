///|
/// 严格 JSON 的**边界用例表**（U6）。
///
/// 同一批输入要同时喂给配置、规则、进度、书签四套读取入口。它们过去各自
/// 松散：配置对根值 `true` 和 `{"page":"bad"}` 静默套用默认值；Python 的
/// `json.load` 与内核 `JObj` 对重复键取的不是同一个成员；`4294967297` 在
/// `Int32` 里回绕成 1，于是「版本 1」这个词同时覆盖了合法与非法两种输入。
///
/// 现在的判定只有一条：**不认识的写法一律报错，错误信息要指明位置**。
/// `tools/validate_json.py` 的严格解析（拒绝重复键、拒绝非对象根、拒绝超出
/// 范围的整数）与本表一一对应，两边不得漂移。
#derive(Debug, Eq)
pub(all) struct Case {
  /// 待解析的文本。
  text : String
  /// 期望错误信息里出现的片段（定位用）。
  needle : String
  /// 用例说明，失败时打出来。
  what : String
}

///|
pub fn mk_case(text : String, needle : String, what : String) -> Case {
  Case::{ text, needle, what, }
}

///|
/// 根值不是对象：`obj_keys` 对非对象返回空数组，过去一个字段都不缺地通过。
pub fn root_cases() -> Array[Case] {
  let out : Array[Case] = []
  for text in ["true", "false", "null", "0", "\"config\"", "[]", "[[]]", "42"] {
    out.push(mk_case(text, "必须是对象", "根值 " + text))
  }
  out
}

///|
/// 分节写成非对象：过去整节退回默认值，用户以为配置生效了。
pub fn section_cases() -> Array[Case] {
  [
    mk_case("{\"page\":\"bad\"}", "$.page 必须是对象", "page 是字符串"),
    mk_case("{\"theme\":null}", "$.theme 必须是对象", "theme 是 null"),
    mk_case(
      "{\"typography\":[]}", "$.typography 必须是对象", "typography 是数组",
    ),
    mk_case(
      "{\"behavior\":1}", "$.behavior 必须是对象", "behavior 是数字",
    ),
    mk_case(
      "{\"storage\":true}", "$.storage 必须是对象", "storage 是布尔",
    ),
  ]
}

///|
/// 超出 `Int32` 的整数：唯一的正确做法是拒绝，而不是回绕。
pub fn overflow_cases() -> Array[Case] {
  [
    mk_case(
      "{\"version\":4294967297}", "超出 Int32 范围", "配置 version 回绕成 1",
    ),
    mk_case("2147483648", "超出 Int32 范围", "裸整数越界"),
    mk_case("4294967296", "超出 Int32 范围", "2^32 回绕成 0"),
    mk_case("-99999999999999999999", "整数", "超长负整数"),
  ]
}

///|
/// 重复键：工具取尾、运行时代码只看到首，两边结论必须一致。
pub fn duplicate_key_cases() -> Array[Case] {
  [
    mk_case("{\"version\":1,\"version\":1}", "重复", "顶层重复 version"),
    mk_case(
      "{\"page\":{\"width_mm\":120,\"width_mm\":150}}", "重复", "分节内重复 width_mm",
    ),
    mk_case("{\"a\":{\"b\":1,\"b\":2}}", "重复", "嵌套一层重复"),
  ]
}

///|
/// 合法写法必须照样通过（对照组：严格不等于全拒绝）。
pub fn valid_cases() -> Array[Case] {
  [
    mk_case("{}", "", "空配置对象"),
    mk_case("{\"page\":{}}", "", "空分节"),
    mk_case(
      "{\"_comment\":\"随手记\",\"version\":1}", "", "下划线开头是注释",
    ),
    mk_case("{\"version\":1}", "", "只有版本号"),
  ]
}

// ---------------- 断言 ----------------

///|
/// 一条合法进度记录的拼装器，用于「只错一处」的用例。
pub fn progress_text(extra : String) -> String {
  "{\"book_key\":\"k\",\"chapter\":0,\"page\":0,\"total_pages\":1,\"anchor\":\"\"" +
  extra +
  "}"
}

///|
/// 该入口对 `text` 的处理结果：`Some(错误信息)` 表示被拒绝，`None` 表示通过。
/// `which` 取 `config` / `rules` / `progress` / `bookmark`。
fn err_of(text : String, which : String) -> String? {
  if which == "config" {
    match @config.from_json_text(text) {
      Ok(_) => None
      Err(e) => Some(e)
    }
  } else if which == "rules" {
    match @rules.load_rules(text) {
      Ok(_) => None
      Err(e) => Some(e)
    }
  } else if which == "progress" {
    match @bookmark.load_progress(text) {
      Ok(_) => None
      Err(e) => Some(e)
    }
  } else {
    match @bookmark.from_json_text(text) {
      Ok(_) => None
      Err(e) => Some(e)
    }
  }
}

///|
fn check_reject(c : Case, which : String) -> Result[Unit, String] {
  match err_of(c.text, which) {
    None => Err(which + " · " + c.what + "：应被拒绝，实际通过了")
    Some(e) =>
      if e.contains(c.needle) {
        Ok(())
      } else {
        Err(
          which +
          " · " +
          c.what +
          "：错误信息应含 '" +
          c.needle +
          "'，实际：" +
          e,
        )
      }
  }
}

///|
fn check_accept(c : Case, which : String) -> Result[Unit, String] {
  match err_of(c.text, which) {
    None => Ok(())
    Some(e) =>
      Err(which + " · " + c.what + "：应通过，实际被拒绝：" + e)
  }
}

///|
/// 跑一批「应当被拒绝」的用例，返回全部失败说明（空数组即全通过）。
pub fn run_reject(cases : Array[Case], which : String) -> Array[String] {
  let bad : Array[String] = []
  for c in cases {
    match check_reject(c, which) {
      Ok(_) => ()
      Err(e) => bad.push(e)
    }
  }
  bad
}

///|
/// 跑一批「应当通过」的用例。
pub fn run_accept(cases : Array[Case], which : String) -> Array[String] {
  let bad : Array[String] = []
  for c in cases {
    match check_accept(c, which) {
      Ok(_) => ()
      Err(e) => bad.push(e)
    }
  }
  bad
}

///|
/// 把失败数组拼成一行可读的断言消息。
pub fn report(bad : Array[String]) -> String {
  let mut acc = ""
  for b in bad {
    acc = acc + "\n  - " + b
  }
  acc
}

// ---------------- 底层解析器的直接入口 ----------------
//
// 有些用例要绕过各业务入口，直接钉住 `jsonio` 自己的判定（整数边界、
// 嵌套深度）。这里包一层，测试文件就不必再依赖 `jsonio` 包。

///|
pub fn json_parse(text : String) -> Result[Unit, String] {
  match @jsonio.parse(text) {
    Ok(_) => Ok(())
    Err(e) => Err(e)
  }
}

///|
/// 解析单个 JSON 数字并按整数取出（`None` 表示不是整数）。
pub fn json_int(text : String) -> Result[Int32?, String] {
  match @jsonio.parse(text) {
    Ok(j) => Ok(@jsonio.as_int(j))
    Err(e) => Err(e)
  }
}
