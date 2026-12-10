/// EPUB 结构解析：container.xml / OPF / nav.xhtml / NCX / 加密声明。
///
/// 容错策略（出口条件「降级可用，不 panic」）：
/// - 一切解析函数返回 `Result`，错误信息带**中文原因 + 定位线索**；
/// - 可降级的问题（缺 nav、缺 spine、重复 id、非法 XML）走 `warnings`，
///   不阻断打开；只有「根本没有 OPF」这类致命问题才返回 `Err`。
/// - 已知风险 明确写了「真实 EPUB 语料比预期脏（概率：高）」，
///   所以这里的默认态度是**尽量解析出来并如实报告**，而不是严格拒绝。

///|
/// container.xml 解析结果。
#derive(Debug, Eq)
pub(all) struct ContainerInfo {
  /// rootfile 的 full-path，已规范化为归档内路径。
  opf_path : String
  version : String
  warnings : Array[String]
}

///|
/// OPF 解析结果。
#derive(Debug, Eq)
pub(all) struct OpfInfo {
  metadata : Metadata
  manifest : Array[ManifestItem]
  spine : Array[SpineItem]
  guide : Array[GuideRef]
  /// OPF 3.0 `<bindings>`（EPUB-05）。
  bindings : Array[MediaBinding]
  /// EPUB2/OPF2 的 `spine@toc`：指定 NCX 的 manifest id。
  /// 多份 NCX 时不能靠「第一份」猜，必须按这个 id 选。
  ncx_id : String
  package_version : String
  unique_id : String
  warnings : Array[String]
}

// ---------------- container.xml ----------------

///| 解析 container.xml。规范要求恰好一个 `application/oebps-package+xml` 的

///|
/// rootfile；多个时取第一个并告警。
pub fn parse_container(
  text : String,
  lenient : Bool,
) -> Result[ContainerInfo, String] {
  let opts = if lenient {
    @xml.lenient_options()
  } else {
    @xml.strict_options()
  }
  match @xml.parse_document_with(text, opts) {
    Err(e) => Err("container.xml 解析失败：" + e)
    Ok(root) => {
      if !@xml.tag_is(root, "container") || foreign_ns(root, @xml.OCF_NS) {
        return Err(
          "container.xml 根元素应为 OCF container，实际是 '" +
          root.tag +
          "'（URI " +
          @xml.namespace_uri(root) +
          "）",
        )
      }
      let warnings : Array[String] = []
      let files : Array[String] = []
      let mediatypes : Array[String] = []
      for rf in collect_rootfiles(root) {
        files.push(normalize_full_path(@xml.attr_or_empty(rf, "full-path")))
        mediatypes.push(lower_or_empty(@xml.attr_ci(rf, "media-type")))
      }
      let mut chosen = -1
      let mut i = 0
      while i < files.length() {
        if mediatypes[i] == "application/oebps-package+xml" {
          chosen = i
          break
        }
        i = i + 1
      }
      if chosen < 0 {
        if files.length() > 0 {
          chosen = 0
          warnings.push(
            "rootfile 的 media-type 不是 application/oebps-package+xml，按第一个条目处理",
          )
        } else {
          return Err("container.xml 的 rootfiles 内没有任何 rootfile")
        }
      }
      if files.length() > 1 {
        warnings.push(
          "container.xml 含 " +
          files.length().to_string() +
          " 个 rootfile，取第一个",
        )
      }
      let path = files[chosen]
      if path.length() == 0 {
        return Err("container.xml 的 rootfile 缺少 full-path")
      }
      Ok(ContainerInfo::{
        opf_path: path,
        version: lower_or_empty(@xml.attr_ci(root, "version")),
        warnings,
      })
    }
  }
}

///|
fn collect_rootfiles(root : @xml.Element) -> Array[@xml.Element] {
  let out : Array[@xml.Element] = []
  for d in @xml.descendants(root) {
    // X8：标准词汇按 {URI}local name 认，大小写精确；外来命名空间同名
    // rootfile 不能冒充 OCF 入口。
    if @xml.tag_is(d, "rootfile") && !foreign_ns(d, @xml.OCF_NS) {
      out.push(d)
    }
  }
  out
}

///| `full-path` 允许写成 `OEBPS/content.opf`，脏语料里也见过 `OEBPS\content.opf`

///|
/// 与 `./OEBPS/content.opf`。统一规范化，并在越出根时截断。
///
/// `full-path` 是相对于归档根的 **URL**，中文等非 ASCII 字符常写成
/// 百分号编码（`OPS/%E4%B9%A6.opf`）。必须先按 URL 规则解码再规范化，
/// 否则会拿字面的 `%E4%B9%A6` 去查 ZIP 条目而找不到文件。
/// 解码失败时退回原字符串并保留——让「条目不存在」的错误信息里仍能
/// 看到作者实际写的路径。
fn normalize_full_path(raw : String) -> String {
  let swapped = @util.replace_all(raw, "\\", "/")
  let trimmed = @util.trim(swapped)
  let decoded = match @util.percent_decode(trimmed) {
    Ok(v) => v
    Err(_) => trimmed
  }
  let no_lead = if @util.starts_with(decoded, "/") {
    @util.slice_string(decoded, 1, @util.to_chars(decoded).length())
  } else {
    decoded
  }
  @util.path_normalize("", no_lead)
}

// ---------------- OPF ----------------

///|
pub fn parse_opf(
  opf_path : String,
  text : String,
  lenient : Bool,
) -> Result[OpfInfo, String] {
  let opts = if lenient {
    @xml.lenient_options()
  } else {
    @xml.strict_options()
  }
  match @xml.parse_document_with(text, opts) {
    Err(e) => Err("OPF 解析失败：" + e)
    Ok(root) => {
      // §1.1：根元素身份是 {URI}local name。`x:package` 绑定到外来 URI
      // 时不能冒充 OPF 根元素；未声明命名空间的旧语料仍按 local name 兼容。
      if !@xml.tag_is(root, "package") || foreign_ns(root, @xml.OPF_NS) {
        return Err(
          "OPF 根元素应为 package（OPF 命名空间），实际是 '" +
          root.tag +
          "'",
        )
      }
      let warnings : Array[String] = []
      // EPUB-05：`unique-identifier` / `spine@toc` 必须 trim，否则与已 trim 的
      // `dc:identifier/@id` 匹配不上，唯一标识符解析失败。
      let unique_id = @util.trim(
        lower_attr_to_raw(@xml.get_attr(root, "unique-identifier")),
      )
      let package_version = lower_attr_to_raw(@xml.get_attr(root, "version"))
      let metadata_el = match find_opf_child(root, "metadata", warnings) {
        None => {
          warnings.push(
            "OPF 缺少 metadata 元素，元数据全部按空处理",
          )
          @xml.Element::{ tag: "metadata", attrs: [], children: [], ns: [], }
        }
        Some(m) => m
      }
      let manifest_el = match find_opf_child(root, "manifest", warnings) {
        None => {
          warnings.push("OPF 缺少 manifest 元素")
          @xml.Element::{ tag: "manifest", attrs: [], children: [], ns: [], }
        }
        Some(m) => m
      }
      let spine_el = match find_opf_child(root, "spine", warnings) {
        None => {
          warnings.push("OPF 缺少 spine 元素，章节顺序为空")
          @xml.Element::{ tag: "spine", attrs: [], children: [], ns: [], }
        }
        Some(s) => s
      }
      // §5.3.7：`package/@xml:lang` 是未标注元素的默认语言，
      // 而不是 `metadata/@xml:lang`。上一版读错元素，导致合法输入丢语言。
      let default_lang = @util.trim(@xml.attr_or_empty(root, "lang"))
      // EPUB 3.3 §7.2：`package/@prefix`（以及 `metadata/@prefix`）把短前缀
      // 绑定到词表 URI，`scheme`/`property` 里的前缀就按它解析，
      // 与 `xmlns` 是两套互不相干的机制（B9）。
      let vocab_prefixes = parse_prefix_attr(@xml.attr_or_empty(root, "prefix"))
      for kv in parse_prefix_attr(@xml.attr_or_empty(metadata_el, "prefix")) {
        vocab_prefixes.push(kv)
      }
      // EPUB-04：保留前缀不得用 `prefix` 重新声明（EPUBCheck 报
      // "Re-declaration of reserved prefix"）。声明到同一 URI 无害；声明到
      // 别的 URI 时以保留前缀为准并告警，避免外来词表顶替 dcterms/schema。
      for kv in vocab_prefixes {
        let reserved = reserved_prefix_uri(kv.0)
        if reserved.length() > 0 &&
          @util.ascii_lower(kv.1) != @util.ascii_lower(reserved) {
          push_warning(
            warnings,
            "prefix 重新声明了保留前缀 '" +
            kv.0 +
            "'，已改按保留前缀 " +
            reserved +
            " 解析",
          )
        }
      }
      let default_dir = @util.ascii_lower(
        @util.trim(@xml.attr_or_empty(root, "dir")),
      )
      let md = parse_metadata(
        opf_path, metadata_el, manifest_el, unique_id, default_lang, default_dir,
        package_version, vocab_prefixes, warnings,
      )
      let manifest = parse_manifest(opf_path, manifest_el, warnings)
      let spine = parse_spine(spine_el, manifest, warnings)
      md.page_progression_direction = spine_page_direction(spine_el)
      let guide = parse_guide(opf_path, root, warnings)
      for tag in (["metadata", "manifest", "spine"] : Array[String]) {
        if count_opf_children(root, tag) > 1 {
          push_warning(
            warnings,
            "OPF 出现多个 <" + tag + ">，只采纳第一份",
          )
        }
      }
      let bindings = parse_bindings(root, warnings)
      Ok(OpfInfo::{
        metadata: md,
        manifest,
        spine,
        guide,
        bindings,
        ncx_id: @util.trim(lower_attr_to_raw(@xml.get_attr(spine_el, "toc"))),
        package_version,
        unique_id,
        warnings,
      })
    }
  }
}

///|
fn lower_attr_to_raw(v : String?) -> String {
  match v {
    Some(s) => s
    None => ""
  }
}

///|
fn lower_or_empty(v : String?) -> String {
  match v {
    Some(s) => @util.ascii_lower(s)
    None => ""
  }
}

///|
fn push_warning(warnings : Array[String], msg : String) -> Unit {
  warnings.push(msg)
}

