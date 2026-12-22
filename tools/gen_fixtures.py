#!/usr/bin/env python3
"""把内存 fixture 生成器（src/epub/fixture.mbt）落成磁盘上的 .epub / .cbz。

：自建最小 EPUB ≥15，许可 Apache-2.0（自建）。
`tools/gen_fixtures.py` 与 `src/epub/fixture.mbt::all_fixtures()` 必须产出
**同样的期望值**；期望值写在 tests/fixtures/manifest.json 里，供
tools/corpus_check.py 对账。

EPUB 规范硬性要求：
  - `mimetype` 必须是第一个条目，且 **STORED**（不压缩）；
  - 其余条目用 DEFLATE。
Python 的 zipfile 可以逐条目指定 compress_type，天然满足——
这正是指出的 fzip 限制（level 对所有条目统一生效）在
**写入侧**的绕法。本项目首发只读，写侧只在测试资产里需要。
"""

from __future__ import annotations

import hashlib
import html
import json
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "tests" / "fixtures" / "epub"

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""


def chapter_xhtml(title: str, with_css: bool = True) -> str:
    # 没有 CSS 的书不能引用不存在的样式表：EPUBCheck 会报 RSC-007（T1）。
    link = (
        '<link rel="stylesheet" type="text/css" href="style.css"/>\n'
        if with_css
        else ""
    )
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh">\n'
        "<head><title>{t}</title>\n"
        + link +
        "</head>\n"
        "<body>\n"
        "<h1>{t}</h1>\n"
        "<p>Hello from MoonBit.</p>\n"
        "<p>第二段用于撑出分页所需的块高度。</p>\n"
        "</body>\n"
        "</html>\n"
    ).format(t=title)


CSS = (
    "body { margin: 0; padding: 1em; }\n"
    "h1 { font-size: 1.6em; page-break-before: always; }\n"
    "p { line-height: 1.6; text-align: justify; }\n"
)


def ruby_mixed_chapter_xhtml(title: str, with_css: bool = True) -> str:
    link = (
        '<link rel="stylesheet" type="text/css" href="style.css"/>\n'
        if with_css
        else ""
    )
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh">\n'
        "<head><title>{t}</title>\n"
        + link +
        "</head>\n"
        "<body>\n"
        "<h1>{t}</h1>\n"
        "<p>前文<ruby>漢字漢字<rp>(</rp><rt>かん</rt><rp>)</rp></ruby>後文</p>\n"
        "<p>前文<ruby>漢字漢字<rt>かんじょかんじょかんじょかんじょ</rt></ruby>後文</p>\n"
        "<p>前文<span>漢字</span>後文</p>\n"
        "<p><ruby>漢<rt>かん</rt></ruby><ruby>字<rt>じ</rt></ruby>"
        "<ruby>文<rt>ぶん</rt></ruby><ruby>字<rt>じ</rt></ruby></p>\n"
        '<p>前文<span style="display:none">かん</span>後文</p>\n'
        '<p>前文<span hidden="">隠し</span>後文</p>\n'
        "</body>\n"
        "</html>\n"
    ).format(t=title)


