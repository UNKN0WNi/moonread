# MoonRead 审查报告（2026-12-04）逐项修复清单

- 报告：`MoonRead_EPUB_Audit_Report.md`（28 项）
- 基线提交：`ec0659c`（改动均未提交，`git commit` / `git push` 留给维护者）
- 修复方式：按报告优先级逐项改源码，改完一项勾一项。
- **验证状态（2026-12-06 已由维护者实跑并修复回归）**：见文末「验证与回归修复记录」。四端 `moon check --deny-warn` + `moon test` 各 335/335，59/59 语料对账、31/31 定向断言、跨端一致、Python 门禁全通过。期间修复了 6 处由本批改动引入的回归。

## 2026-12-06 补修：EPUB-02 与 8 项部分修复的未覆盖子项

- 全部 28 项已闭合，`[x]` 28 / `[~]` 0 / `[ ]` 0。
- 补修明细见下文各项；验证结果见文末「剩余子项补修验证记录（2026-12-06）」。

## 状态图例与统计

- `[x]` 已按报告修复
- `[~]` 部分修复（列出未覆盖子项与原因）
- `[ ]` 未修复

合计 28 项：`[x]` 28 项、`[~]` 0 项、`[ ]` 0 项。

## P1 立即修复

- [x] **XML-01** 预定义实体优先于 XHTML 词表（`src/xml/xml.mbt`）
  - `resolve_entity` 先处理 `lt/gt/amp/quot/apos` 与 `#` 字符引用，再查实体表；`decode_entities_in` 对预定义引用跳过 `replacement_has_markup_lt` 的 WFC 判断。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-02** XML 1.0 §4.5 声明期构造实体替换文本（`src/xml/xml.mbt`）
  - 新增 `construct_replacement_text(raw, lenient)`：声明期把字符引用展开一次、保留一般实体引用；`prepare_replacement_markup` 不再把数字引用改写成字面标记。
  - 风险：实体值里的属性值若写 `&#60;`，strict 下按规范报 AttValue 错误（规范如此，非回归）。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **REN-01** `expected_visible_text` 的 `BLOCK_MARK` 只加在块级/列表元素后（`src/render/render.mbt`）
  - 重写为 `is_leaf_block_element` / `leaf_expected_text` / `expected_list_text` / `expected_list_item_text`，与度量侧同构，仅块级/列表/叶子块处插标记。
  - 验证：`moon test -p moonread/moonread/src/render`
- [x] **REN-02** `collect_list` / `emit_list_item` 的 DOM 路径索引（`src/render/render.mbt`）
  - 隐藏 `li` 也消耗 `idx`；嵌套列表路径改用真实元素子序号 `child_idx`。
  - 验证：`moon test -p moonread/moonread/src/render`
- [x] **EPUB-01** `with_ops_prefixes` 逐字匹配 + `collect_navs` XHTML 命名空间守卫（`src/epub/parse.mbt`）
  - `xmlns:` 逐字匹配、URI 大小写敏感；`collect_navs` 改用 `@xml.element_is(el, "nav", @xml.XHTML_NS)`（无命名空间的历史语料仍兼容）。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **EXP-01** 导出器 `<a href>` 控制字符剥离 + 协议白名单、SVG `<style>` / MathML `<annotation-xml>` 拦截（`tools/render_html.py`）
  - 新增 `_strip_url_control_chars` / `_url_scheme` / `_is_safe_data_type` / `_safe_nav_href`；`<a href>` 只放行 `#`、相对路径、http/https/mailto，不安全降级 `href="#"` 且不交给 `rewrite_link`；`_safe_url` 复用清洗并拒绝 `data:image/svg+xml`；`_SVG_ACTIVE` 加入 `style`、`annotation-xml`。
  - 验证（已实跑）：`python tools/test_render_html.py`

## P2 XML 良构收紧

