# MoonRead EPUB 标准兼容与语义保真复审 v2

**结论：本轮修复使更多书能正常打开，但“合法文档语义不丢失”和严格 XML 良构检查仍未达到。** 上轮 58 个编号中，23 项的原问题可以关闭，35 项有可复现的残留。另外记录 3 个独立问题。35 是待验收的旧编号数，多个编号可以由同一次根因修复关闭。

审查日期为 2026-11-30。复审固定在默认分支 `main` 的 `041a149`，与上轮 `fe511a7` 相差 5 个提交，主要实现集中在 `e01747e`。范围含 EPUB 2/3 的归档和 XML、元数据、导航、渲染、分页、阅读会话、规则、独立 HTML 导出、CLI 与测试。工作树保持干净。这里的内容丢失指模型、分页或导出的实际结果，涉及原书被覆盖的路径另列于 H1。[当前源码](https://github.com/UNKN0WNi/moonread/tree/041a1492a1804fa889490d3a2ba9643c045c3e04) · [与上轮的完整差异](https://github.com/UNKN0WNi/moonread/compare/fe511a7355c24795c8182b8ac5f1c6ea9ffdcee2...041a1492a1804fa889490d3a2ba9643c045c3e04)

## 先修哪些问题

| 优先入口 | 读者或开发者实际会遇到什么 | 最短验收 |
|---|---|---|
| EPUB 2 正文、XML 实体（B14、X1、X5） | EPUB 2 正文显示一个普通比较式就能使整章打不开。另一份原始合法 EPUB 则把粗体标签印到了书页上，外层 CLI 显示零告警。 | `b14-inline-lt.epub` 能读出 `1 < 2`。`internalmarkup.epub` 的段落有一个 `strong` 子元素，正文为 `Bold`。 |
| HTML 导出（H2、H3） | 插图消失，数学分数 1/2 被改成 12，阿文章节以从左到右显示，点击图片目录找不到目标。作者确定的“保留结构的阅读导出”受直接影响。 | 在浏览器打开 `semantics.epub` 的导出物，核对 SVG、分数结构、RTL 计算方向、目录组和 `#diagram` 目标。 |
| 阅读位置（R9、B5） | 原字号重开，原来第 3 页回到第 1 页。通过书里的纸书页码表跳到第 6 页附近，也可能回到章首。一个丢失段内偏移，一个丢失独立标记与页面的关系。 | 同布局恢复第 3/17 页；`pageanchor.epub` 跳到第 6 页，`longanchor.epub` 定位段末。 |
| 归档资源（A3、N1） | 正常 CSS 开头较长的版权注释能使整张样式表静默失踪；已经成功读取的 UTF-16 OPF 经公开字节接口交给宿主后却变成无法解析的 XML。 | 检查实际取得的样式表和原始字节 SHA，同时确认预算使用 ZIP 的实际解包量。 |
| 验证与回归（T1–T3、H6） | 官方验证器包装器未把书作为输入。导出的块删光，保真检查仍返回 true。一本有意留白一章的合法书还会被 CLI 判失败。 | 直接核对官方状态和错误码；删除中段或全删要让保真检查失败；合法空章加正常正文要通过。 |

## 本次实测

| 验证对象 | 结果 |
|---|---|
| 项目测试 | MoonBit `0.1.20261126`。格式检查、四个后端的 `moon check --deny-warn`、JSON 自检均通过。native、JS、wasm、wasm-gc **各 252/252**，上轮为各 166/166。native、JS、wasm-gc 三者的仓库演示输出相同。 |
| 原生磁盘语料 | 仓库对账 **59/59**，由 27 本自建、2 本外部语料和上轮 30 本组成。新探针真实调用了章节渲染。 |
| 上轮原始 30 本 | 逐个 SHA-256 与上轮原件一致。直接用 EPUBCheck 5.3.0 检查，30 本均无 ERROR/FATAL，28 本零警告，两本 UTF-16 样本各有一条编码建议。30 本均跑完 native CLI 并成功导出 HTML。CLI 对 `br-close`、`epub3-illustration`、`mixed` 报可见内容不变式告警。输出内容另作了对照。 |
| 直接用 EPUBCheck 查仓库 59 本 | 27 本自建书有 6 本的声明与实测相反，其余 21 本一致。2 本外部语料均零错零警。59 本的逐本结果见证据包中的 repo59-epubcheck.csv。 |
| 本轮证据包 | 34 本可分发样书，包含 26 本有效问题样书、4 本有效正常对照、4 本预期违规输入。30 本有效输入均无 ERROR/FATAL，4 本负例均有错误。包内有中文索引、每本 SHA-256、官方检查记录、native CLI 输出和重点浏览器/API 观测。部分原例沿用，不能把两轮样书数直接相加。 |
| 运行层次 | 磁盘入口用原生 CLI，公开 API 通过隔离探针核对，XML 用 Expat 对照，导出页面在 Chromium 检查实际 DOM、方向与锚点。未运行完整 W3C 阅读系统套件或 SMT 证明，外置桌面应用不在此仓库。 |

**已明显改善的正常路径。** 带 BOM 或 UTF-16 的包能打开，纯图片 CBZ 从零页恢复，非线性附录能从目录主动进入，嵌套列表依原顺序编号，普通同章翻页不再整章重排。命令行导出同一文件路径时也能保护原书。这些改动应当保留。

## 上轮 58 项逐项复核

“关闭”表示上轮原问题与常用相邻入口已核对。P1 表示会丢整章、重要正文、阅读位置或让主要验证结果失真，P2 表示影响特定内容、操作或宿主接口。相同根因只在修复顺序中安排一次。代码链接全部固定在本轮提交。

### 归档和资源读取

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **A1** | 关闭 | 中文 OPF 和含字面百分号的 OPF 都能打开。双重编码对照按层解码正确。 [parse.mbt:128](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L128) |
| **A2** | 关闭 | UTF-8 BOM、UTF-16 LE/BE 的 OPF 均可打开；UTF-16 CSS 已读入。字节接口另见 N1。 [fzip_adapter.mbt:90](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/fzip_adapter.mbt#L90) |
| **A3 ✅** | 部分 · P1 | 无扩展名的原章恢复。常规 .css 以约 1.08 KiB 版权注释开头，旧版读到 1 张样式表、新版为 0；.xhtml 根前 1,025 个换行，旧版可读、新版报第一章缺失。manifest 声明 XHTML 但后缀 .jpg 也仍读不到。三书 EPUBCheck 均零错零警。依据读取角色与 manifest 解码，撤掉后缀黑名单和前 1,024 字符猜测。 [fzip_adapter.mbt:49](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/fzip_adapter.mbt#L49) · [L117](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/fzip_adapter.mbt#L117) |
| **A4 ✅** | 部分 · P2 | 原两本 雪.xhtml 均已修复。已置 UTF-8 标志的合法原名 Â£.xhtml 被再次转码成 £.xhtml，旧版能读、新版丢第一章。按原始名字字节和标志解码一次。 [fzip_adapter.mbt:137](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/fzip_adapter.mbt#L137) · [util.mbt:829](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/util/util.mbt#L829) |
| **A5** | 关闭 | 合法 ~Book/ 目录下的包与章节都能打开。 [path.mbt:25](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/util/path.mbt#L25) |
| **A6** | 关闭 | 真实两图 CBZ 从 0 页恢复为 2 页。EPUB 的图片、字体能按字节读取。 [container.mbt:103](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/container/container.mbt#L103) · [comic.mbt:100](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/comic/comic.mbt#L100) |
| **A7** | 关闭 | 显式 1,800 字节预算的原例从只给半本书改为打开失败，正常预算读到两章。总量计数的独立问题见 N1。 [zipio.mbt:92](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/zipio.mbt#L92) |
| **A8 ✅** | 部分 · P2 | 错误 MIME 值有提示；第一物理条目是图片、第二个才是 mimetype 时，原样例仍报“首位”，两层告警均空。正确 MIME 串末尾多一个换行也被接受。检查首个本地 ZIP 头、存储方式、extra 及精确字节串。 [zipio.mbt:133](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/zipio.mbt#L133) · [container.mbt:160](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/container/container.mbt#L160) |
| **A9** | 关闭 | 只混淆字体的书仍能阅读，整本书不再被标为加密，宿主能查到受影响字体。 [parse.mbt:1892](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1892) |

### XML 良构与语义

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **X1 ✅** | 部分 · P1 | 属性直接写 `&lt;` 或数字引用已修。属性经合法实体 compare 间接表示 `1 &lt; 2` 时，Expat 得到 `1 < 2`，内核拒绝整章。检查词法阶段的裸小于号，保留预定义引用的来源。 [xml.mbt:1974](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1974) · [L2042](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L2042) |
| **X2** | 关闭 | xmlns:full-path 和外来 z:href 不再遮盖无命名空间的普通属性。其余命名空间问题分别归 X8、B8。 [xml.mbt:2286](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L2286) |
| **X3** | 关闭 | 上一轮正反例已反转归位。声明间的合法参数实体读出书名 Moon，声明内的非法引用在 strict 被拒。当声明靠数字引用生成时仍读错，归 X5 的同一实体构造缺陷。 [xml.mbt:644](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L644) · [L748](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L748) |
| **X4 ✅** | 部分 · P1 | 旧例带空格的 br 结束标签已修。有合法注释的 `<br><!--source--></br>` 在 strict XML 可读，真实章节却因固定走宽松解析而失败。nav/NCX 也各自固定选择宽松。共享严格优先的文档解析入口，恢复时保留原诊断。 [core.mbt:370](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L370) · [xml.mbt:1263](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1263) · [parse.mbt:1411](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1411) · [L1623](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1623) |
| **X5 ✅** | 部分 · P1 | 原 internalmarkup.epub 未变。一般实体用数字引用生成 strong 标签，新版仍显示字面标签，DOM 子元素为 0；新增单测换成了本来就能解析的字面标签。参数实体生成声明时也会将书名读成字面的 `&title;`。元素内 PI 已保留，根前后的 PI 仍被跳过。按 XML 实体值构造顺序处理字符引用。 [xml.mbt:749](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L749) · [L1853](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1853) · [xml_test.mbt:1095](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml_test.mbt#L1095) |
| **X6 ✅** | 部分 · P2 | 正文行尾、直接属性与普通默认属性已修。默认 CDATA 属性或通过实体引入的属性值含字面换行，参考为 one two，新版仍给出中间带换行的字符串。直接、默认、替换属性共用同一归一规则。 [xml.mbt:911](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L911) · [L1944](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1944) |
| **X7 ✅** | 部分 · P2 | 旧组中不合法首字符、重复 DOCTYPE、越界字符引用等均已拦截。OPF 的 XML 声明改成缺 version 的 `<?xml?>`，EPUBCheck 报 FATAL，内核默认入口仍称验证通过且零告警，strict 也接受该声明及空 DOCTYPE。前言按产生式消费。 [xml.mbt:330](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L330) · [L407](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L407) |
| **X8 ✅** | 部分 · P2 | 未绑定前缀和重复展开名已拦截。strict 仍接收 `<:p/>` 或已绑定前缀下的 `<q:2thing/>`。将 container 根命名空间换成无关 URI，EPUBCheck 报 RSC-003，内核完整打开且零警告。OCF、NCX 仍有只按 local name 寻后代的查询。统一按大小写精确的展开名、预期层级匹配。 [xml.mbt:1085](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1085) · [L2220](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L2220) · [parse.mbt:108](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L108) · [L1626](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1626) |
| **X9** | 关闭 | 原超 32 字符的长实体名在属性、正文与参数实体路径可展开。 [xml.mbt:1838](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1838) |

### 包文档、导航及资源模型

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **B1** | 关闭 | 目录点击 `linear=no` 附录能打开正确内容，常规章节列表仍只列主线；查询不再伪造“第二章”。 [core.mbt:171](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L171) · [L303](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L303) |
| **B2 ✅** | 部分 · P2 | 纯图片目录标签、目录型 base 已修。文件型 base 为 Text/ch.xhtml 时，#entry 误落 nav.xhtml，appendix.xhtml 被拼到 ch.xhtml/appendix.xhtml。图文混排 Plate [图 alt=XII]. Illustration 会丢 XII。统一用完整基准 URL，并按内容顺序合并标签文字和替代文本。 [parse.mbt:1495](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1495) · [L1553](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1553) · [xml.mbt:2383](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L2383) |
| **B3** | 关闭 | properties 中制表符或换行字符引用不再使原书目录消失。 [parse.mbt:1372](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1372) |
| **B4 ✅** | 部分 · P2 | page-list、landmarks 和 NCX 辅助列表已可查询。landmarks 的链接自身丢 bodymatter 用途；NCX 同一条目的英法两个标签只留下第一个，语言也丢失。节点模型保留用途和带语言的标签。 [parse.mbt:1560](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1560) · [L1710](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L1710) · [model.mbt:402](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/model.mbt#L402) |
| **B5 ✅** | 部分 · P1 | EPUB 2 guide 的不同片段、普通标题锚点已修。第 6 页标题前的标准空 pagebreak，page_of_anchor 返回 -1，open_target 回第 1 页；若标记位于一个跨 3 页段落的末尾，也落到该段第 1 页。为锚点记录文档位置及块内偏移。 [core.mbt:241](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L241) · [L283](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L283) · [L310](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L310) |
| **B6** | 关闭 | 双 NCX 的实际目录与 ncx_path() 一致。坏 nav 无 toc、有可用 NCX 时能正确回退。 [open.mbt:144](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/open.mbt#L144) · [model.mbt:757](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/model.mbt#L757) |
| **B7** | 关闭 | EPUB 2 旧式元数据包装恢复书名及语言。DTBook 原样书从 0 章恢复为 1 章，公开章节接口读到正文。 [parse.mbt:442](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L442) |
| **B8 ✅** | 部分 · P2 | 多语列表和作者 ID 已保留。EPUB 2 只将 OPF 命名空间前缀从 opf 换为 o，角色及排序名便一同丢失。EPUB 3 的 package dir=rtl 也未传给元数据，记录方向为空。前者按 URI 取属性，后者按继承求值。 [parse.mbt:442](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L442) · [L454](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L454) · [L752](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L752) |
| **B9 ✅** | 部分 · P2 | 无 scheme 与简单小写 MARC 别名恢复。合法 `M:relators`，或 XML 同名命名空间与 EPUB 词汇前缀共存时，插画师仍回到默认作者。保留大小写，按 EPUB 词汇映射展开。 [parse.mbt:264](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L264) · [L681](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L681) |
| **B10 ✅** | 部分 · P2 | 书系、普通无障碍元数据、media-overlay 等已入模。等价前缀 sc:accessibilitySummary 的快捷查询返回空，通用记录又丢属性值的原始大小写。关联记录 hreflang=de，包语言 en，输出只剩 en。保留属性词的准确标识及目标语言。 [parse.mbt:722](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L722) · [L742](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L742) · [model.mbt:106](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/model.mbt#L106) · [L264](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/model.mbt#L264) |
| **B11** | 关闭 | 未声明封面的温度图不再被当成封面；推测缩略图有独立字段。版本选择及 EPUB 2 modified 原误报也修好。 [parse.mbt:850](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L850) |
| **B12 ✅** | 部分 · P2 | 远程字体的空路径等原例已修。通过公开资源接口读内嵌二进制，`%FF` 和 `%25FF` 两种不同源字节得到完全一样的 Inline 返回值；QQ== 和 QQ%3D%3D 本应同为 1 字节，后者在 1 字节限额下被报成 6 字节。先解为字节，再核对长度。影响使用该 API 的宿主。 [resource.mbt:258](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/resource/resource.mbt#L258) · [L284](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/resource/resource.mbt#L284) |
| **B13** | 关闭 | 同书先列章节时间 2001、后列全书时间 2024，现正确选中 2024；章节时间仍可查。 [parse.mbt:742](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/epub/parse.mbt#L742) |
| **B14 ✅** | 部分 · P1 | EPUB 2 老书的 Café © 2008 已正确显示。给同一 XHTML 1.1 正文加 `1 &lt; 2`，官方检查零错零警，native 却报 lt 替换文本解析失败，整章消失。新词表将内置实体也当作一般标记实体分派。优先处理 XML 预定义引用。 [xhtml_entities.mbt:162](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xhtml_entities.mbt#L162) · [xml.mbt:486](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L486) · [L1853](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/xml/xml.mbt#L1853) |

### 渲染、分页与阅读会话

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **R1 ✅** | 部分 · P1 | 只有 rect 的 SVG 从零页恢复。原例 `<p><a><img alt="diagram"/></a></p>` 仍生成空文本块，通过保真检查；一个画布里三个图元还可拆成三个分页块。段中图片也要保留可回查的图像节点，整张 SVG 共享画布。 [render.mbt:238](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L238) · [L495](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L495) · [L613](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L613) |
| **R2 ✅** | 部分 · P1 | 顶层 hidden/script/template 已修。段内 hidden span、隐藏 li、命中 Hide 的段落仍进入测量。相反，仅 `aria-hidden=true` 的可见文字被删。统一视觉可见性判断，并保留原 DOM 位置供锚点和规则使用。 [render.mbt:116](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L116) · [L262](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L262) · [L452](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L452) · [apply.mbt:571](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L571) |
| **R3** | 关闭 | 嵌套列表原例严格按 A、B、C、D 排列，外层编号 7、3 正确；续文保留原位置。 [render.mbt:332](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L332) · [L423](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L423) |
| **R4 ✅** | 部分 · P2 | 普通段的源文件换行和 br 已区分。列表项内 br 的上轮原例仍为 fivesix；混排行内容器会把 Hello、reader、today 分成三个块。合法私用字符 U+E000 会被当硬换行。将文本、换行与行内元素作为不同输入处理。 [render.mbt:252](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L252) · [L332](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L332) · [L613](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L613) · [L669](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L669) |
| **R5 ✅** | 部分 · P2 | 表格两行高度和图片与图注同块已修。2×2 表格进入块文本后仍成 Cost20Tax3，宿主无法在该文本中区分单元格，原 DOM 保留了边界。 [render.mbt:535](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L535) · [L558](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L558) |
| **R6 ✅** | 部分 · P2 | 原两个短段都能正确移页。10 行页已占 9 行，下一段 12 行，孤寡阈值均为 2，却切成 1+9+2；另起一页便可分 10+2。非空页无合法切点先换页。 [paginate.mbt:527](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginate/paginate.mbt#L527) |
| **R7** | 关闭 | 无 h1 合法样书在 chapter_title、ChapterPages.title、CLI 均显示 Read。现存两份标题优先级可合并。 [core.mbt:116](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L116) · [L406](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L406) · [L466](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L466) |
| **R8 ✅** | 部分 · P2 | 新存档使用 OPF 指定的主 ID，不同书会被拒。旧版为同一原书保存的第一项辅助 ID，升级后会被当成另一本书，读者不能恢复进度。迁移时用已有馆藏记录核对并更新旧键。 [core.mbt:691](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L691) |
| **R9 ✅** | 部分 · P1 | 零页或渲染失败已能拒绝。长段分 17 页，在第 3 页保存，同一内容、同一字号重开退回第 1 页。每页只有同一段落路径，没有块内位置。旧无锚点存档重排仍会误标 Exact，截到末章时实有 7 页可记成 1 页。 [core.mbt:283](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L283) · [L670](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L670) · [L730](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L730) · [paginator.mbt:286](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginator/paginator.mbt#L286) · [L313](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginator/paginator.mbt#L313) |
| **R10** | 关闭 | 三章各一页时，step(+2) 与 step(-2) 可跨足两章，第一屏显示“第 1 章 第 1 页”。 [core.mbt:564](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L564) · [paginator.mbt:349](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginator/paginator.mbt#L349) |
| **R11** | 关闭 | 正常长章翻页复用缓存，两次 step 命中两次、新分页 0 次；字符串构造热路径已改。更改配置时的缓存正确性另见 N2。 [core.mbt:532](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L532) |

### 用户规则、配置与书签

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **U1 ✅** | 部分 · P2 | 原 `[role=note]`、通配、含空格引号值都工作，错误尾部组合符会拒。等价的 `[role = note]` 载入成功，匹配现有 role=note 元素却为 0。解析运算符两侧可选空白。 [load.mbt:650](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/load.mbt#L650) · [apply.mbt:104](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L104) |
| **U2** | 关闭 | 两个等值兄弟的 first-child、last-child 各命中一次，:root 命中一次。 [apply.mbt:148](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L148) · [L173](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L173) |
| **U3 ✅** | 部分 · P2 | 同一段的 A→B 再删除 B 已修。先删广告再匹配新的首个段落，或者先给 section 加注记再匹配其后代，两种第二条规则都看不到整棵树更新后的状态。按规则次序消费上一步输出。 [apply.mbt:306](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L306) · [L331](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L331) |
| **U4 ✅** | 部分 · P2 | 一层兄弟删除、section 断页原例已修。body 与内部 section 各删除一条广告后，要求 Target 后断页，仍实际断在 Other。换算中把已位移父路径当作原父路径，影响下一层兄弟。 [apply.mbt:388](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L388) · [L443](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L443) · [L485](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L485) · [render.mbt:839](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L839) |
| **U5** | 关闭 | 删除最大书签 ID 后新增不会复用，旧档未存 next_id 可继续新增，重复 ID 导入会失败。 [bookmark.mbt:43](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/bookmark/bookmark.mbt#L43) · [L243](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/bookmark/bookmark.mbt#L243) · [L374](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/bookmark/bookmark.mbt#L374) |
| **U6 ✅** | 部分 · P2 | 错根类型、重复字段、重复规则 ID、大整数已拦截。严格 API 仍接受仓库 schema 禁止的空 redirect.target，且实际把有效链接改为空；find、label、font_family、data_dir 也有同类缺口。复用符合字段约束的非空串读取逻辑。 [load.mbt:321](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/load.mbt#L321) · [config.mbt:462](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/config/config.mbt#L462) · [apply.mbt:597](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/rules/apply.mbt#L597) |

### HTML 导出与原生 CLI

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **H1 ✅** | 部分 · P2 | 命令行同路径与硬链接均拒绝，原书 SHA 不变。直接复用 Python 模块的 render(path,path) 仍成功覆盖原 EPUB，已在一次性副本复现。把同文件检查下沉到实际写盘函数，保留原子替换。 [render_html.py:1160](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1160) · [L1195](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1195) · [L1218](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1218) |
| **H2 ✅** | 部分 · P1 | 原 mixed 的段落、列表、表格、小标题恢复。浏览器中，合法内联 SVG 消失、MathML 分数 1/2 成了 12、阿文章节实际方向为 LTR；列表编号、表头跨列、内文语言均丢失。使用 XHTML 命名空间前缀的合法章把 head/title 混进正文，各段拼成一串。独立导出应按 XML 树、命名空间及语义属性生成页面。 [render_html.py:492](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L492) · [L547](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L547) · [L575](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L575) · [L624](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L624) · [L657](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L657) · [L893](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L893) · [L1035](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1035) |
| **H3 ✅** | 部分 · P1 | 普通 EPUB 3 nav、NCX、正文标题 id 跳转已修。图片自身 id 在导出时消失，点击图片目录无目标；合法无链接分组也从侧栏消失；nav 自己位于 spine 时指向本文件 #local 的目录项被过滤。保留核心元素 ID、分组及文档 URL。 [render_html.py:575](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L575) · [L709](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L709) · [L1035](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1035) · [L1059](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1059) |
| **H4** | 关闭 | 默认包按 container 选择，NCX 不再混为正文，fallback 实际选中 XHTML。顺读是否含非线性项与其文档的差异见下方产品口径。 [render_html.py:405](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L405) · [L824](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L824) |
| **H5** | 关闭 | 原百分号路径、点段、UTF-16 OPF/SVG 均能导出，零章书在生成前失败。部分缺章的容错有独立索引问题，见 N3。 [render_html.py:73](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L73) · [L844](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L844) · [L1114](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1114) |
| **H6 ✅** | 部分 · P1 | 缺章现在以非零退出。有意留白的合法第一章加正常第二章，EPUBCheck 零错零警，CLI 读完第二章仍退出 1；第一章只加一个空 div 却退出 0。反向测试中仓库零章负例反而以 0 退出，书级告警还可能被摘要计为 0。分清合法空白、读取失败和无可读 spine。 [main.mbt:70](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/apps/epub-cli/main.mbt#L70) · [L106](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/apps/epub-cli/main.mbt#L106) · [L125](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/apps/epub-cli/main.mbt#L125) |

### 测试与验证

| 编号 | 结论 | 已修行为、剩余影响与处理位置 |
|---|---|---|
| **T1 ✅** | 部分 · P1 | 部分旧错书已纠正，官方实测仍有 6/27 本的正负标签相反。项目调用官方验证器的参数也有误；完整错误码与修复顺序见下节。 [epubcheck.py:53](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/epubcheck.py#L53) · [L76](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/epubcheck.py#L76) · [L127](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/epubcheck.py#L127) · [gen_fixtures.py:294](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/gen_fixtures.py#L294) |
| **T2 ✅** | 部分 · P1 | 59 本现在逐章检查失败、空页和总页数。但原 internalmarkup.epub 断言没有正文与节点，显示标签字面量也会过。30 个复核样本均未断言章节内容或目录目标。缺失的指定语料目录还会被过滤；负例没有断言 open_error。按各样本本来要验证的结果补一条可区分对错的断言。 [main.mbt:98](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/probe/main.mbt#L98) · [corpus_check.py:102](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/corpus_check.py#L102) · [L154](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/corpus_check.py#L154) · [manifest.json:239](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tests/review-cases/manifest.json#L239) |
| **T3 ✅** | 部分 · P1 | 分页已能发现原等高块 A、B 被换成 A、A。正文检查中，三段 First/Middle/Last 去掉中段返回 true，删光所有输出块仍为 true；直接图片含 alt、普通 br 又能误报。当前算法只要求输出可在源中按序找到。改为核对期望的完整有序内容，为生成的列表编号和替代文本明确建模。 [render.mbt:926](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/render/render.mbt#L926) · [paginate.mbt:653](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginate/paginate.mbt#L653) · [L756](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/paginate/paginate.mbt#L756) |

## 三个独立问题

| 编号 | 实测影响 | 建议改动 |
|---|---|---|
| **N1 · P2 ✅** 归档字节被改写 | EPUB 通过标准检查。UTF-16 OPF 的原始 1,740 字节以 `FF FE` 开头，`archive.read_bytes()` 实际返回 873 字节的 UTF-8 内容，内部声明仍写 UTF-16，重新输入 Expat 立即报编码不符。整书实际解包 3,115 字节，`ZipReport` 报 2,248；设置 2,500 字节预算仍可成功打开。 | 原始字节只存一份，解码后的字符串单独缓存。字节读取、资源枚举和预算直接引用同一归档条目。A2 的“能打开”和 A7 的“不再返回半本书”都应保留。[归档适配](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/zipio/zipio.mbt#L38) · [字节读取](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/container/container.mbt#L103) |
| **N2 ✅ · P2** 切换字号命中旧页数 | 宿主用公开的 `Book::{..book, config: larger}` 从 12 pt 调到 24 pt，旧配置 17 页，`pages_in_chapter` 仍回 17，实际重排得到 70。复制出的两个 Book 共享缓存；重新打开书不触发。 | 把布局输入纳入缓存有效性判断，或让公开的布局更新入口生成独立缓存。保留 R11 已修好的同章翻页优化。[Book 配置与缓存](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L24) · [命中条件](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/src/core/core.mbt#L532) |
| **N3 ✅ · P2** 导出部分缺章的书时目录会错位 | 从两章书中删掉第一章的资源。导出器告警后得到一章真实正文；侧栏“第一章”却显示第二章，点击“第二章”被越界检查拦住。输入是刻意损坏的书，影响软件已经选择继续导出的容错路径。 | 在成功加入导出章节时同步建立最终路径与索引，让侧栏和章间链接使用同一份映射。[章节输出](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L844) · [目录映射](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/render_html.py#L1115) |

## 27 本自建语料的官方结果

判定采用项目对有效书的口径，即没有 ERROR/FATAL。警告单独计。16 本标 valid，实际 12 本符合、4 本有错误；11 本标 invalid，实际 9 本有错误、2 本无错误。故意损坏的书本身有测试价值，应该写清预期错误。

| 仓库标记 | 样本 | EPUBCheck 5.3.0 实测 |
|---|---|---|
| valid | semantic-nav-multivalue、semantic-nav-prefix | 各 1 个 RSC-005。landmarks 内链接缺少必需的 epub:type。 |
| valid | semantic-scheme-substring | OPF-028、RSC-005。scheme 值及前缀不合法。 |
| valid | semantic-namespace-foreign | 5 条 ERROR，涉及 RSC-005、OPF-049。外来元素所处位置和 spine 引用均被拒。作为宽松读取测试应按负例标记。 |
| invalid | entity-title、internal-entities | 两本均无 ERROR/FATAL，各只有 1 条 UUID 警告。生成器将“OPF 带 DOCTYPE”写成否决理由；EPUB 3.3 在约束范围内允许文档类型声明。 |
| 其余 21 本 | 12 本正例、9 本负例 | 与各自预期一致。上轮的 NCX spine、fallback 图片、日期、缺 CSS 等若干夹具已修正。 |

**包装器错误可以独立复现。** 原版 `tools/epubcheck.py --require` 指向官方 5.3.0 JAR，对单本有效夹具执行后得到 `No file specified in the arguments`，对账 0/1。它把 EPUB 路径放在 `--json` 后，官方程序将其当作报告输出名。即使修正参数，包装器仍按小写 `id` 读官方的 `ID`，并漏计仅有 FATAL 的负例。GitHub Actions 的语料任务运行内核对账，未调用该官方校验。先将输入与 JSON 输出分开、同时处理 ERROR/FATAL，再跑全套并更新生成器及 manifest。[包装器](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/epubcheck.py#L53) · [夹具标签来源](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/tools/gen_fixtures.py#L294) · [CI](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/.github/workflows/ci.yml#L26) · [EPUB 的 XML 约束](https://www.w3.org/TR/epub-33/#sec-xml-constraints)

## 维护判断与下一轮验收

**下一位开发者目前很难只改一处就改对。** 最明显的证据有三组。资源在 ZIP 层先按扩展名和开头猜是文本还是二进制，manifest 随后才提供权威类型，公开字节 API 又会把文本重新编码。视觉可见性在普通段、列表和 Python 导出分别判断，同一本书可以同时漏掉可见内容、保留隐藏内容。阅读位置在 DOM、块和分页片段间只保存段落路径，修好有标题的锚点之后，同段后续页面和空锚点仍会回到开头。它们值得分别统一入口。

1. **先让验收能反映读者看到的结果。** 定向样本各保留一个决定性的断言，例如 `strong` 节点、图的 ID、导航目标及页号。再用“删中段”“删光输出”两条负例检验断言本身。按书统计通过数，同时保留失败字段数。原来的 59 本继续用于整书打开与分页冒烟测试。
2. **先修正在吞章的资源和 XML 入口。** 统一归档字节与角色解码。让正文、nav、NCX 使用一致的严格优先策略，分清预定义实体、一般实体和属性归一阶段。回归同时包含“同一比较式的直接/间接写法”和“数字生成标签/字面标签”两组，避免再修成拼写特判。
3. **用同一份位置记录服务页码跳转和进度恢复。** 保存文档节点与块内偏移，并能映射至重排后的具体分页片段。独立空锚点按文档顺序定位；布局没变时还要通过第 3/17 页的原位恢复。旧书键迁移应与新书身份判定分开。
4. **让导出和内核共享验收样书。** Python 工具可以继续独立运行；给它与 MoonBit 同一套内容、方向、图片、目录和合法前缀的预期。渲染规则依最终节点和作者顺序生效，减少为每种嵌套分别补分支。

**项目口径。** 仓库已明确选择保留结构的 HTML、只认声明的封面、公开辅助导航。B11 在这个口径下可关闭。H2/H3、B4 仍有对应的实际丢失。HTML 导出器文件头称按 linear 选择，实际会让 `linear=no` 附录进入“下一章”；阅读系统可以选择如何呈现辅助内容，项目需明确这个按钮的顺读策略。严格程度及“合法文档语义不丢失”的文档表述也应与复现表一致。另纠正 v1 的一个例子：EPUB 3 对 metadata 元素允许的属性有限，不能把 `metadata@xml:lang` 当作有效正例；本轮 B8 使用有效的 `package@dir` 和 EPUB 2 OPF 属性前缀证明实际残留。[项目已确定的范围](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/docs/audit/MoonRead_EPUB_Audit_v1.md#L166) · [符合性说明](https://github.com/UNKN0WNi/moonread/blob/041a1492a1804fa889490d3a2ba9643c045c3e04/docs/EPUB-CONFORMANCE.md#L48) · [EPUB Reading Systems 3.3](https://www.w3.org/TR/epub-rs-33/)

复核依据包括 [EPUB 3.3](https://www.w3.org/TR/epub-33/)、[EPUB 2 OPF](https://idpf.org/epub/20/spec/OPF_2.0.1_draft.htm)、[XML 1.0 实体替换](https://www.w3.org/TR/xml/#intern-replacement)、[XML 命名空间](https://www.w3.org/TR/xml-names/)、[ARIA 的视觉与辅助技术语义](https://www.w3.org/TR/wai-aria-1.2/#aria-hidden)、[data URL 处理规则](https://fetch.spec.whatwg.org/#data-url-processor) 和 [EPUBCheck](https://www.w3.org/publishing/epubcheck/)。

## 本轮处理进度（在仓库中逐项打钩）

修复基准：本机 `041a149` 之后的改动。已修条目在上方表格的编号后加 `✅`，此处汇总验收。

| 条目 | 状态 | 验收 |
|---|---|---|
| T1 | ✅ | 包装器改为 `--json - <书>`，ERROR/FATAL 都计入；27 本自建书按实测重标（17 valid / 10 invalid）并回填 `check.codes`；官方 EPUBCheck 5.3.0 实测 **27/27 符合声明**；GitHub Actions 新增固定版本 + SHA256 的 conformance job |
| X1/X5/X6/B14/X4 | ✅ | 字符引用与一般实体的来源分开：预定义实体给字符、`&#60;` 给标记；属性 WFC 只拦会产生标记的 `<`；替换文本按 §3.3.3 归一；XHTML DTD 词表同名项不再当一般实体；正文/nav/NCX 统一 strict-first 并把降级诊断变成告警 |
| X7/X8 | ✅ | XMLDecl 按产生式校验（缺 version、空 DOCTYPE 被 strict 拒）；QName 两段 NCName 校验；OCF/NCX 根与标准词汇按展开名匹配 |
| A3/A4/A8/N1 | ✅ | 文本判定只看字节（NUL / 可解码性），去掉后缀黑名单与开头 1 KiB 猜测；名字按 ZIP 标志位 11 解码一次；mimetype 查首个本地头、STORED 与精确字节；`Archive` 保留每个条目的原始字节，预算按真实解包量计。新增 3 项回归测试，59/59 语料仍对账通过 |
| R1/R2/R4/R5/R6 | ✅ | 行内图片替代文字与 SVG 画布整体进入块模型；`aria-hidden` 不再删可见文字、hidden 子树在列表/文本里统一排除；`br` 的占位符改用 XML 不允许的 U+FFFF，合法 U+E000 原样保留；表格单元格给边界；当前页无合法孤寡切点时整块移到下一页再切。新增 5 项回归测试，native 271/271 |
| H1/H6 | ✅ | 同文件检查下沉到 render() 写盘前，库调用与 CLI 都拒绝覆盖原书；CLI 区分合法留白（0 页章但全书有页）、读取失败与空 spine，书级告警计入摘要。实测：留白章+正常章退出 0，空 spine 退出 1 |
| H2/H3/N3 | ✅ | 内联 SVG/MathML 子树原样保真；带前缀 XHTML 按本地名识别；章节 lang/dir 落到阅读容器；列表 start/value、表头 colspan、xml:lang 保留。图片 id 与无链接分组进入导出侧栏；缺章时章节路径表与实际导出同步，目录索引不再错位。端到端导出检查通过 |
| U1/U3 | ✅ | 属性选择器运算符两侧空白被忽略；规则改为父级先施加、后代再重建，后一条规则能看到前一条对整棵树的改写（含祖先注记），并用实时兄弟序号判定 first/last-child。新增 3 项回归测试 |
| U4/U6 | ✅ | 路径换算查被删兄弟时用原始父路径，嵌套删除后断页仍落 Target；新增共享的非空串读取，schema 标 minLength:1 的 find/label/target/selector/font_family/data_dir 全部拒绝空串，运行时空 target 也不改链接。新增 3 项回归测试 |
| B2/B4 | ✅ | nav 的 base href 区分文件型与目录型：纯锚点指向文件基址、相对链接按其目录解析；图文混排标签按内容顺序合并文字与 img alt。landmarks 链接自身的 epub:type 保为 purpose；NCX 多条 navLabel 连同 xml:lang 继承链全部保留。新增 3 项回归测试 |
| B5 | ✅ | 空 pagebreak 标记按文档顺序取后续块；DOM 锚点计算块内字符偏移，按片段高度占比映射到正确页（跨页段末落末页）。新增 2 项回归测试 |
| B8/B9/B10 | ✅ | EPUB2 限定属性按命名空间 URI 识别（前缀改名不丢 role/file-as）；package@dir 沿继承链进入 DC 与 meta；scheme 保留前缀大小写，EPUB prefix 优先于同名 XML 命名空间；sc:/schema: 等价别名命中快捷查询，通用记录保留原值大小写，link 的 hreflang 独立保留。新增 3 项回归测试 |
| R8/R9 | ✅ | 旧辅助标识书键可核对迁移；进度新增 anchor_offset（旧档缺省 0），跨页段落按块内偏移恢复原页；章序号越界时末章写真实页数而非 1。新增 4 项回归测试 |
| T2 | ✅ | 探针导出每章可见文字、DOM 节点/属性、目录标签与真实目标、修改时间与打开错误；30 本复核样本各写一条可区分对错的定向断言，负例断言 open_error。缺失的显式语料目录不再被静默过滤，按书统计通过数并保留失败字段数；自检用「删中段 / 删光输出 / 丢节点 / 空错误」四条负例证明断言本身有效。59/59 对账，31/31 定向断言通过 |
| T3 | ✅ | 可见文字不变式改为**完整有序内容**核对：删中段、删光输出、错序、等高替换全部失败；图片 alt 与 br/pre 换行显式建模，列表序号按 start/value/reversed 从 DOM 独立重算比对。新增 3 项回归测试，native 293/293 |
| N2 | ✅ | 页数缓存连同配置/后端/规则一起记入 PageHint，结构体更新改字号后旧页数失效；新增 `with_config()` 给出独立缓存，保留 R11 的同章命中优化。新增 2 项回归测试，native 295/295 |
| B12 | ✅ | `data:` 载荷先解到字节：`percent_decode_bytes()` 保留非 UTF-8 源字节，二进制载荷用可逆的 `%XX` 规范串回传、文本载荷转义 `%`，两者单射不碰撞（原 `%FF`/`%25FF` 折叠）；base64 先百分号解码再按真实解码字节数计预算（`QQ%3D%3D` 与 `QQ==` 同得 1 字节）。新增 3 项回归测试，native 273/273 |
