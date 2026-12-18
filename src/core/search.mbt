/// 全文搜索：跨章扫描并定位到页 / 块 / 字符偏移。
///
/// 搜索复用渲染管线产出的块文本与分页结果，因此命中位置可以直接映射到
/// 页码（`page_of_block_at`），并可与书签/批注共用同一套块路径身份。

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
/// 在全书范围内搜索 `query`。`limit <= 0` 表示不限制条数。
pub fn search_book(b : Book, query : String, limit : Int32) -> Array[SearchHit] {
  let hits : Array[SearchHit] = []
  let q = @util.to_chars(query)
  if q.length() == 0 {
    return hits
  }
  let n = chapter_count(b)
  let mut ci = 0
  while ci < n && (limit <= 0 || hits.length() < limit) {
    match render_chapter(b, ci) {
      Err(_) => ()
      Ok(cp) =>
        for blk in cp.blocks {
          if limit > 0 && hits.length() >= limit {
            break
          }
          let cs = @util.to_chars(blk.text)
          let mut i = 0
          while i + q.length() <= cs.length() &&
                (limit <= 0 || hits.length() < limit) {
            if @util.matches_at(cs, i, q) {
              let start = i
              let end = i + q.length()
              let page = page_of_block_at(cp, blk.id, start)
              let mut snip = ""
              if start > 12 {
                snip = snip + "…"
              }
              snip = snip +
                char_sub(blk.text, if start > 12 { start - 12 } else { 0 }, end)
              if end + 20 < cs.length() {
                snip = snip + char_sub(blk.text, end, end + 20) + "…"
              }
              hits.push(SearchHit::{
                chapter_index: ci,
                chapter_path: cp.chapter_path,
                chapter_title: cp.title,
                page,
                block_path: blk.id,
                start_offset: start,
                end_offset: end,
                snippet: snip,
              })
              i = end
            } else {
              i = i + 1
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