- [x] **XML-03** `scan_subset` 不再静默跳过非法文本与未知声明
  - fall-through 在 strict 下对非空白字符报错（新增 `valid_entity_name`）。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-04** `skip_doctype` 校验 `]`→`>` 尾部与多个 `[...]`
  - 新增 `seen_subset`：第二个 `[` / 子集内 `[` 在 strict 报错；`]` 与 `>` 之间只允许空白。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-05** `validate_xml_decl` 拒绝 `standalone` 后的第 3 个伪属性、伪属性名首字符
  - 伪属性名首字符须 `is_name_start_char`；`standalone` 之后拒绝更多伪属性。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-06** 子集注释/PI/`<!ENTITY>`/`<!ATTLIST>`/DeclSep 良构性
  - 注释体内 `--` 与未闭合、PI 未闭合与 `valid_pi_target`、`<!ENTITY` 关键字后 / `%` 后 / 名称后必需空白 + NCName 实体名、DeclSep `%name;` 首字符、`validate_replacement_refs` 拒绝裸 `&`/裸 `%`、`parse_attlist` 名称首字符与字段间空白。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-07** PITarget 禁 `:`、`xml:lang` 优先、`xml:id`
  - `valid_pi_target` 拒绝 `:`；`attr_ci` 中 `lang` 查询优先 `xml:lang`；`plain_attr` 只查无前缀 `id`，不混用 `xml:id`。
  - 补修：`tag_is` / `attr_ci` / `element_is` / `plain_attr` 已改为大小写敏感且按展开名判定；`element_is` 不再让无命名空间元素命中带 URI 的词汇。新增 `tag_is_forgiving` / `attr_ci_forgiving` / `element_is_legacy` 三个显式兼容入口，仅用于已知脏语料路径；新增 `xml_id` / `find_by_xml_id` 独立访问器。
  - 验证：`moon test -p moonread/moonread/src/xml`
- [x] **XML-08** `is_xml_space` 去 `\u{0c}`、`collapse_ws` 只折叠 `#x20`、`declares_xhtml_dtd` 只看头部、`&;` lenient 恢复、`is_void_tag` 补 `meta`
  - 验证：`moon test -p moonread/moonread/src/xml`；`moon test -p moonread/moonread/src/util`

## P2 OCF / 资源

- [x] **OCF-01** `mimetype` 本地头 extra field 与加密标志（`src/zipio/fzip_adapter.mbt`）
  - `mimetype_warning` 补 `extra field length`（offset 28）与加密标志（`le16(d,6) & 1`）。
  - 验证：`moon test -p moonread/moonread/src/zipio`
- [x] **OCF-02** 无 BOM UTF-16 与非 UTF-8 文本编码（`src/zipio/fzip_adapter.mbt`、`src/zipio/legacy_codecs.mbt`）
  - `utf16_endian_guess` / `cp1252_char` / `latin1_fallback` / `is_text_like_name` 支持无 BOM UTF-16 与单字节旧编码。
  - 补修：新增 Shift_JIS / GBK 全量双字节码表（`tools/gen_legacy_codecs.py` 生成），`declared_encoding` 从 XML 声明选码表；只有文本类条目走兜底，二进制图片/字体仍按字节降级。
  - 验证：`moon test -p moonread/moonread/src/zipio`
- [x] **OCF-03** 消除 `build_checked_with_raw` 的 O(N²) 重编码 + `entry_count`/`total_bytes` 计入 `binaries`（`src/container/container.mbt`）
  - 用增量名称表 `seen` + `seen_index` 取代每项 `archive_with_binaries(...)` 重编码；`entry_count` / `entries` 计入 `binaries`。
  - 遗留：`raw_bytes_of` 仍是每项 O(N) 线性扫描（未引入 `Map`，仓库 src 中无 `Map[` 用法，避免编译风险）。
  - 验证：`moon test -p moonread/moonread/src/container`
- [x] **RES-01** `has_scheme` 首字符必须 ALPHA（`src/util/path.mbt`）
  - 验证：`moon test -p moonread/moonread/src/util`
- [x] **RES-02** forgiving-base64 填充规则 + `data:` 剥离 `#fragment`（`src/resource/resource.mbt`）
  - `forgiving_base64_len` 仅在长度整除 4 时剥离 `=`；`resolve_at_reported` 先剥 `#fragment` 再分流 `data:`/scheme。
  - 验证：`moon test -p moonread/moonread/src/resource`
- [x] **RES-03** 媒体类型剥离 MIME 参数 + 常用别名（`src/resource/resource.mbt`）
  - 新增 `pub fn media_type_base`，`is_markup_media`/`is_css_media`/`is_image_media`/`is_font_media` 改用它；补 `application/x-font-ttf` / `font/opentype`；`media_type_of` 补 `.m4a`/`.ogg`/`.oga`/`.webm`。
  - 验证：`moon test -p moonread/moonread/src/resource`

## P2 EPUB / 导航 / 分页

