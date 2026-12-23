#!/usr/bin/env python3
"""语料批量解析回归。

对每个语料目录读 `manifest.json`，把期望值与内核输出对账。
本脚本**不实现 EPUB 解析**——它只负责：
  1. 校验 manifest 自身合法（严格 JSON + 必填字段）；
  2. 调用 `moon run tools/probe` 之类的内核导出程序（若存在）拿实际值；
  3. 输出差异表。

当内核导出程序不存在时，退化为「只做 manifest 自检 + 文件存在性检查」，
并明确打印 skip 原因，不假装通过。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REQUIRED = ["file", "license", "source", "sha256", "expect"]
REQUIRED_EXPECT = ["title", "chapters", "toc_items", "resources"]

# 定向断言：每本关键样本保留一条能区分「读者真看到」与「计数碰巧对上」的证据。
# 期望值写在 manifest 的 verify 段，实际值由 tools/probe 从内核导出。
VERIFY_FIELDS = (
    "chapter_text",
    "chapter_text_exact",
    "chapter_titles",
    "toc_labels",
    "toc_targets",
    "nodes",
    "attrs",
    "title_equals",
    "modified_equals",
    "open_error_contains",
    "min_blocks",
    "min_pages_total",
    # T01：按章定位 + 稳定 ID 的有序结构断言，标签/目标/层级/属性成对校验。
    "toc_entries",
    "toc_entry_at",
    "nodes_at",
    "attrs_at",
    # REN-03/PAG-01：锚点落在真实页上（章内页序号，0 起），
    # 防止行内合并/强制断页这类改动把段首锚点推到末页。
    "anchor_page_at",
    # Null 后端逐章总行数（与 manifest.crater.chapter_lines 对照时区分后端口径）。
    "chapter_lines",
)


def validate_verify_spec(spec, tag: str) -> list[str]:
    """T02：拼错的断言键不能悄悄退化成「没有断言」。

    返回问题列表：未知 assertion 键必须报错；非空 verify 若没有任何有效检查
    也必须报错（例如把 chapter_text_exact 拼错后，verify_checks 会返回空）。
    """
    problems: list[str] = []
    if spec is None:
        return problems
    if not isinstance(spec, dict):
        problems.append(f"{tag}: verify 必须是对象，实际 {type(spec).__name__}")
        return problems
    if not spec:
        return problems
    unknown = [k for k in spec if k not in VERIFY_FIELDS]
    for k in unknown:
        problems.append(f"{tag}: verify 含未知 assertion 键 {k!r}")
    # 至少要有一条能被 verify_checks 真正执行的检查。
    effective = [k for k in spec if k in VERIFY_FIELDS]
    if not effective:
        problems.append(
            f"{tag}: verify 非空但没有有效 assertion（键 {sorted(spec)}）——"
            "疑似拼写错误，拒绝静默跳过"
        )
    return problems


def verify_self_test():
    """用「删中段」「删光输出」两条负例检验定向断言本身能区分对错。"""
    good = {
        "title": "T",
        "modified": "m",
        "pages_total": 1,
        "chapter_texts": ["FirstMiddleLast", ""],
        "chapter_nodes": [[["strong", "Bold"]]],
        "open_error": "OPF 解析失败",
    }
    cases = [
        ({"chapter_text": [["First", "Middle", "Last"]]}, good, True),
        ({"chapter_text": [["First", "Middle", "Last"]]},
         {**good, "chapter_texts": ["FirstLast", ""]}, False),  # 删中段
        ({"chapter_text": [["First", "Middle", "Last"]]},
         {**good, "chapter_texts": ["", ""]}, False),  # 删光输出
        ({"chapter_text": [["Last", "First"]]}, good, False),  # 错序
        ({"nodes": [["strong", "Bold"]]}, good, True),
        ({"nodes": [["strong", "Bold"]]}, {**good, "chapter_nodes": [[]]}, False),
        ({"open_error_contains": "OPF"}, good, True),
        ({"open_error_contains": "OPF"}, {**good, "open_error": ""}, False),
    ]
    # T01：目录条目目标互换 / 层级错放必须被有序三元组检出。
    toc_good = {
        "toc_entries": [[0, "A", "a.xhtml"], [0, "B", "b.xhtml"]],
        "chapter_nodes": [
            [["strong", "Bold"], ["p", "One"]],
            [["em", "Italic"]],
        ],
        "chapter_attrs": [[["p", "id", "one"]], []],
        "anchor_pages": [[["one", 0]], []],
    }
    cases += [
        ({"toc_entries": [[0, "A", "a.xhtml"], [0, "B", "b.xhtml"]]}, toc_good, True),
        # 互换 A、B 的目标——旧版分开核对 labels/targets 集合时全过，新版必须失败。
        ({"toc_entries": [[0, "A", "a.xhtml"], [0, "B", "b.xhtml"]]},
         {**toc_good, "toc_entries": [[0, "A", "b.xhtml"], [0, "B", "a.xhtml"]]}, False),
        # 层级错放也要失败。
        ({"toc_entries": [[0, "A", "a.xhtml"], [0, "B", "b.xhtml"]]},
         {**toc_good, "toc_entries": [[0, "A", "a.xhtml"], [1, "B", "b.xhtml"]]}, False),
        ({"toc_entry_at": [[1, 0, "B", "b.xhtml"]]}, toc_good, True),
        ({"toc_entry_at": [[1, 0, "B", "a.xhtml"]]}, toc_good, False),
        # 节点跨章顶替：第 1 章没有 em，不能用第 2 章的 em 代过。
        ({"nodes_at": [[0, "strong", "Bold"]]}, toc_good, True),
        ({"nodes_at": [[0, "em", "Italic"]]}, toc_good, False),
        ({"attrs_at": [[0, "p", "id", "one"]]}, toc_good, True),
        ({"attrs_at": [[0, "p", "id", "two"]]}, toc_good, False),
        # REN-03：锚点被推到末页（行内合并回归）必须被语料级断言检出。
        ({"anchor_page_at": [[0, "one", 0]]}, toc_good, True),
        ({"anchor_page_at": [[0, "one", 9]]}, toc_good, False),
        ({"anchor_page_at": [[1, "one", 0]]}, toc_good, False),  # 锚点跨章顶替
    ]
    for spec, evidence, expected in cases:
        results = verify_checks(spec, evidence)
        passed = bool(results) and all(ok for _, ok in results)
        if passed != expected:
            raise AssertionError(f"断言自检失败：{spec!r} / {evidence!r}")
    # T02：未知键与非空但无有效断言必须被 manifest 校验拦下。
    vbad = validate_verify_spec({"chapter_text_exacte": ["x"]}, "books/bad.epub")
    if not vbad:
        raise AssertionError("T02 自检失败：拼错的断言键未被拒绝")
    if validate_verify_spec({"chapter_text": [["x"]]}, "books/ok.epub"):
        raise AssertionError("T02 自检失败：合法断言被误拒")
    print("== 断言自检：删中段/互换目标/跨章顶替/拼错断言键均可被检出 ==")


def verify_checks(spec, got):
    """返回 [(断言名, 是否通过)]；空 list 表示这本书没有定向断言。"""
    out = []
    if not isinstance(spec, dict) or not spec:
        return out

    def add(name, ok):
        out.append((name, bool(ok)))

    texts = got.get("chapter_texts", []) or []
    nodes = got.get("chapter_nodes", []) or []
    attrs = got.get("chapter_attrs", []) or []
    labels = got.get("toc_labels", []) or []
    targets = got.get("toc_targets", []) or []
    entries = got.get("toc_entries", []) or []
    pages = got.get("chapter_pages", []) or []

    for field in VERIFY_FIELDS:
        if field not in spec:
            continue
        want = spec[field]
        if field == "chapter_text":
            for i, needles in enumerate(want):
                text = texts[i] if i < len(texts) else ""
                cursor = 0
                for needle in needles:
                    at = text.find(needle, cursor)
                    add(f"chapter_text[{i}]~{needle}", at >= 0)
                    cursor = at + len(needle) if at >= 0 else cursor
        elif field == "chapter_text_exact":
            for i, needle in enumerate(want):
                text = texts[i].strip() if i < len(texts) else ""
                add(f"chapter_text_exact[{i}]={needle}", text == needle)
        elif field == "chapter_titles":
            for i, needle in enumerate(want):
                title = got.get("chapter_titles", [])[i] if i < len(got.get("chapter_titles", [])) else ""
                add(f"chapter_titles[{i}]={needle}", title == needle)
        elif field in ("toc_labels", "toc_targets"):
            pool = labels if field == "toc_labels" else targets
            for needle in want:
                if field == "toc_labels":
                    ok = any(needle in str(v) for v in pool)
                else:
                    ok = needle in pool
                add(f"{field}~{needle}", ok)
        elif field == "toc_entries":
            # T01：按 depth-first 顺序，[level, label, target] 三元组整条比对。
            # 互换两个条目的目标 / 错放层级都会失败——旧版分开核对集合不会。
            for i, triple in enumerate(want):
                got_triple = entries[i] if i < len(entries) else None
                add(f"toc_entries[{i}]={triple}", got_triple == list(triple))
        elif field == "toc_entry_at":
            # [index, level, label, target]：只断言指定序号的那一条，稳定序号定位。
            for spec in want:
                i, level, label, target = spec
                got_triple = entries[i] if 0 <= i < len(entries) else None
                add(f"toc_entry_at[{i}]={[level, label, target]}",
                    got_triple == [level, label, target])
        elif field == "nodes_at":
            # [chapter_index, name, text]：节点必须出现在**指定章**，不能跨章顶替。
            for spec in want:
                i, name, text = spec
                chapter = nodes[i] if 0 <= i < len(nodes) else []
                add(f"nodes_at[{i}]={[name, text]}", [name, text] in chapter)
        elif field == "attrs_at":
            # [chapter_index, tag, attr, value]：属性按章定位，错误章的节点不能代过。
            for spec in want:
                i, tag, key, value = spec
                chapter = attrs[i] if 0 <= i < len(attrs) else []
                add(f"attrs_at[{i}]={[tag, key, value]}", [tag, key, value] in chapter)
        elif field == "nodes":
            flat = [pair for chapter in nodes for pair in chapter]
            for pair in want:
                add(f"nodes={pair}", pair in flat)
        elif field == "attrs":
            flat = [triple for chapter in attrs for triple in chapter]
            for triple in want:
                add(f"attrs={triple}", triple in flat)
        elif field == "title_equals":
            add(f"title={want}", got.get("title") == want)
        elif field == "modified_equals":
            add(f"modified={want}", got.get("modified") == want)
        elif field == "open_error_contains":
            add(f"open_error~{want}", want in got.get("open_error", ""))
        elif field == "min_blocks":
            i, n = want
            blocks = pages[i].get("blocks", 0) if i < len(pages) else 0
            add(f"min_blocks[{i}]>={n}", blocks >= n)
        elif field == "min_pages_total":
            add(f"min_pages_total>={want}", got.get("pages_total", 0) >= want)
        elif field == "anchor_page_at":
            # 每条断言 [chapter_index, id, page]：锚点必须在指定章、指定页。
            anchors = got.get("anchor_pages") or []
            for i, anchor, page in want:
                actual = None
                if i < len(anchors):
                    for pair in anchors[i]:
                        if pair[0] == anchor:
                            actual = pair[1]
                            break
                add(f"anchor_page_at[{i}]={anchor}@{page}", actual == page)
        elif field == "chapter_lines":
            got_lines = got.get("chapter_lines") or []
            add(f"chapter_lines={want}", got_lines == list(want))
    return out


def load_strict(p: Path):
    return json.loads(p.read_text(encoding="utf-8"))


def check_manifests(corpus_dirs):
    problems = []
    entries = []
    for d in corpus_dirs:
        mf = d / "manifest.json"
        if not mf.exists():
            problems.append(f"{mf.relative_to(ROOT)}: 缺少 manifest.json")
            continue
        try:
            doc = load_strict(mf)
        except Exception as e:  # noqa: BLE001
            problems.append(f"{mf.relative_to(ROOT)}: 非法 JSON：{e}")
            continue
        books = doc.get("books", [])
        if not isinstance(books, list):
            problems.append(f"{mf.relative_to(ROOT)}: books 必须是数组")
            continue
        for i, b in enumerate(books):
            tag = f"{mf.relative_to(ROOT)} books[{i}]"
            for k in REQUIRED:
                if k not in b:
                    problems.append(f"{tag}: 缺少必填字段 {k!r}")
            digest = b.get("sha256", "")
            if digest and (
                len(digest) != 64 or
                any(c not in "0123456789abcdef" for c in digest)
            ):
                problems.append(f"{tag}: sha256 必须是 64 位小写十六进制")
            exp = b.get("expect", {})
            if isinstance(exp, dict):
                for k in REQUIRED_EXPECT:
                    if k not in exp:
                        problems.append(f"{tag}: expect 缺少 {k!r}")
            problems.extend(validate_verify_spec(b.get("verify"), tag))
            if "crater" in b and not isinstance(b["crater"], dict):
                problems.append(f"{tag}: crater 期望必须是对象")
            book_path = (d / b.get("file", "")).resolve()
            if not book_path.exists():
                problems.append(f"{tag}: 语料文件不存在 {b.get('file')}")
            entries.append((tag, d, b))
    return entries, problems


def run_kernel_probe(dirs, crater: bool = False, timeout: int = 300):
    """调用内核导出程序；跑不起来则返回 None。"""
    cmd = ["moon", "run", "--target", "native", "tools/probe"]
    if crater:
        cmd.append("--crater")
    cmd += [str(d.relative_to(ROOT)) for d in dirs]
    try:
        out = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=timeout)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return None
    if out.returncode != 0:
        print("  probe stderr:", out.stderr.strip()[:400])
        return None
    text = out.stdout.strip()
    if not text.startswith("{"):
        return None
    return json.loads(text)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--corpus", default="tests/corpus,tests/fixtures,tests/review-cases"
    )
    ap.add_argument(
        "--require-manifest",
        action="store_true",
        help="manifest 缺失或不合法即失败（CI 默认开启）",
    )
    ap.add_argument("--skip-missing-books", action="store_true")
    ap.add_argument(
        "--self-test",
        action="store_true",
        help="先检验定向断言本身能否发现删中段/删光输出等退化",
    )
    ap.add_argument(
        "--require-probe",
        action="store_true",
        help="要求内核对账真正执行；探针缺失或期望值不符即失败（CI 必开）",
    )
    args = ap.parse_args()
    if args.self_test:
        verify_self_test()

    requested = [ROOT / p.strip() for p in args.corpus.split(",") if p.strip()]
    problems = []
    missing_dirs = [d for d in requested if not d.exists()]
    if missing_dirs:
        for d in missing_dirs:
            problems.append(f"显式指定的语料目录不存在 {d.relative_to(ROOT)}")
    dirs = [d for d in requested if d.exists()]
    if not dirs:
        print("没有找到任何语料目录")
        return 1 if args.require_manifest else 0

    entries, found_problems = check_manifests(dirs)
    problems.extend(found_problems)
    print(f"== manifest 自检：{len(entries)} 本 ==")

    missing_books = [t for t, d, b in entries if not (d / b["file"]).exists()]
    if missing_books:
        print(f"  提示：{len(missing_books)} 本语料文件尚未取得（需要网络下载或 gen_fixtures.py）")
        if args.require_manifest and not args.skip_missing_books:
            print("  FAIL --require-manifest 下缺文件视为失败")
            print("       真实语料需要网络；本仓库默认构建里只有内存生成的 fixture")
            return 1

    # 真实语料必须逐字节可复现：manifest 里钉死 SHA-256。
    for tag, d, b in entries:
        want = b.get("sha256")
        if not want:
            continue
        p = (d / b["file"]).resolve()
        if not p.exists():
            continue
        actual = hashlib.sha256(p.read_bytes()).hexdigest()
        if actual != want:
            problems.append(f"{tag}: sha256 期望 {want}，实际 {actual}")

    for p in problems:
        print(f"  FAIL {p}")

    probe = run_kernel_probe(dirs)
    if probe is None:
        print("== 内核对账：SKIP ==")
        print("  内核探针 tools/probe 未能运行。manifest 已自检，")
        print("  但期望值与实际解析结果**未对账**。")
        if args.require_probe:
            print("  FAIL --require-probe 下不允许跳过内核对账")
            return 1
    else:
        print("== 内核对账 ==")
        bad = 0
        verify_ok = 0
        verify_failed = 0
        verify_fields_failed = 0
        for tag, _d, b in entries:
            got = probe.get(b["file"])
            if got is None:
                if args.require_probe:
                    print(f"  FAIL {tag}: 内核输出里没有这一本")
                    bad += 1
                else:
                    print(f"  SKIP {tag}: 内核输出里没有这一本")
                continue
            for k, v in b["expect"].items():
                if got.get(k) != v:
                    print(f"  FAIL {tag}.{k}: 期望 {v}，实际 {got.get(k)}")
                    bad += 1
            # 逐章门禁：只数 spine 会让「打开后 0 页」蒙混过关。
            # 负例（expect 的 chapters 为 0）不要求逐章结果。
            if b["expect"].get("chapters", 0) > 0:
                if got.get("chapters_failed", 0):
                    print(
                        f"  FAIL {tag}: {got.get('chapters_failed')} 章读取/解析失败"
                    )
                    for ch in got.get("chapter_pages", []):
                        if "error" in ch:
                            print(f"        章 {ch['i']}: {ch['error']}")
                    bad += 1
                if got.get("chapters_empty", 0):
                    print(f"  FAIL {tag}: {got.get('chapters_empty')} 章零页")
                    bad += 1
                if got.get("pages_total", 0) == 0:
                    print(f"  FAIL {tag}: 整本 0 页")
                    bad += 1
            # 定向断言：按书统计通过数，同时保留失败字段数（T2）。
            checks = verify_checks(b.get("verify"), got)
            if checks:
                failed_here = 0
                for name, ok in checks:
                    if not ok:
                        print(f"  FAIL {tag}.verify.{name}")
                        failed_here += 1
                if failed_here:
                    verify_failed += 1
                    verify_fields_failed += failed_here
                    bad += 1
                else:
                    verify_ok += 1
        print(f"  已对账 {len(entries) - bad}/{len(entries)} 本")
        if verify_ok or verify_failed:
            print(
                f"  定向断言：{verify_ok} 本通过 / {verify_failed} 本失败，"
                f"失败字段 {verify_fields_failed} 个"
            )
        if bad:
            return 1

        # Crater 后端语料级行数对账：同一批语料切到 Crater 再跑一遍，
        # 验证章节文本与 Null 一致、无渲染失败/零页，并核对 manifest 中
        # 可选的 `crater` 期望（如新夹具的 chapter_lines）。
        crater_probe = run_kernel_probe(dirs, crater=True, timeout=900)
        if crater_probe is None:
            print("== Crater 后端对账：SKIP ==")
            if args.require_probe:
                print("  FAIL --require-probe 下不允许跳过 Crater 对账")
                return 1
        else:
            print("== Crater 后端对账 ==")
            cbad = 0
            for tag, _d, b in entries:
                cgot = crater_probe.get(b["file"])
                if cgot is None:
                    if args.require_probe:
                        print(f"  FAIL {tag}: Crater 输出里没有这一本")
                        cbad += 1
                    continue
                ngot = probe.get(b["file"]) or {}
                if ngot.get("chapter_texts") != cgot.get("chapter_texts"):
                    print(f"  FAIL {tag}: Crater 章节文本与 Null 不一致")
                    cbad += 1
                # 两后端行数允许因真实字体/UA margin 有差异，但比值应落在
                # 合理区间；ruby 混排塌缩这类问题会让比值明显偏低。
                nl = ngot.get("chapter_lines") or []
                cl = cgot.get("chapter_lines") or []
                for i in range(min(len(nl), len(cl))):
                    if nl[i] > 0 and cl[i] > 0:
                        ratio = cl[i] / nl[i]
                        if ratio < 0.5 or ratio > 2.5:
                            print(
                                f"  FAIL {tag}: 第 {i} 章 Crater/Null 行数比异常 "
                                f"{cl[i]}/{nl[i]}={ratio:.2f}"
                            )
                            cbad += 1
                if b["expect"].get("chapters", 0) > 0:
                    if ngot.get("chapters_failed", 0) == 0:
                        if cgot.get("chapters_failed", 0):
                            print(f"  FAIL {tag}: Crater 有章节渲染失败")
                            cbad += 1
                        if ngot.get("pages_total", 0) > 0 and cgot.get("pages_total", 0) <= 0:
                            print(f"  FAIL {tag}: Crater 整本 0 页")
                            cbad += 1
                cspec = b.get("crater")
                if isinstance(cspec, dict):
                    for k, v in cspec.items():
                        if cgot.get(k) != v:
                            print(
                                f"  FAIL {tag}.crater.{k}: 期望 {v}，实际 {cgot.get(k)}"
                            )
                            cbad += 1
            print(f"  Crater 对账 {len(entries) - cbad}/{len(entries)} 本")
            if cbad:
                return 1

    return 1 if (problems and args.require_manifest) else 0


if __name__ == "__main__":
    sys.exit(main())
