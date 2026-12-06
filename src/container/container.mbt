/// 归档抽象。
///
/// 要求容器层用 `hustcer/fzip`，同时 接口要求「容器层做成 trait，
/// 可替换为其他实现」。本仓库用**数据而非 trait** 表达这层抽象：
///
/// `Archive` 就是一个「有序条目表」（名字 -> 文本内容）。
/// 无论是 fzip 解出来的 ZIP、MemoryArchive 构造的测试语料，还是宿主直接
/// 传进来的目录树，落到这里都是同一种形状。这样：
/// - 容器层与解压实现彻底解耦，`moon test` 无需任何外部依赖即可跑；
/// - `derive(Eq)` 让 「三端输出逐字节一致」可以直接用结构相等断言；
/// - 唯一需要外部依赖的解压细节被隔离在 `src/zipio` 一个包里。
///
/// **边界**：`Archive` 只承载**文本**条目（XHTML / CSS / OPF / NCX / JSON）。
/// 图片与字体等二进制资源由 `zipio` 提供 `read_bytes`，交给渲染后端或宿主，
/// 不在内核里以 String 传递（避免 UTF-8 有损解码）。见 docs/ARCHITECTURE.md。

///|
/// 归档条目摘要。`byte_len` 是内容的 UTF-8 字节数，用于 zip-bomb 预算核对。
#derive(Debug, Eq)
pub(all) struct EntryInfo {
  name : String
  byte_len : Int32
}

///|
/// 有序条目表。条目顺序**有语义**：EPUB 要求 `mimetype` 是第一个条目。
///
/// `items` 只装文本条目；`binaries` 装图片 / 字体 / 音频等原始字节
/// （0..255 的 Int32 数组，四端一致）。两者分开是为了让内核的文本模型
/// 保持 String，同时宿主仍能通过 `read_bytes` 拿到真正的资源字节。
#derive(Debug, Eq)
pub(all) struct Archive {
  name : String
  items : Array[(String, String)]
  binaries : Array[(String, Array[Int32])]
  /// 每个条目的**原始解包字节**（文本条目也保留）。UTF-16 OPF 的字节
  /// 不能被 `read_bytes` 按 UTF-8 重新编码后交给宿主（N1）。
  raw : Array[(String, Array[Int32])]
}

///|
pub fn archive(name : String, items : Array[(String, String)]) -> Archive {
  let raw : Array[(String, Array[Int32])] = []
  for kv in items {
    raw.push((kv.0, @util.utf8_encode(kv.1)))
  }
  Archive::{ name, items, binaries: [], raw, }
}

///|
pub fn archive_with_binaries(
  name : String,
  items : Array[(String, String)],
  binaries : Array[(String, Array[Int32])],
) -> Archive {
  let raw : Array[(String, Array[Int32])] = []
  for kv in items {
    raw.push((kv.0, @util.utf8_encode(kv.1)))
  }
  for kv in binaries {
    raw.push(kv)
  }
  Archive::{ name, items, binaries, raw, }
}

///|
/// 读取文本条目。不存在时返回带归档名的错误，不 panic（验收项）。
pub fn read(a : Archive, name : String) -> Result[String, String] {
  match find_index(a, name) {
    Some(i) => Ok(a.items[i].1)
    None => Err("归档 '" + a.name + "' 中不存在条目 '" + name + "'")
  }
}

///|
pub fn find_index(a : Archive, name : String) -> Int32? {
  let mut found : Int32? = None
  let mut i = 0
  while i < a.items.length() {
    if a.items[i].0 == name {
      found = Some(i)
      break
    }
    i = i + 1
  }
  found
}

///|
pub fn has(a : Archive, name : String) -> Bool {
  // E10/E11：存在性必须覆盖二进制条目。旧实现只查文本 items，
  // 字体混淆资源在根目录明明存在却被判不存在，错误指向 OPF 子目录。
  match find_any_index(a, name) {
    Some(_) => true
    None => false
  }
}

///|
/// 跨文本与二进制的统一名称索引。返回值前半段是 `items` 下标，
/// 后半段（偏移 items.length()）是 `binaries` 下标（E11）。
fn find_any_index(a : Archive, name : String) -> Int32? {
  match find_index(a, name) {
    Some(i) => Some(i)
    None => {
      let mut i = 0
      while i < a.binaries.length() {
        if a.binaries[i].0 == name {
          return Some(a.items.length() + i)
        }
        i = i + 1
      }
      None
    }
  }
}

