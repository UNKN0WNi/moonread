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
| 4. 行盒→行数 | 按唯一 id 从布局树取块高度，文本块 `lines = round(height / line_height)`，保持 `height == lines * line_height` | `MeasuredBlock.block.lines` |
| 5. 分片 | 仍由 `src/paginate` 负责（crater fragmentation 公共 API 未纳入） | 分页片段 |

接入约束：

- 只影响 `measure` 的 `Crater` 分支；`Null` 的确定性输出与历史结果逐字节不变，
  四端测试与一致性脚本不受影响。
- 默认 `measure` 使用 `RenderOptions` 默认值；新增的 `measure_with_options`
  支持注入真实字形 advance（`GlyphMetrics`）、CJK 禁则/标点挤压、竖排与外部 CSS。
- 分页几何仍由 `src/paginate` 负责，Crater 只提供块高度/行盒数；结构路径仍由
  Null 遍历产出，规则断页与锚点身份保持不变。
- 行盒级回归样本见 `src/render/crater_test.mbt`（含外部 CSS 生效测试）。

## 4. 当前边界

- `src/zipio` **只是 ZIP 解压适配**（`hustcer/fzip`），与 crater 排版无关。
- Crater 适配为了复用 `src/render` 的块模型，对每个块合成独立文档后一次性布局，
  不是整章 DOM 的一次性布局；跨块 CSS 级联（后代/兄弟选择器）与真实浏览器
  仍有差异，后续可替换为单文档布局并保留同一接口。
- 远程资源与字体文件加载仍只做到策略/告警与 `url()` 规范化，未真正加载字体
  二进制；无像素级截图回归（当前为行盒级回归）。
