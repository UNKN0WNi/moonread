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
| DTD 内部文法完整校验 | `docs/EPUB-CONFORMANCE.md` | 已知限制，只做良构相关检查 |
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