- [x] **EPUB-02** `<base href>` 根/上跳/当前目录与空 `href=""`
  - `resolve_at_reported` 允许 `/`、`../` 等目录引用规范化为归档根 `""`；`effective_base` 只认 `<head>` 内首个 `<base>`，并区分目录型（`/`、`../`、`.`）与文件型基址。
  - nav 的 `<a href="">` 按 URL 规范指向有效基址文档自身，不再报「引用为空」。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **EPUB-03** nav `hidden` 沿 `<nav>`/`<ol>`/父 `<li>` 继承（`src/epub/parse.mbt`）
  - 新增 `has_hidden_attr`；`parse_nav_list` 增加 `parent_hidden` 形参，顶层传入 `has_hidden_attr(nav) || has_hidden_attr(list)`，递归传入 `is_hidden || has_hidden_attr(list2)`。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **EPUB-04** 内置 EPUB 3.3 §7.2 保留前缀 + 用 URI 识别 `dcterms:modified` 等（`src/epub/parse.mbt`）
  - 新增 `reserved_prefix_uri`（a11y / dcterms / marc / media / onix / rendition / schema / xsd），在 `resolve_scheme_uri` 与 `resolve_property_uri` 中优先于 `package@prefix` 与 `xmlns`；`parse_opf` 对重新声明保留前缀（URI 不同）告警。
  - `meta` 分支改按展开 URI 判定：`http://purl.org/dc/terms/modified`、`http://www.idpf.org/vocab/rendition/#layout`、`.../#flow`，不再做字面前缀比对（`prop_l` 已删除，避免未使用变量告警）。
  - 行为变化：`property_uri` / `scheme_uri` 对保留前缀不再为空串；`schema:*` 走 `meta_values` 的 URI 判定分支。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **EPUB-05** 元数据细节（`src/epub/parse.mbt`、`src/epub/model.mbt`）
  - `unique-identifier` / `spine@toc` 做 `trim`；`RefineInfo.value` 折叠空白；`refine` 入参 `property` 小写化。
  - 补修：`metadata_children` 只展开 OPF 命名空间的 `dc-metadata` / `x-metadata`；`ncx_nav_lists` 合并全部 `navList`；重复 metadata/manifest/spine 告警；解析 OPF 3.0 `<bindings>` 并提供 `binding_handler_for`；多条 `meta name=cover` 逐条寻找可用条目。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **EPUB-06** spine 未解析项 `resolved`、NCX 缺 `src` 保留子树（`src/epub/parse.mbt`、`src/toc/toc.mbt`）
  - `parse_spine` 的 `resolved: content.path.length() > 0`；NCX 父 `navPoint` 缺 `content` 时仍收集子 `navPoint`。
  - 补修：`TocItem` 新增 `lang` / `purpose` / `href`，由 `NavPoint.labels[0].lang` / `purpose` / 原始 `href` 填充，公开接口已同步。
  - 验证：`moon test -p moonread/moonread/src/epub`；`moon test -p moonread/moonread/src/toc`
- [x] **EPUB-07** 加密检测与 `open_with` 校验 `mimetype` 内容（`src/epub/open.mbt`、`src/epub/parse.mbt`）
  - `open_with` 精确校验 `mimetype` 内容。
  - 补修：`detect_encryption` 用 strict 解析 `encryption.xml`，失败时保守按加密处理并保留诊断；`EncryptedData` / `EncryptionMethod` / `CipherReference` 必须绑定 `http://www.w3.org/2001/04/xmlenc#`；OPF 加密标记只认 OPF 命名空间下的 `item`。样本夹具的错误命名空间已同步更正。
  - 验证：`moon test -p moonread/moonread/src/epub`
- [x] **REN-03** `<ruby>`/`<math>`、混合行内、块级标签补全（`src/render/render.mbt`）
  - `is_block_tag` 增补 header/footer/nav/aside/main/figcaption/dl/dt/dd/address/details/summary/caption/math；`math` / `figure` / `svg` / `table` 作为原子块；`text_of` 跳过 `<rp>`；`style_hides` 剥离 CSS 注释并支持 `!important`。
  - 补修：相邻行内元素合并进同一文本块并保留纯空白间隔；带 `id` 的行内元素保留独立路径以免锚点失效；`caption` 加入块级词汇但表格仍保持 BKTable 单块。
  - 验证：`moon test -p moonread/moonread/src/render`
