/// CJK 排版规则（禁则 / 挤压 / 竖排 / ruby）。
///
/// 本包只做纯文本与度量规则，不依赖 DOM 或分页层；render 层在把文本折行时
/// 调用这里，因此可以独立单测，也能被宿主在别的排版后端复用。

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
/// 标点挤压系数：连续两个全角标点时后一个压到半角（0.5），
/// 行首开括号/行尾闭括号也允许半角占位。
///
/// 返回的系数乘在字符的基础 advance 上；非标点恒为 1.0。
pub fn squeeze_factor(c : Char, prev : Char?, next : Char?) -> Double {
  if !is_fullwidth_punct(c) {
    return 1.0
  }
  if prev is Some(p) && is_fullwidth_punct(p) {
    return 0.5
  }
  if next is Some(n) && is_fullwidth_punct(n) {
    return 0.5
  }
  // 单独的句末标点（，。、；：！？）在半角排版中可收窄
  if c == '，' ||
    c == '。' ||
    c == '、' ||
    c == '；' ||
    c == '：' ||
    c == '！' ||
    c == '？' {
    return 0.75
  }
  1.0
}

///|
/// 按给定字符 advance 函数折行，返回每一行的文本（已应用禁则与标点挤压）。
///
/// `advance_of(c)` 返回该字符的基础宽度；宽度单位与 `max_width` 一致。
/// 连续空白按原样保留（调用方负责先折叠空白）；显式 `\n` 强制换行。
pub fn break_lines(
  text : String,
  max_width : Double,
  advance_of : (Char) -> Double,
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
  let line : Array[Char] = []
  let mut line_width = 0.0
  let mut i = 0
  while i < n {
    let c = cs[i]
    if c == '\n' {
      out.push(@util.from_chars(line))
      line.clear()
      line_width = 0.0
      i = i + 1
      continue
    }
    let prev = if line.length() > 0 {
      Some(line[line.length() - 1])
    } else {
      None
    }
    let next = if i + 1 < n && cs[i + 1] != '\n' {
      Some(cs[i + 1])
    } else {
      None
    }
    let factor = squeeze_factor(c, prev, next)
    let adv = advance_of(c) * factor
    if line.length() > 0 && line_width + adv > max_width + 0.000000001 {
      // 禁则处理：若下一字符不能作行首，尝试把当前行末字符带到下一行；
      // 若当前字符本身不能作行首，允许悬挂到本行（不产生空行）。
      if is_line_start_forbidden(c) {
        // 悬挂标点：直接加入当前行，避免标点孤立到行首
      } else {
        let carry : Array[Char] = []
        while line.length() > 1 &&
              !can_break_between(line[line.length() - 1], c) {
          match line.pop() {
            Some(x) => carry.push(x)
            None => ()
          }
        }
        // 行尾禁则：行尾是开括号时，把开括号也带到下一行
        while line.length() > 1 &&
              is_line_end_forbidden(line[line.length() - 1]) {
          match line.pop() {
            Some(x) => carry.push(x)
            None => ()
          }
        }
        out.push(@util.from_chars(line))
        line.clear()
        line_width = 0.0
        // carry 逆序放回（原顺序）
        let mut k = carry.length() - 1
        while k >= 0 {
          let ch = carry[k]
          line.push(ch)
          let p = if line.length() > 1 {
            Some(line[line.length() - 2])
          } else {
            None
          }
          line_width = line_width +
            advance_of(ch) * squeeze_factor(ch, p, Some(c))
          k = k - 1
        }
        // 重新加入当前字符
        line.push(c)
        line_width = line_width + adv
        i = i + 1
        continue
      }
    }
    line.push(c)
    line_width = line_width + adv
    i = i + 1
  }
  out.push(@util.from_chars(line))
  out
}

///|
/// 竖排（vertical-rl）行盒：沿列高方向折行，返回列数。
/// 与 `break_lines` 使用同一套禁则与挤压；区别只是容量来自列高。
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
