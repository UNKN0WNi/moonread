/// 资源解析。
///
/// 输入是两个字符串：`base`（引用发生处的文件在归档内的规范路径，例如
/// `OEBPS/content.opf` 或 `OEBPS/ch1.xhtml`）与 `href`（原始引用）。
/// 输出是 `ResourceRef`，即「这条引用到底指向哪里」的四分类。
///
/// 刻意**不做**的事：
/// - 不访问网络（远程资源只分类出来，由宿主决定怎么处理）；
/// - 不猜编码（URL 百分号解码按 UTF-8 严格校验，失败即 `Invalid`）；
/// - 不静默吞掉脏数据（一律以 `Invalid(中文原因)` 返回，交上层聚合告警）。

///| 一条引用的归属。载荷用位置参数而不是命名字段，是为了让 `match` 模式

///|
/// 在所有工具链版本上都写法一致（见 docs/DEV-GUIDE.md 的「枚举载荷」条）。
#derive(Debug, Eq)
pub(all) enum ResourceRef {
  /// 归档内规范路径（已折叠 `..`、已百分号解码、已去锚点）。
  InArchive(String)
  /// `data:` 内嵌资源：媒体类型、载荷、是否 base64、MIME 参数原样串。
  /// 参数是语义的一部分：`text/plain;charset=iso-8859-1` 与
  /// `text/plain;charset=utf-8` 的同一字节必须用不同编码解释（E07）。
  Inline(String, String, Bool, String)
  /// 外部引用：scheme、原始 href、是否被策略允许。
  Remote(String, String, Bool)
  /// 无法安全解析，携带中文原因，供告警聚合。
  Invalid(String)
}

///|
#derive(Debug, Eq)
pub(all) struct RemotePolicy {
  /// 是否允许远程资源。内核默认 `false`：离线可读是「可嵌入内核」的前提。
  /// 允许时 `Remote` 的第三个载荷为 `true`，宿主据此决定是否交给浏览器。
  allow_remote : Bool
  /// 是否允许 `data:` 内嵌。默认 `true`（EPUB 3 允许，且不需要外部依赖）。
  allow_inline : Bool
  /// `data:` 内嵌解码后的字节预算，防构造输入。默认 8 MiB。
  inline_budget_bytes : Int32
}

///|
pub fn default_remote_policy() -> RemotePolicy {
  RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 8388608,
  }
}

///|
pub fn allow_all_policy() -> RemotePolicy {
  RemotePolicy::{
    allow_remote: true,
    allow_inline: true,
    inline_budget_bytes: 8388608,
  }
}

///|
/// 主入口。`base` 是引用所在文件路径，`href` 是原始引用文本。

///|
/// 与 `resolve` 相同，但把 `base` 当作**目录**（`<base href="Text/"/>` 的效果）。
/// `#frag` 这类纯锚点引用没有归档目标，返回 `Invalid` 而不是把目录当文件。
pub fn resolve_dir(base_dir : String, href : String) -> ResourceRef {
  let trimmed = @util.trim(href)
  if trimmed.length() > 0 && @util.starts_with(trimmed, "#") {
    return Invalid("纯锚点引用没有归档目标：'" + trimmed + "'")
  }
  resolve_at(base_dir, href, default_remote_policy())
}

///|
pub fn resolve_with(
  base : String,
  href : String,
  policy : RemotePolicy,
) -> ResourceRef {
  let trimmed = @util.trim(href)
  if trimmed.length() > 0 && @util.starts_with(trimmed, "#") {
    // 纯锚点引用指向所在文档自身（`resolve_dir` 没有文档路径，故在此处理）
    return InArchive(base)
  }
  resolve_at(@util.path_dirname(base), href, policy)
}

