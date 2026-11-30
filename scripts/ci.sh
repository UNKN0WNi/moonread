#!/usr/bin/env bash
# MoonRead 本地 / CI 主流程：格式、四端编译、四端测试、跨端一致性、JSON 与语料自检。
set -euo pipefail
cd "$(dirname "$0")/.."

export TOOLCHAIN_ENV_QUIET=1
source scripts/toolchain-env.sh

step() { printf '\n=== %s ===\n' "$1"; }

step "moon fmt --check"
moon fmt --check

for target in native js wasm wasm-gc; do
  step "moon check --target $target --deny-warn"
  moon check --target "$target" --deny-warn

  step "moon test --target $target"
  moon test --target "$target"

  step "moon build --target $target"
  moon build --target "$target"
done

step "native / js / wasm-gc 输出一致性"
bash scripts/cross_target.sh

step "严格 JSON 自检"
python3 tools/validate_json.py

step "语料 manifest 自检与内核对账"
python3 tools/corpus_check.py --corpus tests/corpus,tests/fixtures,tests/review-cases --require-manifest --require-probe --self-test

step "语料合法性（EPUBCheck，需要 Java 11+ 与 epubcheck 5.3.0）"
# 没装检查器时这一步打印 SKIP 并以 0 退出（不带 --require），装了就必须过：
#   EPUBCHECK_JAR=/path/epubcheck.jar bash scripts/ci.sh
# 标准正例必须 0 错误，故意损坏的样书必须至少 1 个错误（见 tools/epubcheck.py）。
python3 tools/epubcheck.py

step "形式化证明"
bash scripts/prove.sh

step "完成"
