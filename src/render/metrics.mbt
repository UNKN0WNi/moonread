/// 字形度量抽象与真实 advance 折行。
///
/// `Backend::Null` 传统上只用 `avg_char_width_ratio` 估算字宽；这一步把它
/// 抽象成可按字符注入的 advance 表（宿主可从字体 `hmtx` 或浏览器
/// `measureText` 注入），并保留按显示宽度的确定性回退，保证四端一致。

///|
/// 字形度量表：`advances` 的键是单字符字符串（也接受由宿主生成的多字符
/// 序列，查找时按最长前缀处理不必要，当前按单字符）。
#derive(Debug, Eq)
pub(all) struct GlyphMetrics {
  /// 未知 ASCII/半角字符的 advance（CSS px）。
  default_advance : Double
  /// 未知全角/CJK 字符的 advance（CSS px）。
  cjk_advance : Double
  /// 注入的逐字符 advance（HashMap，O(1) 查找）；优先于 fallback。
  advances : Map[String, Double]
}

///|
/// 由传统 `font_size_px * ratio` 构造默认度量：ASCII 记为 `unit`，
/// CJK 记为 `2 * unit`，与 `display_width` 的近似口径一致。
pub fn default_glyph_metrics(
  font_size_px : Double,
  avg_char_width_ratio : Double,
) -> GlyphMetrics {
  let unit = font_size_px * avg_char_width_ratio
  GlyphMetrics::{
    default_advance: unit,
    cjk_advance: unit * 2.0,
    advances: Map([]),
  }
}

///|
/// 在默认度量上注入逐字符 advance（例如来自 hmtx 的 `A`/`中` 宽度）。
pub fn glyph_metrics_with(
  base : GlyphMetrics,
  advances : Array[(String, Double)],
) -> GlyphMetrics {
  let table : Map[String, Double] = Map([])
  for kv in advances {
    table.set(kv.0, kv.1)
  }
  GlyphMetrics::{
    default_advance: base.default_advance,
    cjk_advance: base.cjk_advance,
    advances: table,
  }
}

///|
/// 单字符 advance：查注入表 → 否则按 `display_width` 选 default/cjk fallback。
pub fn advance_of_char(m : GlyphMetrics, c : Char) -> Double {
  let key = @util.char_to_string(c)
  match m.advances.get(key) {
    Some(v) => return if v > 0.0 { v } else { m.default_advance }
    None => ()
  }
  // 多字符键也支持：只查长度为 1 的键已在上面覆盖；这里按 East Asian
  // 宽度回退，保证未注入字符仍有确定结果。
  if display_width(c) >= 2 {
    m.cjk_advance
  } else {
    m.default_advance
  }
}

///|
/// 文本最长行 advance（`\n` 只换行、不计宽度，与 `lines_with_metrics` 一致）。
pub fn advance_of_text(m : GlyphMetrics, text : String) -> Double {
  let mut w = 0.0
  let mut max_w = 0.0
  for c in @util.to_chars(text) {
    if c == '\n' {
      if w > max_w {
        max_w = w
      }
      w = 0.0
    } else {
      w = w + advance_of_char(m, c)
    }
  }
  if w > max_w {
    w
  } else {
    max_w
  }
}

///|
/// 度量选项（P1/P2）：真实字形度量、CJK 禁则/标点挤压、竖排与 ruby。
#derive(Debug, Eq)
pub(all) struct RenderOptions {
  /// `horizontal-tb`（默认）/ `vertical-rl`
  writing_mode : String
  /// 竖排时的列高（CSS px）；0 表示未提供。
  viewport_height : Double
  /// 是否启用 CJK 禁则处理。
  kinsoku : Bool
  /// 是否启用标点挤压（与禁则共用 `cjk.break_lines`）。
  punctuation_squeeze : Bool
  /// 注音缩放比例（相对正文字号）。
  ruby_scale : Double
  /// `Some` 时用注入的真实 advance 代替 `avg_char_width_ratio`。
  metrics : GlyphMetrics?
  /// 外部 CSS（传给 Crater 适配器）。
  css : Array[String]
}

///|
/// 默认选项：与历史 `measure` 完全一致的近似模型（横向、无禁则）。
pub fn default_render_options() -> RenderOptions {
  RenderOptions::{
    writing_mode: "horizontal-tb",
    viewport_height: 0.0,
    kinsoku: false,
    punctuation_squeeze: false,
    ruby_scale: 0.5,
    metrics: None,
    css: [],
  }
}

///|
/// 按真实 advance 贪心折行，返回行数（至少 1 行）。
pub fn lines_with_metrics(
  text : String,
  viewport_width : Double,
  m : GlyphMetrics,
) -> Int32 {
  if viewport_width <= 0.0 {
    return 1
  }
  let cs = @util.to_chars(text)
  if cs.length() == 0 {
    return 1
  }
  let mut lines = 1
  let mut used = 0.0
  for c in cs {
    if c == '\n' {
      lines = lines + 1
      used = 0.0
    } else {
      let adv = advance_of_char(m, c)
      if used > 0.0 && used + adv > viewport_width + 0.000000001 {
        lines = lines + 1
        used = 0.0
      }
      used = used + adv
    }
  }
  lines
}

///|
/// 在 `lines_with_metrics` 的基础上附加一段额外宽度（ruby 注音加宽）：
/// 额外宽度加在首行，用于给出保守且确定的行数估计。
pub fn lines_with_metrics_extra(
  text : String,
  viewport_width : Double,
  m : GlyphMetrics,
  extra : Double,
) -> Int32 {
  if viewport_width <= 0.0 {
    return 1
  }
  let cs = @util.to_chars(text)
  if cs.length() == 0 {
    return 1
  }
  let mut lines = 1
  let mut used = if extra > 0.0 { extra } else { 0.0 }
  let mut first = true
  for c in cs {
    if c == '\n' {
      lines = lines + 1
      used = 0.0
      first = false
    } else {
      let adv = advance_of_char(m, c)
      if used > 0.0 && used + adv > viewport_width + 0.000000001 {
        lines = lines + 1
        used = 0.0
      }
      used = used + adv
      first = false
    }
  }
  let _ = first
  lines
}
