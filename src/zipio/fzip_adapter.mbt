/// fzip 适配器：真实 ZIP（.epub / .cbz）解压入口。
///
/// 本文件是整棵树里**唯一**调用 `@fzip` 的地方。解压实现被收敛在这里，
/// `zipio.mbt` 的 `entries_to_archive` 与内核其余部分都不依赖 fzip 的细节，
/// 因此换解压后端只需替换本文件。
///
/// ## 为什么输入是 `Bytes`
///
/// `@fs.read_file_to_bytes` 返回 `Bytes`；fzip 的 `unzip_sync` 吃
/// `FixedArray[Byte]`。二者内存布局相同，这里用逐字节拷贝转换，
/// 不依赖 `%identity` 这类 unsafe 桥接。
///
/// ## 文本 / 二进制
///
/// EPUB 的 XHTML / CSS / OPF / NCX 是文本，图片与字体是二进制。
/// 按条目名后缀判定：文本条目 UTF-8 解码后进入 `Archive`；
/// 二进制条目只记录名字与字节数（避免有损解码），供宿主另行处理。

///|
/// 把文件字节转成 fzip 输入。逐字节显式拷贝，四端行为一致。
fn bytes_to_fixed(b : Bytes) -> FixedArray[Byte] {
  let n = b.length()
  let out = FixedArray::make(n, b'\x00')
  let mut i = 0
  while i < n {
    out[i] = b[i]
    i = i + 1
  }
  out
}

///|
/// `FixedArray[Byte]` 转 `Array[Int32]`（字节值 0..255），供 `@util.utf8_decode`。
fn fixed_to_ints(b : FixedArray[Byte]) -> Array[Int32] {
  let out : Array[Int32] = []
  let n = b.length()
  let mut i = 0
  while i < n {
    out.push(b[i].to_int())
    i = i + 1
  }
  out
}

///|
/// 二进制判定只看**字节本身**（NUL / UTF-8 可解码性），不看扩展名、
/// 更不看开头 1 KiB 有没有标记字符。合法 CSS 可以长达 1 KiB 的版权注释，
/// XHTML 可以前导大量空行，manifest 声明的 XHTML 也可以叫 `.jpg`（A3）。
fn has_nul(bytes : Array[Int32]) -> Bool {
  for b in bytes {
    if b == 0 {
      return true
    }
  }
  false
}

///|
/// UTF-16 的文本必然含 NUL 字节，不能用 NUL 把它判成二进制。
fn has_utf16_bom(bytes : Array[Int32]) -> Bool {
  bytes.length() >= 2 &&
  (
    (bytes[0] == 0xff && bytes[1] == 0xfe) ||
    (bytes[0] == 0xfe && bytes[1] == 0xff)
  )
}

///|
fn le16(d : FixedArray[Byte], i : Int32) -> Int32 {
  // ZIP APPNOTE：所有多字节整数都是小端。旧实现按大端读，
  // 使 mimetype 的文件名长度与 UTF-8 标志位都被错读（E01）。
  d[i].to_int() | (d[i + 1].to_int() << 8)
}

///|
fn le32(d : FixedArray[Byte], i : Int32) -> Int32 {
  // 用位移而非乘法：0xff << 24 会越过 Int32 正数范围，乘法在 debug 下 panic。
  // 最高字节为 0x80..0xff 时结果自然是负数，正好用于识别 ZIP64 哨兵。
  d[i].to_int() |
  (d[i + 1].to_int() << 8) |
  (d[i + 2].to_int() << 16) |
  (d[i + 3].to_int() << 24)
}

///|
/// 按 BOM 与内容把条目字节解码成文本：UTF-8 BOM 剥掉；UTF-16 LE/BE
/// 按字节序解码（EPUB 允许 UTF-16 的 OPF/CSS）；其余按 UTF-8。
fn decode_text_bytes(bytes : Array[Int32]) -> Result[String, String] {
  let n = bytes.length()
  if n >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf {
    return @util.utf8_decode(slice_ints(bytes, 3, n))
  }
  if n >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe {
    return @util.utf16_decode(slice_ints(bytes, 2, n), true)
  }
  if n >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff {
    return @util.utf16_decode(slice_ints(bytes, 2, n), false)
  }
  @util.utf8_decode(bytes)
}

