///|
/// XML 子集解析（OPF / container.xml / NCX / XHTML 章节通用）。
///
/// 首选 `moonbit-community/XMLParser`。本包是**同接口的本地实现**，
/// 理由写在 `docs/ARCHITECTURE.md` 的「依赖取舍」：
/// 1. 预研沙箱无法联网取包，主线代码必须能在零外部依赖下编译并跑测试；
/// 2. EPUB 只需要 XML 1.0 的良构子集：不读取外部 DTD、不包含参数实体、不做验证；
/// 3. 接口做成 `Element`/`Node` 树 + 纯函数访问器，换实现时只需替换本包。
///
/// 实体处理遵循 EPUB 3.3「XML conformance」条款与 XML 1.0 §2.8：
/// - 支持 DOCTYPE 内部子集声明的**内部一般实体**（`<!ENTITY name "value">`），
///   文本与属性值中按 XML 规则展开——这是合法 EPUB 输入的一部分；
/// - 拒绝**外部实体声明**（SYSTEM / PUBLIC，含网络与 file URL），
///   规范原文「MUST NOT contain external entity declarations in the internal DTD subset」，
///   防止 XXE；
/// - 参数实体按**出现位置**区分：`<!ENTITY % n "v">` 声明与声明之间的 `%n;`
///   引用是良构的，非验证处理器不要求包含，故不展开；标记声明**内部**的
///   `%n;`（含实体值内）违反 WFC「PEs in Internal Subset」，strict 报错、
///   lenient 按脏输入恢复；
/// - 命名空间按 XML Namespaces 1.0 解析：每个元素记录作用域内 `xmlns` 绑定，
///   标准词汇按 `{URI}local name` 识别（见 `namespace_uri` / `element_is`），
///   未声明前缀的历史语料按 local name 兼容。
///
/// `lenient` 模式（已知风险「真实 EPUB 语料比预期脏」的缓解）：
/// - 未识别的命名实体按字面保留；
/// - HTML 空元素（`br`/`img`/`meta` …）允许不写自闭合斜杠；
/// - 结束标签大小写与开始标签不一致时按 ASCII 大小写无关匹配；
/// - 内部子集标记声明内的参数实体引用、`]]>` 字符数据、注释内 `--` 不报错。
/// 外部实体声明在两种模式下都拒绝。
#derive(Debug, Eq)
pub(all) struct Element {
  tag : String
  attrs : Array[(String, String)]
  children : Array[Node]
  /// 该元素作用域内有效的命名空间绑定（prefix -> URI，默认命名空间用 "" 键）。
  /// 含祖先继承 + 自身 xmlns 声明；用于按 XML Namespaces 判定元素身份。
  ns : Array[(String, String)]
}

///|
#derive(Debug, Eq)
pub(all) enum Node {
  EElement(Element)
  EText(String)
  /// 处理指令：`<?target data?>`。EPUB 正文里常用 `<?pagebreak?>` 一类指令
  /// 标记位置，宿主需要能查到它们；旧实现整段丢弃，DOM 里无从回查（X5）。
  EPi(String, String)
}

///|
#derive(Debug, Eq)
pub(all) struct ParseOptions {
  lenient : Bool
}

///|
/// XML 命名空间 URI（XML Namespaces 1.0 §3）。
const XML_NS_URI : String = "http://www.w3.org/XML/1998/namespace"

///|
/// xmlns 自身的保留 URI（XML Namespaces 1.0 §3）。
const XMLNS_NS_URI : String = "http://www.w3.org/2000/xmlns/"

///|
pub fn strict_options() -> ParseOptions {
  ParseOptions::{ lenient: false, }
}

///|
pub fn lenient_options() -> ParseOptions {
  ParseOptions::{ lenient: true, }
}

///|
priv struct XP {
  src : Array[Char]
  mut pos : Int32
  mut depth : Int32
  opts : ParseOptions
  /// DOCTYPE 内部子集声明的内部实体：name -> value。外部实体不进表。
  entities : Array[(String, String)]
  /// 内部参数实体 `<!ENTITY % name "value">` 的声明表。EPUB 3.3 §3.9 只禁
  /// 「外部实体声明」，声明本身合法。
  ///
  /// 参数实体引用只在内部子集的 DeclSep 位置（标记声明之间）被**包含**：
  /// 替换文本按标记重新扫描，其中的声明进入实体表——这与 Expat 等非验证
  /// 处理器一致，也是「`%defs;` 里声明的一般实体能在正文引用」的前提。
  param_entities : Array[(String, String)]
  /// 内部 ATTLIST 声明的属性（name / 类型 / 默认值），用于 X6 的默认属性
  /// 与按类型归一化。非验证处理器不要求读取它们，但读了就要按规范使用。
  attdecls : Array[AttDecl]
  /// 实体替换递归深度；避免自引用实体无限展开。
  entity_depth : Int32
  /// 全局展开预算（剩余字符数）。所有由实体替换产生的文本与标记共享它：
  /// 深度上限挡不住「每层放大 N 倍」的实体炸弹，ZIP 解包预算也管不到
  /// 解析阶段的分配（X12）。数组容器让正文/属性/替换文本的子解析器共享。
  budget : Array[Int32]
}

///|
/// 单个文档的实体展开总字符上限。真实 EPUB 的 DTD 实体只占极小体积，
/// 4 MiB 足够；超过即返回可区分错误，而不是把内存吃光。
const EXPANSION_BUDGET : Int32 = 4194304

///|
/// 从共享预算中预扣 `n` 个字符。必须在分配替换文本之前调用。
fn charge_budget(budget : Array[Int32], n : Int32) -> Result[Unit, String] {
  let left = budget[0] - n
  if left < 0 {
    return Err(
      "实体展开预算耗尽（上限 " +
      EXPANSION_BUDGET.to_string() +
      " 字符）",
    )
  }
  budget[0] = left
  Ok(())
}

///|
fn charge_expansion(p : XP, n : Int32) -> Result[Unit, String] {
  charge_budget(p.budget, n)
}

///|
/// ATTLIST 里一条属性声明的类型（XML 1.0 §3.3.1）。
///
/// 类型决定属性值归一化（§3.3.3）：CDATA 只把字面空白字符换成空格；
/// 其余类型（NMTOKEN(S)、ID(REF(S))、ENTITY(IES)、枚举）还要去掉首尾空白
/// 并把连续空白折成一个空格。
#derive(Eq)
priv enum AttType {
  ACData
  ATokenized
}

///|
/// ATTLIST 里一条属性声明。`default` 为 `None` 表示 #IMPLIED / #REQUIRED。
priv struct AttDecl {
  elem : String
  name : String
  ty : AttType
  default : String?
}

///|
/// 解析整篇文档：允许 `<?xml?>`、注释、`<!DOCTYPE ...>` 前言，要求恰好一个根元素。
pub fn parse_document(text : String) -> Result[Element, String] {
  parse_document_with(text, strict_options())
}

///|
/// 语料解析推荐入口：脏 EPUB 用 lenient，仍失败再降级（出口条件「不 panic」）。
pub fn parse_document_lenient(text : String) -> Result[Element, String] {
  parse_document_with(text, lenient_options())
}

///|
/// XML 1.0 §2.11 End-of-Line Handling：解析前把 `\r\n` 与单独的 `\r`
/// 都归一成 `\n`。规范化后再做属性值空白处理，`k="x\r\ny"` 才会得到
/// 一个空格而不是两个。
fn normalize_line_ends(text : String) -> String {
  if !@util.contains(text, "\r") {
    return text
  }
  let cs = @util.to_chars(text)
  let out : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] == '\r' {
      if i + 1 < n && cs[i + 1] == '\n' {
        i = i + 1
      }
      out.push('\n')
    } else {
      out.push(cs[i])
    }
    i = i + 1
  }
  @util.from_chars(out)
}

///|
pub fn parse_document_with(
  text : String,
  opts : ParseOptions,
) -> Result[Element, String] {
  // XML 1.0 §2.11 行尾归一：外部的 CRLF / 单独 CR 在解析前一律变成 LF。
  // 归一放在入口做，正文、属性值、实体值就不会各自出现「CR 保留」「CRLF 变
  // 两个空格」的分歧。
  let src = @util.to_chars(normalize_line_ends(text))
  let p = XP::{
    src,
    pos: 0,
    depth: 0,
    opts,
    entities: [],
    param_entities: [],
    attdecls: [],
    entity_depth: 0,
    budget: [EXPANSION_BUDGET],
  }
  // U+FEFF 签名（BOM）是编码标记（XML 1.0 §4.3.3），不属于文档字符；
  // 带 BOM 的合法文档不能因为第一个字符不是 '<' 被拒。
  if p.src.length() > 0 && @util.char_to_int(p.src[0]) == 0xfeff {
    p.pos = 1
  }
  // XML 1.0 §2.2 Char 产生式对整个文档生效：控制字符即使出现在注释或
  // 属性值里也是非良构。strict 报错，lenient 留给真实脏语料。
  if !opts.lenient {
    let mut i = p.pos
    while i < p.src.length() {
      if !is_xml_char(@util.char_to_int(p.src[i])) {
        return Err(
          "第 " +
          i.to_string() +
          " 个字符处：出现 XML Char 产生式不允许的码位 U+" +
          @util.char_to_int(p.src[i]).to_string(),
        )
      }
      i = i + 1
    }
  }
  let doc_start = p.pos
  let prolog_pis : Array[(String, String)] = []
  match skip_prolog(p, true, doc_start, prolog_pis) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  if p.pos >= p.src.length() {
    return Err("文档为空或只有前言")
  }
  let root = match parse_element(p, []) {
    Ok(__try_v_1) => __try_v_1
    Err(__try_e_1) => return Err(__try_e_1)
  }
  // prolog 产生式：doctypedecl 只能出现在根元素之前；根元素之后只允许 Misc。
  let epilog_pis : Array[(String, String)] = []
  match skip_prolog(p, false, doc_start, epilog_pis) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  if p.pos != p.src.length() {
    return Err(
      "第 " +
      p.pos.to_string() +
      " 个字符处：根元素之后存在多余内容 '" +
      @util.char_to_string(p.src[p.pos]) +
      "'",
    )
  }
  // 根元素前后的 PI 也曾被整体丢弃，宿主再也查不到（X5）。Element 没有
  // 文档级子节点字段，为避免破坏公开结构，把它们按文档顺序挂到根元素
  // children 的首尾；元素内部的 PI 本来就按原位置保留。
  if prolog_pis.length() == 0 && epilog_pis.length() == 0 {
    return Ok(root)
  }
  let kids : Array[Node] = []
  for pi in prolog_pis {
    kids.push(EPi(pi.0, pi.1))
  }
  for node in root.children {
    kids.push(node)
  }
  for pi in epilog_pis {
    kids.push(EPi(pi.0, pi.1))
  }
  Ok(Element::{ tag: root.tag, attrs: root.attrs, children: kids, ns: root.ns, })
}

///|
/// 正文、nav、NCX 的统一入口：**先 strict，失败才 lenient**。
/// 返回 `(结果, 降级诊断)`：strict 成功时诊断为 `None`；宽松恢复成功时
/// 带上 strict 的原始错误，调用方必须把它作为告警暴露出来（X4）。
/// 两种模式都失败时返回宽松模式的错误——它通常是更贴近脏输入的描述。
pub fn parse_document_strict_first(
  text : String,
) -> (Result[Element, String], String?) {
  match parse_document_with(text, strict_options()) {
    Ok(root) => (Ok(root), None)
    Err(strict_error) =>
      match parse_document_with(text, lenient_options()) {
        Ok(root) => (Ok(root), Some(strict_error))
        Err(e) => (Err(e), None)
      }
  }
}

///|
/// 片段里的 XML 声明不能留在包装后的文档里：`<?xml ...?>` 只允许出现在
/// 文档第一个字符，包一层 `<moonread-fragment>` 后位置必然不为 0，strict
/// 与 lenient 都会报「XML 声明只能出现在文档开头」，于是 core 的宽松重试
/// 形同虚设。XHTML 章节几乎都带声明，这里在包装前把它剥掉；声明本身不是
/// 内容节点，按 XML 1.0 §2.8 也不属于外部解析实体。
fn strip_fragment_xml_decl(text : String) -> String {
  let cs = @util.to_chars(text)
  let n = cs.length()
  let mut i = 0
  if n > 0 && @util.char_to_int(cs[0]) == 0xfeff {
    i = 1
  }
  if !@util.matches_at(cs, i, @util.to_chars("<?xml")) {
    return text
  }
  // 声明名后必须是空白或 `?>`，避免把 `<?xml-stylesheet?>` 当声明剥掉。
  if i + 5 >= n || !(@util.is_xml_space(cs[i + 5]) || cs[i + 5] == '?') {
    return text
  }
  let mut j = i + 5
  let mut quote : Char? = None
  while j < n {
    let c = cs[j]
    match quote {
      Some(q) => if c == q { quote = None }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
        } else if c == '?' && j + 1 < n && cs[j + 1] == '>' {
          return @util.from_chars(@util.slice_chars(cs, j + 2, n))
        }
    }
    j = j + 1
  }
  // 声明未闭合：原样交回解析器报错，不在这里吞掉畸形输入。
  text
}

///|
/// 解析一个外部解析片段（章节正文常见做法：只有一段 body 内容）。
pub fn parse_fragment(
  text : String,
  opts : ParseOptions,
) -> Result[Element, String] {
  parse_document_with(
    "<moonread-fragment>" +
    strip_fragment_xml_decl(text) +
    "</moonread-fragment>",
    opts,
  )
}

///|
fn cur(p : XP) -> Char? {
  at(p, p.pos)
}

///|
fn at(p : XP, i : Int32) -> Char? {
  if i >= 0 && i < p.src.length() {
    Some(p.src[i])
  } else {
    None
  }
}

///|
fn err_at(p : XP, msg : String) -> Result[Element, String] {
  Err("第 " + p.pos.to_string() + " 个字符处：" + msg)
}

///|
fn err_at_str(p : XP, msg : String) -> Result[String, String] {
  Err("第 " + p.pos.to_string() + " 个字符处：" + msg)
}

///|
fn err_at_unit(p : XP, msg : String) -> Result[Unit, String] {
  Err("第 " + p.pos.to_string() + " 个字符处：" + msg)
}

///|
/// 跳过注释。XML 1.0 §2.5：注释体内不得出现 `--`（它只能是结束标记的开头）；
/// strict 模式报告为错误，lenient 保留给真实语料。
fn skip_comment(p : XP) -> Result[Unit, String] {
  let n = p.src.length()
  let start = p.pos
  let mut i = p.pos + 4
  while i + 1 < n {
    if p.src[i] == '-' && p.src[i + 1] == '-' {
      if i + 2 < n && p.src[i + 2] == '>' {
        p.pos = i + 3
        return Ok(())
      }
      if !p.opts.lenient {
        return Err(
          "第 " +
          i.to_string() +
          " 个字符处：注释内不得出现 '--'（XML 1.0 §2.5）",
        )
      }
    }
    i = i + 1
  }
  Err(
    "第 " + start.to_string() + " 个字符处：未找到终止标记 '-->'",
  )
}

///|
fn starts_here(p : XP, lit : String) -> Bool {
  @util.matches_at(p.src, p.pos, @util.to_chars(lit))
}

///|
fn skip_ws(p : XP) -> Unit {
  let n = p.src.length()
  let mut i = p.pos
  while i < n && @util.is_xml_space(p.src[i]) {
    i = i + 1
  }
  p.pos = i
}

