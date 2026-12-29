# MoonRead 迭代计划与执行记录

本文是迭代意见的落地文档：把意见拆成可验收的子项，逐项给出改动位置、验收方式与当前状态。
状态标记：`[x]` 已完成并验证，`[~]` 已实现但有明确边界，`[ ]` 未完成。

## 执行原则

- `src/core` 是唯一事实源：宿主（Python 导出器、桌面壳、JS/npm 宿主）消费内核导出的 JSON，而不是各自再实现一遍 EPUB 解析。
- `Backend::Null` 的确定性输出保持不变，所有既有四端测试与跨端一致性门禁继续通过。
- 新增第三方依赖全部钉死版本，调用点收敛到单个适配文件。
- 每个子项都带可复跑的回归测试或门禁脚本。

## P0：让内核成为唯一事实源（1–2 周）

### P0-0 安全契约（XSS）

- [x] `chapter_pages_to_json` 的 `html` 字段明确定义为**已清洗的静态 HTML**：白名单标签/属性，丢弃 `script`/`style`/主动 SVG/事件属性，`javascript:` 等降级为 `#` / 移除；原始 XHTML 不经该字段输出。
- [x] Python `--kernel` 路径对内核 HTML 复用导出器同一套 `Exporter` 清洗器（链接改写、图片内嵌、CSS 清洗）。
- [x] 回归：`src/core/facade_test.mbt` SEC 用例 + `tools/test_render_html.py` SEC-KERNEL 用例。

### P0-1 内核 JSON / 字符串门面

- [x] `src/core/facade.mbt`：`open_book_from_bytes`、`open_book_from_json`（配置/规则/后端名均以 JSON/字符串传入）。
- [x] 结构化导出：`toc_to_json`、`book_report_to_json`、`chapter_pages_to_json`、`book_metadata_to_json`，覆盖目录树、章节正文、块、页、锚点落页、诊断。
- [x] 书签/进度序列化沿用 `core` + `bookmark` + `paginator` 已有严格 JSON 实现，并在门面层提供 `progress_to_json` / `progress_from_json` 别名。
- [x] 编译到 js + wasm-gc（`moon check --target js/wasm-gc --deny-warn`、四端测试）。
- [x] npm 包骨架：`packages/moonread-kernel/`（`package.json`、ESM 入口、构建脚本），由内核 js 产物打包，不发布到 registry（本仓库只提供可发布包目录）。
- 验收：`tools/kernel_parity.py` 对同一本书比较 `tools/render_html.py` 与内核 JSON 的目录树、章节文本、锚点落页。

### P0-2 render_html 与 desktop 改为调用内核

- [x] `tools/render_html.py --kernel`：通过 `moon run --target native apps/kernel-json` 取内核 JSON 再生成同款单文件 HTML；默认仍保留纯 Python 独立模式，保证无 MoonBit 环境可用。
- [~] 桌面壳 `moonread-desktop` 在独立仓库，本仓库提供 npm 包与 `sdk/` WIT/JS 接口供其替换；无法在本仓库内改外部仓库。
- 验收：`tools/kernel_parity.py` 在 fixtures / review-cases 上验证目录、章节文本、锚点落页一致。

### P0-3 清理 30 本复核样本的许可隐患

- [x] `tools/gen_review_cases.py` 自建 30 本等价复核样本（Apache-2.0），覆盖原复核报告涉及的最小行为场景。
- [x] `tests/review-cases/manifest.json` 标注 `source` 为自建生成器、`license` 为 Apache-2.0，并刷新 SHA-256、断言与探针基线。
- [x] `tests/review-cases/README.md`、`tests/README.md`、根 `README.md` 移除「许可未决」表述。
- [~] 证据强度说明：自建等价样本只能证明回归可复现，不能替代原第三方独立样本的交叉验证；已在 README 如实说明，独立对照目前只剩 `tests/corpus/` 的 2 本公版 EPUB，后续建议补充更多公版书。
- 验收：`python3 tools/gen_review_cases.py --check`、`python3 tools/corpus_check.py --require-manifest --require-probe` 通过。

## P1：真实排版（1–2 月，核心价值）

### P1-1 Crater 接入（钉死 0.19.3，单文件适配）

- [x] `moon.mod` 钉死 `mizchi/crater-dom@0.19.3`、`mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`（传递依赖由各自模块声明约束）。
- [x] `src/render/crater_adapter.mbt` 是唯一 `@crater` 调用点；`measure(Crater, ..)` 走真实布局。
- [x] 只改 `measure` 的 `Crater` 分支；Null 对纯拉丁文本保持历史近似，含 CJK 文本按默认禁则折行；四端一致性与既有测试不受影响。
- [x] 整章 DOM 一次布局：保留祖先/真实标题/内联标记；合成 marker `__mr_N`（marker 即真实 id，原 id 的 `#id` 选择器同步改写为 `#marker`，特异性不变）；从计算样式取实际 line-height，margin 计入块高的契约已写入 RENDER-BACKEND.md。
- [x] 行盒级回归样本：`src/render/crater_test.mbt`（祖先选择器、真实行高、真实标题、margin、marker 冲突、`#text` 段、CSS id 重写）、`src/render/render_test.mbt`。
- [~] 已知边界：正文内联 `<style>` 已收集经 `process_css` 作为外部 CSS（`ChapterPages.chapter_css`，导出器再过 `sanitize_css`）；无像素级截图回归。
- [x] Crater 语料级对账：`tools/corpus_check.py` 在同一批语料上额外跑 `tools/probe --crater`（独立 900s 超时），核对章节文本与 Null 一致、无渲染失败/零页、Crater/Null 逐章行数比落在 `[0.5, 2.5]`，并核对 manifest 的 `verify.chapter_lines`（Null）与 `crater.chapter_lines`（Crater）双端期望；夹具 `semantic-ruby-mixed` 覆盖 ruby 混排、长注音加宽（extra>0）、多 ruby 交替与内联隐藏内容。Crater 对含注音加宽的块以 Null `break_lines_with_extras` 行数作为下限，弥补兄弟占位位置相关性的限制；ruby 占位会从嵌套 `span/em` 冒泡到最外层内联元素之后，空 base ruby 不产生单侧占位，文本段中的 `<br/>` 在两侧都保留硬换行；`#text` 段与列表项段（含 `/#cont` 续段）的 Null 行数同样计入注音加宽。li 主段 marker 在含块级子时改挂到首个文本段的 marker span（不再覆盖块级子），`/#cont` 续段则明确不分配 marker、Crater 沿用 Null；下限只保证 Crater ≥ Null，li 段仍存在列表缩进/marker 宽度与 margin 折入的未建模差异。

