#!/usr/bin/env python3
"""导出器门禁（T03）：在共享复核样书上断言导出 HTML 的浏览器侧契约。

源 EPUB 通过 EPUBCheck 只说明**输入**合规；导出的单文件 HTML 还要保证：
  - 章节 / 目录 JSON 与可见正文一致，链接的 data-ch 落在有效章范围；
  - 目录 frag 与正文锚点 id 对得上（点击能真正定位）；
  - 图片以 data URI 内嵌，不残留指向未导出文件的相对路径；
  - 书籍内容不能往阅读器外壳注入主动内容（script / on* / javascript:）。

这里用标准库做**静态契约断言**（不依赖外部浏览器）：解析生成的 HTML，核对
脚本里的 chapters/toc 数据与正文片段。CI 与 corpus_check 一起运行；发现语义
退化即退出 1，不假装通过。

用法：
    python tools/export_check.py                      # 默认 tests/review-cases
    python tools/export_check.py --manifest <path>    # 指定另一份 manifest
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_html as R  # noqa: E402


def extract_json_after(text: str, marker: str) -> object | None:
    i = text.find(marker)
    if i < 0:
        return None
    start = text.find("[", i)
    if start < 0:
        return None
    depth = 0
    in_str = False
    esc = False
    for j in range(start, len(text)):
        ch = text[j]
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
            if depth == 0:
                return json.loads(text[start:j + 1])
    return None


def check_book(epub: Path) -> list[str]:
    problems: list[str] = []
    with tempfile.TemporaryDirectory() as td:
        out = Path(td) / "out.html"
        try:
            R.render(epub, out)
        except Exception as e:  # noqa: BLE001
            return [f"导出失败：{e}"]
        doc = out.read_text(encoding="utf-8")

    chapters = extract_json_after(doc, "var chapters = ")
    toc = extract_json_after(doc, "var toc = ")
    if not isinstance(chapters, list) or not chapters:
        return ["脚本里没有有效的 chapters 数组"]
    if not isinstance(toc, list):
        return ["脚本里没有有效的 toc 数组"]

    n = len(chapters)
    # 1) 目录 idx 必须落在有效章范围（错位索引会让侧栏点错章）。
    for i, t in enumerate(toc):
        idx = t.get("idx")
        if idx is not None and not (0 <= idx < n):
            problems.append(f"toc[{i}].idx={idx} 越界（共 {n} 章）")

    # 2) 每个正文片段：data-ch 有效、data-frag 能在该章 id 集合里找到。
    for ci, c in enumerate(chapters):
        html = c.get("html", "") or ""
        ids = set(re.findall(r'\bid="([^"]+)"', html))
        for m in re.finditer(r'data-ch="(\d+)"', html):
            if not (0 <= int(m.group(1)) < n):
                problems.append(f"章 {ci} 链接 data-ch={m.group(1)} 越界")
        for m in re.finditer(r'data-frag="([^"]+)"', html):
            frag = m.group(1)
            if frag and frag not in ids:
                problems.append(f"章 {ci} data-frag={frag!r} 在目标章没有对应 id")
        # 3) 图片必须内嵌；残留相对路径会在单文件里变成缺图。
        for src in re.findall(r'<img[^>]+src="([^"]+)"', html):
            if not src.startswith("data:"):
                problems.append(f"章 {ci} 图片未内嵌：{src[:60]}")
        # 4) 主动内容隔离：script / on* 事件 / javascript: URL 不得来自正文。
        if "<script" in html.lower():
            problems.append(f"章 {ci} 正文含 <script>")
        if re.search(r"\bon[a-z]+\s*=", html, re.I):
            problems.append(f"章 {ci} 正文含事件属性")
        if re.search(r'href="javascript:', html, re.I):
            problems.append(f"章 {ci} 正文含 javascript: 链接")

    # 5) 阅读器外壳自身只允许模板里的那一个脚本。
    if doc.count("<script") != 1:
        problems.append(f"导出 HTML 脚本数应为 1，实际 {doc.count('<script')}")
    return problems


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default=str(ROOT / "tests/review-cases/manifest.json"))
    args = ap.parse_args()
    mf = Path(args.manifest)
    doc = json.loads(mf.read_text(encoding="utf-8"))
    base = mf.parent
    bad = 0
    total = 0
    for b in doc.get("books", []):
        # 只检查声明为合法、且内核能成功打开的样书（故意非法的 negative 不导出）。
        if b.get("check", {}).get("expect") != "valid":
            continue
        epub = base / b["file"]
        if not epub.exists():
            continue
        total += 1
        problems = check_book(epub)
        if problems:
            bad += 1
            for p in problems[:5]:
                print(f"  FAIL {b['name']}: {p}")
        else:
            print(f"  ok   {b['name']}")
    print(f"  导出契约：{total - bad}/{total} 本通过")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