///|
/// EPUB 3.3 §7.2 的保留前缀（reserved prefixes）。
///
/// 这些前缀无需在 package 里声明就有固定 IRI，且规范禁止用 `prefix` 重新
/// 声明（EPUBCheck 会报 "Re-declaration of reserved prefix"），所以它们的
/// 优先级高于 `package@prefix` 与 `xmlns` 绑定；未命中的前缀返回空串，
/// 仍按声明/命名空间解析（EPUB-04）。
fn reserved_prefix_uri(prefix : String) -> String {
  if prefix == "a11y" {
    "http://www.idpf.org/epub/vocab/package/a11y/#"
  } else if prefix == "dcterms" {
    "http://purl.org/dc/terms/"
  } else if prefix == "marc" {
    "http://id.loc.gov/vocabulary/"
  } else if prefix == "media" {
    "http://www.idpf.org/epub/vocab/overlays/#"
  } else if prefix == "onix" {
    "http://www.editeur.org/ONIX/book/codelists/current.html#"
  } else if prefix == "rendition" {
    "http://www.idpf.org/vocab/rendition/#"
  } else if prefix == "schema" {
    "http://schema.org/"
  } else if prefix == "xsd" {
    "http://www.w3.org/2001/XMLSchema#"
  } else {
    ""
  }
}

///|
/// `scheme` 里前缀的命名空间 URI（`marc:relators` → `marc` 的绑定）。
/// 完整 URI 形式的 scheme 自身就是词表标识，无需再解析。
fn resolve_scheme_uri(
  el : @xml.Element,
  scheme : String,
  vocab_prefixes : Array[(String, String)],
) -> String {
  if scheme.length() == 0 || @util.contains(scheme, "://") {
    return ""
  }
  match @util.index_of(scheme, ":") {
    None => ""
    Some(i) => {
      let prefix = @util.slice_string(scheme, 0, i)
      // EPUB-04：保留前缀（`marc` 等）无需声明即有固定 IRI，且不得被
      // `prefix` 重新声明，所以先于 `package@prefix` / `xmlns` 判定。
      let reserved = reserved_prefix_uri(prefix)
      if reserved.length() > 0 {
        return reserved
      }
      // EPUB 3.3 §7.2：`scheme` 的前缀按 `package@prefix` / `metadata@prefix`
      // 解析，优先于同名的 XML 命名空间绑定；否则「同名但 URI 不同」时会
      // 取到外来词表，插画师退化成作者（B9）。前缀大小写敏感，逐字匹配。
      for kv in vocab_prefixes {
        if kv.0 == prefix {
          return kv.1
        }
      }
      @xml.ns_uri(el, prefix)
    }
  }
}

///|
/// `property` 前缀的完整 URL。保留前缀（EPUB-04）优先，其次 `package@prefix`，
/// 最后同名 XML 命名空间；都没有绑定时返回空串，避免把外来词表按字面拼写
/// 误认成 schema.org（E02）。
fn resolve_property_uri(
  el : @xml.Element,
  property : String,
  vocab_prefixes : Array[(String, String)],
) -> String {
  let prop = @util.trim(property)
  if @util.contains(prop, "://") {
    return @util.ascii_lower(prop)
  }
  match @util.index_of(prop, ":") {
    None => ""
    Some(i) => {
      let prefix = @util.slice_string(prop, 0, i)
      let local_part = @util.slice_string(
        prop,
        i + 1,
        @util.to_chars(prop).length(),
      )
      // EPUB-04：`dcterms` / `rendition` / `schema` 等保留前缀无需声明，
      // 没有它们时 `dcterms:modified` 展开不出 URI，词表身份只能靠字面猜。
      let reserved = reserved_prefix_uri(prefix)
      if reserved.length() > 0 {
        return @util.ascii_lower(reserved) + local_part
      }
      for kv in vocab_prefixes {
        if kv.0 == prefix {
          return @util.ascii_lower(kv.1) + local_part
        }
      }
      let uri = @xml.ns_uri(el, prefix)
      if uri.length() > 0 {
        @util.ascii_lower(uri) + local_part
      } else {
        ""
      }
    }
  }
}

///|
/// 解析 `prefix="a: uri b: uri"`（EPUB 3.3 §7.2 的属性值语法）。
fn parse_prefix_attr(v : String) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let toks = @util.split_xml_ws(v)
  let mut i = 0
  while i + 1 < toks.length() {
    let p = toks[i]
    if @util.ends_with(p, ":") {
      out.push(
        (@util.slice_string(p, 0, @util.to_chars(p).length() - 1), toks[i + 1]),
      )
      i = i + 2
    } else {
      i = i + 1
    }
  }
  out
}

///|
/// MARC relators 词表的 URI 判定（OPF 3.3 §D.3.10 的 `role` 词汇表）。
///
/// 只接受**完整的 relators 词表 URL**。`http://id.loc.gov/vocabulary`
/// 只是词表根，不能把根下的其他词表（如 iso639-2 语言词表）当成 MARC
/// 角色词表；旧实现按根判断，把语言代码 `eng` 收成了作者角色（E03）。
fn is_marc_relators_uri(uri : String) -> Bool {
  let u = @util.trim(@util.ascii_lower(uri))
  if u.length() == 0 {
    return false
  }
  u == "http://id.loc.gov/vocabulary/relators" ||
  u == "http://id.loc.gov/vocabulary/relators/" ||
  u == "https://id.loc.gov/vocabulary/relators" ||
  u == "https://id.loc.gov/vocabulary/relators/" ||
  u == "http://www.loc.gov/marc/relators" ||
  u == "http://www.loc.gov/marc/relators/"
}

///|
/// 这条 `role` 是否属于 MARC relators 词表。
///
/// 判定顺序：完整 URI → 前缀按 `xmlns` 解析出的 URI → 字面 `marc:relators`。
/// 无 `scheme` 时按规范默认词表处理（`role` 的默认词表就是 MARC relators）。
/// 旧实现只比字面 `marc:relators`，合法的无 scheme 角色与别名前缀都被
/// 当成「非默认词表」而丢弃，插画师于是被输出成作者 `aut`（B9）。
fn role_is_marc(r : RefineInfo) -> Bool {
  if r.scheme.length() == 0 {
    return true
  }
  if is_marc_relators_uri(r.scheme) {
    return true
  }
  if is_marc_relators_uri(r.scheme_uri) {
    return true
  }
  let lname = local_scheme_name(r.scheme)
  // 展开「前缀 URI + 局部名」得到完整 scheme URL 再比较；前缀只绑到
  // 词表根时也能正确识别 `marc:relators`，同时拒绝词表根下的其他词表。
  let full = if r.scheme_uri.length() > 0 {
    if @util.ends_with(r.scheme_uri, "/") {
      r.scheme_uri + lname
    } else {
      r.scheme_uri + "/" + lname
    }
  } else {
    ""
  }
  if is_marc_relators_uri(full) {
    return true
  }
  // 无 XML/EPUB 前缀绑定时保留字面别名兼容；有绑定则以 URI 为准。
  r.scheme_uri.length() == 0 && @util.ascii_lower(r.scheme) == "marc:relators"
}

///|
/// `marc:relators` → `relators`；无冒号时返回原值。
fn local_scheme_name(scheme : String) -> String {
  match @util.index_of(scheme, ":") {
    None => scheme
    Some(i) =>
      @util.slice_string(scheme, i + 1, @util.to_chars(scheme).length())
  }
}

///|
/// 解析出的角色与「是否由出版物声明」。
///
/// §D.3.10：`role` 的词汇表基于 MARC relators。自定义 scheme 的 role
/// 不能覆盖作者角色，否则会给出错误语义；但**合法**的 MARC 写法
/// （无 scheme、别名前缀、完整 URI）必须生效（B9）。
fn refines_role(md : Metadata, target : String) -> (String, Bool) {
  for r in md.refines {
    if r.target == target && r.property == "role" && role_is_marc(r) {
      let v = @util.ascii_lower(@util.trim(r.value))
      if v.length() > 0 {
        return (v, true)
      }
    }
  }
  ("", false)
}

///|
/// `xml:lang`（其次无前缀 `lang`）的值；都没有返回 None。
/// 返回 `Some("")` 表示**显式重置**语言，与「未声明」不同（B8）。
fn lang_attr(el : @xml.Element) -> String? {
  for kv in el.attrs {
    if @util.ascii_lower(kv.0) == "xml:lang" {
      return Some(@util.trim(kv.1))
    }
  }
  for kv in el.attrs {
    if !@util.contains(kv.0, ":") && @util.ascii_lower(kv.0) == "lang" {
      return Some(@util.trim(kv.1))
    }
  }
  None
}

///|
/// 语言继承：元素自身的 `xml:lang` 覆盖父级；`xml:lang=""` 清空。
fn inherit_lang(el : @xml.Element, parent : String) -> String {
  match lang_attr(el) {
    Some(v) => v
    None => parent
  }
}

///|
/// `refines="#x"` → `x`；无 refines 返回空串。
fn refine_target(el : @xml.Element) -> String {
  let raw = @util.trim(@xml.attr_or_empty(el, "refines"))
  if @util.starts_with(raw, "#") {
    @util.slice_string(raw, 1, @util.to_chars(raw).length())
  } else {
    raw
  }
}

///|
/// 建一条 DC 记录（语言/方向/id/scheme/event/role/file-as 都随元素走）。
fn dc_record_of(
  name : String,
  el : @xml.Element,
  parent_lang : String,
  parent_dir : String,
  md : Metadata,
) -> DcRecord {
  let id = @util.trim(@xml.attr_or_empty(el, "id"))
  let mut role = ""
  let mut declared = false
  let mut file_as = ""
  if name == "creator" || name == "contributor" {
    if id.length() > 0 {
      let (r, d) = refines_role(md, id)
      role = r
      declared = d
      file_as = @util.trim(refine(md, id, "file-as"))
      if file_as.length() == 0 {
        file_as = inline_file_as(el)
      }
    } else {
      file_as = inline_file_as(el)
    }
    if role.length() == 0 {
      // EPUB 2 的 `opf:role` 属性；无前缀 `role` 只在没有 opf 前缀时兜底。
      let inline = @util.ascii_lower(legacy_attr(el, "role"))
      if inline.length() > 0 {
        role = inline
        declared = true
      }
    }
  }
  DcRecord::{
    name,
    // EPUB 3.3 §5.5：DC 值内部连续空白视作一个空格。
    value: @util.collapse_ws(@xml.text_content(el)),
    lang: inherit_lang(el, parent_lang),
    dir: inherit_dir(el, parent_dir),
    id,
    scheme: @util.trim(legacy_attr(el, "scheme")),
    event: @util.ascii_lower(@util.trim(legacy_attr(el, "event"))),
    role,
    role_declared: declared,
    file_as,
  }
}