def opf(title, creator, lang, chapters, epub3, with_nav, with_ncx, with_css,
        with_cover, broken_idref, rich_metadata=False, internal_entities=False,
        variant=""):
    ver = "3.0" if epub3 else "2.0"
    lines = ['<?xml version="1.0" encoding="utf-8"?>']
    if internal_entities:
        # EPUB 3.3 合法：DOCTYPE 内部子集声明内部实体（非外部实体）。
        # 标题实体由**声明之间**的参数实体声明：XML 1.0 §2.8 只禁止参数实体
        # 引用出现在标记声明**内部**，DeclSep 位置合法（EPUBCheck 全绿）。
        # `%book.defs;` 按 §4.4.8 包含后，`&book.title;` 才能解析出书名。
        lines += [
            '<!DOCTYPE package [',
            f'  <!ENTITY book.lang "{lang}">',
            f'  <!ENTITY % book.defs "<!ENTITY book.title \'{title}\'>">',
            '  %book.defs;',
            ']>',
        ]
    if variant == "param-entity":
        # 案例 E3（非良构输入的恢复样例）：实体声明内引用参数实体违反
        # XML 1.0 §2.8 WFC「PEs in Internal Subset」。strict 必须拒绝；
        # 夹具用于验证 open() 降级到 lenient 后标题仍不丢失且带告警。
        lines += [
            '<!DOCTYPE package [',
            '  <!ENTITY % book.name "月亮与六便士">',
            '  <!ENTITY book.title "内部实体书名：%book.name;">',
            ']>',
        ]
    lang_attr = ' xml:lang="zh-Hant"' if variant == "package-lang" else ""
    ns_attr = ' xmlns:X="urn:foreign"' if variant == "namespace-foreign" else ""
    # scheme 的值必须是 NMTOKEN / property，不能是 URL（否则 OPF-028 + RSC-005）。
    # EPUB 3 的词汇前缀靠 package@prefix 声明（xmlns: 不算 CURIE 映射，
    # EPUBCheck 仍会报 Undeclared prefix）。`xmarc:relators` 是合法 CURIE，
    # 同时把 `marc:relators` 作为**子串**包含在内，仍然测「子串不算同一词汇表」。
    scheme_ns = (
        ' prefix="xmarc: https://example.org/vocab"'
        if variant == "scheme-substring"
        else ""
    )
    lines += [
        f'<package xmlns="http://www.idpf.org/2007/opf" version="{ver}"{lang_attr}{ns_attr}{scheme_ns} unique-identifier="uid">',
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">',
        '    <dc:identifier id="uid">urn:uuid:moonread-sample</dc:identifier>',
    ]
    if variant == "namespace-foreign":
        # 案例 D：外来大写前缀的同名 title 排在合法 dc:title 之前。
        lines.append('    <X:title>外来污染</X:title>')
    if internal_entities:
        # 合法 EPUB 3.3：标题文本与属性都引用内部实体。
        lines.append(
            '    <dc:title id="title-main" xml:lang="&book.lang;">&book.title;</dc:title>'
        )
    elif variant == "param-entity":
        lines.append('    <dc:title>&book.title;</dc:title>')
        lines.append(f'    <dc:creator>{creator}</dc:creator>')
    elif rich_metadata:
        # EPUB 3.3 合法写法：首个 dc:title 是主标题，其余按 xml:lang 区分；
        # creator 角色用 <meta refines> 表达，不丢插画师/别名/file-as 语义。
        lines += [
            f'    <dc:title id="title-main" xml:lang="en">{title}</dc:title>',
            '    <dc:title id="title-alt" xml:lang="ja">副題サンプル</dc:title>',
            f'    <dc:creator id="creator-main">{creator}</dc:creator>',
            '    <dc:creator id="creator-ill">Illustrator</dc:creator>',
            '    <meta refines="#creator-main" property="role" scheme="marc:relators">aut</meta>',
            '    <meta refines="#creator-ill" property="role" scheme="marc:relators">ill</meta>',
            '    <meta refines="#creator-main" property="alternate-script" xml:lang="ja">著者サンプル</meta>',
            '    <meta refines="#creator-main" property="file-as">MOONBIT, </meta>',
        ]
    elif variant == "scheme-substring":
        # 复审 R2：scheme 含 marc:relators 子串但不是该词汇表，角色回退 aut。
        lines += [
            f"    <dc:title>{title}</dc:title>",
            f'    <dc:creator id="creator-main">{creator}</dc:creator>',
            '    <meta refines="#creator-main" property="role" scheme="xmarc:relators">xyz</meta>',
        ]
    else:
        lines += [
            f"    <dc:title>{title}</dc:title>",
            f"    <dc:creator>{creator}</dc:creator>",
        ]
    lines.append(f"    <dc:language>{lang}</dc:language>")
    if variant == "multivalue-dc":
        lines += [
            '    <dc:publisher>P1</dc:publisher><dc:publisher>P2</dc:publisher>',
            '    <dc:description>D1</dc:description><dc:description>D2</dc:description>',
            # EPUB 3.3 的 dc:date 是 0..1（可重复的是 publisher/description/source 等）。
            # 旧夹具放两个 date，EPUBCheck 报重复，且内核的行为也不是本节要测的（T1）。
            '    <dc:date>2026-01-01</dc:date>',
            '    <dc:source>S1</dc:source><dc:source>S2</dc:source>',
            '    <dc:type>Text</dc:type><dc:coverage>World</dc:coverage>',
            '    <dc:relation>R</dc:relation><dc:format>application/xhtml+xml</dc:format>',
        ]
    if epub3:
        if variant == "namespace-foreign":
            lines.append(
                '    <X:meta property="dcterms:modified">外来修改时间</X:meta>'
            )
        lines.append('    <meta property="dcterms:modified">2026-11-19T00:00:00Z</meta>')
    if with_cover or variant == "cover-legacy":
        lines.append('    <meta name="cover" content="cover-img"/>')
    lines += ["  </metadata>", "  <manifest>"]
    if with_nav:
        lines.append(
            '    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
        )
    for cid, _t in chapters:
        lines.append(
            f'    <item id="{cid}" href="{cid}.xhtml" media-type="application/xhtml+xml"/>'
        )
    if with_css:
        lines.append('    <item id="css" href="style.css" media-type="text/css"/>')
    if variant == "cover-legacy":
        lines += [
            '    <item id="other-img" href="other.png" media-type="image/png"/>',
            '    <item id="cover-img" href="cover.png" media-type="image/png"/>',
        ]
    if with_cover:
        lines.append(
            '    <item id="cover-img" href="cover.png" media-type="image/png" properties="cover-image"/>'
        )
    if variant == "fallback":
        # 旧夹具把 "JPEG-BYTES-PLACEHOLDER" 当 image/jpeg 声明，EPUBCheck 报
        # 图片内容非法（T1）。换成真实 1x1 PNG，fallback 链的语义不变。
        lines.append(
            '    <item id="foreign" href="foreign.png" media-type="image/png" fallback="ch1"/>'
        )
    if variant == "svg":
        lines.append(
            '    <item id="svg" href="page.svg" media-type="image/svg+xml"/>'
        )
    if variant == "namespace-foreign":
        lines.append(
            '    <X:item id="evil" href="evil.xhtml" media-type="application/xhtml+xml"/>'
        )
    if with_ncx:
        lines.append(
            '    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
        )
    # spine@toc 指向 NCX 是 EPUB 2 的硬性要求；NCX 本身**不能**放进 spine
    # （spine 只收内容文档）。旧夹具两样都做错，EPUBCheck 直接报错（T1）。
    spine_attr = ' toc="ncx"' if with_ncx else ""
    lines += ["  </manifest>", f"  <spine{spine_attr}>"]
    for cid, _t in chapters:
        lines.append(f'    <itemref idref="{cid}"/>')
    if variant == "fallback":
        lines.append('    <itemref idref="foreign"/>')
    if variant == "svg":
        lines.append('    <itemref idref="svg"/>')
    if variant == "namespace-foreign":
        lines.append('    <itemref idref="evil"/>')
    if broken_idref:
        lines.append('    <itemref idref="ghost"/>')
    lines += ["  </spine>", "</package>"]
    return "\n".join(lines) + "\n"