///|
pub fn names(a : Archive) -> Array[String] {
  let out : Array[String] = []
  for kv in a.items {
    out.push(kv.0)
  }
  out
}

///|
/// 全部条目名：文本在前、二进制在后，各自保持归档顺序。
/// 需要枚举「书里到底有哪些文件」（如漫画页图）时用它，而不是 `names`。
pub fn all_names(a : Archive) -> Array[String] {
  let out = names(a)
  for kv in a.binaries {
    out.push(kv.0)
  }
  out
}

///|
/// 读取任意条目的原始字节。文本条目按 UTF-8 重新编码为字节，
/// 二进制条目直接返回归档时保存的字节。找不到时返回带归档名的错误。
pub fn read_bytes(a : Archive, name : String) -> Result[Array[Int32], String] {
  // 原始字节优先：文本条目可能是 UTF-16，重新按 UTF-8 编码就不是原书内容。
  for kv in a.raw {
    if kv.0 == name {
      return Ok(kv.1)
    }
  }
  match find_any_index(a, name) {
    Some(i) =>
      if i < a.items.length() {
        Ok(@util.utf8_encode(a.items[i].1))
      } else {
        Ok(a.binaries[i - a.items.length()].1)
      }
    None => Err("归档 '" + a.name + "' 中不存在条目 '" + name + "'")
  }
}

///|
/// `read_bytes` 的便捷判定：条目存在且能取到字节。
pub fn has_bytes(a : Archive, name : String) -> Bool {
  match read_bytes(a, name) {
    Ok(_) => true
    Err(_) => false
  }
}

///|
/// 条目总数。OCF-03：二进制条目同样是归档条目，旧实现只数 `items`，
/// 纯图片书 / 字体混淆书的统计口径偏低。
pub fn entry_count(a : Archive) -> Int32 {
  a.items.length() + a.binaries.length()
}

///|
pub fn entries(a : Archive) -> Array[EntryInfo] {
  let out : Array[EntryInfo] = []
  for kv in a.items {
    out.push(EntryInfo::{ name: kv.0, byte_len: @util.utf8_len(kv.1), })
  }
  for kv in a.binaries {
    out.push(EntryInfo::{ name: kv.0, byte_len: kv.1.length(), })
  }
  out
}

///|
pub fn total_bytes(a : Archive) -> Int32 {
  let mut n = 0
  for e in entries(a) {
    n = n + e.byte_len
  }
  n
}

///|
/// EPUB 规范硬性要求：`mimetype` 必须是第一个条目。读取侧据此做一致性告警。
pub fn mimetype_is_first(a : Archive) -> Bool {
  a.items.length() > 0 && a.items[0].0 == "mimetype"
}

///| 构造期校验：条目名安全性、重名、总量预算。

///| 返回（清洗后的归档, 告警列表）。**不报错**——真实语料脏（已知风险），

///|
/// 降级 + 告警是  的出口条件之一。
pub fn build_checked(
  name : String,
  items : Array[(String, String)],
  budget_bytes : Int32,
) -> (Archive, Array[String], Bool) {
  build_checked_with_binaries(name, items, [], budget_bytes)
}

///|
/// 同时收纳文本与二进制条目的构造入口。二进制条目同样做路径安全与重名检查，
/// 并计入同一份输出预算——否则「只数文本」会让纯图片书绕过 zip-bomb 防线。
///
/// 第三个返回值是**是否因预算截断**（A7）：调用方不得把 `truncated = true`
/// 的归档当成完整归档交给普通成功路径——缺章属于内容丢失，不是降级。
pub fn build_checked_with_binaries(
  name : String,
  items : Array[(String, String)],
  binaries : Array[(String, Array[Int32])],
  budget_bytes : Int32,
) -> (Archive, Array[String], Bool) {
  build_checked_with_raw(name, items, binaries, [], budget_bytes)
}

