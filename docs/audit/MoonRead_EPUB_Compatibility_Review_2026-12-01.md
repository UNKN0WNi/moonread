# MoonRead EPUB 兼容性与语义保真审查

审查版本为 [7b5c2392bc59205296160dc965a7664cc5a2c322](https://github.com/UNKN0WNi/moonread/tree/7b5c2392bc59205296160dc965a7664cc5a2c322)，日期为 2026 年 12 月 1 日。

> **修复状态：** 本审查列出的 56 项可定位发现已在该提交之后逐项修复，编号后加 `✅`；验收汇总见文末「本轮修复进度」。结论边界中的 E06 等保留项按报告原边界处理，不计入 56 项。

**该版本尚未达到项目声明的“合法文档语义不丢失”和 strict 良构检查目标。** 合法 Unicode 路径可在解包后失配，合法 XML 可被两种模式拒绝，部分非良构 XML 可被 strict 接受。正文、导航、书签和单文件导出也存在独立的保真问题。下表列出 **56 项可定位发现**，其中包含实现问题、边界风险和验收盲区。参照 [项目的 EPUB 符合性声明](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/docs/EPUB-CONFORMANCE.md)、[EPUB 3.3](https://www.w3.org/TR/epub-33/)、[EPUB Reading Systems 3.3](https://www.w3.org/TR/epub-rs-33/) 和 [EPUB 2 OPF](https://idpf.org/epub/20/spec/OPF_2.0.1_draft.htm)。

**证据范围。** 使用 MoonBit `0.1.20261126` 和项目声明的 `fzip 0.8.8`、`moonbitlang/x 0.5.7` 在 Windows 的独立源码副本运行，副本只调整依赖查找配置并加临时探针。仓库现有 **295 项 JS 测试全部通过**。XML 的 16 个最小案例用 MoonBit JS 实测并与 Python Expat 对照。真实 EPUB 解包至章节读取走原项目的 `zipio` 和 `epub` API。Python 导出用 18 项探针及 Chrome 验证。EPUBCheck 5.3.0 对 24 本样书给出零错误、零警告，这一数字包括普通对照和为补全 manifest 声明重打包的 SVG 样书。本轮测试范围为 JS、Python 和 Chrome。Native、Wasm、Wasm GC、正式证明及独立桌面仓库仍待核验。 [EPUBCheck](https://www.w3.org/publishing/epubcheck/)

**优先级。** P1 表示整章不可读、显著内容丢失或安全边界问题。P2 表示结构、交互或数值含义错误。P3 表示范围较窄的边界行为、分发入口或门禁问题。标为“静态”的条目经过源码检查，严重输入未执行。行号链接固定到审查提交。

## 1. XML 与良构性（12 项）

| 编号 | 级别 | 触发条件和实测现象 | 修复与源码 |
|---|---|---|---|
| X01 ✅ | P1 | 合法属性值里的直接数字字符引用 `&#60;` 被当成一般实体间接引入的 `<`。Strict 和 lenient 均拒绝文档，Expat 保留字面小于号。 | 区分直接字符引用与实体替换中的标记。 [xml.mbt:2396](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L2396) |
| X02 ✅ | P1 | 一般实体被整体提前展开。替换文本含元素属性时，引号实体能被变成裸引号，导致两种模式解析失败。CDATA 中本应保留的字面实体引用也被展开。 | 按 XML 词法上下文处理替换文本，保留属性、CDATA 和处理指令的边界。 [xml.mbt:2075](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L2075) |
| X03 ✅ | P2 | 合法的 `version` 后直接接 `standalone` 会被 strict 拒绝。反过来，伪属性之间缺必要空格的声明能通过。编码名称文法也没有被完整检查。 | 按 XMLDecl 产生式验证两个独立可选字段、分隔空白和 EncName。 [xml.mbt:426](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L426) |
| X04 ✅ | P2 | 实体声明内的数字 TAB 通过一般实体进入属性后，仍是 TAB。XML 要求它在这一阶段归一成空格。标准形式对 `lt` 的重新声明在属性中也会留下字符引用的字面拼写。 | 先构造实体替换文本，再按属性引用来源归一化。 [xml.mbt:2461](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L2461) |
| X05 ✅ | P2 | 解析器选择展开内部参数实体，却漏掉其替换文本构造时的数字引用。由此生成的声明无法被识别，正文实体 strict 报未声明，lenient 留字面量。 | 当实现选择包含参数实体时，按 XML 规则构造替换文本。Expat 对照显式启用了参数实体处理。 [xml.mbt:1149](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1149) |
| X06 ✅ | P2 | 一个属性重复出现在 ATTLIST 时，后续 `NMTOKENS` 声明覆盖了首次 `CDATA` 的归一结果。` a   b ` 实际变成 `a b`。 | 同一属性声明按首次绑定生效。 [xml.mbt:1563](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1563) |
| X07 ✅ | P2 | Strict 接受空处理指令目标和以数字开头的目标。 | 按 PITarget 验证声明前言和正文的处理指令。 [xml.mbt:1851](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1851) |
| X08 ✅ | P2 | Strict 把任意非 ASCII 码位当作合法的名称续字符，例如 `U+0080`。 | 使用 XML 1.0 的 NameChar 精确范围。 [xml.mbt:1293](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1293) |
| X09 ✅ | P2 | `XMLNS:p` 被当作 `xmlns:p` 生效，导致应报未绑定前缀的文档在 strict 成功通过。 | 命名空间声明逐字匹配，大小写保持原值。 [xml.mbt:1510](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1510) |
| X10 ✅ | P2 | Strict 接受 DOCTYPE 中不合文法的外部标识符，也接受未引用内部实体声明里的非法字符引用。 | 核验 DOCTYPE 头及声明中字符引用。项目已承认未完整解析 DTD 文法，应在文档中准确描述 strict 的覆盖。 [xml.mbt:538](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L538) |
| X11 ✅ | P2 | ATTLIST 默认属性里的裸 `<` 被加入 DOM，非法引用的解码错误则可被忽略。 | 使用 AttValue 文法，并在 strict 把默认属性解析错误向上传递。 [xml.mbt:1582](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L1582) |
| X12 ✅ | P1 | **静态。** 内部实体限制递归深度，但没有全局展开字节、节点数或工作量上限。ZIP 解包预算约束不到后续 XML 分配。 | 在分配前预扣展开预算，文本与标记展开共享限制，超限返回可区分错误。 [xml.mbt:2024](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/xml/xml.mbt#L2024) |

依据 [XML 1.0：文法与实体](https://www.w3.org/TR/xml/) 和 [Namespaces in XML 1.0](https://www.w3.org/TR/xml-names/)。

## 2. OCF、OPF、导航与资源（11 项）

| 编号 | 级别 | 触发条件和实测现象 | 修复与源码 |
|---|---|---|---|
| E01 ✅ | P1 | ZIP 的小端字段按大端读，合法文件也出现 `mimetype` 文件名越界告警。UTF-8 标志未读出，引发二次转码。EPUBCheck 零错零警样书 `utf8-double.epub` 的书脊指向 `OPS/Ã©.xhtml`，真实解包后读章返回条目不存在。普通对照仍能读章。 | 统一使用小端字段，优先直接使用解包库返回的名称和标志信息，按 ZIP64 规则处理回退。 [fzip_adapter.mbt:69](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/zipio/fzip_adapter.mbt#L69) · [ZIP APPNOTE](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) |
| E02 ✅ | P2 | OPF 使用自定义前缀绑定 `http://schema.org/` 时，无障碍摘要查询为空。把 `sc` 绑定到外来词表时，外来属性反而被当作 Schema.org 摘要。两本样书均通过 EPUBCheck。 | 保存扩展后的属性 URL，同时保留原拼写。快捷查询比较真实词表身份。 [model.mbt:219](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/epub/model.mbt#L219) |
| E03 ✅ | P2 | `role` 的 scheme 仅按词表前缀根判断。样书对应语言词表，MoonRead 仍把 `eng` 当作已声明的 MARC 作者角色。样书通过 EPUBCheck。 | 展开全量 scheme URL，按 relators 词表判定，保留通用记录。 [parse.mbt:333](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/epub/parse.mbt#L333) |
| E04 ✅ | P2 | 在 `<a>` 自己声明 OPS 命名空间前缀的合法 landmarks 链接丢掉 `bodymatter`，`purpose` 为空。样书通过 EPUBCheck。 | 使用每个节点自己作用域的属性展开名。 [parse.mbt:1644](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/epub/parse.mbt#L1644) |
| E05 ✅ | P2 | 目录标签未继承上层 `xml:lang`。当根节点语言为 `ar` 时，TOC 和 landmarks 的标签语言仍为空。 | 逐级继承语言并允许较近声明覆盖，包括空语言声明的重置。 [parse.mbt:1647](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/epub/parse.mbt#L1647) |
| E07 ✅ | P2 | `data:` 资源丢掉 MIME 参数。同一字节配不同 `charset` 会得到相同的 `ResourceRef`，下游无法知道正确字符编码。 | 保留 MIME 参数和有效解码后的字节。 [resource.mbt:303](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/resource/resource.mbt#L303) · [Fetch](https://fetch.spec.whatwg.org/#data-url-processor) |
| E08 ✅ | P2 | base64 长度预算以带空白的字符数估计。等价的 1 字节资源会被估作 5 字节并拒绝。 | 按 forgiving-base64 规则处理后使用实际解码长度。 [resource.mbt:328](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/resource/resource.mbt#L328) · [Infra](https://infra.spec.whatwg.org/#forgiving-base64-decode) |
| E09 ✅ | P2 | `application/vnd.ms-opentype` 与 `application/font-woff` 是规范列入的字体类型，`is_font_media` 却返回 false，资源访问器漏掉它们。 | 对齐核心媒体类型表及其列明别名。 [resource.mbt:478](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/resource/resource.mbt#L478) · [EPUB 核心媒体类型](https://www.w3.org/TR/epub-33/#sec-core-media-types) |
| E10 ✅ | P2 | 内存归档测试中，字体混淆记录的根目录路径实际存在二进制资源，但文本专用的存在性判断没找到它，错误指向 OPF 子目录的同名文本。 | 按 OCF 根解析并查原始归档条目。 [parse.mbt:1933](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/epub/parse.mbt#L1933) |
| E11 ✅ | P2 | 输入两条同名、内容不同的二进制资源，已检查构造函数保留两条，告警数为 0，读取实际只返回第一条。属于坏输入诊断问题。 | 文本、二进制和原始字节共享同一个归档名称索引和冲突政策。 [container.mbt:248](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/container/container.mbt#L248) |
| E12 ✅ | P1 | **静态。** 调用方传入的解包预算在 `unzip_sync` 完成、结果被拷贝和解码后才检查。fzip 自己有限制，但调用方要求的小预算并不约束解包过程中的内存分配。 | 检查预算参数后把可用额度传至底层，并在读取和拷贝前执行聚合上限。 [fzip_adapter.mbt:219](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/zipio/fzip_adapter.mbt#L219) · [fzip 0.8.8](https://mooncakes.io/docs/hustcer/fzip) |

## 3. 排版、锚点、规则、进度与书签（13 项）

| 编号 | 级别 | 触发条件和实测现象 | 修复与源码 |
|---|---|---|---|
| R01 ✅ | P1 | 目标段前有隐藏同级节点时，测量路径用 `p[0]`，DOM 路径为 `p[1]`。`page_of_anchor` 返回 `-1`，基于路径的断页规则也有同一失配。 | 统一 DOM 原始路径与测量层路径。 [render.mbt:259](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L259) |
| R02 ✅ | P1 | `Hide` 规则命中后被隐藏文字仍分页。`body` 自身的 `hidden` 和 `pre` 里的隐藏后代也被测量层放过。 | 统一可见性策略，并让规则结果、入口容器、普通段落和 `pre` 使用同一判断。 [apply.mbt:606](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/rules/apply.mbt#L606) · [render.mbt:657](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L657) |
| R03 ✅ | P2 | 先删除首个子节点，再运行 `p:first-child` 规则，剩下的段落仍未命中。 | 让下一条规则看到上一条规则更新后的全树和兄弟序号。 [apply.mbt:335](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/rules/apply.mbt#L335) |
| R04 ✅ | P2 | 锚点在可见段首，前方存在隐藏文字时，分页定位却从第 1 页跳到第 11 页。偏移计算数了没有进入排版的文字。 | 按可见、归一化的正文计算定位偏移。 [core.mbt:290](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/core/core.mbt#L290) |
| R05 ✅ | P2 | 跨页段落内的书签偏移 `300` 保存并重载后成为 `0`。读写两端均缺 `anchor_offset`。 | 持久化偏移，给旧存档保留默认值。 [bookmark.mbt:159](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/bookmark/bookmark.mbt#L159) |
| R06 ✅ | P2 | 普通缩进的 XHTML 触发可见文本保真不变式失败。源码侧保留归一后的前导或块间空格，测量侧已裁掉。 | 对两侧统一块边界与空白规则，另测真的正文删除。 [render.mbt:950](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L950) |
| R07 ✅ | P2 | 嵌套有序列表触发编号不变式误报，预期侧先排完外层再排内层，实测块按内容顺序交错。 | 两侧使用文档顺序并保留所属列表。 [render.mbt:1047](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L1047) |
| R08 ✅ | P2 | 合法 `<ol start="-1">` 的 `-1、0、1` 编号触发保真不变式误报，实际侧过滤了非正数。 | 显式区分“没有列表编号”和任意整数编号。 [render.mbt:998](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L998) |
| R09 ✅ | P2 | 同一个 `li` 内两段文字在输出块中压成 `FirstSecond`，实际只测出一行。原始 DOM 里仍有两个 `p`。 | 保留列表项内部的块边界和文本顺序。 [render.mbt:366](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/render/render.mbt#L366) |
| R10 ✅ | P2 | 越界进度恢复时，如果最后一章有 0 页，仍返回 `Clamped page=0 total=1`，伪造一页。 | 对空章和读取失败使用一致的恢复政策，优先寻找可读章或返回拒绝。 [paginator.mbt:347](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/paginator/paginator.mbt#L347) |
| R11 ✅ | P2 | 书签 ID 达到 Int32 最大值后继续分配相同 ID。本模块自己写出的存档在重读时因重复 ID 失败。 | 用宽类型或明确耗尽状态保护存档。 [bookmark.mbt:50](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/bookmark/bookmark.mbt#L50) |
| R12 ✅ | P1 | 指数转 Int32 时发生回绕，已实测超范围指数令配置中的字号悄悄变成 `12`。代码还有逐次乘除的无界耗时风险，后者为静态分析。 | 累积前检查指数并使用工作量有界的数值转换。 [util.mbt:545](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/util/util.mbt#L545) |
| R13 ✅ | P3 | 连续两级标题与正文总高度能放在一页，测量结果仍分了两页。后一个标题的断页覆盖了前一个标题的 `keep_with_next`。 | 定义两种约束的优先级，保留可同页的标题链。 [paginate.mbt:469](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/src/paginate/paginate.mbt#L469) |

## 4. 独立 Python HTML 导出器（16 项）

这组发现对应 `tools/render_html.py`。它独立处理 EPUB，因此不会自动继承 MoonBit 内核的修复。源 EPUB 通过 EPUBCheck 只说明输入符合检查器，导出的 HTML 仍需检验内容、跳转和浏览器行为。

| 编号 | 级别 | 触发条件和实测现象 | 修复与源码 |
|---|---|---|---|
| H01 ✅ | P1 | 带文件名的同章锚点和指向后续章的链接未重写，两本样书均通过 EPUBCheck。因为路径映射只包含已输出章节，浏览器里链接仍指向未导出的 XHTML 文件。 | 先确定可导出的完整章节索引，再按文档 URL 改写链接。 [render_html.py:591](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L591) · [L948](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L948) |
| H02 ✅ | P1 | 合法 XHTML 的 CDATA 正文变为空段落。 | 合法 XHTML 先使用 XML 解析，失败时按明确的容错政策回退。 [render_html.py:527](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L527) |
| H03 ✅ | P1 | XHTML 内部一般实体未按 DTD 展开，正确正文变成字面 `&words;`。 | 正文与包文档统一使用支持内部实体的解析入口，并约束资源消耗。 [render_html.py:919](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L919) |
| H04 ✅ | P1 | `aria-hidden="true"` 的可见内容被直接删除。 | 将视觉可见性与辅助技术语义分别处理，并保留适用的 ARIA 属性。 [render_html.py:555](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L555) · [WAI-ARIA](https://www.w3.org/TR/wai-aria-1.2/#aria-hidden) |
| H05 ✅ | P2 | `<ol reversed>` 导出后变成普通升序列表，原来的 `start` 仍保留。 | 保存列表的合法语义属性。 [render_html.py:690](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L690) |
| H06 ✅ | P2 | `pre` 使用纯文本收集，隐藏的后代重新出现，`code` 等子节点的 ID 也消失。 | 保留内联树和预格式空白，并对后代采用统一的可见性与安全规则。 [render_html.py:666](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L666) |
| H07 ✅ | P2 | 合法 `data:` 图片被当作未找到的归档文件并换成占位文字。 | 解析并校验允许的内嵌媒体类型，将有效图片保留为可显示资源。 [render_html.py:598](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L598) |
| H08 ✅ | P2 | 内联 SVG 引用归档内图片，导出后仍保留原来的相对 URL，单文件缺少该图片。补上 OPF `svg` 声明后的样书通过 EPUBCheck。 | 保留 SVG/MathML 结构，对子树中的资源引用做校验、解析与内嵌。 [render_html.py:631](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L631) |
| H09 ✅ | P2 | 正文含合法 `<base href>` 时，图片仍从章节原目录查找并显示缺图。正文链接共有同一基址问题。 | 统一使用有效文档 URL 与 `base` 基址。 [render_html.py:942](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L942) |
| H10 ✅ | P2 | 图文混排的目录标签只保留已有文字，图片替代文本在中间消失。 | 按内容顺序合并文字与可用替代文本。 [render_html.py:723](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L723) · [导航处理](https://www.w3.org/TR/epub-rs-33/#sec-nav) |
| H11 ✅ | P2 | `abbr@title`、`time@datetime`、脚注角色和 `aria-label` 被删，视觉文字还在，但说明、机器可读日期和无障碍关系丢失。 | 给保留的元素建立清晰的语义属性政策，安全校验 URL 和主动内容。 [render_html.py:690](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L690) |
| H12 ✅ | P2 | `body` 上的合法锚点 ID 在导出过程中消失，因为导出器只遍历其子节点。 | 保留 `html`、`body` 等被降为容器的节点 ID，并把锚点查询限制在当前书正文。 [render_html.py:944](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L944) |
| H13 ✅ | P1 | Chrome 确认来自 EPUB 的 SVG 主动内容在导出阅读器中执行。输入也通过 EPUBCheck，说明发布物合规和导出器信任隔离是两个独立要求。 | 使用面向 SVG/MathML 的安全清洗，严格限制事件属性、可执行元素和资源 URL，并隔离书籍内容与阅读器外壳。 [render_html.py:565](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L565) · [L1080](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L1080) · [脚本处理](https://www.w3.org/TR/epub-rs-33/#sec-scripted-content)
| H14 ✅ | P2 | 同一元素的 `display:none;display:block` 实际应以最后声明为准，导出器却因子串匹配删除正文。 | 若需处理 CSS 可见性，按声明级联规则计算。 [render_html.py:555](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L555) |
| H15 ✅ | P2 | 空 `alt` 的装饰性图像被填成文件名，改变无障碍语义。 | 显式保留空 `alt` 并区分缺省属性。 [render_html.py:598](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L598) |
| H16 ✅ | P2 | 标题包含 `__CHAPTERS__` 时，连续的模板字符串替换会把合法标题变成章节 JSON。 | 用一次只扫描原模板的替换，并按具体 HTML 或 JS 上下文编码。 [render_html.py:1235](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/render_html.py#L1235) |

H01 合并了同章和跨章两个探针，H06 合并了隐藏后代与内联锚点两个探针。

## 5. 验收门禁与 CLI（4 项）

| 编号 | 级别 | 实际盲区或失败 | 修复与源码 |
|---|---|---|---|
| T01 ✅ | P2 | 语料验证分别核对标签集合和目标集合。把 A、B 两个目录项的目标互换，四条断言仍全过。DOM 节点和属性同样跨章匹配，错误章节中的节点可代为通过。 | 使用按章定位的结构断言，与稳定 ID 一起校验有序的标签、目标、层级与属性。 [corpus_check.py:111](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/corpus_check.py#L111) |
| T02 ✅ | P3 | 拼错 `verify` 字段只产生空结果。例如把 `chapter_text_exact` 拼错后，调用者把它当作没有定向断言。 | manifest 校验拒绝未知 assertion 键和无有效检查的非空 `verify`。 [corpus_check.py:91](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/corpus_check.py#L91) |
| T03 ✅ | P2 | GitHub Actions 的 EPUBCheck 任务只跑 `tests/fixtures`。既有内核对账也没有执行 Python 导出器和浏览器跳转，导出语义错误因此没有门禁。 | 给导出器加入共享样书和浏览器断言，为复核样书声明输入合规预期。 [ci.yml:26](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/.github/workflows/ci.yml#L26) · [epubcheck.py:115](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/tools/epubcheck.py#L115) |
| C01 ✅ | P3 | JS 目标能运行 `epub-cli`，但它在 Node 参数列表里取 `args[1]`，读到 CLI 自己的 JS 文件。实际用普通合法 EPUB 对照运行也报 ZIP 缺 EOCD。README 按 native 介绍此 CLI。 | 明确将 CLI 限定在 native，或按后端统一用户参数的索引并补真实文件测试。 [apps/epub-cli/main.mbt:16](https://github.com/UNKN0WNi/moonread/blob/7b5c2392bc59205296160dc965a7664cc5a2c322/apps/epub-cli/main.mbt#L16) |

## 结论边界

- 两种 `refines` 等价 URL 写法在 MoonRead 元数据快捷查询中确实未关联成功。但 EPUBCheck 5.3.0 分别返回 2 条和 1 条 `RSC-005`，现有样书无法支撑“合法整书丢失语义”的判断，因此 E06 留作待核验。
- `Archive` 的文本条目数和 UTF-8 统计与原始 ZIP 条目数不同，`EntryInfo` 对后者已有文字口径。建议明确命名并让宿主区分两套统计。构造时重复重编码的性能影响尚待基准测试。
- 项目声明交付范围是解析与阅读内核。完整视觉布局、字体排印、DRM 解密、媒体播放和脚本执行属于阅读器或宿主能力，按项目声明和 Reading Systems 的条件拆开评估。字体混淆记录指错资源属于当前内核问题。 [Reading Systems 适用要求](https://www.w3.org/TR/epub-rs-33/#sec-confreq-rs)
- 尚未通过官方阅读系统全量测试套件，结果以此提交、上述输入和运行环境为准。 [W3C EPUB 测试套件](https://w3c.github.io/epub-tests/index.html)

建议第一批修复 **E01、X01、X02、H01–H04、H13**，同时给 **X12、E12、R12** 加明确的资源限制。每个修复用一份能区分正确与错误行为的样本验收。读章测试要将原始 ZIP 条目与实际可读的章节一一核对，导航测试把标签和目标成对断言，导出测试在浏览器中核对正文、锚点、资源与内容隔离。之后再按元数据、分页规则与持久化补齐其余条目。

## 本轮修复进度（在仓库中逐项打钩）

修复基准：`7b5c239` 之后的本地改动；上方表格的 56 个编号后均已加 `✅`。验收以区分「正确行为」与「原问题」的回归为准，逐组汇总如下。

| 分组 | 状态 | 验收要点 |
|---|---|---|
| X01–X12 | ✅ | 直接数字 `&#60;` 在属性中保留为字符、仅字面 `<` 替换文本触发 WFC；实体替换按词法上下文处理，属性按引用来源归一；XMLDecl/PITarget/EncName/NameChar 按 XML 1.0 产生式校验，`XMLNS:p` 不再冒充命名空间声明；DOCTYPE 头与 ATTLIST 默认值核验字符引用，首次 ATTLIST 绑定生效；strict 下默认属性错误向上传递；新增全局展开预算（超限返回可区分错误）。JS 325/325 |
| E01–E12 | ✅ | ZIP 字段统一小端、UTF-8 标志不再二次转码；解包预算在分配前核验并共用于聚合大小；`MetaRecord` 保存词表 URI 身份，schema.org 快捷查询按真实词表判定；MARC relators 全 URL 判定，landmarks 按节点自身作用域展开；`xml:lang` 逐级继承；`data:` 保留 MIME 参数、forgiving-base64 按真实字节计预算；字体媒体类型补齐别名；二进制字体按 OCF 根查原始条目，文本/二进制/字节共用名称索引与冲突政策。E06 依报告结论边界保留「待核验」，不计入 56 项 |
| R01–R13 | ✅ | DOM 原始路径与测量层统一，隐藏子树不进路径/偏移；可见性策略统一（含 `body` 与 `pre` 后代），`aria-hidden` 不删可见文字；规则链按序消费整树与实时兄弟序号；书签持久化 `anchor_offset` 并兼容旧档，ID 耗尽写明确状态；可见文本/列表序号不变式两侧统一边界与文档顺序；越界进度跳过空章按真实页数夹取；指数转 Int32 做范围与工作量检查；连续标题作为一条 keep-with-next 链不再被第二个标题的断页拆开。四端各 325/325 |
| H01–H16 | ✅ | 先定完整章节索引再按有效基址改写同章/跨章链接；合法 XHTML 走 XML 解析（CDATA/内部一般实体正确），失败才容错回退；视觉可见性与 ARIA 语义分离；列表 `reversed`、`abbr@title`、`time@datetime`、`aria-label`、脚注角色等语义属性保留；`pre` 保留内联树与隐藏后代规则；合法 `data:` 图内嵌、空 alt 保留；SVG 子树资源引用归档内解析内嵌；`<base href>` 统一生效；图文混排目录标签按序合并；`html`/`body` 锚点 ID 保留且查询限定书正文；SVG/MathML 安全清洗（去 script/on*/危险 URL）；CSS display 按级联末值判定；模板单次扫描替换、按上下文编码。`tools/test_render_html.py` 16/16，`tools/export_check.py` 30/30 |
| T01–T03、C01 | ✅ | 目录标签/目标/层级/属性改为按章定位的有序三元组断言，自检可检出互换目标与跨章顶替；manifest 校验拒绝未知断言键与空 verify；EPUBCheck 覆盖 fixtures + review-cases 两份清单（57/57 符合声明）；导出器与浏览器侧契约进入 CI；CLI 按后端统一取末位书路径，native/JS 都能打开真实 EPUB。四端 325/325，跨端输出一致，59/59 语料对账 |

**门禁实测（本地）：** `moon fmt` / `moon check --deny-warn` 零警告；native/js/wasm/wasm-gc 各 325/325；native==js==wasm-gc 逐字节一致；strict JSON 校验 231 个文件；语料 59/59、定向断言 31/31；EPUBCheck 5.3.0 对 57 本（27 自建 + 30 复核）全部符合声明；HTML 导出 16/16 回归 + 30/30 契约；native/JS CLI 均成功打开真实 EPUB 并读出标题。

**未纳入本轮：** 结论边界列出的 E06（`refines` 等价 URL，现有样书未通过 EPUBCheck，留待核验）、`Archive` 两套统计口径的统一命名与性能基准，以及官方阅读系统全量测试套件，均按报告边界保留，不在本次逐项打钩范围。
