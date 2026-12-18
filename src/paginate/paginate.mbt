/// 分页策略层。
///
/// ## 两层分工
///
/// | 层 | 负责 | 归属 |
/// |---|---|---|
/// | 分片层（**怎么断**） | 在分片上下文里把盒树切成片段、处理断点、避免重叠、列平衡 | crater（作为外部布局后端） |
/// | 分页策略层（**按什么断**） | 页高、页边距、页眉页脚、章节起始、孤儿寡行、跨页标题 | **本文件** |
///
/// 本文件**不依赖 crater**：它作用在「块序列 + 块高度」这个抽象输入上，
/// 正是 render 与 paginate 的分工边界。`src/render` 的 `RenderBackend` 负责把 DOM/布局树
/// 变成这里的块序列；等 crater 的 `fragmentation.mbt` 暴露成公共 API 后，
/// 替换的只是 `render` 那一侧，本文件的算法与不变式不受影响（该风险的缓解）。
///
/// ## 为什么用「行数」而不是「高度」驱动拆分
///
/// 可拆块的高度定义为 `lines * line_height`（构造时强制），因此拆分全程是
/// 整数运算。这样：
/// - 不变式 1「不丢内容」是**精确相等**，不依赖浮点容差；
/// - 验收项「页边界误差 ≤ 1px」有可证明的基线；
/// - native / js / wasm-gc 三端结果逐位一致（的结论得以保持）。
///
/// ## 与 CSS 规范的关系
///
/// `PagePolicy` 对应 CSS Paged Media 与 CSS Multi-column Level 1 
/// 「Fragmentation Contexts」——两者是同一套算法。EPUB 分页的本质就是
/// 「把内容放进一个高度受限的 column，溢出即断页」。
///
/// 注意：对 `orphan_min` / `widow_min` 的注释写的是「章节末/章节首」，
/// 本实现按 **CSS 原始定义**处理——块被拆开时，`orphan_min` 是留在前一页的
/// 最少行数，`widow_min` 是推到后一页的最少行数，都作用于**被拆的那个块**，
/// 不作用于章节边界；章节边界由 `break_after_chapter_start` 单独控制。
/// 详见 docs/PAGINATION.md 的「术语澄清」。

///|
/// 分页策略（原样字段，名称、类型与顺序保持一致）。
#derive(Debug, Eq)
pub(all) struct PagePolicy {
  page_width : Double
  page_height : Double
  margin_top : Double
  margin_bottom : Double
  margin_inner : Double
  margin_outer : Double
  column_gap : Double
  /// 支持 `{page}` / `{total}` / `{chapter}` 模板变量。
  header_template : String
  footer_template : String
  /// 块被拆时前一页至少保留的行数（CSS `orphans`）。
  orphan_min : Int32
  /// 块被拆时后一页至少保留的行数（CSS `widows`）。
  widow_min : Int32
  /// 章节是否总从新页开始。
  break_after_chapter_start : Bool
  /// 漫画/日文书：页序与内外边距左右翻转。
  honor_rtl : Bool
  /// 多栏数量；1 为单栏，>1 时每页依次排若干栏，栏间距为 `column_gap`。
  columns : Int32
}

///|
pub fn mm_to_px(mm : Double) -> Double {
  mm * 96.0 / 25.4
}

///|
/// `config.json` 的 `page` 段换算而来的默认策略（毫米 → CSS px，96dpi）。
pub fn default_policy() -> PagePolicy {
  PagePolicy::{
    page_width: mm_to_px(120.0),
    page_height: mm_to_px(180.0),
    margin_top: mm_to_px(15.0),
    margin_bottom: mm_to_px(18.0),
    margin_inner: mm_to_px(12.0),
    margin_outer: mm_to_px(12.0),
    column_gap: 0.0,
    header_template: "",
    footer_template: "{page} / {total}",
    orphan_min: 2,
    widow_min: 2,
    break_after_chapter_start: true,
    honor_rtl: false,
    columns: 1,
  }
}

