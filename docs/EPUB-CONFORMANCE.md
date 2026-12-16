# EPUB 标准符合性声明

本文回答一个具体问题：**moonread 对 EPUB 标准的支持终点在哪里，以及合法输入会得到什么解析结果。**

文中每条都给出规范条款、实现位置与可运行的断言。所有「预期结果」都由 `moon test` 与 `tools/corpus_check.py --require-probe` 自动核对，不是人工承诺。

## 1. 支持终点（conformance target）

| 项目 | 声明 |
|---|---|
| 目标规范 | **EPUB 3.3**（W3C Recommendation）与 **EPUB 2.0.1 / OPF 2.0 + NCX** |
| 符合范围 | **阅读内核**：容器结构解包、包文档元数据、导航数据、阅读顺序、章节资源定位 |
| 处理模型 | 合法文档按规范语义解析；可降级缺陷返回 `Ok(book) + warnings`；致命缺陷返回 `Err`；任何输入不 panic |
| 非目标 | DRM 解密、完整 CSS 布局与脚本执行、字体栅格化、OPF `collection` 多文档、RAR/7z 容器 |

「支持」的判定口径是：**规范规定的语义在内核结果中可查询、不丢失**，而不是必须渲染像素。绘制交给渲染后端（`RenderBackend`），内核不声称实现视觉层。

### 1.1 为什么内部叫「XML 子集」

解析器 `src/xml/xml.mbt` 处理的是 **EPUB 实际使用的 XML 1.0 + XML Namespaces 1.0 子集**，不是自创格式。EPUB 3.3「XML conformance」条款原文：

> Any publication resource that is an XML-based media type … MUST be a conformant XML 1.0 Document as defined in Conformance of Documents **[XML Namespaces]** … MAY only specify a document type declaration that references an external identifier appropriate for its media type — or that omits external identifiers … **MUST NOT contain external entity declarations in the internal DTD subset.**

这里有三个必须同时满足的事实，构成本项目**符合标准的 XML/容器处理终点**：

1. **命名空间是元素身份的一部分**：EPUB 3.3 规范性引用 XML Namespaces 1.0，元素身份 = `{命名空间 URI}local name`，不是裸 local name。标准词汇（`dc:title`、`opf:item`/`itemref`、OPF 容器元素与 `meta`、`epub:type`）必须按前缀绑定的 URI 识别，外来命名空间的同名入口不得冒充。XML 前缀区分大小写：`xmlns:X` 绑定的是 `X`，绑定键与元素/属性前缀都按原样比较，不得小写化绕过守卫。
2. **EPUB 的禁令只针对外部实体声明**：条款「MUST NOT」的宾语是 *external entity declarations in the internal DTD subset*，不覆盖内部一般实体，也不覆盖内部参数实体的**声明**。参数实体**引用**能否出现则由 XML 1.0 §2.8 的产生式与良构约束决定，见下表与 §2.10。
3. **外部标识符可出现但不加载**：DOCTYPE 可引用允许的外部标识符或不带标识符，内核不解析外部 DTD。

据此，实体与命名空间的终点精确划分为：

| 实体/语法类别 | 是否支持 | 依据 |
|---|---|---|
| 五个预定义实体（`lt/gt/amp/quot/apos`）+ 数字引用（十进制/十六进制） | ✅ 全部展开 | XML 1.0 预定义 |
| **DOCTYPE 内部子集声明的内部实体** `<!ENTITY name "value">` | ✅ 文本中替换值按标记重新解析（可产生元素），属性值按字符串展开；值可再含实体引用（递归，深度上限 8） | 规范未禁止，属合法 EPUB 输入；XML 1.0 §4.4.5 |
| **内部参数实体的声明** `<!ENTITY % name "value">` | ✅ 接受并记入参数实体表。**前提：值中不含 `%name;`**——参数实体的值同样是标记声明内部，含引用即落入下一行 | 实体声明是标记声明，`intSubset` 允许；XML 1.0 §2.9 |
| **声明之间的参数实体引用** `%d;` | ✅ 良构，按 XML 1.0 §4.4.8「Included as PE」**包含**：替换文本前后各补一个空格后继续扫描，其中的 `<!ENTITY …>` 进入实体表，正文里的 `&title;` 因此能展开（与 Expat / EPUBCheck 一致）。引用**当前未声明**的参数实体时 strict 报错，lenient 保留字面并按 §5.1 不再登记其后的声明 | `intSubset ::= (markupdecl \| DeclSep)*`，`DeclSep ::= PEReference \| S`；WFC「PEs in Internal Subset」允许其出现在标记声明可以出现的位置 |
| **标记声明内部的参数实体引用**，包括 `<!ENTITY t "…%d;">` 的实体值、`<!ELEMENT a %m;>`、`<!ATTLIST>`、`<!NOTATION>` | ❌ 非良构输入。strict 返回 `Err`（点名 WFC）；lenient 按脏输入恢复：实体值内展开，其他声明跳过 | XML 1.0 §2.8 WFC「PEs in Internal Subset」：*parameter-entity references MUST NOT occur within markup declarations*；实体声明属于 markupdecl |
| **内部子集里的条件段** `<![INCLUDE[…]]>` | ❌ 两种模式都返回 `Err` | `intSubset` 产生式不含 `conditionalSect`；条件段只属于外部子集 / 外部参数实体 |
| `DOCTYPE` 外部标识符（`PUBLIC`/`SYSTEM` 的 DTD 引用） | ✅ 允许出现在前言；不加载外部 DTD | 规范条款明确 MAY |
| **外部实体声明**（一般或参数）`<!ENTITY x SYSTEM "…">` / `PUBLIC "…" "…"`、`<!ENTITY % x SYSTEM "…">` | ❌ 拒绝并给清晰错误 | 规范 MUST NOT（XXE 防线） |
| **其余 XML 1.0 良构检查（strict）** | `]]>` 字符数据、注释内 `--`、重复或位于根元素之后的 `DOCTYPE`、重复属性、`&#x0;`、**Name 首字符（数字 / `-` / `.` 不能开头）**、**`<` 与 `</` 之后不得有空白**、**属性之间必须有空白**、**XML Char 产生式外的控制字符**、**越界数字引用**（累积时即拦截，不在 Int32 里回绕）、**内部 DTD 子集标记声明文法**（`ELEMENT` 内容模型、`ATTLIST` 属性类型与默认值、`NOTATION` 标识符、`PUBLIC` 的 `PubidChar`）均返回 `Err`；`U+FEFF` 签名按编码标记跳过；输入先按 §2.11 做行尾归一（CRLF / CR → LF） | XML 1.0 §2.4、§2.5、§2.8 prolog、§2.3 Name、§3.1 STag/ETag、§2.2 Char、§4.1、§2.11、§4.3.3、§3.2–§3.4 |
| **命名空间良构性（strict）** | ✅ 未绑定前缀、重绑 `xml` 前缀、`xmlns:p=""` 取消绑定、同一 `{URI}local` 展开名重复属性均返回 `Err`；lenient 保留给真实脏语料（按 local name 兼容匹配） | XML Namespaces 1.0 §3、§6.3 |
| **命名空间识别** | ✅ 按 `{URI}local name`：前缀从作用域 `xmlns` 绑定解析（前缀大小写原样保留）；DC 词汇、OPF 容器/`item`/`itemref`/`meta`/`guide` 与 `epub:type` 都按 URI 守卫；URI 为空的历史语料按 local name 兼容；URI 非空且不匹配标准词汇时判为外来入口并忽略且告警 | XML Namespaces 1.0 + EPUB 3.3 §1.6 / §3.9 |

