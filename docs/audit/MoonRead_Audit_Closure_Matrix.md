# MoonRead 审查闭环总表

本表把四份审查报告与当前代码状态做一次**跨文档对账**，回答「哪份报告的哪些编号、在什么提交上、由哪个门禁守住」。它不替代各报告正文，只提供可导航的闭环索引。

## 四份报告与闭环状态

| 报告 | 编号数 | 闭环状态 | 打钩提交 | 对应门禁 |
|---|---|---|---|---|
| `MoonRead_EPUB_Audit_v1.md`（v1，2026-11-30） | 58 组 | 58/58 ✅ | `e01747e` 起陆续 | `scripts/ci.sh`、`tools/corpus_check.py` |
| `MoonRead_EPUB_Audit_v2.md`（v2，钉在 `041a149`） | 上轮 58 项，其中 35 项有残留 | 35/35 残留已由文末「本轮处理进度」表逐项覆盖，0 遗漏 | `7b5c239` | 同上；详见 v2 文末表 |
| `MoonRead_EPUB_Compatibility_Review_2026-12-01.md`（56 项） | 56 项 | 56/56 ✅ | `ec0659c` | `tools/test_render_html.py`、`tools/export_check.py` |
| `MoonRead_EPUB_Audit_2026-12-04_FixChecklist.md`（28 项） | 28 项 | 28/28 ✅ | `6385110` | 四端测试 + 语料 + 各专项门禁 |

**核账方法**：脚本提取 v2 逐项复核表中状态为「部分」的编号，与文末闭环表「条目」列做集合比对。结果：残留 35 项 = `A3 A4 A8 B10 B12 B14 B2 B4 B5 B8 B9 H1 H2 H3 H6 R1 R2 R4 R5 R6 R8 R9 T1 T2 T3 U1 U3 U4 U6 X1 X4 X5 X6 X7 X8`；闭环表覆盖 38 项（含额外 N1/N2/N3），遗漏 **0**。

## 横切主题 → 报告编号映射

同一个根因常在几份报告里以不同编号出现。下表便于从主题反查所有相关编号，避免只修一处。

| 主题 | v1 | v2 | 12-01 | 12-04 |
|---|---|---|---|---|
| 大小写 / 命名空间身份 | A 系列 | X2/X8/B8/B9 | X01–X12 | XML-07、EPUB-01/04 |
| XML 实体与 strict-first | X 系列 | X1/X3/X4/X5/X6/X7 | X01–X12 | XML-01–08 |
| 归档字节 / 名称编码 | A 系列 | A3/A4/A8/N1 | E01–E12 | OCF-01/02、RES-01–03 |
| 导航与 base href | B 系列 | B2/B4/B8–B10 | E01–E12 | EPUB-02–06 |
| 渲染可见性 / 行内 | R 系列 | R1/R2/R4/R5/R6 | R01–R13 | REN-01–03 |
| 锚点与阅读位置 | R 系列 | R8/R9、B5 | R01–R13 | PAG-01 |
| HTML 导出 | H 系列 | H1/H2/H3/H6 | H01–H16 | EXP-01/02 |
| 门禁与 CLI | T 系列 | T1/T2/T3 | T01–T03/C01 | — |

## 当前仍属「有意声明的边界」（非 bug）

| 边界 | 文档位置 | 性质 |
|---|---|---|
| OPF `collection` / 多文档 | `docs/EPUB-COVERAGE.md` | 明确非目标 |
| 未声明前缀按 local name 兼容 | `docs/EPUB-CONFORMANCE.md` | 有意偏离（EPUB 2 历史语料） |
| h1–h6 全部强制断页 | `docs/EPUB-CONFORMANCE.md` | 产品级分页决策，见「有意偏离」表 |
| XML 大小写兼容边界与 legacy 入口 | `docs/EPUB-CONFORMANCE.md` | 受 `tools/check_legacy_entries.py` 门禁约束 |

## 2026-12-07 追加闭环

| 项 | 门禁 / 断言 | 状态 |
|---|---|---|
| 导出器 CSS 注入面（EXP-01  revived） | `tools/test_render_html.py` 的 `SEC-CSS` 正负例（13 条） | 已修：白名单清洗 |
| 码表生成物一致性 | `python tools/gen_legacy_codecs.py --check` | 已加，正负例通过 |
| legacy 入口调用点 | `python tools/check_legacy_entries.py` | 已加，白名单 1 处生产调用 |
| 锚点落对页的语料级断言 | `anchor_page_at`（kepub 第 0 章 4 个锚点） | 已加，59/59 + 32 本断言 |
| 本地一键验证 | `scripts/verify_all.sh` | 已加 |
| OCF-03 剩余线性扫描 | `src/container/container.mbt` 改用 `@hashmap.HashMap`；回归测试「OCF-03 名称表 HashMap 化」 | 已修，重名取首条 / raw 字节语义守恒 |
| 产品决策文档化 | `docs/EPUB-CONFORMANCE.md`「产品级决策」节 | 已加 h1–h6 断页、XML 大小写边界 |