///|
/// 内容区高度 = 页高 - 上下边距。非正返回 0，由 `paginate` 报错而非死循环。
pub fn content_height(p : PagePolicy) -> Double {
  let h = p.page_height - p.margin_top - p.margin_bottom
  if h <= 0.0 {
    0.0
  } else {
    h
  }
}

///|
pub fn content_indent(p : PagePolicy) -> Double {
  if p.honor_rtl {
    p.margin_outer
  } else {
    p.margin_inner
  }
}

///|
pub fn content_ending(p : PagePolicy) -> Double {
  if p.honor_rtl {
    p.margin_inner
  } else {
    p.margin_outer
  }
}

///|
pub fn content_width(p : PagePolicy) -> Double {
  if p.page_width <= 0.0 {
    0.0
  } else {
    let w = p.page_width - content_indent(p) - content_ending(p)
    if w <= 0.0 {
      0.0
    } else {
      w
    }
  }
}

///|
/// 单栏宽度（CSS px）：总内容宽度扣除 `columns - 1` 条栏间距后平分。
/// `columns <= 1` 时等于 `content_width`。
pub fn column_width(p : PagePolicy) -> Double {
  let w = content_width(p)
  let cols = if p.columns > 1 { p.columns } else { 1 }
  if cols <= 1 {
    return w
  }
  let gap = if p.column_gap > 0.0 { p.column_gap } else { 0.0 }
  let inner = w - gap * (cols - 1).to_double()
  if inner <= 0.0 {
    0.0
  } else {
    inner / cols.to_double()
  }
}

// ---------------- 分片输入 ----------------

///|
#derive(Debug, Eq)
pub(all) enum BlockKind {
  BKText
  BKHeading
  BKImage
  BKFigure
  BKList
  BKTable
  BKOther
}

///| 分页输入：一个已经算好高度的块。`height` / `lines` / `line_height` 的

///|
/// 关系由构造函数保证，调用方不要手工构造不一致的块（`check_consistent` 可验证）。
#derive(Debug, Eq)
pub(all) struct Block {
  /// 稳定标识，用于把分片结果映射回 DOM 节点。
  id : String
  /// 块承载的可见文本（表格等原子块也用它承载单元格文字），
  /// 供「不丢内容」内容层不变式核验。
  text : String
  kind : BlockKind
  /// 列表语义：`ol`/`li` 产出的块带上有序标记、层级与序号。
  list_ordered : Bool
  list_depth : Int32
  list_index : Int32
  height : Double
  /// 行高。不可拆块为 0.0。
  line_height : Double
  /// 行数。不可拆块为 0。
  lines : Int32
  splittable : Bool
  break_before : Bool
  break_after : Bool
  /// 章节起始块（spine 每章的第一块），受 `break_after_chapter_start` 约束。
  chapter_start : Bool
  /// 与下一个块必须同页（keep-with-next，标题常用）。
  keep_with_next : Bool
}

///|
/// 文本块：高度 = lines * line_height。
pub fn text_block(id : String, lines : Int32, line_height : Double) -> Block {
  let lh = if lines > 0 { line_height } else { 0.0 }
  Block::{
    id,
    text: "",
    kind: BKText,
    list_ordered: false,
    list_depth: 0,
    list_index: 0,
    height: lh * lines.to_double(),
    line_height: lh,
    lines: if lines > 0 {
      lines
    } else {
      0
    },
    splittable: true,
    break_before: false,
    break_after: false,
    chapter_start: false,
    keep_with_next: false,
  }
}

///|
/// 给块附上可见文本，供内容层不变式核验。
pub fn with_text(b : Block, text : String) -> Block {
  Block::{
    id: b.id,
    text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height: b.height,
    line_height: b.line_height,
    lines: b.lines,
    splittable: b.splittable,
    break_before: b.break_before,
    break_after: b.break_after,
    chapter_start: b.chapter_start,
    keep_with_next: b.keep_with_next,
  }
}

