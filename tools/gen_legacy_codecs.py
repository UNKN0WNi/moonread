#!/usr/bin/env python3
"""从 Python 标准 codec 生成 src/zipio/legacy_codecs.mbt。

仅在需要更新 Shift_JIS / GBK 码表时运行；日常开发不需要。
`--check` 离线校验生成物与脚本一致（CI 门禁，不写文件）。
"""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / "src" / "zipio" / "legacy_codecs.mbt"


def table_fn(name: str, enc: str, lead_range: range) -> list[str]:
    lines = [f"fn {name}(b1 : Int32) -> Array[Int32] {{", "  match b1 {"]
    for b1 in lead_range:
        row = []
        valid = False
        for b2 in range(256):
            try:
                s = bytes([b1, b2]).decode(enc)
                cp = ord(s) if len(s) == 1 else 0
            except Exception:
                cp = 0
            row.append(cp)
            valid = valid or cp != 0
        if not valid:
            continue
        lines.append(f"    0x{b1:02x} => [{', '.join(map(str, row))}]")
    lines += ["    _ => []", "  }", "}", ""]
    return lines


def build() -> str:
    lines = [
        "/// 旧书多字节编码（OCF-02）。",
        "///",
        "/// 表由 tools/gen_legacy_codecs.py 从 Python 标准 codec 生成；行按前导字节",
        "/// 索引、列按第二个字节的 0..255 原值索引，0 表示该双字节序列无效。",
        "/// 只服务于归档里声明了对应 encoding 的文本条目，二进制条目不会走到这里。",
        "",
    ]
    # windows-31j / CP932 是 Shift_JIS 的事实扩展；用 cp932 生成可覆盖
    # NEC / IBM 追加字符，避免声明 windows-31j 的书整条目降级为二进制。
    lines += table_fn("shift_jis_row", "cp932", range(0x81, 0x100))
    lines += table_fn("gbk_row", "gbk", range(0x81, 0xFF))
    lines += [
        "///|",
        "/// 把 Unicode 码位追加到字符数组。",
        "fn append_codepoint(out : Array[Char], cp : Int32) -> Bool {",
        "  match @util.codepoint_to_char(cp) {",
        "    Some(c) => { out.push(c); true }",
        "    None => false",
        "  }",
        "}",
        "",
        "///|",
        "pub fn decode_shift_jis(bytes : Array[Int32]) -> Result[String, String] {",
        "  let out : Array[Char] = []",
        "  let mut i = 0",
        "  while i < bytes.length() {",
        "    let b = bytes[i]",
        "    if b < 0 || b > 0xff {",
        "      return Err(\"Shift_JIS 字节越界\")",
        "    } else if b < 0x80 {",
        "      if !append_codepoint(out, b) { return Err(\"Shift_JIS 字符转换失败\") }",
        "      i = i + 1",
        "    } else if b >= 0xa1 && b <= 0xdf {",
        "      if !append_codepoint(out, 0xff61 + b - 0xa1) {",
        "        return Err(\"Shift_JIS 半角片假名转换失败\")",
        "      }",
        "      i = i + 1",
        "    } else {",
        "      if i + 1 >= bytes.length() { return Err(\"Shift_JIS 双字节序列被截断\") }",
        "      let b2 = bytes[i + 1]",
        "      if b2 < 0 || b2 > 0xff { return Err(\"Shift_JIS 字节越界\") }",
        "      let row = shift_jis_row(b)",
        "      if row.length() == 0 || row[b2] == 0 {",
        "        return Err(\"无效的 Shift_JIS 双字节序列\")",
        "      }",
        "      if !append_codepoint(out, row[b2]) {",
        "        return Err(\"Shift_JIS 字符转换失败\")",
        "      }",
        "      i = i + 2",
        "    }",
        "  }",
        "  Ok(@util.from_chars(out))",
        "}",
        "",
        "///|",
        "pub fn decode_gbk(bytes : Array[Int32]) -> Result[String, String] {",
        "  let out : Array[Char] = []",
        "  let mut i = 0",
        "  while i < bytes.length() {",
        "    let b = bytes[i]",
        "    if b < 0 || b > 0xff {",
        "      return Err(\"GBK 字节越界\")",
        "    } else if b < 0x80 {",
        "      if !append_codepoint(out, b) { return Err(\"GBK 字符转换失败\") }",
        "      i = i + 1",
        "    } else {",
        "      if i + 1 >= bytes.length() { return Err(\"GBK 双字节序列被截断\") }",
        "      let b2 = bytes[i + 1]",
        "      if b2 < 0 || b2 > 0xff { return Err(\"GBK 字节越界\") }",
        "      let row = gbk_row(b)",
        "      if row.length() == 0 || row[b2] == 0 {",
        "        return Err(\"无效的 GBK 双字节序列\")",
        "      }",
        "      if !append_codepoint(out, row[b2]) {",
        "        return Err(\"GBK 字符转换失败\")",
        "      }",
        "      i = i + 2",
        "    }",
        "  }",
        "  Ok(@util.from_chars(out))",
        "}",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    content = build()
    if "--check" in sys.argv:
        if not OUT.is_file():
            print(f"FAIL: 生成物缺失 {OUT}")
            return 1
        # 仓库里的生成物提交前经 moon fmt 格式化。门禁在临时目录里复现
        # 「生成 → moon fmt」，再与已提交文件逐字节比对，全程不碰工作树。
        moon = shutil.which("moon")
        if moon is None:
            print("FAIL: --check 需要 PATH 中有 moon（生成物提交前经 moon fmt 格式化）")
            return 1
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            (tmp / "src" / "zipio").mkdir(parents=True)
            target = tmp / "src" / "zipio" / OUT.name
            target.write_text(content, encoding="utf-8")
            # moon fmt 需要项目根标识；复制 moon.mod / moon.work 与 zipio 包配置。
            for name in ("moon.mod", "moon.work.json"):
                src = Path(__file__).resolve().parents[1] / name
                if src.is_file():
                    shutil.copy(src, tmp / name)
            src_pkg = OUT.parent / "moon.pkg"
            if src_pkg.is_file():
                shutil.copy(src_pkg, tmp / "src" / "zipio" / "moon.pkg")
            env = dict(os.environ)
            env["TOOLCHAIN_ENV_QUIET"] = "1"
            r = subprocess.run(
                [moon, "fmt"], cwd=tmp, env=env, capture_output=True, text=True,
            )
            if r.returncode != 0:
                print("FAIL: moon fmt 生成物失败: " + r.stderr.strip()[:300])
                return 1
            expected = target.read_text(encoding="utf-8")
        actual = OUT.read_text(encoding="utf-8")
        if actual != expected:
            print(
                "FAIL: legacy_codecs.mbt 与生成脚本+moon fmt 的输出不一致；"
                "请运行 python tools/gen_legacy_codecs.py && moon fmt 后重新提交",
            )
            return 1
        print(f"OK: legacy_codecs.mbt 与生成脚本一致 ({len(actual)} chars)")
        return 0
    OUT.write_text(content, encoding="utf-8")
    print(f"生成 {OUT} ({OUT.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