`lenient` 模式覆盖真实书的常见脏写法（未闭合的 HTML 空元素、大小写不一致的结束标签、**未声明实体按字面保留**、标记声明内部的参数实体引用、`]]>` 字符数据、注释内 `--`）——但**不放宽**外部实体禁令与「内部子集不允许条件段」，这两条在两种模式下都返回 `Err`。

本划分回应「合法文档语义不丢失」：合法输入（内部一般实体、参数实体的声明与声明之间的引用）按规范语义解析，一个不少；非良构输入不再被称作合法，而是明确分为「strict 报错」与「lenient 恢复」两种结果。两类边界的输入输出对照见 §2.10。

### 1.2 非验证处理边界

moonread 的 XML 解析器是 XML 1.0 §5.1 意义上的**非验证处理器**。它的义务与豁免决定了上表的处理终点：

| 事项 | 规范对非验证处理器的要求 | moonread 的行为 |
|---|---|---|
| 文档实体（含整个内部 DTD 子集）的良构性 | 必须检查，违反良构约束须报告 | strict 逐项检查并返回 `Err`；lenient 仅对 §1.1 列出的脏写法恢复 |
| 内部子集里的**内部一般实体**声明 | 正文中引用时必须能展开（WFC「Entity Declared」） | 收集并在文本 / 属性值中展开 |
| **参数实体**（声明与其中的标记声明） | **不要求读取**（§2.9：*non-validating processors are not required to read them*）；§5.1 只规定「没包含就不能处理其后的声明」 | 读入声明；声明之间的 `%d;` 按 §4.4.8 包含进来继续扫描（超集行为，与 Expat 一致）；引用未声明参数实体时才按 §5.1 停用其后的声明 |
| 外部子集、外部参数实体 | 不要求读取 | 从不加载；DOCTYPE 的外部标识符只被识别，不被解析 |
| 外部子集里声明的实体（如 XHTML DTD 的 `&nbsp;` 一类命名实体） | 不读取外部子集时无法展开，不构成良构错误 | strict 返回 `Err`（不冒充展开）；lenient 按字面保留，`&nbsp;` 兜底为 U+00A0 |
| 属性默认值、元素内容模型、记法校验 | 仅验证处理器有义务**验证**（内容是否匹配模型、ID 唯一等 VC） | 读入 `<!ATTLIST>` 的属性类型与默认值并**应用**（补默认属性、按 §3.3.3 归一化）；`<!ELEMENT>` / `<!NOTATION>` 先按 XML 1.0 产生式核验文法（良构性），再跳过语义应用 |
| 未读取的参数实体引用**之后**的声明 | §5.1：不包含某个参数实体引用的处理器，MUST NOT 处理该引用之后的声明（参数实体的替换文本里可能有更早、因而优先绑定的声明） | 其后的实体声明不进入实体表；外部实体声明仍拒绝 |
| 标记声明的内部文法（内容模型、默认值类型等） | **良构性检查的一部分**（XML 1.0 §2.8 `markupdecl` 产生式，不是可选的验证约束） | ✅ strict 逐声明核验：`elementdecl` 的 `EMPTY`/`ANY`/`Mixed`/`children`（含分隔符一致、出现次数、`)*` 结尾），`AttlistDecl` 的 `AttType`（`NOTATION` 名称列表与 `Nmtoken` 枚举）、`DefaultDecl`（`#FIXED` 后必须有空白）与 `AttValue`，`NotationDecl` 的 `SYSTEM`/`PUBLIC` 标识符及 `PubidChar` 字符集；不合文法返回 `Err`。lenient 对不合文法的 `ELEMENT`/`NOTATION` 跳过、对 `ATTLIST` 整条放弃（不留下半条默认属性）。仍不做验证约束检查（元素实际内容是否匹配模型、记法是否已声明等） |
| 未声明前缀的命名空间（如没写 `xmlns:dc` 的 `<dc:title>`） | XML Namespaces 1.0 的前缀约束 | 两种模式都按 local name 兼容——这是为 EPUB 2 历史语料保留的**有意偏离**，URI 记为空串；声明了 URI 的前缀一律按 URI 判定 |

由此，「合法文档语义不丢失」的承诺范围是：**非验证处理器按规范应当处理的部分**（文档实体、内部子集、内部一般实体），其语义在内核结果中不丢失；规范不要求非验证处理器处理的部分，内核明确声明不处理，而不是用近似实现冒充。

### 产品级决策（非规范符合性问题）

以下两项是项目主动选择的行为，不是规范缺陷，也不是待修 bug；在此登记以免被后续审查误判为回归。

