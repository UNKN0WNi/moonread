/// EPUB 数据模型。
///
/// 依赖方向遵守 ：本包只 import L1（util）与同层的 container/resource/xml，
/// **不 import crater、不 import L4**。目录树在这里是「原始 NavPoint」，
/// 带层级的 UI 语义由 `src/toc` 负责转换。

///|
/// 一个 `dc:title` 及其语言标注。
///
/// EPUB 3.3「The dc:title element」：元素可重复，`xml:lang` 可选；
/// 文档顺序中的第一个是主标题。全部标题都要保留，不能被折叠成单个字符串。
#derive(Debug, Eq)
pub(all) struct TitleInfo {
  value : String
  /// `xml:lang`，缺省为空串（继承 `package/@xml:lang`）。
  lang : String
  /// `dc:title/@id`，供 `<meta refines="#id">` 关联。
  id : String
  /// `dir`（`ltr` / `rtl` / `auto`），未声明为空串（B8）。
  dir : String
}

///|
/// 一条 `<meta refines="#id" property="..." scheme="..." xml:lang="...">`。
///
/// EPUB 3.3「The refines attribute」：修饰关系是合法的语义载体，
/// 例如 `role`、`alternate-script`、`file-as`、`identifier-type`。
#derive(Debug, Eq)
pub(all) struct RefineInfo {
  /// 被修饰元素的 id（去掉前导 `#`）。
  target : String
  property : String
  value : String
  /// 原始 `scheme` 属性（例如 `marc:relators`）。
  scheme : String
  /// `scheme` 前缀解析出的 URI（`xmlns:marc="http://id.loc.gov/vocabulary/"`）。
  ///
  /// 词表身份靠 URI 判定，前缀只是绑定细节；只比字面 `marc:relators`
  /// 会把合法的别名前缀当成自定义词表，插画师又被写成作者（B9）。
  scheme_uri : String
  lang : String
}

///|
/// 一条 Dublin Core 元素的有序记录。
///
/// 单数字段（`title` / `language` / `description` …）只是兼容旧 API 的
/// 「首值」；真正需要保真的是**每一条** dc 元素连同它自己的
/// 语言、方向、id、scheme、event 与角色声明（B8）。
/// 旧实现把它们拆成十几个互不相关的字符串数组，一旦要回答
/// 「第二个作者的角色是什么、他的 dir 是什么」就无从查起。
#derive(Debug, Eq)
pub(all) struct DcRecord {
  /// 小写 local name：`title` / `creator` / `language` / `identifier` …
  name : String
  /// 折叠过内部空白的值（EPUB 3.3 §5.5）。
  value : String
  /// 生效语言（继承 `package/@xml:lang` → `metadata/@xml:lang` → 元素自身）；
  /// `xml:lang=""` 显式重置为空串。
  lang : String
  /// `dir`（`ltr` / `rtl` / `auto`），未声明为空串。
  dir : String
  /// 元素自身的 `id`（供 `refines` 指向）。
  id : String
  /// `opf:scheme`（EPUB 2 的 identifier scheme）。
  scheme : String
  /// `opf:event`（date 的 `publication` / `creation` / `modification`）。
  event : String
  /// 角色（creator/contributor）：解析后的 MARC relator 代码；无声明为空串。
  role : String
  /// 角色是否由出版物声明（false 表示调用方看到的是内核默认值 `aut`）。
  role_declared : Bool
  /// `file-as`（EPUB 2 `opf:file-as` 或 EPUB 3 `refines`）。
  file_as : String
}