///|
/// EPUB 2 的限定属性按**命名空间 URI**识别：前缀从 `opf` 改成 `o` 后
/// `role` / `scheme` / `event` / `file-as` 不应一起丢失（B8）。
fn legacy_attr(el : @xml.Element, name : String) -> String {
  for kv in el.ns {
    if kv.1 == @xml.OPF_NS && kv.0.length() > 0 {
      match @xml.attr_ci(el, kv.0 + ":" + name) {
        Some(v) => if @util.trim(v).length() > 0 { return v }
        None => ()
      }
    }
  }
  // 没有 xmlns 声明却写了 opf: 前缀的历史语料仍按字面兼容。
  match @xml.attr_ci(el, "opf:" + name) {
    Some(v) => if @util.trim(v).length() > 0 { return v }
    None => ()
  }
  @xml.attr_or_empty(el, name)
}

///|
/// EPUB 2 的 `opf:file-as`（带前缀）优先，其次无前缀 `file-as`。
fn inline_file_as(el : @xml.Element) -> String {
  @util.trim(legacy_attr(el, "file-as"))
}

///|
/// `<link>` 的语言：HTML 的 `hreflang` 描述**目标资源**的语言，
/// 比 `xml:lang`（元素自身语言）更贴近关联记录，必须单独保留（B10）。
fn link_lang(el : @xml.Element, parent : String) -> String {
  match @xml.attr_ci(el, "hreflang") {
    Some(v) =>
      if @util.trim(v).length() > 0 {
        @util.trim(v)
      } else {
        inherit_lang(el, parent)
      }
    None => inherit_lang(el, parent)
  }
}

///|
/// `dir` 沿元素继承：`package/@dir=rtl` 对未单独标注的元数据生效（B8）。
fn inherit_dir(el : @xml.Element, parent : String) -> String {
  let v = @util.trim(@xml.attr_or_empty(el, "dir"))
  if v.length() > 0 {
    @util.ascii_lower(v)
  } else {
    parent
  }
}

///|
/// 把一条 DC 记录写进兼容用的单数/复数槽位。
fn apply_dc_record(
  md : Metadata,
  rec : DcRecord,
  warnings : Array[String],
) -> Unit {
  let name = rec.name
  let v = rec.value
  if name == "title" {
    md.titles.push(TitleInfo::{
      value: v,
      lang: rec.lang,
      id: rec.id,
      dir: rec.dir,
    })
    // 规范：文档顺序首个 dc:title 就是主标题，即使其文本为空。
    // 旧实现取首个非空，会把空标题悄悄换成第二标题。
    if md.titles.length() == 1 {
      md.title = v
    }
  } else if name == "creator" {
    let cname = @util.trim(v)
    if cname.length() > 0 {
      let r = if rec.role.length() > 0 { rec.role } else { "aut" }
      md.creators.push((cname, r))
      // EPUB 2 的 `opf:file-as` 走记录字段，同时补一条 refine，
      // 让「按 id 查修饰」的旧入口（`refine(md, id, "file-as")`）继续可用。
      if rec.id.length() > 0 &&
        rec.file_as.length() > 0 &&
        refine(md, rec.id, "file-as").length() == 0 {
        md.refines.push(RefineInfo::{
          target: rec.id,
          property: "file-as",
          value: rec.file_as,
          scheme: "",
          scheme_uri: "",
          lang: "",
        })
      }
    }
  } else if name == "contributor" {
    let cname = @util.trim(v)
    if cname.length() > 0 {
      md.contributors.push(cname)
    }
  } else if name == "language" {
    let lv = @util.trim(v)
    if lv.length() > 0 {
      md.languages.push(lv)
      if md.language.length() == 0 {
        md.language = lv
      }
    }
  } else if name == "identifier" {
    if v.length() > 0 {
      md.identifiers.push((rec.id, v))
    }
  } else if name == "publisher" {
    md.publishers.push(v)
    if md.publisher.length() == 0 {
      md.publisher = v
    }
  } else if name == "date" {
    md.dates.push(v)
    if md.date.length() == 0 {
      md.date = v
    }
  } else if name == "description" {
    md.descriptions.push(v)
    if md.description.length() == 0 {
      md.description = v
    }
  } else if name == "source" {
    md.sources.push(v)
    if md.source.length() == 0 {
      md.source = v
    }
  } else if name == "type" {
    md.types.push(v)
  } else if name == "coverage" {
    md.coverages.push(v)
  } else if name == "relation" {
    md.relations.push(v)
  } else if name == "format" {
    md.formats.push(v)
  } else if name == "rights" {
    if v.length() > 0 {
      md.rights.push(v)
    }
  } else if name == "subject" {
    if v.length() > 0 {
      md.subjects.push(v)
    }
  } else {
    warnings.push("未知的 dc 元素 '" + name + "'，已记入 records")
  }
}

///|
/// 哪些 local name 属于 Dublin Core 词汇表（须在 DC 命名空间下识别）。
fn dc_vocabulary(name : String) -> Bool {
  name == "title" ||
  name == "creator" ||
  name == "contributor" ||
  name == "language" ||
  name == "identifier" ||
  name == "publisher" ||
  name == "date" ||
  name == "description" ||
  name == "source" ||
  name == "type" ||
  name == "coverage" ||
  name == "relation" ||
  name == "format" ||
  name == "rights" ||
  name == "subject"
}

///|
/// 元素是否绑定到外来命名空间：前缀解析出了 URI 且不等于期望 URI。
/// 未声明命名空间（URI 为空）的历史语料返回 false，保持兼容。
fn foreign_ns(el : @xml.Element, want_uri : String) -> Bool {
  let uri = @xml.namespace_uri(el)
  uri.length() > 0 && uri != want_uri
}

///|
/// OPF 标准词汇入口：按 local name 找直接子元素，但绑定到外来命名空间的
/// 同名入口必须忽略——§1.1 的标准词汇按 URI 识别，不只是 dc 词汇。
/// 未声明命名空间（URI 为空）的历史语料仍按 local name 兼容。
fn find_opf_child(
  el : @xml.Element,
  tag : String,
  warnings : Array[String],
) -> @xml.Element? {
  let want = @util.ascii_lower(tag)
  for c in @xml.child_elements(el) {
    if @util.ascii_lower(@xml.local_name(c.tag)) != want {
      continue
    }
    if foreign_ns(c, @xml.OPF_NS) {
      push_warning(
        warnings,
        "忽略外来命名空间的 OPF 同名入口 '" + c.tag + "'",
      )
      continue
    }
    return Some(c)
  }
  None
}

///|
/// 同一个 OPF 结构元素出现多次时必须告警（EPUB-05）：只取第一份会让后一份
/// 里的元数据/条目/章节顺序静默消失。
fn count_opf_children(el : @xml.Element, tag : String) -> Int32 {
  let want = @util.ascii_lower(tag)
  let mut n = 0
  for c in @xml.child_elements(el) {
    if @util.ascii_lower(@xml.local_name(c.tag)) == want &&
      !foreign_ns(c, @xml.OPF_NS) {
      n = n + 1
    }
  }
  n
}

///|
/// 解析 OPF 3.0 `<bindings>`：`<mediaType media-type="..." handler="id"/>`。
fn parse_bindings(
  root : @xml.Element,
  warnings : Array[String],
) -> Array[MediaBinding] {
  let out : Array[MediaBinding] = []
  for b in @xml.child_elements(root) {
    if @util.ascii_lower(@xml.local_name(b.tag)) != "bindings" ||
      foreign_ns(b, @xml.OPF_NS) {
      continue
    }
    for mt in @xml.child_elements(b) {
      if @util.ascii_lower(@xml.local_name(mt.tag)) != "mediatype" ||
        foreign_ns(mt, @xml.OPF_NS) {
        continue
      }
      let media_type = @util.trim(@xml.attr_or_empty(mt, "media-type"))
      let handler = @util.trim(@xml.attr_or_empty(mt, "handler"))
      if media_type.length() == 0 || handler.length() == 0 {
        push_warning(
          warnings, "bindings/mediaType 缺少 media-type 或 handler",
        )
        continue
      }
      out.push(MediaBinding::{ media_type, handler_id: handler, })
    }
  }
  out
}

///|
/// `metadata` 的子元素，透明展开 OPF 1.0 遗留的 `dc-metadata` / `x-metadata` 包装。
///
/// OPF 2.0.1 §2.2 要求兼容这两种包装（旧工具链仍会产出）；
/// 旧实现只看直接子元素，被包在里面的 dc 元素全部丢失，合法书报「缺标题 /
/// 缺作者 / 缺语言 / 缺标识」（B7）。
fn metadata_children(el : @xml.Element) -> Array[@xml.Element] {
  let out : Array[@xml.Element] = []
  for c in @xml.child_elements(el) {
    let name = @util.ascii_lower(@xml.local_name(c.tag))
    if (name == "dc-metadata" || name == "x-metadata") &&
      !foreign_ns(c, @xml.OPF_NS) {
      for g in @xml.child_elements(c) {
        out.push(g)
      }
    } else {
      out.push(c)
    }
  }
  out
}

