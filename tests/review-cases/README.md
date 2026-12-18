# MoonRead EPUB 复核样本（自建）

本目录 30 本最小 EPUB 全部由 `tools/gen_review_cases.py` 从零生成，
许可为 Apache-2.0，来源与 SHA-256 见 `manifest.json`。
它们覆盖原复核报告涉及的最小行为场景（属性转义、内部标记、列表/表格、
UTF-16 OPF/CSS、UTF-8 BOM、OCF 前缀、容器路径编码、目录别名/辅助页、
页列表、SVG 向量页等）。

```bash
python3 tools/gen_review_cases.py          # 重新生成并刷新 SHA-256
python3 tools/gen_review_cases.py --check  # 校验文件与 manifest 一致
python3 tools/corpus_check.py --require-manifest --require-probe
```