///|
/// 一条通用 `<meta>`（EPUB 3 的 `property` 形式与 EPUB 2 的 `name`/`content` 形式）。
///
/// 书系（`belongs-to-collection` + `group-position`）、无障碍摘要与特性、
/// 以及任何未做专门处理的扩展属性都靠它保真；旧实现只认
/// `dcterms:modified` / `cover` / `rendition:*`，其余全部丢弃，
/// 但 `group-position` 又被单独读出来，于是出现「排序值在、条目不在」（B10）。
#derive(Debug, Eq)
pub(all) struct MetaRecord {
  property : String
  /// `property` 前缀按 `package@prefix` / 命名空间展开后的完整 URL；
  /// 空串表示没有前缀绑定。词表身份必须按 URI 判定，前缀只是拼写（E02）。
  property_uri : String
  value : String
  /// EPUB 2 的 `name`；EPUB 3 为空串。
  name : String
  /// EPUB 2 的 `content`；EPUB 3 为空串。
  content : String
  scheme : String
  lang : String
  dir : String
  id : String
  /// 被修饰元素的 id（`refines="#x"` 去掉 `#`）；无修饰为空串。
  refines : String
}

///|
/// 一条 `<link rel="..." href="...">`（EPUB 3 的关联元数据）。
///
/// 记录类数据（`record`）、无障碍元数据、`dcterms:relation` 等都以 link 形式
/// 出现在 metadata 里；旧实现完全不读，这些关联整块消失（B10）。
#derive(Debug, Eq)
pub(all) struct LinkRecord {
  rel : String
  href : String
  media_type : String
  properties : Array[String]
  /// 被修饰元素的 id；无修饰为空串。
  refines : String
  id : String
  lang : String
}

///| Dublin Core 元数据。多值字段保留数组，因为 EPUB3 允许重复 `dc:` 元素。

///| 字段可变是为了让解析器按元素顺序增量填充（`parse_metadata`），

///|
/// 而不是攒齐十几个局部变量再一次性构造。
#derive(Debug, Eq)
pub(all) struct Metadata {
  mut title : String
  /// 全部 `dc:title`（保序），首个即 `title`。合法多语言/分部标题不再丢失。
  mut titles : Array[TitleInfo]
  /// 全部 `meta refines` 修饰（保序），供宿主取 alternate-script / file-as 等。
  mut refines : Array[RefineInfo]
  /// `(姓名, marcrel 角色)`；角色缺省为 `aut`。
  mut creators : Array[(String, String)]
  mut contributors : Array[String]
  mut language : String
  /// 全部 `dc:language`（保序）；`language` 只是首值（B8）。
  mut languages : Array[String]
  /// 全部 DC 元素的有序记录（连同语言、方向、id、scheme、角色）（B8）。
  mut records : Array[DcRecord]
  /// 全部 `<meta>`（EPUB 3 property 形式与 EPUB 2 name/content 形式）（B10）。
  mut metas : Array[MetaRecord]
  /// 全部 `<link>` 关联元数据（B10）。
  mut links : Array[LinkRecord]
  /// `(id, 值)`，来自 `dc:identifier`。
  mut identifiers : Array[(String, String)]
  /// `package@unique-identifier` 指向的那条标识的**值**（书签与进度共用）。
  /// 声明缺失或指向不存在的 id 时退回首条标识；都没有则为空串（R8）。
  mut unique_identifier : String
  /// 以下 Dublin Core 元素在 EPUB 3.3 中均为 Repeatable，
  /// 数组保序保留全部值；单数槽位只作为兼容旧 API 的「首值」。
  mut publishers : Array[String]
  mut dates : Array[String]
  mut descriptions : Array[String]
  mut sources : Array[String]
  mut types : Array[String]
  mut coverages : Array[String]
  mut relations : Array[String]
  mut formats : Array[String]
  mut publisher : String
  mut date : String
  mut description : String
  mut rights : Array[String]
  mut subjects : Array[String]
  mut source : String
  /// `meta[property=dcterms:modified]`，EPUB3 校验必填，缺失只告警。
  mut modified : String
  /// **已声明**的封面图在归档内的规范路径；没有声明时为空串。
  mut cover_path : String
  /// 未声明封面时对「书架缩略图」的推测（manifest 首张图）。不是封面（B11）。
  mut cover_guess : String
  mut page_progression_direction : String
  /// 创作者偏好（§8.2/§8.3）：阅读系统可忽略，但语义应可查询。
  mut rendition_layout : String
  mut rendition_flow : String
}