def nav_xhtml(chapters, rich_metadata=False, variant=""):
    if variant in ("nav-multivalue", "nav-prefix"):
        if variant == "nav-prefix":
            ns_decl = ' xmlns:o="http://www.idpf.org/2007/ops"'
            p = "o"
        else:
            ns_decl = ' xmlns:epub="http://www.idpf.org/2007/ops"'
            p = "epub"
        # 这个 nav 同时承担 toc 与 landmarks；landmarks 里的每个链接**必须**
        # 带 epub:type（EPUB 3.3 §3.4.4，否则 EPUBCheck 报 RSC-005）。
        items = "\n".join(
            f'<li><a {p}:type="bodymatter" href="{c}.xhtml">{t}</a></li>'
            for c, t in chapters
        )
        # 只保留**一个** nav 同时承担 toc 与 landmarks 两个角色（EPUB 3.3 允许一个
        # nav 带多个 epub:type token，但 landmarks 不许出现两份）。旧夹具另外还写了
        # 一个独立的 landmarks nav，EPUBCheck 报重复（T1）。
        return (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            f'<html xmlns="http://www.w3.org/1999/xhtml"{ns_decl}>\n'
            "<head><title>目录</title></head><body>\n"
            f'<nav {p}:type="toc landmarks"><h1>目录</h1><ol>\n'
            + items
            + "\n</ol></nav>\n</body></html>\n"
        )
    if rich_metadata:
        # EPUB 3.3 合法：span 分组标题（无 href）+ 嵌套 ol，hidden 空值分支。
        items = "\n".join(f'<li><a href="{c}.xhtml">{t}</a></li>' for c, t in chapters)
        c0 = chapters[0][0] if chapters else "ch1"
        body = (
            '<li><span>分组：样例章</span>\n<ol>\n'
            + items
            + f'\n<li hidden=""><a href="{c0}.xhtml">隐藏分支</a></li>'
            + "\n</ol></li>"
        )
    else:
        body = "\n".join(f'<li><a href="{c}.xhtml">{t}</a></li>' for c, t in chapters)
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">\n'
        "<head><title>目录</title></head>\n<body>\n"
        '<nav epub:type="toc" id="toc">\n<h1>目录</h1>\n<ol>\n'
        + body
        + "\n</ol>\n</nav>\n</body>\n</html>\n"
    )