///|
/// 与 `resolve_with` 相同，但**同时返回诊断**。
///
/// 解析可以「恢复出可用路径」同时又违反规范（例如相对引用里带查询串），
/// 这类情况必须既给出可读路径、又留下可诊断的记录；只返回
/// `ResourceRef` 的旧入口无法把诊断带出去（B12）。
pub fn resolve_reported(
  base : String,
  href : String,
  policy : RemotePolicy,
) -> (ResourceRef, Array[String]) {
  let notes : Array[String] = []
  let trimmed = @util.trim(href)
  if trimmed.length() > 0 && @util.starts_with(trimmed, "#") {
    return (InArchive(base), notes)
  }
  (resolve_at_reported(@util.path_dirname(base), href, policy, notes), notes)
}

///|
fn resolve_at(
  base_dir : String,
  href : String,
  policy : RemotePolicy,
) -> ResourceRef {
  let notes : Array[String] = []
  resolve_at_reported(base_dir, href, policy, notes)
}

///|
fn resolve_at_reported(
  base_dir : String,
  href : String,
  policy : RemotePolicy,
  notes : Array[String],
) -> ResourceRef {
  let trimmed = @util.trim(href)
  if trimmed.length() == 0 {
    return Invalid("引用为空")
  }
  // URL 规范：fragment 不参与资源定位，必须先剥离——`data:` 也一样。旧实现先
  // 分流 `data:`，`data:text/plain,abc#frag` 把 `#frag` 留在了载荷里（RES-02）。
  let without_fragment = @util.strip_fragment(trimmed)
  // 方案名大小写无关（RFC 3986 §3.1）：`DATA:...` 与 `data:...` 都是内嵌资源。
  if @util.starts_with(@util.ascii_lower(without_fragment), "data:") {
    return decode_data_uri(without_fragment, policy)
  }
  if @util.has_scheme(without_fragment) {
    let s = @util.ascii_lower(@util.scheme_of(without_fragment))
    if s == "urn" {
      // OPF 的 `unique-identifier` / `dc:identifier` 常用 urn，不是可取用资源
      return Remote(s, trimmed, false)
    }
    return Remote(s, trimmed, policy.allow_remote)
  }
  // P6：百分号解码必须早于 fragment / query 剥离。旧实现先剥离字面 `#`
  // 和 `?`，`ch1.xhtml%23sec` 解码后得到 `ch1.xhtml#sec`，被当成文件名
  // 去 ZIP 里查，锚点永远失效。data: / 外部 scheme 已在上面提前分流，
  // 它们的载荷里的 `%23` 仍是数据，不受这里影响。
  match @util.percent_decode(trimmed) {
    Err(reason) => Invalid("百分号解码失败：" + reason)
    Ok(decoded_ref) => {
      let decoded_nofrag = @util.strip_fragment(decoded_ref)
      if decoded_nofrag.length() == 0 {
        return Invalid("引用只有片段：'" + trimmed + "'")
      }
      // 相对引用的查询串不是文件名的一部分：`ch1.xhtml?v=2` 的文件名是
      // `ch1.xhtml`。按原样算进路径会查不到条目，而这不是「脏数据拒绝」的场合，
      // 应当恢复出正确路径并留下诊断（B12）。
      let mut path_part = decoded_nofrag
      match @util.index_of(decoded_nofrag, "?") {
        Some(q) => {
          path_part = @util.slice_string(decoded_nofrag, 0, q)
          notes.push(
            "相对引用含查询串，已忽略：'" + decoded_nofrag + "'",
          )
        }
        None => ()
      }
      if path_part.length() == 0 {
        Invalid("引用只有查询串：'" + trimmed + "'")
      } else if @util.contains(path_part, "\\") {
        Invalid("路径含反斜杠：'" + path_part + "'")
      } else {
        // 上跳守卫必须在 path_normalize **之前**判定：normalize 会把越过
        // 归档根的 `..` 直接截断，之后再查 dotdot 永远是假（恒假守卫）。
        // 兼容策略不变——仍返回截断后的归档内路径，但诊断必须留下来。
        if !@util.starts_with(path_part, "/") &&
          escapes_root(base_dir, path_part) {
          notes.push(
            "相对引用上跳越过归档根，已截断到根：'" +
            href +
            "'",
          )
        }
        // 以 `/` 开头的引用相对归档根，而不是相对当前目录（OPF 允许这种写法）
        let norm = if @util.starts_with(path_part, "/") {
          strip_root(@util.path_normalize("", path_part))
        } else {
          @util.path_normalize(base_dir, path_part)
        }
        if norm.length() == 0 && !is_root_dir_ref(path_part) {
          // 根引用（"/"、"../" 等）规范化后就是归档根目录 ""，这是合法
          // 基址；其余空结果才是无目标引用（EPUB-02）。
          Invalid("规范化后为空路径：" + href)
        } else {
          InArchive(norm)
        }
      }
    }
  }
}