///|
pub fn empty_metadata() -> Metadata {
  Metadata::{
    title: "",
    titles: [],
    refines: [],
    creators: [],
    contributors: [],
    language: "",
    languages: [],
    records: [],
    metas: [],
    links: [],
    identifiers: [],
    unique_identifier: "",
    publishers: [],
    dates: [],
    descriptions: [],
    sources: [],
    types: [],
    coverages: [],
    relations: [],
    formats: [],
    publisher: "",
    date: "",
    description: "",
    rights: [],
    subjects: [],
    source: "",
    modified: "",
    cover_path: "",
    cover_guess: "",
    page_progression_direction: "",
    rendition_layout: "",
    rendition_flow: "",
  }
}

///|
/// 某个 `<meta property="…">` 的全部值（保序）；没有返回空数组。

///|
/// EPUB 词表前缀的等价写法：`sc:` 与 `schema:` 都指向 schema.org，
/// 快捷查询（accessibility_summary 等）必须两者都能命中（B10）。
fn canonical_property(property : String) -> String {
  let lower = @util.ascii_lower(@util.trim(property))
  if @util.starts_with(lower, "sc:") {
    "schema:" + @util.slice_string(lower, 3, @util.to_chars(lower).length())
  } else {
    lower
  }
}

///|
pub fn meta_values(m : Metadata, property : String) -> Array[String] {
  let want = canonical_property(property)
  let want_is_schema = @util.starts_with(want, "schema:")
  let local_part = if want_is_schema {
    @util.slice_string(want, 7, @util.to_chars(want).length())
  } else {
    ""
  }
  let want_uri = "http://schema.org/" + local_part
  let want_uri_https = "https://schema.org/" + local_part
  let out : Array[String] = []
  for r in m.metas {
    if r.refines.length() != 0 {
      continue
    }
    if want_is_schema && r.property_uri.length() > 0 {
      // E02：有展开 URL 时只按词表身份判定。把 `sc` 绑到外来 URI 的
      // 属性不能再靠字面拼写冒充 schema.org 摘要。
      let u = @util.ascii_lower(r.property_uri)
      if u != want_uri && u != want_uri_https {
        continue
      }
      out.push(r.value)
      continue
    }
    if canonical_property(r.property) == want {
      out.push(r.value)
    }
  }
  out
}

///|
/// 某个 `<meta property="…">` 的首值；没有返回空串。
pub fn meta_value(m : Metadata, property : String) -> String {
  let vs = meta_values(m, property)
  if vs.length() > 0 {
    vs[0]
  } else {
    ""
  }
}

///|
/// 书系：`(书系名, 该书在书系中的序号)`。
///
/// `belongs-to-collection` 是普通 `<meta>`（与另列为非目标的 `collection`
/// 元素不同），序号来自指向它的 `group-position`（B10）。
/// 没有书系时返回 `("", "")`。
pub fn collection_of(m : Metadata) -> (String, String) {
  for r in m.metas {
    if @util.ascii_lower(r.property) != "belongs-to-collection" {
      continue
    }
    let mut pos = ""
    if r.id.length() > 0 {
      for q in m.metas {
        if @util.ascii_lower(q.property) == "group-position" &&
          q.refines == r.id {
          pos = q.value
        }
      }
    }
    return (r.value, pos)
  }
  ("", "")
}

///|
/// 无障碍摘要（`schema:accessibilitySummary`）；没有返回空串。
pub fn accessibility_summary(m : Metadata) -> String {
  meta_value(m, "schema:accessibilitysummary")
}

