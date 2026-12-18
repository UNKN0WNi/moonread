#!/usr/bin/env bash
# 构建 @moonread/kernel 的 JS 产物并复制到 packages/moonread-kernel/dist。
# 只打包本仓库编译产物，不执行 npm publish（发布需要维护者显式授权）。
set -euo pipefail
cd "$(dirname "$0")/.."
export TOOLCHAIN_ENV_QUIET=1
source scripts/toolchain-env.sh

moon build --target js apps/kernel-json >/dev/null
moon build --target wasm-gc apps/kernel-json >/dev/null

PKG="packages/moonread-kernel"
mkdir -p "$PKG/dist"
JS_ART="$(find _build/js -path '*apps/kernel-json/kernel-json.js' -type f | head -1)"
if [ -z "$JS_ART" ]; then
  echo "找不到 JS 产物" >&2
  exit 1
fi
cp "$JS_ART" "$PKG/dist/kernel-json.js"
if [ -f "${JS_ART}.map" ]; then
  cp "${JS_ART}.map" "$PKG/dist/kernel-json.js.map"
fi
echo "npm 包产物已生成：$PKG/dist/kernel-json.js"
echo "wasm-gc 产物在 _build/wasm-gc/debug/build/apps/kernel-json/（供 sdk/wit 宿主绑定使用）"