def ncx_xml(title, chapters):
    pts = []
    for i, (c, t) in enumerate(chapters, start=1):
        pts.append(
            f'    <navPoint id="np{i}" playOrder="{i}">\n'
            f"      <navLabel><text>{t}</text></navLabel>\n"
            f'      <content src="{c}.xhtml"/>\n'
            f"    </navPoint>"
        )
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n'
        "  <head>\n"
        '    <meta name="dtb:uid" content="urn:uuid:moonread-sample"/>\n'
        '    <meta name="dtb:depth" content="1"/>\n'
        "  </head>\n"
        f"  <docTitle><text>{title}</text></docTitle>\n"
        "  <navMap>\n" + "\n".join(pts) + "\n  </navMap>\n</ncx>\n"
    )


# 1x1 PNG（自建资产，Apache-2.0）
PNG_1PX = bytes.fromhex(
    "89504e470d0a1a0a0000000d4948445200000001000000010806000000"
    "1f15c4890000000d4944415478da63fcffff3f0300070301ff9d07ded9"
    "0000000049454e44ae426082"
)

# 故意非法的语料：它们服务于「读取侧容错」的测试，**不是**标准正例。
# 声明在这里，`tools/epubcheck.py` 才能区分「该报错的报错了吗」与「该干净的干净吗」。
DELIBERATELY_INVALID = {
    "malformed-opf": "OPF 不是良构 XML：验证降级后仍能读到章节",
    "semantic-param-entity": "实体声明内引用参数实体，违反 XML 1.0 §2.8 的 WFC：验证 lenient 恢复",
    "mimetype-last": "mimetype 不在首位，违反 OCF 要求：验证读取侧容忍",
    "no-container": "缺 META-INF/container.xml：验证清晰报错而不是 panic",
    "broken-idref": "spine 指向不存在的 manifest 项：验证不崩溃",
    "encrypted": "自造的 encryption.xml（非标准 xenc 元素）：只验证 DRM 检测路径",
    "zero-chapters": "spine 为空：验证 0 章仍可打开",
    "no-nav": "EPUB 3 缺 nav 文档：验证回退到 spine 顺序",
    "missing-creator-lang": "缺 dc:creator / dc:language：验证元数据缺失不 panic",
    "semantic-namespace-foreign": (
        "OPF 的 metadata / manifest / spine 内容模型**不允许**外来命名空间元素"
        "（EPUBCheck 报 RSC-005 与 OPF-049）。这是刻意越界的敌意输入，"
        "只用于验证内核忽略外来同名元素、不污染真实标题与阅读顺序"
    ),
}

# 合法、但容易被误判成非法的写法：期望 0 错误，理由写进 note（检查器不读 note）。
# EPUB 3.3 §3.9：基于 XML 的发布资源「MAY only specify a document type declaration
# that references an external identifier ... or that omits external identifiers」，
# 也就是说「只有内部子集、没有外部标识符」的 DOCTYPE 是允许的；同一条只禁止
# 在内部子集里声明**外部实体**。
VALID_BUT_SUBTLE = {
    "entity-title": (
        "OPF 的 DOCTYPE 只带内部子集、无外部标识符，EPUB 3.3 §3.9 允许（MAY）；"
        "该条禁止的是内部子集里的外部实体声明"
    ),
    "internal-entities": (
        "同上；`%book.defs;` 位于声明之间的 DeclSep 位置（XML 1.0 §2.8 允许），"
        "实体本身是内部实体而非外部实体"
    ),
}


def check_for(name: str) -> dict:
    """给 manifest 用的 EPUBCheck 期望。

    `valid`：必须 0 错误；`invalid`：必须至少 1 个错误，且理由写在 reason 里。
    `codes` 由 `tools/epubcheck.py --update-codes` 回填，用于钉住具体错误码。
    """
    if name in DELIBERATELY_INVALID:
        return {"expect": "invalid", "reason": DELIBERATELY_INVALID[name], "codes": []}
    if name in VALID_BUT_SUBTLE:
        return {"expect": "valid", "note": VALID_BUT_SUBTLE[name]}
    return {"expect": "valid"}