///|
/// 无障碍特性列表（`schema:accessibilityFeature`，可重复）；没有返回空数组。
pub fn accessibility_features(m : Metadata) -> Array[String] {
  meta_values(m, "schema:accessibilityfeature")
}

///|
/// 某个 DC 名字的全部记录（保序）。
pub fn dc_records(m : Metadata, name : String) -> Array[DcRecord] {
  let want = @util.ascii_lower(name)
  let out : Array[DcRecord] = []
  for r in m.records {
    if r.name == want {
      out.push(r)
    }
  }
  out
}

///|
/// `<link rel="…">` 的 href 列表。
pub fn link_hrefs(m : Metadata, rel : String) -> Array[String] {
  let want = @util.ascii_lower(rel)
  let out : Array[String] = []
  for l in m.links {
    for r in @util.split_xml_ws(@util.ascii_lower(l.rel)) {
      if r == want {
        out.push(l.href)
        break
      }
    }
  }
  out
}

///|
pub fn primary_creator(m : Metadata) -> String {
  if m.creators.length() > 0 {
    m.creators[0].0
  } else {
    ""
  }
}

///|
/// 主标题：EPUB 3.3 规定文档顺序中的首个 `dc:title` 即主标题。
pub fn main_title(m : Metadata) -> String {
  if m.titles.length() > 0 {
    m.titles[0].value
  } else {
    m.title
  }
}

///|
/// 取某个 `<meta refines="#target" property="prop">` 的值；无匹配返回空串。
/// `target` 传 `dc:title` / `dc:creator` 的 `@id`（不含 `#`）。
pub fn refine(m : Metadata, target : String, property : String) -> String {
  // EPUB-05：入参 property 也要小写化，否则 `refine(md, id, "File-As")` 查不到。
  let want = @util.ascii_lower(property)
  for r in m.refines {
    if r.target == target && @util.ascii_lower(r.property) == want {
      return r.value
    }
  }
  ""
}

///|
/// 取某元素全部 refinements（同一 target + property 可重复，保序）。
pub fn refine_all(
  m : Metadata,
  target : String,
  property : String,
) -> Array[RefineInfo] {
  let out : Array[RefineInfo] = []
  for r in m.refines {
    if r.target == target && @util.ascii_lower(r.property) == property {
      out.push(r)
    }
  }
  out
}

///|
/// `manifest/item`。`path` 是已规范化的归档内路径（「章节内所有资源可定位」）。
#derive(Debug, Eq)
pub(all) struct ManifestItem {
  id : String
  href : String
  path : String
  media_type : String
  properties : Array[String]
  fallbacks : Array[String]
  /// 媒体叠加关联（`media-overlay="ID"`，EPUB 3 有声书）；无为空串（B10）。
  media_overlay : String
  /// 引用位置类型：`archive` / `remote` / `inline` / `invalid`。
  ///
  /// `path` 只对 `archive` 有意义；远程与内嵌条目的 `path` 是空串。
  /// 旧实现把三者混为一谈，`font_paths()` 里于是出现空字符串（B12）。
  location : String
  /// `href` 解析失败时的原因；为空表示解析成功。
  resolve_error : String
}

///|
pub fn has_prop(item : ManifestItem, want : String) -> Bool {
  for p in item.properties {
    if p == want {
      return true
    }
  }
  false
}

///| `spine/itemref` 解析结果。`resolved` 为 false 表示 `idref` 指向不存在的

///|
/// `item id`（真实语料常见，接口要求降级可用），此时 `path` 为空串。
#derive(Debug, Eq)
pub(all) struct SpineItem {
  idref : String
  linear : Bool
  path : String
  media_type : String
  resolved : Bool
  /// `itemref/@properties`（空白分隔 token 列表）：`page-spread-left` /
  /// `page-spread-right` / `rendition:layout-pre-paginated` 等（B10）。
  properties : Array[String]
}