///|
/// 与 `build_checked_with_binaries` 相同，但文本条目也带上原始解包字节。
/// 预算按**真实字节数**计，而不是重新编码后的 UTF-8 长度（N1）。
pub fn build_checked_with_raw(
  name : String,
  items : Array[(String, String)],
  binaries : Array[(String, Array[Int32])],
  raw_items : Array[(String, Array[Int32])],
  budget_bytes : Int32,
) -> (Archive, Array[String], Bool) {
  let warnings : Array[String] = []
  let kept : Array[(String, String)] = []
  let kept_bin : Array[(String, Array[Int32])] = []
  let kept_raw : Array[(String, Array[Int32])] = []
  // OCF-03：增量名称表。旧实现每查一次重名就调用
  // `archive_with_binaries(name, kept, kept_bin)`，把已入库的全部文本重新
  // utf8_encode 一遍，时间与分配呈平方级增长（大图集 / 多章节书打开明显变慢）。
  let seen : Array[String] = []
  let mut total = 0
  let mut truncated = false
  for kv in items {
    if @util.zip_path_is_unsafe(kv.0) {
      warnings.push("拒绝不安全条目名 '" + kv.0 + "'")
      continue
    }
    match seen_index(seen, kv.0) {
      Some(_) => warnings.push("重复条目名 '" + kv.0 + "'，保留首个")
      None => {
        seen.push(kv.0)
        let raw_bytes = raw_bytes_of(raw_items, kv.0, @util.utf8_encode(kv.1))
        let l = raw_bytes.length()
        if budget_bytes > 0 && total + l > budget_bytes {
          warnings.push(
            "输出总量超出预算 " +
            budget_bytes.to_string() +
            " 字节，在 '" +
            kv.0 +
            "' 处截断，归档不完整",
          )
          truncated = true
          break
        }
        total = total + l
        kept.push((kv.0, kv.1))
        kept_raw.push((kv.0, raw_bytes))
      }
    }
  }
  for kv in binaries {
    if @util.zip_path_is_unsafe(kv.0) {
      warnings.push("拒绝不安全条目名 '" + kv.0 + "'")
      continue
    }
    match seen_index(seen, kv.0) {
      Some(_) => warnings.push("重复条目名 '" + kv.0 + "'，保留首个")
      None => {
        seen.push(kv.0)
        let l = kv.1.length()
        if budget_bytes > 0 && total + l > budget_bytes {
          warnings.push(
            "输出总量超出预算 " +
            budget_bytes.to_string() +
            " 字节，在 '" +
            kv.0 +
            "' 处截断，归档不完整",
          )
          truncated = true
          break
        }
        total = total + l
        kept_bin.push((kv.0, kv.1))
        kept_raw.push(kv)
      }
    }
  }
  (
    Archive::{ name, items: kept, binaries: kept_bin, raw: kept_raw, },
    warnings,
    truncated,
  )
}

///|
/// 增量名称表里的线性查找（OCF-03）。只比较名字，不构造归档、不重新编码。
fn seen_index(seen : Array[String], name : String) -> Int32? {
  let mut i = 0
  while i < seen.length() {
    if seen[i] == name {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
fn raw_bytes_of(
  raw_items : Array[(String, Array[Int32])],
  name : String,
  fallback : Array[Int32],
) -> Array[Int32] {
  for kv in raw_items {
    if kv.0 == name {
      return kv.1
    }
  }
  fallback
}

///|
/// 测试与 fixture 用的便捷构造：跳过校验，直接成归档。
pub fn memory_archive(items : Array[(String, String)]) -> Archive {
  archive("memory", items)
}

///|
/// 按自然序排序条目名（漫画页序用；见 src/comic）。
pub fn names_natural_sorted(a : Archive) -> Array[String] {
  let out = names(a)
  sort_natural(out)
  out
}

///| 稳定的自然序插入排序。条目数量级为「一本书的页面数」，

///|
/// 用插入排序换取零依赖与可预测行为（三端一致，）。
pub fn sort_natural(arr : Array[String]) -> Unit {
  let n = arr.length()
  let mut i = 1
  while i < n {
    let key = arr[i]
    let mut j = i - 1
    while j >= 0 && @util.natural_cmp(arr[j], key) == @util.Greater {
      arr[j + 1] = arr[j]
      j = j - 1
    }
    arr[j + 1] = key
    i = i + 1
  }
}