///|
fn parse_metadata(
  opf_path : String,
  el : @xml.Element,
  manifest_el : @xml.Element,
  unique_id : String,
  default_lang : String,
  default_dir : String,
  package_version : String,
  vocab_prefixes : Array[(String, String)],
  warnings : Array[String],
) -> Metadata {
  let md = empty_metadata()
  let cover_id : Array[String] = []
  // 先收集 refines：EPUB 3.3 允许 <meta refines> 出现在被修饰元素之前或之后，
  // 因此必须先把修饰关系建好，再解析 dc: 元素时回填（如 creator 的 role）。
  for c in metadata_children(el) {
    if @util.ascii_lower(@xml.local_name(c.tag)) != "meta" {
      continue
    }
    // XML Namespaces：外来命名空间里恰好叫 meta 的入口不得修饰标准元数据
    if foreign_ns(c, @xml.OPF_NS) {
      warnings.push(
        "忽略外来命名空间的 meta 同名入口 '" + c.tag + "'",
      )
      continue
    }
    let ref_raw = @util.trim(@xml.attr_or_empty(c, "refines"))
    if ref_raw.length() == 0 {
      continue
    }
    let target = if @util.starts_with(ref_raw, "#") {
      @util.slice_string(ref_raw, 1, @util.to_chars(ref_raw).length())
    } else {
      ref_raw
    }
    // 前缀大小写敏感（`M:relators` ≠ `m:relators`），必须原样保留，
    // 只在判定词表身份时做大小写无关比较（B9）。
    let scheme = @util.trim(legacy_attr(c, "scheme"))
    md.refines.push(RefineInfo::{
      target,
      property: @util.ascii_lower(@xml.attr_or_empty(c, "property")),
      // EPUB-05：与 MetaRecord.value 及 EPUB 3.3 §5.5 一致，连续空白折成一个
      // 空格；旧实现只 trim。
      value: @util.collapse_ws(@xml.text_content(c)),
      scheme,
      scheme_uri: resolve_scheme_uri(c, scheme, vocab_prefixes),
      lang: inherit_lang(c, default_lang),
    })
  }
  // `default_lang` 由 parse_opf 从 package/@xml:lang 取得（见 §5.3.7）；
  // `metadata/@xml:lang` 更近一层，dc 元素自身还可再覆盖（B8）。
  let meta_lang = inherit_lang(el, default_lang)
  let meta_dir = inherit_dir(el, default_dir)
  for c in metadata_children(el) {
    let name = @util.ascii_lower(@xml.local_name(c.tag))
    // Dublin Core 词汇只在 DC 命名空间下生效（未声明前缀的历史语料兼容）。
    // 外来命名空间的同名入口（如 <x:title xmlns:x="urn:foreign">）不得
    // 冒充标准元数据，否则「合法文档语义不丢失」会被外来内容污染。
    if dc_vocabulary(name) && foreign_ns(c, @xml.DC_NS) {
      warnings.push(
        "忽略外来命名空间的 dc 同名入口 '" + c.tag + "'",
      )
      continue
    }
    // meta 属 OPF 词汇：外来 `<x:meta property="dcterms:modified">`
    // 不得写入修改时间（refines 的第一轮循环已有同款守卫，这里覆盖
    // 无 refines 的 meta 分支）。
    if name == "meta" && foreign_ns(c, @xml.OPF_NS) {
      warnings.push(
        "忽略外来命名空间的 meta 同名入口 '" + c.tag + "'",
      )
      continue
    }
    if name == "link" {
      if foreign_ns(c, @xml.OPF_NS) {
        warnings.push(
          "忽略外来命名空间的 link 同名入口 '" + c.tag + "'",
        )
        continue
      }
      // 关联元数据（record / 无障碍 / dcterms:relation …）必须保真（B10）。
      md.links.push(LinkRecord::{
        rel: @util.trim(@xml.attr_or_empty(c, "rel")),
        href: @util.trim(@xml.attr_or_empty(c, "href")),
        media_type: @util.ascii_lower(
          @util.trim(@xml.attr_or_empty(c, "media-type")),
        ),
        properties: @util.split_xml_ws(
          @util.ascii_lower(@xml.attr_or_empty(c, "properties")),
        ),
        refines: refine_target(c),
        id: @util.trim(@xml.attr_or_empty(c, "id")),
        lang: link_lang(c, meta_lang),
      })
      continue
    }
    if dc_vocabulary(name) {
      let rec = dc_record_of(name, c, meta_lang, meta_dir, md)
      md.records.push(rec)
      apply_dc_record(md, rec, warnings)
    } else if name == "meta" {
      // 属性值原样保留：宿主做通用元数据展示时要看到作者写的大小写，
      // 内核自己的分支判断另用小写副本（B10）。
      let prop = @util.trim(@xml.attr_or_empty(c, "property"))
      // EPUB-04：词表身份按展开后的 URI 判定，而不是字面前缀——`dcterms` /
      // `rendition` 是保留前缀，无需声明；把同名外来前缀或完整 URI 写进
      // `property` 时，字面比对会认错词表。
      let prop_uri = @util.ascii_lower(
        resolve_property_uri(c, prop, vocab_prefixes),
      )
      let mname = @util.trim(@xml.attr_or_empty(c, "name"))
      let mname_l = @util.ascii_lower(mname)
      let body = @util.collapse_ws(@xml.text_content(c))
      md.metas.push(MetaRecord::{
        property: prop,
        property_uri: prop_uri,
        value: body,
        name: mname,
        content: @util.trim(@xml.attr_or_empty(c, "content")),
        scheme: @util.trim(@xml.attr_or_empty(c, "scheme")),
        lang: inherit_lang(c, meta_lang),
        dir: inherit_dir(c, meta_dir),
        id: @util.trim(@xml.attr_or_empty(c, "id")),
        refines: refine_target(c),
      })
      if prop_uri == "http://purl.org/dc/terms/modified" {
        // 只认**未带 refines** 的全书时间：`<meta refines="#ch1"
        // property="dcterms:modified">` 是该章的修改时间，先写它不该抢走
        // 全书时间（B13）。
        let refines = @util.trim(@xml.attr_or_empty(c, "refines"))
        if refines.length() == 0 && md.modified.length() == 0 {
          md.modified = body
        }
      } else if mname_l == "cover" {
        // EPUB2/OPF2 的遗留写法是 `<meta name="cover" content="ITEM-ID"/>`；
        // 内容不是封面 id，读元素文本会取到空串并让第一张图冒充封面。
        match @xml.attr_ci(c, "content") {
          Some(id) => cover_id.push(@util.trim(id))
          None => ()
        }
      } else if prop_uri == "http://www.idpf.org/vocab/rendition/#layout" &&
        md.rendition_layout.length() == 0 {
        md.rendition_layout = body
      } else if prop_uri == "http://www.idpf.org/vocab/rendition/#flow" &&
        md.rendition_flow.length() == 0 {
        md.rendition_flow = body
      }
    }
  }
  if md.title.length() == 0 {
    push_warning(warnings, "元数据缺少 dc:title")
  }
  if md.language.length() == 0 {
    push_warning(warnings, "元数据缺少 dc:language")
  }
  if md.identifiers.length() == 0 {
    push_warning(warnings, "元数据缺少 dc:identifier")
  } else if unique_id.length() > 0 {
    let mut hit = false
    for kv in md.identifiers {
      if kv.0 == unique_id {
        hit = true
      }
    }
    if !hit {
      push_warning(
        warnings,
        "package@unique-identifier '" +
        unique_id +
        "' 在 dc:identifier 中不存在",
      )
    }
  }
  // 必须有 `dcterms:modified` 是 EPUB **3** 的要求：合法 EPUB 2 缺它不该
  // 平白多一条缺失告警（B11）。
  if md.modified.length() == 0 && is_epub3_version(package_version) {
    push_warning(warnings, "EPUB3 要求 dcterms:modified，缺失")
  }
  // R8：书键必须按 package@unique-identifier 的 IDREF 解，不能直接取首个
  // `dc:identifier`——合法 OPF 常把 ISBN/UUID 放在后面，第一条只是辅助标识。
  if unique_id.length() > 0 {
    for kv in md.identifiers {
      if kv.0 == unique_id {
        md.unique_identifier = kv.1
      }
    }
  }
  if md.unique_identifier.length() == 0 && md.identifiers.length() > 0 {
    md.unique_identifier = md.identifiers[0].1
  }
  let (declared_cover, guessed_cover) = resolve_cover(
    opf_path, cover_id, manifest_el, package_version, warnings,
  )
  md.cover_path = declared_cover
  md.cover_guess = guessed_cover
  md
}

///|
/// 包版本是否 EPUB 3（`version="3.0"` / `"3.1"` …）。
fn is_epub3_version(v : String) -> Bool {
  let t = @util.trim(v)
  t.length() > 0 && @util.starts_with(t, "3")
}

///|

///|
/// 封面：返回（**已声明**的封面路径，**推测**的缩略图路径）。
///
/// 两个机制并存时按包版本排序：EPUB 3 的规范写法是
/// `properties="cover-image"`，EPUB 2 的是 `<meta name="cover">`。
/// 都没有声明时不再把「第一张图」当成封面——正文里的温度图不是封面，
/// 那个猜测单独放在 `cover_guess` 里，宿主自己决定要不要给书架用（B11）。
fn resolve_cover(
  opf_path : String,
  cover_id : Array[String],
  manifest_el : @xml.Element,
  package_version : String,
  warnings : Array[String],
) -> (String, String) {
  let epub3 = is_epub3_version(package_version)
  if epub3 {
    let from_props = cover_from_properties(opf_path, manifest_el, warnings)
    if from_props.length() > 0 {
      return (from_props, "")
    }
  }
  let from_meta = cover_from_meta(opf_path, cover_id, manifest_el, warnings)
  if from_meta.length() > 0 {
    return (from_meta, "")
  }
  if !epub3 {
    let from_props = cover_from_properties(opf_path, manifest_el, warnings)
    if from_props.length() > 0 {
      return (from_props, "")
    }
  }
  // 未声明封面：只给推测，绝不写进 cover_path。
  ("", guess_first_image(opf_path, manifest_el, warnings))
}

///|
fn cover_from_meta(
  opf_path : String,
  cover_id : Array[String],
  manifest_el : @xml.Element,
  warnings : Array[String],
) -> String {
  if cover_id.length() == 0 {
    return ""
  }
  if cover_id.length() > 1 {
    push_warning(
      warnings, "存在多条 meta name=cover，按声明顺序取第一条可用的",
    )
  }
  // EPUB-05：第一条指向不存在的 item 时继续找后一条，不能让封面整体丢失。
  let unresolved : Array[String] = []
  for id in cover_id {
    for item in @xml.child_elements(manifest_el) {
      if @xml.attr_ci(item, "id") == Some(id) {
        match @xml.attr_ci(item, "href") {
          Some(h) => {
            let r = @resource.resolve(opf_path, h)
            let path = ref_to_path(r, "封面", warnings)
            if path.length() > 0 {
              return path
            }
          }
          None => ()
        }
      }
    }
    unresolved.push(id)
  }
  for id in unresolved {
    push_warning(
      warnings,
      "meta name=cover 指向不存在的 item id：'" + id + "'",
    )
  }
  ""
}

