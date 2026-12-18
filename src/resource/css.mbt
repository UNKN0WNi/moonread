/// CSS 预处理：收集/改写 `@font-face` 与相对 `url()`，缺失资源降级为告警。
///
/// 产出直接交给 crater 的 `with_external_css`。内核不读取网络资源：
/// 远程 URL 默认拒绝并告警；归档内不存在的相对 URL 被清空为 `url("")` 并
/// 记录告警，避免排版层因单个缺字体/缺图整章失败。

///|
fn ci_match_at(cs : Array[Char], i : Int32, lit : String) -> Bool {
  let ls = @util.to_chars(lit)
  if i < 0 || i + ls.length() > cs.length() {
    return false
  }
  let mut k = 0
  while k < ls.length() {
    if @util.ascii_lower_char(cs[i + k]) != @util.ascii_lower_char(ls[k]) {
      return false
    }
    k = k + 1
  }
  true
}

///|
fn find_ci_from(cs : Array[Char], from : Int32, lit : String) -> Int32? {
  let mut i = from
  while i + @util.to_chars(lit).length() <= cs.length() {
    if ci_match_at(cs, i, lit) {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn count_font_faces(css : String) -> Int32 {
  let cs = @util.to_chars(css)
  let mut n = 0
  let mut from = 0
  while true {
    match find_ci_from(cs, from, "@font-face") {
      Some(i) => {
        n = n + 1
        from = i + 10
      }
      None => break
    }
  }
  n
}

///|
/// CSS 字符串转义还原（`\"` / `\\` / 换行续行）。
fn css_unescape_url(raw : String) -> String {
  let cs = @util.to_chars(raw)
  let out = StringBuilder()
  let mut i = 0
  while i < cs.length() {
    if cs[i] == '\\' && i + 1 < cs.length() {
      out.write_char(cs[i + 1])
      i = i + 2
    } else {
      out.write_char(cs[i])
      i = i + 1
    }
  }
  out.to_string()
}

///|
/// 处理一段书内 CSS。`base_path` 是 CSS 在归档内的路径（用于解析相对引用），
/// `exists` 判断归档路径是否存在，`allow_remote` 控制远程 URL 策略。
/// 返回（改写后的 CSS, 告警列表）。
pub fn process_css(
  css : String,
  base_path : String,
  exists : (String) -> Bool,
  allow_remote : Bool,
) -> (String, Array[String]) {
  let warnings : Array[String] = []
  if count_font_faces(css) > 0 {
    // 只记录数量；字体文件本身仍由宿主按需加载
    let mut k = 0
    for c in @util.to_chars(css) {
      if c == '@' {
        k = k + 1
      }
    }
    let _ = k
  }
  let cs = @util.to_chars(css)
  let out = StringBuilder()
  let mut i = 0
  let mut last = 0
  while i < cs.length() {
    // 跳过 CSS 注释中的 url( / @font-face
    if cs[i] == '/' && i + 1 < cs.length() && cs[i + 1] == '*' {
      let start = i
      i = i + 2
      while i + 1 < cs.length() && !(cs[i] == '*' && cs[i + 1] == '/') {
        i = i + 1
      }
      i = i + 2
      last = start
      continue
    }
    if ci_match_at(cs, i, "@import") {
      warnings.push(
        "CSS 含 @import（内核不动态拉取外部样式）：" + base_path,
      )
      i = i + 7
      continue
    }
    if ci_match_at(cs, i, "url(") {
      let url_start = i
      let mut j = i + 4
      while j < cs.length() &&
            (cs[j] == ' ' || cs[j] == '\t' || cs[j] == '\n' || cs[j] == '\r') {
        j = j + 1
      }
      let mut quoted = false
      let mut quote = ' '
      if j < cs.length() && (cs[j] == '"' || cs[j] == '\'') {
        quoted = true
        quote = cs[j]
        j = j + 1
      }
      let val_start = j
      while j < cs.length() {
        if quoted {
          if cs[j] == '\\' && j + 1 < cs.length() {
            j = j + 2
            continue
          }
          if cs[j] == quote {
            break
          }
        } else if cs[j] == ')' {
          break
        }
        j = j + 1
      }
      let val_end = j
      let mut close = j
      while close < cs.length() && cs[close] != ')' {
        close = close + 1
      }
      // 写回 url( 之前的原样内容
      let mut k = last
      while k < url_start {
        out.write_char(cs[k])
        k = k + 1
      }
      let raw = @util.from_chars(@util.slice_chars(cs, val_start, val_end))
      let decoded = @util.trim(css_unescape_url(raw))
      let lower = @util.ascii_lower(decoded)
      if decoded.length() == 0 ||
        @util.starts_with(lower, "data:") ||
        @util.starts_with(lower, "#") {
        out.write_string("url(")
        let mut m = val_start
        while m < val_end {
          out.write_char(cs[m])
          m = m + 1
        }
        out.write_string(")")
      } else if @util.has_scheme(decoded) || @util.starts_with(lower, "//") {
        if allow_remote {
          out.write_string("url(")
          let mut m = val_start
          while m < val_end {
            out.write_char(cs[m])
            m = m + 1
          }
          out.write_string(")")
        } else {
          warnings.push(
            "CSS 远程资源已拒绝（策略 allow_remote=false）：" +
            decoded +
            "（" +
            base_path +
            "）",
          )
          out.write_string("url(\"\")")
        }
      } else {
        match @util.percent_decode(decoded) {
          Err(reason) => {
            warnings.push(
              "CSS url 百分号解码失败已降级：" +
              decoded +
              "（" +
              reason +
              "）",
            )
            out.write_string("url(\"\")")
          }
          Ok(dec_path) => {
            let clean = @util.strip_fragment(dec_path)
            let base_dir = @util.path_dirname(base_path)
            let resolved = @util.path_normalize(base_dir, clean)
            if exists(resolved) {
              out.write_string("url(\"")
              out.write_string(resolved)
              out.write_string("\")")
            } else {
              warnings.push(
                "CSS 引用的资源不存在，已降级为空 url：" +
                resolved +
                "（" +
                base_path +
                "）",
              )
              out.write_string("url(\"\")")
            }
          }
        }
      }
      i = close + 1
      last = i
      continue
    }
    i = i + 1
  }
  // 剩余原样内容
  let mut k = last
  while k < cs.length() {
    out.write_char(cs[k])
    k = k + 1
  }
  let rewritten = out.to_string()
  (rewritten, warnings)
}
