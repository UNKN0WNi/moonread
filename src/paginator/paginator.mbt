///|
/// 页码 / 进度 / 定位。
///
/// 全部字段都是整数或字符串，**没有浮点**：进度用千分比（permille）而不是
/// 0.x 小数。这样持久化文本在三端逐字节一致（native/js/wasm），也不会出现
/// 「重启后进度差 1e-17 页」这类无法复现的问题。
#derive(Debug, Eq)
pub(all) struct Locator {
  /// 章节在 `chapter_paths` 里的下标，0 起。
  chapter : Int32
  /// 页在章内的下标，0 起。
  page : Int32
  /// 该章的总页数（写入当时的快照，章内容变化时用于判断失效）。
  total_pages : Int32
  /// 页内首个片段的块路径（`src/render` 的结构路径），用于精确恢复。
  anchor : String
  /// 页首在该块可见文本中的字符偏移。一个段落可能跨 17 页，每页的
  /// anchor 都是同一个块路径；只有连同块内偏移才能回到原处（R9）。
  /// 旧存档没有该字段，读取时按 0 处理。
  anchor_offset : Int32
}

///|
pub fn locator(chapter : Int32, page : Int32, total_pages : Int32) -> Locator {
  Locator::{ chapter, page, total_pages, anchor: "", anchor_offset: 0, }
}

///|
pub fn locator_at(
  chapter : Int32,
  page : Int32,
  total_pages : Int32,
  anchor : String,
) -> Locator {
  Locator::{ chapter, page, total_pages, anchor, anchor_offset: 0, }
}

///|
/// 带块内偏移的定位符（R9）。
pub fn locator_at_offset(
  chapter : Int32,
  page : Int32,
  total_pages : Int32,
  anchor : String,
  anchor_offset : Int32,
) -> Locator {
  Locator::{
    chapter,
    page,
    total_pages,
    anchor,
    anchor_offset: if anchor_offset < 0 {
      0
    } else {
      anchor_offset
    },
  }
}

///|
#derive(Debug, Eq)
pub(all) struct Progress {
  /// 书的稳定标识（EPUB 用 dc:identifier，CBZ 用文件名 + 条目数）。
  book_key : String
  locator : Locator
  /// 全书千分比进度，0..1000。
  ratio_permille : Int32
  /// 章节总数快照。
  total_chapters : Int32
  /// ISO-8601 文本，由宿主传入（内核不读时钟，保证可复现与三端一致）。
  updated : String
}

///|
/// 非负整数除法。用减法实现，避免依赖 `/`（MoonBit 的 `/` 是浮点除）
/// 或 `//`（不同工具链版本支持不一致）。这里操作数都是 0..1000 量级，
/// 减法循环最多一千次，成本可忽略，换来的是三端逐位一致。
pub fn idiv(a : Int32, b : Int32) -> Int32 {
  if b <= 0 {
    return 0
  }
  let mut q = 0
  let mut rest = a
  while rest >= b {
    rest = rest - b
    q = q + 1
  }
  q
}

///|
/// 千分比夹到 0..1000。证明契约保证持久化进度永远落在合法区间，
/// 由 `moon prove` 机器检查（当前证明器只支持 Bool / 整数逻辑）。
fn clamp_ratio(
  v : Int32,
) -> Int32 where {
  proof_ensure: result => ratio_ok(result),
} {
  if v > 1000 {
    1000
  } else if v < 0 {
    0
  } else {
    v
  }
}

///|
/// 全书进度千分比。`chapter` 与 `page` 按比例分摊到各章（等章权重）。
pub fn permille(
  chapter : Int32,
  page : Int32,
  pages_in_chapter : Int32,
  total_chapters : Int32,
) -> Int32 {
  if total_chapters <= 0 || pages_in_chapter <= 0 {
    return 0
  }
  let mut ch = chapter
  if ch < 0 {
    ch = 0
  }
  if ch >= total_chapters {
    ch = total_chapters - 1
  }
  let mut pg = page
  if pg < 0 {
    pg = 0
  }
  if pg >= pages_in_chapter {
    pg = pages_in_chapter - 1
  }
  let base = idiv(ch * 1000, total_chapters)
  let span = idiv(1000, total_chapters)
  let within = idiv(span * pg, pages_in_chapter)
  clamp_ratio(base + within)
}

///|
pub fn make_progress(
  book_key : String,
  chapter : Int32,
  page : Int32,
  pages_in_chapter : Int32,
  total_chapters : Int32,
  updated : String,
) -> Progress {
  Progress::{
    book_key,
    locator: locator(chapter, page, pages_in_chapter),
    ratio_permille: permille(chapter, page, pages_in_chapter, total_chapters),
    total_chapters,
    updated,
  }
}