///|
/// 列表项块：携带 ol/ul 区分、层级与 1-based 序号。
pub fn list_block(
  id : String,
  text : String,
  lines : Int32,
  line_height : Double,
  ordered : Bool,
  depth : Int32,
  index : Int32,
) -> Block {
  let base = text_block(id, lines, line_height)
  Block::{
    id: base.id,
    text,
    kind: BKList,
    list_ordered: ordered,
    list_depth: depth,
    list_index: index,
    height: base.height,
    line_height: base.line_height,
    lines: base.lines,
    splittable: base.splittable,
    break_before: base.break_before,
    break_after: base.break_after,
    chapter_start: base.chapter_start,
    keep_with_next: base.keep_with_next,
  }
}

///|
/// 标题块：不可拆，且要求与下一块同页、总从新页开始。
pub fn heading_block(id : String, height : Double) -> Block {
  Block::{
    id,
    text: "",
    kind: BKHeading,
    list_ordered: false,
    list_depth: 0,
    list_index: 0,
    height,
    line_height: 0.0,
    lines: 0,
    splittable: false,
    break_before: true,
    break_after: false,
    chapter_start: false,
    keep_with_next: true,
  }
}

///|
pub fn atomic_block(id : String, kind : BlockKind, height : Double) -> Block {
  Block::{
    id,
    text: "",
    kind,
    list_ordered: false,
    list_depth: 0,
    list_index: 0,
    height,
    line_height: 0.0,
    lines: 0,
    splittable: false,
    break_before: false,
    break_after: false,
    chapter_start: false,
    keep_with_next: false,
  }
}

///|
pub fn image_block(id : String, height : Double) -> Block {
  atomic_block(id, BKImage, height)
}

///|
/// 章节起始标记。
pub fn with_chapter_start(b : Block) -> Block {
  Block::{
    id: b.id,
    text: b.text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height: b.height,
    line_height: b.line_height,
    lines: b.lines,
    splittable: b.splittable,
    break_before: b.break_before,
    break_after: b.break_after,
    chapter_start: true,
    keep_with_next: b.keep_with_next,
  }
}

///|
pub fn with_break_before(b : Block) -> Block {
  Block::{
    id: b.id,
    text: b.text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height: b.height,
    line_height: b.line_height,
    lines: b.lines,
    splittable: b.splittable,
    break_before: true,
    break_after: b.break_after,
    chapter_start: b.chapter_start,
    keep_with_next: b.keep_with_next,
  }
}

///|
pub fn with_break_after(b : Block) -> Block {
  Block::{
    id: b.id,
    text: b.text,
    kind: b.kind,
    list_ordered: b.list_ordered,
    list_depth: b.list_depth,
    list_index: b.list_index,
    height: b.height,
    line_height: b.line_height,
    lines: b.lines,
    splittable: b.splittable,
    break_before: b.break_before,
    break_after: true,
    chapter_start: b.chapter_start,
    keep_with_next: b.keep_with_next,
  }
}

///|
/// 块自身的一致性检查（渲染后端给出的高度与行数不符时用于诊断）。
pub fn check_consistent(b : Block) -> String {
  if b.height < 0.0 {
    return "块 '" + b.id + "' 高度为负"
  }
  if b.splittable {
    if b.lines <= 0 {
      return "可拆块 '" + b.id + "' 行数为 0"
    }
    if b.line_height <= 0.0 {
      return "可拆块 '" + b.id + "' 行高非正"
    }
    if !approx_eq(b.height, b.line_height * b.lines.to_double()) {
      return "可拆块 '" + b.id + "' 高度与 lines*line_height 不符"
    }
  } else if b.lines != 0 || b.line_height != 0.0 {
    return "不可拆块 '" + b.id + "' 不应带行高/行数"
  }
  ""
}

///|
/// 分片结果里的一段：某个块放在某页上的一部分。
#derive(Debug, Eq)
pub(all) struct PlacedFragment {
  block_id : String
  kind : BlockKind
  /// 该段在本页内容区内的纵坐标（从 0 起）。
  y : Double
  /// 该段的高度。
  height : Double
  /// 该块是否还有后续片段在别的页上。
  continues : Bool
  /// 该段是否是前一块的延续。
  is_continuation : Bool
  /// 全局单调序号（不变式 3 的可检查形式）。
  seq : Int32
  /// 片段所在栏（页内 0 起）；单栏恒为 0。
  column : Int32
}