///|
/// 带语言的标签文本。同一目录条目可以给出多种语言（NCX 多个 `navLabel`）。
#derive(Debug, Eq)
pub(all) struct LocalizedLabel {
  text : String
  /// 空串表示继承文档/包语言后仍未指定。
  lang : String
}

///|
/// 目录节点（nav.xhtml 的 `epub:type=toc` 子树，或 NCX 的 `navMap`）。
///
/// 递归结构；`children` 保序即目录顺序。
#derive(Debug, Eq)
pub(all) struct NavPoint {
  label : String
  path : String
  fragment : String
  children : Array[NavPoint]
  /// `<a epub:type>` / landmarks 链接自身的语义 token，空白分隔。
  /// 导航区自身的 `epub:type` 由 `NavSection.typ` 表达，两者不能互相替代（B4）。
  purpose : String
  /// 该条目的全部语言标签（保序）。第一项与 `label` 相同。
  labels : Array[LocalizedLabel]
  /// EPUB 3.3 nav 内容模型允许 `li` 首元素是 `span`（分组标题，无 href）。
  /// true 表示这是分组标签而非可跳转链接，`path` 通常为空。
  is_group : Bool
  /// HTML `hidden` 布尔属性：规范允许隐藏仅供机器处理的目录分支。
  hidden : Bool
  /// 原始 `href` / `src` 文本（含片段、含百分号编码）。
  ///
  /// 宿主可能要把链接原样交给系统浏览器或自己的 URL 解析器，
  /// 只有 `path` + `fragment` 会丢掉「作者究竟写了什么」（B5）。
  href : String
}

///|
pub fn nav_point(label : String, path : String, fragment : String) -> NavPoint {
  NavPoint::{
    label,
    path,
    fragment,
    children: [],
    purpose: "",
    labels: [LocalizedLabel::{ text: label, lang: "", }],
    is_group: false,
    hidden: false,
    href: "",
  }
}

///|
/// 分组标题节点（EPUB3 nav 的 `span`）。
pub fn nav_group(label : String) -> NavPoint {
  NavPoint::{
    label,
    path: "",
    fragment: "",
    children: [],
    purpose: "",
    labels: [LocalizedLabel::{ text: label, lang: "", }],
    is_group: true,
    hidden: false,
    href: "",
  }
}

///|
/// 一份导航列表（**按类型**保留，而不是只留 toc）。
///
/// EPUB 3.3 §5.4 允许一个 nav 文档里有多个 `<nav>`：`toc` 是必需，
/// `page-list` 是 SHOULD，`landmarks` 是 MAY；EPUB 2 的 NCX 同样有
/// `navMap` 之外可选的 `pageList` 与 `navList`。
/// 本项目声明「导航数据保真」，所以分类型的树必须可查询（B4），
/// 旧实现只把 `toc` 之后的内容全部丢掉。
#derive(Debug, Eq)
pub(all) struct NavSection {
  /// 类型 token：`toc` / `page-list` / `landmarks` / 其他 `epub:type` token；
  /// NCX 用元素名 `navMap` / `pageList` / `navList`。
  typ : String
  /// `<nav>` 的 `aria-label`、`<h1>`/`<h2>` 标题或 NCX 的 `navLabel`。
  /// 缺失为空串。
  label : String
  points : Array[NavPoint]
  /// 该列表所在文档的归档内路径。
  source : String
}

///|
/// 按类型取一份导航列表；没有返回空数组。
pub fn nav_section_of(
  sections : Array[NavSection],
  typ : String,
) -> Array[NavPoint] {
  for s in sections {
    if s.typ == typ {
      return s.points
    }
  }
  []
}

///|
/// 目录节点总数（含自身），供语料回归断言使用。
pub fn count_nav_points(points : Array[NavPoint]) -> Int32 {
  let mut n = 0
  for p in points {
    n = n + 1 + count_nav_points(p.children)
  }
  n
}

