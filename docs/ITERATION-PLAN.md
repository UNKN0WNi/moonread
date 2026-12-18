# MoonRead 迭代计划与执行记录

本文是迭代意见的落地文档：把意见拆成可验收的子项，逐项给出改动位置、验收方式与当前状态。
状态标记：`[x]` 已完成并验证，`[~]` 已实现但有明确边界，`[ ]` 未完成。

## 执行原则

- `src/core` 是唯一事实源：宿主（Python 导出器、桌面壳、JS/npm 宿主）消费内核导出的 JSON，而不是各自再实现一遍 EPUB 解析。
- `Backend::Null` 的确定性输出保持不变，所有既有四端测试与跨端一致性门禁继续通过。
- 新增第三方依赖全部钉死版本，调用点收敛到单个适配文件。
- 每个子项都带可复跑的回归测试或门禁脚本。

## P0：让内核成为唯一事实源（1–2 周）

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
- 验收：`python3 tools/gen_review_cases.py --check`、`python3 tools/corpus_check.py --require-manifest --require-probe` 通过。

## P1：真实排版（1–2 月，核心价值）

### P1-1 Crater 接入（钉死 0.19.3，单文件适配）

- [x] `moon.mod` 钉死 `mizchi/crater-dom@0.19.3`、`mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`（传递依赖由各自模块声明约束）。
- [x] `src/render/crater_adapter.mbt` 是唯一 `@crater` 调用点；`measure(Crater, ..)` 走真实布局。
- [x] 只改 `measure` 的 `Crater` 分支，`Null` 输出不变；四端一致性与既有测试不受影响。
- [x] 行盒/行数适配：每个块用唯一 id 合成文档交给 crater 布局，按 id 取块高度并换算行盒数。
- [x] 行盒级回归样本：`src/render/crater_test.mbt`、`src/render/render_test.mbt`。
- [~] 已知边界：按块合成文档布局（非整章单次布局），跨块 CSS 选择器与真实浏览器仍有差异；无像素级截图回归。

### P1-2 字形度量抽象

- [x] `measure_with_options` / `RenderOptions` / `GlyphMetrics`：宿主可注入真实 advance，默认仍用 `avg_char_width_ratio`，`measure` 行为不变。
- [x] `src/render/metrics.mbt`：按字符/codepoint 的真实 advance 折行、行盒高度，带回归测试。

### P1-3 CSS 接入

- [x] `src/resource/css.mbt`（`process_css`）配合既有 `@epub.read_all_css`：处理 `@font-face`、相对 `url()`、缺失资源/远程/`@import` 降级告警。
- [x] `src/render/crater_adapter.mbt` 调用 crater 的 `render_with_external_css`；`core.css_bundle_for_book` 把预处理后的 CSS 传给度量层。

## P2：差异化（3–6 月）

### P2-1 CJK 排版

- [x] `src/cjk`：禁则处理（行首/行尾禁则）、标点挤压、ruby 文本抽取、竖排 `vertical-rl` 行盒模型；接入 `render` 的度量选项与配置 `page.writing_mode`。
- [x] 回归样本：`src/cjk/cjk_test.mbt`、`src/render/render_test.mbt`、`src/render/ruby_test.mbt`。
- [~] 已知边界：竖排目前改度量层折行模型，页面级竖排排版由宿主/后端完成；横向模式默认保持历史近似模型。

### P2-2 阅读语义扩展

- [x] 全文搜索：`core.search_book` 跨章索引并按页返回命中（章、页、块路径、字符偏移、片段），`core.search_to_json`。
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

- [x] `sdk/wit/moonread.wit`：WIT 组件接口定义。
- [x] `packages/moonread-kernel` JS 宿主封装 + JSON 门面契约；native/js/wasm-gc 可编译。
- [~] 生成标准 wasm component 绑定需要外部 `wit-bindgen` 工具链，本仓库提供 WIT 与可调用门面，不声称已产出 component 二进制。

## 验证命令

```bash
bash scripts/verify_all.sh
python3 tools/kernel_parity.py
python3 tools/gen_review_cases.py --check
```
