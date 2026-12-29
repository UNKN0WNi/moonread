# 渲染后端

`src/render` 提供稳定的度量接口，把「怎么排」隔离在内核之外。分页层
（`src/paginate`）只消费块序列，不关心渲染后端是谁。

## 1. 真实接口（与代码一致）

```moonbit
pub(all) enum Backend { Null  Crater }

pub(all) struct RenderRequest {
  doc : @xml.Element
  viewport_width : Double
  line_height : Double
  font_size_px : Double
  avg_char_width_ratio : Double
}

pub(all) struct MeasuredBlock {
  path : String            // 结构路径，与 @rules 共用 @xml.child_path 编号
  block : @paginate.Block  // 真正的块（分页层唯一消费的东西）
}

pub fn measure(b : Backend, req : RenderRequest)
  -> Result[Array[MeasuredBlock], String]
pub fn apply_break_marks(
  blocks : Array[MeasuredBlock],
  breaks_before : Array[String],
  breaks_after : Array[String],
) -> Array[@paginate.Block]
```

注意：`MeasuredBlock` 的字段是 `path` + `block`，**不是** `id` / `lines` /
`height` / `splitable`；那些字段在 `block : @paginate.Block` 里。路径编号由
`@xml.child_path` 单一来源提供（见 `src/xml/path.mbt`），规则侧与度量侧共用，
`apply_break_marks` 才能按路径对接。

## 2. Backend::Null —— 确定性测试替身

零依赖、完全确定性的度量后端，**不是生产排版后端**。它让分页算法、四条
不变式、三端一致性测试在没有 crater 的情况下可跑、可复现。

- 折行：`chars_per_line = floor(viewport_width / (font_size_px * ratio))`；
  行数按**显示宽度**累计（`display_width`：CJK / 全角记 2，其它记 1）。
- 高度：`lines * line_height`；标题乘字号缩放；图片 / figure / 表格用经验
  常量（`line_height * 8` / `* 6` / `* rows`）。
- 用途：`scripts/cross_target.sh` 的逐字节比对、全部内核测试。

它不画像素，误差可能很大（尤其图片与真实字体）。**不要用 Null 计算真实书的
精确页数**；生产排版应走 `Crater`。

## 3. Backend::Crater —— 已接入（版本钉死 0.19.3）

依赖在 `moon.mod` 中钉死：`mizchi/crater-dom@0.19.3`、
`mizchi/crater-renderer@0.19.3`、`mizchi/crater-core@0.19.3`。调用点全部收敛在
`src/render/crater_adapter.mbt`，升级 crater 只改这一个文件。接入流水线：

| 步骤 | 实现 | 产出 |
|---|---|---|
| 1. HTML5 解析 | crater 0.19.3 的 HTML parser（经由 `render_with_external_css`） | 合成文档 DOM |
| 2. 样式级联 | crater CSS cascade；外部 CSS 来自 `core.css_bundle_for_book`（`@epub.read_all_css` + `@resource.process_css`，处理 `@font-face`、相对 `url()`、缺失资源降级告警） | computed style |
| 3. 布局 | `mizchi/crater-renderer/renderer` 的 `render_with_external_css(html, ctx, css)` | `@crater_core.Layout` 树 |
| 4. 行盒→行数 | **整章 DOM 一次序列化/布局**（保留祖先/兄弟结构与真实标题/内联标记）；每个待测块写合成 marker `__mr_N`（marker 即真实 id），原 id 只存在于 CSS 选择器并改写为 `#marker`（特异性不变，跳过注释/字符串/`url(...)`/十六进制颜色，并处理 CSS 转义 id 与 `[id="…"]` 属性选择器）；`#text` 段与 Null 共用切分实现，整段（文本节点 + 无 id 行内元素）包进同一个 marker span；Crater 侧 `<ruby>` 降级为内联 `<span>`，`rt/rp` 隐藏，超出 base 的注音宽度用 inline-block 占位补齐；从 Node 树取**实际计算 line-height**，从 Layout 树取 border-box 与 margin/padding/border；文本块把「内容高 + 上下 margin」按实际行高折算为整数行盒，原子块用 `border-box + margin` 高度 | `MeasuredBlock.block.lines/height/line_height` |
| 5. 分片 | 仍由 `src/paginate` 负责（crater fragmentation 公共 API 未纳入） | 分页片段 |

度量契约（宿主/回归共用）：

- **行高**：来自 crater 计算样式（`Style.line_height`），不是配置里的默认值反推；作者 CSS 改 `line-height` / `font-size` 会直接反映在 `Block.line_height` 与行数上。
- **margin**：计入块高。文本可拆块把上下 margin 与内容高合并后按实际行高折算为整数行盒（`height = lines * line_height` 仍严格成立）；原子块高度为 `border-box + margin-top + margin-bottom`。相邻 margin 折叠未单独建模（保守上界）。
- **marker**：统一用合成 `__mr_N`（前缀自动避开文档已有 id），不存在作者 id/后代 id 覆盖 marker 的冲突；被标记元素的原 `id` 选择器在 CSS 中改写为 `#__mr_N`（仍是 id 选择器，特异性不变），支持转义 id 与 `[id="…"]` 属性选择器，不再输出 `data-mr-id`。
- **文本段**：`#text[N]` 块在 Null 与 Crater 侧共用 `partition_child_segments` 切分（遇列表、块级、含块子元素或带 `id` 的元素才切断），直接子节点 `<br/>` 两侧都产出 `BR_MARK`/`<br>` 硬换行；Crater 把整段包进 marker span，跨行高度由 crater 行盒布局给出。
- **ruby**：Null 把注音超出 base 的宽度按字符位置注入折行（叶子元素块、`#text` 段与列表项段含 `/#cont` 续段均已接入）；空 base 或空注音的 ruby 不产生额外宽度。Crater 序列化把 `<ruby>` 降级为内联 `<span>`、`rt/rp{display:none}`，宽度占位冒泡到包含它的最外层内联元素之后作为兄弟 inline-block（空 base 同样不占位），两个后端都以「注音不进入正文行盒、只补宽度」为模型。
- **属性**：`xmlns*` 不输出成错误属性，`xml:lang`→`lang`、`epub:type`→`data-epub-type`，事件属性不进合成文档的敏感路径（`on*` 过滤在清洗阶段完成；块内联 style 仍保留用于排版）。