///|
/// 一页。
#derive(Debug, Eq)
pub(all) struct Page {
  /// 0 起。
  index : Int32
  fragments : Array[PlacedFragment]
  /// 本页内容总高度，用于校验不变式 1 与 2。
  used : Double
}

///|
/// 分页结果。
#derive(Debug, Eq)
pub(all) struct Paginated {
  pages : Array[Page]
  /// 策略/输入校验失败的原因。非空时 pages 为空。
  error : String
}

///|
pub fn page_count(r : Paginated) -> Int32 {
  r.pages.length()
}

// ---------------- 核心算法 ----------------

///| 把块序列切成若干页。**无隐藏状态**，因此天然满足不变式 4（幂等）。

///|

///| 不变式：

///| 1. 不丢内容：`sum(片段高度) == sum(输入块高度)`（精确相等）

///| 2. 不越界：每页 `used <= content_height`，**例外**：单个不可拆块或

///|    单行高度本身就超过整页时独占一页并允许溢出——因为「不丢内容」

///|    的优先级高于「不越界」（大图/超长行宁可裁切显示，也不能凭空消失）

///| 3. 单调：片段 `seq` 严格递增

///|
/// 4. 幂等：同策略同内容两次调用结果相同
pub fn paginate(blocks : Array[Block], policy : PagePolicy) -> Paginated {
  let limit = content_height(policy)
  if limit <= 0.0 {
    return Paginated::{
      pages: [],
      error: "内容区高度非正（页高 - 上边距 - 下边距 <= 0）",
    }
  }
  let cols = if policy.columns > 1 { policy.columns } else { 1 }
  if policy.columns > 1 && column_width(policy) <= 0.0 {
    return Paginated::{
      pages: [],
      error: "多栏排布下单栏宽度非正（检查 page.columns / column_gap / 边距）",
    }
  }
  let mut i = 0
  while i < blocks.length() {
    let bad = check_consistent(blocks[i])
    if bad.length() > 0 {
      return Paginated::{ pages: [], error: bad, }
    }
    i = i + 1
  }
  let flow = PageFlow::new(cols)
  let mut frag : Array[PlacedFragment] = []
  let mut used = 0.0
  let mut seq = 0
  // R13：记录上一块是否声明了 keep_with_next。若为真，本块属于同一条
  // keep-with-next 链，必须留在上一块所在页——此时本块自身的 break_before
  // 不能覆盖链的"跟随"约束（连续标题的 break_before 会把链拆开）。
  let mut prev_keep_next = false

  let mut k = 0
  while k < blocks.length() {
    let b = blocks[k]
    if b.height <= 0.0 {
      k = k + 1
      continue
    }
    let in_keep_chain = prev_keep_next
    // 1) 强制断页：break-before / 章节起始。
    // 但处于 keep-with-next 链内部时，break_before 让位于"跟随上一块"。
    let force_break = (b.break_before && !in_keep_chain) ||
      (b.chapter_start && policy.break_after_chapter_start && !in_keep_chain)
    if force_break && frag.length() > 0 {
      flow.finish_column(frag, used, true)
      frag = []
      used = 0.0
    }
    // 2) keep-with-next：若本块 + 下一块的最小可放单位放不下，先断页
    if b.keep_with_next && k + 1 < blocks.length() {
      // R13：连续标题要作为**一条** keep-with-next 链一起判断。
      // 只看下一块时，第二个标题会在第一个标题之后再次断页，
      // 把本来能同页的 h1+h2+正文拆成两页。
      let need = keep_chain_height(blocks, k, policy.orphan_min)
      if limit - used + 0.000000001 < need && frag.length() > 0 {
        flow.finish_column(frag, used, false)
        frag = []
        used = 0.0
      }
    }
    prev_keep_next = b.keep_with_next
    if !b.splittable {
      // 3) 不可拆块
      if limit - used + 0.000000001 < b.height && frag.length() > 0 {
        flow.finish_column(frag, used, false)
        frag = []
        used = 0.0
      }
      frag.push(PlacedFragment::{
        block_id: b.id,
        kind: b.kind,
        y: used,
        height: b.height,
        continues: false,
        is_continuation: false,
        seq,
        column: 0,
      })
      seq = seq + 1
      used = used + b.height
      if b.break_after {
        flow.finish_column(frag, used, true)
        frag = []
        used = 0.0
      }
      k = k + 1
      continue
    }
    // 4) 可拆块：按行推进
    let mut rem = b.lines
    let mut is_first_piece = true
    while rem > 0 {
      let free = limit - used
      let fit = floor_lines(free, b.line_height)
      // 先按「剩余行」封顶：整块放得下时不拆，也就没有 orphan/widow 可言
      let cap = if fit < rem { fit } else { rem }
      let will_split = cap < rem
      let mut take = cap
      if will_split {
        // 切点必须**同时**满足两侧约束（CSS `orphans` / `widows`）：
        // 本页留至少 orphan_min 行，下一页留至少 widow_min 行。
        // 旧实现把两个条件写成「rem > orphan_min」，当剩余行数正好等于
        // 阈值时两个条件都失效，2 行段落被切成 1+1，两侧约束全部违反（R6）。
        let mut s = cap
        let mut chosen = -1
        while s >= 1 {
          if s >= policy.orphan_min && rem - s >= policy.widow_min {
            chosen = s
            break
          }
          s = s - 1
        }
        if chosen > 0 {
          take = chosen
        } else {
          // 当前页没有同时满足 orphan/widow 的切点：整块移到下一页再切。
          // 原先只在「整块放得进一整页」时才换页，于是 9/10 页遇到 12 行段
          // 会先切 1 行留下，再 9+2，两端阈值都难看（R6）。
          // 下一页若仍无合法切点，下面的 take<=0 分支会按最大可放行推进，
          // 不会死循环。
          take = 0
        }
      }
      if take <= 0 {
        if frag.length() > 0 {
          flow.finish_column(frag, used, false)
          frag = []
          used = 0.0
          continue
        }
        // 空页也放不下整整一行（或整块比一整页还高）：
        // 按最大可放行数排，允许溢出（见不变式 2 的例外）。
        take = if cap > 0 { cap } else { 1 }
      }
      let h = take.to_double() * b.line_height
      frag.push(PlacedFragment::{
        block_id: b.id,
        kind: b.kind,
        y: used,
        height: h,
        continues: rem - take > 0,
        is_continuation: !is_first_piece,
        seq,
        column: 0,
      })
      seq = seq + 1
      used = used + h
      rem = rem - take
      is_first_piece = false
      if rem > 0 {
        flow.finish_column(frag, used, false)
        frag = []
        used = 0.0
      }
    }
    if b.break_after {
      flow.finish_column(frag, used, true)
      frag = []
      used = 0.0
    }
    k = k + 1
  }
  if frag.length() > 0 {
    flow.finish_column(frag, used, false)
  }
  flow.flush_page()
  Paginated::{ pages: flow.pages, error: "", }
}

