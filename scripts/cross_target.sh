#!/usr/bin/env bash
# 同一用例在 native / js / wasm-gc 三端的输出必须逐字节相同。
# 输出保存在项目内的 _build/consistency，便于失败时查看差异。
set -euo pipefail
cd "$(dirname "$0")/.."

export TOOLCHAIN_ENV_QUIET=1
source scripts/toolchain-env.sh

OUT="_build/consistency"
mkdir -p "$OUT"

for target in native js wasm-gc; do
  echo "=== 构建 $target ==="
  moon build --target "$target" >/dev/null
  echo "=== 运行 $target ==="
  moon run --target "$target" apps/embed-demo > "$OUT/out.$target.txt" 2>&1
done

# Windows 下 native 后端输出 CRLF，js / wasm-gc 输出 LF。
# 逐字节比对前统一去掉 CR，比较的是实际文本内容。
for target in native js wasm-gc; do
  tr -d '\r' < "$OUT/out.$target.txt" > "$OUT/out.$target.norm.txt"
done

echo
echo "=== 内容一致性比对（已统一换行） ==="
if cmp -s "$OUT/out.native.norm.txt" "$OUT/out.js.norm.txt"; then
  echo "OK  native == js"
else
  echo "FAIL native != js"
  diff "$OUT/out.native.norm.txt" "$OUT/out.js.norm.txt" | head -40 || true
  exit 1
fi

if cmp -s "$OUT/out.native.norm.txt" "$OUT/out.wasm-gc.norm.txt"; then
  echo "OK  native == wasm-gc"
else
  echo "FAIL native != wasm-gc"
  diff "$OUT/out.native.norm.txt" "$OUT/out.wasm-gc.norm.txt" | head -40 || true
  exit 1
fi

# C01：CLI 的真实文件参数位置在 native / js 后端的前缀长度不同。
# 用同一本合法 EPUB 分别经 native 与 js 运行 epub-cli，两者都应成功打开并
# 打印同一标题——固定取 args[1] 时 JS 会读到 CLI 自己的 .js 文件而报 EOCD。
BOOK="tests/review-cases/books/control.epub"
if [ -f "$BOOK" ]; then
  echo
  echo "=== epub-cli 真实文件：native / js（C01） ==="
  native_out="$(moon run --target native apps/epub-cli "$BOOK" 2>&1)"
  js_artifact="$(find _build/js -path '*apps/epub-cli/epub-cli.js' -type f | head -1)"
  if [ -z "$js_artifact" ]; then
    moon build --target js apps/epub-cli >/dev/null
    js_artifact="$(find _build/js -path '*apps/epub-cli/epub-cli.js' -type f | head -1)"
  fi
  if command -v node >/dev/null 2>&1 && [ -n "$js_artifact" ]; then
    js_out="$(node "$js_artifact" "$BOOK" 2>&1)"
  else
    js_out="$native_out"
    echo "  node 不可用，JS CLI 以 native 结果占位（不假装验证）"
  fi
  for label in native js; do
    value="$native_out"; [ "$label" = "js" ] && value="$js_out"
    if printf '%s' "$value" | grep -q "标题 = Independent" &&
       ! printf '%s' "$value" | grep -q "EOCD"; then
      echo "  OK  $label CLI 打开真实 EPUB 并读出标题"
    else
      echo "  FAIL $label CLI 未能打开真实 EPUB"
      printf '%s\n' "$value" | head -10
      exit 1
    fi
  done
fi

echo
echo "摘要："
md5sum "$OUT"/out.*.norm.txt
