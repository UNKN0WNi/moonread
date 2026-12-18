/// CJK 排版规则（禁则 / 标点挤压 / 竖排 / ruby）。
///
/// 本包只做纯文本与度量规则，不依赖 DOM 或分页层；render 层在把文本折行时
/// 调用这里，因此可以独立单测，也能被宿主在别的排版后端复用。
///
/// 契约：禁则（行首/行尾禁则与拉丁词边界）默认生效；标点挤压**默认关闭**，
/// 只有显式 `squeeze=true`（宿主可复现的配置项）才按常规 1.5em 规则压缩。

///|
/// 行首禁则字符：不能出现在一行的开头（标点、闭括号、小假名、长音符等）。
let line_start_forbidden : String = "、。，．・：；？！）］｝〕〉》」』】〙〗〟’”｠»℅…‥—～ー々〻ゝゞヽヾぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ"

///|
/// 行尾禁则字符：不能出现在一行的末尾（开括号、开引号等）。
let line_end_forbidden : String = "（［｛〔〈《「『【〘〖〝‘“｟«"

///|
/// 全角标点（参与挤压）。包括中英文常见的句读与括号引号。
let fullwidth_punct : String = "、。，．・：；？！）］｝〕〉》」』】〙〗’”、。，．：；？！（［｛〔〈《「『【〘〖‘“"

///|
fn contains_char(set : String, c : Char) -> Bool {
  for x in @util.to_chars(set) {
    if x == c {
      return true
    }
  }
  false
}

///|
/// 该字符是否禁止出现在行首。
pub fn is_line_start_forbidden(c : Char) -> Bool {
  contains_char(line_start_forbidden, c)
}

///|
/// 该字符是否禁止出现在行尾。
pub fn is_line_end_forbidden(c : Char) -> Bool {
  contains_char(line_end_forbidden, c)
}

///|
/// 两个相邻字符之间是否允许断行（禁则处理）。
///
/// 行首禁则字符前不可断（标点跟着前一个字），行尾禁则字符后不可断（开括号
/// 跟着后一个字）。空格后可以断。
pub fn can_break_between(prev : Char, next : Char) -> Bool {
  if is_line_start_forbidden(next) {
    return false
  }
  if is_line_end_forbidden(prev) {
    return false
  }
  true
}

///|
/// 该字符是否为全角标点。
pub fn is_fullwidth_punct(c : Char) -> Bool {
  contains_char(fullwidth_punct, c)
}

///|
/// 标点挤压系数：只有连续全角标点的**后一个**压到半角（0.5），
/// 一组连续标点合计约 1.5em（第一个 1em + 后续 0.5em）；单独标点保持 1.0，
/// 不做 0.75 的系统性缩放。标点挤压默认关闭，由宿主显式开启。
pub fn squeeze_factor(c : Char, prev : Char?, _next : Char?) -> Double {
  if !is_fullwidth_punct(c) {
    return 1.0
  }
  if prev is Some(p) && is_fullwidth_punct(p) {
    return 0.5
  }
  1.0
}

