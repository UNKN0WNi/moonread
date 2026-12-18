/// 用户高亮与批注。
///
/// 与 `src/rules` 的 `Annotate` 规则动作不同：规则 annotate 是**内容处理规则**
/// （把匹配文本替换成注记），这里是**读者产生的持久化批注**：位置采用与
/// 书签/进度相同的块路径 + 块内字符偏移，重排后由核心换算回页码。
///
/// 序列化沿用严格 JSON（拒绝未知字段、拒绝重复键），落盘由宿主负责。

///|
#derive(Debug, Eq)
pub(all) struct Annotation {
  id : Int32
  /// 章节在归档内的路径。
  chapter_path : String
  /// 块的结构路径（`render` 的路径，与 rules / 书签共用）。
  block_path : String
  /// 块可见文本中的字符起点（含）。
  start_offset : Int32
  /// 块可见文本中的字符终点（不含）。
  end_offset : Int32
  /// `yellow` / `green` / `blue` / `pink` 或宿主自定义颜色串。
  color : String
  note : String
  /// ISO-8601，由宿主传入（内核不读时钟）。
  created : String
}

///|
#derive(Debug, Eq)
pub(all) struct Store {
  book_key : String
  items : Array[Annotation]
  mut next_serial : Int32
}

///|
pub fn new_store(book_key : String) -> Store {
  Store::{ book_key, items: [], next_serial: 1, }
}

///|
pub fn next_id(s : Store) -> Int32 {
  let mut m = 0
  for a in s.items {
    if a.id > m {
      m = a.id
    }
  }
  let min_next = if m >= 2147483647 { m } else { m + 1 }
  if s.next_serial > min_next {
    s.next_serial
  } else {
    min_next
  }
}

///|
/// 新增批注。偏移非法（负数或 end < start）返回 -1 且不修改存储。
pub fn add(
  s : Store,
  chapter_path : String,
  block_path : String,
  start_offset : Int32,
  end_offset : Int32,
  color : String,
  note : String,
  created : String,
) -> Int32 {
  if chapter_path.length() == 0 ||
    block_path.length() == 0 ||
    start_offset < 0 ||
    end_offset < start_offset {
    return -1
  }
  let id = next_id(s)
  if id <= 0 || id >= 2147483647 {
    return -1
  }
  s.next_serial = id + 1
  let color_use = if color.length() == 0 { "yellow" } else { color }
  s.items.push(Annotation::{
    id,
    chapter_path,
    block_path,
    start_offset,
    end_offset,
    color: color_use,
    note,
    created,
  })
  id
}

///|
pub fn find(s : Store, id : Int32) -> Annotation? {
  for a in s.items {
    if a.id == id {
      return Some(a)
    }
  }
  None
}

///|
pub fn remove(s : Store, id : Int32) -> (Store, Bool) {
  let out : Array[Annotation] = []
  let mut hit = false
  for a in s.items {
    if a.id == id {
      hit = true
    } else {
      out.push(a)
    }
  }
  if !hit {
    return (s, false)
  }
  (
    Store::{ book_key: s.book_key, items: out, next_serial: s.next_serial, },
    true,
  )
}

///|
pub fn update_note(s : Store, id : Int32, note : String) -> Bool {
  let mut i = 0
  while i < s.items.length() {
    if s.items[i].id == id {
      let a = s.items[i]
      s.items[i] = Annotation::{
        id: a.id,
        chapter_path: a.chapter_path,
        block_path: a.block_path,
        start_offset: a.start_offset,
        end_offset: a.end_offset,
        color: a.color,
        note,
        created: a.created,
      }
      return true
    }
    i = i + 1
  }
  false
}

///|
pub fn in_chapter(s : Store, chapter_path : String) -> Array[Annotation] {
  let out : Array[Annotation] = []
  for a in s.items {
    if a.chapter_path == chapter_path {
      out.push(a)
    }
  }
  out
}