///|
/// 跳过前言：空白、`<?...?>`、`<!--...-->`、`<!DOCTYPE ...>`（含内部子集）。
/// 前言中的语法错误（未闭合、禁止的外部实体）必须原样上抛，
/// 否则会被后面的根元素解析误报成「期望名称」。
/// `allow_doctype=false` 用于根元素之后：此时 Misc 不含 doctypedecl。
/// XML 1.0 §2.8 prolog：doctypedecl 至多出现一次；XMLDecl 只能是文档的第一个
/// 构成（PITarget "xml" 为保留名，不能当作普通处理指令出现在别处）。
fn skip_prolog(
  p : XP,
  allow_doctype : Bool,
  doc_start : Int32,
  pis : Array[(String, String)],
) -> Result[Unit, String] {
  let n = p.src.length()
  let mut keep = true
  let mut seen_doctype = false
  while keep && p.pos < n {
    skip_ws(p)
    if starts_here(p, "<!--") {
      match skip_comment(p) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    } else if starts_here(p, "<?") {
      let is_decl = pi_target(p) == "xml"
      if is_decl && !(allow_doctype && p.pos == doc_start) {
        return err_at_unit(
          p, "XML 声明只能出现在文档开头（PITarget 'xml' 为保留名，Misc 不含 XMLDecl）",
        )
      }
      // XMLDecl 的 body 从 `<?xml` 之后开始；普通 PI 从 `<?` 之后开始。
      let body_start = p.pos + (if is_decl { 5 } else { 2 })
      let generic_body_start = p.pos + 2
      match skip_until(p, "?>") {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      if !is_decl {
        let body = @util.from_chars(
          @util.slice_chars(p.src, generic_body_start, p.pos - 2),
        )
        let pi = split_pi(body)
        if !p.opts.lenient && !valid_pi_target(pi.0) {
          return err_at_unit(
            p,
            "处理指令目标不合 PITarget 产生式：'" + pi.0 + "'",
          )
        }
        pis.push(pi)
      }
      if is_decl {
        let body = @util.from_chars(
          @util.slice_chars(p.src, body_start, p.pos - 2),
        )
        match validate_xml_decl(p, body) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      }
    } else if starts_here(p, "<!") {
      if !allow_doctype {
        return err_at_unit(p, "根元素之后不允许出现 DOCTYPE")
      }
      if seen_doctype {
        return err_at_unit(
          p, "文档中出现了第二个 DOCTYPE（prolog 至多一个 doctypedecl）",
        )
      }
      if !starts_here(p, "<!DOCTYPE") {
        return err_at_unit(
          p, "前言中只允许注释、处理指令与 DOCTYPE",
        )
      }
      seen_doctype = true
      match skip_doctype(p) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    } else {
      keep = false
    }
  }
  Ok(())
}

///|
/// XML 1.0 §2.8 XMLDecl 产生式：`<?xml S version Eq VersionInfo
/// (S EncodingDecl)? (S SDDecl)? S? ?>`。原先直接 `skip_until("?>")`，
/// 连 `<?xml?>` 这种 EPUBCheck 报 FATAL 的写法都算通过（X7）。
fn validate_xml_decl(p : XP, body : String) -> Result[Unit, String] {
  if p.opts.lenient {
    return Ok(())
  }
  let cs = @util.to_chars(body)
  let n = cs.length()
  if n == 0 || !@util.is_xml_space(cs[0]) {
    return Err("XML 声明的 'xml' 之后必须有空白与 version 伪属性")
  }
  let names : Array[String] = []
  let values : Array[String] = []
  let mut i = 0
  while true {
    let ws_from = i
    while i < n && @util.is_xml_space(cs[i]) {
      i = i + 1
    }
    let had_ws = i > ws_from
    if i >= n {
      break
    }
    // XMLDecl 的每个伪属性之间必须有至少一个 S。旧实现跳过空白后
    // 不检查是否真的出现过，于是 `version="1.0"standalone="yes"` 被接受。
    if names.length() > 0 && !had_ws {
      return Err(
        "XML 声明的伪属性 '" +
        names[names.length() - 1] +
        "' 后缺少空白",
      )
    }
    // 伪属性名必须以 NameStartChar 开头（XML-05）。
    if i >= n || !is_name_start_char(cs[i]) {
      return Err("XML 声明里的伪属性名不合法")
    }
    let name_start = i
    while i < n && is_name_char(cs[i]) {
      i = i + 1
    }
    let name = @util.from_chars(@util.slice_chars(cs, name_start, i))
    while i < n && @util.is_xml_space(cs[i]) {
      i = i + 1
    }
    if i >= n || cs[i] != '=' {
      return Err("XML 声明的伪属性 '" + name + "' 缺少 '='")
    }
    i = i + 1
    while i < n && @util.is_xml_space(cs[i]) {
      i = i + 1
    }
    if i >= n || (cs[i] != '"' && cs[i] != '\'') {
      return Err("XML 声明的伪属性 '" + name + "' 的值必须加引号")
    }
    let quote = cs[i]
    i = i + 1
    let value_start = i
    while i < n && cs[i] != quote {
      i = i + 1
    }
    if i >= n {
      return Err("XML 声明的伪属性 '" + name + "' 引号未闭合")
    }
    names.push(name)
    values.push(@util.from_chars(@util.slice_chars(cs, value_start, i)))
    i = i + 1
  }
  if names.length() == 0 ||
    names[0] != "version" ||
    (values[0] != "1.0" && values[0] != "1.1") {
    return Err("XML 声明必须以 version=\"1.0\" 开头")
  }
  // §2.8：(S EncodingDecl)? (S SDDecl)?，两个字段彼此独立。
  // `<?xml version="1.0" standalone="yes"?>` 合法，旧实现强制第二位必须是
  // encoding，反而拒绝合法声明。
  if names.length() >= 2 {
    if names[1] == "encoding" {
      if !is_enc_name(values[1]) {
        return Err(
          "XML 声明的 encoding 名称不合 EncName 文法：" + values[1],
        )
      }
      if names.length() >= 3 &&
        (names[2] != "standalone" || (values[2] != "yes" && values[2] != "no")) {
        return Err("XML 声明的 standalone 只能是 yes 或 no")
      }
    } else if names[1] == "standalone" {
      if values[1] != "yes" && values[1] != "no" {
        return Err("XML 声明的 standalone 只能是 yes 或 no")
      }
      // §2.8：(S EncodingDecl)? (S SDDecl)? —— standalone 之后不得再有伪属性，
      // 旧实现放行 `standalone="yes" encoding="UTF-8"` 与 `junk="1"`（XML-05）。
      if names.length() >= 3 {
        return Err(
          "XML 声明在 standalone 之后不得再出现伪属性 '" +
          names[2] +
          "'",
        )
      }
    } else {
      return Err(
        "XML 声明第二个伪属性只能是 encoding 或 standalone",
      )
    }
  }
  if names.length() > 3 {
    return Err("XML 声明出现多余的伪属性")
  }
  Ok(())
}

///|
/// XML 1.0 §4.3.3 EncName ::= [A-Za-z] ([A-Za-z0-9._] | '-')*
fn is_enc_name(s : String) -> Bool {
  let cs = @util.to_chars(s)
  if cs.length() == 0 ||
    !((cs[0] >= 'a' && cs[0] <= 'z') || (cs[0] >= 'A' && cs[0] <= 'Z')) {
    return false
  }
  let mut i = 1
  while i < cs.length() {
    let c = cs[i]
    if !((c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '.' ||
      c == '_' ||
      c == '-') {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// PITarget ::= Name - (('X'|'x')('M'|'m')('L'|'l'))。
/// strict 不能接受空目标或以数字开头的目标（X7）；XML Namespaces 1.0 §6 另
/// 规定 PI 目标不得包含 ':'（XML-07）。
fn valid_pi_target(target : String) -> Bool {
  if target.length() == 0 || @util.ascii_lower(target) == "xml" {
    return false
  }
  let cs = @util.to_chars(target)
  if cs[0] == ':' || !is_name_start_char(cs[0]) {
    return false
  }
  let mut i = 1
  while i < cs.length() {
    if cs[i] == ':' || !is_name_char(cs[i]) {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 读取 `<?` 之后的 PITarget（ASCII 小写）。调用方保证当前位置是 `<?`。
fn pi_target(p : XP) -> String {
  let n = p.src.length()
  let mut j = p.pos + 2
  while j < n && is_name_char(p.src[j]) {
    j = j + 1
  }
  @util.ascii_lower(@util.from_chars(@util.slice_chars(p.src, p.pos + 2, j)))
}

///|
fn skip_until(p : XP, term : String) -> Result[Unit, String] {
  let pat = @util.to_chars(term)
  let n = p.src.length()
  // 调用方已确认位于起始标记处；从标记内第二个字符开始找终止串，
  // 这样 `<!--`、`<?`、`<!` 三种起始长度都无需区分。
  let mut i = p.pos + 1
  while i + pat.length() <= n {
    if @util.matches_at(p.src, i, pat) {
      p.pos = i + pat.length()
      return Ok(())
    }
    i = i + 1
  }
  Err(
    "第 " +
    p.pos.to_string() +
    " 个字符处：未找到终止标记 '" +
    term +
    "'",
  )
}

///|
/// `<!DOCTYPE ...>`：处理内部子集 `[ ... ]`（其中可能出现 `>`），
/// 收集合法内部实体声明；外部实体声明按 EPUB 3.3 规范拒绝。
///
/// 扫描按 XML 词法跳过引号、注释与 PI：实体值中的 `]` 不能提前结束内部
/// 子集，注释中的 `<!ENTITY … SYSTEM …>` 也不是声明。真正的声明收集
/// 由 `parse_internal_subset` 完成（那里同样跳过注释与引号）。
fn skip_doctype(p : XP) -> Result[Unit, String] {
  let n = p.src.length()
  let doctype_from = p.pos
  if !p.opts.lenient {
    // doctypedecl ::= '<!DOCTYPE' S Name (S ExternalID)? S? ('[' intSubset ']' S?)? '>'
    // Name 与前面的 S 都不能省：`<!DOCTYPE>` 不是合法声明（X7）。
    let mut k = doctype_from + 9
    if k >= n || !@util.is_xml_space(p.src[k]) {
      return Err("DOCTYPE 关键字后必须有空白与根元素名")
    }
    while k < n && @util.is_xml_space(p.src[k]) {
      k = k + 1
    }
    if k >= n || !is_name_start_char(p.src[k]) {
      return Err("DOCTYPE 缺少根元素名")
    }
  }
  let mut i = p.pos + 2
  let mut in_subset = false
  let mut seen_subset = false
  let mut subset_start = 0
  let mut subset_end = -1
  let mut quote : Char? = None
  let mut in_comment = false
  let mut in_pi = false
  let mut in_cond = false
  let comment_start = @util.to_chars("<!--")
  let comment_end = @util.to_chars("-->")
  let pi_start = @util.to_chars("<?")
  let pi_end = @util.to_chars("?>")
  // 条件段 `<![INCLUDE[…]]>` 是一个词法单位，其中的 `[` 不能当成内部子集
  // 的第二个 `[`（XML-04）。整体跳过，交给 scan_subset 报「不允许条件段」。
  let cond_start = @util.to_chars("<![")
  let cond_end = @util.to_chars("]]>")
  while i < n {
    if in_cond {
      if @util.matches_at(p.src, i, cond_end) {
        in_cond = false
        i = i + 3
      } else {
        i = i + 1
      }
      continue
    }
    if in_comment {
      if @util.matches_at(p.src, i, comment_end) {
        in_comment = false
        i = i + 3
      } else {
        i = i + 1
      }
      continue
    }
    if in_pi {
      if @util.matches_at(p.src, i, pi_end) {
        in_pi = false
        i = i + 2
      } else {
        i = i + 1
      }
      continue
    }
    match quote {
      Some(q) => {
        if p.src[i] == q {
          quote = None
        }
        i = i + 1
        continue
      }
      None => ()
    }
    if @util.matches_at(p.src, i, comment_start) {
      in_comment = true
      i = i + 4
      continue
    }
    if @util.matches_at(p.src, i, pi_start) {
      in_pi = true
      i = i + 2
      continue
    }
    if @util.matches_at(p.src, i, cond_start) {
      in_cond = true
      i = i + 3
      continue
    }
    let c = p.src[i]
    if c == '"' || c == '\'' {
      quote = Some(c)
      i = i + 1
      continue
    }
    if c == '[' {
      // doctypedecl 至多一个内部子集：第二个 `[` 或子集内的 `[` 在 strict 下
      // 报错（否则第二组会覆盖第一组的 subset_start / subset_end），lenient
      // 保留第一组（XML-04）。
      if !in_subset && !seen_subset {
        in_subset = true
        seen_subset = true
        subset_start = i + 1
      } else if !p.opts.lenient {
        return Err(
          "DOCTYPE 只能有一个内部子集（XML 1.0 §2.8 doctypedecl）",
        )
      }
    } else if c == ']' && in_subset {
      in_subset = false
      subset_end = i
    } else if c == '>' && !in_subset {
      // `]` 与 `>` 之间只允许 S（XML-04）。
      if !p.opts.lenient && subset_end >= 0 {
        let mut t = subset_end + 1
        while t < i {
          if !@util.is_xml_space(p.src[t]) {
            return Err(
              "DOCTYPE 内部子集 ']' 之后只允许空白，实际出现 '" +
              @util.char_to_string(p.src[t]) +
              "'（XML 1.0 §2.8）",
            )
          }
          t = t + 1
        }
      }
      if !p.opts.lenient {
        match
          validate_doctype_head(
            p,
            doctype_from,
            if subset_start > 0 {
              subset_start - 1
            } else {
              i
            },
          ) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      }
      if subset_start > 0 {
        match parse_internal_subset(p, subset_start, subset_end) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      }
      // DOCTYPE 声明了 W3C 的 XHTML DTD 时，把该 DTD 引入的命名实体
      // 词表**离线**装进实体表：`&eacute;` / `&copy;` 在这类文档里合法，
      // 旧实现只认 5 个 XML 预定义实体，正文于是显示字面的 `Caf&eacute;`（B14）。
      // 内部子集先解析、词表后追加，所以文档自己声明的同名单实体优先。
      // 只用 DOCTYPE 头部判定：含内部子集时截到 `[` 之前，避免子集或注释里的
      // DTD 名字误触发装入 252 个 XHTML 实体（XML-08）。
      let head_end = if subset_start > 0 { subset_start - 1 } else { i + 1 }
      let doctype = @util.from_chars(
        @util.slice_chars(p.src, doctype_from, head_end),
      )
      if declares_xhtml_dtd(doctype) {
        for ent in xhtml_entities() {
          p.entities.push(ent)
        }
      }
      p.pos = i + 1
      return Ok(())
    }
    i = i + 1
  }
  Err("第 " + p.pos.to_string() + " 个字符处：DOCTYPE 未闭合")
}

///|
/// doctypedecl ::= '<!DOCTYPE' S Name (S ExternalID)? S? ('[' intSubset ']' S?)? '>'
/// strict 必须核验头部：旧实现只找配对的 '>'，接受 `<!DOCTYPE x SYSTEM>`、
/// `<!DOCTYPE x PUBLIC "a">` 这类不合文法的声明（X10）。
fn validate_doctype_head(
  p : XP,
  from : Int32,
  to : Int32,
) -> Result[Unit, String] {
  let mut i = from + 9
  if i >= to || !@util.is_xml_space(p.src[i]) {
    return Err("DOCTYPE 关键字后必须有空白与根元素名")
  }
  while i < to && @util.is_xml_space(p.src[i]) {
    i = i + 1
  }
  if i >= to || !is_name_start_char(p.src[i]) {
    return Err("DOCTYPE 缺少根元素名")
  }
  while i < to && is_name_char(p.src[i]) {
    i = i + 1
  }
  let ws_from = i
  while i < to && @util.is_xml_space(p.src[i]) {
    i = i + 1
  }
  if i >= to {
    return Ok(())
  }
  // 根元素名与 ExternalID 之间必须有 S（doctypedecl ::= '<!DOCTYPE' S Name
  // (S ExternalID)? ...）。
  if i == ws_from {
    return Err("DOCTYPE 根元素名之后必须有空白")
  }
  if dtd_lit_at(p.src, i, to, "SYSTEM") {
    i = i + 6
    let kw_end = i
    while i < to && @util.is_xml_space(p.src[i]) {
      i = i + 1
    }
    if i == kw_end {
      return Err("DOCTYPE SYSTEM 关键字后必须有空白与系统标识符")
    }
    i = match dtd_read_literal_end(p.src, i, to, "DOCTYPE 系统标识符") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    while i < to && @util.is_xml_space(p.src[i]) {
      i = i + 1
    }
    if i != to {
      return Err("DOCTYPE 声明在系统标识符之后出现多余内容")
    }
    Ok(())
  } else if dtd_lit_at(p.src, i, to, "PUBLIC") {
    i = i + 6
    let kw_end = i
    while i < to && @util.is_xml_space(p.src[i]) {
      i = i + 1
    }
    if i == kw_end {
      return Err("DOCTYPE PUBLIC 关键字后必须有空白与公共标识符")
    }
    let (pubid, next) = match
      dtd_read_literal(p.src, i, to, "DOCTYPE 公共标识符") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    match validate_pubid_literal(pubid) {
      Ok(_) => ()
      Err(e) => return Err("DOCTYPE PUBLIC 公共标识符：" + e)
    }
    i = next
    let ws1 = i
    while i < to && @util.is_xml_space(p.src[i]) {
      i = i + 1
    }
    if i == ws1 {
      return Err("DOCTYPE PUBLIC 声明需要两个标识符")
    }
    i = match dtd_read_literal_end(p.src, i, to, "DOCTYPE 系统标识符") {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    while i < to && @util.is_xml_space(p.src[i]) {
      i = i + 1
    }
    if i != to {
      return Err("DOCTYPE 声明在系统标识符之后出现多余内容")
    }
    Ok(())
  } else {
    let rest = @util.from_chars(@util.slice_chars(p.src, i, to))
    Err("DOCTYPE 头部出现不合文法的内容：'" + rest + "'")
  }
}

///|
/// 判断 `cs[i..]` 是否以字符串字面量 `lit` 开头，且不越过 `to`。
fn dtd_lit_at(cs : Array[Char], i : Int32, to : Int32, lit : String) -> Bool {
  let l = @util.to_chars(lit)
  if i + l.length() > to {
    return false
  }
  let mut k = 0
  while k < l.length() {
    if cs[i + k] != l[k] {
      return false
    }
    k = k + 1
  }
  true
}

///|
/// 读取带引号的字面量（SystemLiteral / PubidLiteral），返回（内容，结束引号
/// 之后的下标）。XML 1.0 §2.3：字面量内除匹配的引号外任意字符都可出现；
/// PubidLiteral 的字符集由 `validate_pubid_literal` 另行核验。
fn dtd_read_literal(
  cs : Array[Char],
  from : Int32,
  to : Int32,
  what : String,
) -> Result[(String, Int32), String] {
  if from >= to || (cs[from] != '"' && cs[from] != '\'') {
    return Err(what + "必须用引号包裹")
  }
  let q = cs[from]
  let mut i = from + 1
  while i < to && cs[i] != q {
    i = i + 1
  }
  if i >= to {
    return Err(what + "引号未闭合")
  }
  Ok((@util.from_chars(@util.slice_chars(cs, from + 1, i)), i + 1))
}

///|
fn dtd_read_literal_end(
  cs : Array[Char],
  from : Int32,
  to : Int32,
  what : String,
) -> Result[Int32, String] {
  match dtd_read_literal(cs, from, to, what) {
    Ok(v) => Ok(v.1)
    Err(e) => Err(e)
  }
}

///|
/// PubidLiteral ::= '"' PubidChar* '"' | "'" (PubidChar - "'")* "'"
/// PubidChar ::= #x20 | #xD | #xA | [a-zA-Z0-9] | [-'()+,./:=?;!*#@$_%]
fn validate_pubid_literal(value : String) -> Result[Unit, String] {
  for ch in @util.to_chars(value) {
    let code = @util.char_to_int(ch)
    let ok = code == 0x20 ||
      code == 0x0d ||
      code == 0x0a ||
      (code >= 0x30 && code <= 0x39) ||
      (code >= 0x41 && code <= 0x5a) ||
      (code >= 0x61 && code <= 0x7a) ||
      @util.contains("-'()+,./:=?;!*#@$_%", @util.char_to_string(ch))
    if !ok {
      return Err(
        "出现 PubidChar 产生式不允许的字符 '" +
        @util.char_to_string(ch) +
        "'（XML 1.0 §2.3）",
      )
    }
  }
  Ok(())
}

///|
/// XML 1.0 Name：NameStartChar（可含冒号）开头，后接 NameChar*。
fn dtd_read_name(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[(String, Int32), String] {
  if from >= to || !is_name_start_char(cs[from]) {
    return Err("缺少合法的 Name")
  }
  let mut i = from + 1
  while i < to && is_name_char(cs[i]) {
    i = i + 1
  }
  Ok((@util.from_chars(@util.slice_chars(cs, from, i)), i))
}

///|
/// elementdecl ::= '<!ELEMENT' S Name S contentspec S? '>'
/// contentspec ::= 'EMPTY' | 'ANY' | Mixed | children
fn validate_element_decl(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Unit, String] {
  let mut i = from + 9
  let ws_from = i
  i = skip_ws_cs(cs, i, to)
  if i == ws_from {
    return Err("<!ELEMENT 关键字后必须有空白")
  }
  let (name, after_name) = match dtd_read_name(cs, i, to) {
    Ok(v) => v
    Err(_) => return Err("<!ELEMENT 声明缺少元素名")
  }
  i = after_name
  let ws1 = i
  i = skip_ws_cs(cs, i, to)
  if i == ws1 {
    return Err(
      "<!ELEMENT " + name + "> 的元素名之后必须有空白与内容模型",
    )
  }
  let after_model = match parse_content_spec(cs, i, to) {
    Ok(v) => v
    Err(e) => return Err("<!ELEMENT " + name + "> 的内容模型：" + e)
  }
  let tail = skip_ws_cs(cs, after_model, to)
  if tail != to {
    return Err(
      "<!ELEMENT " +
      name +
      "> 的内容模型之后出现多余内容 '" +
      @util.char_to_string(cs[tail]) +
      "'",
    )
  }
  Ok(())
}

///|
fn parse_content_spec(
  cs : Array[Char],
  i : Int32,
  to : Int32,
) -> Result[Int32, String] {
  if dtd_lit_at(cs, i, to, "EMPTY") {
    return Ok(i + 5)
  }
  if dtd_lit_at(cs, i, to, "ANY") {
    return Ok(i + 3)
  }
  if i < to && cs[i] == '(' {
    let j = skip_ws_cs(cs, i + 1, to)
    if j < to && cs[j] == '#' {
      return parse_mixed(cs, i, to)
    }
    return parse_dtd_children(cs, i, to)
  }
  Err("内容模型必须以 EMPTY、ANY 或 '(' 开始（XML 1.0 §3.2.1）")
}

///|
/// Mixed ::= '(' S? '#PCDATA' (S? '|' S? Name)* S? ')*'
///         | '(' S? '#PCDATA' S? ')'
fn parse_mixed(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Int32, String] {
  let mut i = skip_ws_cs(cs, from + 1, to)
  if !dtd_lit_at(cs, i, to, "#PCDATA") {
    return Err("混合内容必须以 '#PCDATA' 开始")
  }
  i = i + 7
  i = skip_ws_cs(cs, i, to)
  let mut has_names = false
  let mut more = i < to && cs[i] == '|'
  while more {
    i = i + 1
    i = skip_ws_cs(cs, i, to)
    let (name, after_name) = match dtd_read_name(cs, i, to) {
      Ok(v) => v
      Err(_) => return Err("混合内容的 '|' 之后缺少合法的元素名")
    }
    let _ = name
    i = skip_ws_cs(cs, after_name, to)
    has_names = true
    more = i < to && cs[i] == '|'
  }
  if i >= to || cs[i] != ')' {
    return Err("混合内容缺少 ')'")
  }
  i = i + 1
  if i < to && cs[i] == '*' {
    return Ok(i + 1)
  }
  if has_names {
    return Err(
      "含元素名的混合内容必须以 ')*' 结尾（XML 1.0 §3.2.1 Mixed）",
    )
  }
  Ok(i)
}

///|
/// children ::= (choice | seq) ('?' | '*' | '+')?
/// choice ::= '(' S? cp ( S? '|' S? cp )+ S? ')'
/// seq ::= '(' S? cp ( S? ',' S? cp )* S? ')'
fn parse_dtd_children(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Int32, String] {
  let after_group = match parse_group(cs, from, to) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  Ok(apply_occurrence(cs, after_group, to))
}

///|
fn parse_group(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Int32, String] {
  if from >= to || cs[from] != '(' {
    return Err("内容模型子组必须以 '(' 开始")
  }
  let mut i = skip_ws_cs(cs, from + 1, to)
  i = match parse_cp(cs, i, to) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  i = skip_ws_cs(cs, i, to)
  let mut sep : Char? = None
  let mut more = i < to && (cs[i] == '|' || cs[i] == ',')
  while more {
    let c = cs[i]
    match sep {
      Some(s) =>
        if s != c {
          return Err(
            "内容模型同一组只能使用一种分隔符（'|' 或 ','）",
          )
        }
      None => sep = Some(c)
    }
    i = skip_ws_cs(cs, i + 1, to)
    if i >= to || cs[i] == ')' {
      return Err("内容模型分隔符之后缺少元素名或子组")
    }
    i = match parse_cp(cs, i, to) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    i = skip_ws_cs(cs, i, to)
    more = i < to && (cs[i] == '|' || cs[i] == ',')
  }
  if i >= to || cs[i] != ')' {
    return Err("内容模型缺少 ')'")
  }
  Ok(i + 1)
}

///|
/// cp ::= (Name | choice | seq) ('?' | '*' | '+')?
fn parse_cp(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Int32, String] {
  if from >= to {
    return Err("内容模型缺少元素名或子组")
  }
  let mut i = if cs[from] == '(' {
    match parse_group(cs, from, to) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
  } else {
    let (name, after_name) = match dtd_read_name(cs, from, to) {
      Ok(v) => v
      Err(_) => return Err("内容模型中缺少合法的元素名")
    }
    let _ = name
    after_name
  }
  i = apply_occurrence(cs, i, to)
  Ok(i)
}

///|
fn apply_occurrence(cs : Array[Char], i : Int32, to : Int32) -> Int32 {
  if i < to && (cs[i] == '?' || cs[i] == '*' || cs[i] == '+') {
    i + 1
  } else {
    i
  }
}

///|
/// NotationDecl ::= '<!NOTATION' S Name S (ExternalID | PublicID) S? '>'
/// ExternalID ::= 'SYSTEM' S SystemLiteral | 'PUBLIC' S PubidLiteral S SystemLiteral
/// PublicID ::= 'PUBLIC' S PubidLiteral
fn validate_notation_decl(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Unit, String] {
  let mut i = from + 10
  let ws_from = i
  i = skip_ws_cs(cs, i, to)
  if i == ws_from {
    return Err("<!NOTATION 关键字后必须有空白")
  }
  let (name, after_name) = match dtd_read_name(cs, i, to) {
    Ok(v) => v
    Err(_) => return Err("<!NOTATION 声明缺少记法名")
  }
  i = after_name
  let ws1 = i
  i = skip_ws_cs(cs, i, to)
  if i == ws1 {
    return Err(
      "<!NOTATION " +
      name +
      "> 的记法名之后必须有空白与外部标识符",
    )
  }
  if dtd_lit_at(cs, i, to, "SYSTEM") {
    i = i + 6
    let kw_end = i
    i = skip_ws_cs(cs, i, to)
    if i == kw_end {
      return Err(
        "<!NOTATION " +
        name +
        "> 的 SYSTEM 关键字后必须有空白与系统标识符",
      )
    }
    i = match dtd_read_literal_end(cs, i, to, "NOTATION 系统标识符") {
      Ok(v) => v
      Err(e) => return Err("<!NOTATION " + name + ">：" + e)
    }
  } else if dtd_lit_at(cs, i, to, "PUBLIC") {
    i = i + 6
    let kw_end = i
    i = skip_ws_cs(cs, i, to)
    if i == kw_end {
      return Err(
        "<!NOTATION " +
        name +
        "> 的 PUBLIC 关键字后必须有空白与公共标识符",
      )
    }
    let (pubid, next) = match
      dtd_read_literal(cs, i, to, "NOTATION 公共标识符") {
      Ok(v) => v
      Err(e) => return Err("<!NOTATION " + name + ">：" + e)
    }
    match validate_pubid_literal(pubid) {
      Ok(_) => ()
      Err(e) => return Err("<!NOTATION " + name + "> 的公共标识符：" + e)
    }
    i = next
    let ws2 = i
    let j = skip_ws_cs(cs, i, to)
    if j < to {
      if j == ws2 {
        return Err(
          "<!NOTATION " +
          name +
          "> 的公共标识符与系统标识符之间必须有空白",
        )
      }
      i = match dtd_read_literal_end(cs, j, to, "NOTATION 系统标识符") {
        Ok(v) => v
        Err(e) => return Err("<!NOTATION " + name + ">：" + e)
      }
    } else {
      i = j
    }
  } else {
    let rest = @util.from_chars(@util.slice_chars(cs, i, to))
    return Err(
      "<!NOTATION " +
      name +
      "> 需要 SYSTEM 或 PUBLIC 外部标识符，实际为 '" +
      rest +
      "'",
    )
  }
  let tail = skip_ws_cs(cs, i, to)
  if tail != to {
    return Err(
      "<!NOTATION " +
      name +
      "> 的标识符之后出现多余内容 '" +
      @util.char_to_string(cs[tail]) +
      "'",
    )
  }
  Ok(())
}

///|
fn parse_attlist(
  p : XP,
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[Unit, String] {
  let mut i = from
  let kw_ws = i
  i = skip_ws_cs(cs, i, to)
  if i == kw_ws {
    return Err("<!ATTLIST 关键字后必须有空白")
  }
  let (elem, after_elem) = match dtd_read_name(cs, i, to) {
    Ok(v) => v
    Err(_) => return Err("属性表声明缺少元素名")
  }
  i = after_elem
  // 先在新声明里暂存，整条 ATTLIST 都合法后再并入 p.attdecls，避免语法错误
  // 的声明留下半条默认属性。
  let staged : Array[AttDecl] = []
  let mut k = skip_ws_cs(cs, i, to)
  let mut more = k < to
  while more {
    // AttDef ::= S Name S AttType S DefaultDecl：字段间必须有空白。
    if k == i {
      return Err("属性表声明的字段之间必须有空白")
    }
    i = k
    let (name, after_name) = match dtd_read_name(cs, i, to) {
      Ok(v) => v
      Err(_) => return Err("属性表声明缺少合法的属性名")
    }
    i = after_name
    let type_ws = i
    k = skip_ws_cs(cs, i, to)
    if k == type_ws {
      return Err(
        "属性名 '" + name + "' 之后必须有空白与属性类型",
      )
    }
    let (ty, after_type) = match read_att_type(cs, k, to) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let def_ws = after_type
    k = skip_ws_cs(cs, after_type, to)
    if k == def_ws {
      return Err("属性类型之后必须有空白与默认值")
    }
    let (default, after_def) = match
      read_att_default(cs, k, to, p.opts.lenient) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    staged.push(AttDecl::{ elem, name, ty, default, })
    i = after_def
    k = skip_ws_cs(cs, i, to)
    more = k < to
  }
  for d in staged {
    p.attdecls.push(d)
  }
  Ok(())
}

///|
fn read_att_type(
  cs : Array[Char],
  from : Int32,
  to : Int32,
) -> Result[(AttType, Int32), String] {
  let mut i = from
  if i < to && cs[i] == '(' {
    // EnumeratedType ::= Enumeration ::= '(' S? Nmtoken (S? '|' S? Nmtoken)* S? ')'
    let next = match read_att_enum(cs, i, to, false) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    return Ok((ATokenized, next))
  }
  let (kw, after_kw) = match dtd_read_name(cs, i, to) {
    Ok(v) => v
    Err(_) =>
      return Err("属性类型必须是合法的类型关键字或枚举")
  }
  if kw == "NOTATION" {
    let ws = after_kw
    i = skip_ws_cs(cs, after_kw, to)
    if i == ws {
      return Err("NOTATION 属性类型后必须有空白与 '('")
    }
    if i >= to || cs[i] != '(' {
      return Err("NOTATION 属性类型必须给出 '(' 名称列表 ')'")
    }
    let next = match read_att_enum(cs, i, to, true) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    return Ok((ATokenized, next))
  }
  match kw {
    "CDATA" => Ok((ACData, after_kw))
    "ID" | "IDREF" | "IDREFS" => Ok((ATokenized, after_kw))
    "ENTITY" | "ENTITIES" => Ok((ATokenized, after_kw))
    "NMTOKEN" | "NMTOKENS" => Ok((ATokenized, after_kw))
    _ => Err("未知的属性类型 '" + kw + "'")
  }
}

///|
/// 枚举列表：`is_notation=false` 时元素是 Nmtoken（NameChar+），
/// `is_notation=true` 时是 Name（NotationType 产生式）。
fn read_att_enum(
  cs : Array[Char],
  from : Int32,
  to : Int32,
  is_notation : Bool,
) -> Result[Int32, String] {
  let mut i = skip_ws_cs(cs, from + 1, to)
  i = match read_att_enum_item(cs, i, to, is_notation) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  i = skip_ws_cs(cs, i, to)
  let mut more = i < to && cs[i] == '|'
  while more {
    i = skip_ws_cs(cs, i + 1, to)
    i = match read_att_enum_item(cs, i, to, is_notation) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    i = skip_ws_cs(cs, i, to)
    more = i < to && cs[i] == '|'
  }
  if i >= to || cs[i] != ')' {
    return Err("枚举属性类型缺少 ')'")
  }
  Ok(i + 1)
}

///|
fn read_att_enum_item(
  cs : Array[Char],
  i : Int32,
  to : Int32,
  is_notation : Bool,
) -> Result[Int32, String] {
  if is_notation {
    match dtd_read_name(cs, i, to) {
      Ok(v) => Ok(v.1)
      Err(_) => Err("NOTATION 名称列表缺少合法的 Name")
    }
  } else {
    if i >= to || !is_name_char(cs[i]) {
      return Err("枚举属性类型缺少合法的 Nmtoken")
    }
    let mut j = i + 1
    while j < to && is_name_char(cs[j]) {
      j = j + 1
    }
    Ok(j)
  }
}

///|
fn read_att_default(
  cs : Array[Char],
  from : Int32,
  to : Int32,
  lenient : Bool,
) -> Result[(String?, Int32), String] {
  let mut i = from
  if i >= to {
    return Err("属性声明缺少默认值")
  }
  if cs[i] == '#' {
    let start = i
    // '#' 不是 Name 字符：先吃掉它再读关键字，否则 #REQUIRED 读成空串。
    i = i + 1
    while i < to && is_name_char(cs[i]) {
      i = i + 1
    }
    let kw = "#" + @util.from_chars(@util.slice_chars(cs, start + 1, i))
    if kw == "#REQUIRED" || kw == "#IMPLIED" {
      return Ok((None, i))
    }
    if kw != "#FIXED" {
      return Err("未知的默认值关键字 '" + kw + "'")
    }
    let ws = i
    i = skip_ws_cs(cs, i, to)
    if i == ws {
      return Err("#FIXED 之后必须有空白与默认值")
    }
  }
  if i >= to || (cs[i] != '"' && cs[i] != '\'') {
    return Err("默认值必须用引号包裹")
  }
  let q = cs[i]
  let (raw, next) = match read_entity_value(cs, i + 1, q, to) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  if !lenient {
    match validate_att_value(raw) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  Ok((Some(raw), next))
}

///|
/// 解析 DOCTYPE 内部子集（EPUB 3.3 §3.9「XML conformance」）。
///
/// 规范只禁「internal DTD subset 中的 external entity declaration」，因此：
/// - `<!ENTITY name "value">` 内部一般实体：收集进 `p.entities`，供文本/属性值展开；
/// - `<!ENTITY % name "value">` 内部参数实体：声明本身合法，收集进
///   `p.param_entities`；
/// - 带 `SYSTEM` / `PUBLIC` 外部标识符的（一般或参数）实体：规范 MUST NOT，拒绝。
///
/// XML 1.0 §2.8 良构约束「PEs in Internal Subset」：内部 DTD 子集中，参数实体
/// 引用不得出现在标记声明**内部**，只能出现在标记声明可以出现的位置（DeclSep）。
/// - 声明之间的 `%d;`：良构；按 §4.4.8「Included as PE」把替换文本前后各补一个
///   空格后**包含**进来继续扫描，其中的 `<!ENTITY …>` 进入实体表。这样
///   `< !ENTITY % defs "<!ENTITY title 'Moon'>">%defs;` 里的 `&title;` 才能解析成
///   Moon（Expat / EPUBCheck 的参考结果），而不是留下字面 `&title;`；
/// - 任何标记声明内部的 `%d;`——包括 `<!ENTITY t "…%d;">` 的实体值、
///   `<!ELEMENT a %m;>`、`<!ATTLIST>`、`<!NOTATION>`：非良构输入。
///   strict 报错；lenient 作为脏输入恢复（实体值内按 `%name;` 展开，其他声明跳过）。
///
/// 条件段（`<![INCLUDE[…]]>`）只属于外部子集 / 外部参数实体（intSubset 产生式
/// 不含 conditionalSect），出现在内部子集即非良构，两种模式都报错。
///
/// XML 1.0 §5.1：非验证处理器如果**没有包含**某个参数实体引用，就 MUST NOT
/// 处理该引用之后的声明。本内核包含所有已声明的参数实体，所以「未包含」只剩
/// 一种情形——引用了当前尚未声明的参数实体：strict 报未声明，lenient 保留字面
/// 并且不再登记其后的实体声明（§5.1 的 MUST NOT）。
///
/// `<!ATTLIST elem attr TYPE default>` 会被读入 `p.attdecls`：非验证处理器不要求
/// 读取，但读了就按 §3.3.3 应用默认值与类型归一化（X6）。
fn parse_internal_subset(
  p : XP,
  from : Int32,
  to : Int32,
) -> Result[Unit, String] {
  let buf = @util.slice_chars(p.src, from, to)
  scan_subset(p, buf, 0, from)
}

///|
/// 内部子集扫描主体。`cs` 是当前正在扫描的标记文本：顶层为整个内部子集，
/// 包含参数实体时是它的替换文本（`base` 只用于错误位置展示）。
fn scan_subset(
  p : XP,
  cs : Array[Char],
  depth : Int32,
  base : Int32,
) -> Result[Unit, String] {
  // 参数实体自引用 / 互相引用只会在包含时出现，深度上限把它变成可报告的
  // 错误而不是死循环。
  if depth > 16 {
    return Err(
      "内部子集参数实体嵌套超过 16 层，疑似循环引用",
    )
  }
  let marker = @util.to_chars("<!ENTITY")
  let decl_open = @util.to_chars("<!")
  let cond_open = @util.to_chars("<![")
  let comment_start = @util.to_chars("<!--")
  let comment_end = @util.to_chars("-->")
  let pi_start = @util.to_chars("<?")
  let pi_end = @util.to_chars("?>")
  let n = cs.length()
  // 位置前缀：顶层用文档字符位置，参数实体替换文本用相对位置。
  let where_ = if depth == 0 {
    "第 " + base.to_string() + " 个字符起的内部子集内"
  } else {
    "参数实体替换文本内"
  }
  let mut i = 0
  let mut after_unread_pe = false
  while i < n {
    // 注释是词法单位：其中的 `<!ENTITY … SYSTEM …>` 只是文字，不是声明。
    // strict 还要核验注释体内不得出现 '--'，并且注释必须闭合（XML-06）。
    if @util.matches_at(cs, i, comment_start) {
      let body_start = i + comment_start.length()
      let mut k = body_start
      let mut closed = false
      while k + comment_end.length() <= n {
        if @util.matches_at(cs, k, comment_end) {
          closed = true
          break
        }
        if !p.opts.lenient && cs[k] == '-' && k + 1 < n && cs[k + 1] == '-' {
          return Err(where_ + "注释内不得出现 '--'（XML 1.0 §2.5）")
        }
        k = k + 1
      }
      if !closed {
        return Err(where_ + "注释未闭合（缺少 '-->'）")
      }
      i = k + comment_end.length()
      continue
    }
    // 处理指令同理：参数实体引用在 PI 内不被识别，PI 文本也不是声明。
    // 整个 PI 必须跳过——否则 `<?pi <!ENTITY t "WRONG"> ?>` 里的字面内容
    // 会冒充声明，把正常实体值从 RIGHT 改成 WRONG（X5）。strict 还要核验
    // PITarget 与闭合（XML-06）。
    if @util.matches_at(cs, i, pi_start) {
      let body_start = i + pi_start.length()
      let mut k = body_start
      let mut closed = false
      while k + pi_end.length() <= n {
        if @util.matches_at(cs, k, pi_end) {
          closed = true
          break
        }
        k = k + 1
      }
      if !closed {
        return Err(where_ + "处理指令未闭合（缺少 '?>'）")
      }
      let body = @util.from_chars(@util.slice_chars(cs, body_start, k))
      let pi = split_pi(body)
      if !p.opts.lenient && !valid_pi_target(pi.0) {
        return Err(
          where_ +
          "处理指令目标不合 PITarget 产生式：'" +
          pi.0 +
          "'",
        )
      }
      i = k + pi_end.length()
      continue
    }
    // intSubset ::= (markupdecl | DeclSep)*，不含 conditionalSect。
    if @util.matches_at(cs, i, cond_open) {
      return Err(
        where_ +
        "不允许条件段（仅外部子集 / 外部参数实体可用）",
      )
    }
    // 元素 / 属性表 / 记法声明。
    if @util.matches_at(cs, i, decl_open) {
      let mut k = i + 2
      while k < n && is_name_char(cs[k]) {
        k = k + 1
      }
      let kw = @util.from_chars(@util.slice_chars(cs, i + 2, k))
      if kw == "ELEMENT" || kw == "ATTLIST" || kw == "NOTATION" {
        let decl_end = decl_end_index(cs, i, n)
        if decl_end >= n {
          return Err(
            where_ +
            "标记声明 <!" +
            kw +
            "> 在内部子集结束前没有闭合（缺少 '>'）",
          )
        }
        if !p.opts.lenient && has_param_ref(cs, i, decl_end) {
          return Err(
            where_ +
            "的 <!" +
            kw +
            "> 声明内不得出现参数实体引用（XML 1.0 §2.8 WFC: PEs in Internal Subset）",
          )
        }
        // 内部 DTD 子集的语法由 XML 1.0 §2.8 的 markupdecl 产生式约束：
        // elementdecl（内容模型）、AttlistDecl（属性类型与默认值声明）、
        // NotationDecl（外部/公共标识符）都要做完整语法核验。strict 把不合
        // 文法的声明判为非良构；lenient 只跳过无法应用的 ELEMENT / NOTATION，
        // 并尽量解析 ATTLIST 以便默认属性继续生效。
        if !p.opts.lenient {
          match kw {
            "ELEMENT" =>
              match validate_element_decl(cs, i, decl_end) {
                Ok(_) => ()
                Err(e) => return Err(where_ + e)
              }
            "NOTATION" =>
              match validate_notation_decl(cs, i, decl_end) {
                Ok(_) => ()
                Err(e) => return Err(where_ + e)
              }
            "ATTLIST" =>
              if !after_unread_pe {
                match parse_attlist(p, cs, i + 9, decl_end) {
                  Ok(_) => ()
                  Err(e) => return Err(where_ + e)
                }
              }
            _ => ()
          }
        } else if kw == "ATTLIST" && !after_unread_pe {
          // lenient 下属性表解析失败就放弃整条声明（staging 在 parse_attlist
          // 内部完成，不会留下半条声明）。
          match parse_attlist(p, cs, i + 9, decl_end) {
            Ok(_) => ()
            Err(_) => ()
          }
        }
        i = decl_end + 1
        continue
      }
    }
    // 声明之间的参数实体引用（DeclSep ::= PEReference）。名称首字符必须是
    // NameStartChar（XML-06）。
    if cs[i] == '%' && i + 1 < n && is_name_start_char(cs[i + 1]) {
      let mut j = i + 1
      while j < n && is_name_char(cs[j]) {
        j = j + 1
      }
      if j < n && cs[j] == ';' {
        let name = @util.from_chars(@util.slice_chars(cs, i + 1, j))
        match find_param_entity(p, name) {
          Some(text) =>
            if !after_unread_pe {
              // §4.4.8 + §4.5：替换文本构造要先解字符引用，再按前后各补
              // 一个空格的方式包含；`&#60;!ENTITY …&#62;` 由此成为声明（X5）。
              let literal = match decode_char_refs_in_pe(text) {
                Ok(v) => v
                Err(e) => return Err(e)
              }
              let snippet = @util.to_chars(" " + literal + " ")
              match scan_subset(p, snippet, depth + 1, 0) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
            }
          None =>
            if p.opts.lenient {
              // 脏输入：保留字面，且按 §5.1 不再登记其后的声明。
              after_unread_pe = true
            } else {
              return Err(
                where_ + "引用了未声明的参数实体 '%" + name + ";'",
              )
            }
        }
        i = j + 1
        continue
      }
    }
    // 引号内文本同理（例如 NOTATION 声明的引号参数）。
    if cs[i] == '"' || cs[i] == '\'' {
      let q = cs[i]
      i = i + 1
      while i < n && cs[i] != q {
        i = i + 1
      }
      if i < n {
        i = i + 1
      }
      continue
    }
    if @util.matches_at(cs, i, marker) {
      i = i + marker.length()
      // EntityDecl ::= '<!ENTITY' S Name S EntityDef
      //             | '<!ENTITY' S '%' S Name S EntityDef：
      // 关键字后、`%` 之后、名称之后都必须有 S（XML-06）。
      let kw_from = i
      while i < n && @util.is_xml_space(cs[i]) {
        i = i + 1
      }
      if !p.opts.lenient && i == kw_from {
        return Err(where_ + "<!ENTITY 关键字后必须有空白")
      }
      // 参数实体声明以 `%` 开头；它本身合法，只有带外部标识符才被禁。
      let is_param = i < n && cs[i] == '%'
      if is_param {
        i = i + 1
        let pct_from = i
        while i < n && @util.is_xml_space(cs[i]) {
          i = i + 1
        }
        if !p.opts.lenient && i == pct_from {
          return Err(where_ + "<!ENTITY % 之后必须有空白")
        }
      }
      let name_start = i
      while i < n &&
            !@util.is_xml_space(cs[i]) &&
            cs[i] != '"' &&
            cs[i] != '\'' &&
            cs[i] != '>' {
        i = i + 1
      }
      let name = @util.from_chars(@util.slice_chars(cs, name_start, i))
      if name.length() == 0 {
        return Err(where_ + "实体声明缺少名称")
      }
      if !p.opts.lenient && !valid_entity_name(name) {
        return Err(
          where_ + "实体名 '" + name + "' 不合 Name / NCName 产生式",
        )
      }
      let name_ws_from = i
      while i < n && @util.is_xml_space(cs[i]) {
        i = i + 1
      }
      if !p.opts.lenient && i == name_ws_from {
        return Err(
          where_ +
          "实体名 '" +
          name +
          "' 之后必须有空白与实体定义",
        )
      }
      if i >= n {
        return Err(where_ + "实体声明未闭合")
      }
      let c = cs[i]
      if c == '"' || c == '\'' {
        let (raw, next) = match read_entity_value(cs, i + 1, c, n) {
          Ok(v) => v
          Err(e) => return Err(where_ + e)
        }
        if !p.opts.lenient {
          match validate_replacement_refs(raw) {
            Ok(_) => ()
            Err(e) =>
              return Err(
                where_ + "实体 '" + name + "' 的替换文本：" + e,
              )
          }
        }
        i = next
        // 实体声明必须以 '>' 结束；缺少结束符说明声明未闭合。
        while i < n && @util.is_xml_space(cs[i]) {
          i = i + 1
        }
        if i >= n || cs[i] != '>' {
          return Err(
            where_ +
            "实体声明 '" +
            name +
            "' 在内部子集结束前没有闭合（缺少 '>'）",
          )
        }
        // 结束符 '>' 属于本声明，必须在这里消费掉。旧实现依赖循环末尾的
        // fall-through `i = i + 1` 跳过它；XML-03 加入严格 intSubset 检查后，
        // 未消费的 '>' 会被误判为「不属于 markupdecl / DeclSep 的内容」。
        i = i + 1
        // 保留原始替换文本：XML 规定实体在文本中被引用时，替换文本要
        // 作为标记重新解析；提前展开会把 `&lt;b&gt;` 误变成真正的 <b> 元素。
        //
        // 实体声明也是标记声明：实体值内的 `%name;` 违反 WFC「PEs in
        // Internal Subset」（非良构输入）。strict 报错；lenient 作为脏输入
        // 恢复，在实体值内按已声明的参数实体展开。规范 §2.8 另有「参数实体
        // 引用在实体值字面量中也被识别」一句，处理器实现并不一致，本内核
        // 不把这种写法当作合法输入。
        if has_param_ref_text(raw) && !p.opts.lenient {
          return Err(
            where_ +
            "的实体声明内不得出现参数实体引用" +
            "（XML 1.0 §2.8 WFC: PEs in Internal Subset；引用只能出现在标记声明之间）",
          )
        }
        if after_unread_pe {
          // 前面有未包含的参数实体引用：§5.1 规定其后的声明不得处理。
          // 声明本身已通过上面的 EPUB 外部实体检查，这里只是不入实体表。
          ()
        } else if is_param {
          // 参数实体值可引用先前声明的参数实体，在内部子集作用域内展开。
          let resolved = match expand_param_value(p, raw, 0) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          p.param_entities.push((name, resolved))
        } else {
          // 一般实体的值若含 %param;（DTD 构造常见写法），同样在
          // 内部子集作用域展开；随后按 XML 1.0 §4.5 构造替换文本：字符引用
          // 立即展开一次，一般实体引用留到引用处（XML-02）。
          let resolved = match expand_param_value(p, raw, 0) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          let constructed = match
            construct_replacement_text(resolved, p.opts.lenient) {
            Ok(v) => v
            Err(e) =>
              return Err(
                where_ + "实体 '" + name + "' 的替换文本：" + e,
              )
          }
          p.entities.push((name, constructed))
        }
      } else {
        // SYSTEM / PUBLIC 或其他非引号形式：外部实体声明，规范禁止
        // （对参数实体同样适用：<!ENTITY % x SYSTEM "…"> 属 external entity declaration）
        return Err(
          where_ +
          "：EPUB 禁止外部实体声明" +
          (if is_param { "（参数实体）" } else { "" }) +
          " '" +
          name +
          "'（internal DTD subset 不得含 external entity declaration）",
        )
      }
      continue
    }
    // intSubset ::= (markupdecl | DeclSep)*：除空白、注释、PI 与声明之外的内容
    // 不是合法内部子集。strict 必须拒绝，而不是静默 `i = i + 1` 跳过（XML-03）。
    if !p.opts.lenient && !@util.is_xml_space(cs[i]) {
      return Err(
        where_ +
        "出现不属于 markupdecl / DeclSep 的内容：'" +
        @util.char_to_string(cs[i]) +
        "'（XML 1.0 §2.8 intSubset）",
      )
    }
    i = i + 1
  }
  Ok(())
}

///|
/// 实体名必须是 NCName：首字符是 NameStartChar 且不是 ':'，其余是 NameChar
/// 且不含 ':'（XML 1.0 §4.2 + XML Namespaces 1.0 §6）（XML-06）。
fn valid_entity_name(name : String) -> Bool {
  let cs = @util.to_chars(name)
  if cs.length() == 0 || cs[0] == ':' || !is_name_start_char(cs[0]) {
    return false
  }
  let mut i = 1
  while i < cs.length() {
    if cs[i] == ':' || !is_name_char(cs[i]) {
      return false
    }
    i = i + 1
  }
  true
}

///|
fn find_param_entity(p : XP, name : String) -> String? {
  for ent in p.param_entities {
    if ent.0 == name {
      return Some(ent.1)
    }
  }
  None
}

///|
fn skip_ws_cs(cs : Array[Char], from : Int32, to : Int32) -> Int32 {
  let mut i = from
  while i < to && @util.is_xml_space(cs[i]) {
    i = i + 1
  }
  i
}

///|
/// 找到声明结尾 `>`（跳过引号字面量）；未找到返回 `to`。
fn decl_end_index(cs : Array[Char], from : Int32, to : Int32) -> Int32 {
  let mut i = from
  let mut quote : Char? = None
  while i < to {
    let c = cs[i]
    match quote {
      Some(q) => if c == q { quote = None }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
        } else if c == '>' {
          return i
        }
    }
    i = i + 1
  }
  to
}

///|
/// `[from, to)` 内、引号之外是否出现参数实体引用 `%name;`。
/// 引号里的 `%` 不是引用（XML 1.0 §2.8：字面量中不识别参数实体引用）。
fn has_param_ref(cs : Array[Char], from : Int32, to : Int32) -> Bool {
  let mut i = from
  let mut quote : Char? = None
  while i < to {
    let c = cs[i]
    match quote {
      Some(q) => if c == q { quote = None }
      None =>
        if c == '"' || c == '\'' {
          quote = Some(c)
        } else if c == '%' && i + 1 < to && is_name_char(cs[i + 1]) {
          return true
        }
    }
    i = i + 1
  }
  false
}

///|
/// 实体值文本中是否含参数实体引用 `%name;`（PEReference 产生式）。
/// 没有 `;` 收尾的 `%`（如 "100%"）不是引用。
fn has_param_ref_text(raw : String) -> Bool {
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] == '%' && i + 1 < n && is_name_char(cs[i + 1]) {
      let mut j = i + 1
      while j < n && is_name_char(cs[j]) {
        j = j + 1
      }
      if j < n && cs[j] == ';' {
        return true
      }
    }
    i = i + 1
  }
  false
}

///|
/// 展开实体声明值中的参数实体引用 `%name;`，深度上限 8。
/// 只在 lenient 恢复非良构输入时使用（实体值内的参数实体引用违反
/// XML 1.0 §2.8 WFC「PEs in Internal Subset」）；正文与属性值不经过这里。
fn expand_param_value(
  p : XP,
  raw : String,
  depth : Int32,
) -> Result[String, String] {
  if depth > 8 {
    return Err("参数实体引用嵌套超过 8 层，疑似循环引用")
  }
  let cs = @util.to_chars(raw)
  let out : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] != '%' {
      // S1：声明期展开也必须扣同一份预算。旧的唯一扣费点在引用一般实体
      // 时（expansion site），三层 `%a;` 嵌套可在声明期把几百字节放大到
      // 百 MB，再挑一个实体引用才扣费——此时内存已经分配完了。
      match charge_expansion(p, 1) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      out.push(cs[i])
      i = i + 1
      continue
    }
    let mut j = i + 1
    let name_buf : Array[Char] = []
    let mut closed = false
    // Name 产生式没有长度上限，不能在固定字符数处截断。
    while j < n {
      if cs[j] == ';' {
        closed = true
        break
      }
      if cs[j] == '%' || @util.is_xml_space(cs[j]) {
        break
      }
      name_buf.push(cs[j])
      j = j + 1
    }
    if !closed {
      // 无 `;` 的 `%` 不是合法参数实体引用，按字面保留
      out.push('%')
      i = i + 1
      continue
    }
    let name = @util.from_chars(name_buf)
    let mut found : String? = None
    for kv in p.param_entities {
      if kv.0 == name {
        found = Some(kv.1)
        break
      }
    }
    match found {
      None =>
        if p.opts.lenient {
          // 宽松模式保留字面，避免脏 DTD 阻断阅读；同样按输出长度扣费。
          match charge_expansion(p, name_buf.length() + 2) {
            Ok(_) => ()
            Err(e) => return Err(e)
          }
          out.push('%')
          for ch in name_buf {
            out.push(ch)
          }
          out.push(';')
        } else {
          return Err("未声明的参数实体 '%" + name + ";'")
        }
      Some(v) => {
        // §4.4.8 的「替换文本」构造要先处理字符引用。旧实现只替换 `%name;`，
        // 由 `&#60;!ENTITY …&#62;` 拼出的声明因此不被识别（X5）。
        // 解码与递归展开都会分配与替换文本等长的新缓冲，先按长度扣费。
        match charge_expansion(p, v.length()) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
        let literal = match decode_char_refs_in_pe(v) {
          Err(e) => return Err(e)
          Ok(v) => v
        }
        let expanded = match expand_param_value(p, literal, depth + 1) {
          Err(e) => return Err(e)
          Ok(v) => v
        }
        for ch in @util.to_chars(expanded) {
          out.push(ch)
        }
      }
    }
    i = j + 1
  }
  Ok(@util.from_chars(out))
}

///|
/// 参数实体替换文本里的字符引用与预定义实体按 §4.5 解成字符；
/// 一般实体引用保持原样，由后续展开处理。
fn decode_char_refs_in_pe(raw : String) -> Result[String, String] {
  let cs = @util.to_chars(raw)
  let out : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] != '&' {
      out.push(cs[i])
      i = i + 1
      continue
    }
    let mut j = i + 1
    while j < n && cs[j] != ';' && cs[j] != '&' && !@util.is_xml_space(cs[j]) {
      j = j + 1
    }
    if j >= n || cs[j] != ';' {
      out.push('&')
      i = i + 1
      continue
    }
    let name = @util.from_chars(@util.slice_chars(cs, i + 1, j))
    if @util.starts_with(name, "#") || is_predefined_ref(name) {
      match decode_numeric_or_predefined(name) {
        Ok(v) =>
          for ch in @util.to_chars(v) {
            out.push(ch)
          }
        Err(e) => return Err(e)
      }
    } else {
      out.push('&')
      for ch in @util.to_chars(name) {
        out.push(ch)
      }
      out.push(';')
    }
    i = j + 1
  }
  Ok(@util.from_chars(out))
}

///|
/// 读取一个 Name。**不跳过前导空白**：`< a>`、`</ a>` 不是良构标记，
/// 名称必须紧跟在 `<` / `</` 之后（XML 1.0 §3.1 STag / ETag 产生式）。
/// 需要先跳空白的调用方自己 skip_ws。
fn read_name(p : XP) -> Result[String, String] {
  let n = p.src.length()
  let start = p.pos
  if p.pos < n &&
    (p.src[p.pos] == '<' || p.src[p.pos] == '>' || p.src[p.pos] == '/') {
    return Err(
      "第 " +
      start.to_string() +
      " 个字符处：期望名称，实际是标记字符",
    )
  }
  // Name 产生式的首字符有单独约束：数字、'-'、'.' 不能开头。
  if !p.opts.lenient &&
    p.pos < n &&
    is_name_char(p.src[p.pos]) &&
    !is_name_start_char(p.src[p.pos]) {
    return Err(
      "第 " +
      start.to_string() +
      " 个字符处：名称不能以 '" +
      @util.char_to_string(p.src[p.pos]) +
      "' 开头（XML 1.0 Name 产生式）",
    )
  }
  while p.pos < n && is_name_char(p.src[p.pos]) {
    p.pos = p.pos + 1
  }
  if p.pos == start {
    return Err(
      "第 " +
      start.to_string() +
      " 个字符处：期望名称，实际是 '" +
      (match at(p, start) {
        Some(c) => @util.char_to_string(c)
        None => "<结束>"
      }) +
      "'",
    )
  }
  Ok(@util.from_chars(@util.slice_chars(p.src, start, p.pos)))
}

///|
fn has_attr_name(attrs : Array[(String, String)], name : String) -> Bool {
  for kv in attrs {
    if kv.0 == name {
      return true
    }
  }
  false
}

///|
/// XML 1.0 §2.3 NameStartChar：冒号、字母、下划线，以及各非 ASCII 区段；
/// 数字、`-`、`.`、组合符不能作为首字符。
fn is_name_start_char(c : Char) -> Bool {
  if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == ':' {
    return true
  }
  let cp = @util.char_to_int(c)
  (cp >= 0xc0 && cp <= 0xd6) ||
  (cp >= 0xd8 && cp <= 0xf6) ||
  (cp >= 0xf8 && cp <= 0x2ff) ||
  (cp >= 0x370 && cp <= 0x37d) ||
  (cp >= 0x37f && cp <= 0x1fff) ||
  (cp >= 0x200c && cp <= 0x200d) ||
  (cp >= 0x2070 && cp <= 0x218f) ||
  (cp >= 0x2c00 && cp <= 0x2fef) ||
  (cp >= 0x3001 && cp <= 0xd7ff) ||
  (cp >= 0xf900 && cp <= 0xfdcf) ||
  (cp >= 0xfdf0 && cp <= 0xfffd) ||
  (cp >= 0x10000 && cp <= 0xeffff)
}

///|
fn is_name_char(c : Char) -> Bool {
  if c >= 'a' && c <= 'z' {
    true
  } else if c >= 'A' && c <= 'Z' {
    true
  } else if c >= '0' && c <= '9' {
    true
  } else if c == '-' || c == '_' || c == ':' || c == '.' {
    true
    // XML 1.0 §2.3 NameChar 的完整范围：U+00B7、U+0300–U+036F、
    // U+203F–U+2040 之外的非 ASCII 码位不能当名称续字符。
    // 旧实现把 > U+007F 全放行，U+0080 这类控制码位得以绕过 strict。
  } else if is_name_start_char(c) {
    true
  } else {
    let cp = @util.char_to_int(c)
    cp == 0xb7 || (cp >= 0x300 && cp <= 0x36f) || (cp >= 0x203f && cp <= 0x2040)
  }
}

///|

///|
/// XML Namespaces 1.0 §3：QName ::= PrefixedName | UnprefixedName，
/// 前缀与局部名各自是 NCName——不能用 ':' 开头，局部名也不能以数字开头。
/// `read_name` 只管 XML 1.0 的 Name，strict 下还要过这一关（X8）。
fn check_qname(p : XP, name : String) -> Result[Unit, String] {
  if p.opts.lenient {
    return Ok(())
  }
  let cs = @util.to_chars(name)
  let n = cs.length()
  let mut colons = 0
  let mut first_colon = -1
  let mut i = 0
  while i < n {
    if cs[i] == ':' {
      colons = colons + 1
      if first_colon < 0 {
        first_colon = i
      }
    }
    i = i + 1
  }
  if colons > 1 {
    return Err("名称 '" + name + "' 含有多个 ':'（QName 产生式）")
  }
  let parts : Array[(Int32, Int32)] = if colons == 0 {
    [(0, n)]
  } else {
    [(0, first_colon), (first_colon + 1, n)]
  }
  for part in parts {
    if part.0 >= part.1 || !is_name_start_char(cs[part.0]) {
      return Err("名称 '" + name + "' 不是合法的 NCName")
    }
    let mut k = part.0 + 1
    while k < part.1 {
      if cs[k] == ':' || !is_name_char(cs[k]) {
        return Err("名称 '" + name + "' 不是合法的 NCName")
      }
      k = k + 1
    }
  }
  Ok(())
}

///|
/// `ns` 为祖先作用域内已生效的 xmlns 绑定；本元素声明的 xmlns 会覆盖同名前缀。
fn parse_element(
  p : XP,
  ns : Array[(String, String)],
) -> Result[Element, String] {
  // XML 1.0 没有层级上限；HTML5 的实现建议 512。合法深层文档不能因
  // 内核自设的 96 层上限被误拒，因此对齐到 512 并保留构造输入防线。
  if p.depth > 512 {
    return err_at(p, "元素嵌套超过 512 层，疑似构造输入")
  }
  if cur(p) != Some('<') {
    return err_at(p, "期望 '<' 开始标签")
  }
  p.pos = p.pos + 1
  let tag = match read_name(p) {
    Ok(__try_v_2) => __try_v_2
    Err(__try_e_2) => return Err(__try_e_2)
  }
  match check_qname(p, tag) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let attrs : Array[(String, String)] = []
  let mut self_closed = false
  let mut done = false
  while !done {
    let ws_from = p.pos
    skip_ws(p)
    let had_ws = p.pos > ws_from
    match cur(p) {
      None => return err_at(p, "标签 '" + tag + "' 未闭合")
      Some('/') => {
        p.pos = p.pos + 1
        if cur(p) != Some('>') {
          return err_at(p, "'/' 之后期望 '>'")
        }
        p.pos = p.pos + 1
        self_closed = true
        done = true
      }
      Some('>') => {
        p.pos = p.pos + 1
        done = true
      }
      _ => {
        // XML STag 产生式：属性之间必须有空白。`<a b="1"c="2">` 非良构。
        if !had_ws && !p.opts.lenient {
          return err_at(
            p, "属性之间必须有空白（XML STag 产生式）",
          )
        }
        let name = match read_name(p) {
          Ok(__try_v_3) => __try_v_3
          Err(__try_e_3) => return Err(__try_e_3)
        }
        match check_qname(p, name) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        // XML WFC: No Duplicate Attributes。expat 也会拒绝同一限定名重复。
        if has_attr_name(attrs, name) {
          return err_at(p, "属性 '" + name + "' 重复（违反 XML WFC）")
        }
        skip_ws(p)
        if cur(p) != Some('=') {
          if p.opts.lenient {
            // XHTML 里允许 `<input checked>` 这类无值属性，按空值处理
            attrs.push((name, name))
          } else {
            return err_at(p, "属性 '" + name + "' 之后期望 '='")
          }
        } else {
          p.pos = p.pos + 1
          skip_ws(p)
          let raw = match read_attr_value(p) {
            Ok(__try_v_4) => __try_v_4
            Err(__try_e_4) => return Err(__try_e_4)
          }
          let decoded = match
            decode_entities_in(
              raw,
              p.opts,
              p.entities,
              0,
              true,
              false,
              p.budget,
            ) {
            Ok(__try_v_5) => __try_v_5
            Err(__try_e_5) => return Err(__try_e_5)
          }
          // 裸 '<' 已在词法阶段（read_quoted_with）按源码字符检查。
          // 这里不能再对**解码后**的文本判断：`title="1 &lt; 2"` 与
          // `&#60;` 都是合法属性值，解码后必然含 '<'，旧检查会把它们整章拒掉。
          attrs.push((name, decoded))
        }
      }
    }
  }
  // 内部 ATTLIST 声明的默认属性与按类型归一化（XML 1.0 §3.3.3）。
  match apply_attdecls(p, tag, attrs) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  // XML Namespaces 1.0：本元素声明的 xmlns 覆盖祖先同名前缀。
  // `xmlns="URI"` 写默认命名空间（键 ""），`xmlns:p="URI"` 写前缀 p。
  let scope = merge_ns_scope(ns, attrs)
  // 命名空间一致性：未绑定前缀、重绑保留前缀、同一展开名重复属性都是
  // 非良构（XML Namespaces 1.0 §3、§6.3）。只在 strict 报告，宽松模式
  // 保留给真实脏语料——它按局部名兼容匹配，不能因为脏前缀整章打不开。
  if !p.opts.lenient {
    match check_namespaces(p, tag, attrs, scope) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
  }
  if self_closed {
    return Ok(Element::{ tag, attrs, children: [], ns: scope, })
  }
  if is_void_tag(tag, p.opts) {
    // XHTML 允许 `<meta/>`，但 EPUB 里也常见 `<meta>...</meta>`；
    // 宽松模式遇到显式结束标签时要吃掉它，不能留给父元素当成错配。
    // 结束标签内部允许空白：`<br></br >` 是合法 XML。
    let saved = p.pos
    skip_ws(p)
    if starts_here(p, "</") {
      p.pos = p.pos + 2
      let close_name = match read_name(p) {
        Ok(v) => v
        Err(_) => ""
      }
      if @util.ascii_lower(close_name) == @util.ascii_lower(tag) {
        skip_ws(p)
        if cur(p) == Some('>') {
          p.pos = p.pos + 1
        } else {
          p.pos = saved
        }
      } else {
        p.pos = saved
      }
    } else {
      p.pos = saved
    }
    return Ok(Element::{ tag, attrs, children: [], ns: scope, })
  }
  p.depth = p.depth + 1
  let children : Array[Node] = []
  let closed = parse_children(p, tag, children, scope)
  p.depth = p.depth - 1
  match closed {
    Err(e) => return Err(e)
    Ok(_) => Ok(Element::{ tag, attrs, children, ns: scope, })
  }
}

///|
/// 把当前元素上的 xmlns 声明合并进祖先作用域；同名前缀后者覆盖前者。
fn merge_ns_scope(
  parent : Array[(String, String)],
  attrs : Array[(String, String)],
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for kv in parent {
    out.push(kv)
  }
  for kv in attrs {
    // XML Namespaces 逐字匹配：`xmlns` 声明本身也区分大小写。
    // `XMLNS:p` 只是普通属性，不能绑定前缀 p（X9）；旧实现把属性名
    // 小写化后识别，使应报未绑定的文档在 strict 下通过。
    if kv.0 == "xmlns" {
      set_ns(out, "", kv.1)
    } else if @util.starts_with(kv.0, "xmlns:") {
      // `xmlns:X` 绑定的是前缀 `X`，不是 `x`；绑定键必须取自原属性名。
      let prefix = @util.slice_string(kv.0, 6, @util.to_chars(kv.0).length())
      set_ns(out, prefix, kv.1)
    }
  }
  out
}

///|
/// XML 1.0 §3.3.3 对非 CDATA 类型的属性值归一化：去掉首尾空白，把连续空白
/// 折成一个空格。CDATA 属性只经过词法阶段（换行 / 制表 → 空格），不折叠。
///
/// 只折叠 `#x20`：字符引用 `&#9;` 产生的 TAB 在 tokenized 属性里**不**折叠
/// （§3.3.3 只要求把连续的 space (#x20) 折成一个），旧实现按 `is_xml_space`
/// 连 TAB / LF 一起折叠，与规范不符（XML-08）。
fn collapse_ws(s : String) -> String {
  let cs = @util.to_chars(s)
  let out : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  let mut pending_space = false
  while i < n {
    if cs[i] == ' ' {
      pending_space = out.length() > 0
    } else {
      if pending_space {
        out.push(' ')
        pending_space = false
      }
      out.push(cs[i])
    }
    i = i + 1
  }
  @util.from_chars(out)
}

///|
/// 应用内部 ATTLIST 声明：显式属性按声明类型归一化，缺省属性补默认值。
/// 只有验证处理器「必须」这么做，但声明既然读了，就按 §3.3.3 用上——
/// 否则 `<!ATTLIST a k CDATA "dv">` 的默认值在 DOM 里查不到。
fn apply_attdecls(
  p : XP,
  tag : String,
  attrs : Array[(String, String)],
) -> Result[Unit, String] {
  if p.attdecls.length() == 0 {
    return Ok(())
  }
  // XML 1.0 §3.3.1：同一属性只能有一个 ATTLIST 声明。样书里重复声明时
  // **首次绑定生效**（Expat 行为）；旧实现让后面的 NMTOKENS 覆盖 CDATA，
  // 把 ` a   b ` 折成 `a b`（X6）。
  let bound : Array[String] = []
  for d in p.attdecls {
    if d.elem != tag {
      continue
    }
    let mut seen = false
    for name in bound {
      if name == d.name {
        seen = true
      }
    }
    if seen {
      continue
    }
    bound.push(d.name)
    let mut idx = 0
    let mut found = false
    while idx < attrs.length() {
      if attrs[idx].0 == d.name {
        found = true
        if d.ty == ATokenized {
          attrs[idx] = (d.name, collapse_ws(attrs[idx].1))
        }
        break
      }
      idx = idx + 1
    }
    if found {
      continue
    }
    match d.default {
      None => ()
      Some(raw) =>
        match
          decode_entities_in(raw, p.opts, p.entities, 0, true, false, p.budget) {
          // 默认属性是 AttValue：非法引用或非良构内容在 strict 下必须上报，
          // 旧实现静默吞掉解码错误，把裸 '<' 直接塞进 DOM（X11）。
          Err(e) =>
            if p.opts.lenient {
              ()
            } else {
              return Err("ATTLIST 默认属性 '" + d.name + "'：" + e)
            }
          Ok(v) => {
            let value = if d.ty == ATokenized { collapse_ws(v) } else { v }
            attrs.push((d.name, value))
          }
        }
    }
  }
  Ok(())
}

///|
/// XML Namespaces 1.0 §3 / §6.3 的良构要求，strict 入口逐条检查：
/// - 前缀必须在作用域内绑定（`xml` 隐式绑定，`xmlns` 不能作元素前缀）；
/// - `xmlns:xml` 只能绑定 XML 命名空间，其他前缀不能占用该 URI；
/// - 前缀不能用空串「取消绑定」（那是 Namespaces 1.1 的写法）；
/// - 同一 `{URI}local` 展开名不得出现两次（`p:k` 与 `q:k` 绑同一 URI 即冲突）。
fn check_namespaces(
  p : XP,
  tag : String,
  attrs : Array[(String, String)],
  scope : Array[(String, String)],
) -> Result[Unit, String] {
  for kv in attrs {
    let lname = local_name(kv.0)
    if kv.0 == "xmlns" {
      if kv.1 == XML_NS_URI || kv.1 == XMLNS_NS_URI {
        return err_at_unit(
          p, "默认命名空间不能绑定到 XML / xmlns 保留 URI",
        )
      }
      continue
    }
    // 仅逐字的 `xmlns:xxx` 是命名空间声明；`XMLNS:p` 是普通属性（X9）。
    if @util.starts_with(kv.0, "xmlns:") {
      if lname == "xmlns" {
        return err_at_unit(p, "不能声明 xmlns 前缀本身")
      }
      if lname == "xml" && kv.1 != XML_NS_URI {
        return err_at_unit(
          p,
          "xml 前缀只能绑定到 " +
          XML_NS_URI +
          "（XML Namespaces 1.0 §3）",
        )
      }
      if lname != "xml" && kv.1 == XML_NS_URI {
        return err_at_unit(
          p,
          "XML 命名空间 URI 是保留的，不能绑定给前缀 '" +
          lname +
          "'",
        )
      }
      if kv.1 == "" {
        return err_at_unit(
          p,
          "前缀 '" +
          lname +
          "' 不能用空串取消绑定（XML Namespaces 1.0）",
        )
      }
      if kv.1 == XMLNS_NS_URI {
        return err_at_unit(p, "xmlns 命名空间 URI 是保留的")
      }
    }
  }
  let tag_prefix = prefix_of(tag)
  if tag_prefix != "" {
    if tag_prefix == "xmlns" {
      return err_at_unit(p, "元素名不能使用 xmlns 前缀")
    }
    if ns_lookup(scope, tag_prefix) == None {
      return err_at_unit(
        p,
        "元素 '" +
        tag +
        "' 使用了未绑定的命名空间前缀 '" +
        tag_prefix +
        "'",
      )
    }
  }
  // 属性：前缀必须绑定；展开名不得重复。
  let expanded : Array[(String, String)] = []
  for kv in attrs {
    if kv.0 == "xmlns" || @util.starts_with(kv.0, "xmlns:") {
      continue
    }
    let prefix = prefix_of(kv.0)
    let lname = local_name(kv.0)
    let uri = if prefix == "" {
      ""
    } else {
      match ns_lookup(scope, prefix) {
        None =>
          return err_at_unit(
            p,
            "属性 '" +
            kv.0 +
            "' 使用了未绑定的命名空间前缀 '" +
            prefix +
            "'",
          )
        Some(u) => u
      }
    }
    for prev in expanded {
      if prev.0 == uri && prev.1 == lname {
        return err_at_unit(
          p,
          "属性 '" +
          kv.0 +
          "' 与另一属性展开成同一个 {" +
          uri +
          "}" +
          lname +
          "（XML Namespaces 1.0 §6.3）",
        )
      }
    }
    expanded.push((uri, lname))
  }
  Ok(())
}

///|
/// 作用域内按前缀覆盖式写入绑定。
fn set_ns(
  scope : Array[(String, String)],
  prefix : String,
  uri : String,
) -> Unit {
  let n = scope.length()
  let mut i = 0
  while i < n {
    if scope[i].0 == prefix {
      scope[i] = (prefix, uri)
      return
    }
    i = i + 1
  }
  scope.push((prefix, uri))
}

///|
fn is_void_tag(tag : String, opts : ParseOptions) -> Bool {
  if !opts.lenient {
    return false
  }
  let t = @util.ascii_lower(tag)
  t == "area" ||
  t == "base" ||
  t == "br" ||
  t == "col" ||
  t == "embed" ||
  t == "hr" ||
  t == "img" ||
  t == "input" ||
  t == "link" ||
  // meta 故意不列入：EPUB OPF 的 `<meta refines="…">value</meta>` 有内容，
  // 若按 void 处理会丢值并让 `</meta>` 与父元素 metadata 错配（XML-08 回归）。
  t == "param" ||
  t == "source" ||
  t == "track" ||
  t == "wbr"
}

///|
/// 把 `<?target data?>` 的内部拆成（target，data）。target 到第一个空白为止，
/// data 去掉前导空白（XML 1.0 §2.6 PITarget / S）。
fn split_pi(body : String) -> (String, String) {
  let cs = @util.to_chars(body)
  let n = cs.length()
  let mut i = 0
  while i < n && !@util.is_xml_space(cs[i]) {
    i = i + 1
  }
  let target = @util.from_chars(@util.slice_chars(cs, 0, i))
  while i < n && @util.is_xml_space(cs[i]) {
    i = i + 1
  }
  (target, @util.from_chars(@util.slice_chars(cs, i, n)))
}

///|
fn parse_children(
  p : XP,
  open_tag : String,
  out : Array[Node],
  ns : Array[(String, String)],
) -> Result[Unit, String] {
  let n = p.src.length()
  while true {
    if p.pos >= n {
      // P8：宽松模式按 HTML 风格恢复——缺失的结束标签视为在 EOF 隐式闭合。
      // strict 仍严格报错；宽松模式的目标是可读，不是良构判定。
      if p.opts.lenient {
        return Ok(())
      }
      return Err(
        "第 " +
        p.pos.to_string() +
        " 个字符处：元素 '" +
        open_tag +
        "' 缺少结束标签",
      )
    }
    if cur(p) == Some('<') {
      if starts_here(p, "</") {
        p.pos = p.pos + 2
        let close = match read_name(p) {
          Ok(__try_v_6) => __try_v_6
          Err(__try_e_6) => return Err(__try_e_6)
        }
        skip_ws(p)
        if cur(p) != Some('>') {
          return Err(
            "第 " +
            p.pos.to_string() +
            " 个字符处：结束标签 '" +
            close +
            "' 未闭合",
          )
        }
        p.pos = p.pos + 1
        if close == open_tag {
          return Ok(())
        }
        if p.opts.lenient {
          // P8：大小写不一致已由上一分支按大小写无关匹配；其余错配
          // 在宽松模式下按「隐式闭合当前元素 + 吞掉这个结束标签」恢复。
          // 旧实现直接 Err，脏 XHTML 整章不可读，与「降级不 panic」
          // 的可读承诺有落差。strict 侧保持原样报「不匹配」。
          return Ok(())
        }
        return Err(
          "第 " +
          p.pos.to_string() +
          " 个字符处：结束标签 '" +
          close +
          "' 与当前元素 '" +
          open_tag +
          "' 不匹配",
        )
      } else if starts_here(p, "<!--") {
        // 注释不进入树：真实语料里注释常包裹被弃用的排版片段
        match skip_comment(p) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      } else if starts_here(p, "<![CDATA[") {
        p.pos = p.pos + 9
        let buf : Array[Char] = []
        let mut found = false
        while p.pos < n {
          if @util.matches_at(p.src, p.pos, @util.to_chars("]]>")) {
            p.pos = p.pos + 3
            found = true
            break
          }
          buf.push(p.src[p.pos])
          p.pos = p.pos + 1
        }
        if !found {
          return Err(
            "第 " + p.pos.to_string() + " 个字符处：CDATA 未闭合",
          )
        }
        out.push(EText(@util.from_chars(buf)))
      } else if starts_here(p, "<?") {
        // PITarget "xml" 是保留名，元素内容里不能出现（XML 1.0 §2.6）。
        if pi_target(p) == "xml" {
          return err_at_unit(
            p, "元素内容内不允许保留的 PITarget 'xml'",
          )
        }
        let body_start = p.pos + 2
        match skip_until(p, "?>") {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
        // 保留 PI 节点本身：宿主（分页、书签、规则）可能按 `<?pagebreak?>`
        // 一类指令定位，丢弃就再也查不到。
        let body = @util.from_chars(
          @util.slice_chars(p.src, body_start, p.pos - 2),
        )
        let pi = split_pi(body)
        if !p.opts.lenient && !valid_pi_target(pi.0) {
          return err_at_unit(
            p,
            "处理指令目标不合 PITarget 产生式：'" + pi.0 + "'",
          )
        }
        out.push(EPi(pi.0, pi.1))
      } else {
        let child = match parse_element(p, ns) {
          Ok(__try_v_7) => __try_v_7
          Err(__try_e_7) => return Err(__try_e_7)
        }
        out.push(EElement(child))
      }
    } else {
      let start = p.pos
      while p.pos < n && p.src[p.pos] != '<' {
        p.pos = p.pos + 1
      }
      let raw = @util.from_chars(@util.slice_chars(p.src, start, p.pos))
      // XML 1.0 §2.4 CharData 产生式：字符数据不得包含 "]]>"（它是 CDATA 的
      // 结束标记）。strict 报告；lenient 保留给真实语料。
      if !p.opts.lenient && @util.contains(raw, "]]>") {
        return err_at_unit(
          p, "字符数据中不得出现 ']]>'（XML 1.0 CharData）",
        )
      }
      let nodes = match decode_text_nodes(p, raw, ns) {
        Ok(__try_v_8) => __try_v_8
        Err(__try_e_8) => return Err(__try_e_8)
      }
      for n in nodes {
        out.push(n)
      }
    }
  }
  Err("不可达")
}

///|
fn read_attr_value(p : XP) -> Result[String, String] {
  match cur(p) {
    Some('"') => {
      p.pos = p.pos + 1
      read_quoted(p, '"')
    }
    Some('\'') => {
      p.pos = p.pos + 1
      read_quoted(p, '\'')
    }
    _ => err_at_str(p, "属性值必须用单引号或双引号包裹")
  }
}

///|
/// 属性值：禁止裸 '<'，并按 XML §3.3.3 把字面换行/制表归一化为空格。
fn read_quoted(p : XP, quote : Char) -> Result[String, String] {
  read_quoted_with(p, quote, false, true)
}

///|
/// 内部实体声明值 / 属性默认值：允许 '<'（在正文中引用时作为标记重新解析是
/// 合法的）。空白不做属性值归一化：替换文本里的 TAB / 换行原样保留——行尾
/// 已在入口按 §2.11 归一，这里只按原样收集。返回（值，结束引号之后的下标）。
fn read_entity_value(
  cs : Array[Char],
  from : Int32,
  quote : Char,
  to : Int32,
) -> Result[(String, Int32), String] {
  let buf : Array[Char] = []
  let mut i = from
  while i < to {
    let c = cs[i]
    if c == quote {
      return Ok((@util.from_chars(buf), i + 1))
    }
    buf.push(c)
    i = i + 1
  }
  Err("实体值引号未闭合")
}

///|
/// AttValue（属性值、ATTLIST 默认值）词法检查：裸 '<' 非良构，字符引用
/// 必须在声明时就能解析；一般实体是否存在留给解码阶段判断（DTD 声明顺序
/// 不保证 ATTLIST 在前、ENTITY 在后）。X10/X11。
fn validate_att_value(raw : String) -> Result[Unit, String] {
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] == '<' {
      return Err("AttValue 内不得出现裸 '<'")
    }
    if cs[i] == '&' {
      let mut j = i + 1
      while j < n && cs[j] != ';' && cs[j] != '&' && !@util.is_xml_space(cs[j]) {
        j = j + 1
      }
      if j >= n || cs[j] != ';' {
        return Err("AttValue 里的实体引用缺少 ';'")
      }
      let name = @util.from_chars(@util.slice_chars(cs, i + 1, j))
      if @util.starts_with(name, "#") {
        match decode_numeric(name) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      } else if !is_valid_xml_name(name) {
        return Err(
          "AttValue 里的实体引用不是合法 Name：'&" + name + ";'",
        )
      }
      i = j
    }
    i = i + 1
  }
  Ok(())
}

///|
/// Name ::= NameStartChar (NameChar)*，非空（XML 1.0 §2.3）。
fn is_valid_xml_name(name : String) -> Bool {
  let cs = @util.to_chars(name)
  if cs.length() == 0 || !is_name_start_char(cs[0]) {
    return false
  }
  let mut i = 1
  while i < cs.length() {
    if !is_name_char(cs[i]) {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 实体替换文本里的字符引用也必须合法，即使该实体从未被引用（X10）。
/// 一般实体引用保持原样，留到展开时按作用域解析。
fn validate_replacement_refs(raw : String) -> Result[Unit, String] {
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] == '&' {
      let mut j = i + 1
      while j < n && cs[j] != ';' && cs[j] != '&' && !@util.is_xml_space(cs[j]) {
        j = j + 1
      }
      if j >= n || cs[j] != ';' {
        // EntityValue 里的裸 '&'（如 "a & b"）不合文法（XML-06）。
        return Err("实体值里的 '&' 必须构成引用（缺少 ';'）")
      }
      let name = @util.from_chars(@util.slice_chars(cs, i + 1, j))
      if @util.starts_with(name, "#") {
        match decode_numeric(name) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
      } else if !is_valid_xml_name(name) {
        return Err("实体值里的引用不是合法 Name：'&" + name + ";'")
      }
      i = j
    } else if cs[i] == '%' {
      let mut j = i + 1
      while j < n && cs[j] != ';' && cs[j] != '%' && !@util.is_xml_space(cs[j]) {
        j = j + 1
      }
      if j >= n || cs[j] != ';' {
        // EntityValue ::= '"' ([^%&"] | PEReference | Reference)* '"'：
        // 裸 '%'（如 "100%"）不合文法（XML-06）。
        return Err(
          "实体值里的 '%' 必须构成参数实体引用（缺少 ';'）",
        )
      }
      i = j
    }
    i = i + 1
  }
  Ok(())
}

///|
fn read_quoted_with(
  p : XP,
  quote : Char,
  allow_lt : Bool,
  normalize_space : Bool,
) -> Result[String, String] {
  let n = p.src.length()
  let buf : Array[Char] = []
  while p.pos < n {
    let c = p.src[p.pos]
    if c == quote {
      p.pos = p.pos + 1
      return Ok(@util.from_chars(buf))
    }
    if c == '<' && !allow_lt {
      return Err(
        "第 " +
        p.pos.to_string() +
        " 个字符处：属性值内不得出现裸 '<'",
      )
    }
    if normalize_space && (c == '\n' || c == '\t' || c == '\r') {
      // XML 1.0 §2.11：CRLF 先归一成单个 LF，再做 §3.3.3 属性值空白归一化，
      // 所以 "a\r\nb" 得到 "a b" 而不是两个空格。
      if c == '\r' && p.pos + 1 < n && p.src[p.pos + 1] == '\n' {
        p.pos = p.pos + 1
      }
      buf.push(' ')
    } else {
      buf.push(c)
    }
    p.pos = p.pos + 1
  }
  Err("第 " + p.pos.to_string() + " 个字符处：属性值引号未闭合")
}

///|
/// 实体引用解码（公开入口，无内部实体表）。
/// 支持五个预定义实体与数字引用；未知命名实体在 lenient 模式下按字面保留，
/// 严格模式下报错。文档解析请用带内部实体表的入口。
pub fn decode_entities(
  text : String,
  opts : ParseOptions,
) -> Result[String, String] {
  decode_entities_in(text, opts, [], 0, false, false, [EXPANSION_BUDGET])
}

///|
fn internal_entity_value(
  entities : Array[(String, String)],
  name : String,
) -> String? {
  for ent in entities {
    if ent.0 == name {
      return Some(ent.1)
    }
  }
  None
}

///|
/// XML 的五个预定义实体与数字字符引用在任何上下文里都直接给字符，
/// 不参与「一般实体替换文本要作为标记重新解析」的规则。
/// XHTML DTD 词表也含 `lt`/`amp` 等同名项，必须优先按预定义处理（B14）。
fn is_predefined_ref(name : String) -> Bool {
  name == "lt" ||
  name == "gt" ||
  name == "amp" ||
  name == "quot" ||
  name == "apos" ||
  @util.starts_with(name, "#")
}

///|
fn decode_numeric_or_predefined(name : String) -> Result[String, String] {
  if @util.starts_with(name, "#") {
    return decode_numeric(name)
  }
  match name {
    "lt" => Ok("<")
    "gt" => Ok(">")
    "amp" => Ok("&")
    "quot" => Ok("\"")
    "apos" => Ok("'")
    _ => Ok("&" + name + ";")
  }
}

///|
/// 替换文本里是否含**字面** '<'（含递归的一般实体）。
/// 字符引用 `&#60;` 与预定义实体 `&lt;` 给出的 '<' 都是字符数据：
/// Expat 允许属性值里出现，WFC「No < in Attribute Values」只禁替换文本中的
/// 字面 '<'（X1/X4）。
fn replacement_has_markup_lt(
  raw : String,
  entities : Array[(String, String)],
  depth : Int32,
) -> Bool {
  if depth > 8 {
    return false
  }
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] == '<' {
      return true
    }
    if cs[i] == '&' {
      let mut j = i + 1
      let name_buf : Array[Char] = []
      let mut closed = false
      while j < n && cs[j] != ';' && cs[j] != '&' && !@util.is_xml_space(cs[j]) {
        if cs[j] == '<' {
          return true
        }
        name_buf.push(cs[j])
        j = j + 1
      }
      if j < n && cs[j] == ';' {
        closed = true
      }
      if closed {
        let name = @util.from_chars(name_buf)
        if !is_predefined_ref(name) {
          match internal_entity_value(entities, name) {
            Some(v) =>
              if replacement_has_markup_lt(v, entities, depth + 1) {
                return true
              }
            None => ()
          }
        }
        i = j
      }
    }
    i = i + 1
  }
  false
}

///|
fn append_text_node(out : Array[Node], buf : Array[Char]) -> Unit {
  if buf.length() > 0 {
    out.push(EText(@util.from_chars(buf)))
  }
}

///|
/// XML 1.0 §4.5「内部实体替换文本的构造」：实体值里的**字符引用立即展开一次**，
/// 一般实体引用（含五个预定义实体）保留到引用处再展开（XML-02）。
///
/// - `<!ENTITY x "&#38;#60;">` 的替换文本是字面 `&#60;`，在引用处按内容重新
///   解析才得到字符 `<`；旧实现把它当普通文本，输出字面 `&#60;`。
/// - `<!ENTITY x "&#60;">` 的替换文本含字面 `<`，属性值引用它违反 WFC
///   「No < in Attribute Values」，strict 必须拒绝；旧实现漏检。
/// - `&#32;` 等非标记字符引用同样在声明期展开，`&#60;a&#32;href='x'/&#62;`
///   由此成为可被重新解析的标记。
fn construct_replacement_text(
  raw : String,
  lenient : Bool,
) -> Result[String, String] {
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let out : Array[Char] = []
  let mut i = 0
  while i < n {
    if cs[i] != '&' {
      out.push(cs[i])
      i = i + 1
      continue
    }
    let mut j = i + 1
    while j < n && cs[j] != ';' && cs[j] != '&' && !@util.is_xml_space(cs[j]) {
      j = j + 1
    }
    if j >= n || cs[j] != ';' {
      // 不构成引用：原样保留（strict 的良构性由 validate_replacement_refs 负责）。
      out.push('&')
      i = i + 1
      continue
    }
    let name = @util.from_chars(@util.slice_chars(cs, i + 1, j))
    if @util.starts_with(name, "#") {
      match decode_numeric(name) {
        Ok(v) =>
          for ch in @util.to_chars(v) {
            out.push(ch)
          }
        Err(e) =>
          if lenient {
            // 脏输入：保留引用字面量，交给引用处的上下文处理。
            for ch in @util.slice_chars(cs, i, j + 1) {
              out.push(ch)
            }
          } else {
            return Err(e)
          }
      }
    } else {
      // 一般实体引用与预定义实体引用保留到引用处展开。
      for ch in @util.slice_chars(cs, i, j + 1) {
        out.push(ch)
      }
    }
    i = j + 1
  }
  Ok(@util.from_chars(out))
}

///|
/// 替换文本在声明期已按 §4.5 构造完毕（字符引用展开一次），引用处只需把它
/// 原样交给解析器按上下文重新解析：属性、CDATA、注释与 PI 的边界由解析器自己
/// 的词法处理（X2）。这里不再把数字引用改写成标记——那会把 `&#38;#60;` 构造
/// 出的字面 `&#60;` 错当成标记起点（XML-02）。
fn prepare_replacement_markup(raw : String) -> Result[String, String] {
  let cs = @util.to_chars(raw)
  let n = cs.length()
  let out : Array[Char] = []
  let cdata = @util.to_chars("<![CDATA[")
  let comment = @util.to_chars("<!--")
  let pi = @util.to_chars("<?")
  let cdata_end = @util.to_chars("]]>")
  let comment_end = @util.to_chars("-->")
  let pi_end = @util.to_chars("?>")
  let mut i = 0
  while i < n {
    let is_cdata = @util.matches_at(cs, i, cdata)
    let is_comment = @util.matches_at(cs, i, comment)
    let is_pi = @util.matches_at(cs, i, pi)
    if is_cdata || is_comment || is_pi {
      let open = if is_cdata {
        cdata
      } else if is_comment {
        comment
      } else {
        pi
      }
      let close = if is_cdata {
        cdata_end
      } else if is_comment {
        comment_end
      } else {
        pi_end
      }
      for ch in open {
        out.push(ch)
      }
      i = i + open.length()
      while i < n && !@util.matches_at(cs, i, close) {
        out.push(cs[i])
        i = i + 1
      }
      if i < n {
        for ch in close {
          out.push(ch)
        }
        i = i + close.length()
      }
      continue
    }
    if cs[i] == '"' || cs[i] == '\'' {
      let q = cs[i]
      out.push(q)
      i = i + 1
      while i < n && cs[i] != q {
        out.push(cs[i])
        i = i + 1
      }
      if i < n {
        out.push(q)
        i = i + 1
      }
      continue
    }
    // 数字字符引用在声明期已按 §4.5 展开；这里原样保留，交给引用处的上下文
    // 解析（内容里是字符数据，属性值里是字符，CDATA / 注释 / PI 里是字面量）。
    out.push(cs[i])
    i = i + 1
  }
  Ok(@util.from_chars(out))
}

///|
/// 正文中的实体引用：内部实体的替换文本必须作为标记重新解析。
/// 这正是 XML 1.0 §4.4.5 与 expat 的行为；属性值仍走 `decode_entities_in`。
fn decode_text_nodes(
  p : XP,
  raw : String,
  ns : Array[(String, String)],
) -> Result[Array[Node], String] {
  let cs = @util.to_chars(raw)
  let out : Array[Node] = []
  let mut buf : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] != '&' {
      buf.push(cs[i])
      i = i + 1
    } else {
      let mut j = i + 1
      let name_buf : Array[Char] = []
      let mut closed = false
      // Name 产生式没有长度上限，不能在固定字符数处截断。
      while j < n {
        if cs[j] == ';' {
          closed = true
          break
        }
        if cs[j] == '&' || @util.is_xml_space(cs[j]) || cs[j] == '<' {
          break
        }
        name_buf.push(cs[j])
        j = j + 1
      }
      if !closed {
        if p.opts.lenient {
          buf.push('&')
          i = i + 1
        } else {
          return Err(
            "第 " + i.to_string() + " 个字符处：实体引用缺少 ';'",
          )
        }
      } else {
        let name = @util.from_chars(name_buf)
        if is_predefined_ref(name) {
          // `&lt;` / `&#60;` 直接给字符，不进「一般实体作为标记重解析」分支。
          match decode_numeric_or_predefined(name) {
            Ok(v) =>
              for ch in @util.to_chars(v) {
                buf.push(ch)
              }
            Err(e) => return Err(e)
          }
        } else {
          match internal_entity_value(p.entities, name) {
            Some(raw) => {
              if p.entity_depth >= 8 {
                return Err(
                  "内部实体 '" + name + "' 替换嵌套超过 8 层",
                )
              }
              // X2：替换文本必须留在原始词法上下文里交给解析器处理。
              // 旧实现先整体展开成字符串，替换文本里的 `&quot;` 一旦出现在
              // 双引号属性值中就变成裸引号，CDATA 里的字面引用也被展开。
              // 现在把原始替换文本作为片段按标记重新解析：属性、CDATA、
              // PI 与嵌套实体都由同一套上下文规则处理（§4.4.5）。
              match charge_expansion(p, raw.length()) {
                Ok(_) => ()
                Err(e) => return Err(e)
              }
              let value = match prepare_replacement_markup(raw) {
                Ok(v) => v
                Err(e) => return Err(e)
              }
              append_text_node(out, buf)
              buf = []
              let fragment = "<moonread-fragment>" +
                value +
                "</moonread-fragment>"
              let sub = XP::{
                src: @util.to_chars(fragment),
                pos: 0,
                depth: p.depth,
                opts: p.opts,
                entities: p.entities,
                param_entities: p.param_entities,
                attdecls: p.attdecls,
                entity_depth: p.entity_depth + 1,
                budget: p.budget,
              }
              let el = match parse_element(sub, ns) {
                Ok(__try_v_9) => __try_v_9
                Err(__try_e_9) =>
                  return Err(
                    "内部实体 '" +
                    name +
                    "' 替换文本解析失败：" +
                    __try_e_9,
                  )
              }
              skip_ws(sub)
              if sub.pos != sub.src.length() {
                return Err(
                  "内部实体 '" + name + "' 替换文本含多余内容",
                )
              }
              for node in el.children {
                out.push(node)
              }
            }
            None =>
              match
                resolve_entity(name, p.opts, p.entities, 0, false, p.budget) {
                Ok(Some(s)) =>
                  for ch in @util.to_chars(s) {
                    buf.push(ch)
                  }
                Ok(None) =>
                  if p.opts.lenient {
                    buf.push('&')
                    for ch in name_buf {
                      buf.push(ch)
                    }
                    buf.push(';')
                  } else {
                    return Err(
                      "第 " +
                      i.to_string() +
                      " 个字符处：未声明的实体 '&" +
                      name +
                      ";'",
                    )
                  }
                Err(e) => return Err(e)
              }
          }
        }
        i = j + 1
      }
    }
  }
  append_text_node(out, buf)
  Ok(out)
}

///|
/// 实体解码内部实现：`entities` 为 DOCTYPE 内部子集声明的内部实体表；
/// `depth` 防止实体循环引用导致无限递归（上限 8）。
fn decode_entities_in(
  text : String,
  opts : ParseOptions,
  entities : Array[(String, String)],
  depth : Int32,
  in_attr : Bool,
  normalize_ref_ws : Bool,
  budget : Array[Int32],
) -> Result[String, String] {
  if depth > 8 {
    return Err("实体引用嵌套超过 8 层，疑似循环引用")
  }
  let cs = @util.to_chars(text)
  let out : Array[Char] = []
  let n = cs.length()
  let mut i = 0
  while i < n {
    if cs[i] != '&' {
      // XML 1.0 §3.3.3：属性值与实体替换文本里的字面 TAB/LF 折成空格；
      // 源文档的字符引用原样保留，实体替换文本里的字符引用在引用处归一。
      if in_attr && (cs[i] == '\n' || cs[i] == '\t' || cs[i] == '\r') {
        out.push(' ')
      } else {
        out.push(cs[i])
      }
      i = i + 1
    } else {
      let mut j = i + 1
      let buf : Array[Char] = []
      let mut closed = false
      // Name 产生式没有长度上限，不能在固定字符数处截断。
      while j < n {
        if cs[j] == ';' {
          closed = true
          break
        }
        if cs[j] == '&' || @util.is_xml_space(cs[j]) || cs[j] == '<' {
          break
        }
        buf.push(cs[j])
        j = j + 1
      }
      if !closed {
        if opts.lenient {
          out.push('&')
          i = i + 1
        } else {
          return Err(
            "第 " + i.to_string() + " 个字符处：实体引用缺少 ';'",
          )
        }
      } else {
        let name = @util.from_chars(buf)
        match resolve_entity(name, opts, entities, depth, in_attr, budget) {
          Ok(Some(s)) => {
            // WFC「No < in Attribute Values」（XML 1.0 §3.3.3）只禁
            // **替换文本里的字面 '<'**。直接写 `&#60;` 或 `&lt;` 给的是
            // 字符数据，Expat 接受；旧实现把两者一起拒，合法书打不开（X1）。
            // 预定义实体与字符引用给出的是字符数据，不参与 WFC 判断；
            // 其余引用才按「替换文本里的字面 '<'」核验（XML-01）。
            // WFC 只在 strict 上报；lenient 作为脏输入恢复，仍给出字符数据
            // （与其它 WFC「只在 strict 报告」的检查一致，保证 EPUB 降级可用）。
            let yields_markup_lt = if opts.lenient || is_predefined_ref(name) {
              false
            } else {
              match internal_entity_value(entities, name) {
                Some(raw) => replacement_has_markup_lt(raw, entities, 0)
                None => false
              }
            }
            if in_attr && yields_markup_lt {
              return Err(
                "第 " +
                i.to_string() +
                " 个字符处：属性值经实体 '&" +
                name +
                ";' 间接引入标记 '<'（XML 1.0 WFC: No < in Attribute Values）",
              )
            }
            // X4：一般实体替换文本里的字符引用在这一阶段归一。Expat 对
            // `<!ENTITY t "&#9;">` + `a="&t;"` 给出空格，对直接 `a="&#9;"`
            // 则保留 TAB——两种来源必须由 normalize_ref_ws 区分。
            let text = if in_attr &&
              normalize_ref_ws &&
              @util.starts_with(name, "#") {
              let mapped : Array[Char] = []
              for ch in @util.to_chars(s) {
                if ch == '\n' || ch == '\t' || ch == '\r' {
                  mapped.push(' ')
                } else {
                  mapped.push(ch)
                }
              }
              @util.from_chars(mapped)
            } else {
              s
            }
            for ch in @util.to_chars(text) {
              out.push(ch)
            }
          }
          Ok(None) =>
            if opts.lenient {
              out.push('&')
              for ch in buf {
                out.push(ch)
              }
              out.push(';')
            } else {
              return Err(
                "第 " +
                i.to_string() +
                " 个字符处：未声明的实体 '&" +
                name +
                ";'",
              )
            }
          Err(e) => return Err(e)
        }
        i = j + 1
      }
    }
  }
  Ok(@util.from_chars(out))
}

///|
fn resolve_entity(
  name : String,
  opts : ParseOptions,
  entities : Array[(String, String)],
  depth : Int32,
  in_attr : Bool,
  budget : Array[Int32],
) -> Result[String?, String] {
  let cs = @util.to_chars(name)
  if cs.length() == 0 {
    // `&;` 在 lenient 下按字面恢复（调用方会把 `&` + 空名 + `;` 拼回去），
    // strict 仍然是非良构（XML-08）。
    if opts.lenient {
      return Ok(None)
    }
    return Err("空实体引用 '&;'")
  }
  // XML 1.0 §4.6：五个预定义实体在任何上下文都直接给出字符，**优先于**内部
  // 子集与 XHTML 离线词表里的同名单。旧实现先查实体表，`&lt;` 会命中词表里
  // 的裸 "<"，属性值被 WFC「No < in Attribute Values」误拒（strict 与 lenient
  // 双双失败）；`&amp;` 则递归解码裸 '&' 报「实体引用缺少 ';'」（XML-01）。
  if name == "lt" {
    return Ok(Some("<"))
  } else if name == "gt" {
    return Ok(Some(">"))
  } else if name == "amp" {
    return Ok(Some("&"))
  } else if name == "quot" {
    return Ok(Some("\""))
  } else if name == "apos" {
    return Ok(Some("'"))
  }
  // 字符引用同样先于实体表：实体名不可能以 '#' 开头，结果等价但语义明确。
  if cs[0] == '#' {
    return Ok(
      Some(
        match decode_numeric(name) {
          Ok(v) => v
          Err(e) => return Err(e)
        },
      ),
    )
  }
  // 内部实体优先于 lenient 的 nbsp 兜底；外部实体不入表，故不会被解析
  for ent in entities {
    if ent.0 == name {
      // X12：在任何分配前预扣替换文本长度。正文与属性共享同一预算。
      match charge_budget(budget, ent.1.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      return Ok(
        Some(
          match
            decode_entities_in(
              ent.1,
              opts,
              entities,
              depth + 1,
              in_attr,
              in_attr,
              budget,
            ) {
            Ok(v) => v
            Err(e) => return Err(e)
          },
        ),
      )
    }
  }
  if cs[0] == '#' {
    return Ok(
      Some(
        match decode_numeric(name) {
          Ok(__try_v_10) => __try_v_10
          Err(__try_e_10) => return Err(__try_e_10)
        },
      ),
    )
  }
  if name == "lt" {
    Ok(Some("<"))
  } else if name == "gt" {
    Ok(Some(">"))
  } else if name == "amp" {
    Ok(Some("&"))
  } else if name == "quot" {
    Ok(Some("\""))
  } else if name == "apos" {
    Ok(Some("'"))
  } else if name == "nbsp" {
    // 非 XML 预定义实体，但真实 EPUB 语料里出现率极高
    if opts.lenient {
      Ok(Some("\u{a0}"))
    } else {
      Ok(None)
    }
  } else {
    Ok(None)
  }
}

///|
fn decode_numeric(name : String) -> Result[String, String] {
  let cs = @util.to_chars(name)
  let is_hex = cs.length() > 1 && cs[1] == 'x'
  let digits = @util.from_chars(
    @util.slice_chars(cs, if is_hex { 2 } else { 1 }, cs.length()),
  )
  if digits.length() == 0 {
    return Err("数字实体缺少数字：&" + name + ";")
  }
  let mut cp = 0
  let base = if is_hex { 16 } else { 10 }
  for c in digits {
    let v = if is_hex {
      match @util.hex_digit_value(c) {
        Some(v) => v
        None => return Err("数字实体含非法字符：&" + name + ";")
      }
    } else {
      match @util.digit_value(c) {
        Some(v) => v
        None => return Err("数字实体含非法字符：&" + name + ";")
      }
    }
    cp = cp * base + v
    // 累积过程中就挡住溢出：Int32 回绕会把越界码位变成「合法」字母。
    if cp > 0x10ffff {
      return Err("数字实体码位超出 Unicode 范围：&" + name + ";")
    }
  }
  if !is_xml_char(cp) {
    return Err(
      "数字实体码位非法（XML Char production）：" + cp.to_string(),
    )
  }
  match @util.codepoint_to_char(cp) {
    Some(ch) => Ok(@util.char_to_string(ch))
    None => Err("数字实体码位非法：" + cp.to_string())
  }
}

///|
/// XML 1.0 §2.2 Char production。expat 同样拒绝 #x0、#x1 等控制码位。
fn is_xml_char(cp : Int32) -> Bool {
  cp == 0x9 ||
  cp == 0xa ||
  cp == 0xd ||
  (cp >= 0x20 && cp <= 0xd7ff) ||
  (cp >= 0xe000 && cp <= 0xfffd) ||
  (cp >= 0x10000 && cp <= 0x10ffff)
}

// ---------------- 访问器 ----------------

// ---------------- 命名空间（XML Namespaces 1.0） ----------------
//
// EPUB 3.3 §3.9 要求所有 XML 媒体类型都是符合 XML Namespaces 1.0 的文档。
// 元素身份 = {命名空间 URI} + local name，不是「裸 local name」。
// 标准词汇（dc:title、opf:item、epub:type…）必须核对前缀绑定的 URI；
// 外来命名空间里恰好同名的入口（如 <x:title xmlns:x="urn:foreign">）
// 不得被当成标准词汇，否则会把外来文档语义错误地塞进元数据。

///|
/// OCF 容器文档（META-INF/container.xml）命名空间。
pub const OCF_NS : String = "urn:oasis:names:tc:opendocument:xmlns:container"

///|
/// OPF / package 文档命名空间。
pub const OPF_NS : String = "http://www.idpf.org/2007/opf"

///|
/// Dublin Core 元素命名空间。
pub const DC_NS : String = "http://purl.org/dc/elements/1.1/"

///|
/// EPUB 3 语义词汇表命名空间（epub:type）。
pub const OPS_NS : String = "http://www.idpf.org/2007/ops"

///|
/// NCX 命名空间（EPUB 2）。
pub const NCX_NS : String = "http://www.daisy.org/z3986/2005/ncx/"

///|
/// XHTML 命名空间（EPUB 3 内容文档）。
pub const XHTML_NS : String = "http://www.w3.org/1999/xhtml"

///|
/// 取限定名的前缀部分：`dc:title` -> `"dc"`；无前缀返回 `""`。
pub fn prefix_of(tag : String) -> String {
  let parts = @util.split_char(tag, ':')
  if parts.length() >= 2 {
    parts[0]
  } else {
    ""
  }
}

///|
/// 按前缀取当前作用域里的命名空间 URI（未绑定返回空串）。
///
/// `scheme` 这类「前缀 + 词表名」的属性值要靠它判断词表身份：
/// `xmlns:m="http://id.loc.gov/vocabulary/"` 下的 `m:relators` 与
/// 字面的 `marc:relators` 是同一个词表（B9）。
pub fn ns_uri(el : Element, prefix : String) -> String {
  match ns_lookup(el.ns, prefix) {
    Some(uri) => uri
    None => ""
  }
}

///|
/// 元素按其前缀在作用域内解析出的命名空间 URI；无前缀元素用默认命名空间。
/// 未声明的前缀返回空串（调用方据此判定为外来/未知命名空间）。
pub fn namespace_uri(el : Element) -> String {
  let prefix = prefix_of(el.tag)
  match ns_lookup(el.ns, prefix) {
    Some(uri) => uri
    None => ""
  }
}

///|
fn ns_lookup(scope : Array[(String, String)], prefix : String) -> String? {
  // `xml` 前缀按定义始终绑定到 XML 命名空间，不需声明（XML Namespaces §3）。
  if prefix == "xml" {
    return Some(XML_NS_URI)
  }
  for kv in scope {
    if kv.0 == prefix {
      return Some(kv.1)
    }
  }
  None
}

///|
/// 按 XML Namespaces 的元素身份判定标准词汇。
/// - local name 与 URI 都按 XML Namespaces 1.0 **大小写敏感**比较；
/// - 未声明命名空间的元素不再自动命中带 URI 的标准词汇。
/// `want_uri` 传空串表示只按 local name 判定（宽松入口）。
pub fn element_is(el : Element, want_local : String, want_uri : String) -> Bool {
  if local_name(el.tag) != want_local {
    return false
  }
  if want_uri.length() == 0 {
    return true
  }
  namespace_uri(el) == want_uri
}

///|
/// 历史语料兼容入口：未声明命名空间（`uri == ""`）的同名元素仍按 local name
/// 命中，但外来命名空间绝不混入。只给明确需要兼容 OPF2 / 无命名空间 XHTML
/// 的调用方使用（XML-07）。
pub fn element_is_legacy(
  el : Element,
  want_local : String,
  want_uri : String,
) -> Bool {
  if local_name(el.tag) != want_local {
    return false
  }
  let uri = namespace_uri(el)
  uri.length() == 0 || uri == want_uri
}

///|
/// 去掉命名空间前缀，`opf:scheme` -> `scheme`。
pub fn local_name(tag : String) -> String {
  let parts = @util.split_char(tag, ':')
  if parts.length() == 0 {
    tag
  } else {
    parts[parts.length() - 1]
  }
}

///|
/// 标签的 local name 是否逐字等于 `want`（XML 名称大小写敏感）。
pub fn tag_is(el : Element, want : String) -> Bool {
  local_name(el.tag) == want
}

///|
/// 历史语料兼容入口：`tag_is` 的大小写无关版本（XML-07）。
pub fn tag_is_forgiving(el : Element, want : String) -> Bool {
  @util.ascii_lower(local_name(el.tag)) == @util.ascii_lower(want)
}

///|
pub fn get_attr(el : Element, name : String) -> String? {
  let mut found : String? = None
  for kv in el.attrs {
    if kv.0 == name {
      found = Some(kv.1)
      break
    }
  }
  found
}

///|
/// 大小写敏感 + **命名空间感知**的属性查找。
///
/// XML Namespaces 1.0：属性名大小写敏感，无前缀属性不带命名空间，与同名带
/// 前缀属性是两个不同属性。`lang` 查询优先取 `xml:lang`，二者同时存在时
/// XML 语义以 `xml:lang` 为主（XML-07）。
pub fn attr_ci(el : Element, name : String) -> String? {
  if name == "lang" {
    for kv in el.attrs {
      if kv.0 == "xml:lang" {
        return Some(kv.1)
      }
    }
  }
  for kv in el.attrs {
    if kv.0 == name {
      return Some(kv.1)
    }
  }
  None
}

///|
/// 历史语料兼容入口：属性名 ASCII 大小写无关的查找（XML-07）。
/// 只用于明确标注「脏语料回退」的读取路径。
pub fn attr_ci_forgiving(el : Element, name : String) -> String? {
  let want = @util.ascii_lower(name)
  if want == "lang" {
    for kv in el.attrs {
      if @util.ascii_lower(kv.0) == "xml:lang" {
        return Some(kv.1)
      }
    }
  }
  for kv in el.attrs {
    if @util.ascii_lower(kv.0) == want {
      return Some(kv.1)
    }
  }
  None
}

///|
/// 属性不存在时返回空串，供只关心「有或没有」的调用方使用。
pub fn attr_or_empty(el : Element, name : String) -> String {
  match attr_ci(el, name) {
    Some(v) => v
    None => ""
  }
}

///|
pub fn child_elements(el : Element) -> Array[Element] {
  let out : Array[Element] = []
  for c in el.children {
    match c {
      EElement(e) => out.push(e)
      EText(_) => ()
      EPi(_, _) => ()
    }
  }
  out
}

///|
pub fn child_text(el : Element) -> String {
  let mut acc = ""
  for c in el.children {
    match c {
      EText(t) => acc = acc + t
      EElement(_) => ()
      EPi(_, _) => ()
    }
  }
  acc
}

///|
/// 递归收集到字符数组，避免 `acc = acc + t` 在长章节里反复复制整段前缀。
fn append_text_content(el : Element, out : Array[Char]) -> Unit {
  for c in el.children {
    match c {
      EText(t) =>
        for ch in @util.to_chars(t) {
          out.push(ch)
        }
      EElement(e) => append_text_content(e, out)
      EPi(_, _) => ()
    }
  }
}

///|
/// 按文档顺序拼接全部后代文本。注意与 `child_text` 的区别：后者只取直接子文本。
pub fn text_content(el : Element) -> String {
  let out : Array[Char] = []
  append_text_content(el, out)
  @util.from_chars(out)
}

///|
pub fn find_child(el : Element, tag : String) -> Element? {
  let mut found : Element? = None
  for c in child_elements(el) {
    if tag_is(c, tag) {
      found = Some(c)
      break
    }
  }
  found
}

///|
pub fn find_all_child(el : Element, tag : String) -> Array[Element] {
  let out : Array[Element] = []
  for c in child_elements(el) {
    if tag_is(c, tag) {
      out.push(c)
    }
  }
  out
}

///|
/// 按文档顺序拼接标签内容：字符数据原样保留，`img`/`image` 用 `alt`
/// 顶替，`title` 取自身文字。这样 `Plate [图 alt=XII]. Illustration`
/// 得到 `Plate XII. Illustration`，不再丢掉 XII（B2）。
fn append_label_node(n : Node, out : String) -> String {
  match n {
    EText(t) => out + t
    EPi(_, _) => out
    EElement(e) =>
      if tag_is(e, "img") || tag_is(e, "image") {
        match attr_ci(e, "alt") {
          Some(v) => out + v
          None => out
        }
      } else if tag_is(e, "title") {
        out + text_content(e)
      } else {
        let mut acc = out
        for c in e.children {
          acc = append_label_node(c, acc)
        }
        acc
      }
  }
}

///|
/// 元素作为**标签/标题**呈现时的文字（nav 项、NCX navLabel、目录项）。
///
/// 内容模型允许把可见内容做成嵌入资源：`<a href="…"><img alt="插图"/></a>`
/// 没有任何字符数据，只按 `text_content` 取就会得到空标签（B2）。按
/// HTML-AAM 的顺序把文字、`alt`、后代 `<title>` 按内容位置合并，
/// 全为空时才退到 `aria-label`。
pub fn label_text(el : Element) -> String {
  let mut acc = ""
  for c in el.children {
    acc = append_label_node(c, acc)
  }
  let merged = @util.trim(acc)
  if merged.length() > 0 {
    return merged
  }
  match attr_ci(el, "aria-label") {
    Some(v) => @util.trim(v)
    None => ""
  }
}

///|
/// 前序遍历收集所有后代元素（不含自身）。
pub fn descendants(el : Element) -> Array[Element] {
  let out : Array[Element] = []
  collect_descendants(el, out)
  out
}

///|
fn collect_descendants(el : Element, out : Array[Element]) -> Unit {
  for c in child_elements(el) {
    out.push(c)
    collect_descendants(c, out)
  }
}

///|
pub fn find_descendant(el : Element, tag : String) -> Element? {
  let mut found : Element? = None
  for d in descendants(el) {
    if tag_is(d, tag) {
      found = Some(d)
      break
    }
  }
  found
}

///|
/// 按 `id` 属性在整棵树里找元素（EPUB 的 `spine idref`、nav 锚点都要用）。
pub fn find_by_id(root : Element, id : String) -> Element? {
  let mut found : Element? = None
  if plain_attr(root, "id") == Some(id) {
    return Some(root)
  }
  for d in descendants(root) {
    if plain_attr(d, "id") == Some(id) {
      found = Some(d)
      break
    }
  }
  found
}

///|
/// 只取无前缀的 id 属性：`xml:id` 与 `id` 在 XML 里是不同属性，
/// 按 local name 混用会让 id 查找命中错误节点。
///
/// 先按逐字名匹配，再退到 ASCII 大小写无关（脏语料兼容）。EPUB 的 spine
/// idref 与 nav 锚点指向的都是无前缀 `id`，因此 `id` 查询**不**识别 `xml:id`
/// ——否则同一值同时写在两者上时 find_by_id 会命中错误节点。
fn plain_attr(el : Element, name : String) -> String? {
  for kv in el.attrs {
    if kv.0 == name {
      return Some(kv.1)
    }
  }
  None
}

///|
/// XML `xml:id` 的独立访问器：它与无前缀 `id` 是两个不同属性，查询必须
/// 精确写全 QName；`find_by_id` 仍然只查 `id`（XML-07）。
pub fn xml_id(el : Element) -> String? {
  plain_attr(el, "xml:id")
}

///|
/// 按 `xml:id` 查找元素（不回退到 `id`）。
pub fn find_by_xml_id(root : Element, id : String) -> Element? {
  if xml_id(root) == Some(id) {
    return Some(root)
  }
  for d in descendants(root) {
    if xml_id(d) == Some(id) {
      return Some(d)
    }
  }
  None
}

///|
/// 元素总数，供语料回归（manifest 断言）使用。
pub fn count_elements(root : Element) -> Int32 {
  1 + descendants(root).length()
}