## 2026-12-10 追加闭环

按「安全 → 性能 → 治理」顺序处理上一轮审查中确认属实的问题。原文报告未落盘，以下只登记**代码可证实**的项；未确认的编号不冒充闭环。

| 优先级 | 项 | 门禁 / 断言 | 状态 |
|---|---|---|---|
| P0 | ZIP 加密条目未由项目自身显式检测 | `src/zipio/fzip_adapter.mbt::scan_central_directory` 在 `unzip_list` / `unzip_sync` 之前按通用标志位 bit 0 拒绝；`tools` 测试 `SEC-ZIP 加密条目在解压前被显式拒绝` | 已修 |
| P0 | ZIP 路径穿越守卫只在解压后端生效 | 同一前置扫描用 `@util.zip_path_is_unsafe` 拒绝不安全条目名；`SEC-ZIP 路径穿越条目在解压前被显式拒绝` | 已修 |
| P0 | 解压预算累加存在 Int32 回绕口子 | `charge_declared` 用 `budget - total` 减法形式核算，ZIP64 哨兵按未知大小跳过并保留 fzip 总量防线 | 已修 |
| P1 | 资源解析的上跳守卫恒假 | `path_normalize` 先折叠 `..`，旧代码再查 `has_dotdot_segment(norm)` 永远为假；改为规范化前 `escapes_root` 判定并写诊断，兼容的截断行为不变；`越根引用仍截断到根，但留下上跳诊断` | 已修 |
| P1 | `current_section` 每个目录片段重复 walk DOM | 抽出 `dom_paths` / `anchor_target` / `page_of_target`，单次遍历共享路径表并缓存片段页码；`PERF-ANCHOR current_section 复用路径表不改变小节归属` | 已修 |

## 2026-12-10 长报告逐项闭环（原文已补齐）

用户补贴报告原文后，按 S1–S5 → 解析正确性 → 性能/API → 治理逐条核对；以下状态以当前 HEAD 代码与测试为准。

### 安全与资源边界

| 编号 | 修复 | 状态 |
|---|---|---|
| S1 | `expand_param_value` 在声明期按输出长度扣 `EXPANSION_BUDGET`；lenient 的实体值 PE 展开不再绕过预算；回归 `S1 参数实体声明期展开受预算约束` | 已修 |
| S2 | `entries_to_archive` 改用剩余额度减法累加，两个 1.2 GiB 条目无法回绕跳过预算；`S2 解压预算累加不因 Int32 回绕失效` | 已修 |
| S3 | 前置扫描拒绝超条目数、按压缩比校核声明大小、ZIP64 哨兵不再整条跳过；`unzip_list` 结果再卡一次条目数；`S3 伪造的中央目录声明大小在解压前拒绝` | 已修 |
| S4 | 无流式接口前用「输入体积 ≤ 预算 ×4」在字节转换前挡住 GB 级归档；`S4 超大归档在字节转换前拒绝` | 已缓解；流式接口仍是后续项 |
| S5 | `data:` 载荷先零分配预数解码字节再判预算（base64 忽略空白与填充）；`S5 data URI 载荷解码前预检预算` | 已修 |
| 补充 | 越根守卫改在规范化前判定并留诊断；加密 ZIP 由项目自身前置拒绝 | 已修（上一轮） |

### 解析正确性

| 编号 | 修复 | 状态 |
|---|---|---|
| P1 片段 XML 声明 | `parse_fragment` 包装前剥离 XML 声明（含 BOM、引号内 `?>`），strict/lenient 都回归 | 已修 |
| P2 目录型 base + 纯锚点 | `effective_base` 目录型 base 的 `doc` 固定为当前文档，只有 `dir` 改成解析出的目录 | 已修 |
| P3 NCX media-type / properties | 比较统一走 `@resource.media_type_base`；manifest `properties` 小写化 | 已修 |
| P4 manifest 缺 media-type | 按扩展名回退并告警，无法推断也明确告警 | 已修 |
| P5 spine 重复 idref | 保留首个、告警；与 manifest 重复 id 处理对称 | 已修 |
| P6 百分号解码顺序 | 相对引用先解码再剥离 fragment / query；`data:` / 外部 scheme 不受影响 | 已修 |
| P7 漫画 RTL 顺序 | `spreads` 按自然阅读序 `[i, i+1]`，新增 comic 包首条回归测试 | 已修 |
| P8 lenient 标签错配 | 宽松模式按隐式闭合恢复（含 EOF 隐式闭合）；strict 仍报「不匹配」 | 已修 |
| P9 旧码表覆盖 | 生成器改用 `cp932`，声明 windows-31j 的扩展字符可读；GB18030 四字节序列仍不受支持，但降级为二进制时**必须告警** | 部分修复：GB18030 四字节为已知限制 |