| 决策 | 当前行为 | 理由与约束 |
|---|---|---|
| **h1–h6 全部强制断页** | `src/render/render.mbt` 的 `is_heading` 覆盖 h1–h6；`src/paginate/paginate.mbt` 的 `heading_block` 令标题块不可拆、从新页开始并与下一块同页。回归：`src/render/render_test.mbt`「h1 到 h6 均强制断页」 | EPUB 阅读的章内小节习惯以标题起新页；这在重排阅读器里是排版策略，不影响文字语义。代价是页数可能增多，且这是 PAG-01 后引入的产品行为变化。语料级“锚点落对页”由 `tools/corpus_check.py` 的 `anchor_page_at` 守护（kepub 第 0 章 4 个锚点），避免断页策略把锚点推到错误页。 |
| **XML 名称大小写敏感 + legacy 兼容边界** | `tag_is` / `attr_ci` / `element_is` / `plain_attr` 按 XML 规范做大小写敏感、命名空间精确匹配（`src/xml/xml.mbt`）；历史脏语料通过显式 `tag_is_forgiving` / `attr_ci_forgiving` / `element_is_legacy` 回退 | 大小写敏感是 XML 1.0 / Namespaces 1.0 的正确行为；legacy 入口只为已确认需要兼容的历史语料保留，且生产调用点由 `tools/check_legacy_entries.py` 做成白名单（当前仅 `src/epub/parse.mbt` 的 nav 识别 1 处）。新增调用必须显式更新白名单，从而在 code review 时强制说明「这条路径为何允许脏写法」。 |
| **相对引用越出归档根时截断到根，但必须留诊断** | `src/resource/resource.mbt` 的 `escapes_root` 在 `path_normalize` 折叠 `..` **之前**判定；`resolve_reported` 写「相对引用上跳越过归档根」诊断，`resolve` 仍返回截断后的归档内路径 | 真实语料存在 `../../x.xhtml` 这类脏引用，直接判 Invalid 会让整章不可读；静默截断又会把错误基址藏起来。两者折中：行为兼容、诊断不丢。`ESCAPE` 守卫此前放在规范化之后，永远为假（恒假守卫），现已前移。 |

## 2. 规范条款 → 实现 → 断言

以下条款均引自 EPUB 3.3 规范正文（W3C Recommendation）。

### 2.1 容器（OCF）

| 规范要求 | 实现 | 合法输入 → 预期解析结果 |
|---|---|---|
| `mimetype` 必须为首个条目且内容为 `application/epub+zip` | `src/zipio/fzip_adapter.mbt` | 首位正确 → 无告警；顺序错误 → 告警但继续读取（读取侧容忍） |
| `container.xml` 的 `rootfiles/rootfile@full-path` 指向 OPF | `parse_container` | 路径 `OEBPS/content.opf` → `book.opf_path == "OEBPS/content.opf"` |
| `container.xml` 缺失 | `open_with` 扫描 `*.opf` 降级 | 仍能定位 OPF 并解析全部章节，记一条告警 |

断言：`src/epub/epub_test.mbt` 的 `mimetype 不在首位`、`缺 container.xml：扫描 *.opf 降级`。

### 2.2 包文档元数据（title / language / identifier）

规范原文（§The dc:title element）：

> The first dc:title element in document order is the main title of the EPUB publication (i.e., the primary one reading systems present to users).
> Attributes: dir [optional] id [optional] xml:lang [optional] Content Model: Text

| 合法输入 | 预期解析结果 | 断言 |
|---|---|---|
| 单个 `<dc:title>T</dc:title>` | `metadata.title == "T"` | `EPUB3 基本书` |
| 两个 `dc:title`，首个 `xml:lang="en"`、次个 `xml:lang="ja"` | 主标题仍取**首个**（符合规范）；`metadata.titles` 两条全保留，各自 `lang` 与 `id` 可取 | `EPUB3 多 dc:title` |
| 标题含 `&lt;` / `&gt;` / 数字实体 | 解码后文本 `带实体 <标记> 的书` | `标题内实体会被解码` |

实现：`src/epub/parse.mbt::parse_metadata` 收集全部 `dc:title` 到 `Metadata.titles`（`TitleInfo{value, lang, id}`），`metadata.title` 保持为首个以兼容既有 API。

### 2.3 refines 修饰关系（角色 / 别名 / file-as）

规范原文（§The refines attribute）：

> Establishes an association between the current expression and the element or resource identified by its value.

> `<meta refines="#creator02" property="role" scheme="marc:relators">ill</meta>`

> `<meta refines="#creator" property="alternate-script" xml:lang="ja">村上 春樹</meta>`

| 合法输入 | 预期解析结果 | 断言 |
|---|---|---|
| `<dc:creator id="c1">A</dc:creator>` + `<meta refines="#c1" property="role">ill</meta>` | 该作者角色为 `ill`，不再误标为默认 `aut` | `EPUB3 meta refines：角色/别名/file-as 不再丢失` |
| `<meta refines="#c1" property="alternate-script" xml:lang="ja">著者サンプル</meta>` | `refine(...,"alternate-script")` 取到值，`refine_all()[0].lang == "ja"` | 同上 |
| `<meta refines="#c1" property="file-as">...</meta>` | `refine(...,"file-as")` 可取 | 同上 |
| `meta refines` 出现在被修饰元素之前 | 仍能关联（解析前先建修饰表） | 同上（fixture 中 refines 位于 creator 之后，逻辑对两种顺序均成立） |

实现：`Metadata.refines : Array[RefineInfo]` 与访问器 `refine` / `refine_all`（`src/epub/model.mbt`）；`parse_metadata` 先扫 `meta refines` 再解析 `dc:` 元素。

### 2.4 导航数据（EPUB3 nav / EPUB2 NCX）

规范原文（§Navigation document requirements）：

> A valid EPUB navigation document MUST include exactly one toc nav element.

> Content Model: `li` In this order: ([^span^] or [^a^]) [exactly 1] [^ol^] [0 or 1]

> EPUB creators can hide navigation elements that are only for machine processing ... with the hidden attribute.

| 合法输入 | 预期解析结果 | 断言 |
|---|---|---|
| `<nav epub:type="toc"><ol><li><a href="ch1.xhtml">第一章</a></li></ol></nav>` | `nav_toc[0].label == "第一章"`，`path == "OEBPS/ch1.xhtml"` | `EPUB3 nav 目录树` |
| `<li><span>分组</span><ol>...子项...</ol></li>` | 一条 `is_group == true` 的节点，标签为「分组」，子项递归保留；不再丢弃 | `EPUB3 nav：span 分组标题与 hidden 空布尔值语义不丢失` |
| `<li hidden="">` | `hidden == true`（空值也算，符合 HTML 布尔属性语义），文字仍保留 | 同上 |
| EPUB2 `<navMap><navPoint><navLabel><text>…</text></navLabel><content src=…/>` | `ncx_toc` 递归树，标签与 src 均可取 | `EPUB2 + NCX 双支持` |
| 既无 nav 也无 NCX | 按 spine 合成一级目录，来源标记 `spine-fallback` | `缺 nav：降级可用` |