///|
/// 引用是否显式指向目录（含归档根）：末尾斜杠、`.` / `..` 段都表示目录，
/// 规范化为空时是合法的归档根路径（EPUB-02）。
fn is_root_dir_ref(p : String) -> Bool {
  @util.ends_with(p, "/") ||
  p == "." ||
  p == ".." ||
  @util.ends_with(p, "/.") ||
  @util.ends_with(p, "/..")
}

///|
/// 相对引用是否越过归档根。按段判定，避免把 `ch..1.xhtml` 这类合法文件名
/// 误判为上跳。必须在 `path_normalize` 截断 `..` 之前调用，否则恒为假。
fn escapes_root(base_dir : String, r : String) -> Bool {
  let mut depth = 0
  for seg in @util.split_char(base_dir, '/') {
    if seg != "" && seg != "." && seg != ".." {
      depth = depth + 1
    }
  }
  let mut escaped = false
  for seg in @util.split_char(r, '/') {
    if seg == "" || seg == "." {
      continue
    }
    if seg == ".." {
      if depth == 0 {
        escaped = true
      } else {
        depth = depth - 1
      }
    } else {
      depth = depth + 1
    }
  }
  escaped
}

///|
fn strip_root(p : String) -> String {
  if @util.starts_with(p, "/") {
    @util.slice_string(p, 1, @util.to_chars(p).length())
  } else {
    p
  }
}

///|
pub fn resolve(base : String, href : String) -> ResourceRef {
  resolve_with(base, href, default_remote_policy())
}

///|
/// 只要归档路径，其它分类一律转成 `Err(原因)`。OPF/NCX 解析内部用这个。
pub fn resolve_path(base : String, href : String) -> Result[String, String] {
  match resolve(base, href) {
    InArchive(p) => Ok(p)
    Remote(sc, h, _) =>
      Err("外部引用不在内核取用范围：" + sc + " " + h)
    Inline(mt, _, _, _) => Err("内嵌资源没有归档路径：" + mt)
    Invalid(reason) => Err(reason)
  }
}

///|
/// 锚点片段（`nav.xhtml#toc_2` -> `toc_2`）。
pub fn fragment(href : String) -> String {
  @util.fragment_of(@util.trim(href))
}

///|
/// 大写十六进制字符；越界返回 `'0'`。
fn hex_upper(v : Int32) -> Char {
  if v < 0 || v > 15 {
    '0'
  } else if v < 10 {
    match @util.codepoint_to_char(@util.char_to_int('0') + v) {
      Some(c) => c
      None => '0'
    }
  } else {
    match @util.codepoint_to_char(@util.char_to_int('A') + v - 10) {
      Some(c) => c
      None => '0'
    }
  }
}

///|
/// 字节序列 -> 可逆的规范载荷串：`%` 一律写成 `%25`，可打印 ASCII 原样保留，
/// 其余字节写成 `%XX`（大写十六进制）。这样 `%FF`（1 字节 0xFF）与
/// `%25FF`（3 字节 `%FF`）得到不同载荷，宿主可据此还原原始字节（B12）。
fn canonical_bytes_payload(bytes : Array[Int32]) -> String {
  let mut out = ""
  for b in bytes {
    if b == 0x25 {
      out = out + "%25"
    } else if b >= 0x20 && b < 0x7f {
      match @util.codepoint_to_char(b) {
        Some(c) => out = out + @util.char_to_string(c)
        None => ()
      }
    } else {
      let hi = @util.char_to_string(hex_upper((b >> 4) & 0xf))
      let lo = @util.char_to_string(hex_upper(b & 0xf))
      out = out + "%" + hi + lo
    }
  }
  out
}

