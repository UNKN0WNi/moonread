#!/usr/bin/env python3
"""生成 tests/review-cases/books 下的 30 本自建复核样本（Apache-2.0）。

背景：原 30 本复核样本由审查方随报告提供，分发许可未单独声明。这里用纯标准库
从零生成行为等价的 30 本最小 EPUB，覆盖原复核报告涉及的场景（属性转义、内部
标记、列表/表格、UTF-16 OPF/CSS、UTF-8 BOM、OCF 前缀、容器路径编码、目录
别名/辅助页、页列表、SVG 向量页等），并刷新 manifest 的来源/许可/SHA-256。

所有条目使用 ZIP_STORED 与固定时间戳，保证逐字节可复现。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import posixpath
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASE = ROOT / "tests" / "review-cases"
BOOKS = BASE / "books"
MANIFEST = BASE / "manifest.json"
LICENSE = "Apache-2.0"
SOURCE = "自建：tools/gen_review_cases.py（行为等价的最小复核样本）"


def zip_epub(files: list[tuple[str, bytes]]) -> bytes:
    """确定性 ZIP：mimetype 首位 STORED，所有条目 STORED + 固定时间。"""
    import io

    buf = io.BytesIO()
    order = [("mimetype", b"application/epub+zip")] + sorted(
        (n, d) for n, d in files if n != "mimetype"
    )
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        for name, data in order:
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED
            info.external_attr = 0o644 << 16
            info.create_system = 0
            z.writestr(info, data)
    return buf.getvalue()


def container_xml(opf_path: str, prefix: bool = False) -> str:
    if prefix:
        # 复核场景 ocf-prefix：在 rootfile 上声明未使用的带连字符前缀；
        # 属性 full-path 本身没有命名空间前缀（EPUBCheck 5.3.0 零错误）。
        return (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">\n'
            '  <rootfiles>\n'
            f'    <rootfile xmlns:full-path="urn:example" full-path="{opf_path}" media-type="application/oebps-package+xml"/>\n'
            '  </rootfiles>\n'
            '</container>\n'
        )
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">\n'
        '  <rootfiles>\n'
        f'    <rootfile full-path="{opf_path}" media-type="application/oebps-package+xml"/>\n'
        '  </rootfiles>\n'
        '</container>\n'
    )


def xhtml(body: str, lang: str = "en") -> str:
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        f'<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="{lang}">\n'
        '<head><title>Chapter</title></head>\n'
        f'<body>{body}</body>\n'
        '</html>\n'
    )


def nav_xhtml(links: list[tuple[int, str, str]], extra: str = "") -> str:
    """links: [(level, label, href)]，只支持一层/两层。"""
    def render(level: int) -> str:
        out = []
        i = 0
        while i < len(links):
            lv, label, href = links[i]
            if lv < level:
                break
            if lv > level:
                out.append(render(level + 1))
                continue
            entry = f'<li><a href="{href}">{label}</a></li>'
            out.append(entry)
            i += 1
        return "<ol>" + "".join(out) + "</ol>"

    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" '
        'xmlns:epub="http://www.idpf.org/2007/ops">\n'
        '<head><title>Nav</title></head>\n'
        '<body>\n'
        '<nav epub:type="toc">' + render(0) + '</nav>\n'
        f'{extra}\n'
        '</body>\n'
        '</html>\n'
    )


def build_epub3(
    title: str,
    chapters: list[tuple[str, str]],
    *,
    nav_path: str = "OPS/nav.xhtml",
    opf_path: str = "OPS/content.opf",
    css: dict[str, str] | None = None,
    nav_links: list[tuple[int, str, str]] | None = None,
    nav_extra: str = "",
    title_lang: str = "",
    creator_role: str = "",
    modified: str = "2024-01-01T00:00:00Z",
    extra_manifest: list[tuple[str, str, str]] | None = None,
    extra_files: list[tuple[str, str]] | None = None,
    spine_paths: list[str] | None = None,
    nonlinear: list[str] | None = None,
    ids: tuple[str, str] = ("uid-1", "urn:uuid:00000000-0000-0000-0000-000000000001"),
    extra_identifier: tuple[str, str] | None = None,
    uid_id: str = "uid-1",
    container_prefix: bool = False,
    container_opf_full_path: str | None = None,
    opf_encoding: str = "utf-8",
    css_encoding: str = "utf-8",
    css_link: bool = True,
) -> bytes:
    css = css or {}
    extra_manifest = extra_manifest or []
    nonlinear = nonlinear or []
    base = opf_path.rsplit("/", 1)[0] if "/" in opf_path else ""
    # 相对 opf 的路径 helper（允许 ../ 引用 OPF 目录外的 CSS/资源）
    def rel(p: str) -> str:
        return posixpath.relpath(p, base) if base else p

    if nav_links is None:
        nav_links = [(0, title or "Start", rel(chapters[0][0]))]
    nav_files: list[tuple[str, bytes]] = [(nav_path, nav_xhtml(nav_links, nav_extra).encode("utf-8"))]
    ch_files: list[tuple[str, bytes]] = []
    for path, body in chapters:
        content = body if body.lstrip().startswith("<?xml") else xhtml(body)
        ch_files.append((path, content.encode("utf-8")))
    css_files = []
    for p, text in css.items():
        if css_encoding.lower() == "utf-16":
            css_files.append((p, b"\xff\xfe" + text.encode("utf-16-le")))
        else:
            css_files.append((p, text.encode("utf-8")))
    manifest_items = []
    manifest_items.append(f'<item id="nav" href="{rel(nav_path)}" media-type="application/xhtml+xml" properties="nav"/>')
    for idx, (path, _body) in enumerate(chapters):
        manifest_items.append(
            f'<item id="ch{idx}" href="{rel(path)}" media-type="application/xhtml+xml"/>'
        )
    for idx, (path, _text) in enumerate(css.items()):
        manifest_items.append(
            f'<item id="css{idx}" href="{rel(path)}" media-type="text/css"/>'
        )
    for iid, href, mt in extra_manifest:
        manifest_items.append(f'<item id="{iid}" href="{href}" media-type="{mt}"/>')
    spine_order = spine_paths if spine_paths is not None else [p for p, _ in chapters]
    path_to_id = {p: f"ch{i}" for i, (p, _) in enumerate(chapters)}
    spine_items = []
    for sp in spine_order:
        if sp not in path_to_id:
            continue
        spine_items.append(f'<itemref idref="{path_to_id[sp]}"/>')
    for iid in nonlinear:
        spine_items.append(f'<itemref idref="{iid}" linear="no"/>')
    dc_title_lang = f' xml:lang="{title_lang}"' if title_lang else ""
    creator_attrs = ' id="creator1"'
    meta_role = ""
    if creator_role:
        meta_role = (
            f'    <meta refines="#creator1" property="role" scheme="marc:relators">{creator_role}</meta>\n'
        )
    # 第二个 identifier 场景
    ids_xml = f'    <dc:identifier id="{ids[0]}">{ids[1]}</dc:identifier>\n'
    if extra_identifier is not None:
        ids_xml += f'    <dc:identifier id="{extra_identifier[0]}">{extra_identifier[1]}</dc:identifier>\n'
    decl_encoding = "utf-8" if opf_encoding.lower() == "utf-8-bom" else opf_encoding
    opf = (
        '<?xml version="1.0" encoding="' + decl_encoding + '"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        f'unique-identifier="{uid_id}" xml:lang="en">\n'
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        f'    <dc:title{dc_title_lang}>{title}</dc:title>\n'
        f'    <dc:creator{creator_attrs}>Author</dc:creator>\n'
        '    <dc:language>en</dc:language>\n'
        + ids_xml +
        f'    <meta property="dcterms:modified">{modified}</meta>\n'
        + meta_role +
        '  </metadata>\n'
        '  <manifest>\n'
        + "".join("    " + m + "\n" for m in manifest_items) +
        '  </manifest>\n'
        '  <spine>\n'
        + "".join("    " + s + "\n" for s in spine_items) +
        '  </spine>\n'
        '</package>\n'
    )
    if opf_encoding.lower() == "utf-16":
        # .encode('utf-16') 会写 BOM（平台字节序），显式使用 LE BOM 保证可复现
        opf_bytes = b"\xff\xfe" + opf.encode("utf-16-le")
    elif opf_encoding.lower() == "utf-8-bom":
        opf = opf.replace('encoding="utf-8-bom"', 'encoding="utf-8"')
        opf_bytes = b"\xef\xbb\xbf" + opf.encode("utf-8")
    else:
        opf_bytes = opf.encode(opf_encoding)

    container_path = container_opf_full_path or opf_path
    files: list[tuple[str, bytes]] = [
        ("META-INF/container.xml", container_xml(container_path, container_prefix).encode("utf-8")),
        (opf_path, opf_bytes),
    ]
    files.extend(nav_files)
    files.extend(ch_files)
    files.extend(css_files)
    for path, content in (extra_files or []):
        files.append((path, content.encode("utf-8")))
    return zip_epub(files)


def build_epub2(
    title: str,
    chapter_path: str,
    chapter_body: str,
    *,
    ncx_label: str = "Wanted",
    ncx_target: str | None = None,
    guide: str = "",
    opf_path: str = "OPS/content.opf",
    extra_css: bool = True,
    resource_count: int = 3,
) -> bytes:
    base = opf_path.rsplit("/", 1)[0]
    def rel(p: str) -> str:
        pref = base + "/"
        return p[len(pref):] if p.startswith(pref) else p
    chap_rel = rel(chapter_path)
    target = ncx_target or chap_rel
    files: list[tuple[str, bytes]] = []
    ncx = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1" xml:lang="en">\n'
        '<head><meta name="dtb:uid" content="urn:uuid:00000000-0000-0000-0000-000000000002"/>'
        '<meta name="dtb:depth" content="1"/>'
        '<meta name="dtb:totalPageCount" content="0"/>'
        '<meta name="dtb:maxPageNumber" content="0"/></head>\n'
        '<docTitle><text>' + title + '</text></docTitle>\n'
        '<navMap><navPoint id="np1" playOrder="1"><navLabel><text>' + ncx_label +
        '</text></navLabel><content src="' + target + '"/></navPoint></navMap>\n'
        '</ncx>\n'
    )
    ncx_path = (base + "/" if base else "") + "toc.ncx"
    files.append((ncx_path, ncx.encode("utf-8")))
    files.append((chapter_path, chapter_body.encode("utf-8")))
    items = [
        f'<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
        f'<item id="ch" href="{chap_rel}" media-type="application/xhtml+xml"/>',
    ]
    link = ""
    if extra_css:
        css_path = (base + "/" if base else "") + "style.css"
        files.append((css_path, b"body { margin: 0; }\n"))
        items.append('<item id="css" href="style.css" media-type="text/css"/>')
        link = '<link rel="stylesheet" type="text/css" href="style.css"/>'
    # resource_count=4 时再加一个 CSS 条目（仍保持 EPUB2 合法）
    if resource_count >= 4:
        files.append(((base + "/" if base else "") + "extra.css", b"p { line-height: 1.2; }\n"))
        items.append('<item id="css2" href="extra.css" media-type="text/css"/>')
        link += '<link rel="stylesheet" type="text/css" href="extra.css"/>'
    chapter = chapter_body
    if '<?xml' not in chapter:
        chapter = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<html xmlns="http://www.w3.org/1999/xhtml">\n'
            f'<head><title>{title}</title>{link}</head>\n'
            f'<body>{chapter_body}</body>\n</html>\n'
        )
    elif link and '</head>' in chapter:
        # 预包装的 XHTML 场景也要真正引用清单里的 CSS，避免未引用资源。
        chapter = chapter.replace('</head>', link + '</head>', 1)
    files = [(n, d) for n, d in files if n != chapter_path]
    files.append((chapter_path, chapter.encode("utf-8")))
    guide_xml = f'  <guide>\n{guide}\n  </guide>\n' if guide else ""
    opf = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="2.0" '
        'unique-identifier="uid" xmlns:opf="http://www.idpf.org/2007/opf">\n'
        '  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        f'    <dc:title>{title}</dc:title>\n'
        '    <dc:creator opf:role="aut">Author</dc:creator>\n'
        '    <dc:language>en</dc:language>\n'
        '    <dc:identifier id="uid">urn:uuid:00000000-0000-0000-0000-000000000002</dc:identifier>\n'
        '  </metadata>\n'
        '  <manifest>\n' + "".join("    " + i + "\n" for i in items) + '  </manifest>\n'
        '  <spine toc="ncx"><itemref idref="ch"/></spine>\n'
        + guide_xml +
        '</package>\n'
    )
    files.append((opf_path, opf.encode("utf-8")))
    files.append(("META-INF/container.xml", container_xml(opf_path).encode("utf-8")))
    return zip_epub(files)


def long_text(n: int = 900) -> str:
    return "Lorem ipsum dolor sit amet " * ((n // 27) + 1)


def specs() -> dict[str, bytes]:
    out: dict[str, bytes] = {}

    css4 = {"OPS/css/a.css": "p { margin: 0; }\n", "OPS/css/b.css": "p { line-height: 1.2; }\n"}
    def ch_with_css(body: str, paths=("css/a.css", "css/b.css")) -> str:
        links = "".join(f'<link rel="stylesheet" type="text/css" href="{p}"/>' for p in paths)
        return (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">\n'
            f'<head><title>Chapter</title>{links}</head>\n'
            f'<body>{body}</body>\n</html>\n'
        )

    # 1 attdefault
    out["attdefault.epub"] = build_epub3(
        "Title",
        [("OPS/ch.xhtml", ch_with_css('<p title="a default">Body</p>'))],
        css=css4,
        nav_links=[(0, "Read", "ch.xhtml")],
    )
    # 2 base
    out["base.epub"] = build_epub3(
        "Title",
        [("OPS/Text/appendix.xhtml", ch_with_css('<p id="注">Body</p>', ("../css/a.css", "../css/b.css")))],
        css=css4,
        nav_links=[(0, "Appendix", "Text/appendix.xhtml#%E6%B3%A8")],
    )
    # 3 br-close
    out["br-close.epub"] = build_epub3(
        "Title",
        [("OPS/ch.xhtml", ch_with_css('<p>A<br/>B</p>'))],
        css=css4,
        nav_links=[(0, "Read", "ch.xhtml")],
    )
    # 4 control
    out["control.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml("<h1>Read</h1><p>Example</p>"))],
        nav_path="EPUB/nav.xhtml",
        opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml")],
        ids=("uid-1", "urn:uuid:86f363cb-2192-4f18-9821-87b40dee6f28"),
    )
    # 5 epub2entity
    out["epub2entity.epub"] = build_epub2(
        "Title", "OPS/ch.xhtml",
        xhtml('<h2>Tables</h2><p>Caf&#233; &#169; 2008</p>'),
        ncx_label="Wanted", ncx_target="ch.xhtml",
    )
    # 6 epub2guide
    out["epub2guide.epub"] = build_epub2(
        "Title", "OPS/ch.xhtml", xhtml('<p>Body</p>'),
        ncx_label="Wanted", ncx_target="ch.xhtml",
        guide='    <reference type="text" title="Wanted" href="ch.xhtml"/>',
    )
    # 7 epub3-illustration
    out["epub3-illustration.epub"] = build_epub3(
        "Counterexample",
        [("EPUB/ch.xhtml", ch_with_css(
            '<p>Temperature plot</p>'
            '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">'
            '<rect width="10" height="10"/></svg>', ("style.css",)))],
        css={"EPUB/style.css": "p{margin:0}\n"},
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Reading", "ch.xhtml")],
        title_lang="en",
    )
    # 8 epub3-md-alias
    out["epub3-md-alias.epub"] = build_epub3(
        "Part One",
        [("EPUB/ch.xhtml", xhtml("<p>Chapter text.</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Part One", "ch.xhtml")],
        title_lang="en", creator_role="ill",
    )
    # 9 epub3-resource-time
    out["epub3-resource-time.epub"] = build_epub3(
        "Counterexample",
        [("EPUB/ch.xhtml", xhtml("<p>Body</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Reading", "ch.xhtml")],
        title_lang="en", modified="2024-01-01T00:00:00Z",
    )
    # 10 escaped-attr
    out["escaped-attr.epub"] = build_epub3(
        "Independent",
        [("EPUB/ch.xhtml", xhtml('<h1 title="1 &lt; 2">Read</h1><p>Example</p>'))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "ch.xhtml")],
    )
    # 11 extensionless
    out["extensionless.epub"] = build_epub3(
        "Independent",
        [("EPUB/read", xhtml("<h1>Read</h1><p>Example</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read")],
    )
    # 12/13 flag_off / flag_on
    for flag in ("flag_off", "flag_on"):
        chapters = [
            ("OPS/ch1.xhtml", ch_with_css('<h1>第一章</h1><p>Hello from MoonBit.</p>', ("style.css",))),
            ("OPS/ch2.xhtml", ch_with_css('<h1>第二章</h1><p>第二段</p>', ("style.css",))),
        ]
        out[f"{flag}.epub"] = build_epub3(
            "MoonRead 样例", chapters,
            css={"OPS/style.css": ("body{margin:1px}\n" if flag == "flag_on" else "body{margin:0}\n")},
            nav_links=[(0, "第一章", "ch1.xhtml"), (0, "第二章", "ch2.xhtml")],
            ids=("uid-1", "urn:uuid:11111111-1111-1111-1111-111111111111"),
        )
    # 14 foreignhref
    out["foreignhref.epub"] = build_epub3(
        "Title",
        [("OPS/Text/appendix.xhtml", ch_with_css('<p id="注">Body</p>', ("../css/a.css", "../css/b.css")))],
        css=css4,
        nav_links=[(0, "Appendix", "Text/appendix.xhtml#%E6%B3%A8")],
    )
    # 15 internalmarkup
    out["internalmarkup.epub"] = build_epub3(
        "Title",
        [("OPS/ch.xhtml", ch_with_css("<p><strong>Bold</strong></p>"))],
        css=css4,
        nav_links=[(0, "Read", "ch.xhtml")],
    )
    # 16 lists
    out["lists.epub"] = build_epub3(
        "Independent",
        [("EPUB/ch.xhtml", xhtml("<ol><li>A</li><li>B</li><li>C</li><li>D</li></ol>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "List", "ch.xhtml")],
    )
    # 17 mixed (pages_total=2)
    mixed_body = (
        '<p>Keep<br/>Gap</p>'
        '<ul><li>Lost item</li></ul>'
        '<table><tbody><tr><td>Lost cell</td></tr></tbody></table>'
        '<h3>Lost subheading</h3>'
        '<p>' + long_text(520) + '</p>'
    )
    out["mixed.epub"] = build_epub3(
        "Sample",
        [("EPUB/ch.xhtml", xhtml(mixed_body))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Chapter one", "ch.xhtml")],
    )
    # 18 nav-alternate
    out["nav-alternate.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", ch_with_css('<p>Example</p>', ("style.css",)))],
        css={"EPUB/style.css": "p{margin:0}\n"},
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Illustrations", "read.xhtml")],
    )
    # 19 nav-aux (answers not in spine)
    out["nav-aux.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml("<p>Example</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml"), (0, "Answers", "answers.xhtml")],
        extra_manifest=[("answers", "answers.xhtml", "application/xhtml+xml")],
        extra_files=[("EPUB/answers.xhtml", xhtml("<p>Answer</p>"))],
        nonlinear=["answers"],
    )
    # 20 ocf-prefix
    out["ocf-prefix.epub"] = build_epub3(
        "Title",
        [("OPS/ch.xhtml", ch_with_css('<p>Body</p>'))],
        css=css4,
        nav_links=[(0, "Read", "ch.xhtml")],
        container_prefix=True,
    )
    # 21 pageextra
    out["pageextra.epub"] = build_epub3(
        "Title",
        [("OPS/Text/appendix.xhtml", ch_with_css('<p id="p1">Body</p>', ("../css/a.css", "../css/b.css")))],
        css=css4,
        nav_links=[(0, "Appendix", "Text/appendix.xhtml")],
        nav_extra=(
            '<nav epub:type="page-list"><ol>'
            '<li><a href="Text/appendix.xhtml#p1">1</a></li>'
            '</ol></nav>'
        ),
    )
    # 22 pecorrect
    out["pecorrect.epub"] = build_epub3(
        "Moon",
        [("OPS/ch.xhtml", ch_with_css('<p>Body</p>'))],
        css=css4,
        nav_links=[(0, "Read", "ch.xhtml")],
    )
    # 23 rootfileencoded (OPF 路径用 %20 编码，实际条目含空格)
    out["rootfileencoded.epub"] = build_epub3(
        "Title",
        [("OPS/Text One/ch.xhtml", ch_with_css('<p>Body</p>', ("../css/a.css", "../css/b.css")))],
        opf_path="OPS/Text One/content.opf",
        nav_path="OPS/Text One/nav.xhtml",
        css={"OPS/css/a.css": "p{margin:0}\n", "OPS/css/b.css": "p{line-height:1.2}\n"},
        nav_links=[(0, "Read", "ch.xhtml")],
        container_opf_full_path="OPS/Text%20One/content.opf",
    )
    # 24 tilde
    out["tilde.epub"] = build_epub3(
        "Title",
        [("~Book/Text/appendix.xhtml", ch_with_css('<p id="注">Body</p>', ("../css/a.css", "../css/b.css")))],
        opf_path="~Book/content.opf", nav_path="~Book/nav.xhtml",
        css={"~Book/css/a.css": "p{margin:0}\n", "~Book/css/b.css": "p{line-height:1.2}\n"},
        nav_links=[(0, "Appendix", "Text/appendix.xhtml#%E6%B3%A8")],
    )
    # 25 uid-second-no-h1
    out["uid-second-no-h1.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml("<p>Example</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml")],
        ids=("first", "urn:isbn:0000000000"),
        extra_identifier=("uid-1", "urn:uuid:44444444-4444-4444-4444-444444444444"),
        uid_id="uid-1",
    )
    # 26 utf16-opf
    out["utf16-opf.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml("<h1>Read</h1><p>Example</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml")],
        opf_encoding="utf-16",
    )
    # 27 utf16css
    out["utf16css.epub"] = build_epub3(
        "MoonRead 样例",
        [
            ("OPS/ch1.xhtml", ch_with_css('<h1>第一章</h1><p>Hello from MoonBit.</p>', ("style.css",))),
            ("OPS/ch2.xhtml", ch_with_css('<h1>第二章</h1><p>第二段</p>', ("style.css",))),
        ],
        css={"OPS/style.css": "body{margin:0}\n"},
        nav_links=[(0, "第一章", "ch1.xhtml"), (0, "第二章", "ch2.xhtml")],
        css_encoding="utf-16",
        ids=("uid-1", "urn:uuid:33333333-3333-3333-3333-333333333333"),
    )
    # 28 utf8bom-opf
    out["utf8bom-opf.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml("<h1>Read</h1><p>Example</p>"))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml")],
        opf_encoding="utf-8-bom",
    )
    # 29 vector (SVG-only chapter)
    out["vector.epub"] = build_epub3(
        "Independent",
        [("EPUB/read.xhtml", xhtml(
            '<svg xmlns="http://www.w3.org/2000/svg" width="60" height="40">'
            '<rect width="60" height="40" fill="#888"/></svg>'))],
        nav_path="EPUB/nav.xhtml", opf_path="EPUB/content.opf",
        nav_links=[(0, "Read", "read.xhtml")],
    )
    # 30 whitespace
    out["whitespace.epub"] = build_epub3(
        "Title",
        [("OPS/Text/appendix.xhtml", ch_with_css('  <p id="注">\n  Body  \n </p>  ', ("../css/a.css", "../css/b.css")))],
        css=css4,
        nav_links=[(0, "Appendix", "Text/appendix.xhtml#%E6%B3%A8")],
    )
    return out


def write_all(check_only: bool) -> int:
    books = specs()
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    entries = {b["name"]: b for b in manifest["books"]}
    missing = sorted(set(entries) - set(n[:-5] for n in books))
    if missing:
        print("manifest 里缺少生成规格：", missing)
        return 1
    problems = []
    for filename, data in sorted(books.items()):
        path = BOOKS / filename
        digest = hashlib.sha256(data).hexdigest()
        if check_only:
            if not path.exists() or path.read_bytes() != data:
                problems.append(f"{filename}: 文件与生成器不一致")
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        name = filename[:-5]
        if name in entries:
            entries[name]["sha256"] = digest
            entries[name]["license"] = LICENSE
            entries[name]["source"] = SOURCE
    if check_only:
        for b in manifest["books"]:
            p = BOOKS / Path(b["file"]).name
            if p.exists() and hashlib.sha256(p.read_bytes()).hexdigest() != b["sha256"]:
                problems.append(f"{b['name']}: manifest sha256 不匹配")
            if b.get("license") != LICENSE:
                problems.append(f"{b['name']}: license 不是 {LICENSE}")
        for p in problems:
            print("FAIL " + p)
        print("核查完成：", "通过" if not problems else f"{len(problems)} 项失败")
        return 1 if problems else 0
    manifest["source"] = "自建：tools/gen_review_cases.py 生成的 30 本最小复核样本"
    manifest["license"] = LICENSE
    manifest["note"] = (
        "期望值与定向断言沿用原复核场景，用 tools/probe 对自建样本重新对账；"
        "所有样本均由 tools/gen_review_cases.py 从零生成（Apache-2.0）。"
    )
    MANIFEST.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    # 旧 observed/ 是第三方样本的输出，不再适用；移除以免混淆来源
    obs = BASE / "observed"
    if obs.exists():
        shutil.rmtree(obs)
    old_csv = BASE / "results.csv"
    if old_csv.exists():
        old_csv.unlink()
    (BASE / "README.md").write_text(
        "# MoonRead EPUB 复核样本（自建）\n\n"
        "本目录 30 本最小 EPUB 全部由 `tools/gen_review_cases.py` 从零生成，\n"
        "许可为 Apache-2.0，来源与 SHA-256 见 `manifest.json`。\n"
        "它们覆盖原复核报告涉及的最小行为场景（属性转义、内部标记、列表/表格、\n"
        "UTF-16 OPF/CSS、UTF-8 BOM、OCF 前缀、容器路径编码、目录别名/辅助页、\n"
        "页列表、SVG 向量页等）。\n\n"
        "注意：这些样本由本项目自己生成，不再具备独立第三方样本的证据强度；\n"
        "它们只保证原复核场景的回归可复现。独立对照请以 tests/corpus/ 中来源明确\n"
        "的公版 EPUB（或后续补充的 Project Gutenberg 等公版书）为准。\n\n"
        "```bash\n"
        "python3 tools/gen_review_cases.py          # 重新生成并刷新 SHA-256\n"
        "python3 tools/gen_review_cases.py --check  # 校验文件与 manifest 一致\n"
        "python3 tools/corpus_check.py --require-manifest --require-probe\n"
        "```\n",
        encoding="utf-8",
    )
    print(f"已生成 {len(books)} 本复核样本并刷新 manifest")
    return 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true", help="只校验不复写")
    args = ap.parse_args()
    raise SystemExit(write_all(args.check))