///|
/// 多栏分页累加器：按栏收片，每 `columns` 栏合成一页；
/// 显式断页（break-before/break-after/章节起始）直接结束当前页。
priv struct PageFlow {
  pages : Array[Page]
  mut page_frags : Array[PlacedFragment]
  mut page_used : Double
  mut cols_in_page : Int32
  limit_cols : Int32
}

///|
fn PageFlow::new(limit_cols : Int32) -> PageFlow {
  PageFlow::{
    pages: [],
    page_frags: [],
    page_used: 0.0,
    cols_in_page: 0,
    limit_cols,
  }
}

///|
fn PageFlow::finish_column(
  self : PageFlow,
  fragments : Array[PlacedFragment],
  used : Double,
  page_break : Bool,
) -> Unit {
  if fragments.length() > 0 {
    let col = self.cols_in_page
    for f in fragments {
      self.page_frags.push(PlacedFragment::{
        block_id: f.block_id,
        kind: f.kind,
        y: f.y,
        height: f.height,
        continues: f.continues,
        is_continuation: f.is_continuation,
        seq: f.seq,
        column: col,
      })
    }
    self.page_used = self.page_used + used
    self.cols_in_page = self.cols_in_page + 1
  }
  if page_break || self.cols_in_page >= self.limit_cols {
    self.flush_page()
  }
}