实现：`src/epub/parse.mbt::parse_nav_list` 识别 `span` 与 `hidden`；`NavPoint` / `TocItem` 增加 `is_group` / `hidden` 字段透传给 UI。

### 2.5 阅读顺序与资源定位

| 规范要求 | 实现 | 合法输入 → 预期解析结果 |
|---|---|---|
| `spine@itemref@idref` 引用 manifest item | `parse_spine` | 合法 idref → 按 spine 顺序得到 `chapter_paths`；坏 idref → 降级保留并告警 |
| `linear="no"` 项不进入主阅读顺序 | `chapter_paths` | NCX（linear=no）不计入章节数 |
| href 相对路径 / 百分号编码 / 锚点 | `src/resource/resource.mbt` | `ch%201.xhtml#s2` → 归档内路径 + `fragment == "s2"` |
| `properties="nav"` 标记导航文档 | `find_nav_item` | 有该属性 → 解析 nav；无 → 回退 NCX |

### 2.6 内部 DTD 实体与命名空间（EPUB 3.3 XML conformance）

规范条款（§XML conformance，原文见 §1.1）：DOCTYPE 可引用外部标识符或省略，但 **MUST NOT contain external entity declarations in the internal DTD subset**。据此，「内部实体支持、外部实体拒绝」是精确终点，不是折中。

**案例 A：内部实体标题（合法输入 → 预期解析结果）**

合法输入（`tests/fixtures/epub/internal-entities.epub` 的 OPF 片段）：

```xml
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE package [
  <!ENTITY book.title "内部实体书名：月亮与六便士">
  <!ENTITY book.lang "zh">
]>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title id="title-main" xml:lang="&book.lang;">&book.title;</dc:title>
    …
```

预期解析结果：

| 字段 | 期望值 | 断言 |
|---|---|---|
| `metadata.title` | `内部实体书名：月亮与六便士` | `EPUB3 内部实体标题与命名空间属性：合法输入语义不丢失` |
| `metadata.titles[0].lang` | `zh`（由 `&book.lang;` 展开） | 同上 |
| `main_title` | 同上（首个 `dc:title`，符合规范） | 同上 |

**案例 B：命名空间处理行为**

上例的 `<dc:title>` 带命名空间前缀 `dc:`，属性 `xml:lang` 带 `xml:`。解析行为（详见 §2.9 与 XML Namespaces 1.0）：

- 标签原样保留为 `dc:title`，属性值按实体规则展开；
- 解析时把作用域内 `xmlns` 绑定存到每个 `Element.ns`：`xmlns:dc="http://purl.org/dc/elements/1.1/"` 使 `dc` 绑定到 DC URI；
- 标准词汇用 `element_is(el, "title", DC_NS)` 判定——local name 相等**且**前缀绑定 URI 等于 DC URI；外来命名空间同名入口（如 `<x:title xmlns:x="urn:foreign">`）不算；
- 未声明命名空间的历史语料（URI 为空）按 local name 兼容命中，不破坏既有书库；
- `xml:lang` 经属性查找的 `local_name` 去前缀后读取（传 `"lang"`），语义不丢失；
- 内部实体展开发生在命名空间元素/属性**内部**，前缀与实体处理互不干扰。

对应 XML 层断言：`命名空间：外来同名入口不命中标准词汇`、`命名空间：前缀绑定沿作用域继承`、`命名空间：未声明前缀保持 local name 兼容`、`DOCTYPE 内部实体：标题与属性按语义展开`。

**案例 C：外部实体被拒绝；参数实体按出现位置区分（安全终点与良构边界）**

| 输入类别 | 输入片段 | 预期结果 |
|---|---|---|
| ❌ 违反 EPUB MUST NOT | `<!ENTITY xxe SYSTEM "file:///etc/passwd">` | `Err("…EPUB 禁止外部实体声明…")`，strict 与 lenient 一致 |
| ❌ 违反 EPUB MUST NOT | `<!ENTITY xxe PUBLIC "-//EVIL//DTD" "http://evil/x.dtd">` | 同上 |
| ❌ 违反 EPUB MUST NOT | `<!ENTITY % ext SYSTEM "http://evil/x.dtd">` | `Err("…EPUB 禁止外部实体声明（参数实体）…")` |
| ✅ 良构 | `<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "…/xhtml11.dtd">` | 正常解析，不加载外部 DTD |
| ✅ 良构 | `<!ENTITY % unused "片段">`（只有声明） | 正常解析，不影响正文 |
| ✅ 良构 | `<!ENTITY % d "<!ELEMENT a EMPTY>"> %d;`（引用在声明之间） | 正常解析；不展开、不产生声明 |
| ❌ 违反 XML 1.0 WFC | `<!ENTITY % book.name "月亮与六便士"><!ENTITY title "书名：%book.name;">` | 实体声明内部的参数实体引用。strict `Err("…PEs in Internal Subset…")`；lenient 展开后 `&title;` 得到 `书名：月亮与六便士`（见 §2.10） |

断言：`DOCTYPE 外部参数实体与循环引用被拒绝`、`实体声明内的参数实体引用：strict 报错，lenient 展开`、`仅声明的内部参数实体合法且不影响文档解析`、`声明之间的参数实体引用合法且不展开，其后的声明不处理`、`DOCTYPE 外部标识符仍可解析`。

实现位置：`src/xml/xml.mbt` 的 `skip_doctype` / `parse_internal_subset` / `decode_text_nodes` / `decode_entities_in` / `resolve_entity`；端到端断言在 `src/epub/epub_test.mbt`。磁盘夹具 `internal-entities.epub` 与内存 fixture 成对生成，直接进入 29 本内核对账。

## 2.7 语义保真复审后的修正（2026-11-25）

第三方审查指出：旧门禁只证明「能打开」，不证明「解析结果与规范语义等价」。本轮逐项修正并把每条变成可复现断言：

