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
/// 已知的二进制扩展名。不在名单里的条目会先尝试按文本解码，
/// 解码失败或含 NUL 才当二进制——这样 manifest 声明的无后缀 XHTML
/// （`EPUB/read`）不会再被后缀白名单提前剔出文本通道。
fn is_binary_ext(name : String) -> Bool {
  let n = @util.ascii_lower(name)
  @util.ends_with(n, ".png") ||
  @util.ends_with(n, ".jpg") ||
  @util.ends_with(n, ".jpeg") ||
  @util.ends_with(n, ".jpe") ||
  @util.ends_with(n, ".gif") ||
  @util.ends_with(n, ".webp") ||
  @util.ends_with(n, ".bmp") ||
  @util.ends_with(n, ".tif") ||
  @util.ends_with(n, ".tiff") ||
  @util.ends_with(n, ".ico") ||
  @util.ends_with(n, ".avif") ||
  @util.ends_with(n, ".svgz") ||
  @util.ends_with(n, ".ttf") ||
  @util.ends_with(n, ".otf") ||
  @util.ends_with(n, ".woff") ||
  @util.ends_with(n, ".woff2") ||
  @util.ends_with(n, ".eot") ||
  @util.ends_with(n, ".mp3") ||
  @util.ends_with(n, ".mp4") ||
  @util.ends_with(n, ".m4a") ||
  @util.ends_with(n, ".m4b") ||
  @util.ends_with(n, ".ogg") ||
  @util.ends_with(n, ".oga") ||
  @util.ends_with(n, ".opus") ||
  @util.ends_with(n, ".wav") ||
  @util.ends_with(n, ".aac") ||
  @util.ends_with(n, ".webm") ||
  @util.ends_with(n, ".zip") ||
  @util.ends_with(n, ".pdf") ||
  @util.ends_with(n, ".jfif")
}

///|
/// 按 BOM 与内容把条目字节解码成文本：
/// - UTF-8 BOM（EF BB BF）剥掉后按 UTF-8；
/// - UTF-16 LE/BE BOM 按对应字节序解码（EPUB 允许 UTF-16 的 OPF/CSS）；
/// - 其余按 UTF-8。
/// BOM 是编码标记，不是文档字符，必须在这里剥掉，否则 XML 入口会在
/// 第一个字符处报错。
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
/// 文本判定：解码成功、前 1 KiB 无 NUL，且看起来像标记 / JSON / CSS / 纯文本。
fn looks_like_text(text : String) -> Bool {
  let cs = @util.to_chars(text)
  let mut i = 0
  let mut markup = false
  while i < cs.length() && i < 1024 {
    let cp = @util.char_to_int(cs[i])
    if cp == 0 {
      return false
    }
    if cs[i] == '<' || cs[i] == '{' || cs[i] == '[' || cs[i] == '@' {
      markup = true
    }
    i = i + 1
  }
  markup || cs.length() == 0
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
  let data = bytes_to_fixed(raw)
  let unzipped = @fzip.unzip_sync(data) catch {
    @fzip.FzipError(message~, ..) => return Err(adapter_error("fzip", message))
  }
  let entries : Array[DecodedEntry] = []
  for (raw_name, content) in unzipped {
    let entry_name = fix_name(raw_name)
    let bytes = fixed_to_ints(content)
    // mimetype 是精确字节串（`application/epub+zip`），没有标记字符，
    // 必须强制走文本通道，否则会被 looks_like_text 判成二进制。
    if entry_name == "mimetype" {
      match @util.utf8_decode(bytes) {
        Ok(text) => entries.push(text_entry(entry_name, text))
        Err(_) => entries.push(binary_entry(entry_name, bytes))
      }
    } else if is_binary_ext(entry_name) {
      entries.push(binary_entry(entry_name, bytes))
    } else {
      match decode_text_bytes(bytes) {
        Ok(text) =>
          if looks_like_text(text) {
            entries.push(text_entry(entry_name, text))
          } else {
            entries.push(binary_entry(entry_name, bytes))
          }
        Err(_) => entries.push(binary_entry(entry_name, bytes))
      }
    }
  }
  match entries_to_archive(name, entries, budget_bytes) {
    Err(msg) => Err(adapter_error("fzip", msg))
    Ok(r) => Ok(r)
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