- [x] **PAG-01** `keep_chain_height` 计入 `orphan_min`、`prefix_before` 折叠空白（`src/paginate/paginate.mbt`、`src/core/core.mbt`）
  - `tail_piece_height(b, orphan_min)` 与 `keep_chain_height(..., orphan_min)` 处理链尾与零高度块；`prefix_before` 计入 `<br>` / `<img alt>` 并折叠空白。
  - 补修确认：`heading_block` 自带 `break_before: true`，`is_heading` 覆盖 h1–h6；新增测试逐项钉死 h1–h6 均强制断页。
  - 验证：`moon test -p moonread/moonread/src/paginate`；`moon test -p moonread/moonread/src/core`；`moon test -p moonread/moonread/src/render`
- [x] **EXP-02** 导出器规范一致性（`tools/render_html.py`）
  - `_style_cascade` 剥 CSS 注释 + `!important` 优先；`add_common` 去重 `lang`；`parse_nav` 继承 `hidden` 并按空 `href` 指向基址；`parse_ncx` 只取直接子 `navLabel/text`；DOCTYPE 内部子集、路径越界、重名与 `mimetype` 判定均已修正。
  - 补修：`find_rootfile` / `parse_opf` / `parse_nav` / `parse_ncx` 按 OCF / OPF / DC / OPS / XHTML / NCX 展开名过滤外来入口；`meta refines` 保留在 `parse_epub` 结果；`linear="no"` 不进主章节；独立 SVG 章节内联 DOM 保留文字与锚点；章节 `<style>` 与 `.css` 样式表经转义后注入模板。
  - 验证（已实跑）：`python tools/test_render_html.py`；`python tools/export_check.py`

## P3

- [x] **RUL-01** 选择器引号后空白、`set_attr` 前缀、`natural_cmp` 溢出保护
  - `src/rules/load.mbt`：属性选择器闭合引号后允许空白；`src/rules/apply.mbt`：`set_attr` 按完整限定名匹配（不再按 local_name 误改 `xlink:href`）；`src/util/util.mbt`：`read_num` 增加 Int32 饱和防溢出。
  - 验证：`moon test -p moonread/moonread/src/rules`；`moon test -p moonread/moonread/src/util`

## 全量验证命令（维护者本地执行，PowerShell 5.1 不支持 `&&`）

```powershell
Set-Location 'C:\Users\Administrator\Desktop\moonread'
moon check --deny-warn
moon test
python tools/test_render_html.py
python tools/export_check.py
python tools/corpus_check.py --require-manifest
```

- `moon check --deny-warn`：本次改动删除过未使用变量（`prop_l`），若仍报未使用变量/函数告警，按提示清理。
- `python tools/corpus_check.py --require-manifest`：有 `moon` 后内核探针不再 SKIP，会对 59 本语料做期望值对账；EPUB-04 改变了 `property_uri` / `scheme_uri` 的取值，语料期望值若断言空串需同步更新。
- 重点回归：EPUB-04（`src/epub/epub_test.mbt` 中 `dcterms:modified` / `rendition:*` / `schema:*` / `marc:relators` 相关用例）、EPUB-03（nav `hidden` 用例）、OCF-03（container 统计口径）。

## 验证与回归修复记录（2026-12-06）

维护者用本地 MoonBit 工具链（`moon 0.1.20261117`）实跑本批改动，发现并修复了以下回归；修复后全量门禁通过。

### 修复的 6 处回归

| # | 根因 | 修复 | 影响的失败 |
|---|---|---|---|
| 1 | `scan_subset` 解析 `<!ENTITY …>` 后未消费结束符 `>`，XML-03 新增的严格 intSubset 检查把它误判为「不属于 markupdecl / DeclSep 的内容」 | ENTITY 分支校验 `>` 后显式 `i = i + 1` | ~30 个 XML/OPF 测试 + 22 本语料打不开 + native 栈溢出崩溃 |
| 2 | `min_piece_height` 被 `tail_piece_height` 取代后未删，`--deny-warn` 报未使用函数 | 删除死代码 | `moon check` 编译失败 |
| 3 | XML-08 把 `meta` 加进 `is_void_tag`，而 OPF 的 `<meta refines>…</meta>` 有内容，lenient 下吃掉开标签后 `</meta>` 与 `metadata` 错配 | 从 void 列表移除 `meta` | 4 个 epub fixture 测试 + 2 本语料 opened=0 |
| 4 | XML-04 的 `seen_subset` 把条件段 `<![INCLUDE[` 里的 `[` 当成第二个内部子集 | `skip_doctype` 把 `<![…]]>` 作为词法单位整体跳过，交 `scan_subset` 报「不允许条件段」 | 「内部子集不允许条件段」测试 |
| 5 | XML-07 让 `plain_attr("id")` 识别 `xml:id`，违反「xml:id 与 id 不同属性」既有语义 | 移除 `xml:id` 兜底 | `find_by_id 不混用 xml:id 与 id` |
| 6 | XML-02 声明期展开 `&#60;` 后 WFC 检查在 lenient 也报错；X01 测试把「实体内 `&#60;` 引入属性」误标为合法（Expat 实测拒绝） | WFC 仅 strict 上报（与其它 WFC 一致，lenient 降级可用）；修正 X01 测试期望并补 `&lt;` 对照 | `X01 属性值里的数字字符引用` |

