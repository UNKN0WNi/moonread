# MoonRead

[![CI](https://github.com/UNKN0WNi/moonread/actions/workflows/ci.yml/badge.svg)](https://github.com/UNKN0WNi/moonread/actions/workflows/ci.yml)

一个用 MoonBit 编写、可嵌入任何宿主的 EPUB / 漫画阅读内核。它解析容器格式、管理阅读语义（分页、目录、书签、进度、规则），把实际绘制交给渲染后端，并可整体编译为 wasm。

## 演示视频

[![MoonRead 演示视频（点击观看完整 MP4）](docs/moonread-promo-preview.gif)](https://github.com/UNKN0WNi/moonread/blob/main/docs/moonread-promo.mp4)

上方为循环播放的动图预览；点击图片可打开 [完整 MP4（1920×1080，33 秒）](https://github.com/UNKN0WNi/moonread/blob/main/docs/moonread-promo.mp4)，使用 GitHub 内置视频播放器观看，或[直接下载原片](https://raw.githubusercontent.com/UNKN0WNi/moonread/main/docs/moonread-promo.mp4)。

## Features

- **真实文件解析**：通过 `hustcer/fzip` 从磁盘直接解压 `.epub` / `.cbz`，解析 OPF、NCX、nav 目录与 DRM 标记
- **完整阅读语义**：分页（含四条不变式）、目录树、书签、进度定位、JSON 规则引擎与严格配置校验
- **可嵌入**：`core` 门面不依赖 UI 框架，四端（native / js / wasm / wasm-gc）可编译
- **开箱即看的示范**：附带独立工具，一条命令把任意 EPUB 渲染成可翻章的单文件 HTML（仅需 Python）
- **质量门禁**：CI 覆盖格式、四端测试、跨端一致性与数据自检

## 环境要求与安装

- **MoonBit 工具链**：`moonc >= v1.0.0-rc3`（CI 钉 `moon 0.1.20261218`，对应 `moonc v1.0.0-rc3+59b6157b9`；用 `moon version --all` 查看本机版本）
- **Python 3.11+**：仅可选语料对账 / HTML 导出 / EPUBCheck 脚本需要
- **Node.js 18+**：仅 JS 目标与 `packages/moonread-kernel` 需要

```bash
git clone https://github.com/UNKN0WNi/moonread.git
cd moonread
moon update                # 刷新 registry index / 拉取依赖
moon check --deny-warn     # 编译检查
moon test --target native  # 单元测试
```

库的模块坐标是 `UNKN0WNi/moonread`，已发布到 mooncakes.io（`0.1.0`）：

```bash
moon add UNKN0WNi/moonread@0.1.0
```

也可以直接 clone 本仓库，利用 `moon.work.json` 作为本地模块 / 工作区使用。

维护者发布新版本前确认 `moon version --all` 的 `moonc >= v1.0.0-rc3`，然后：

```bash
moon login          # 登录 mooncakes.io
moon check --deny-warn
moon publish        # 发布 UNKN0WNi/moonread@<moon.mod version>
```

## Quick Start

### 可复现的内核示例

```bash
# 内存构造 EPUB：打开 → 目录 → 分页 → 进度往返 → 规则命中（无需外部文件）
moon run --target native apps/embed-demo

# 读取磁盘上的真实 EPUB（仓库自带夹具）并打印元数据 / 目录 / 逐章分页
moon run --target native apps/epub-cli tests/fixtures/epub/epub3-basic.epub

# 输出完整 JSON 报告（元数据、目录树、章节文本、分页、锚点落页）
moon run --target native apps/kernel-json tests/fixtures/epub/epub3-basic.epub
```

最小嵌入示例见 [`apps/embed-demo/main.mbt`](apps/embed-demo/main.mbt)（只用 `core` API 完成
打开书 → 读元数据 → 出目录 → 分页 → 逐页输出 → 保存/恢复进度）。

### 渲染一本 EPUB

不需要 MoonBit，只要有 Python 3：

```bash
python3 tools/render_html.py /path/to/book.epub
```

生成的 `.html` 与 EPUB 同目录，用浏览器打开即可：左侧目录跳转、中文排版、键盘 `←` `→` 翻页、可调字号与夜间模式。手动指定输出位置用 `-o`：

```bash
python3 tools/render_html.py book.epub -o ./preview.html
```

> 这是一个**独立示范工具**，用 Python 标准库解析 EPUB，不调用 MoonBit 内核。下面是内核本身的用法。

### 用内核打开真实 EPUB

```bash
# 安装 MoonBit: https://www.moonbitlang.com/download/
moon run --target native apps/epub-cli /path/to/book.epub
# JS 目标同样可用（书路径取最后一个参数，与 native 一致）
node _build/js/debug/build/apps/epub-cli/epub-cli.js /path/to/book.epub
```

从磁盘读真实字节 → fzip 解压 → 内核打开 → 打印元数据、目录和逐章分页报告。
native 与 JS 的 `@env.args()` 前缀长度不同（Node 的 `process.argv` 多一个脚本名），
CLI 统一取末位作为书路径，两个后端都能直接打开合法 EPUB。

### 跑示例与验证

```bash
moon run --target native apps/embed-demo   # 内存示例
moon test --target native                  # 单元测试（JS / wasm / wasm-gc 同样支持）
moon test --target js
moon test --target wasm
moon test --target wasm-gc
bash scripts/ci.sh                         # 全部本地检查（等价 CI quality + test）
```

可选重型校验（需要 Java 11+ / EPUBCheck 5.3.0 与 SMT 求解器）：

```bash
python3 tools/epubcheck.py --jar /path/to/epubcheck.jar
bash scripts/setup_solver.sh && bash scripts/prove.sh
```

## Desktop app

想要即下即读的 Windows 桌面版？[MoonRead Desktop](https://github.com/UNKN0WNi/moonread-desktop) 复用本项目的 EPUB 解析规则，提供约 13 MB 的绿色单文件 `MoonRead.exe`——免安装、不写注册表，界面用系统 WebView2 渲染，不打包浏览器内核。[下载](https://github.com/UNKN0WNi/moonread-desktop/releases)。

> 需要 Windows 10/11 与 WebView2 Runtime（Win11 与较新 Win10 默认自带）。当前解析为纯文本 + 目录，不含图片排版与 DRM。

## Documentation

- [架构](docs/ARCHITECTURE.md) — 分层、依赖方向与关键取舍
- [分页](docs/PAGINATION.md) — 策略、不变式与术语
- [EPUB 标准符合性声明](docs/EPUB-CONFORMANCE.md) — 支持终点、规范条款与合法输入/预期结果
- [EPUB 覆盖范围](docs/EPUB-COVERAGE.md) — 支持的能力与边界
- [渲染后端](docs/RENDER-BACKEND.md) — `Backend::Null` 与 Crater 0.19.3 接入
- [迭代计划与执行记录](docs/ITERATION-PLAN.md) — P0/P1/P2 逐项状态与验收
- [开发指南](docs/DEV-GUIDE.md) — 包清单约定、命令与配置说明
- [示例配置与规则](examples/) · [JSON Schema](schema/)

## Status

本仓库交付的是**阅读内核 + 最小 CLI + JSON 门面**，不是完整阅读器应用；桌面壳见 [MoonRead Desktop](https://github.com/UNKN0WNi/moonread-desktop)，Web 壳由宿主提供。DRM / 加密 EPUB 会显式拒绝（不解密）。`Backend::Crater` 已接入 crater 0.19.3（单文件适配，可做真实行盒度量）；`Backend::Null` 仍是四端逐字节一致的确定性近似。安全边界与报告方式见 `SECURITY.md`。

新增能力：`core` 提供字节/JSON 门面（`open_book_from_bytes` / `book_report_to_json` 等），`render_html.py --kernel` 与 `tools/kernel_parity.py` 可对账目录/章节文本/锚点落页；CJK 禁则与标点挤压、竖排度量、ruby；跨章全文搜索与用户高亮/批注（默认上限为公开常量 `core.SEARCH_DEFAULT_LIMIT = 100`）；多栏分页、可配置孤行/寡行；漫画 PNG/JPEG/WebP 图像头解析；npm 包骨架 `packages/moonread-kernel` 与 WIT 接口 `sdk/wit/moonread.wit`。

当前验证：四端 `moon check --deny-warn` 零警告、四端测试通过、native / js / wasm-gc 输出一致，JSON 校验、`moon prove` 形式化证明，以及自建与复核样书的内核对账全部通过。语料断言按章定位、标签/目标/层级/属性成对校验（`tools/corpus_check.py --self-test` 可检出互换目标与跨章顶替），拼错的断言键会被 manifest 校验拒绝。`tests/fixtures/manifest.json` 与 `tests/review-cases/manifest.json` 逐本声明了 EPUBCheck 期望，由 `tools/epubcheck.py` 对两份清单执行。HTML 导出器另有 `tools/test_render_html.py`（H01–H16 回归）与 `tools/export_check.py`（浏览器侧导航/锚点/资源/隔离契约门禁），均在 CI 中运行。

## License

Apache-2.0。根目录 `LICENSE` 是来自 <https://www.apache.org/licenses/LICENSE-2.0>、与 OSI 批准条目逐字节一致的未删改原文（SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`），版权归属声明见 `NOTICE`。`tools/check_license.py` 在 CI 中校验这一一致性，防止出现实质删改的变体。

语料来源：28 本自建 fixture 的许可与逐本 SHA-256 见 `tests/fixtures/manifest.json`；2 本第三方公版 EPUB 的来源 URL 与 SHA-256 见 `tests/corpus/manifest.json`；30 本复核样本已全部替换为 `tools/gen_review_cases.py` 从零生成的自建 EPUB（Apache-2.0），逐本来源、许可与 SHA-256 见 `tests/review-cases/manifest.json`。全部 60 本语料都由 `tools/corpus_check.py` 校验哈希，缺失或改动即失败。

证据强度说明：把 30 本第三方复核样本替换为自建等价样本清除了许可隐患，但**削弱了独立第三方一致性证据**——这部分现在只能证明回归可复现，不能再作为外部样本交叉验证；当前独立对照仅剩 `tests/corpus/` 的 2 本来源明确公版 EPUB，后续应补充更多 Project Gutenberg 等公版书作为独立对照。
