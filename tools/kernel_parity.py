#!/usr/bin/env python3
"""P0 验收：Python 导出器与 MoonBit 内核 JSON 门面逐项对账。

对同一本 EPUB 比较：
  1. 目录树（层级 / 标签 / 目标章索引或路径 / 片段）；
  2. 章节文本（去标签、去空白后逐章比较）；
  3. 锚点集合（XHTML 中的 @id）与内核锚点落页（必须在有效页范围）。

用法：
  python3 tools/kernel_parity.py                 # 扫描 fixtures / review-cases / corpus
  python3 tools/kernel_parity.py a.epub b.epub   # 只查指定书
"""
from __future__ import annotations

import html
import re
import sys
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_html as rh  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DIRS = [
    ROOT / "tests" / "fixtures" / "epub",
    ROOT / "tests" / "review-cases" / "books",
    ROOT / "tests" / "corpus" / "epub",
]


def strip_html(text: str) -> str:
    """与内核可见文本语义对齐：忽略 style/script，img 用 alt 参与可见文本。"""
    text = re.sub(r"(?is)<(style|script|rt|rp)\b[^>]*>.*?</\1>", "", text)

    def img_alt(m: re.Match) -> str:
        tag = m.group(0)
        am = re.search(r'\balt="([^"]*)"', tag)
        return html.unescape(am.group(1)) if am else ""

    text = re.sub(r"(?is)<img\b[^>]*>", img_alt, text)
    return html.unescape(re.sub(r"<[^>]+>", "", text))


def squash(text: str) -> str:
    return re.sub(r"\s+", "", text)


def chapter_text_from_kernel(ch: dict) -> str:
    if "text" in ch:
        return ch["text"]
    return "".join(b.get("text", "") for b in ch.get("blocks", []))


def check_one(path: Path) -> list[str] | None:
    """返回问题列表；None 表示负例/不可读样本，双方都拒绝时跳过。"""
    problems: list[str] = []
    try:
        py = rh.parse_epub(path)
    except Exception as exc:  # noqa: BLE001
        try:
            report = rh.kernel_report(path)
            eps = report.get("warnings", {}).get("epub", [])
            recovered = any("宽松模式" in w for w in eps)
            if report.get("chapters") and not recovered:
                return [f"{path.name}: Python 无法解析但内核成功：{exc}"]
        except Exception:  # noqa: BLE001
            pass
        return None
    try:
        report = rh.kernel_report(path)
    except Exception as exc:  # noqa: BLE001
        return [f"{path.name}: 内核报告失败：{exc}"]

    kchapters = report.get("chapters", [])
    ok_chapters = [c for c in kchapters if "error" not in c]
    if len(py["chapters"]) != len(ok_chapters):
        problems.append(
            f"{path.name}: 章节数不一致 Python={len(py['chapters'])} 内核={len(ok_chapters)}"
        )

    # 目录树
    kpath_to_idx = {
        c.get("chapter_path", ""): c.get("chapter_index", i)
        for i, c in enumerate(ok_chapters)
    }
    toc_source = report.get("toc", {}).get("source", "")
    kentries = report.get("toc", {}).get("entries", [])
    if toc_source == "spine-fallback":
        # 没有真实目录时，内核目录是 spine 合成视图；探针口径记 0 项
        kentries = []
    ky_toc = []
    for it in kentries:
        if it.get("hidden"):
            continue
        kpath = it.get("path", "")
        ky_toc.append(
            (
                int(it.get("level", 0)),
                it.get("label", ""),
                kpath_to_idx.get(kpath, kpath),
                urllib.parse.unquote(it.get("fragment", "")),
            )
        )
    py_toc = []
    for t in py.get("toc", []):
        p = t.get("path")
        target = t.get("idx") if p is None else kpath_to_idx.get(p, p)
        py_toc.append(
            (
                int(t.get("level", 0)),
                t.get("title", ""),
                target,
                urllib.parse.unquote(t.get("frag", "")),
            )
        )
    if len(py_toc) != len(ky_toc):
        problems.append(
            f"{path.name}: 目录项数不一致 Python={len(py_toc)} 内核={len(ky_toc)}"
            f" Python={py_toc[:4]} 内核={ky_toc[:4]}"
        )
    else:
        for i, (a, b) in enumerate(zip(py_toc, ky_toc)):
            if a != b:
                problems.append(f"{path.name}: 目录第 {i} 项不一致 Python={a} 内核={b}")
                break

    # 章节文本
    for i, (pc, kc) in enumerate(zip(py["chapters"], ok_chapters)):
        pt = squash(strip_html(pc.get("html", "")))
        kt = squash(chapter_text_from_kernel(kc))
        if pt != kt:
            # 允许整章正文一方为空时的明确报错
            n = min(len(pt), len(kt))
            at = next((j for j in range(n) if pt[j] != kt[j]), n)
            problems.append(
                f"{path.name}: 第 {i} 章正文不一致（Python {len(pt)} 字，内核 {len(kt)} 字，"
                f"首个差异 @{at}: {pt[at:at+24]!r} vs {kt[at:at+24]!r}）"
            )

    # 锚点集合 + 落页范围
    for i, (pc, kc) in enumerate(zip(py["chapters"], ok_chapters)):
        py_ids = set(re.findall(r'\bid="([^"]+)"', pc.get("html", "")))
        k_ids = {a.get("id") for a in kc.get("anchors", [])}
        if py_ids != k_ids:
            missing = sorted(py_ids - k_ids)[:5]
            extra = sorted(k_ids - py_ids)[:5]
            problems.append(
                f"{path.name}: 第 {i} 章锚点集合不一致 缺={missing} 多={extra}"
            )
        pages = max(1, int(kc.get("page_count", 0)))
        for a in kc.get("anchors", []):
            pg = int(a.get("page", -1))
            if pg < 0 or pg >= pages:
                problems.append(
                    f"{path.name}: 第 {i} 章锚点 {a.get('id')!r} 落页越界 {pg}/{pages}"
                )
    return problems


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        books = [Path(a) for a in argv[1:]]
    else:
        books = []
        for d in DEFAULT_DIRS:
            if d.exists():
                books.extend(sorted(d.glob("*.epub")))
    if not books:
        print("没有找到 EPUB 样本")
        return 1
    bad = 0
    skipped = 0
    for path in books:
        problems = check_one(path)
        if problems is None:
            skipped += 1
            print(f"SKIP {path.name}（负例/不可读，双方一致拒绝）")
        elif problems:
            bad += 1
            print(f"FAIL {path.name}")
            for p in problems[:8]:
                print("  - " + p)
        else:
            print(f"OK   {path.name}")
    print(f"== 对账完成：{len(books)} 本，失败 {bad} 本，跳过 {skipped} 本 ==")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