另：`zipio_test` 的「二进制降级」断言按 OCF-03 的新口径把 `entry_count` 由 1 更新为 2（条目总数含 binaries，二进制仍单独存 `binary_names`）。

### 全量验证结果

- `moon fmt` / `moon check --deny-warn`：零警告
- 四端 `moon test --target native/js/wasm/wasm-gc`：各 **325/325**（native 崩溃随 #1 消失）
- 跨端输出逐字节一致：native == js == wasm-gc
- `tools/corpus_check.py --require-manifest --require-probe --self-test`：**59/59** 语料对账、31/31 定向断言
- `scripts/cross_target.sh`：native/JS CLI 均打开真实 EPUB 并读出标题
- `tools/test_render_html.py` 16/16、`tools/export_check.py` 30/30、`tools/validate_json.py` 全部通过

### 说明

上表只记录 12-06 首轮「回归修复」的范围：当时 EPUB-02 与 8 项「部分修复」的未覆盖子项确实未处理。随后按维护者要求全部补修，见下一节。

## 剩余子项补修验证记录（2026-12-06）

补修范围：EPUB-02，以及 XML-07 / OCF-02 / EPUB-05 / EPUB-06 / EPUB-07 / REN-03 / PAG-01 / EXP-02 的未覆盖子项。修复过程中额外处理了一处由行内合并引入的锚点回归：带 `id` 的行内元素保留独立度量路径，否则段首锚点会落到末页。

- `moon fmt` / `moon check --deny-warn`：零警告
- 四端 `moon test --target native/js/wasm/wasm-gc`：各 **335/335**
- `scripts/cross_target.sh`：native == js == wasm-gc，且 native/JS CLI 均打开真实 EPUB 并读出标题
- `tools/corpus_check.py --require-manifest --require-probe --self-test`：**59/59** 语料对账、**31/31** 定向断言
- `tools/test_render_html.py`：**21/21**（含 5 条 EXP-02 新增断言）
- `tools/export_check.py`：**30/30**；`tools/validate_json.py`：全部通过
- 关闭状态：`[x]` 28 / `[~]` 0 / `[ ]` 0

改动仍未提交、未推送，`git commit` / `git push` 留给维护者。

## 开源许可与分发权利核查记录（2026-12-06）

审查方结论：开源许可准入 **fail**，唯一技术根因是仓库分发的 `LICENSE` 为实质删改的 Apache-2.0 文本，与 OSI 批准条目不一致；不据此声称其不具任何授权效力。公版 EPUB 的来源及声明得到印证；审查方样本的分发许可另有具体未决项，不作为已确认侵权。

已修：

- `LICENSE` 替换为 <https://www.apache.org/licenses/LICENSE-2.0> 的逐字节原文（202 行，SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`），恢复专利授权终止、NOTICE 分发、免责/责任限制、独立许可协议等被删改条款。
- 版权归属声明移到新建的 `NOTICE`，避免追加到 `LICENSE` 破坏字节一致性；`NOTICE` 同时如实声明公版语料来源已印证、审查方样本许可为未决项。
- 新增 `tools/check_license.py`：以固定 SHA-256 与关键条款双重校验，正例通过、删改负例拒绝；接入 CI `quality` job。
- `README.md` License 章节同步上述结论与校验命令。

验证：`tools/check_license.py` 通过；`tools/validate_json.py` 通过；`moon check --deny-warn` 零警告；四端 `moon test` 各 335/335。公版 EPUB 来源与审查方样本许可两项按核查结论保持原样，未作改动。