| 条款 | 合法输入 → 预期解析结果 | 断言 / 夹具 |
|---|---|---|
| §3.5.1 / §5.7.2 fallback | spine 指向 foreign item 且 fallback 到 XHTML → 章节列表包含 fallback 路径，并给出一条告警 | `fallback 链…`；`semantic-fallback.epub` |
| §3.1.3 SVG 核心内容文档 | `image/svg+xml` 直接进 spine → 计入章节，无需 fallback | `SVG 内容文档…`；`semantic-svg.epub` |
| §C.2 `epub:type` 多值 | `epub:type="toc landmarks"` → 命中 toc nav，不是地标 nav | `epub:type=…`；`semantic-nav-multivalue.epub` |
| EPUB2 `meta name/content` | `<meta name="cover" content="cover-img"/>` → 封面取 `cover.png`，即使另一张图排在前面 | `EPUB2 封面…`；`semantic-cover-legacy.epub` |
| §5.3.7 `package/@xml:lang` | package 上标注 → 未标注 `dc:title` 继承该语言 | `package@xml:lang…`；`semantic-package-lang.epub` |
| OPF2 `spine/@toc` | 多份 NCX → 按 toc id 取对应目录 | `EPUB2 spine@toc…` |
| Repeatable Dublin Core | publisher/description/date/source/type/coverage/relation/format 全保留；单数槽位为首值 | `可重复 Dublin Core…`；`semantic-multivalue-dc.epub` |
| §D.3.10 role scheme | 只采纳 `marc:relators` 的 role，自定义 scheme 不覆盖作者角色 | `可重复 Dublin Core…` |
| HTML5 混合内容 | 块容器里块子节点前后的裸文本各自成度量块 | `块容器内的裸文本不再丢失` |
| `<br>` / `<pre>` | `<br>` 贡献换行；`<pre>` 不折叠空白 | `br 与 pre 的文本语义不再丢失` |
| 列表 / 表格 | `ol/li` 产出带有序标记、层级、序号的 `BKList`；表格单元格文字进入 `Block.text` | `有序列表…`、`表格单元格文字…` |
| XML WFC / Char | 重复属性、`&#x0;` 被拒绝；属性值空白归一化；深度上限 512 | `重复属性与 &#x0;…`、`属性值空白…`、`合法深层嵌套…` |

不变式也补齐：`invariant_no_content_loss` 改称 `invariant_no_pagination_loss`（只承诺分页高度守恒），新增 `invariant_visible_text_preserved` 核对源文档可见字符是否全部进入块文本。后者在 `core.open_chapter` 中以告警暴露，避免 DOM→度量块阶段静默丢字。

## 2.8 复审残留项的收口（2026-11-25）

复审报告 `moonread-conformance-rereview.md` 残留 3 项 P3，均已收口：

| 项 | 合法输入 / 边界 → 预期结果 | 断言 / 夹具 |
|---|---|---|
| R1 `epub:type` 前缀写死 | `<html xmlns:o="http://www.idpf.org/2007/ops">` + `o:type="toc landmarks"` → 命中目录 nav；普通无前缀 `type` 不算 | `绑定到 OPS 命名空间的任意前缀…`；`semantic-nav-prefix.epub`。沿 DOM 作用域累积绑定到 OPS URI 的前缀，默认保留 `epub` 兼容省略声明的历史语料 |
| R2 role scheme 子串误判 | `scheme="http://evil.example/marc:relators"` → 不采纳该 role，回退 `aut` | `role scheme 子串匹配不再覆盖作者角色`；`semantic-scheme-substring.epub`（探针对账 `creator_role=aut`） |
| R3 超高不可拆标题 | 标题高于整页内容区 → 仍独占一页不丢内容，但单独给出溢出告警 | `超高不可拆块被检出，普通标题不误报`；`oversized_unbreakable_blocks` 在 `core.open_chapter` 中输出告警 |

另外，`mimetype` 的 STORED 压缩方式仍无法校验：当前 `Archive` 模型不记录 ZIP 压缩方法，属只读场景的检测缺口，不影响语义保真。

## 2.9 本轮驳回收口：命名空间终点与内部参数实体（2026-11-26）

审核指出：附件声明的「按 local name 比较、不做 URI 归一化」与「参数实体一律拒绝」和所声明的 EPUB 3.3 兼容终点冲突，不能支撑「合法文档语义不丢失」。本轮按规范原文修正终点：命名空间用一组合法输入说明预期解析结果（案例 D）；参数实体的终点在后续二审中再次被驳回，最终划分见 §2.10。

**终点修正（对照 §1.1）**：

| 旧声明（冲突） | 新终点（符合标准） | 规范依据 |
|---|---|---|
| 命名空间不归一化，只按 local name 比较 | 元素身份 = `{URI}local name`；标准词汇按前缀绑定的 URI 识别；外来命名空间同名入口忽略 | EPUB 3.3 §3.9 规范性引用 XML Namespaces 1.0；§1.6 保留前缀 |
| 参数实体 `<!ENTITY % …>` 一律拒绝 | 参数实体按**出现位置**区分：声明本身与声明之间的引用是良构的，接受；标记声明内部的引用违反 XML 1.0 WFC，strict 报错、lenient 恢复；带 SYSTEM/PUBLIC 外部标识符的声明才是 EPUB 的拒绝对象 | EPUB 3.3 §3.9 的 MUST NOT 宾语是「external entity declarations in the internal DTD subset」；引用位置由 XML 1.0 §2.8 决定（见 §2.10） |

**案例 D：外来命名空间同名入口（合法输入 → 预期解析结果）**

合法输入（OPF 元数据，两个元素 local name 都是 `title`）：

```xml
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:x="urn:foreign">
  <dc:title>真标题</dc:title>
  <x:title>外来污染</x:title>
</metadata>
```

预期解析结果：

| 字段 | 期望值 | 说明 |
|---|---|---|
| `metadata.title` | `真标题` | 只取 DC 命名空间的首个 `dc:title` |
| `metadata.titles.length()` | `1` | `x:title` 不是 DC 词汇，不计入 |
| `warnings` | 含一条「忽略外来命名空间的 dc 同名入口」 | 明确告知外来入口被忽略，不静默 |

大小写变体同样成立：`<X:title xmlns:X="urn:foreign">` 中的 `X` 是独立前缀，绑定键按原样存储、按原样查找；不得把 `xmlns:X` 小写化成 `x` 后让 `<X:title>` 解析出空 URI、再当作历史语料命中 `dc:title`。此守卫同样覆盖非 DC 标准词汇：外来 `<X:meta property="dcterms:modified">` 不写 `modified`，外来 `<X:item>` / `<X:itemref>` 不进 manifest/spine，外来 `<X:metadata>` / `<X:manifest>` / `<X:spine>` 不冒充 OPF 容器，外来 `X:type="toc"` 不冒充 OPS 导航语义；每类忽略均给告警。

