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
/// 归档条目数上限。EPUB 真实书目远少于此值；更重要的是防止「百万个
/// 零字节条目」把条目表撑爆——零字节不占解压预算，但会占内存与目录扫描。
const MAX_ZIP_ENTRIES : Int32 = 10000

///|
/// 解压前对中央目录声明的压缩比上限（与 fzip 自身一致的数量级）。
/// 声明大小攻击者可控，因此不能只信 `uncompressed_size` 本身。
const MAX_DECLARED_RATIO : Int32 = 1000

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
/// 无 BOM 的 UTF-16 探测（OCF-02）：返回 0=不是，1=LE，2=BE。
///
/// UTF-16LE 的 ASCII 字符是 `[byte, 0x00]`（NUL 落在奇数位），UTF-16BE 是
/// `[0x00, byte]`（NUL 落在偶数位）。要求一侧 NUL 明显占优且另一侧为零，
/// 避免把普通二进制误判成文本。
fn utf16_endian_guess(bytes : Array[Int32]) -> Int32 {
  let n = bytes.length()
  if n < 4 {
    return 0
  }
  let mut even_nul = 0
  let mut odd_nul = 0
  let mut i = 0
  while i < n {
    if bytes[i] == 0 {
      if i % 2 == 0 {
        even_nul = even_nul + 1
      } else {
        odd_nul = odd_nul + 1
      }
    }
    i = i + 1
  }
  let half = n / 2
  if odd_nul * 2 > half && even_nul == 0 {
    return 1
  }
  if even_nul * 2 > half && odd_nul == 0 {
    return 2
  }
  0
}

///|
/// Windows-1252 的 0x80–0x9F 区间；未定义码位按 Latin-1 保留。
fn cp1252_char(b : Int32) -> Char? {
  let cp = match b {
    0x80 => 0x20ac
    0x82 => 0x201a
    0x83 => 0x0192
    0x84 => 0x201e
    0x85 => 0x2026
    0x86 => 0x2020
    0x87 => 0x2021
    0x88 => 0x02c6
    0x89 => 0x2030
    0x8a => 0x0160
    0x8b => 0x2039
    0x8c => 0x0152
    0x8e => 0x017d
    0x91 => 0x2018
    0x92 => 0x2019
    0x93 => 0x201c
    0x94 => 0x201d
    0x95 => 0x2022
    0x96 => 0x2013
    0x97 => 0x2014
    0x98 => 0x02dc
    0x99 => 0x2122
    0x9a => 0x0161
    0x9b => 0x203a
    0x9c => 0x0153
    0x9e => 0x017e
    0x9f => 0x0178
    _ => b
  }
  @util.codepoint_to_char(cp)
}

///|
/// 单字节编码兜底（ISO-8859-1 / Windows-1252）。字节越界返回 None。
fn latin1_fallback(bytes : Array[Int32]) -> String? {
  let out : Array[Char] = []
  for b in bytes {
    if b < 0 || b > 0xff {
      return None
    }
    let c = if b >= 0x80 && b <= 0x9f {
      cp1252_char(b)
    } else {
      @util.codepoint_to_char(b)
    }
    match c {
      Some(ch) => out.push(ch)
      None => return None
    }
  }
  Some(@util.from_chars(out))
}

///|
/// 条目名是否属于文本类资源：只有这类条目才允许非 UTF-8 兜底解码，
/// 否则二进制图片 / 字体会被误当成文本（OCF-02）。
fn is_text_like_name(name : String) -> Bool {
  let lower = @util.ascii_lower(name)
  @util.ends_with(lower, ".xhtml") ||
  @util.ends_with(lower, ".html") ||
  @util.ends_with(lower, ".htm") ||
  @util.ends_with(lower, ".xml") ||
  @util.ends_with(lower, ".opf") ||
  @util.ends_with(lower, ".ncx") ||
  @util.ends_with(lower, ".css") ||
  @util.ends_with(lower, ".js") ||
  @util.ends_with(lower, ".json") ||
  @util.ends_with(lower, ".txt") ||
  @util.ends_with(lower, ".smil") ||
  @util.ends_with(lower, ".svg")
}