///|
/// `guide/reference`（EPUB2 遗留，EPUB3 用 `properties` 取代，但仍需读）。
///
/// 两个 reference 指向同一文件的不同锚点是**合法且常见**的写法
/// （例如 `text` 与 `bibliography` 都在 `back.xhtml`）。只留 `path`
/// 会让两条入口塌成一条，也无法跳到具体小节（B5）。
#derive(Debug, Eq)
pub(all) struct GuideRef {
  typ : String
  title : String
  path : String
  /// 锚点（不含 `#`）；无片段为空串。
  fragment : String
  /// 原始 `href`。
  href : String
}

///|
/// `META-INF/encryption.xml` 里的一条 `EncryptedData`（A9）。
///
/// 以前整份文件只看「有没有 EncryptionMethod」，于是**只混淆了一个字体**的
/// 开放 EPUB 也会报「整本文档加密、内核不解密」。字体混淆（EPUB 3.3 §3.7 的
/// IDPF / Adobe 两种算法）不是内容加密：正文照样能读，只是字形可能错乱，
/// 宿主需要拿到具体路径自行反混淆或换字体。
#derive(Debug, Eq)
pub(all) struct EncryptedResource {
  /// `CipherReference/@URI` 原文。
  uri : String
  /// 归档内路径（相对 OPF 解析）；无法解析时为空串。
  path : String
  /// `EncryptionMethod/@Algorithm` 原文。
  algorithm : String
  /// `obfuscation`（字体混淆，正文可读）/ `encryption`（内容加密）。
  kind : String
}

///|
/// 是否标准字体混淆算法（IDPF embedding / Adobe RC）。比较时忽略大小写。
pub fn is_font_obfuscation_algorithm(algo : String) -> Bool {
  let a = @util.ascii_lower(@util.trim(algo))
  a == "http://www.idpf.org/2008/embedding" ||
  a == "http://ns.adobe.com/pdf/enc#rc"
}

///|
/// 加密声明（「仅检测并给出清晰提示，不解密」）。
#derive(Debug, Eq)
pub(all) struct EncryptionInfo {
  /// 有**内容**被加密（正文、图片等）。字体混淆不算——那种书正文仍可读。
  encrypted : Bool
  /// 逗号分隔的 scheme URI，例如 `http://www.adobe.com/xml/schemas/epub-drm`。
  schemes : String
  /// 人可读结论，直接展示给用户。
  message : String
  /// 逐条 `EncryptedData` 的去向（A9）。仅字体混淆时 `encrypted` 为 false，
  /// 但这里仍有记录。
  entries : Array[EncryptedResource]
}

///|
pub fn no_encryption() -> EncryptionInfo {
  EncryptionInfo::{
    encrypted: false,
    schemes: "",
    message: "未声明加密",
    entries: [],
  }
}

///|
/// OPF 3.0 `<bindings>`：给没有原生阅读器支持的媒体类型指定 handler。
#derive(Debug, Eq)
pub(all) struct MediaBinding {
  media_type : String
  handler_id : String
}

///|
/// 按媒体类型查 `<bindings>` 的 handler id（精确匹配，媒体类型先剥参数）。
pub fn binding_handler_for(b : EpubBook, media_type : String) -> String {
  let want = @resource.media_type_base(media_type)
  for binding in b.bindings {
    if @resource.media_type_base(binding.media_type) == want {
      return binding.handler_id
    }
  }
  ""
}