///|
fn slice_ints(xs : Array[Int32], from : Int32, to : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  let mut i = from
  while i < to && i < xs.length() {
    out.push(xs[i])
    i = i + 1
  }
  out
}

///|
/// 中央目录里每个条目的 UTF-8 标志位（bit 11），顺序与 `unzip_sync` 一致。
/// fzip 只返回名字与内容，不返回标志位；按原始名字解码一次必须知道它（A4）。
fn utf8_flags(d : FixedArray[Byte]) -> Array[Bool] {
  let out : Array[Bool] = []
  let n = d.length()
  if n < 22 {
    return out
  }
  let floor = if n > 65557 { n - 65557 } else { 0 }
  let mut eocd = -1
  let mut i = n - 22
  while i >= floor {
    if d[i].to_int() == 0x50 &&
      d[i + 1].to_int() == 0x4b &&
      d[i + 2].to_int() == 0x05 &&
      d[i + 3].to_int() == 0x06 {
      eocd = i
      break
    }
    i = i - 1
  }
  if eocd < 0 {
    return out
  }
  if eocd + 22 > n {
    return out
  }
  let entries = le16(d, eocd + 10)
  let mut o = le32(d, eocd + 16)
  // ZIP64 的哨兵值按 Int32 解读会是负数；本函数只用于读标志位，
  // 遇到哨兵直接放弃，不能拿负下标去索引字节数组。
  if o < 0 {
    return out
  }
  let mut k = 0
  while k < entries && o >= 0 && o + 46 <= n {
    if d[o].to_int() != 0x50 ||
      d[o + 1].to_int() != 0x4b ||
      d[o + 2].to_int() != 0x01 ||
      d[o + 3].to_int() != 0x02 {
      break
    }
    out.push((le16(d, o + 8) & 2048) != 0)
    o = o + 46 + le16(d, o + 28) + le16(d, o + 30) + le16(d, o + 32)
    k = k + 1
  }
  out
}

///|
/// mimetype 必须是**第一个本地头**、STORED、内容精确为 `application/epub+zip`。
/// 中央目录顺序是对的，但不能替代物理顺序（A8）。
fn mimetype_warning(d : FixedArray[Byte]) -> String? {
  let n = d.length()
  if n < 30 ||
    d[0].to_int() != 0x50 ||
    d[1].to_int() != 0x4b ||
    d[2].to_int() != 0x03 ||
    d[3].to_int() != 0x04 {
    return Some(
      "首个本地 ZIP 头不是文件头，无法确认 mimetype 位置",
    )
  }
  let name_len = le16(d, 26)
  if 30 + name_len > n {
    return Some("首个本地 ZIP 头的文件名越界")
  }
  let name : Array[Int32] = []
  let mut i = 0
  while i < name_len {
    name.push(d[30 + i].to_int())
    i = i + 1
  }
  let want = @util.utf8_encode("mimetype")
  if name != want {
    return Some(
      "第一个本地 ZIP 头是 '" +
      @util.utf8_decode(name).unwrap_or("?") +
      "'，不是 mimetype",
    )
  }
  if le16(d, 8) != 0 {
    return Some(
      "mimetype 必须 STORED 存放，实际 compression method=" +
      le16(d, 8).to_string(),
    )
  }
  None
}

///|
/// 修复文件名：ZIP 通用标志位 11 未置位时 fzip 会按 Latin-1 解码 UTF-8 名字，
/// 得到 `é›ª` 这类乱码。这里尝试还原字节并按 UTF-8 重解。
fn fix_name(name : String) -> String {
  match @util.latin1_to_utf8_name(name) {
    Some(v) => v
    None => name
  }
}

