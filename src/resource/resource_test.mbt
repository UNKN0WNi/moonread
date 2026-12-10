///|
/// 资源解析测试（「相对路径、URL 编码、base64 内嵌、远程资源策略」）。
fn ref_is_archive(base : String, href : String, want : String) -> Bool {
  match @resource.resolve(base, href) {
    InArchive(p) => p == want
    _ => false
  }
}

///|
fn ref_is_invalid(base : String, href : String) -> Bool {
  match @resource.resolve(base, href) {
    Invalid(_) => true
    _ => false
  }
}

///|
fn invalid_reason(base : String, href : String) -> String {
  match @resource.resolve(base, href) {
    Invalid(r) => r
    _ => ""
  }
}

///|
fn ref_is_remote(base : String, href : String, want_scheme : String) -> Bool {
  match @resource.resolve(base, href) {
    Remote(sc, _, _) => sc == want_scheme
    _ => false
  }
}

///|
test "OPF 同级与子目录相对引用" {
  assert_true(
    ref_is_archive("OEBPS/content.opf", "ch1.xhtml", "OEBPS/ch1.xhtml"),
    msg="同级",
  )
  assert_true(
    ref_is_archive("OEBPS/content.opf", "../cover.jpg", "cover.jpg"),
    msg="上跳到根",
  )
  assert_true(
    ref_is_archive("OEBPS/content.opf", "images/a.png", "OEBPS/images/a.png"),
    msg="子目录",
  )
  assert_true(
    ref_is_archive("OEBPS/text/ch1.xhtml", "../style.css", "OEBPS/style.css"),
    msg="章节内相对引用",
  )
  assert_true(
    ref_is_archive("OEBPS/content.opf", "/OEBPS/nav.xhtml", "OEBPS/nav.xhtml"),
    msg="根绝对引用去掉前导斜杠",
  )
}

///|
test "锚点与纯锚点" {
  assert_true(
    ref_is_archive("OEBPS/nav.xhtml", "ch1.xhtml#sec2", "OEBPS/ch1.xhtml"),
    msg="带锚点",
  )
  assert_true(
    ref_is_archive("OEBPS/ch1.xhtml", "#fn1", "OEBPS/ch1.xhtml"),
    msg="纯锚点指向自身",
  )
  assert_true(
    @resource.fragment("ch1.xhtml#sec_2") == "sec_2",
    msg="fragment 提取",
  )
  assert_true(@resource.fragment("ch1.xhtml") == "", msg="无锚点")
  assert_true(
    @resource.fragment("a#b#c") == "b#c",
    msg="多个井号取第一个之后的全部",
  )
}

///|
test "URL 编码" {
  assert_true(
    ref_is_archive(
      "OEBPS/content.opf", "my%20chapter.xhtml", "OEBPS/my chapter.xhtml",
    ),
    msg="空格编码",
  )
  assert_true(
    ref_is_archive(
      "OEBPS/content.opf", "%E4%B8%AD/ch.xhtml", "OEBPS/中/ch.xhtml",
    ),
    msg="中文编码",
  )
  assert_true(
    ref_is_invalid("OEBPS/a.opf", "bad%zz.xhtml"),
    msg="非法转义应 Invalid",
  )
  assert_true(
    @util.contains(
      invalid_reason("OEBPS/a.opf", "bad%zz.xhtml"),
      "百分号解码失败",
    ),
    msg="原因应说明解码失败",
  )
}

///|
test "不安全路径被拒绝" {
  assert_true(ref_is_invalid("OEBPS/a.opf", ""), msg="空引用")
  assert_true(ref_is_invalid("OEBPS/a.opf", "   "), msg="只有空白")
  assert_true(ref_is_invalid("OEBPS/a.opf", "win\\path.xhtml"), msg="反斜杠")
  assert_true(
    ref_is_archive("OEBPS/a.opf", "../../escape.xhtml", "escape.xhtml"),
    msg="越出根目录时截断在根，不报错（降级路径）",
  )
}