接入约束：

- `Crater` 分支只影响 `Crater` 后端；`Null` 对纯拉丁文本保持历史近似，含 CJK
  文本按默认禁则折行（`typography.cjk_kinsoku=true`），四端测试与一致性脚本保持一致。
  含 ruby 加宽的段统一走 `break_lines_with_extras`，不再遵循纯拉丁 legacy
  行数近似（默认 `legacy` 与 `kinsoku=true` 在现有回归宽度下行数一致，但契约上
  含 ruby 的块/`#text`/li 段不属于 legacy 路径）。
- 默认 `measure` 使用 `RenderOptions` 默认值；新增的 `measure_with_options`
  支持注入真实字形 advance（`GlyphMetrics`）、CJK 禁则/标点挤压、竖排与外部 CSS。
- 分页几何仍由 `src/paginate` 负责，Crater 只提供块高度/行盒数；结构路径仍由
  Null 遍历产出，规则断页与锚点身份保持不变。
- 行盒级回归样本见 `src/render/crater_test.mbt`（含外部 CSS、ruby 混排/多 ruby、内联隐藏行数对齐）；
  语料级对账由 `tools/corpus_check.py` 对整批语料再跑一次 `tools/probe --crater`，
  核对章节文本与 Null 一致并核对 `tests/fixtures/manifest.json` 的 `crater` 期望
  （`semantic-ruby-mixed` 为 ruby 混排 + 内联隐藏夹具）。

## 4. 当前边界

- `src/zipio` **只是 ZIP 解压适配**（`hustcer/fzip`），与 crater 排版无关。
- Crater 已是整章 DOM 一次布局；作者 CSS 的祖先/后代/兄弟选择器与真实标题元素
  生效。章节内 `<style>`（正文或 head）会收集并经 `process_css` 预处理后作为
  外部 CSS 交给 crater；同一份 CSS 暴露在 `ChapterPages.chapter_css`，导出器嵌入
  宿主 DOM 前仍经过 `sanitize_css` 白名单清洗。安全清洗后的 `html` 字段不内联
  `<style>`；内联 `style` 属性经黑名单清洗后保留安全声明——只保证**脚本安全**，
  不保证**版式安全**（`position:fixed` 覆盖层、远程 `url(https://…)` 跟踪等仍可能
  保留），需要外壳隔离的宿主/导出器应使用更严格的白名单（如 `sanitize_css`）。
- Crater 中 `<ruby>` 按内联 `<span>` 布局、`rt/rp` 不进入合成文档，作者 CSS 里仅用
  `ruby` 标签选择器书写的规则不会命中（class/id 选择器仍保留）。超出 base 的宽度
  在包含它的最外层内联元素之后以兄弟 inline-block 占位（`height:0`，不抬高行盒；
  嵌套 `span/em` 内的 ruby 会冒泡到最外层内联元素之后，不再嵌在嵌套内联盒里；
  空 base ruby 不插入占位；占位是否参与折行仍取决于位置）。因此 Crater 对含
  注音加宽的块以 Null 的 `break_lines_with_extras` 行数模型作为下限
  （`max(crater_lines, null_ruby_lines)`）：只保证 Crater 不低于 Null；叶子元素块
  与 `#text` 段在常规宽度下已与 Null 对齐。列表项主段 marker 现在挂在 li 首个
  文本段的 marker span 上（li 含块级子时不再被块级子撑高），但 Null 未建模列表
  缩进与 marker 宽度、Crater 又把 margin 折入整数行盒，列表项段仍存在系统性背离；
  `/#contN` 续段不分配 marker，Crater 直接沿用 Null 行数（不做二次布局度量）。
  下限只保证 Crater ≥ Null，不保证 li 精确对齐。CSS 属性选择器只改写精确
  `[id="…"]`（保留 `i` 等 flag）；
  `[id^=]`/`[id*=]` 等其它运算符保持原样，作者规则可能失配。
- 合成文档直接丢弃 `hidden`/内联 `display:none` 子树（与 Null 可见性一致），因此
  这些节点不参与 Crater 的 `:nth-child` / `+` / `~` 兄弟序号；作者 CSS 规则
  隐藏的节点仍保留。margin 折入整数行盒导致 1 行短段落在 Crater 下常报告 2 行
  （`lines_from_total_height(content_h + margin_sum, lh)`）：正常页面内容高度
  ≥2 行时不会产生空碎片；若内容区高度不足 2 行，单行段落的整数行盒可能被分片
  逻辑拆成两页（按 `paginate` 分片逻辑推导，尚无像素级回归）。margin 折入也使
  短段落为主的章节 Crater/Null 行数比常恰好为 2.00；当前门禁区间 `[0.5, 2.5]`
  只能拦截明显塌缩或膨胀，改进方向是输出剔除 margin 的行数或补全逐章 Crater
  行数基线。
- 远程资源与字体文件加载仍只做到策略/告警与 `url()` 校验；不加载字体二进制；
  无像素级截图回归（当前有行盒级、祖先 CSS、真实行高、margin、marker 冲突、ruby 回归）。