///|
/// 带**内容锚点**的进度：`anchor` 是该页首个块的路径（`render` 的结构路径）。
///
/// 调字号会让一章从 5 页变成 10 页，此时「第 2 页」已经不是同一段文字。
/// 只有把「页首是哪个块」也存下来，重排后才能回到同一处内容（R9）。
pub fn make_progress_at(
  book_key : String,
  chapter : Int32,
  page : Int32,
  anchor : String,
  pages_in_chapter : Int32,
  total_chapters : Int32,
  updated : String,
) -> Progress {
  make_progress_at_offset(
    book_key, chapter, page, anchor, 0, pages_in_chapter, total_chapters, updated,
  )
}

///|
/// 带块内偏移的进度：同一段跨多页时，靠 offset 区分页首位置（R9）。
pub fn make_progress_at_offset(
  book_key : String,
  chapter : Int32,
  page : Int32,
  anchor : String,
  anchor_offset : Int32,
  pages_in_chapter : Int32,
  total_chapters : Int32,
  updated : String,
) -> Progress {
  Progress::{
    book_key,
    locator: locator_at_offset(
      chapter, page, pages_in_chapter, anchor, anchor_offset,
    ),
    ratio_permille: permille(chapter, page, pages_in_chapter, total_chapters),
    total_chapters,
    updated,
  }
}

// ---------------- JSON 持久化 ----------------

///|
pub fn progress_to_json(p : Progress) -> String {
  let parts : Array[String] = []
  parts.push("\"book_key\":" + @jsonio.encode_string_literal(p.book_key))
  parts.push("\"chapter\":" + p.locator.chapter.to_string())
  parts.push("\"page\":" + p.locator.page.to_string())
  parts.push("\"total_pages\":" + p.locator.total_pages.to_string())
  parts.push("\"anchor\":" + @jsonio.encode_string_literal(p.locator.anchor))
  parts.push("\"anchor_offset\":" + p.locator.anchor_offset.to_string())
  parts.push("\"ratio_permille\":" + p.ratio_permille.to_string())
  parts.push("\"total_chapters\":" + p.total_chapters.to_string())
  parts.push("\"updated\":" + @jsonio.encode_string_literal(p.updated))
  let mut obj = "{"
  let mut i = 0
  while i < parts.length() {
    if i > 0 {
      obj = obj + ","
    }
    obj = obj + parts[i]
    i = i + 1
  }
  obj + "}"
}

///|
pub fn progress_from_json(text : String) -> Result[Progress, String] {
  match @jsonio.parse(text) {
    Err(e) => Err("进度文件不是合法 JSON：" + e)
    Ok(root) =>
      match
        @jsonio.reject_unknown_fields(
          root,
          [
            "book_key", "chapter", "page", "total_pages", "anchor", "anchor_offset",
            "ratio_permille", "total_chapters", "updated",
          ],
          "$",
        ) {
        Err(e) => return Err(e)
        Ok(_) => {
          let book_key = match @jsonio.require_str(root, "book_key", "$") {
            Ok(__try_v_1) => __try_v_1
            Err(__try_e_1) => return Err(__try_e_1)
          }
          let chapter = match @jsonio.require_int(root, "chapter", "$") {
            Ok(__try_v_2) => __try_v_2
            Err(__try_e_2) => return Err(__try_e_2)
          }
          let page = match @jsonio.require_int(root, "page", "$") {
            Ok(__try_v_3) => __try_v_3
            Err(__try_e_3) => return Err(__try_e_3)
          }
          let total_pages = match
            @jsonio.require_int(root, "total_pages", "$") {
            Ok(__try_v_4) => __try_v_4
            Err(__try_e_4) => return Err(__try_e_4)
          }
          let anchor = match @jsonio.require_str(root, "anchor", "$") {
            Ok(__try_v_5) => __try_v_5
            Err(__try_e_5) => return Err(__try_e_5)
          }
          // 旧存档没有 anchor_offset：缺省 0，仍按块首恢复。
          let anchor_offset = match @jsonio.obj_get(root, "anchor_offset") {
            Some(v) =>
              match @jsonio.as_int(v) {
                Some(n) => if n < 0 { 0 } else { n }
                None => 0
              }
            None => 0
          }
          let ratio = match @jsonio.require_int(root, "ratio_permille", "$") {
            Ok(__try_v_6) => __try_v_6
            Err(__try_e_6) => return Err(__try_e_6)
          }
          let total_chapters = match
            @jsonio.require_int(root, "total_chapters", "$") {
            Ok(__try_v_7) => __try_v_7
            Err(__try_e_7) => return Err(__try_e_7)
          }
          let updated = match @jsonio.require_str(root, "updated", "$") {
            Ok(__try_v_8) => __try_v_8
            Err(__try_e_8) => return Err(__try_e_8)
          }
          if chapter < 0 || page < 0 || total_pages < 0 || total_chapters < 0 {
            return Err("进度含负数下标")
          }
          if ratio < 0 || ratio > 1000 {
            return Err(
              "ratio_permille 必须在 0..1000，实际 " + ratio.to_string(),
            )
          }
          Ok(Progress::{
            book_key,
            locator: locator_at_offset(
              chapter, page, total_pages, anchor, anchor_offset,
            ),
            ratio_permille: ratio,
            total_chapters,
            updated,
          })
        }
      }
  }
}