///|
fn PageFlow::flush_page(self : PageFlow) -> Unit {
  if self.page_frags.length() > 0 || self.cols_in_page > 0 {
    let idx = self.pages.length()
    self.pages.push(Page::{
      index: idx,
      fragments: self.page_frags,
      used: self.page_used,
    })
    self.page_frags = []
    self.page_used = 0.0
    self.cols_in_page = 0
  }
}

///|
/// 链尾块至少要占的高度：不可拆块是整块高度；可拆块按 `max(1, orphan_min)` 行。
///
/// PAG-01：旧实现只按 1 行计，于是「标题 + 1 行放得下、标题 + orphan_min 行
/// 放不下」时，标题留在页底而正文被 `orphan_min` 整段推到下一页，标题被孤立。
fn tail_piece_height(b : Block, orphan_min : Int32) -> Double {
  if b.height <= 0.0 {
    0.0
  } else if b.splittable {
    let lines = if orphan_min > 1 { orphan_min } else { 1 }
    b.line_height * lines.to_double()
  } else {
    b.height
  }
}

///|
/// 从 `k` 开始的连续 keep-with-next 链的总高度。链内不可拆块用完整高度，
/// 链尾可拆块按 `max(1, orphan_min)` 行——正文可以在页内继续拆，不应逼标题
/// 整章挪页，但也不能只留 1 行（PAG-01）。高度为 0 的块不占空间，直接跳过。
fn keep_chain_height(
  blocks : Array[Block],
  k : Int32,
  orphan_min : Int32,
) -> Double {
  let mut need = blocks[k].height
  let mut j = k + 1
  while j < blocks.length() {
    let b = blocks[j]
    if b.height <= 0.0 {
      // 零高度块不占空间，但仍在链上：继续按它的 keep_with_next 判断。
      if b.keep_with_next {
        j = j + 1
        continue
      }
      break
    }
    if b.keep_with_next {
      need = need + b.height
      j = j + 1
    } else {
      need = need + tail_piece_height(b, orphan_min)
      break
    }
  }
  need
}

///| `v` 里能放下多少个 `unit`（向下取整）。用循环而不是浮点取整，

///|
/// 避免 `@math` 依赖与三端 `floor` 实现差异；页数级别的数量级下开销可忽略。
pub fn floor_lines(v : Double, unit : Double) -> Int32 {
  if unit <= 0.0 || v < 0.0 {
    return 0
  }
  let mut n = 0
  while (n + 1).to_double() * unit <= v + 0.000000001 {
    n = n + 1
  }
  n
}

// ---------------- 不变式检查 ----------------

///|
/// 真实含义是「分页阶段高度守恒」，不含 DOM→度量块阶段的文本核验。
pub fn invariant_no_pagination_loss(
  blocks : Array[Block],
  paginated : Paginated,
) -> Bool {
  invariant_no_content_loss(blocks, paginated)
}