///|
/// 从 XML 声明里读 encoding。多字节码表只在声明存在时使用，避免把普通
/// UTF-8 或二进制条目误判成 Shift_JIS / GBK（OCF-02）。
fn declared_encoding(bytes : Array[Int32], name : String) -> String {
  if !is_text_like_name(name) {
    return ""
  }
  let n = if bytes.length() < 512 { bytes.length() } else { 512 }
  let chars : Array[Char] = []
  let mut i = 0
  while i < n {
    let b = bytes[i]
    if b >= 0x20 && b < 0x7f {
      match @util.codepoint_to_char(b) {
        Some(c) => chars.push(c)
        None => chars.push(' ')
      }
    } else {
      chars.push(' ')
    }
    i = i + 1
  }
  let prefix = @util.ascii_lower(@util.from_chars(chars))
  match @util.index_of(prefix, "encoding") {
    None => ""
    Some(pos) => {
      let all = @util.to_chars(prefix)
      let mut k = pos + 8
      while k < all.length() &&
            (all[k] == ' ' || all[k] == '\t' || all[k] == '\n') {
        k = k + 1
      }
      if k >= all.length() || all[k] != '=' {
        return ""
      }
      k = k + 1
      while k < all.length() &&
            (all[k] == ' ' || all[k] == '\t' || all[k] == '\n') {
        k = k + 1
      }
      if k >= all.length() {
        return ""
      }
      let quote = all[k]
      if quote == '"' || quote == '\'' {
        k = k + 1
        let start = k
        while k < all.length() && all[k] != quote {
          k = k + 1
        }
        @util.from_chars(@util.slice_chars(all, start, k))
      } else {
        let start = k
        while k < all.length() &&
              (
                (all[k] >= 'a' && all[k] <= 'z') ||
                (all[k] >= '0' && all[k] <= '9') ||
                all[k] == '-' ||
                all[k] == '_' ||
                all[k] == '.'
              ) {
          k = k + 1
        }
        @util.from_chars(@util.slice_chars(all, start, k))
      }
    }
  }
}

