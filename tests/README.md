# 测试资产

仓库包含 `fixtures/`（项目自建）、`corpus/`（第三方公版 EPUB）与
`review-cases/`（由 `tools/gen_review_cases.py` 从零生成的行为等价复核样本）。
三套语料均为可再分发内容：`fixtures/` 与 `review-cases/` 为 Apache-2.0 自建，
`corpus/` 为明确标注来源的公版 EPUB；逐本许可与来源见各自 `manifest.json`。
注意：`review-cases/` 由本项目自己生成，不再具备独立第三方样本的证据强度；
独立对照目前只来自 `corpus/` 的两本公版 EPUB，后续应补充更多公版来源样本。

## fixtures

```text
tests/
├── fixtures/
│   ├── epub/            27 本最小 EPUB（由 tools/gen_fixtures.py 生成）
│   └── manifest.json    文件名、来源、许可、SHA-256 与期望值
├── corpus/
│   ├── epub/            2 本第三方公版 EPUB（含 Kobo 变体）
│   └── manifest.json    来源、许可、SHA-256 与期望值
└── review-cases/
    ├── books/           30 本自建复核样本（Apache-2.0）
    └── manifest.json    来源、许可、SHA-256 与期望值
```

生成与检查：

```bash
python3 tools/gen_fixtures.py          # 同时刷新每本 fixture 的 SHA-256
python3 tools/corpus_check.py --require-manifest --require-probe
```

两套生成器不能各自声称是唯一事实来源：`tools/gen_fixtures.py` 负责把
`src/epub/fixture.mbt::all_fixtures()` 的期望值落成磁盘文件与 manifest，
`tools/corpus_check.py` 再用内核探针按 manifest 逐本对账，并用 SHA-256
确认磁盘文件未被静默替换。三者任一不一致即门禁失败。

`--require-probe` 会调用 `tools/probe`，用真实内核解析磁盘上的 EPUB 并逐项对账。

`manifest.json` 记录每本书的：

- 文件名与相对路径；
- 生成方式（自建）与许可（Apache-2.0）；
- 期望的章节数 / 标题 / 目录条目数 / 资源数 / 告警。

## MoonBit 单元测试

单元测试不读这些文件，而是用 `src/epub/fixture.mbt` 在内存里构造 EPUB。
这样四端都能跑同一批断言：

```bash
moon test --target native
moon test --target js
moon test --target wasm
moon test --target wasm-gc
```

## 跨端一致性

`bash scripts/cross_target.sh` 会分别用 native / js / wasm-gc 运行
`apps/embed-demo`，再把输出逐字节比对。示例输出里包含分页结果、进度 JSON 和规则
命中统计，能覆盖大部分确定性逻辑。
