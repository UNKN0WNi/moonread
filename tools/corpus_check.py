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
REQUIRED = ["file", "license", "source", "expect"]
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
)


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
    for spec, evidence, expected in cases:
        results = verify_checks(spec, evidence)
        passed = bool(results) and all(ok for _, ok in results)
        if passed != expected:
            raise AssertionError(f"断言自检失败：{spec!r} / {evidence!r}")
    print("== 断言自检：删中段 / 删光输出 / 丢节点 / 空错误均可被检出 ==")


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
            exp = b.get("expect", {})
            if isinstance(exp, dict):
                for k in REQUIRED_EXPECT:
                    if k not in exp:
                        problems.append(f"{tag}: expect 缺少 {k!r}")
            book_path = (d / b.get("file", "")).resolve()
            if not book_path.exists():
                problems.append(f"{tag}: 语料文件不存在 {b.get('file')}")
            entries.append((tag, d, b))
    return entries, problems


def run_kernel_probe(dirs):
    """调用内核导出程序；跑不起来则返回 None。"""
    cmd = ["moon", "run", "--target", "native", "tools/probe"] + [
        str(d.relative_to(ROOT)) for d in dirs
    ]
    try:
        out = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=300)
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

    return 1 if (problems and args.require_manifest) else 0


if __name__ == "__main__":
    sys.exit(main())
