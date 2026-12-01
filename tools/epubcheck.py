#!/usr/bin/env python3
"""对测试语料跑**固定版本**的 EPUBCheck（W3C，5.3.0）。

为什么需要它：`tests/fixtures/epub/*.epub` 里有一批标为「标准正例」的样书，
过去只是「我们的解析器能读」。能读不等于合法——评审指出的正是这类漂移：
`spine` 缺 `toc`、把 NCX 放进 `spine`、`dc:date` 重复、引用不存在的样式表、
把占位文字声明成 `image/jpeg`。这些只有规范检查器能兜住。

分工：
  - `tests/fixtures/manifest.json` 的 `check.expect` 声明**期望**：
    `valid`（必须 0 错误）或 `invalid`（必须至少 1 个错误，理由见 `reason`）；
  - 本脚本负责跑检查器并比对，不猜、不忽略；
  - 找不到 Java / 检查器时打印 SKIP 并退出 0（`--require` 时退出 1），
    **绝不假装通过**。

用法：
    python tools/epubcheck.py --jar /path/to/epubcheck.jar
    EPUBCHECK_JAR=/path/to/epubcheck.jar python tools/epubcheck.py
    python tools/epubcheck.py --jar ... --update-codes   # 把实际错误码回填进 manifest

依赖：Java 11+ 与 epubcheck 5.3.0（https://github.com/w3c/epubcheck/releases）。
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "tests" / "fixtures"
PINNED = "5.3.0"


def find_checker(explicit: str | None) -> tuple[list[str], str] | None:
    """返回 (命令行前缀, 描述)；找不到返回 None。"""
    jar = explicit or os.environ.get("EPUBCHECK_JAR", "")
    java = os.environ.get("JAVA", "") or shutil.which("java")
    if jar and Path(jar).exists() and java:
        return ([java, "-jar", jar], f"epubcheck jar {jar}")
    exe = shutil.which("epubcheck")
    if exe:
        return ([exe], f"epubcheck 可执行文件 {exe}")
    return None


def run_checker(cmd: list[str], epub: Path) -> tuple[list[dict], str]:
    """跑一本；返回 (消息列表, 原始输出)。失败时抛 RuntimeError。

    注意 `--json` 需要**一个值**：给 `-` 表示写标准输出。若把它写成
    `--json <书>`，检查器会把书当成输出文件，报 "No file specified"。
    """
    out = subprocess.run(
        cmd + ["--json", "-", str(epub)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    text = out.stdout or ""
    start = text.find("{")
    if start < 0:
        raise RuntimeError(
            f"检查器没有输出 JSON（退出码 {out.returncode}）：{(out.stderr or text)[:400]}"
        )
    try:
        doc = json.loads(text[start:])
    except json.JSONDecodeError as e:  # noqa: PERF203
        raise RuntimeError(f"检查器输出不是合法 JSON：{e}") from e
    return doc.get("messages", []), text


def is_error(m: dict) -> bool:
    """EPUBCheck 的 JSON 用大写 `ID` 字段，严重度为 ERROR / FATAL / WARNING / INFO。"""
    return m.get("severity") in ("ERROR", "FATAL")


def code_of(m: dict) -> str:
    return m.get("ID") or m.get("id") or "?"


def messages_to_codes(messages: list[dict]) -> list[str]:
    codes = []
    for m in messages:
        if is_error(m):
            cid = code_of(m)
            if cid not in codes:
                codes.append(cid)
    return sorted(codes)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--jar", help="epubcheck.jar 路径（也可用 EPUBCHECK_JAR）")
    ap.add_argument("--require", action="store_true", help="找不到检查器时视为失败")
    ap.add_argument(
        "--update-codes",
        action="store_true",
        help="把实际错误码写回 manifest 的 check.codes（只对 expect=invalid 的样书）",
    )
    ap.add_argument("--verbose", action="store_true", help="打印每条错误信息")
    ap.add_argument(
        "--manifest",
        action="append",
        default=None,
        help="要检查的 manifest 路径（可多次给）。默认只查 tests/fixtures；"
             "T03 要求复核样书也声明输入合规预期，CI 会额外传入 "
             "tests/review-cases/manifest.json",
    )
    args = ap.parse_args()

    found = find_checker(args.jar)
    if found is None:
        print("== EPUBCheck：SKIP ==")
        print("  未找到 Java 或 epubcheck，**没有验证任何一本**。")
        print("  安装方式：pip 不通时请下载 epubcheck " + PINNED)
        print("           https://github.com/w3c/epubcheck/releases")
        print("  然后：python tools/epubcheck.py --jar /path/epubcheck.jar")
        return 1 if args.require else 0
    cmd, desc = found
    print(f"== EPUBCheck：{desc} ==")

    # 默认只查自建 fixtures；--manifest 可追加复核样书等目录（T03）。
    manifest_paths = (
        [(ROOT / p).resolve() if not Path(p).is_absolute() else Path(p).resolve()
         for p in args.manifest]
        if args.manifest
        else [FIXTURES / "manifest.json"]
    )
    bad = 0
    total = 0
    for manifest_path in manifest_paths:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        base = manifest_path.parent
        books = manifest.get("books", [])
        print(f"-- {manifest_path.relative_to(ROOT)}（{len(books)} 本）")
        updated = False
        for b in books:
            total += 1
            name = b.get("name", Path(b["file"]).stem)
            expect = b.get("check", {}).get("expect", "valid")
            codes_expected = b.get("check", {}).get("codes", [])
            epub = base / b["file"]
            if not epub.exists():
                print(f"  FAIL {name}: 文件不存在 {epub}")
                bad += 1
                continue
            try:
                messages, _raw = run_checker(cmd, epub)
            except (RuntimeError, OSError) as e:
                print(f"  FAIL {name}: {e}")
                bad += 1
                continue
            codes = messages_to_codes(messages)
            errors = [m for m in messages if is_error(m)]
            if expect == "valid":
                if errors:
                    bad += 1
                    print(f"  FAIL {name}: 期望 0 错误，实际 {len(errors)} 个 {codes}")
                    if args.verbose:
                        for m in errors[:8]:
                            print(f"        {code_of(m)} {m.get('message')}")
                else:
                    print(f"  ok   {name}: 0 错误")
            else:
                reason = b.get("check", {}).get("reason", "")
                if not errors:
                    bad += 1
                    print(f"  FAIL {name}: 声明为故意非法（{reason}），检查器却 0 错误")
                elif codes_expected and codes != sorted(codes_expected):
                    bad += 1
                    print(f"  FAIL {name}: 期望错误码 {codes_expected}，实际 {codes}")
                else:
                    print(f"  ok   {name}: 故意非法，{len(errors)} 个错误 {codes}")
                if args.update_codes and codes != codes_expected:
                    b.setdefault("check", {})["codes"] = codes
                    updated = True
        if args.update_codes and updated:
            manifest_path.write_text(
                json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
            )
            print("  已回填 manifest 的 check.codes")
    print(f"  {total - bad}/{total} 本符合声明")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
