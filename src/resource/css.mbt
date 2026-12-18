/// CSS 预处理：收集/改写 `@font-face` 与相对 `url()`，缺失资源降级为告警。
///
/// 产出直接交给 crater 的 `with_external_css`。内核不读取网络资源：
/// - `@import` 语句整体剥离并告警（内核不拉取外部样式表）；
/// - 远程 URL 默认拒绝并降级为 `url("")`；
/// - 归档内相对 URL 校验存在性：存在则**保持原样**（不改成宿主/crater 无法
///   相对定位的归档绝对路径），缺失则降级 `url("")` 并告警；
/// - `data:` 只放行栅格图片与字体，`image/svg+xml`/HTML/JS 一律拒绝；
/// - 无需改写时整段原样保留（保留引号与转义，不被拆坏）。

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
fn safe_css_data_url(url : String) -> Bool {
  let lower = @util.ascii_lower(url)
  if !@util.starts_with(lower, "data:") {
    return false
  }
  let rest = @util.slice_string(lower, 5, @util.to_chars(lower).length())
  let head = match @util.index_of(rest, ",") {
    Some(i) => @util.slice_string(rest, 0, i)
    None => rest
  }
  let mime = match @util.index_of(head, ";") {
    Some(i) => @util.slice_string(head, 0, i)
    None => head
  }
  let m = @util.trim(mime)
  m == "image/png" ||
  m == "image/jpeg" ||
  m == "image/gif" ||
  m == "image/webp" ||
  m == "image/x-icon" ||
  m == "image/bmp" ||
  m == "font/woff" ||
  m == "font/woff2" ||
  m == "font/ttf" ||
  m == "font/otf" ||
  m == "application/font-woff" ||
  m == "application/x-font-woff" ||
  m == "application/vnd.ms-opentype"
}

///|
/// 解析从 `cs[start]` 开始的 `url(...)` 记号，返回
/// `(close_index, decoded_value)`；`close_index` 是 `)` 的下标（找不到时为
/// 结尾前一位）。
fn parse_css_url(cs : Array[Char], start : Int32) -> (Int32, String) {
  let n = cs.length()
  let mut j = start + 4
  while j < n &&
        (cs[j] == ' ' || cs[j] == '\t' || cs[j] == '\n' || cs[j] == '\r') {
    j = j + 1
  }
  let mut quoted = false
  let mut quote = ' '
  if j < n && (cs[j] == '"' || cs[j] == '\'') {
    quoted = true
    quote = cs[j]
    j = j + 1
  }
  let val_start = j
  while j < n {
    if quoted {
      if cs[j] == '\\' && j + 1 < n {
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
  while close < n && cs[close] != ')' {
    close = close + 1
  }
  if close >= n {
    close = n - 1
  }
  let raw = @util.from_chars(@util.slice_chars(cs, val_start, val_end))
  (close, @util.trim(css_unescape_url(raw)))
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
  let cs = @util.to_chars(css)
  let n = cs.length()
  let out = StringBuilder()
  let mut i = 0
  while i < n {
    // 注释原样复制，不扫描其中的 url/@import
    if cs[i] == '/' && i + 1 < n && cs[i + 1] == '*' {
      out.write_char(cs[i])
      out.write_char(cs[i + 1])
      i = i + 2
      while i < n {
        out.write_char(cs[i])
        if cs[i] == '*' && i + 1 < n && cs[i + 1] == '/' {
          out.write_char(cs[i + 1])
          i = i + 2
          break
        }
        i = i + 1
      }
      continue
    }
    // @import 整条语句剥离（可能带 url(...) 或引号字符串，直到分号/块结束）
    if ci_match_at(cs, i, "@import") {
      warnings.push(
        "CSS 含 @import，已剥离（内核不拉取外部样式表）：" +
        base_path,
      )
      let mut j = i + 7
      let mut quote = ' '
      let mut quoted = false
      let mut paren = 0
      while j < n {
        let c = cs[j]
        if quoted {
          if c == '\\' && j + 1 < n {
            j = j + 2
            continue
          }
          if c == quote {
            quoted = false
          }
        } else if c == '"' || c == '\'' {
          quoted = true
          quote = c
        } else if c == '(' {
          paren = paren + 1
        } else if c == ')' {
          if paren > 0 {
            paren = paren - 1
          }
        } else if c == ';' && paren == 0 {
          j = j + 1
          break
        }
        j = j + 1
      }
      i = j
      continue
    }
    if ci_match_at(cs, i, "url(") {
      let url_start = i
      let (close, decoded) = parse_css_url(cs, url_start)
      let token = @util.from_chars(@util.slice_chars(cs, url_start, close + 1))
      let lower = @util.ascii_lower(decoded)
      let mut replacement = token
      if decoded.length() == 0 || @util.starts_with(lower, "#") {
        ()
      } else if @util.starts_with(lower, "data:") {
        if !safe_css_data_url(decoded) {
          warnings.push(
            "CSS data: URL 类型不受允许，已降级为空 url：" +
            decoded +
            "（" +
            base_path +
            "）",
          )
          replacement = "url(\"\")"
        }
      } else if @util.has_scheme(decoded) || @util.starts_with(lower, "//") {
        if !allow_remote {
          warnings.push(
            "CSS 远程资源已拒绝（策略 allow_remote=false）：" +
            decoded +
            "（" +
            base_path +
            "）",
          )
          replacement = "url(\"\")"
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
            replacement = "url(\"\")"
          }
          Ok(dec_path) => {
            let clean = @util.strip_fragment(dec_path)
            let base_dir = @util.path_dirname(base_path)
            let resolved = @util.path_normalize(base_dir, clean)
            if !exists(resolved) {
              warnings.push(
                "CSS 引用的资源不存在，已降级为空 url：" +
                resolved +
                "（" +
                base_path +
                "）",
              )
              replacement = "url(\"\")"
            }
            // 存在时保持原始相对/绝对写法，宿主可相对 CSS 文件路径解析
          }
        }
      }
      out.write_string(replacement)
      i = close + 1
      continue
    }
    out.write_char(cs[i])
    i = i + 1
  }
  (out.to_string(), warnings)
}