///|
/// 一本书的完整解析结果。
#derive(Debug, Eq)
pub(all) struct EpubBook {
  /// container.xml 里 rootfile 的 full-path，已规范化。
  opf_path : String
  container_version : String
  package_version : String
  unique_id : String
  metadata : Metadata
  manifest : Array[ManifestItem]
  spine : Array[SpineItem]
  guide : Array[GuideRef]
  /// OPF 3.0 `<bindings>`（EPUB-05）。
  bindings : Array[MediaBinding]
  nav_toc : Array[NavPoint]
  ncx_toc : Array[NavPoint]
  /// 分类型的 nav 列表（toc / page-list / landmarks / 其他）（B4）。
  nav_sections : Array[NavSection]
  /// 分类型的 NCX 列表（navMap / pageList / navList）（B4）。
  ncx_sections : Array[NavSection]
  /// 真正解析出 `nav_toc` 的 nav 文档路径；没有 nav 或解析失败为空串。
  nav_source_path : String
  /// 真正解析出 `ncx_toc` 的 NCX 路径（**按 `spine@toc` 选中的那一份**）。
  /// `ncx_path()` 以它为准——旧实现无条件报 manifest 里第一份 NCX（B6）。
  ncx_source_path : String
  /// 采纳来源：`nav` / `ncx` / `none`。
  toc_source : String
  encryption : EncryptionInfo
  /// 降级与脏数据告警；顺序即产生顺序。
  warnings : Array[String]
  archive : @container.Archive
}

///| 章节列表：spine 中 `linear=true` 且媒体类型是 markup 的条目路径。

///|
/// 这正是数据流里「章节 XHTML」的来源。
pub fn chapter_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for s in b.spine {
    if s.resolved && s.linear && @resource.is_markup_media(s.media_type) {
      out.push(s.path)
    }
  }
  out
}

///|
/// 全部章节（含 non-linear），供「按 spine 顺序遍历」的实现使用。
pub fn all_spine_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for s in b.spine {
    if s.resolved {
      out.push(s.path)
    }
  }
  out
}

///|
pub fn css_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for m in b.manifest {
    if m.resolve_error.length() == 0 && @resource.is_css_media(m.media_type) {
      out.push(m.path)
    }
  }
  out
}

///|
pub fn image_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for m in b.manifest {
    if m.resolve_error.length() == 0 && @resource.is_image_media(m.media_type) {
      out.push(m.path)
    }
  }
  out
}

///|
pub fn font_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for m in b.manifest {
    // 只有归档内条目才有可读路径：远程/内嵌条目的 `path` 是空串，
    // 旧实现把它们也塞进结果，宿主要么拿到空字符串要么去读根目录（B12）。
    if m.resolve_error.length() == 0 &&
      m.path.length() > 0 &&
      @resource.is_font_media(m.media_type) {
      out.push(m.path)
    }
  }
  out
}

///|
/// 被标准字体混淆处理过的资源路径（IDPF / Adobe）（A9）。
///
/// 这些字体需要先按算法反混淆再用；内核不实现反混淆，宿主拿到列表后可以
/// 自行处理或退回内置字体。正文不受影响。
pub fn obfuscated_fonts(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for e in b.encryption.entries {
    if e.kind == "obfuscation" {
      let p = if e.path.length() > 0 { e.path } else { e.uri }
      if p.length() > 0 {
        out.push(p)
      }
    }
  }
  out
}

///|
/// 真正被加密（不是字体混淆）的资源路径。空数组表示正文可读。
pub fn encrypted_paths(b : EpubBook) -> Array[String] {
  let out : Array[String] = []
  for e in b.encryption.entries {
    if e.kind == "encryption" {
      let p = if e.path.length() > 0 { e.path } else { e.uri }
      if p.length() > 0 {
        out.push(p)
      }
    }
  }
  out
}

///|
/// 指定资源是否被字体混淆（宿主据此决定要不要反混淆）。
pub fn is_font_obfuscated(b : EpubBook, path : String) -> Bool {
  for e in b.encryption.entries {
    if e.kind == "obfuscation" && (e.path == path || e.uri == path) {
      return true
    }
  }
  false
}

///|
/// 全部**远程**条目（`href` 是外部引用）。宿主可据此决定是否联网（B12）。
pub fn remote_items(b : EpubBook) -> Array[ManifestItem] {
  let out : Array[ManifestItem] = []
  for m in b.manifest {
    if m.location == "remote" {
      out.push(m)
    }
  }
  out
}