### 性能与 API

| 项 | 修复 | 状态 |
|---|---|---|
| 不变式热路径 | `invariant_no_content_loss` 的「每块 × 每碎片」改成按序一次遍历，O(B×F) → O(B+F) | 已修 |
| 单章页数缓存 | `PageHint.counts` 增加跨章页数缓存，输入变化即清空；`step` 大位移不再逐章重排 | 已修 |
| 恢复进度双回调 | `restore_reader` 用同一份 `ChapterPages` 缓存，页数与锚点回调不再各渲染一遍 | 已修 |
| `chapter_title()` | 只读源码 + 解析 DOM，不再跑规则/度量/分页完整管线 | 已修 |
| 配置无消费者 | `docs/DEV-GUIDE.md` 新增「配置字段的消费边界」，明确 `column_gap` 暂不生效、theme/behavior/storage 由宿主消费、orphan/widow 固定值 | 已文档化 |
| bookmark 未入门面 | `core` import bookmark，新增 `new_bookmarks` / `add_bookmark` / `bookmarks` / `remove_bookmark` / `*_to_json` / `*_from_json` | 已修 |
| warnings 混装 | `ChapterPages.diagnostics` 与 `warnings` 一一对应，按 `Defect/Recovery/Effect/Info` 分类 | 已修 |
| O(n²) 拼接 | `xml.text_content` 与 `core.prefix_before` 改为字符数组收集 | 已修 |
| legacy codecs 每行数组分配 | 生成器仍按行表输出；CP932 表扩大后分配成本仍在，列为后续项 | 未修（已知限制） |

### 工程治理与文档可信度

| 项 | 修复 | 状态 |
|---|---|---|
| fixture SHA-256 | 28 本自建 + 2 本公版 + 30 本复核样本全部写入 manifest；`corpus_check.py` 把 `sha256` 列为必填并校验格式/内容 | 已修 |
| tests/README 许可与册数 | 改为如实描述复核样本许可未决；册数改为 27/2/30 | 已修 |
| 两套 fixture 生成器对账 | `gen_fixtures.py` 生成时同步写 SHA-256，`corpus_check.py` 用内核探针 + 哈希三方对账 | 已修 |
| 本地脚本与 CI 门禁分叉 | `scripts/ci.sh` 改为转发 `scripts/verify_all.sh` | 已修 |
| 工具链/依赖钉版 | setup-moonbit 钉 `0.1.20261218`（`moonc v1.0.0-rc3`）并校验；cache-key 含版本；jsonschema `==4.23.0` | 已修 |
| z3 无哈希校验 | apt 安装走签名包；release 退路必须显式提供 `Z3_SHA256` 否则失败 | 已修 |
| 仅 Ubuntu CI | 新增 windows-latest native smoke job | 已修 |
| 过期数字 | DEV-GUIDE 测试数不再钉死；tests/README 册数校正 | 已修 |
| 残缺注释 | 清理 17 处 `（）` 与悬空短语 | 已修 |
| SECURITY.md / CODEOWNERS / Dependabot | 三个文件已新增 | 已修 |

## 2026-12-16 追加闭环

| 项 | 门禁 / 断言 | 状态 |
|---|---|---|
| 申报的支持终点缺少 XML 1.0 必需的内部 DTD 子集语法检查（`ELEMENT` / `NOTATION` 内部语法被直接跳过） | `src/xml/xml.mbt` 按 XML 1.0 §2.8 `markupdecl` 产生式核验 `elementdecl`（EMPTY / ANY / Mixed / children 内容模型）、`AttlistDecl`（AttType / DefaultDecl / AttValue）、`NotationDecl`（SYSTEM / PUBLIC / PublicID 与 PubidChar）以及 `DOCTYPE` 头的外部标识符；断言 `DTD 内部子集：合法标记声明通过 strict 语法核验`、`DTD 内部子集：ELEMENT / NOTATION / ATTLIST 非法语法 strict 报错`、`DTD 内部子集：非法标记声明 lenient 跳过恢复` | 已修：`docs/EPUB-CONFORMANCE.md` §1.1 / §1.2 / §2.10 同步改为已覆盖声明文法、仍不做验证约束 |