///|
fn cover_from_properties(
  opf_path : String,
  manifest_el : @xml.Element,
  warnings : Array[String],
) -> String {
  for item in @xml.child_elements(manifest_el) {
    let props = lower_attr_to_raw(@xml.attr_ci(item, "properties"))
    if @resource.has_property(props, "cover-image") {
      match @xml.attr_ci(item, "href") {
        Some(h) => {
          let r = @resource.resolve(opf_path, h)
          return ref_to_path(r, "封面", warnings)
        }
        None => ()
      }
    }
  }
  ""
}

///|
/// 未声明封面时的**推测**（书架缩略图）：manifest 里第一个图片条目。
/// 这不等于封面，调用方不应把它当成 `cover_path` 用（B11）。
fn guess_first_image(
  opf_path : String,
  manifest_el : @xml.Element,
  warnings : Array[String],
) -> String {
  for item in @xml.child_elements(manifest_el) {
    let mt = lower_attr_to_raw(@xml.attr_ci(item, "media-type"))
    if @resource.is_image_media(mt) {
      match @xml.attr_ci(item, "href") {
        Some(h) => {
          let r = @resource.resolve(opf_path, h)
          return ref_to_path(r, "封面推测", warnings)
        }
        None => ()
      }
    }
  }
  ""
}

///| `ResourceRef` 到路径字符串：解析失败时返回空串并告警。

///| `label` 只用于拼告警文本（例如「封面」或「manifest item 'ch1'」），

///|
/// 保证告警能定位到具体引用（「畸形 EPUB 容错」要求可诊断）。
fn ref_to_path(
  r : @resource.ResourceRef,
  label : String,
  warnings : Array[String],
) -> String {
  match r {
    @resource.InArchive(p) => p
    @resource.Inline(_, _, _, _) => {
      push_warning(
        warnings,
        label + " 是 data: 内嵌资源，无归档路径",
      )
      ""
    }
    @resource.Remote(sc, h, _) => {
      push_warning(
        warnings,
        label + " 是外部引用（" + sc + " " + h + "），离线不可用",
      )
      ""
    }
    @resource.Invalid(reason) => {
      push_warning(warnings, label + " 引用无法解析：" + reason)
      ""
    }
  }
}

///|
/// 引用位置类型名（与 `ManifestItem.location` 一致）。
fn location_of(r : @resource.ResourceRef) -> String {
  match r {
    @resource.InArchive(_) => "archive"
    @resource.Remote(_, _, _) => "remote"
    @resource.Inline(_, _, _, _) => "inline"
    @resource.Invalid(_) => "invalid"
  }
}

///|
fn parse_manifest(
  opf_path : String,
  el : @xml.Element,
  warnings : Array[String],
) -> Array[ManifestItem] {
  let out : Array[ManifestItem] = []
  let seen_ids : Array[String] = []
  for c in @xml.child_elements(el) {
    if !@xml.tag_is(c, "item") {
      continue
    }
    if foreign_ns(c, @xml.OPF_NS) {
      push_warning(
        warnings,
        "忽略外来命名空间的 manifest item '" + c.tag + "'",
      )
      continue
    }
    let id = lower_attr_to_raw(@xml.attr_ci(c, "id"))
    let href = lower_attr_to_raw(@xml.attr_ci(c, "href"))
    // 报告：media-type 参数（如 `; charset=utf-8`）不能在比较时保留，
    // 但这里先存小写原值；比较侧由 `media_type_base` 统一剥参数。
    let mt = @util.ascii_lower(@xml.attr_or_empty(c, "media-type"))
    // properties 是空格分隔的小写 token 列表；旧实现没有小写化，
    // `properties="NAV"` 的 nav 项因此找不到。
    let props_raw = @util.ascii_lower(
      lower_attr_to_raw(@xml.attr_ci(c, "properties")),
    )
    let fb_raw = lower_attr_to_raw(@xml.attr_ci(c, "fallback"))
    if id.length() == 0 {
      push_warning(
        warnings,
        "manifest item 缺少 id，已跳过（href='" + href + "'）",
      )
      continue
    }
    let mut dup = false
    for s in seen_ids {
      if s == id {
        dup = true
      }
    }
    if dup {
      push_warning(
        warnings,
        "manifest 存在重复 id '" + id + "'，保留首个",
      )
      continue
    }
    seen_ids.push(id)
    if href.length() == 0 {
      push_warning(warnings, "manifest item '" + id + "' 缺少 href")
    }
    // 解析同时要带回诊断：相对引用里带查询串这类「可恢复但违规」的写法
    // 必须有记录，否则宿主只能在「读不到文件」时才知道（B12）。
    let (path_ref, notes) = @resource.resolve_reported(
      opf_path,
      href,
      @resource.default_remote_policy(),
    )
    for n in notes {
      push_warning(warnings, "manifest item '" + id + "'：" + n)
    }
    let path = ref_to_path(path_ref, "manifest item '" + id + "'", warnings)
    // P4：缺 media-type 的 item 旧实现静默带着空字符串进 manifest，
    // 章节随后在内容类型判定里消失且没有任何告警。先按扩展名兜底，
    // 兜底不出来也明确告警。
    let mut media_type = mt
    if media_type.length() == 0 {
      let guessed = @resource.media_type_of(path)
      if guessed != "application/octet-stream" {
        media_type = guessed
        push_warning(
          warnings,
          "manifest item '" +
          id +
          "' 缺少 media-type，已按扩展名回退为 '" +
          guessed +
          "'",
        )
      } else {
        push_warning(
          warnings,
          "manifest item '" +
          id +
          "' 缺少 media-type 且无法按扩展名推断（href='" +
          href +
          "'），该条目可能被阅读器跳过",
        )
      }
    }
    let resolve_error = match path_ref {
      @resource.Invalid(reason) => reason
      _ => ""
    }
    let location = location_of(path_ref)
    // 空白分隔的 token 列表：空白可以是 TAB / LF，见 `split_xml_ws`（B3）。
    let properties = @util.split_xml_ws(props_raw)
    let fallbacks = @util.split_xml_ws(fb_raw)
    out.push(ManifestItem::{
      id,
      href,
      path,
      media_type,
      properties,
      fallbacks,
      media_overlay: @util.trim(@xml.attr_or_empty(c, "media-overlay")),
      location,
      resolve_error,
    })
  }
  out
}

///|
fn spine_page_direction(el : @xml.Element) -> String {
  lower_attr_to_raw(@xml.get_attr(el, "page-progression-direction"))
}

///|
fn parse_spine(
  el : @xml.Element,
  manifest : Array[ManifestItem],
  warnings : Array[String],
) -> Array[SpineItem] {
  let out : Array[SpineItem] = []
  // P5：manifest 重复 id 已有「保留首个 + 告警」的对称处理；spine
  // 重复 idref 旧实现会把同一章排两次，既不合法也会让页码/锚点错位。
  let seen_refs : Array[String] = []
  for c in @xml.child_elements(el) {
    if !@xml.tag_is(c, "itemref") {
      continue
    }
    if foreign_ns(c, @xml.OPF_NS) {
      push_warning(
        warnings,
        "忽略外来命名空间的 spine itemref '" + c.tag + "'",
      )
      continue
    }
    let idref = lower_attr_to_raw(@xml.attr_ci(c, "idref"))
    let linear_raw = @util.ascii_lower(@xml.attr_or_empty(c, "linear"))
    let linear = linear_raw != "no"
    if idref.length() == 0 {
      push_warning(warnings, "spine itemref 缺少 idref，已跳过")
      continue
    }
    let mut dup_ref = false
    for s in seen_refs {
      if s == idref {
        dup_ref = true
      }
    }
    if dup_ref {
      push_warning(
        warnings,
        "spine 存在重复 idref '" + idref + "'，保留首个",
      )
      continue
    }
    seen_refs.push(idref)
    let mut item : ManifestItem? = None
    for m in manifest {
      if m.id == idref {
        item = Some(m)
        break
      }
    }
    match item {
      None => {
        push_warning(
          warnings,
          "spine idref '" + idref + "' 在 manifest 中不存在，降级保留",
        )
        out.push(SpineItem::{
          idref,
          linear,
          path: "",
          media_type: "",
          resolved: false,
          properties: @util.split_xml_ws(
            @util.ascii_lower(@xml.attr_or_empty(c, "properties")),
          ),
        })
      }
      Some(it) => {
        // §3.5.1 / §5.7.2：外国内容文档必须通过 fallback 链找到
        // 可渲染的 EPUB 内容文档；否则整章会静默从阅读顺序消失。
        let content = resolve_spine_content(idref, it, manifest, warnings)
        out.push(SpineItem::{
          idref,
          linear,
          path: content.path,
          media_type: content.media_type,
          // EPUB-06：路径没解析出来（远程 / 非法 href / 外来格式无可用 fallback）
          // 时不能声称 resolved，否则 chapter_paths(b) 会出现空串并在读章时报错。
          resolved: content.path.length() > 0,
          // `page-spread-left/right`、`rendition:layout-*` 等按章声明（B10）。
          properties: @util.split_xml_ws(
            @util.ascii_lower(@xml.attr_or_empty(c, "properties")),
          ),
        })
      }
    }
  }
  if out.length() == 0 {
    push_warning(warnings, "spine 为空，无法确定阅读顺序")
  }
  out
}

///|
fn find_manifest_item(
  manifest : Array[ManifestItem],
  id : String,
) -> ManifestItem? {
  for m in manifest {
    if m.id == id {
      return Some(m)
    }
  }
  None
}

///|
fn id_seen(ids : Array[String], id : String) -> Bool {
  for x in ids {
    if x == id {
      return true
    }
  }
  false
}

///|
/// 沿 manifest 的 `fallback` 链找到第一个 EPUB 内容文档。
/// 成功与失败都产生告警：合法 fallback 要让上层知道发生了替换，
/// 无可用 fallback 则不能让条目静默消失。
fn resolve_spine_content(
  idref : String,
  item : ManifestItem,
  manifest : Array[ManifestItem],
  warnings : Array[String],
) -> ManifestItem {
  if @resource.is_markup_media(item.media_type) {
    return item
  }
  let visited : Array[String] = [item.id]
  let mut cur = item
  while !@resource.is_markup_media(cur.media_type) {
    let mut next : ManifestItem? = None
    for fid in cur.fallbacks {
      if !id_seen(visited, fid) {
        visited.push(fid)
        match find_manifest_item(manifest, fid) {
          Some(m) => {
            next = Some(m)
            break
          }
          None => ()
        }
      }
    }
    match next {
      None => {
        push_warning(
          warnings,
          "spine idref '" +
          idref +
          "' 的媒体类型 '" +
          cur.media_type +
          "' 无可用 fallback，未进入章节列表",
        )
        return cur
      }
      Some(m) => cur = m
    }
  }
  push_warning(
    warnings,
    "spine idref '" +
    idref +
    "' 的媒体类型 '" +
    item.media_type +
    "' 不是内容文档，已按 fallback '" +
    cur.id +
    "' 加入阅读顺序",
  )
  cur
}