### P1-2 字形度量抽象

- [x] `measure_with_options` / `RenderOptions` / `GlyphMetrics`：宿主可注入真实 advance，默认仍用 `avg_char_width_ratio`，`measure` 行为不变。
- [x] `src/render/metrics.mbt`：按字符/codepoint 的真实 advance 折行、行盒高度，带回归测试。

### P1-3 CSS 接入

- [x] `src/resource/css.mbt`（`process_css`）配合既有 `@epub.read_all_css`：处理 `@font-face`、相对 `url()`、缺失资源/远程/`@import` 降级告警。
- [x] `src/render/crater_adapter.mbt` 调用 crater 的 `render_with_external_css`；`core.css_bundle_for_book` 把预处理后的 CSS 传给度量层。

## P2：差异化（3–6 月）

### P2-1 CJK 排版

- [x] `src/cjk`：禁则处理（行首/行尾禁则 + 拉丁单词不可断）、标点挤压（显式开关、连续标点 1.5em）、ruby 文本抽取与宽度、竖排 `vertical-rl`；横排默认启用禁则（`typography.cjk_kinsoku=true`），挤压默认关闭（`typography.punctuation_squeeze=false`）。
- [x] ruby 已接入 render 度量（块文本排除 `rt`，注音加宽影响行盒）；含 ruby 加宽的段统一走 `break_lines_with_extras`（不走纯拉丁 legacy 近似），空 base ruby 不产生额外宽度。
- [x] 回归样本：`src/cjk/cjk_test.mbt`、`src/render/render_test.mbt`、`src/render/ruby_test.mbt`、`src/render/crater_test.mbt`（含 `#text`/li/`#cont` 注音加宽与 Crater 下限、嵌套内联 ruby 占位、文本段 br、空 base ruby）。
- [~] 已知边界：竖排目前改度量层折行模型，页面级竖排排版由宿主/后端完成。

### P2-2 阅读语义扩展

- [x] 全文搜索：`core.search_book` 跨章索引并按页返回命中（章、页、块路径、字符偏移、片段）；默认 Unicode case folding + NFC/NFD 归一化并映射回原文偏移（含 Hangul 预组合/分解互搜）；块页索引预计算；`limit<=0` 使用公开常量 `SEARCH_DEFAULT_LIMIT`（100）；`core.search_to_json`。
- [x] 用户高亮/批注：`src/annotation`（与 `rules.annotate` 规则动作区分），严格 JSON 序列化，core 门面。
- [x] 回归样本：`src/core/search_test.mbt`、`src/core/facade_test.mbt`、`src/annotation/annotation_test.mbt`。

### P2-3 补齐配置字段

- [x] `page.column_gap_mm` 真正参与多栏：新增 `page.columns`，分页按栏容量排布（`PlacedFragment.column`，每页聚合 columns 栏）。
- [x] `page.orphan_min` / `page.widow_min` 进入 schema 与 `PagePolicy`，不再写死 2/2。
- [x] schema / 字段表 / 示例 / `tools/validate_json.py` 同步（新增 `columns`、`orphan_min`、`widow_min`、`writing_mode`）。

### P2-4 漫画图像头解析

- [x] `src/comic/image_header.mbt`：解析 PNG / JPEG / WebP 头得到宽高，填充 `ComicPage.width_hint/height_hint`，跨页与缩放策略生效。
- [x] 回归样本：`src/comic/comic_test.mbt`。

### P2-5 宿主 SDK

- [x] `sdk/wit/moonread.wit`：**无状态** WIT 接口（`kernel-info` + `open-book-report`）加回无状态 JSON 进出的 `bookmarks-*` / `annotations-*` / `progress-describe`（门面提供 `bookmarks_*_json` / `annotations_*_json` / `progress_describe_json` 薄包装；需已打开书的 `progress-restore` 已删除）；需要句柄的 metadata/toc/chapter/search/close-book 已删除；报告 `html` 字段明确为已清洗静态 HTML（内联 style 只保证脚本安全，不保证版式安全），`chapter_css` 为经 `process_css` 预处理、导出器再过 `sanitize_css` 的章节样式。
- [x] `packages/moonread-kernel` JS 宿主封装 + JSON 门面契约；native/js/wasm-gc 可编译。
- [~] 生成标准 wasm component 绑定需要外部 `wit-bindgen` 工具链，本仓库提供 WIT 与可调用门面，不声称已产出 component 二进制；WIT 整数类型与门面对齐为 `s32`，宿主/FFI 胶水层仍需做范围检查（超出 Int32 范围必须拒绝，不能截断成负数）。

## 验证命令

```bash
bash scripts/verify_all.sh
python3 tools/kernel_parity.py
python3 tools/gen_review_cases.py --check
```
