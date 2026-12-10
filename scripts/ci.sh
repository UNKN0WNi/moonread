#!/usr/bin/env bash
# 本地 / CI 主流程统一入口。
#
# 过去这个脚本自带一套「少 5 项门禁」的平行实现，还会在重型检查被跳过时
# 打印「完成」。现在它只转发到 verify_all.sh：两边跑的是同一批命令，
# 失败码也来自同一步，不再出现本地绿、CI 红却找不到差异的情况。
set -euo pipefail
cd "$(dirname "$0")/.."
exec bash scripts/verify_all.sh "$@"