未声明命名空间的旧语料 `<metadata><title>兼容</title></metadata>` 仍按 local name 命中（`namespace_uri` 为空即兼容），不破坏既有书库。断言：`外来命名空间同名 title 不污染 dc 元数据`、`命名空间：大小写前缀按原样绑定，不能绕过外来识别`、`OPF 标准词汇守卫覆盖 meta/manifest/spine/rights/subject`、`OPF 容器元素外来命名空间被忽略`、`nav 前缀按大小写原样匹配，外来大写前缀不冒充 OPS`。夹具：`semantic-namespace-foreign.epub`。

**案例 E：参数实体（输入 → 预期解析结果）**

本节首版把「实体声明值内的 `%book.name;`」称为合法输入，二审驳回：它与 XML 1.0 §2.8 的良构约束「PEs in Internal Subset」矛盾。完整的合法位置说明、非验证处理边界与输入输出对照已移到 §2.10，本节不再单独给出案例，避免两处口径不一致。相关断言与夹具见 §2.10 末尾。

内部子集扫描按 XML 词法跳过引号、注释与 PI：实体值中的 `]` / `>` 不提前结束子集，注释中出现的 `<!ENTITY … SYSTEM …>` 不触发禁令。断言：`DOCTYPE 实体值内的 ] 与 > 不提前结束内部子集`、`DOCTYPE 注释中的外部实体样例不触发禁令`。

实现位置：`src/xml/xml.mbt` 的 `XP.param_entities` / `skip_doctype` / `parse_internal_subset` / `expand_param_value` / `merge_ns_scope` / `Element.ns` / `element_is` / `namespace_uri`；EPUB 层守卫在 `src/epub/parse.mbt` 的 `foreign_ns` / `find_opf_child` / `dc_vocabulary` / `with_ops_prefixes`。

## 2.10 二审收口：参数实体的合法位置与非验证处理边界（2026-11-30）

审核指出：附件把「内部 DTD 子集实体声明内的参数实体引用」称为合法输入，与标准良构约束矛盾，不能建立承诺的完整兼容目标。本节按 XML 1.0 原文澄清两件事：参数实体引用**在哪里合法**，以及作为**非验证处理器**处理到哪里为止。

**规范依据（XML 1.0 第五版 §2.8，原文）**

> `[28b] intSubset ::= (markupdecl | DeclSep)*`　`[28a] DeclSep ::= PEReference | S`
>
> **[WFC: PEs in Internal Subset]** In the internal DTD subset, parameter-entity references MUST NOT occur within markup declarations; they may occur where markup declarations can occur. (This does not apply to references that occur in external parameter entities or to the external subset.)
>
> The external subset and external parameter entities also differ from the internal subset in that in them, parameter-entity references are permitted within markup declarations, not only between markup declarations.

同节定义：标记声明 = 元素类型声明、属性表声明、**实体声明**或记法声明。§2.9 又把参数实体中的标记声明归为「外部标记声明」，理由是「并不强制非验证处理器读取它们」。

**参数实体的合法位置与内核行为**

| 出现位置 | 良构？ | 依据 | strict | lenient |
|---|---|---|---|---|
| `<!ENTITY % n "v">`，只有声明，且值中不含 `%x;` | ✅ | 实体声明是 `markupdecl` | 接受，不影响正文 | 同左 |
| 声明之间的 `%d;`（标记声明可以出现的位置） | ✅ | `intSubset → DeclSep`；WFC「PE Between Declarations」要求引用处两侧是标记边界 | 接受并按 **§4.4.8「Included as PE」包含**：替换文本前后各补一个空格后继续扫描，其中的 `<!ENTITY …>` 登记入表 | 同左 |
| 声明之间的 `%d;`，但 `%d` 尚未声明 | ❌ | WFC「Entity Declared」；§5.1「没包含就不能处理其后的声明」 | `Err("…引用了未声明的参数实体…")` | 保留字面，且其后的声明不再登记 |
| 实体声明值内 `<!ENTITY t "…%d;">` | ❌ | 引用出现在标记声明内部 | `Err`，点名 WFC | 实体值内展开，按脏输入恢复 |
| `<!ELEMENT a %m;>` / `<!ATTLIST … %m;>` / `<!NOTATION … %m;>` | ❌ | 同上 | `Err`，点名 WFC | 跳过该声明 |
| 外部子集、外部参数实体内 | ✅ | §2.8：其中允许出现在标记声明内部 | 内核从不读取外部 DTD，无此路径 | 同左 |
| 带 `SYSTEM` / `PUBLIC` 的参数实体声明 | ❌ 违反 EPUB MUST NOT | EPUB 3.3 §3.9 | `Err` | `Err` |

规范另有一句「参数实体引用在实体值字面量中也被识别」，主流处理器对「内部子集 + 实体值内」这一组合的实现并不一致；本内核不把它当作合法输入来承诺，而是按良构约束的字面取严格读法，并在 lenient 里保留恢复能力。

**输入输出对照**

E1（良构，strict 与 lenient 结果相同）：参数实体在**声明之间**被包含，其中的实体声明生效。

```xml
<!DOCTYPE package [
  <!ENTITY % defs "<!ENTITY title 'Moon'>">
  %defs;
]>
<package …><metadata …><dc:title>&title;</dc:title></metadata>…</package>
```

| 字段 | 期望值 | 断言 |
|---|---|---|
| 解析结果 | `Ok`；`%defs;` 的替换文本被包含，`<!ENTITY title 'Moon'>` 登记入表 | `声明之间的参数实体引用被包含，其中的声明可用` |
| `metadata.title` | `Moon`（与 Expat / EPUBCheck 的参考结果一致） | 同上 |
| 仅声明、无引用 | `Ok`，正文不受影响 | `仅声明的内部参数实体合法且不影响文档解析` |
| 引用**未声明**的参数实体 `%missing;` | strict 报 `未声明的参数实体`；其后的声明按 §5.1 不再登记 | `声明之间的参数实体引用被包含，其中的声明可用` |
| 夹具 | `internal-entities.epub` 的 OPF 用这一形态声明标题实体（EPUBCheck 可零错误） | `tests/fixtures/manifest.json` 中该书的 `expect.title` |

E2（良构，DOCTYPE 带外部标识符）：`<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "…/xhtml11.dtd">` → `Ok`，不加载外部 DTD。断言：`DOCTYPE 外部标识符仍可解析`。

E3（非良构：实体声明值内的参数实体引用）：