///|
pub fn find_item_by_id(b : EpubBook, id : String) -> ManifestItem? {
  let mut found : ManifestItem? = None
  for m in b.manifest {
    if m.id == id {
      found = Some(m)
      break
    }
  }
  found
}

///|
pub fn find_item_by_path(b : EpubBook, path : String) -> ManifestItem? {
  let mut found : ManifestItem? = None
  for m in b.manifest {
    if m.path == path {
      found = Some(m)
      break
    }
  }
  found
}

///|
/// nav 文档路径（EPUB3 `properties="nav"`）。
///
/// 优先返回**真正解析过**的那份；尚未解析时退回 manifest 里第一个。
pub fn nav_path(b : EpubBook) -> String {
  if b.nav_source_path.length() > 0 {
    return b.nav_source_path
  }
  let mut out = ""
  for m in b.manifest {
    if has_prop(m, "nav") {
      out = m.path
      break
    }
  }
  out
}

///|
/// NCX 文档路径：**实际用来构建 `ncx_toc` 的那一份**（按 `spine@toc` 选）。
///
/// 旧实现无条件返回 manifest 里第一份 NCX，多份 NCX 时会与已读目录不一致（B6）。
pub fn ncx_path(b : EpubBook) -> String {
  if b.ncx_source_path.length() > 0 {
    return b.ncx_source_path
  }
  let mut out = ""
  for m in b.manifest {
    if @resource.media_type_base(m.media_type) == "application/x-dtbncx+xml" {
      out = m.path
      break
    }
  }
  out
}

///|
/// 纸书页码表（`epub:type="page-list"`，或 NCX 的 `pageList`）；没有返回空数组。
pub fn page_list(b : EpubBook) -> Array[NavPoint] {
  let from_nav = nav_section_of(b.nav_sections, "page-list")
  if from_nav.length() > 0 {
    return from_nav
  }
  nav_section_of(b.ncx_sections, "pageList")
}

///|
/// 地标（`epub:type="landmarks"`）；没有返回空数组。
pub fn landmarks(b : EpubBook) -> Array[NavPoint] {
  nav_section_of(b.nav_sections, "landmarks")
}

///|
/// NCX 的 `navList`（例如「插图」）；没有返回空数组。
pub fn ncx_nav_lists(b : EpubBook) -> Array[NavPoint] {
  // NCX 允许多个 navList：旧实现只取第一份，其余插图/索引列表被丢弃。
  let out : Array[NavPoint] = []
  for s in b.ncx_sections {
    if s.typ == "navList" {
      for p in s.points {
        out.push(p)
      }
    }
  }
  out
}

///|
/// 展示用摘要，供 `moon run` 与嵌入示例直接打印。
pub fn describe(b : EpubBook) -> String {
  let lines : Array[String] = []
  lines.push("标题 = " + or_placeholder(b.metadata.title))
  lines.push("作者 = " + or_placeholder(primary_creator(b.metadata)))
  lines.push("语言 = " + or_placeholder(b.metadata.language))
  lines.push(
    "OPF = " +
    b.opf_path +
    "（package version " +
    or_placeholder(b.package_version) +
    "）",
  )
  lines.push("manifest 条目 = " + b.manifest.length().to_string())
  lines.push("spine 条目 = " + b.spine.length().to_string())
  lines.push("章节数 = " + chapter_paths(b).length().to_string())
  lines.push("nav 目录项 = " + count_nav_points(b.nav_toc).to_string())
  lines.push("ncx 目录项 = " + count_nav_points(b.ncx_toc).to_string())
  lines.push("加密 = " + b.encryption.message)
  lines.push("告警 = " + b.warnings.length().to_string())
  @util.join_nl(lines)
}

///|
fn or_placeholder(s : String) -> String {
  if s.length() == 0 {
    "<未提供>"
  } else {
    s
  }
}