def specs():
    """与 src/epub/fixture.mbt::all_fixtures() 一一对应。"""
    two = [("ch1", "第一章"), ("ch2", "第二章")]
    five = [(f"c{i}", f"第{i}章") for i in range(1, 6)]
    thirty = [(f"c{i}", f"第{i}章") for i in range(1, 31)]
    base = dict(
        title="MoonRead 样例", creator="MOONBIT", lang="zh", chapters=two,
        epub3=True, with_nav=True, with_ncx=False, with_css=True, with_cover=False,
        broken_idref=False, rich_metadata=False, internal_entities=False,
        variant="",
    )
    out = []

    def add(name, **over):
        s = dict(base)
        s.update(over)
        out.append((name, s))

    add("epub3-basic")
    add("epub2-ncx", epub3=False, with_ncx=True, with_nav=False)
    add("zero-chapters", chapters=[])
    add("thirty-chapters", chapters=thirty)
    add("no-nav", with_nav=False)
    add("mimetype-last", with_nav=True)
    add("broken-idref", broken_idref=True)
    add("encrypted", with_nav=True)
    add("with-cover", with_cover=True)
    add("no-css", with_css=False)
    add("entity-title", title="带实体 &lt;标记&gt; 的书")
    add("five-both-toc", chapters=five, with_ncx=True)
    add("missing-creator-lang", creator="", lang="")
    add("no-container", with_nav=True)
    add("malformed-opf", with_nav=True)
    add("rich-metadata", title="Rich Metadata Sample", rich_metadata=True)
    add("internal-entities", title="内部实体书名：月亮与六便士", internal_entities=True)
    for variant in ("fallback", "svg", "nav-multivalue", "nav-prefix",
                    "cover-legacy", "package-lang", "multivalue-dc",
                    "scheme-substring", "namespace-foreign", "param-entity",
                    "ruby-mixed"):
        if variant == "param-entity":
            add(
                "semantic-param-entity",
                variant=variant,
                title="内部实体书名：月亮与六便士",
            )
        else:
            add("semantic-" + variant, variant=variant)
    return out


# 固定条目时间戳：同一份输入必须产出**逐字节相同**的 .epub，
# 否则每次重新生成都会在 git 里显示为改动，评审无法判断「内容真的变了」。
FIXED_DATE = (2026, 1, 1, 0, 0, 0)


def _put(z: zipfile.ZipFile, name: str, data, *, stored=False):
    info = zipfile.ZipInfo(name, date_time=FIXED_DATE)
    info.compress_type = zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED
    if isinstance(data, str):
        data = data.encode("utf-8")
    z.writestr(info, data)