///|
/// 不变式 1：分页不丢内容（三重判定）。
///
/// 1. 高度守恒：碎片高度之和 == 块高度之和；
/// 2. **有序覆盖**：碎片按输出顺序的块 id 序列（合并相邻重复）必须等于
///    有高度块的文档顺序序列。旧实现只查高度，把等高的 A、B 换成 A、A
///    仍然通过（T3）；
/// 3. 逐块完整：每个可拆块的全部碎片高度之和必须等于该块本身的高度。
pub fn invariant_no_content_loss(
  blocks : Array[Block],
  result : Paginated,
) -> Bool {
  if !approx_eq(sum_block_heights(blocks), sum_fragment_heights(result)) {
    return false
  }
  let expected : Array[String] = []
  let expected_heights : Array[Double] = []
  for b in blocks {
    if b.height > 0.0 {
      expected.push(b.id)
      expected_heights.push(b.height)
    }
  }
  let actual : Array[String] = []
  for pg in result.pages {
    for f in pg.fragments {
      let mut same = false
      if actual.length() > 0 && actual[actual.length() - 1] == f.block_id {
        same = true
      }
      if !same {
        actual.push(f.block_id)
      }
    }
  }
  if expected.length() != actual.length() {
    return false
  }
  let mut i = 0
  while i < expected.length() {
    if expected[i] != actual[i] {
      return false
    }
    i = i + 1
  }
  // 第三项判定原来的「每块 × 每页 × 每碎片」三重循环是生产热路径
  // （render_at 每次分页都跑）。碎片顺序已经由 actual == expected 验证，
  // 这里按同一顺序一次遍历累加，复杂度从 O(块 × 碎片) 降到 O(块 + 碎片)。
  let sums = Array::make(expected.length(), 0.0)
  let mut cur = -1
  for pg in result.pages {
    for f in pg.fragments {
      if cur < 0 || expected[cur] != f.block_id {
        cur = cur + 1
        if cur >= expected.length() || expected[cur] != f.block_id {
          return false
        }
      }
      sums[cur] = sums[cur] + f.height
    }
  }
  let mut i = 0
  while i < sums.length() {
    if !approx_eq(sums[i], expected_heights[i]) {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 不变式 2：每页内容高度不越界；单块/单行独占页的溢出按例外放行。
pub fn invariant_within_page_height(
  policy : PagePolicy,
  result : Paginated,
) -> Bool {
  let limit = content_height(policy)
  let cols = if policy.columns > 1 { policy.columns } else { 1 }
  let total_limit = limit * cols.to_double()
  let mut ok = true
  for pg in result.pages {
    if pg.used < 0.0 {
      ok = false
    }
    if pg.fragments.length() > 1 && pg.used > total_limit + 0.000001 {
      ok = false
    }
    for f in pg.fragments {
      // 片段 y 是栏内坐标，单栏与多栏都不得超过栏高
      if f.height < 0.0 || f.y < 0.0 || f.y > limit + 0.000001 {
        ok = false
      }
      if cols > 1 && (f.column < 0 || f.column >= cols) {
        ok = false
      }
    }
  }
  ok
}

///|
/// 超高不可拆块检测：标题有意设为不可拆，但极端长标题可能高于一页。
/// 分页器按「单块独占页」例外放行，这里把 id 返回给上层单独告警，
/// 既不破坏不丢内容优先级，又不让超界悄悄通过。
pub fn oversized_unbreakable_blocks(
  blocks : Array[Block],
  policy : PagePolicy,
) -> Array[String] {
  let limit = content_height(policy)
  let out : Array[String] = []
  for b in blocks {
    if !b.splittable && b.height > limit + 0.000001 {
      out.push(b.id)
    }
  }
  out
}

///|
/// 不变式 3：片段序号严格递增，且页内几何自洽。
///
/// 只查 `seq` 是不够的：`seq` 是分页器自己递增的计数器，任何伪造的输出
/// （例如块顺序被打乱、碎片重叠）都还能保持递增。这里再加两条几何约束：
/// - 页内第一个碎片从 `y = 0` 起，后续碎片首尾相接（不重叠、不留缝）；
/// - 页的 `used` 等于该页所有碎片高度之和（T3）。
pub fn invariant_monotonic(result : Paginated) -> Bool {
  let mut last = -1
  for pg in result.pages {
    let mut y = 0.0
    let mut last_col = -1
    let mut total = 0.0
    for f in pg.fragments {
      if f.seq <= last {
        return false
      }
      last = f.seq
      if f.height < 0.0 {
        return false
      }
      if f.column < last_col {
        return false
      }
      if f.column != last_col {
        last_col = f.column
        y = 0.0
      }
      if !approx_eq(f.y, y) {
        return false
      }
      y = y + f.height
      total = total + f.height
    }
    if !approx_eq(total, pg.used) {
      return false
    }
  }
  true
}

///|
/// 不变式 4：幂等（无隐藏状态）。
pub fn invariant_idempotent(blocks : Array[Block], policy : PagePolicy) -> Bool {
  let a = paginate(copy_blocks(blocks), policy)
  let b = paginate(copy_blocks(blocks), policy)
  a == b
}

///|
/// 四条不变式一起跑，返回未通过者的名字（空数组表示全绿）。
pub fn check_all_invariants(
  blocks : Array[Block],
  policy : PagePolicy,
) -> Array[String] {
  let out : Array[String] = []
  let r = paginate(copy_blocks(blocks), policy)
  if r.error.length() > 0 {
    out.push("输入非法：" + r.error)
    return out
  }
  if !invariant_no_content_loss(blocks, r) {
    out.push("不变式1 不丢内容")
  }
  if !invariant_within_page_height(policy, r) {
    out.push("不变式2 不越界")
  }
  if !invariant_monotonic(r) {
    out.push("不变式3 单调")
  }
  if !invariant_idempotent(blocks, policy) {
    out.push("不变式4 幂等")
  }
  out
}

///|
pub fn copy_blocks(blocks : Array[Block]) -> Array[Block] {
  let out : Array[Block] = []
  for b in blocks {
    out.push(b)
  }
  out
}

///|
pub fn sum_block_heights(blocks : Array[Block]) -> Double {
  let mut s = 0.0
  for b in blocks {
    s = s + b.height
  }
  s
}

///|
pub fn sum_fragment_heights(result : Paginated) -> Double {
  let mut s = 0.0
  for pg in result.pages {
    for f in pg.fragments {
      s = s + f.height
    }
  }
  s
}

///|
pub fn approx_eq(a : Double, b : Double) -> Bool {
  let d = a - b
  let ad = if d < 0.0 { 0.0 - d } else { d }
  ad <= 0.000001
}

///| 一个最小参考实现：只按高度切分，用于把「不丢内容」这条不变式

///|
/// 与 spike 的断言（`paginate([10,20,30,40], 35)`）逐字对齐。
pub fn paginate_heights(
  heights : Array[Double],
  limit : Double,
) -> Array[Double] {
  let pages : Array[Double] = []
  if limit <= 0.0 {
    pages.push(sum_block_heights_list(heights))
    return pages
  }
  let mut used = 0.0
  for h in heights {
    if h < 0.0 {
      continue
    }
    if h > limit {
      if used > 0.0 {
        pages.push(used)
        used = 0.0
      }
      pages.push(h)
    } else if used + h > limit + 0.000000001 {
      pages.push(used)
      used = h
    } else {
      used = used + h
    }
  }
  if used > 0.0 {
    pages.push(used)
  }
  pages
}

///|
pub fn sum_block_heights_list(heights : Array[Double]) -> Double {
  let mut s = 0.0
  for h in heights {
    s = s + h
  }
  s
}

// ---------------- 页眉页脚（交付物） ----------------

///| 模板变量替换：`{page}`（1 起）、`{total}`、`{chapter}`。

///|
/// 未识别的 `{...}` 原样保留，便于发现拼写错误而不是静默吞掉。
pub fn render_label(
  template : String,
  page_index : Int32,
  total : Int32,
  chapter : String,
) -> String {
  let one = (page_index + 1).to_string()
  let a = @util.replace_all(template, "{page}", one)
  let b = @util.replace_all(a, "{total}", total.to_string())
  @util.replace_all(b, "{chapter}", chapter)
}

///|
/// 每页的页脚文本。
pub fn page_footers(
  policy : PagePolicy,
  result : Paginated,
  chapter : String,
) -> Array[String] {
  let out : Array[String] = []
  let total = result.pages.length()
  for pg in result.pages {
    out.push(render_label(policy.footer_template, pg.index, total, chapter))
  }
  out
}

///|
/// 每页的页眉文本。
pub fn page_headers(
  policy : PagePolicy,
  result : Paginated,
  chapter : String,
) -> Array[String] {
  let out : Array[String] = []
  let total = result.pages.length()
  for pg in result.pages {
    out.push(render_label(policy.header_template, pg.index, total, chapter))
  }
  out
}