```xml
<!DOCTYPE package [
  <!ENTITY % book.name "月亮与六便士">
  <!ENTITY book.title "内部实体书名：%book.name;">
]>
<package …><metadata …><dc:title>&book.title;</dc:title></metadata>…</package>
```

| 模式 | 期望值 | 断言 |
|---|---|---|
| strict | `Err("…内部 DTD 子集的实体声明内不得出现参数实体引用（XML 1.0 §2.8 WFC: PEs in Internal Subset…）")` | `实体声明内的参数实体引用：strict 报错，lenient 展开`、`实体声明内的参数实体引用：OPF strict 报错、lenient 恢复` |
| lenient | `Ok`，`metadata.title == "内部实体书名：月亮与六便士"` | 同上 |
| `open()` 整本打开 | strict 失败后 lenient 重试；书可读、标题不丢，并带一条含 `PEs in Internal Subset` 的降级告警 | `案例 E3 夹具：实体声明内的参数实体引用被 strict 拒绝后 lenient 恢复`；夹具 `semantic-param-entity.epub` |

E4（非良构：元素声明内的参数实体引用）：`<!DOCTYPE doc [<!ENTITY % m "EMPTY"><!ELEMENT a %m;>]><doc/>` → strict `Err("…<!ELEMENT> 声明内不得出现参数实体引用…")`，lenient `Ok`。断言：`内部子集 ELEMENT 声明内的参数实体引用 strict 报错`。

E5（非良构：内部子集的条件段）：`<!DOCTYPE doc [<![INCLUDE[ <!ELEMENT a EMPTY> ]]>]><doc/>` → 两种模式都 `Err("…内部 DTD 子集不允许条件段…")`。断言：`内部子集不允许条件段`。

E6（违反 EPUB MUST NOT）：`<!ENTITY % ext SYSTEM "http://evil/x.dtd">` → 两种模式都 `Err("…EPUB 禁止外部实体声明（参数实体）…")`。断言：`DOCTYPE 外部参数实体与循环引用被拒绝`。

**非验证处理边界**

见 §1.2 的对照表。要点：内核检查文档实体（含整个内部子集）的良构性（包括 `ELEMENT`/`ATTLIST`/`NOTATION`/`ENTITY` 标记声明的内部文法），处理正文引用的内部一般实体，并在 DeclSep 位置**包含**已声明的参数实体（这是 §2.9「不要求读取」允许的超集行为，与 Expat 一致，也让 `%defs;` 里声明的实体在正文可用）；不读外部子集，也不做元素实际内容是否匹配模型的**验证**。合法文档不丢失语义的承诺范围，就是规范要求非验证处理器处理的这部分，加上「读了就按规范用上」的属性表默认值与类型归一化。

**同一轮补齐的其余良构检查**

审查时发现下列输入同样属于「规范说非良构、内核却静默接受」或「规范说合法、内核却拒绝」，一并修正：

| 输入 | 旧结果 | 新结果 | 断言 |
|---|---|---|---|
| 根元素之后出现 `DOCTYPE`，或两个 `DOCTYPE` | 静默跳过 | `Err`（prolog 至多一个 doctypedecl） | `根元素之后或重复出现的 DOCTYPE 被拒绝` |
| 字符数据含 `]]>` | 接受 | strict `Err`；lenient 保留 | `字符数据中的 ]]> strict 报错` |
| 注释体内含 `--` | 接受 | strict `Err`；lenient 保留 | `注释内的双连字符 strict 报错` |
| 文件以 `U+FEFF` 签名开头 | `Err`（「期望 '<' 开始标签」） | 接受，签名不进入文本 | `带 UTF-8 BOM 的文档可解析` |
| 实体名长于 32 字符 | strict `Err`（名称被截断） | 接受 | `长实体名可解析` |
| 实体值里的 TAB / 换行 | 被归一化成空格 | 原样保留，仅 CRLF → LF | `实体值中的换行与制表符保留` |
| 内部子集里的处理指令含 `<!ENTITY … SYSTEM …>` 字样 | 误判为外部实体声明 | 跳过 PI | `内部子集处理指令内的外部实体样例不触发禁令` |
| `<?xml version="1.0"?>` 出现在根元素之后、前言中段或元素内容内（含 `<?xMl` 等大小写变体） | 当作普通 PI 接受 | `Err`（PITarget `xml` 为保留名，XMLDecl 只能是文档第一个构成） | `根元素之后或内容内的 XML 声明被拒绝` |
| 标记声明在内部子集结束前没有闭合，如 `<!ELEMENT a (]` | 静默接受 | `Err`（两种模式） | `内部子集未闭合的标记声明 strict 报错` |
| 未读取的 `%d;` 之后再出现实体声明 | 照常进入实体表 | 不处理（§5.1） | `声明之间的参数实体引用合法且不展开，其后的声明不处理` |
| 标记声明内部语法不合文法（如 `<!ELEMENT x (a|b,c)>`、`<!NOTATION n SYSTEM>`、`<!ATTLIST x a (a||b) "a">`） | 只检查闭合、PE 引用与条件段，`ELEMENT`/`NOTATION` 整体跳过 | strict 按 XML 1.0 §2.8 `markupdecl` 产生式逐条核验并返回 `Err`；lenient 跳过整条恢复 | `DTD 内部子集：合法标记声明通过 strict 语法核验`、`DTD 内部子集：ELEMENT / NOTATION / ATTLIST 非法语法 strict 报错`、`DTD 内部子集：非法标记声明 lenient 跳过恢复` |

实现位置：`src/xml/xml.mbt` 的 `parse_internal_subset` / `has_param_ref` / `has_param_ref_text` / `decl_end_index` / `parse_attlist` / `validate_element_decl` / `validate_notation_decl` / `validate_doctype_head` / `validate_pubid_literal` / `skip_prolog` / `pi_target` / `skip_comment` / `read_entity_value`；EPUB 层：`src/epub/open.mbt` 的 `open`（strict 失败后 lenient 重试并记录告警）。

## 2.11 测试语料的合法性边界（2026-11-30）

「我们的解析器能读」不等于「这本书合法」。此前 27 本自建样书里有一批自称标准正例，
却含 EPUBCheck 会直接判错的写法；这类漂移只有规范检查器能兜住，所以现在把边界写死：

**（1）每本样书在 `tests/fixtures/manifest.json` 里声明检查期望**

