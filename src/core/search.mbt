/// 全文搜索：跨章扫描并定位到页 / 块 / 字符偏移。
///
/// 搜索复用渲染管线产出的块文本与分页结果，因此命中位置可以直接映射到
/// 页码（预计算块页索引，避免每个命中全量遍历 pages/fragments），并可与
/// 书签/批注共用同一套块路径身份。
///
/// 默认支持大小写折叠与 Unicode NFC 归一化（如 `é` 与 `e\u0301` 可互命中），
/// 并把归一化后的命中偏移映射回原文块内字符偏移。`limit <= 0` 使用默认上限
/// 100 条，避免误传 0 时把整本书全部分页。

///|
pub const SEARCH_DEFAULT_LIMIT : Int32 = 100

///|
#derive(Debug, Eq)
pub(all) struct SearchOptions {
  /// 是否区分大小写；默认 false（Unicode case folding）。
  case_sensitive : Bool
  /// 是否做 Unicode NFC 归一化；默认 true。
  normalize : Bool
}

///|
pub fn default_search_options() -> SearchOptions {
  SearchOptions::{ case_sensitive: false, normalize: true, }
}

///|
#derive(Debug, Eq)
pub(all) struct SearchHit {
  chapter_index : Int32
  chapter_path : String
  chapter_title : String
  page : Int32
  block_path : String
  start_offset : Int32
  end_offset : Int32
  snippet : String
}

///|
fn char_sub(text : String, a : Int32, b : Int32) -> String {
  @util.slice_string(text, a, b)
}

///|
fn is_combining_mark(cp : Int32) -> Bool {
  (cp >= 0x0300 && cp <= 0x036f) ||
  (cp >= 0x1ab0 && cp <= 0x1aff) ||
  (cp >= 0x1dc0 && cp <= 0x1dff) ||
  (cp >= 0x20d0 && cp <= 0x20ff) ||
  (cp >= 0xfe20 && cp <= 0xfe2f)
}

///|
fn is_hangul_l(cp : Int32) -> Bool {
  (cp >= 0x1100 && cp <= 0x115f) || (cp >= 0xa960 && cp <= 0xa97c)
}

///|
fn is_hangul_v(cp : Int32) -> Bool {
  (cp >= 0x1160 && cp <= 0x11a7) || (cp >= 0xd7b0 && cp <= 0xd7c6)
}

///|
fn is_hangul_t(cp : Int32) -> Bool {
  (cp >= 0x11a8 && cp <= 0x11ff) || (cp >= 0xd7cb && cp <= 0xd7fb)
}

///|
fn is_hangul_syllable(cp : Int32) -> Bool {
  cp >= 0xac00 && cp <= 0xd7a3
}

///|
fn normalize_segment(text : String, opts : SearchOptions) -> String {
  if opts.case_sensitive {
    if opts.normalize {
      @uninorm.nfc(text)
    } else {
      text
    }
  } else {
    // canonical_case_fold 自带规范化；即使 normalize=false 也做 casefold
    @casefold.canonical_case_fold(text)
  }
}

///|
/// 归一化文本并返回每个归一化字符对应的原文 [start,end) 字符区间。
fn normalize_with_map(
  text : String,
  opts : SearchOptions,
) -> (String, Array[(Int32, Int32)]) {
  let cs = @util.to_chars(text)
  let n = cs.length()
  let out = StringBuilder()
  let map : Array[(Int32, Int32)] = []
  let mut i = 0
  while i < n {
    let start = i
    let mut j = i + 1
    let cp0 = @util.char_to_int(cs[start])
    if is_hangul_l(cp0) {
      if j < n && is_hangul_v(@util.char_to_int(cs[j])) {
        j = j + 1
      }
      if j < n && is_hangul_t(@util.char_to_int(cs[j])) {
        j = j + 1
      }
    } else if is_hangul_syllable(cp0) {
      // 预组合 LV 音节 + T Jamo 可再合成为 LVT。
      if j < n && is_hangul_t(@util.char_to_int(cs[j])) {
        j = j + 1
      }
    }
    while j < n && is_combining_mark(@util.char_to_int(cs[j])) {
      j = j + 1
    }
    let seg = @util.from_chars(@util.slice_chars(cs, start, j))
    let norm = normalize_segment(seg, opts)
    let chars = @util.to_chars(norm)
    out.write_string(norm)
    let mut k = 0
    while k < chars.length() {
      map.push((start, j))
      k = k + 1
    }
    i = j
  }
  (out.to_string(), map)
}