///|
/// 截取批注覆盖的文本（偏移按字符计；越界自动夹住）。
pub fn highlight_text(
  s : String,
  start_offset : Int32,
  end_offset : Int32,
) -> String {
  let n = @util.utf8_len(s)
  let a = if start_offset < 0 {
    0
  } else if start_offset > n {
    n
  } else {
    start_offset
  }
  let b = if end_offset < a {
    a
  } else if end_offset > n {
    n
  } else {
    end_offset
  }
  @util.slice_string(s, a, b)
}

// ---------------- 严格 JSON ----------------

///|
fn annotation_json(a : Annotation) -> @jsonio.Json {
  @jsonio.j_obj([
    ("id", @jsonio.j_int(a.id)),
    ("chapter_path", @jsonio.j_str(a.chapter_path)),
    ("block_path", @jsonio.j_str(a.block_path)),
    ("start_offset", @jsonio.j_int(a.start_offset)),
    ("end_offset", @jsonio.j_int(a.end_offset)),
    ("color", @jsonio.j_str(a.color)),
    ("note", @jsonio.j_str(a.note)),
    ("created", @jsonio.j_str(a.created)),
  ])
}

///|
let root_fields : ReadOnlyArray[String] = [
  "version", "book_key", "next_id", "items",
]

///|
let item_fields : ReadOnlyArray[String] = [
  "id", "chapter_path", "block_path", "start_offset", "end_offset", "color", "note",
  "created",
]

///|
pub fn to_json_text(s : Store) -> String {
  let items : Array[@jsonio.Json] = []
  for a in s.items {
    items.push(annotation_json(a))
  }
  @jsonio.encode(
    @jsonio.j_obj([
      ("version", @jsonio.j_int(1)),
      ("book_key", @jsonio.j_str(s.book_key)),
      ("next_id", @jsonio.j_int(next_id(s))),
      ("items", @jsonio.j_arr(items)),
    ]),
  )
}

///|
pub fn from_json_text(text : String) -> Result[Store, String] {
  let root = match @jsonio.parse(text) {
    Err(e) => return Err("批注文件不是合法 JSON：" + e)
    Ok(v) => v
  }
  match @jsonio.reject_unknown_fields(root, root_fields, "$") {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let version = match @jsonio.obj_get(root, "version") {
    Some(v) =>
      match @jsonio.as_int(v) {
        Some(1) => 1
        Some(n) => return Err("$.version 只支持 1，实际 " + n.to_string())
        None => return Err("$.version 必须是整数")
      }
    None => 1
  }
  let _ = version
  let book_key = match @jsonio.require_str(root, "book_key", "$") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let items_json = match @jsonio.require_arr(root, "items", "$") {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let items : Array[Annotation] = []
  let mut i = 0
  while i < items_json.length() {
    let it = items_json[i]
    match
      @jsonio.reject_unknown_fields(
        it,
        item_fields,
        "$.items[" + i.to_string() + "]",
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    let p = "$.items[" + i.to_string() + "]"
    let id = match @jsonio.require_int(it, "id", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let chapter_path = match @jsonio.require_str(it, "chapter_path", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let block_path = match @jsonio.require_str(it, "block_path", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let start_offset = match @jsonio.require_int(it, "start_offset", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let end_offset = match @jsonio.require_int(it, "end_offset", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let color = match @jsonio.require_str(it, "color", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let note = match @jsonio.require_str(it, "note", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let created = match @jsonio.require_str(it, "created", p) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if id <= 0 || start_offset < 0 || end_offset < start_offset {
      return Err(p + " 含非法 id / 偏移")
    }
    items.push(Annotation::{
      id,
      chapter_path,
      block_path,
      start_offset,
      end_offset,
      color,
      note,
      created,
    })
    i = i + 1
  }
  let next_serial = match @jsonio.obj_get(root, "next_id") {
    Some(v) =>
      match @jsonio.as_int(v) {
        Some(n) => if n > 0 { n } else { 1 }
        None => return Err("$.next_id 必须是整数")
      }
    None => 1
  }
  Ok(Store::{ book_key, items, next_serial, })
}
