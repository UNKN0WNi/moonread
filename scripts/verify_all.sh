#!/usr/bin/env bash
# MoonRead 一键本地验证：把审查清单里的验证命令收敛到一处。
# CI 的 quality job 执行同一批 Python 门禁；test job 执行四端测试。
# 用法：
#   bash scripts/verify_all.sh            # 全部
#   MOONREAD_SKIP_HEAVY=1 bash scripts/verify_all.sh   # 跳过 prove / EPUBCheck
set -euo pipefail
cd "$(dirname "$0")/.."

export TOOLCHAIN_ENV_QUIET=1
source scripts/toolchain-env.sh

step() { printf '\n=== %s ===\n' "$1"; }
skip_heavy() { [ "${MOONREAD_SKIP_HEAVY:-0}" = "1" ]; }

step "moon fmt --check"
moon fmt --check

step "moon check --deny-warn (native)"
moon check --deny-warn

for target in native js wasm wasm-gc; do
  step "moon test --target $target"
  moon test --target "$target"
done

step "跨端一致性"
bash scripts/cross_target.sh

step "严格 JSON 自检"
python3 tools/validate_json.py

step "许可与 NOTICE"
python3 tools/check_license.py

step "码表生成物一致性"
python3 tools/gen_legacy_codecs.py --check

step "XML legacy 入口调用点"
python3 tools/check_legacy_entries.py

step "语料 manifest / 内核对账 / 断言自检"
python3 tools/corpus_check.py --corpus tests/corpus,tests/fixtures,tests/review-cases \
  --require-manifest --require-probe --self-test

step "复核样本生成器一致性"
python3 tools/gen_review_cases.py --check

step "内核 JSON 门面与 Python 导出器对账（P0）"
python3 tools/kernel_parity.py

step "HTML 导出器回归与安全门禁"
python3 tools/test_render_html.py

step "HTML 导出浏览器契约"
python3 tools/export_check.py

if ! skip_heavy; then
  step "EPUBCheck 5.3.0（需 Java 11+；未安装则 SKIP）"
  python3 tools/epubcheck.py
  step "形式化证明（需 SMT 求解器；未安装则 SKIP）"
  bash scripts/prove.sh
else
  step "跳过 EPUBCheck / prove（MOONREAD_SKIP_HEAVY=1）"
fi

step "全部完成"