///|
/// 按 BOM、XML 声明与内容把条目字节解码成文本：UTF-8 BOM 剥掉；UTF-16
/// LE/BE 按字节序解码；Shift_JIS / GBK 按 XML 声明选码表；其余按 UTF-8。
///
/// OCF-02：无 BOM 的 UTF-16 与 ISO-8859-1 / Windows-1252 的合法旧书资源
/// 以前会因 `utf8_decode` 失败或 `has_nul` 被归入 `Archive.binaries`，
/// 内核读不到它们。
fn decode_text_bytes(
  bytes : Array[Int32],
  name : String,
) -> Result[String, String] {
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
  let guess = utf16_endian_guess(bytes)
  if guess == 1 {
    return @util.utf16_decode(bytes, true)
  }
  if guess == 2 {
    return @util.utf16_decode(bytes, false)
  }
  let enc = declared_encoding(bytes, name)
  if enc == "shift_jis" ||
    enc == "sjis" ||
    enc == "windows-31j" ||
    enc == "x-sjis" {
    return decode_shift_jis(bytes)
  }
  if enc == "gbk" || enc == "gb2312" || enc == "gb18030" || enc == "x-gbk" {
    return decode_gbk(bytes)
  }
  match @util.utf8_decode(bytes) {
    Ok(v) => Ok(v)
    Err(e) =>
      if is_text_like_name(name) {
        match latin1_fallback(bytes) {
          Some(v) => Ok(v)
          None => Err(e)
        }
      } else {
        Err(e)
      }
  }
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
/// 找到 EOCD。ZIP 注释最长 65535 字节，加上 EOCD 自身 22 字节。
fn find_eocd(d : FixedArray[Byte]) -> Int32 {
  let n = d.length()
  if n < 22 {
    return -1
  }
  let floor = if n > 65557 { n - 65557 } else { 0 }
  let mut i = n - 22
  while i >= floor {
    if d[i].to_int() == 0x50 &&
      d[i + 1].to_int() == 0x4b &&
      d[i + 2].to_int() == 0x05 &&
      d[i + 3].to_int() == 0x06 {
      return i
    }
    i = i - 1
  }
  -1
}

///|
/// 中央目录条目名按 Latin-1 还原（bit 11 未置位时 fzip 的解码路径）。
fn latin1_name(bytes : Array[Int32]) -> String {
  let out : Array[Char] = []
  for b in bytes {
    match @util.codepoint_to_char(b) {
      Some(c) => out.push(c)
      None => out.push('?')
    }
  }
  @util.from_chars(out)
}

///|
/// 中央目录解码名：bit 11 置位时按 UTF-8，否则沿用 A4 的 Latin-1 往返修正。
fn central_name(bytes : Array[Int32], utf8 : Bool) -> String {
  if utf8 {
    match @util.utf8_decode(bytes) {
      Ok(s) => s
      Err(_) => fix_name(latin1_name(bytes))
    }
  } else {
    fix_name(latin1_name(bytes))
  }
}

///|
/// 声明大小与压缩大小的比值预检。中央目录是攻击者可控的：`uncompressed_size`
/// 可以谎报得很小，让预算检查形同虚设；这里按压缩包体积给出上界，与 fzip
/// 自身的压缩比防线同量级。ZIP64 哨兵（负数）不参与比值判定。
fn charge_declared(
  total : Int32,
  usize : Int32,
  budget : Int32,
  name : String,
) -> Result[Int32, String] {
  if usize <= 0 {
    return Ok(total)
  }
  if usize > budget - total {
    return Err(
      "归档声明的解压后总量超出预算 " +
      budget.to_string() +
      " 字节（条目 '" +
      name +
      "'），已在实际解包前拒绝；确需打开请显式提高 budget_bytes",
    )
  }
  Ok(total + usize)
}

///|
fn check_declared_ratio(
  compressed : Int32,
  uncompressed : Int32,
  name : String,
) -> Result[Unit, String] {
  if compressed < 0 || uncompressed <= 0 {
    return Ok(())
  }
  let limit = compressed.to_int64() * MAX_DECLARED_RATIO.to_int64() + 1024L
  if uncompressed.to_int64() > limit {
    return Err(
      "条目 '" +
      name +
      "' 声明解压后 " +
      uncompressed.to_string() +
      " 字节，但压缩后只有 " +
      compressed.to_string() +
      " 字节（比值超过 " +
      MAX_DECLARED_RATIO.to_string() +
      "×），已在实际解包前拒绝",
    )
  }
  Ok(())
}

///|
/// 解压前的中央目录扫描。
///
/// fzip 0.8.8 自身会拒绝加密条目与不安全路径，但这些保证属于**后端实现细节**。
/// 本函数在调用任何 `unzip_*` 之前，用项目自己的 `zip_path_is_unsafe` 与通用
/// 标志位再做一遍显式检查：换解压后端也不会丢防线，且能给出可读的中文错误。
/// 返回每个条目的 UTF-8 标志位，顺序与 `unzip_sync` 一致（A4）。
fn scan_central_directory(
  d : FixedArray[Byte],
  budget_bytes : Int32,
) -> Result[Array[Bool], String] {
  let out : Array[Bool] = []
  let eocd = find_eocd(d)
  if eocd < 0 {
    // 非 ZIP / 截断输入交给 fzip 报告统一错误，不在这里重复造错。
    return Ok(out)
  }
  let n = d.length()
  if eocd > n - 22 {
    return Ok(out)
  }
  let entries = le16(d, eocd + 10)
  // S3：条目数上限。65535 是 ZIP64 的哨兵，不代表真实条目数，交给下文的
  // 逐条计数与 unzip_list 的条目数上限处理。
  if entries > MAX_ZIP_ENTRIES && entries != 65535 {
    return Err(
      "归档声明含 " +
      entries.to_string() +
      " 个条目，超过上限 " +
      MAX_ZIP_ENTRIES.to_string() +
      "，已在实际解包前拒绝",
    )
  }
  let mut o = le32(d, eocd + 16)
  // ZIP64 哨兵按 Int32 解读为负数；本扫描只覆盖经典目录，ZIP64 交给 fzip。
  if o < 0 || entries == 65535 {
    return Ok(out)
  }
  let mut declared = 0
  let mut k = 0
  while k < entries {
    if k >= MAX_ZIP_ENTRIES {
      return Err(
        "归档条目数超过上限 " +
        MAX_ZIP_ENTRIES.to_string() +
        "，已在实际解包前拒绝",
      )
    }
    if o < 0 || o > n - 46 {
      return Ok(out)
    }
    if d[o].to_int() != 0x50 ||
      d[o + 1].to_int() != 0x4b ||
      d[o + 2].to_int() != 0x01 ||
      d[o + 3].to_int() != 0x02 {
      return Ok(out)
    }
    let flag = le16(d, o + 8)
    if (flag & 1) != 0 {
      return Err(
        "归档含加密条目（通用标志位 bit 0），本内核不支持加密 EPUB",
      )
    }
    let name_len = le16(d, o + 28)
    let extra_len = le16(d, o + 30)
    let comment_len = le16(d, o + 32)
    let header_len = 46 + name_len + extra_len + comment_len
    if o > n - header_len {
      return Ok(out)
    }
    let name_bytes : Array[Int32] = []
    let mut i = 0
    while i < name_len {
      name_bytes.push(d[o + 46 + i].to_int())
      i = i + 1
    }
    let utf8 = (flag & 2048) != 0
    let name = central_name(name_bytes, utf8)
    if @util.zip_path_is_unsafe(name) {
      return Err(
        "归档含不安全条目名 '" +
        name +
        "'，已在实际解包前拒绝",
      )
    }
    // S3：哨兵大小不再整条跳过；用压缩大小做保守下界，仍按同一预算扣费。
    let compressed = le32(d, o + 20)
    let raw_size = le32(d, o + 24)
    let size = if raw_size < 0 { compressed } else { raw_size }
    if size < 0 {
      return Err(
        "条目 '" +
        name +
        "' 的 ZIP64 压缩/解压大小均为哨兵值，无法在解包前做预算预检",
      )
    }
    match check_declared_ratio(compressed, size, name) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    match charge_declared(declared, size, budget_bytes, name) {
      Err(e) => return Err(e)
      Ok(next) => declared = next
    }
    out.push(utf8)
    o = o + header_len
    k = k + 1
  }
  Ok(out)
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
  // OCF 3.3 §3.3：mimetype 不得带 extra field，也不得加密（通用标志位 bit 0）。
  // 旧实现漏掉这两项（OCF-01）。
  let extra_len = le16(d, 28)
  if extra_len != 0 {
    return Some(
      "mimetype 不得带 extra field，实际 extra field length=" +
      extra_len.to_string(),
    )
  }
  if (le16(d, 6) & 1) != 0 {
    return Some(
      "mimetype 不得加密（本地头通用标志位 bit 0 已置位）",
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
  // S4：解压缓冲区按 Int32 存每个字节（4 倍），Archive 还持有一份引用。
  // 在没有流式接口前，先用「输入体积 ≤ 预算 ×4」把 GB 级归档挡在
  // bytes_to_fixed 之前；这是资源边界，不是内容降级。合法 EPUB 的图片
  // 本身已是压缩格式，输入体积基本等于解压体积，不会碰到这个上限。
  if raw.length().to_int64() > budget_bytes.to_int64() * 4L {
    return Err(
      "归档文件 " +
      raw.length().to_string() +
      " 字节，超过解压预算 " +
      budget_bytes.to_string() +
      " 的 4 倍；内核尚无流式解压接口，拒绝一次性加载",
    )
  }
  let data = bytes_to_fixed(raw)
  // 先按项目自己的规则扫中央目录：加密条目、路径穿越、声明大小超预算
  // 都在 fzip 分配任何输出缓冲之前被拒绝。返回的 UTF-8 标志位供下面
  // 修正 fzip 的名字解码（A4）。ZIP64 目录由 fzip 自己校验。
  let flags = match scan_central_directory(data, budget_bytes) {
    Err(e) => return Err(adapter_error("fzip", e))
    Ok(f) => f
  }
  // fzip 0.8.8 的 UnzipOptions 只暴露 CRC 校验，不能传额度；
  // unzip_list 只读中央目录，这里再按它给出的大小做一道聚合上限，
  // 兼容 ZIP64 扫描跳过的情形。累加用减法形式防 Int32 回绕。
  let infos = @fzip.unzip_list(data) catch {
    @fzip.FzipError(message~, ..) => return Err(adapter_error("fzip", message))
  }
  // S3：ZIP64 中央目录在预扫里被跳过，这里按 fzip 解析出的完整清单
  // 再卡一次条目数；零字节条目同样计数，防止百万空条目耗尽内存。
  if infos.length() > MAX_ZIP_ENTRIES {
    return Err(
      "归档含 " +
      infos.length().to_string() +
      " 个条目，超过上限 " +
      MAX_ZIP_ENTRIES.to_string() +
      "，已在实际解包前拒绝",
    )
  }
  let mut declared = 0
  for info in infos {
    let size = if info.original_size >= 0 {
      info.original_size
    } else {
      info.size
    }
    match check_declared_ratio(info.size, size, info.name) {
      Err(e) => return Err(adapter_error("fzip", e))
      Ok(_) => ()
    }
    match charge_declared(declared, size, budget_bytes, info.name) {
      Err(e) => return Err(adapter_error("fzip", e))
      Ok(next) => declared = next
    }
  }
  let unzipped = @fzip.unzip_sync(data) catch {
    @fzip.FzipError(message~, ..) => return Err(adapter_error("fzip", message))
  }
  let entries : Array[DecodedEntry] = []
  // 报告：声明 windows-31j / gb18030 但实际含未覆盖字符时，旧实现把整条
  // 降级成二进制且没有任何告警。这里把每一次失败都留成诊断，宿主可见。
  let decode_warnings : Array[String] = []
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
      match decode_text_bytes(bytes, entry_name) {
        Ok(t) =>
          if has_nul(bytes) &&
            !has_utf16_bom(bytes) &&
            utf16_endian_guess(bytes) == 0 {
            None
          } else {
            Some(t)
          }
        Err(e) => {
          let enc = declared_encoding(bytes, entry_name)
          if enc.length() > 0 {
            decode_warnings.push(
              "条目 '" +
              entry_name +
              "' 声明编码 '" +
              enc +
              "' 解码失败，已降级为二进制：" +
              e,
            )
          }
          None
        }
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
      for w in decode_warnings {
        r.warnings.push(w)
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