///|
/// 合法 UTF-8 载荷仍以文本形式交给宿主，只把 `%` 写成 `%25`：
/// 这样文本分支永远产生不了二进制分支的 `%XX` 形态，两者不会碰撞（B12）。
fn canonical_text_payload(text : String) -> String {
  let mut out = ""
  for c in text {
    if c == '%' {
      out = out + "%25"
    } else {
      out = out + @util.char_to_string(c)
    }
  }
  out
}

///|
/// Infra「forgiving-base64 decode」的计数部分：先去掉 ASCII 空白，
/// 再按剩余有效字符数算解码字节。非法字符 / 长度返回 Err（E08）。
fn forgiving_base64_len(s : String) -> Result[Int32, String] {
  let cs = @util.to_chars(s)
  let clean : Array[Char] = []
  for c in cs {
    if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\u{0c}' {
      continue
    }
    clean.push(c)
  }
  let n = clean.length()
  if n % 4 == 1 {
    return Err("data: 的 base64 载荷长度非法")
  }
  // Infra forgiving-base64：只有去掉空白后长度整除 4 时才剥离末尾 1–2 个 '='。
  // 旧实现对任意长度都剥离，`"QQ="`（3 字符）被当成合法 1 字节返回 Ok(1)
  // （RES-02）。长度不是 4 的倍数时 '=' 留在载荷里，下面的字母表检查会拒绝。
  let mut pad = 0
  if n % 4 == 0 {
    while pad < 2 && n - 1 - pad >= 0 && clean[n - 1 - pad] == '=' {
      pad = pad + 1
    }
  }
  let body = n - pad
  if body % 4 == 1 {
    return Err("data: 的 base64 载荷填充非法")
  }
  let mut i = 0
  while i < body {
    let c = clean[i]
    let valid = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '/'
    if !valid {
      return Err("data: 的 base64 载荷含非法字符")
    }
    i = i + 1
  }
  Ok(body * 6 / 8)
}

///|
/// 不分配缓冲地数出百分号解码后的字节数；与 `@util.percent_decode_bytes`
/// 的语义一致（`%HH` 一站一字节，非 ASCII 按 UTF-8 宽度计入）。
/// 遇到非法转义返回 None，调用方退回按原文长度估算。
fn percent_decoded_len(s : String) -> Int32? {
  let cs = @util.to_chars(s)
  let n = cs.length()
  let mut i = 0
  let mut count = 0
  while i < n {
    if cs[i] == '%' {
      if i + 2 >= n || !is_hex_digit(cs[i + 1]) || !is_hex_digit(cs[i + 2]) {
        return None
      }
      count = count + 1
      i = i + 3
    } else {
      let cp = @util.char_to_int(cs[i])
      if cp < 0x80 {
        count = count + 1
      } else if cp < 0x800 {
        count = count + 2
      } else if cp < 0x10000 {
        count = count + 3
      } else {
        count = count + 4
      }
      i = i + 1
    }
  }
  Some(count)
}