def write_epub(path: Path, name: str, s, *, omit_container=False, mimetype_last=False,
               malformed=False, encrypted=False):
    title = s["title"]
    chapters = s["chapters"]
    opf_body = (
        '<?xml version="1.0"?>\n<package version="3.0"\n<broken>'
        if malformed
        else opf(**{k: v for k, v in s.items() if k != "title"}, title=title)
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as z:
        if not mimetype_last:
            _put(z, "mimetype", "application/epub+zip", stored=True)
        if not omit_container:
            _put(z, "META-INF/container.xml", CONTAINER)
        if encrypted:
            _put(
                z,
                "META-INF/encryption.xml",
                '<?xml version="1.0" encoding="utf-8"?>\n'
                '<encryption xmlns="http://www.w3.org/2001/04/xmlenc#"\n'
                '           xmlns:epub="http://www.idpf.org/2007/ops">\n'
                '  <EncryptedModule catalog="true" '
                'NameSpace="urn:oasis:names:tc:opendocument:xmlns:container">\n'
                '    <EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#rsa-oaep-mgf1p"/>\n'
                "  </EncryptedModule>\n</encryption>\n",
            )
        _put(z, "OEBPS/content.opf", opf_body)
        if s["with_nav"] and not malformed:
            _put(
                z,
                "OEBPS/nav.xhtml",
                nav_xhtml(chapters, s.get("rich_metadata", False), s.get("variant", "")),
            )
        if s["with_ncx"] and not malformed:
            _put(z, "OEBPS/toc.ncx", ncx_xml(title, chapters))
        for cid, t in chapters:
            if s.get("variant") == "ruby-mixed":
                html_text = ruby_mixed_chapter_xhtml(t, s["with_css"])
            else:
                html_text = chapter_xhtml(t, s["with_css"])
            _put(z, f"OEBPS/{cid}.xhtml", html_text)
        if s["with_css"]:
            _put(z, "OEBPS/style.css", CSS)
        if s["with_cover"] or s.get("variant") == "cover-legacy":
            _put(z, "OEBPS/cover.png", PNG_1PX)
        if s.get("variant") == "cover-legacy":
            _put(z, "OEBPS/other.png", PNG_1PX)
        if s.get("variant") == "fallback":
            _put(z, "OEBPS/foreign.png", PNG_1PX)
        if s.get("variant") == "svg":
            _put(z, "OEBPS/page.svg", '<svg xmlns="http://www.w3.org/2000/svg"/>')
        if mimetype_last:
            _put(z, "mimetype", "application/epub+zip", stored=True)


def expect_for(name, s):
    chapters = s["chapters"]
    # resources = OPF manifest 的 item 数：章节 + nav + NCX + CSS + 封面。
    # 旧实现把章节数误写成常量 1，导致 manifest 与内核实际值差 1..N。
    res = len(chapters)
    if s["with_nav"]:
        res += 1
    if s["with_ncx"]:
        res += 1
    if s["with_css"]:
        res += 1
    if s["with_cover"]:
        res += 1
    variant = s.get("variant", "")
    chapter_count = len(chapters)
    if variant in ("fallback", "svg"):
        res += 1
        chapter_count += 1
    if variant == "cover-legacy":
        res += 2
    toc = len(chapters) if s["with_nav"] or s["with_ncx"] else 0
    if name == "rich-metadata":
        # nav: 1 个 span 分组 + N 章 + 1 个 hidden 分支。
        toc = 1 + len(chapters) + 1
    broken = name == "malformed-opf"
    exp = {
        # 内核会解码 XML 实体；损坏 OPF 打不开，标题为空。
        "title": "" if broken else html.unescape(s["title"]),
        "chapters": 0 if broken or name == "zero-chapters" else chapter_count,
        "toc_items": 0 if broken else toc,
        "resources": 0 if broken else res,
    }
    if variant == "cover-legacy":
        exp["cover"] = "OEBPS/cover.png"
    if variant == "package-lang":
        exp["title_lang"] = "zh-Hant"
    if variant == "multivalue-dc":
        exp["publishers"] = ["P1", "P2"]
    if variant == "scheme-substring":
        # 修复前会被子串误判为 MARC role，解析出 "xyz"。
        exp["creator_role"] = "aut"
    return exp


def main() -> int:
    manifest_only = "--manifest-only" in sys.argv[1:]
    OUT.mkdir(parents=True, exist_ok=True)
    manifest = {
        "$schema": "https://moonread.dev/schema/fixtures-manifest.json",
        "version": 1,
        "license": "Apache-2.0",
        "source": "本仓库自建（tools/gen_fixtures.py 与 src/epub/fixture.mbt）",
        "note": "期望值必须与 src/epub/fixture.mbt::all_fixtures() 一致；不一致即为缺陷。",
        "books": [],
    }
    for name, s in specs():
        p = OUT / f"{name}.epub"
        if not manifest_only:
            write_epub(
                p,
                name,
                s,
                omit_container=(name == "no-container"),
                mimetype_last=(name == "mimetype-last"),
                malformed=(name == "malformed-opf"),
                encrypted=(name == "encrypted"),
            )
        entry = {
            "file": f"epub/{name}.epub",
            "name": name,
            "license": "Apache-2.0",
            "source": "self-generated",
            "sha256": hashlib.sha256(p.read_bytes()).hexdigest(),
            "expect": expect_for(name, s),
            "check": check_for(name),
        }
        if name == "semantic-ruby-mixed":
            # Crater 后端语料级对账：ruby 混排 + 内联隐藏的章行数须与
            # 预期一致（rt/rp 与隐藏子树不参与行盒）。
            entry["verify"] = {
                "chapter_lines": [6, 6],
                "chapter_text_exact": [
                    "第一章前文漢字漢字後文前文漢字漢字後文前文漢字後文漢字文字前文後文前文後文",
                    "第二章前文漢字漢字後文前文漢字漢字後文前文漢字後文漢字文字前文後文前文後文",
                ],
            }
            entry["crater"] = {"chapter_lines": [13, 13]}
        manifest["books"].append(entry)
    (OUT.parent / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"生成 {len(manifest['books'])} 本 fixture -> {OUT}")
    print("写 manifest -> tests/fixtures/manifest.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