///|
pub fn parse_guide(
  opf_path : String,
  root : @xml.Element,
  warnings : Array[String],
) -> Array[GuideRef] {
  let out : Array[GuideRef] = []
  match find_opf_child(root, "guide", warnings) {
    None => ()
    Some(g) =>
      for c in @xml.child_elements(g) {
        if !@xml.tag_is(c, "reference") {
          continue
        }
        if foreign_ns(c, @xml.OPF_NS) {
          push_warning(
            warnings,
            "忽略外来命名空间的 guide reference '" + c.tag + "'",
          )
          continue
        }
        let typ = lower_attr_to_raw(@xml.attr_ci(c, "type"))
        let title = lower_attr_to_raw(@xml.attr_ci(c, "title"))
        let href = lower_attr_to_raw(@xml.attr_ci(c, "href"))
        if typ.length() == 0 {
          push_warning(warnings, "guide reference 缺少 type，已跳过")
          continue
        }
        // guide/reference/@href 与 manifest/@href 一样相对 OPF 解析，
        // 原样存字符串会让宿主定位不到归档内资源。
        let path = ref_to_path(
          @resource.resolve(opf_path, href),
          "guide reference '" + typ + "'",
          warnings,
        )
        out.push(GuideRef::{
          typ,
          title,
          path,
          // 两条 reference 指向同一文件的不同锚点是合法写法：
          // 片段必须保留，否则两个入口塌成一条（B5）。
          fragment: @resource.fragment(href),
          href,
        })
      }
  }
  out
}

// ---------------- nav.xhtml（EPUB3） ----------------

///|
/// EPUB 3.3 §C.2：OPS 语义词汇表的命名空间 URI。
const OPS_NS : String = "http://www.idpf.org/2007/ops"

///|
/// 命名空间前缀只是 URI 的绑定细节，不能写死 `epub:`。
/// 沿 DOM 向下遍历时累积当前作用域里绑定到 OPS 命名空间的前缀；
/// 默认 `epub` 始终保留，兼容省略 xmlns 声明的历史语料。
/// 无前缀的 `type` 永不接受，避免把普通 HTML `type="toc"` 误判为导航语义。
fn with_ops_prefixes(
  el : @xml.Element,
  active : Array[String],
) -> Array[String] {
  let mut out : Array[String] = []
  for p in active {
    out.push(p)
  }
  for kv in el.attrs {
    // 命名空间声明必须逐字匹配（X09）：`XMLNS:o` 不是 `xmlns:o`，不能把
    // 外来属性当成 OPS 绑定；URI 也按大小写敏感比较——命名空间 URI 不是
    // 大小写无关的（EPUB-01）。
    if @util.starts_with(kv.0, "xmlns:") {
      // 与 XML 层一致：前缀按原样保存。若把 `xmlns:X` 小写化成 `x`，
      // 外来 `X:type` 会误命中绑定到 OPS 的 `x:type`。
      let prefix = @util.slice_string(kv.0, 6, @util.to_chars(kv.0).length())
      if @util.trim(kv.1) == OPS_NS {
        if !array_has(out, prefix) {
          out.push(prefix)
        }
      } else {
        // 显式把默认容错前缀 `epub` 绑到外来 URI 时，撤销容错，
        // 不能让 `epub:type` 继续冒充 OPS 语义。
        out = without_prefix(out, prefix)
      }
    }
  }
  out
}

///|
fn without_prefix(xs : Array[String], want : String) -> Array[String] {
  let out : Array[String] = []
  for p in xs {
    if p != want {
      out.push(p)
    }
  }
  out
}

///|
fn array_has(xs : Array[String], want : String) -> Bool {
  for x in xs {
    if x == want {
      return true
    }
  }
  false
}

///|
/// 收集所有 nav 及其所在作用域的 OPS 前缀（文档序）。
fn collect_navs(
  el : @xml.Element,
  active : Array[String],
  out : Array[(@xml.Element, Array[String])],
) -> Unit {
  let next = with_ops_prefixes(el, active)
  // 导航文档是 XHTML：外来命名空间的同名 `<x:nav>` 不得混入导航列表；
  // 未声明命名空间的历史语料仍按 local name 兼容（EPUB-01）。
  if @xml.element_is_legacy(el, "nav", @xml.XHTML_NS) {
    out.push((el, next))
  }
  for c in @xml.child_elements(el) {
    collect_navs(c, next, out)
  }
}

///|
/// 取出全部 OPS `type` 属性里的 token（保序、去重）。
///
/// 一个 `<nav>` 可以同时声明多个语义（`epub:type="toc landmarks"`），
/// 旧实现只能返回「是否含某个 token」，无法回答「它到底声明了哪些」（B4）。
fn epub_type_tokens(
  el : @xml.Element,
  prefixes : Array[String],
) -> Array[String] {
  let out : Array[String] = []
  // E04：链接自身可以重新声明 `xmlns:epub`（或别名前缀）。必须按**该节点
  // 作用域**展开，而不是沿用 nav 根节点收集的前缀表，否则 landmarks 的
  // `epub:type="bodymatter"` 会在链接上丢失。
  let active = with_ops_prefixes(el, prefixes)
  for kv in el.attrs {
    let p = @xml.prefix_of(kv.0)
    if p.length() == 0 || !array_has(active, p) {
      continue
    }
    if @util.ascii_lower(@xml.local_name(kv.0)) != "type" {
      continue
    }
    // 空白分隔列表：`epub:type="toc&#x9;landmarks"` 同样合法（B3）。
    for token in @util.split_xml_ws(@util.ascii_lower(kv.1)) {
      if !array_has(out, token) {
        out.push(token)
      }
    }
  }
  out
}

///|
/// 空白分隔的语义 token 列表。
fn space_join(items : Array[String]) -> String {
  let mut acc = ""
  for s in items {
    if acc.length() > 0 {
      acc = acc + " "
    }
    acc = acc + s
  }
  acc
}

///|
/// 一份 `<nav>` 的人类可读标题：`aria-label` → 首个 `h1`–`h6`。
fn nav_label(el : @xml.Element) -> String {
  match @xml.attr_ci(el, "aria-label") {
    Some(v) => if @util.trim(v).length() > 0 { return @util.trim(v) }
    None => ()
  }
  for d in @xml.descendants(el) {
    for h in (["h1", "h2", "h3", "h4", "h5", "h6"] : Array[String]) {
      if @xml.tag_is(d, h) {
        let t = @xml.label_text(d)
        if t.length() > 0 {
          return t
        }
      }
    }
  }
  ""
}

///|
/// 解析 EPUB3 nav 文档，**按类型**返回全部导航列表（B4）。
///
/// 没有 `<nav>` 时返回空数组并告警；调用方（`open_with`）负责决定
/// 在没有 `toc` 时是退回 NCX 还是拿别的 nav 顶替（B6）。
pub fn parse_nav_sections(
  nav_doc_path : String,
  text : String,
) -> Result[(Array[NavSection], Array[String]), String] {
  let warnings : Array[String] = []
  let (parsed, strict_diagnostic) = @xml.parse_document_strict_first(text)
  match strict_diagnostic {
    Some(e) =>
      push_warning(
        warnings,
        "nav 文档未通过严格良构检查，已宽松恢复：" + e,
      )
    None => ()
  }
  match parsed {
    Err(e) => Err("nav 文档解析失败：" + e)
    Ok(root) => {
      let navs : Array[(@xml.Element, Array[String])] = []
      collect_navs(root, ["epub"], navs)
      if navs.length() == 0 {
        push_warning(warnings, "nav 文档内没有任何 nav 元素")
        return Ok(([], warnings))
      }
      // XHTML 允许 `<base href="Text/"/>`：相对引用要按**文档有效基址**
      // 解析，否则 `appendix.xhtml` 会被算到 nav 所在目录（B2）。
      let nav_base = effective_base(root, nav_doc_path)
      // E05：根元素语言沿 nav -> li -> a/span 继承，labels 才不会丢语言。
      let nav_lang = inherit_lang(root, "")
      let sections : Array[NavSection] = []
      for (n, prefixes) in navs {
        let points = match find_first_list(n) {
          None => {
            push_warning(
              warnings, "nav 内没有有序列表，已跳过该列表",
            )
            []
          }
          Some(list) =>
            parse_nav_list(
              nav_base,
              prefixes,
              list,
              nav_lang,
              // EPUB-03：nav 自身与它的 ol 上的 hidden 都要传给整棵树。
              has_hidden_attr(n) || has_hidden_attr(list),
              warnings,
            )
        }
        let label = nav_label(n)
        let tokens = epub_type_tokens(n, prefixes)
        if tokens.length() == 0 {
          // 无 OPS 语义的 nav 仍按无名列表保留：它可能正是脏语料里唯一的
          // 目录候选。这里不逐条告警（多个无名 nav 会刷屏），由调用方在
          // 真正降级使用时给一条明确结论。
          sections.push(NavSection::{
            typ: "",
            label,
            points,
            source: nav_doc_path,
          })
        } else {
          // 一个 nav 声明多个语义时，每个 token 都要能查到同一棵树。
          for token in tokens {
            sections.push(NavSection::{
              typ: token,
              label,
              points,
              source: nav_doc_path,
            })
          }
        }
      }
      Ok((sections, warnings))
    }
  }
}

///|
/// 兼容入口：只要 `toc` 那一棵树。
///
/// 没有 `epub:type=toc` 时退回第一个列表并告警——这是**降级**行为，
/// 只在调用方没有更好的来源（例如 NCX）时才该使用（B6）。
pub fn parse_nav(
  nav_doc_path : String,
  text : String,
) -> Result[(Array[NavPoint], Array[String]), String] {
  match parse_nav_sections(nav_doc_path, text) {
    Err(e) => Err(e)
    Ok((sections, warnings)) => {
      let toc = nav_section_of(sections, "toc")
      if toc.length() > 0 {
        return Ok((toc, warnings))
      }
      for s in sections {
        if s.points.length() > 0 {
          push_warning(
            warnings, "nav 文档没有 epub:type=toc，使用第一个 nav 元素",
          )
          return Ok((s.points, warnings))
        }
      }
      Ok(([], warnings))
    }
  }
}