///|
/// 从 `.epub` / `.cbz` 的原始字节得到 `ZipReport`。
///
/// 解压顺序沿用 fzip 返回的中央目录顺序，EPUB 的 `mimetype` 首位判定
/// 因此成立。`FzipError` 被转换为前缀统一的 String 错误。
pub fn open_archive_from_bytes(
  name : String,
  raw : Bytes,
  budget_bytes : Int32,
) -> Result[ZipReport, String] {
  // E12：预算参数必须在任何解压分配**之前**核验。旧实现等 fzip 解完、
  // 结果被逐字节拷贝并解码后才检查，调用方传入的小预算根本约束不到
  // 解压过程中的内存分配。
  if budget_bytes <= 0 {
    return Err(
      "解压预算必须为正，实际 " +
      budget_bytes.to_string() +
      " 字节",
    )
  }
  let data = bytes_to_fixed(raw)
  // fzip 0.8.8 的 UnzipOptions 只暴露 CRC 校验，不能传额度；
  // 但 unzip_list 只读中央目录，可以在真正分配输出缓冲之前按声明的
  // 解压后大小执行聚合上限。ZIP64 哨兵为负数时按未知大小跳过，
  // 保留 fzip 自身的压缩比与总量防线。
  let infos = @fzip.unzip_list(data) catch {
    @fzip.FzipError(message~, ..) => return Err(adapter_error("fzip", message))
  }
  let mut declared = 0
  for info in infos {
    if info.original_size > 0 {
      declared = declared + info.original_size
      if declared > budget_bytes {
        return Err(
          "归档声明的解压后总量 " +
          declared.to_string() +
          " 字节超出预算 " +
          budget_bytes.to_string() +
          "（条目 '" +
          info.name +
          "'），已在实际解包前拒绝；确需打开请显式提高 budget_bytes",
        )
      }
    }
  }
  let unzipped = @fzip.unzip_sync(data) catch {
    @fzip.FzipError(message~, ..) => return Err(adapter_error("fzip", message))
  }
  let entries : Array[DecodedEntry] = []
  let flags = utf8_flags(data)
  let mut idx = 0
  for (raw_name, content) in unzipped {
    // 标志位 11 已置时 fzip 已按 UTF-8 解出名字，不能再 Latin-1 往返一次。
    let entry_name = if idx < flags.length() && flags[idx] {
      raw_name
    } else {
      fix_name(raw_name)
    }
    let bytes = fixed_to_ints(content)
    let text = if entry_name == "mimetype" {
      match @util.utf8_decode(bytes) {
        Ok(t) => Some(t)
        Err(_) => None
      }
    } else {
      match decode_text_bytes(bytes) {
        Ok(t) =>
          if has_nul(bytes) && !has_utf16_bom(bytes) {
            None
          } else {
            Some(t)
          }
        Err(_) => None
      }
    }
    match text {
      Some(t) => entries.push(text_entry_bytes(entry_name, t, bytes))
      None => entries.push(binary_entry(entry_name, bytes))
    }
    idx = idx + 1
  }
  match entries_to_archive(name, entries, budget_bytes) {
    Err(msg) => Err(adapter_error("fzip", msg))
    Ok(res) => {
      let r = res
      match mimetype_warning(data) {
        Some(w) => r.warnings.push("mimetype 检查：" + w)
        None => ()
      }
      // 精确字节串：末尾多一个换行也是违规，不能靠 trim 放过。
      for m in r.archive.raw {
        if m.0 == "mimetype" && m.1 != @util.utf8_encode("application/epub+zip") {
          r.warnings.push(
            "mimetype 内容必须精确为 application/epub+zip（不接受尾部空白）",
          )
        }
      }
      Ok(r)
    }
  }
}

///|
/// 从文件字节打开 EPUB：`zipio` -> `core` 的完整入口由宿主把结果交给
/// `@core.open_book`。这里只负责解压与归类，保持层职责单一。
pub fn open_epub_bytes(
  name : String,
  raw : Bytes,
  budget_bytes : Int32,
) -> Result[ZipReport, String] {
  open_archive_from_bytes(name, raw, budget_bytes)
}