///|
fn is_hex_digit(c : Char) -> Bool {
  (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

///|
fn hex_val(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    @util.char_to_int(c) - @util.char_to_int('0')
  } else if c >= 'a' && c <= 'f' {
    @util.char_to_int(c) - @util.char_to_int('a') + 10
  } else {
    @util.char_to_int(c) - @util.char_to_int('A') + 10
  }
}

///|
/// 零分配地估算 forgiving base64 解码后的字节数：忽略空白与 `=` 填充，
/// 其余每 4 个字符 3 字节。只用于「预检查」，最终结果仍由
/// `forgiving_base64_len` 精确计算。
fn base64_byte_bound(s : String) -> Int32? {
  let cs = @util.to_chars(s)
  let n = cs.length()
  let mut i = 0
  let mut body = 0
  while i < n {
    let mut b = 0
    if cs[i] == '%' {
      if i + 2 >= n || !is_hex_digit(cs[i + 1]) || !is_hex_digit(cs[i + 2]) {
        return None
      }
      b = hex_val(cs[i + 1]) * 16 + hex_val(cs[i + 2])
      i = i + 3
    } else {
      let cp = @util.char_to_int(cs[i])
      if cp >= 0x80 {
        // 非 ASCII 不是合法 base64 字符；按至少一字节计入上界，避免绕过预检。
        body = body + 1
        i = i + 1
        continue
      }
      b = cp
      i = i + 1
    }
    if b == 0x20 ||
      b == 0x09 ||
      b == 0x0a ||
      b == 0x0d ||
      b == 0x0b ||
      b == 0x0c ||
      b == @util.char_to_int('=') {
      continue
    }
    body = body + 1
  }
  Some(body / 4 * 3 + body % 4 * 3 / 4)
}

///|
/// `data:` 内嵌资源。
///
/// 旧实现的错误（B12）：
/// 1. `allow_inline=false` 时仍然返回 `Inline`——策略形同虚设；
/// 2. 非 base64 的二进制载荷被 `percent_decode` 的 UTF-8 校验判成失败，
///    合法的 `data:image/png,...` 直接变成 `Invalid`；
/// 3. 载荷按字符串处理，`%FF` 与 `%25FF` 折叠成同一个 `Inline`；
/// 4. base64 预算按**编码后字符数**比较，实际允许的字节数虚高 4/3，
///    且 `QQ%3D%3D` 没有被当成 `QQ==`。
fn decode_data_uri(href : String, policy : RemotePolicy) -> ResourceRef {
  let rest = @util.slice_string(href, 5, @util.to_chars(href).length())
  match @util.index_of(rest, ",") {
    None => Invalid("data: 引用缺少逗号分隔符")
    Some(i) => {
      let meta = @util.slice_string(rest, 0, i)
      let payload = @util.slice_string(
        rest,
        i + 1,
        @util.to_chars(rest).length(),
      )
      let meta_parts = @util.split_char(meta, ';')
      let first = if meta_parts.length() > 0 { meta_parts[0] } else { "" }
      let last = if meta_parts.length() > 0 {
        meta_parts[meta_parts.length() - 1]
      } else {
        ""
      }
      let is_b64 = @util.ascii_lower(@util.trim(last)) == "base64"
      let real_mt = @util.ascii_lower(@util.trim(first))
      let mt = if real_mt.length() == 0 { "text/plain" } else { real_mt }
      // E07：MIME 参数保留原拼写；charset 等参数决定下游如何解释字节。
      let mut params = ""
      let limit = if is_b64 {
        meta_parts.length() - 1
      } else {
        meta_parts.length()
      }
      let mut k = 1
      while k < limit {
        if k > 1 {
          params = params + ";"
        }
        params = params + meta_parts[k]
        k = k + 1
      }
      if !policy.allow_inline {
        return Invalid("策略不允许 data: 内嵌资源（" + mt + "）")
      }
      // S5：先做零分配的长度上界检查。旧实现直接 percent_decode_bytes，
      // 单个 100 MB 属性先变成 Array[Int32]（4 倍）再进 UTF-8 字符串，
      // 峰值数百 MB 之后才判预算。这里按与真实解码一致的小写预数：
      // 非 base64 精确数字节，base64 忽略空白和 `=` 后按 4:3 估算。
      let raw_len = if is_b64 {
        match base64_byte_bound(payload) {
          Some(v) => v
          None => @util.utf8_len(payload)
        }
      } else {
        match percent_decoded_len(payload) {
          Some(v) => v
          None => @util.utf8_len(payload)
        }
      }
      let upper = policy.inline_budget_bytes
      if raw_len > upper {
        return Invalid(
          "data: 内嵌载荷在解码前即超出字节预算 " +
          upper.to_string() +
          "（预估 " +
          raw_len.to_string() +
          " 字节）",
        )
      }
      if is_b64 {
        // data URI 里的 base64 字符本身也可能被百分号编码：先解到字节，
        // 再按真实的 base64 文本核对解码后字节数（B12）。4 个编码字符 →
        // 3 字节，尾部 `=` 各减一字节。
        let b64 = match @util.percent_decode_bytes(payload) {
          Ok(bytes) =>
            match @util.utf8_decode(bytes) {
              Ok(text) => text
              Err(_) => payload
            }
          Err(_) => payload
        }
        // E08：按 forgiving-base64 规则数真实解码字节。旧实现按带空白的
        // 编码字符数估算，1 字节资源可能被当成 5 字节而拒绝。
        let bytes = match forgiving_base64_len(b64) {
          Ok(v) => v
          Err(e) => return Invalid(e)
        }
        if bytes > policy.inline_budget_bytes {
          return Invalid(
            "data: 内嵌超出字节预算 " +
            policy.inline_budget_bytes.to_string() +
            "（解码后 " +
            bytes.to_string() +
            " 字节）",
          )
        }
        Inline(mt, b64, true, params)
      } else {
        // 非 base64 载荷是百分号编码的字节序列，未必是 UTF-8（图片很常见）。
        // 先解到字节，再核对预算；载荷用规范形式回传，保证源字节不丢失。
        match @util.percent_decode_bytes(payload) {
          Err(_) =>
            // 畸形转义保留原文，但仍走同一套规范形式，避免与二进制载荷碰撞。
            if @util.utf8_len(payload) > policy.inline_budget_bytes {
              Invalid(
                "data: 内嵌超出字节预算 " +
                policy.inline_budget_bytes.to_string(),
              )
            } else {
              Inline(mt, canonical_text_payload(payload), false, params)
            }
          Ok(bytes) =>
            if bytes.length() > policy.inline_budget_bytes {
              Invalid(
                "data: 内嵌超出字节预算 " +
                policy.inline_budget_bytes.to_string() +
                "（解码后 " +
                bytes.length().to_string() +
                " 字节）",
              )
            } else {
              match @util.utf8_decode(bytes) {
                Ok(text) =>
                  Inline(mt, canonical_text_payload(text), false, params)
                Err(_) =>
                  Inline(mt, canonical_bytes_payload(bytes), false, params)
              }
            }
        }
      }
    }
  }
}

// ---------------- 媒体类型 ----------------

///| 按扩展名推断媒体类型。OPF 的 `media-type` 优先，扩展名只作为兜底与

///|
/// nav/NCX 之外的资源（如漫画页图）分类依据。
pub fn media_type_of(path : String) -> String {
  let lower = @util.ascii_lower(@util.path_basename(path))
  if @util.ends_with(lower, ".xhtml") {
    "application/xhtml+xml"
  } else if @util.ends_with(lower, ".html") || @util.ends_with(lower, ".htm") {
    "text/html"
  } else if @util.ends_with(lower, ".xml") {
    "application/xml"
  } else if @util.ends_with(lower, ".opf") {
    "application/oebps-package+xml"
  } else if @util.ends_with(lower, ".ncx") {
    "application/x-dtbncx+xml"
  } else if @util.ends_with(lower, ".css") {
    "text/css"
  } else if @util.ends_with(lower, ".js") {
    "text/javascript"
  } else if @util.ends_with(lower, ".svg") {
    "image/svg+xml"
  } else if @util.ends_with(lower, ".png") {
    "image/png"
  } else if @util.ends_with(lower, ".jpg") || @util.ends_with(lower, ".jpeg") {
    "image/jpeg"
  } else if @util.ends_with(lower, ".gif") {
    "image/gif"
  } else if @util.ends_with(lower, ".webp") {
    "image/webp"
  } else if @util.ends_with(lower, ".avif") {
    "image/avif"
  } else if @util.ends_with(lower, ".tif") || @util.ends_with(lower, ".tiff") {
    "image/tiff"
  } else if @util.ends_with(lower, ".bmp") {
    "image/bmp"
  } else if @util.ends_with(lower, ".ico") {
    "image/vnd.microsoft.icon"
  } else if @util.ends_with(lower, ".woff2") {
    "font/woff2"
  } else if @util.ends_with(lower, ".woff") {
    "font/woff"
  } else if @util.ends_with(lower, ".otf") {
    "font/otf"
  } else if @util.ends_with(lower, ".ttf") {
    "font/ttf"
  } else if @util.ends_with(lower, ".mp3") {
    "audio/mpeg"
  } else if @util.ends_with(lower, ".mp4") {
    "video/mp4"
  } else if @util.ends_with(lower, ".m4a") {
    "audio/mp4"
  } else if @util.ends_with(lower, ".ogg") || @util.ends_with(lower, ".oga") {
    "audio/ogg"
  } else if @util.ends_with(lower, ".webm") {
    "video/webm"
  } else if @util.ends_with(lower, ".smil") {
    "application/smil+xml"
  } else if @util.ends_with(lower, ".json") {
    "application/json"
  } else if @util.ends_with(lower, ".txt") {
    "text/plain"
  } else {
    "application/octet-stream"
  }
}

///|
/// 「可作为阅读顺序内容文档」的媒体类型：EPUB 3 的 XHTML / HTML / SVG，
/// 加上 OPF 2 时代仍合法的 DTBook 与 OEB 1.2 文档。
///
/// `application/x-dtbook+xml` 与 `text/x-oeb1-document` 都是标准内容文档类型
/// （OPF 2.0.1 §2.4 的 OEB PS 文档清单）。旧实现只认 XHTML/HTML/SVG，
/// 把 DTBook 从书里登记的正文当「非内容文档」，整本变成 0 章（B7）。
/// 本内核不渲染 DTBook 的 DAISY 语义，但**必须**把它算进阅读顺序，
/// 否则读者看到的是一本空书。

///|
/// 去掉 MIME 参数并小写化：`application/xhtml+xml; charset=utf-8` 的基础类型是
/// `application/xhtml+xml`。旧实现整串精确比较，带参数的合法 MIME 全部失效
/// （RES-03）。
pub fn media_type_base(mt : String) -> String {
  let trimmed = @util.trim(mt)
  match @util.index_of(trimmed, ";") {
    Some(i) => @util.ascii_lower(@util.trim(@util.slice_string(trimmed, 0, i)))
    None => @util.ascii_lower(trimmed)
  }
}

///|
pub fn is_markup_media(mt : String) -> Bool {
  let s = media_type_base(mt)
  s == "application/xhtml+xml" ||
  s == "text/html" ||
  s == "text/xhtml" ||
  s == "image/svg+xml" ||
  s == "application/x-dtbook+xml" ||
  s == "text/x-oeb1-document"
}

///|
pub fn is_css_media(mt : String) -> Bool {
  media_type_base(mt) == "text/css"
}

///|
pub fn is_image_media(mt : String) -> Bool {
  @util.starts_with(media_type_base(mt), "image/")
}

///|
pub fn is_font_media(mt : String) -> Bool {
  let s = media_type_base(mt)
  @util.starts_with(s, "font/") ||
  s == "application/font-sfnt" ||
  s == "application/x-font-opentype" ||
  s == "application/x-font-truetype" ||
  // E09：EPUB 3.3 核心媒体类型表列明的字体别名，旧实现漏掉后
  // 资源访问器把合法字体当普通二进制丢掉。
  s == "application/vnd.ms-opentype" ||
  s == "application/font-woff" ||
  s == "application/font-woff2" ||
  s == "application/x-font-woff" ||
  // RES-03：常用遗留别名与 OpenType 规范名。
  s == "application/x-font-ttf" ||
  s == "font/opentype"
}

///|
/// 漫画页扩展名判定（CBZ 里没有 OPF，只能按扩展名筛）。
pub fn is_page_image(path : String) -> Bool {
  is_image_media(media_type_of(path))
}

///|
/// EPUB 的 `properties` 字段（空格分隔多值）判定。
pub fn has_property(properties : String, want : String) -> Bool {
  for p in @util.split_xml_ws(properties) {
    if p == want {
      return true
    }
  }
  false
}
