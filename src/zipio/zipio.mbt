/// ZIP 接入层。
///
/// 解压实现用 `hustcer/fzip`，但调用面被收敛到**唯一**一个文件
/// `fzip_adapter.mbt`；本文件保持纯函数，不感知 fzip 的细节。二者分工：
///
/// 1. `fzip_adapter.mbt`：把文件字节交给 `@fzip.unzip_sync`，按名字分类文本 /
///    二进制，UTF-8 解码文本条目，得到 `Array[DecodedEntry]`。
/// 2. `entries_to_archive`（本文件）：**纯函数**，把「已解码的条目列表」变成
///    `Archive`，包含 zip-bomb 预算、路径安全、重名与顺序告警。
///
/// 这样做的收益：
/// - fzip 换实现（`CAIMEOX/zipper`、系统 zlib、宿主直传目录）只需替换适配器一个文件；
/// - 归档归纳逻辑可独立单测，四端行为一致。
///
/// ## 已知约束
///
/// - EPUB 要求 `mimetype` 是第一个条目且 **STORED**；fzip 的 `ZipEntryOptions.level`
///   对所有条目统一生效，因此**写 EPUB** 需要专门构造首条目。
///   本项目首发只读，写入路径另立项目。
/// - 二进制条目（图片、字体）**不经过** `Archive` 的 String 通道，避免 UTF-8
///   有损解码；由宿主用 `mizchi/image-mbt` 解码后交给渲染后端。

///|
/// 已知的 fzip 版本。
pub const FZIP_VERSION = "0.8.8"

///|
/// 一个已解码条目的中间表示。`text` 为 None 表示二进制内容；
/// `bytes` 保存原始字节，供 `Archive.read_bytes` 与漫画/图片资源使用。
#derive(Debug, Eq)
pub(all) struct DecodedEntry {
  name : String
  byte_len : Int32
  text : String?
  bytes : Array[Int32]
}

///|
pub fn text_entry(name : String, content : String) -> DecodedEntry {
  text_entry_bytes(name, content, @util.utf8_encode(content))
}

///|
/// 文本条目连同**原始解包字节**一起保存：UTF-16 的 OPF 不能按 UTF-8
/// 重新编码后交给 `read_bytes`（N1）。
pub fn text_entry_bytes(
  name : String,
  content : String,
  bytes : Array[Int32],
) -> DecodedEntry {
  DecodedEntry::{ name, byte_len: bytes.length(), text: Some(content), bytes, }
}

///|
pub fn binary_entry(name : String, bytes : Array[Int32]) -> DecodedEntry {
  DecodedEntry::{ name, byte_len: bytes.length(), text: None, bytes, }
}

///|
#derive(Debug, Eq)
pub(all) struct ZipReport {
  archive : @container.Archive
  /// 文本条目名，顺序与归档中央目录一致。
  text_names : Array[String]
  /// 二进制条目名（图片/字体）。
  binary_names : Array[String]
  /// 被拒条目与降级说明。
  warnings : Array[String]
  /// 解压后总字节数，用于对照 zip-bomb 预算。
  total_bytes : Int32
}

///| 默认解压预算：64 MiB。fzip 自身按压缩比（>1000×）拦截，这里再加一道

///|
/// **输出总量**上限，双保险。
pub const DEFAULT_BUDGET_BYTES = 67108864

///|
/// 把已解码条目整理成 `Archive` + 报告。**纯函数，无外部依赖。**
pub fn entries_to_archive(
  name : String,
  entries : Array[DecodedEntry],
  budget_bytes : Int32,
) -> Result[ZipReport, String] {
  if budget_bytes <= 0 {
    return Err("解压预算必须为正，实际 " + budget_bytes.to_string())
  }
  let text_items : Array[(String, String)] = []
  let binary_items : Array[(String, Array[Int32])] = []
  let raw_items : Array[(String, Array[Int32])] = []
  let binary_names : Array[String] = []
  let warnings : Array[String] = []
  // S2：用「剩余额度」累加，而不是 `total = total + e.byte_len`。
  // 后者在总和越过 2^31 时回绕成负数，`total > budget` 恒假，64 MiB
  // 预算被静默跳过；两个非负数相减则永不回绕。
  let mut left = budget_bytes
  for e in entries {
    if e.byte_len < 0 {
      return Err("条目 '" + e.name + "' 长度为负，解压结果不可信")
    }
    if e.byte_len > left {
      // A7：过去这里是 `break` —— 归档只剩前半本，调用方却拿到 Ok，
      // 于是「第一章能读、第二章没了」被当成正常打开。缺章不是降级，
      // 是内容丢失，只能整体失败，让宿主显式提高预算后重来。
      let used = budget_bytes - left
      return Err(
        "解压后累计 " +
        used.to_string() +
        " 字节，加上条目 '" +
        e.name +
        "' 的 " +
        e.byte_len.to_string() +
        " 字节后超出预算 " +
        budget_bytes.to_string() +
        "（在条目 '" +
        e.name +
        "' 处超限）。继续只会得到缺章的半本书，因此整体拒绝；" +
        "确需打开请显式提高 budget_bytes（内核默认 " +
        DEFAULT_BUDGET_BYTES.to_string() +
        " 字节）",
      )
    }
    left = left - e.byte_len
    match e.text {
      Some(t) => {
        text_items.push((e.name, t))
        raw_items.push((e.name, e.bytes))
      }
      None => {
        binary_names.push(e.name)
        binary_items.push((e.name, e.bytes))
      }
    }
  }
  let (a, cw, cut) = @container.build_checked_with_raw(
    name, text_items, binary_items, raw_items, budget_bytes,
  )
  if cut {
    // 这一层已经按同一份预算逐条累加过，正常不会走到这里；留一道
    // 「谁也不知道为什么」的兜底，宁可整体失败也不交出半本书。
    return Err(
      "归档在构造期因预算截断，内容不完整（预算是 " +
      budget_bytes.to_string() +
      " 字节）",
    )
  }
  for w in cw {
    warnings.push(w)
  }
  if a.items.length() > 0 && a.items[0].0 != "mimetype" {
    if @container.has(a, "mimetype") {
      warnings.push(
        "mimetype 存在但不在首位（违反 EPUB 规范，读取侧容忍）",
      )
    }
  }
  // A8：只看条目名不够——内容换成 text/plain 也必须能察觉。
  match @container.read(a, "mimetype") {
    Ok(v) =>
      if @util.trim(v) != "application/epub+zip" {
        warnings.push(
          "mimetype 内容应为 'application/epub+zip'，实际是 '" +
          @util.trim(v) +
          "'",
        )
      }
    Err(_) => ()
  }
  Ok(ZipReport::{
    archive: a,
    text_names: @container.names(a),
    binary_names,
    warnings,
    total_bytes: budget_bytes - left,
  })
}

///|
/// 供 `fzip_adapter` 使用的统一错误前缀，保证不同解压后端的报错文案一致。
pub fn adapter_error(backend : String, detail : String) -> String {
  backend +
  " 解压失败：" +
  detail +
  "（接入点：src/zipio/fzip_adapter.mbt）"
}