///|
/// 在全书范围内搜索 `query`；`limit <= 0` 使用 `SEARCH_DEFAULT_LIMIT`。
pub fn search_book(b : Book, query : String, limit : Int32) -> Array[SearchHit] {
  search_book_with(b, query, limit, default_search_options())
}

///|
/// 带搜索选项的入口：大小写敏感 / Unicode 归一化可配。
pub fn search_book_with(
  b : Book,
  query : String,
  limit : Int32,
  opts : SearchOptions,
) -> Array[SearchHit] {
  let hits : Array[SearchHit] = []
  let cap = if limit <= 0 { SEARCH_DEFAULT_LIMIT } else { limit }
  let q_norm = normalize_segment(query, opts)
  let q = @util.to_chars(q_norm)
  if q.length() == 0 {
    return hits
  }
  let n = chapter_count(b)
  let mut ci = 0
  while ci < n && hits.length() < cap {
    match render_chapter(b, ci) {
      Err(_) => ()
      Ok(cp) =>
        if cp.blocks.length() > 0 {
          let page_index = build_block_page_index(cp)
          for blk in cp.blocks {
            if hits.length() >= cap {
              break
            }
            let (norm_text, norm_map) = normalize_with_map(blk.text, opts)
            let cs = @util.to_chars(norm_text)
            let mut i = 0
            while i + q.length() <= cs.length() && hits.length() < cap {
              if @util.matches_at(cs, i, q) {
                let mapped_start = norm_map[i].0
                let mapped_end = norm_map[i + q.length() - 1].1
                let page = page_of_block_at_indexed(
                  page_index,
                  blk.id,
                  mapped_start,
                )
                let mut snip = ""
                if mapped_start > 12 {
                  snip = snip + "…"
                }
                snip = snip +
                  char_sub(
                    blk.text,
                    if mapped_start > 12 {
                      mapped_start - 12
                    } else {
                      0
                    },
                    mapped_end,
                  )
                let block_chars = @util.utf8_len(blk.text)
                if mapped_end + 20 < block_chars {
                  snip = snip +
                    char_sub(blk.text, mapped_end, mapped_end + 20) +
                    "…"
                }
                hits.push(SearchHit::{
                  chapter_index: ci,
                  chapter_path: cp.chapter_path,
                  chapter_title: cp.title,
                  page,
                  block_path: blk.id,
                  start_offset: mapped_start,
                  end_offset: mapped_end,
                  snippet: snip,
                })
                i = i + q.length()
              } else {
                i = i + 1
              }
            }
          }
        }
    }
    ci = ci + 1
  }
  hits
}

///|
/// 搜索命中 JSON 数组。
pub fn search_to_json(b : Book, query : String, limit : Int32) -> String {
  let hits = search_book(b, query, limit)
  let arr : Array[@jsonio.Json] = []
  for h in hits {
    arr.push(
      @jsonio.j_obj([
        ("chapter_index", @jsonio.j_int(h.chapter_index)),
        ("chapter_path", @jsonio.j_str(h.chapter_path)),
        ("chapter_title", @jsonio.j_str(h.chapter_title)),
        ("page", @jsonio.j_int(h.page)),
        ("block_path", @jsonio.j_str(h.block_path)),
        ("start_offset", @jsonio.j_int(h.start_offset)),
        ("end_offset", @jsonio.j_int(h.end_offset)),
        ("snippet", @jsonio.j_str(h.snippet)),
      ]),
    )
  }
  @jsonio.encode(@jsonio.j_arr(arr))
}