| `check.expect` | 含义 | 谁用 |
|---|---|---|
| `valid` | 必须 **0 错误**，任何一条 ERROR 都算回归 | `tools/epubcheck.py` |
| `invalid` | 故意非法，必须**至少 1 个 ERROR**，`reason` 写明它服务于哪条容错测试 | 同上 |

27 本里 **17 本声明为 `valid`，10 本声明为 `invalid`**（`malformed-opf`、
`semantic-param-entity`、`mimetype-last`、`no-container`、`broken-idref`、`encrypted`、
`zero-chapters`、`no-nav`、`missing-creator-lang`、`semantic-namespace-foreign`）。
这份名单就是「哪些书我们只保证读取不崩、不保证合法」的公开边界，不再靠口头约定。
复审 v2 用 EPUBCheck 5.3.0 实测发现 6 本标签相反，现已全部纠正。

**（2）本轮修掉的非法写法**

| 样书 | 原写法 | 违反 | 现在 |
|---|---|---|---|
| `epub2-ncx`、`five-both-toc` | `spine` 缺 `toc`，且把 NCX 本身放进 `spine` | EPUB 2 §2.4（`spine@toc` 必填）、spine 只收内容文档 | `spine toc="ncx"`，NCX 移出 spine |
| `semantic-nav-multivalue`、`semantic-nav-prefix` | 两个 nav 都声明 `landmarks` | EPUB 3.3 §3.4.4：landmarks nav 至多一个 | 只留一个 nav，用 `epub:type="toc landmarks"` 同时担两职 |
| `semantic-fallback` | `image/jpeg` 条目内容是占位文字 | 容器内资源必须与其 media-type 相符 | 换成真实 1×1 PNG（内存与磁盘同一份字节） |
| `semantic-multivalue-dc` | 两个 `dc:date` | EPUB 3.3：`dc:date` 是 0..1（可重复的是 publisher/description/source） | 只留一个 |
| `no-css` | 章节仍 `<link href="style.css">` | 引用不存在的资源 | 无 CSS 的书不再输出该 link |
| `semantic-nav-multivalue`、`semantic-nav-prefix` | 合并后的 nav 里链接没有 `epub:type` | EPUB 3.3 §3.4.4：landmarks 内每个链接必须有 `epub:type` | 链接补 `epub:type="bodymatter"` |
| `semantic-scheme-substring` | `scheme="http://…"`、`xmarc:` 前缀只写在 `xmlns:` | `scheme` 必须是 NMTOKEN/property；EPUB 词汇前缀靠 `package@prefix` 声明 | `scheme="xmarc:relators"` + `prefix="xmarc: …"`，仍保留子串陷阱 |
| `entity-title`、`internal-entities` | 生成器称「OPF 带 DOCTYPE 即非法」 | EPUB 3.3 §3.9 *MAY* 允许只带内部子集、无外部标识符的 DOCTYPE；只禁止内部子集里的外部实体 | 改标 `valid`，并把规范依据写进 `check.note` |
| `semantic-namespace-foreign` | 标为合法，但 OPF 里放外来命名空间元素 | OPF 的 metadata/manifest/spine 内容模型不接受外来元素（RSC-005、OPF-049） | 改标 `invalid`，保留其作为宽松读取的敌意输入 |

**（3）两个生成器不再各写一句**

`tools/gen_fixtures.py`（磁盘）与 `src/epub/fixture.mbt`（内存）必须产出同一本书。
占位图片的字节现在统一由 `png_1px_bytes()`（MoonBit）与 `PNG_1PX`（Python）给出同一串
70 字节，内存侧也走 `archive_with_binaries` 的二进制通道；磁盘侧 ZIP 用固定时间戳，
同一份输入重跑逐字节一致，git 里只会在内容真变时显示改动。

**（4）怎么跑**

```bash
# 需要 Java 11+ 与 epubcheck 5.3.0；找不到时脚本打印 SKIP 而非假装通过
python3 tools/epubcheck.py --jar /path/to/epubcheck.jar
python3 tools/epubcheck.py --jar /path/to/epubcheck.jar --update-codes   # 回填实际错误码
```

## 3. 可复现的验证命令

```bash
# 四端编译 + 测试 + 一致性 + 语料对账 + 形式化证明（需 MoonBit 工具链）
bash scripts/ci.sh

# 只看内核对账：磁盘 EPUB 经 fzip + 内核解析，与 manifest 的标题/章节/目录/资源逐项核对
python3 tools/corpus_check.py --require-manifest --require-probe
```

当前结果：四端各 246 项测试通过；跨端输出一致；29 本 EPUB（27 自建 + 2 第三方公版）内核对账全部通过；`moon prove` 在 CI 的 Linux 任务中由 SMT 求解器验证。

## 4. 语料来源

- 27 本自建最小 EPUB：由 `tools/gen_fixtures.py` 与 `src/epub/fixture.mbt` 成对生成，Apache-2.0，见 `tests/fixtures/manifest.json`；每本的 EPUBCheck 期望（`valid` / `invalid` + 理由）也在同一份 manifest 里，由 `tools/epubcheck.py` 执行（见 §2.11）。其中 `rich-metadata.epub` 承载本文 §2.2–2.4 的合法语义样例，`internal-entities.epub` 承载 §2.6 的内部实体标题与命名空间案例，`semantic-*` 承载 §2.7–2.8 的逐条款回归；`semantic-namespace-foreign.epub` 承载 §2.9 的案例 D；`semantic-param-entity.epub` 是 §2.10 案例 E3 的非良构恢复样例（实体声明内引用参数实体）。
- 2 本第三方公版 EPUB：来源 URL 与 SHA-256 钉在 `tests/corpus/manifest.json`，避免上游静默变更。

## 2026-12-10 追加决策与已知限制

- **旧编码声明的覆盖范围**：`Shift_JIS` 码表由 Python `cp932` 生成，因此
  `windows-31j` / CP932 扩展字符可读。`GB18030` 声明接受，但当前双字节码表
  只覆盖 GBK 双字节区；四字节序列会解码失败并**整条目降级为二进制，同时
  留下明确告警**。这是已知限制，不是「静默成功」：宿主可据告警决定提示用户
  或改用外部解码器。
- **配置字段的消费边界**见 `docs/DEV-GUIDE.md` 的「5.1 配置字段的消费边界」；
  `page.column_gap_mm` 在多栏排版实现前不生效。
- **流式 ZIP 解压**尚未实现；当前以前置声明校核 + 输入体积上限作为资源边界，
  超大归档会在分配输出缓冲之前被拒绝。