///|
/// 文档的有效基址。HTML 只认第一个 `<base href>`，且要区分两种形态：
/// - 以 `/` 结尾是**目录基址**：相对链接接在它后面，纯锚点仍指文档自身；
/// - 否则是**文件基址**：相对链接相对其所在目录，纯锚点指向该文件（B2）。
priv struct EffectiveBase {
  /// 纯 `#fragment` 引用指向的文档。
  doc : String
  /// 相对链接的解析目录。
  dir : String
}

///|
fn effective_base(root : @xml.Element, doc_path : String) -> EffectiveBase {
  // HTML 只认 <head> 里的第一个 <base href>：正文里的同名元素不是基址声明
  // （EPUB-02）。
  let mut base_href : String? = None
  for head in @xml.child_elements(root) {
    if @xml.tag_is(head, "head") {
      for d in @xml.child_elements(head) {
        if @xml.tag_is(d, "base") && base_href == None {
          base_href = @xml.attr_ci(d, "href")
        }
      }
    }
  }
  match base_href {
    Some(h) =>
      if @util.trim(h).length() > 0 {
        match @resource.resolve_path(doc_path, h) {
          Ok(p) =>
            if base_href_is_dir(h) {
              // P2：注释说「纯锚点仍指当前 nav 文档」，旧实现却在 p 非空
              // 时把 doc 设成了目录路径，纯锚点因此解析成目录 -> 死链。
              // 目录型 base 只改变相对链接的解析目录，不改变锚点所属文档。
              EffectiveBase::{ doc: doc_path, dir: p, }
            } else {
              EffectiveBase::{ doc: p, dir: @util.path_dirname(p), }
            }
          Err(_) =>
            EffectiveBase::{ doc: doc_path, dir: @util.path_dirname(doc_path), }
        }
      } else {
        EffectiveBase::{ doc: doc_path, dir: @util.path_dirname(doc_path), }
      }
    None => EffectiveBase::{ doc: doc_path, dir: @util.path_dirname(doc_path), }
  }
}

///|
/// 目录型 base：末尾斜杠，或 `.`/`..` 这类以目录段结尾的引用。
fn base_href_is_dir(href : String) -> Bool {
  let h = @util.trim(href)
  @util.ends_with(h, "/") ||
  h == "." ||
  h == ".." ||
  @util.ends_with(h, "/.") ||
  @util.ends_with(h, "/..")
}

///|
fn find_first_list(nav : @xml.Element) -> @xml.Element? {
  let mut found : @xml.Element? = None
  for c in @xml.child_elements(nav) {
    if @xml.tag_is(c, "ol") || @xml.tag_is(c, "ul") {
      found = Some(c)
      break
    }
  }
  found
}

///|
/// HTML `hidden` 是布尔属性：出现即为真（`hidden` / `hidden=""` /
/// `hidden="hidden"`）。EPUB-03：它沿 `<nav>` → `<ol>` → 父 `<li>` 继承，
/// 隐藏分支里的条目不能因为自己没写 `hidden` 就重新露面。
fn has_hidden_attr(el : @xml.Element) -> Bool {
  @xml.get_attr(el, "hidden") != None
}

///|
fn parse_nav_list(
  base : EffectiveBase,
  prefixes : Array[String],
  list : @xml.Element,
  parent_lang : String,
  parent_hidden : Bool,
  warnings : Array[String],
) -> Array[NavPoint] {
  let out : Array[NavPoint] = []
  for li in @xml.child_elements(list) {
    if !@xml.tag_is(li, "li") {
      continue
    }
    // EPUB-03：上层（nav / ol / 父 li）的 hidden 逐级继承。
    let is_hidden = parent_hidden || has_hidden_attr(li)
    // E05：`xml:lang` 经 li -> a/span -> 子列表逐级继承。
    let lang = inherit_lang(li, parent_lang)
    // 内容模型：li 的首个子元素是 (span|a)[exactly 1]，之后可选一个 ol。
    // span 是分组标题（无 href），不能像旧实现那样丢掉它的文字。
    let mut point : NavPoint? = None
    for child in @xml.child_elements(li) {
      if point != None {
        break
      }
      if @xml.tag_is(child, "a") {
        let href = lower_attr_to_raw(@xml.attr_ci(child, "href"))
        // 内容模型允许 `<a><img alt="Illustrations"/></a>`：标签必须从嵌入
        // 内容的替代文本取，旧实现只读字符数据，得到空标签（B2）。
        let label = @xml.label_text(child)
        let trimmed_href = @util.trim(href)
        let path = if @util.starts_with(trimmed_href, "#") ||
          trimmed_href.length() == 0 {
          // 纯锚点与空 href 都指向有效基址文档自身；文件型 base 下
          // 它可能是 ch.xhtml，而不是 nav.xhtml 自身（B2/EPUB-02）。
          base.doc
        } else {
          let r = @resource.resolve_dir(base.dir, href)
          ref_to_path(r, "nav 项 '" + label + "'", warnings)
        }
        // landmarks 的用途写在链接自身的 epub:type 上；导航区的 epub:type
        // 表示列表类型，两者不能混为一谈（B4）。
        let purpose = space_join(epub_type_tokens(child, prefixes))
        // E05：`xml:lang` 逐级继承，较近的声明（含显式空串重置）覆盖上层。
        let item_lang = inherit_lang(child, lang)
        point = Some(NavPoint::{
          label,
          path,
          fragment: @resource.fragment(href),
          children: [],
          purpose,
          labels: [LocalizedLabel::{ text: label, lang: item_lang, }],
          is_group: false,
          hidden: is_hidden,
          href,
        })
      } else if @xml.tag_is(child, "span") {
        // span 分组标题：文字保留为 label，path 为空，is_group 标记供 UI 区分。
        let text = @xml.label_text(child)
        // E05：`xml:lang` 逐级继承，较近的声明（含显式空串重置）覆盖上层。
        let item_lang = inherit_lang(child, lang)
        point = Some(NavPoint::{
          label: text,
          path: "",
          fragment: "",
          children: [],
          purpose: "",
          labels: [LocalizedLabel::{ text, lang: item_lang, }],
          is_group: true,
          hidden: is_hidden,
          href: "",
        })
      }
    }
    let sub = find_first_list(li)
    match (point, sub) {
      (Some(p), Some(list2)) => {
        let kids = parse_nav_list(
          base,
          prefixes,
          list2,
          lang,
          is_hidden || has_hidden_attr(list2),
          warnings,
        )
        out.push(NavPoint::{
          label: p.label,
          path: p.path,
          fragment: p.fragment,
          children: kids,
          purpose: p.purpose,
          labels: p.labels,
          is_group: p.is_group,
          hidden: p.hidden,
          href: p.href,
        })
      }
      (Some(p), None) => out.push(p)
      (None, Some(list2)) =>
        // 没有首元素（脏数据）但有子列表：把子项提升到当前层级。
        for
          k in parse_nav_list(
            base,
            prefixes,
            list2,
            lang,
            is_hidden || has_hidden_attr(list2),
            warnings,
          ) {
          out.push(k)
        }
      (None, None) =>
        push_warning(
          warnings, "nav 列表项既无链接也无子列表，已跳过",
        )
    }
  }
  out
}

// ---------------- NCX（EPUB2） ----------------

///|
/// 解析 NCX，**按类型**返回全部列表（B4）。
///
/// NCX 除了必需的 `navMap` 还有可选的 `pageList`（纸书页码）与
/// `navList`（例如「插图」）；旧实现只读 `navMap`，后两者整棵丢掉。
pub fn parse_ncx_sections(
  ncx_path : String,
  text : String,
) -> Result[(Array[NavSection], Array[String]), String] {
  let warnings : Array[String] = []
  let (parsed, strict_diagnostic) = @xml.parse_document_strict_first(text)
  match strict_diagnostic {
    Some(e) =>
      push_warning(
        warnings,
        "NCX 未通过严格良构检查，已宽松恢复：" + e,
      )
    None => ()
  }
  match parsed {
    Err(e) => Err("NCX 解析失败：" + e)
    Ok(root) => {
      if !@xml.tag_is(root, "ncx") || foreign_ns(root, @xml.NCX_NS) {
        return Err(
          "NCX 根元素应为 ncx（NCX 命名空间），实际是 '" +
          root.tag +
          "'",
        )
      }
      let sections : Array[NavSection] = []
      let doc_lang = match lang_attr(root) {
        Some(v) => v
        None => ""
      }
      // navMap 是必需项；pageList / navList 可选且可重复。
      for name in (["navMap", "pageList", "navList"] : Array[String]) {
        for d in @xml.descendants(root) {
          if !@xml.tag_is(d, name) || foreign_ns(d, @xml.NCX_NS) {
            continue
          }
          let label = ncx_list_label(d)
          let points = parse_ncx_list(ncx_path, d, name, doc_lang, warnings)
          sections.push(NavSection::{
            typ: name,
            label,
            points,
            source: ncx_path,
          })
        }
      }
      if nav_section_of(sections, "navMap").length() == 0 {
        push_warning(warnings, "NCX 缺少 navMap")
      }
      Ok((sections, warnings))
    }
  }
}

///|
/// 兼容入口：只要 `navMap` 那一棵树。
pub fn parse_ncx(
  ncx_path : String,
  text : String,
) -> Result[(Array[NavPoint], Array[String]), String] {
  match parse_ncx_sections(ncx_path, text) {
    Err(e) => Err(e)
    Ok((sections, warnings)) =>
      Ok((nav_section_of(sections, "navMap"), warnings))
  }
}

///|
/// `navMap` / `pageList` / `navList` 自己的 `navLabel`（后两者通常有）。
fn ncx_list_label(el : @xml.Element) -> String {
  for c in @xml.child_elements(el) {
    if @xml.tag_is(c, "navLabel") {
      let t = ncx_label_text(c)
      if t.length() > 0 {
        return t
      }
    }
  }
  ""
}