///|
/// 恢复校验：章数、该章页数或**内容**变了，说明位置需要重新定位。
#derive(Debug, Eq)
pub(all) enum Restore {
  Exact(Locator)
  Clamped(Locator, String)
  Rejected(String)
}

///|
/// 恢复（只按页序夹取，不利用内容锚点）。
pub fn restore(
  p : Progress,
  total_chapters : Int32,
  pages_of : (Int32) -> Int32,
) -> Restore {
  restore_anchored(p, total_chapters, pages_of, fn(
    _ch : Int32,
    _a : String,
    _off : Int32,
  ) {
    -1
  })
}

///|
/// 恢复：优先按**内容锚点**重新定位，其次退回页序夹取。
///
/// `pages_of` 返回负数表示「该章读取/渲染失败」，返回 0 表示「该章没有页」，
/// 两种情形都必须如实报告，不能假装「存在第 1 页」（R9）。
/// `page_of_anchor(chapter, anchor)` 返回该锚点当前所在页，找不到返回 -1。
pub fn restore_anchored(
  p : Progress,
  total_chapters : Int32,
  pages_of : (Int32) -> Int32,
  page_of_anchor : (Int32, String, Int32) -> Int32,
) -> Restore {
  let loc = p.locator
  if total_chapters <= 0 {
    return Rejected("本书没有可定位的章节")
  }
  if loc.chapter >= total_chapters {
    // 章序号越界时也要如实带上末章的真实页数：旧实现写死 1，
    // 明明还有 7 页却记成「第 1 页 / 共 1 页」（R9）。
    // R10：末章可能是 0 页的合法留白章，不能伪造 total_pages=1。
    // 从末章向前找第一本可读且有页的章；全都没有则明确拒绝。
    let mut target = -1
    let mut target_pages = -1
    let mut k = total_chapters - 1
    while k >= 0 {
      let n = pages_of(k)
      if n > 0 {
        target = k
        target_pages = n
        break
      }
      k = k - 1
    }
    if target < 0 {
      return Rejected("章序号越界，且当前没有可读的章节")
    }
    return Clamped(
      locator(target, 0, target_pages),
      "章序号 " +
      loc.chapter.to_string() +
      " 超出当前 " +
      total_chapters.to_string() +
      " 章，已定位到最近的可读章",
    )
  }
  let pages = pages_of(loc.chapter)
  if pages < 0 {
    return Rejected(
      "第 " +
      (loc.chapter + 1).to_string() +
      " 章当前无法读取或渲染，进度不可恢复",
    )
  }
  if pages == 0 {
    return Rejected(
      "第 " +
      (loc.chapter + 1).to_string() +
      " 章当前没有页面，进度不可恢复",
    )
  }
  // 1) 内容锚点：重排后回到同一段文字所在页。
  if loc.anchor.length() > 0 {
    let at = page_of_anchor(loc.chapter, loc.anchor, loc.anchor_offset)
    if at >= 0 && at < pages {
      if at == loc.page {
        return Exact(
          locator_at_offset(
            loc.chapter,
            at,
            pages,
            loc.anchor,
            loc.anchor_offset,
          ),
        )
      }
      return Clamped(
        locator_at_offset(loc.chapter, at, pages, loc.anchor, loc.anchor_offset),
        "按内容锚点重新定位：第 " +
        (loc.page + 1).to_string() +
        " 页 → 第 " +
        (at + 1).to_string() +
        " 页（本章现有 " +
        pages.to_string() +
        " 页）",
      )
    }
  }
  if loc.page >= pages {
    return Clamped(
      locator(loc.chapter, pages - 1, pages),
      "页序号 " +
      loc.page.to_string() +
      " 超出该章当前 " +
      pages.to_string() +
      " 页",
    )
  }
  Exact(
    locator_at_offset(
      loc.chapter,
      loc.page,
      pages,
      loc.anchor,
      loc.anchor_offset,
    ),
  )
}

///|
/// 人类可读位置：`第 3 章 第 12 页 · 3.5%`。
///
/// 内部索引是零基的，展示必须加一：旧实现直接把 `0` 打进文案，用户看到
/// 「第 0 章 第 0 页」（R10）。
pub fn describe(p : Progress) -> String {
  let ch = p.locator.chapter + 1
  let pg = p.locator.page + 1
  "第 " +
  ch.to_string() +
  " 章 第 " +
  pg.to_string() +
  " 页 · " +
  permille_text(p.ratio_permille)
}

///| 千分比 -> 一位小数的百分数文本。

///| 用减法等价于整除，避免依赖 `/` 在整数上的语义（MoonBit 的 `/` 是浮点除，

///|
/// 整除写作 `//`，不同版本对 `//` 的支持不一，这里干脆不用）。
pub fn permille_text(v : Int32) -> String {
  let clamped = if v < 0 { 0 } else if v > 1000 { 1000 } else { v }
  let mut whole = 0
  let mut rest = clamped
  while rest >= 10 {
    whole = whole + 1
    rest = rest - 10
  }
  whole.to_string() + "." + rest.to_string() + "%"
}