///|
test "远程资源与 urn" {
  assert_true(
    ref_is_remote("OEBPS/a.opf", "https://example.com/x.png", "https"),
    msg="https",
  )
  assert_true(
    ref_is_remote("OEBPS/a.opf", "http://example.com", "http"),
    msg="http",
  )
  assert_true(ref_is_remote("OEBPS/a.opf", "urn:uuid:1", "urn"), msg="urn")
  match @resource.resolve("OEBPS/a.opf", "https://example.com/x.png") {
    Remote(_, _, allowed) =>
      assert_true(!allowed, msg="默认策略不允许远程")
    _ => panic()
  }
  match
    @resource.resolve_with(
      "OEBPS/a.opf",
      "https://example.com/x.png",
      @resource.allow_all_policy(),
    ) {
    Remote(_, _, allowed) =>
      assert_true(allowed, msg="显式放开后应允许")
    _ => panic()
  }
  assert_true(
    match @resource.resolve_path("OEBPS/a.opf", "https://e.com/x") {
      Err(_) => true
      Ok(_) => false
    },
    msg="resolve_path 拒绝远程",
  )
}

///|
test "data: 内嵌" {
  match @resource.resolve("OEBPS/a.opf", "data:image/png;base64,iVBORw0KGgo=") {
    Inline(mt, data, b64, _) => {
      assert_true(mt == "image/png", msg="媒体类型")
      assert_true(b64, msg="base64 标记")
      assert_true(data == "iVBORw0KGgo=", msg="载荷原样保留")
    }
    _ => panic()
  }
  match @resource.resolve("OEBPS/a.opf", "data:text/css,p%7Bmargin%3A0%7D") {
    Inline(mt, data, b64, _) => {
      assert_true(mt == "text/css", msg="css 媒体类型")
      assert_true(!b64, msg="非 base64")
      assert_true(data == "p{margin:0}", msg="百分号解码：" + data)
    }
    _ => panic()
  }
  assert_true(
    ref_is_invalid("OEBPS/a.opf", "data:text/plain"),
    msg="缺少逗号",
  )
}

///|
test "媒体类型推断" {
  assert_true(
    @resource.media_type_of("a/b/c.XHTML") == "application/xhtml+xml",
    msg="大小写无关",
  )
  assert_true(@resource.media_type_of("cover.JPG") == "image/jpeg", msg="jpg")
  assert_true(@resource.media_type_of("cover.jpeg") == "image/jpeg", msg="jpeg")
  assert_true(@resource.media_type_of("style.css") == "text/css", msg="css")
  assert_true(
    @resource.media_type_of("content.opf") == "application/oebps-package+xml",
    msg="opf",
  )
  assert_true(
    @resource.media_type_of("toc.ncx") == "application/x-dtbncx+xml",
    msg="ncx",
  )
  assert_true(
    @resource.media_type_of("font.woff2") == "font/woff2",
    msg="woff2",
  )
  assert_true(
    @resource.media_type_of("nope") == "application/octet-stream",
    msg="未知",
  )
  assert_true(
    @resource.is_markup_media("text/HTML"),
    msg="markup 大小写无关",
  )
  assert_true(@resource.is_image_media("image/svg+xml"), msg="svg 是图片")
  assert_true(@resource.is_font_media("font/otf"), msg="otf 是字体")
  assert_true(@resource.is_page_image("p01.png"), msg="页图判定")
  assert_true(!@resource.is_page_image("p01.txt"), msg="文本非页图")
}

///|
test "properties 多值" {
  assert_true(@resource.has_property("nav mathml", "nav"), msg="空格分隔")
  assert_true(
    @resource.has_property("scripted\tsvg", "svg"),
    msg="制表分隔",
  )
  assert_true(!@resource.has_property("nav", "svg"), msg="否定")
  assert_true(!@resource.has_property("", "nav"), msg="空串")
}

///|
/// B12：`allow_inline=false` 必须真的挡住 `data:` 内嵌。
test "B12 allow_inline=false 挡住内嵌资源" {
  let strict = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: false,
    inline_budget_bytes: 1024,
  }
  match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:text/plain;base64,aGk=", strict,
    ) {
    Invalid(reason) =>
      assert_true(
        @util.contains(reason, "不允许"),
        msg="原因应说明策略：" + reason,
      )
    Inline(_, _, _, _) => panic() // 旧实现会走到这里
    _ => panic()
  }
  // 默认策略允许内嵌。
  match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml",
      "data:text/plain;base64,aGk=",
      @resource.default_remote_policy(),
    ) {
    Inline(mt, _, is_b64, _) => {
      assert_true(mt == "text/plain", msg="媒体类型：" + mt)
      assert_true(is_b64, msg="标记为 base64")
    }
    _ => panic()
  }
}