///|
/// `navLabel` 的文本：优先 `<text>` 的字符数据，否则从嵌入内容取替代文本（B2）。
fn ncx_label_text(label_el : @xml.Element) -> String {
  match @xml.find_child(label_el, "text") {
    None => @xml.label_text(label_el)
    Some(t) =>
      match @util.trim(@xml.text_content(t)) {
        "" => @xml.label_text(label_el)
        v => v
      }
  }
}

///|
/// 一个 NCX 列表的子项：`navMap`/`navList` 用 `navPoint`/`navTarget`，
/// `pageList` 用 `pageTarget`。三者结构一致（`navLabel` + `content` + 可选嵌套）。
fn parse_ncx_list(
  base : String,
  map : @xml.Element,
  kind : String,
  doc_lang : String,
  warnings : Array[String],
) -> Array[NavPoint] {
  let out : Array[NavPoint] = []
  let child_tag = if kind == "pageList" { "pageTarget" } else { "navPoint" }
  let alt_tag = if kind == "pageList" { "pageTarget" } else { "navTarget" }
  for np in @xml.child_elements(map) {
    if !@xml.tag_is(np, child_tag) && !@xml.tag_is(np, alt_tag) {
      continue
    }
    // 同一条目可有多个 navLabel（英/法等）。全部保留，语言按
    // navLabel -> navPoint -> 文档 的 xml:lang 继承链取值（B4）。
    let labels : Array[LocalizedLabel] = []
    for l in @xml.child_elements(np) {
      if @xml.tag_is(l, "navLabel") {
        let text = ncx_label_text(l)
        if text.length() > 0 {
          let lang = inherit_lang(l, inherit_lang(np, doc_lang))
          labels.push(LocalizedLabel::{ text, lang, })
        }
      }
    }
    let label = if labels.length() > 0 { labels[0].text } else { "" }
    let src = match @xml.find_child(np, "content") {
      None => {
        push_warning(
          warnings,
          "NCX " + child_tag + " 缺少 content，已跳过",
        )
        ""
      }
      Some(c) => lower_attr_to_raw(@xml.attr_ci(c, "src"))
    }
    if src.length() == 0 {
      // EPUB-06：父 navPoint 缺 content 时不能连带丢掉它合法的子 navPoint。
      // 父节点自身不入树（没有目标可跳），但子树照常收集。
      let orphan_kids = parse_ncx_list(base, np, kind, doc_lang, warnings)
      for kid in orphan_kids {
        out.push(kid)
      }
      continue
    }
    let r = @resource.resolve(base, src)
    let path = ref_to_path(r, "NCX " + child_tag + " '" + label + "'", warnings)
    let kids = parse_ncx_list(base, np, kind, doc_lang, warnings)
    out.push(NavPoint::{
      label,
      path,
      fragment: @resource.fragment(src),
      children: kids,
      purpose: "",
      labels,
      is_group: false,
      hidden: false,
      href: src,
    })
  }
  out
}

// ---------------- 加密声明 ----------------

///|
/// OCF 3.3 §3.8：加密声明元素必须绑定到 `http://www.w3.org/2001/04/xmlenc#`。
fn is_xmlenc_element(el : @xml.Element) -> Bool {
  @xml.namespace_uri(el) == "http://www.w3.org/2001/04/xmlenc#"
}

///|
/// 从一份 `META-INF/encryption.xml` 里取出每一条 `EncryptedData`（A9）。
///
/// `CipherReference/@URI` 按 OCF 是**容器根相对**的路径；但现实中不少工具
/// 写成相对 OPF 目录。两种都算一遍，优先取容器根相对且确实存在的那条，
/// 都不存在时仍给出容器根相对路径（便于诊断，不编造）。
fn parse_encrypted_resources(
  a : @container.Archive,
  root : @xml.Element,
  opf_path : String,
) -> Array[EncryptedResource] {
  let out : Array[EncryptedResource] = []
  for d in @xml.descendants(root) {
    if @util.ascii_lower(@xml.local_name(d.tag)) != "encrypteddata" ||
      !is_xmlenc_element(d) {
      continue
    }
    let mut algorithm = ""
    let mut uri = ""
    for c in @xml.descendants(d) {
      let name = @util.ascii_lower(@xml.local_name(c.tag))
      if !is_xmlenc_element(c) {
        continue
      }
      if name == "encryptionmethod" && algorithm.length() == 0 {
        algorithm = @util.trim(lower_attr_to_raw(@xml.attr_ci(c, "Algorithm")))
      } else if name == "cipherreference" && uri.length() == 0 {
        uri = @util.trim(lower_attr_to_raw(@xml.attr_ci(c, "URI")))
      }
    }
    let path = if uri.length() == 0 {
      ""
    } else {
      resolve_cipher_path(a, opf_path, uri)
    }
    let kind = if is_font_obfuscation_algorithm(algorithm) {
      "obfuscation"
    } else {
      "encryption"
    }
    out.push(EncryptedResource::{ uri, path, algorithm, kind, })
  }
  out
}

///|
fn archive_path_of(base : String, href : String) -> String {
  match
    @resource.resolve_reported(base, href, @resource.default_remote_policy()) {
    (@resource.InArchive(p), _) => p
    (_, _) => ""
  }
}

///|
fn resolve_cipher_path(
  a : @container.Archive,
  opf_path : String,
  uri : String,
) -> String {
  // 规范写法：相对容器根（base 传空，按根目录解析）。
  let from_root = archive_path_of("", uri)
  // E10：字体是二进制条目，必须用覆盖 raw/二进制的存在性判断。
  if from_root.length() > 0 && @container.has_bytes(a, from_root) {
    return from_root
  }
  let from_opf = archive_path_of(opf_path, uri)
  if from_opf.length() > 0 && @container.has_bytes(a, from_opf) {
    return from_opf
  }
  if from_root.length() > 0 {
    from_root
  } else {
    from_opf
  }
}

///|
/// ：仅检测并给出清晰提示，**不解密**（非目标 DRM）。
///
/// 判定分两类（A9）：字体混淆（IDPF / Adobe）与内容加密。只有后者才让
/// `encrypted` 为真——前者正文照样可读，把它报成「整本加密」会误导用户
/// 放弃一本完全能读的书。
pub fn detect_encryption(
  a : @container.Archive,
  opf_path : String,
) -> EncryptionInfo {
  let entries : Array[EncryptedResource] = []
  // 兜底：文件里找不到 `EncryptedData`（旧式写法/自造元素）时，
  // 仍按「声明了加密」处理，沿用旧行为。
  let loose_schemes : Array[String] = []
  if @container.has(a, "META-INF/encryption.xml") {
    match @container.read(a, "META-INF/encryption.xml") {
      Err(e) =>
        return EncryptionInfo::{
          encrypted: true,
          schemes: "",
          message: "存在 META-INF/encryption.xml 但无法解析：" + e,
          entries: [],
        }
      Ok(text) =>
        // EPUB-07：加密清单是安全边界，不能用 lenient 直接猜；strict 失败
        // 时保守地按「声明了加密」处理，并保留诊断。
        match @xml.parse_document_with(text, @xml.strict_options()) {
          Err(diag) =>
            return EncryptionInfo::{
              encrypted: true,
              schemes: "",
              message: "META-INF/encryption.xml 未通过严格良构检查，按加密文档处理：" +
              diag,
              entries: [],
            }
          Ok(root) => {
            let parsed = parse_encrypted_resources(a, root, opf_path)
            for e in parsed {
              entries.push(e)
            }
            if parsed.length() == 0 {
              for d in @xml.descendants(root) {
                if !is_xmlenc_element(d) {
                  continue
                }
                let name = @util.ascii_lower(@xml.local_name(d.tag))
                if name == "encryptionmethod" || name == "encryptedmodule" {
                  let algo = lower_attr_to_raw(@xml.attr_ci(d, "Algorithm"))
                  if algo.length() > 0 {
                    loose_schemes.push(algo)
                  }
                }
              }
            }
          }
        }
    }
  }
  // OPF 里的 `properties="encrypted-data"` 也是加密标记
  let opf_marks : Array[String] = []
  if @container.has(a, opf_path) {
    match @container.read(a, opf_path) {
      Err(_) => ()
      Ok(text) =>
        match @xml.parse_document_lenient(text) {
          Err(_) => ()
          Ok(root) =>
            for d in @xml.descendants(root) {
              // EPUB-07：只有 OPF 命名空间下的 item 才能声明加密属性。
              if !@xml.tag_is(d, "item") || foreign_ns(d, @xml.OPF_NS) {
                continue
              }
              let props = lower_attr_to_raw(@xml.attr_ci(d, "properties"))
              if @resource.has_property(props, "encrypted-data") {
                opf_marks.push("epub-encrypted-data")
              }
            }
        }
    }
  }
  // 汇总：内容加密（含兜底 scheme、OPF 标记）与字体混淆分开算。
  let content_schemes : Array[String] = []
  let font_schemes : Array[String] = []
  for e in entries {
    let label = if e.algorithm.length() > 0 {
      e.algorithm
    } else {
      "未声明算法"
    }
    if e.kind == "obfuscation" {
      font_schemes.push(label)
    } else {
      content_schemes.push(label)
    }
  }
  for s in loose_schemes {
    content_schemes.push(s)
  }
  for s in opf_marks {
    content_schemes.push(s)
  }
  let content_encrypted = content_schemes.length() > 0
  if !content_encrypted && font_schemes.length() == 0 {
    return no_encryption()
  }
  let all_schemes : Array[String] = []
  for s in content_schemes {
    all_schemes.push(s)
  }
  for s in font_schemes {
    all_schemes.push(s)
  }
  let mut message = ""
  if content_encrypted {
    message = "文档声明加密（" +
      join_list(content_schemes) +
      "），本项目不实现解密"
  }
  if font_schemes.length() > 0 {
    if message.length() > 0 {
      message = message + "；"
    }
    message = message +
      "另有 " +
      font_schemes.length().to_string() +
      " 个字体使用标准混淆（" +
      join_list(font_schemes) +
      "），正文仍可阅读，但内核不实现反混淆，字形可能错乱"
  }
  EncryptionInfo::{
    encrypted: content_encrypted,
    schemes: join_list(all_schemes),
    message,
    entries,
  }
}

///|
/// 逗号连接（保持顺序、去掉重复空串）。
fn join_list(items : Array[String]) -> String {
  let mut acc = ""
  for s in items {
    if acc.length() > 0 {
      acc = acc + ", "
    }
    acc = acc + s
  }
  acc
}