///|
/// 拉丁字母/数字连续段：作为不可断单元，避免中英混排时把英文单词从中间切断。
fn is_word_char(c : Char) -> Bool {
  (c >= 'A' && c <= 'Z') ||
  (c >= 'a' && c <= 'z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '-' ||
  c == '\'' ||
  c == '’' ||
  (@util.char_to_int(c) >= 0x80 && @util.char_to_int(c) <= 0x036f)
}

///|
fn is_space_char(c : Char) -> Bool {
  c == ' ' || c == '\t'
}

///|
fn is_newline(c : Char) -> Bool {
  c == '\n'
}

///|
fn width_at(cs : Array[Char], widths : Array[Double], i : Int32) -> Double {
  if i < 0 || i >= cs.length() {
    0.0
  } else {
    widths[i]
  }
}

///|
fn push_range(
  line : Array[Char],
  cs : Array[Char],
  a : Int32,
  b : Int32,
) -> Unit {
  let mut i = a
  while i < b {
    line.push(cs[i])
    i = i + 1
  }
}

///|
fn break_segment(
  cs : Array[Char],
  widths : Array[Double],
  seg_a : Int32,
  seg_b : Int32,
  max_width : Double,
) -> Array[String] {
  let out : Array[String] = []
  if seg_a >= seg_b {
    out.push("")
    return out
  }
  // 切成不可断单元：拉丁词整体一段，CJK/标点/空白各自一段。
  let units : Array[(Int32, Int32, Double)] = []
  let mut i = seg_a
  while i < seg_b {
    let start = i
    if is_word_char(cs[i]) {
      let mut w = widths[i]
      i = i + 1
      while i < seg_b && is_word_char(cs[i]) {
        w = w + widths[i]
        i = i + 1
      }
      units.push((start, i, w))
    } else {
      let w = widths[i]
      i = i + 1
      units.push((start, i, w))
    }
  }
  let line : Array[Char] = []
  let mut line_width = 0.0
  let mut ui = 0
  while ui < units.length() {
    let u = units[ui]
    let u_width = u.2
    let first_char = cs[u.0]
    let last_unit_char = cs[u.1 - 1]
    // 行尾空白允许悬挂，避免出现以空格开头的空行。
    let hanging_space = line.length() > 0 && is_space_char(first_char)
    if line.length() > 0 &&
      line_width + u_width > max_width + 0.000000001 &&
      !hanging_space {
      let prev_char = line[line.length() - 1]
      if is_line_start_forbidden(first_char) &&
        !(line.length() == 1 && line_width > max_width) {
        // 行首禁则：标点悬挂在本行，不把它孤立到下一行行首
        push_range(line, cs, u.0, u.1)
        line_width = line_width + u_width
        ui = ui + 1
        continue
      }
      // 断行：若上一行行尾是开括号（行尾禁则），把它带到下一行
      let carry : Array[Char] = []
      if is_line_end_forbidden(prev_char) && line.length() > 1 {
        match line.pop() {
          Some(ch) => {
            carry.push(ch)
            line_width = line_width - width_at(cs, widths, u.0 - 1)
            if line_width < 0.0 {
              line_width = 0.0
            }
          }
          None => ()
        }
      }
      out.push(@util.from_chars(line))
      line.clear()
      line_width = 0.0
      for ch in carry {
        line.push(ch)
        // carry 是紧邻当前单元的前一个字符，宽度按原字符估算
        line_width = line_width + advance_of_char_width(cs, widths, ch)
      }
      if line.length() > 0 || line_width > 0.0 {
        // 只用于保持行缓冲的 char 顺序
      }
    }
    // 空行遇到超长单元：按字符切分兜底（例如超长拉丁词/无空格中文串边界）
    if line.length() == 0 && u_width > max_width + 0.000000001 {
      let mut k = u.0
      while k < u.1 {
        let cw = widths[k]
        if line.length() > 0 && line_width + cw > max_width + 0.000000001 {
          out.push(@util.from_chars(line))
          line.clear()
          line_width = 0.0
        }
        line.push(cs[k])
        line_width = line_width + cw
        k = k + 1
      }
      ui = ui + 1
      continue
    }
    push_range(line, cs, u.0, u.1)
    line_width = line_width + u_width
    ui = ui + 1
    // 空白单元在行宽已满时作为悬挂，下一单元会自然触发断行
    let _ = last_unit_char
  }
  out.push(@util.from_chars(line))
  out
}

///|
/// carry 字符的宽度估算：从当前 widths 表里找相同字符最近的宽度（简单可靠）。
fn advance_of_char_width(
  cs : Array[Char],
  widths : Array[Double],
  ch : Char,
) -> Double {
  let mut i = 0
  while i < cs.length() {
    if cs[i] == ch {
      return widths[i]
    }
    i = i + 1
  }
  0.0
}

///|
/// 按给定字符 advance 函数折行，返回每一行的文本（已应用禁则与词边界）。
///
/// `advance_of(c)` 返回该字符的基础宽度；宽度单位与 `max_width` 一致。
/// 连续空白按原样保留（调用方负责先折叠空白）；显式 `\n` 强制换行。
/// `squeeze=true` 时才启用标点挤压（常规 1.5em 连续标点规则）。
pub fn break_lines(
  text : String,
  max_width : Double,
  advance_of : (Char) -> Double,
  squeeze~ : Bool = false,
) -> Array[String] {
  let out : Array[String] = []
  if max_width <= 0.0 {
    out.push(text)
    return out
  }
  let cs = @util.to_chars(text)
  let n = cs.length()
  if n == 0 {
    out.push("")
    return out
  }
  let widths : Array[Double] = Array::make(n, 0.0)
  let mut i = 0
  while i < n {
    let c = cs[i]
    if is_newline(c) {
      widths[i] = 0.0
    } else if squeeze {
      let prev = if i > 0 && !is_newline(cs[i - 1]) {
        Some(cs[i - 1])
      } else {
        None
      }
      let next = if i + 1 < n && !is_newline(cs[i + 1]) {
        Some(cs[i + 1])
      } else {
        None
      }
      widths[i] = advance_of(c) * squeeze_factor(c, prev, next)
    } else {
      widths[i] = advance_of(c)
    }
    i = i + 1
  }
  let mut seg_start = 0
  let mut j = 0
  while j <= n {
    if j == n || is_newline(cs[j]) {
      let lines = break_segment(cs, widths, seg_start, j, max_width)
      for l in lines {
        out.push(l)
      }
      seg_start = j + 1
    }
    j = j + 1
  }
  out
}

///|
/// 竖排（vertical-rl）行盒：沿列高方向折行，返回列数。
/// 与 `break_lines` 使用同一套禁则与词边界；区别只是容量来自列高。
pub fn vertical_columns(
  text : String,
  column_height : Double,
  advance_of : (Char) -> Double,
) -> Int32 {
  break_lines(text, column_height, advance_of).length()
}

///|
/// ruby 测度：base 与注音并排时取二者较宽者（注音按 `ruby_scale` 缩放）。
pub fn ruby_width(
  base : String,
  annotation : String,
  advance_of : (Char) -> Double,
  ruby_scale : Double,
) -> Double {
  let mut bw = 0.0
  for c in @util.to_chars(base) {
    bw = bw + advance_of(c)
  }
  let mut rw = 0.0
  for c in @util.to_chars(annotation) {
    rw = rw + advance_of(c) * ruby_scale
  }
  if bw > rw {
    bw
  } else {
    rw
  }
}

///|
/// ruby 的可见文本投影：base + "(" + annotation + ")" 仅用于纯文本回退/导出；
/// 排版时不应把注音与正文拼成同一行（应走 `ruby_width`）。
pub fn ruby_fallback_text(base : String, annotation : String) -> String {
  if annotation.length() == 0 {
    base
  } else if base.length() == 0 {
    annotation
  } else {
    base + "(" + annotation + ")"
  }
}