///|
/// B12：方案名大小写无关——`DATA:` 不是远程资源；非 UTF-8 的二进制载荷
/// 也不该被当成「百分号解码失败」。
test "B12 大写 DATA 与二进制千分号载荷" {
  match @resource.resolve("OEBPS/ch1.xhtml", "DATA:text/plain,hi") {
    Inline(mt, payload, is_b64, _) => {
      assert_true(mt == "text/plain", msg="媒体类型：" + mt)
      assert_true(payload == "hi", msg="载荷：" + payload)
      assert_true(!is_b64, msg="非 base64")
    }
    _ => panic() // 旧实现归类为 Remote("data", …)
  }
  // 0xFF 0xFE 不是合法 UTF-8；旧实现返回 Invalid。
  match @resource.resolve("OEBPS/ch1.xhtml", "data:image/png,%FF%FE%00") {
    Inline(mt, _, _, _) =>
      assert_true(mt == "image/png", msg="二进制内嵌仍可用：" + mt)
    _ => panic()
  }
}

///|
/// B12：base64 预算按**解码后字节数**计算，不是编码字符数。
test "B12 base64 预算按解码字节计" {
  let policy = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 3,
  }
  // 4 个编码字符 = 3 字节，正好等于预算。
  match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:application/octet-stream;base64,AAAA", policy,
    ) {
    Inline(_, _, _, _) => ()
    _ => panic()
  }
  // 8 个编码字符 = 6 字节，超出预算；旧实现只比长度 8 > 3 也超，
  // 但 6 字节的载荷在预算 5 时旧实现会放过（8 > 5 仍超，改取 6）。
  let policy6 = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 6,
  }
  match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:application/octet-stream;base64,AAAAAAAA", policy6,
    ) {
    Inline(_, _, _, _) => ()
    _ => panic()
  }
  // 带 `==` 的 4 字符载荷只解出 1 字节。
  let policy1 = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 1,
  }
  match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:application/octet-stream;base64,AA==", policy1,
    ) {
    Inline(_, _, _, _) => ()
    _ => panic()
  }
}

///|
/// B12：`%FF`（1 字节 0xFF）与 `%25FF`（3 字节 `%FF`）必须通过公开接口
/// 返回不同的 Inline 载荷；合法 UTF-8 文本仍可读，但 `%` 被转义以保持单射。
test "B12 内嵌载荷保留源字节" {
  let ff = match @resource.resolve("OEBPS/ch1.xhtml", "data:image/png,%FF") {
    Inline(_, payload, is_b64, _) => {
      assert_true(!is_b64, msg="非 base64")
      payload
    }
    _ => panic()
  }
  let quoted = match
    @resource.resolve("OEBPS/ch1.xhtml", "data:image/png,%25FF") {
    Inline(_, payload, is_b64, _) => {
      assert_true(!is_b64, msg="非 base64")
      payload
    }
    _ => panic()
  }
  assert_true(
    ff != quoted,
    msg="两种源字节不得折叠：" + ff + " / " + quoted,
  )
  assert_true(ff == "%FF", msg="二进制规范串：" + ff)
  assert_true(quoted == "%25FF", msg="文本规范串：" + quoted)
  match @resource.resolve("OEBPS/ch1.xhtml", "data:text/plain,%E4%B8%AD%25FF") {
    Inline(_, payload, _, _) =>
      assert_true(payload == "中%25FF", msg="UTF-8 文本：" + payload)
    _ => panic()
  }
}

///|
/// B12：base64 字符的百分号编码应先解为字节；`QQ==` 与 `QQ%3D%3D`
/// 同为 1 字节，且在 1 字节预算下都应通过。
test "B12 base64 百分号编码等价" {
  let policy = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 1,
  }
  let plain = match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:application/octet-stream;base64,QQ==", policy,
    ) {
    Inline(_, payload, is_b64, _) => {
      assert_true(is_b64, msg="base64 标记")
      payload
    }
    _ => panic()
  }
  let quoted = match
    @resource.resolve_with(
      "OEBPS/ch1.xhtml", "data:application/octet-stream;base64,QQ%3D%3D", policy,
    ) {
    Inline(_, payload, is_b64, _) => {
      assert_true(is_b64, msg="base64 标记")
      payload
    }
    _ => panic()
  }
  assert_true(plain == "QQ==", msg="规范 base64：" + plain)
  assert_true(quoted == plain, msg="百分号编码应等价：" + quoted)
}

///|
/// B12：相对引用里的查询串不是文件名的一部分；恢复出路径的同时留下诊断。
test "B12 相对引用的查询串被忽略并留下诊断" {
  let (r, notes) = @resource.resolve_reported(
    "OEBPS/content.opf",
    "ch1.xhtml?v=2",
    @resource.default_remote_policy(),
  )
  match r {
    InArchive(p) =>
      assert_true(p == "OEBPS/ch1.xhtml", msg="路径不含查询串：" + p)
    _ => panic()
  }
  assert_true(notes.length() >= 1, msg="应留下诊断")
}

