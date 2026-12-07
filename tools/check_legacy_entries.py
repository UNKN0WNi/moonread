#!/usr/bin/env python3
"""XML-07：约束 legacy 兼容入口的生产调用点。

XML-07 把 tag_is / attr_ci / element_is / plain_attr 改成大小写与命名空间
敏感，另开三个显式 legacy 入口供历史脏语料回退。这些入口只有被有意识地、
在少数位置使用才安全；一旦被普通代码随便调用，大小写敏感的语义就被悄悄
绕开。本门禁把生产调用点钉成白名单：新增调用必须显式扩大下面的清单，
从而在 review 时强制回答「这条路径为什么允许脏写法」。

测试文件里的调用不计入：它们正是用来验证兼容入口本身行为的。
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "src"
APPS = ROOT / "apps"
TOOLS = ROOT / "tools"

# 每个 legacy 入口允许出现的文件:行内容片段。改动必须同步更新本清单。
ALLOWED: dict[str, dict[str, tuple[str, ...]]] = {
    "element_is_legacy": {
        "src/epub/parse.mbt": ('@xml.element_is_legacy(el, "nav", @xml.XHTML_NS)',),
        # 本门禁脚本的 ALLOWED 清单本身包含该字符串，不算生产调用。
        "tools/check_legacy_entries.py": ("element_is_legacy",),
    },
    "tag_is_forgiving": {},
    "attr_ci_forgiving": {},
}


def main() -> int:
    errors: list[str] = []
    for name, allowed_files in ALLOWED.items():
        found: dict[str, list[tuple[int, str]]] = {}
        for base in (SRC, APPS, TOOLS):
            if not base.is_dir():
                continue
            for path in base.rglob("*"):
                if path.suffix not in (".mbt", ".py"):
                    continue
                if "test" in path.name.lower():
                    continue
                rel = path.relative_to(ROOT).as_posix()
                for lineno, line in enumerate(
                    path.read_text(encoding="utf-8").splitlines(), 1
                ):
                    # 跳过定义处本身（pub fn xxx）与注释行。
                    stripped = line.strip()
                    if stripped.startswith("pub fn ") or stripped.startswith("//"):
                        continue
                    if re.search(r"\b" + re.escape(name) + r"\s*\(", line):
                        found.setdefault(rel, []).append((lineno, stripped))

        for rel, sites in found.items():
            for lineno, text in sites:
                permitted = allowed_files.get(rel, ())
                if not any(snippet in text for snippet in permitted):
                    errors.append(
                        f"{name} 未授权的生产调用点 {rel}:{lineno}: {text}"
                    )

        # 白名单里列了但已不存在的调用点也要报，避免清单与代码脱节。
        for rel, snippets in allowed_files.items():
            texts = [t for _, t in found.get(rel, [])]
            for snippet in snippets:
                if not any(snippet in t for t in texts):
                    errors.append(
                        f"{name} 白名单条目已失效（代码里找不到）: {rel} :: {snippet}"
                    )

    if errors:
        for e in errors:
            print("FAIL: " + e)
        print(
            "提示：新增 legacy 入口调用必须有意为之，并同步更新 "
            "tools/check_legacy_entries.py 的 ALLOWED 清单。"
        )
        return 1
    print("OK: legacy 兼容入口的生产调用点与白名单一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())
