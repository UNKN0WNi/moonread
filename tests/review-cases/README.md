# MoonRead EPUB 复核样本（自建）

本目录 30 本最小 EPUB 全部由 `tools/gen_review_cases.py` 从零生成，
许可为 Apache-2.0，来源与 SHA-256 见 `manifest.json`。
它们覆盖原复核报告涉及的最小行为场景（属性转义、内部标记、列表/表格、
UTF-16 OPF/CSS、UTF-8 BOM、OCF 前缀、容器路径编码、目录别名/辅助页、
页列表、SVG 向量页等）。

注意：这些样本由本项目自己生成，不再具备独立第三方样本的证据强度；
它们只保证原复核场景的回归可复现。独立对照请以 tests/corpus/ 中来源明确
的公版 EPUB（或后续补充的 Project Gutenberg 等公版书）为准。

```bash
python3 tools/gen_review_cases.py          # 重新生成并刷新 SHA-256
python3 tools/gen_review_cases.py --check  # 校验文件与 manifest 一致
python3 tools/corpus_check.py --require-manifest --require-probe
```