///|
/// 上跳守卫必须在规范化之前判定：截断在根仍保留兼容，但不能静默。
test "越根引用仍截断到根，但留下上跳诊断" {
  let (r, notes) = @resource.resolve_reported(
    "OEBPS/a.opf",
    "../../escape.xhtml",
    @resource.default_remote_policy(),
  )
  match r {
    InArchive(p) => assert_eq(p, "escape.xhtml")
    _ => panic()
  }
  let mut escaped_note = false
  for note in notes {
    if @util.contains(note, "上跳越过归档根") {
      escaped_note = true
    }
  }
  assert_true(escaped_note, msg="越根必须留下诊断，不能静默截断")
  // 普通上跳未越根时不应误报。
  let (_, normal_notes) = @resource.resolve_reported(
    "OEBPS/text/ch1.xhtml",
    "../style.css",
    @resource.default_remote_policy(),
  )
  for note in normal_notes {
    assert_true(
      !@util.contains(note, "上跳越过归档根"),
      msg="未越根不应告警：" + note,
    )
  }
}

///|
/// E07：`data:` 的 MIME 参数必须保真，charset 决定下游如何解释字节。
test "E07 data URI 保留 MIME 参数" {
  match
    @resource.resolve("OEBPS/a.xhtml", "data:text/plain;charset=iso-8859-1,hi") {
    Inline(mt, payload, is_b64, params) => {
      assert_true(mt == "text/plain", msg="媒体类型：" + mt)
      assert_true(payload == "hi", msg="载荷：" + payload)
      assert_true(!is_b64, msg="非 base64")
      assert_true(params == "charset=iso-8859-1", msg="参数：" + params)
    }
    _ => panic()
  }
}

///|
/// E08：base64 载荷里的空白不能计入预算，实际解码 1 字节即应放行。
test "E08 forgiving base64 空白不计入预算" {
  let policy = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 1,
  }
  match
    @resource.resolve_with(
      "OEBPS/a.xhtml", "data:text/plain;base64,QQ%3D%3D%20", policy,
    ) {
    Inline(_, _, is_b64, _) =>
      assert_true(is_b64, msg="带空白的 base64 仍应识别")
    Invalid(reason) =>
      assert_true(false, msg="1 字节不应被拒：" + reason)
    _ => assert_true(false, msg="应归类为内嵌")
  }
}

///|
/// E09：EPUB 核心媒体类型表列明的字体别名必须被字体判定接受。
test "E09 核心媒体类型的字体别名" {
  for
    mt in [
      "application/vnd.ms-opentype", "application/font-woff", "application/font-woff2",
      "application/x-font-woff",
    ] {
    assert_true(@resource.is_font_media(mt), msg="应识别字体：" + mt)
  }
}

///|
/// S5：data: 载荷必须在任何百分号解码分配之前按预算拒绝。
test "S5 data URI 载荷解码前预检预算" {
  let policy = @resource.RemotePolicy::{
    allow_remote: false,
    allow_inline: true,
    inline_budget_bytes: 1024,
  }
  let mut payload = ""
  let mut i = 0
  while i < 65536 {
    payload = payload + "A"
    i = i + 1
  }
  let href = "data:text/plain," + payload
  match @resource.resolve_with("OEBPS/ch1.xhtml", href, policy) {
    Invalid(reason) =>
      assert_true(
        @util.contains(reason, "解码前"),
        msg="应在解码前拒绝：" + reason,
      )
    Inline(_, _, _, _) =>
      assert_true(false, msg="超大载荷不应分配后才拒绝")
    _ => assert_true(false, msg="应归类为 Invalid")
  }
}

///|
/// P6：百分号编码的 `#` / `?` 必须先解码再剥离，不能当文件名查 ZIP。
test "P6 百分号编码的片段与查询串先解码" {
  match @resource.resolve("OEBPS/ch1.xhtml", "ch1.xhtml%23sec_2") {
    InArchive(p) => assert_true(p == "OEBPS/ch1.xhtml", msg=p)
    _ => assert_true(false, msg="编码锚点应解析到当前文档")
  }
  match @resource.resolve("OEBPS/ch1.xhtml", "ch1.xhtml%3Fv=2") {
    InArchive(p) => assert_true(p == "OEBPS/ch1.xhtml", msg=p)
    _ => assert_true(false, msg="编码查询串应解析到当前文档")
  }
}
