#!/usr/bin/env python3
"""把本地 EPUB 渲染成一个单文件、可翻章、保留结构的 HTML 阅读器。

这是一个**独立示范工具**：只用 Python 标准库（zipfile / xml.etree / html.parser /
json / base64），不依赖 moon 工具链，也不调用 MoonBit 内核。它演示的是
「EPUB 的 container / OPF / nav / NCX 结构如何变成可阅读的章节」。

如果要验证 MoonBit 内核本身，请用 apps/epub-cli（见 README）。

用法：
    python3 tools/render_html.py <book.epub> [-o out.html]

不传 -o 时，输出文件写在 EPUB 同目录，文件名沿用书名并加 .html 后缀。
退出码：0 成功；2 输入不可读；3 解析失败；4 输出路径与源书相同（拒绝覆盖）。

与旧版的差别（对应审查 H1–H5）：
- H1 输出与源书为同一文件时拒绝写入，正式输出先写临时文件再原子替换；
- H2 按有序结构导出标题/段落/列表/表格/引用/预格式/强调/链接/图片，不再只取首个标题和 p；
- H3 目录优先读 EPUB 3 nav（含 spine@toc 的 NCX 回退），保留 fragment，点击可到小节；
- H4 以 container.xml 的 rootfile 为准，按 media-type / fallback / linear 选择阅读内容；
- H5 统一 URL→归档路径转换（百分号解码、点段归一），按 BOM/声明解码，零章报错。
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import posixpath
import re
import subprocess
import sys
import tempfile
import zipfile
import xml.etree.ElementTree as ET
from html import escape as htmlescape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

W_OPF = "http://www.idpf.org/2007/opf"
W_DC = "http://purl.org/dc/elements/1.1/"
W_NCX = "http://www.daisy.org/z3986/2005/ncx/"
W_XHTML = "http://www.w3.org/1999/xhtml"
W_EPUB = "http://www.idpf.org/2007/ops"

XHTML_TYPES = {"application/xhtml+xml", "text/html", "application/x-dtbook+xml"}
SVG_TYPE = "image/svg+xml"


# --------------------------------------------------------------------------
# 通用：路径、解码、XML 本地名
# --------------------------------------------------------------------------

def local_name(tag: str) -> str:
    """去掉 `{uri}` 与 `prefix:` 前缀，返回小写本地名。

    带前缀的合法 XHTML（`<xhtml:div>`）过去因整串不在 KEEP 里被拆成裸文字，
    head/title 混进正文、相邻段落粘成一串（H2）。
    """
    if "}" in tag:
        tag = tag.rsplit("}", 1)[1]
    if ":" in tag:
        tag = tag.rsplit(":", 1)[1]
    return tag.lower()


def tag_uri(el) -> str:
    """ElementTree 元素的命名空间 URI；无命名空间返回空串。"""
    tag = getattr(el, "tag", "")
    if isinstance(tag, str) and tag.startswith("{"):
        return tag[1:].partition("}")[0]
    return ""


def is_ns(el, name: str, uri: str, allow_legacy: bool = True) -> bool:
    """按展开名判断元素身份。

    外来命名空间的同名入口必须忽略；未声明命名空间的历史语料在
    `allow_legacy=True` 时仍按 local name 兼容（与内核 `foreign_ns` 一致）。
    """
    tag = getattr(el, "tag", "")
    if not isinstance(tag, str):
        return False
    found = tag_uri(el)
    if found:
        return found == uri and local_name(tag) == name.lower()
    return allow_legacy and local_name(tag) == name.lower()


def ns_attr(el, name: str, uri: str) -> str:
    """取指定命名空间的属性；没有时不回退到同名无命名空间属性。"""
    return el.attrib.get("{%s}%s" % (uri, name), "")


def kids_ns(el, name: str, uri: str, allow_legacy: bool = True):
    return [c for c in list(el) if is_ns(c, name, uri, allow_legacy)]


def first_ns(el, name: str, uri: str, allow_legacy: bool = True):
    for c in list(el):
        if is_ns(c, name, uri, allow_legacy):
            return c
    return None


def norm_zip_path(path: str) -> str:
    """归一归档内路径：处理 `.`/`..`、多余分隔符与前导斜杠。

    EXP-02：越界的 `..` 钳制到归档根——旧实现会把 `../../etc/passwd` 归一成
    带 `../` 前缀的路径，能逃出归档根目录。
    """
    path = path.replace("\\", "/")
    if path.startswith("/"):
        path = path[1:]
    norm = posixpath.normpath(path)
    if norm == ".":
        return ""
    parts: list[str] = []
    for seg in norm.split("/"):
        if seg == "..":
            # 根目录之上没有可退的层级。
            if parts:
                parts.pop()
            continue
        parts.append(seg)
    return "/".join(parts)


def split_href(href: str) -> tuple[str, str]:
    """拆 href 为（已百分号解码的路径, fragment）。查询串按 URL 规则丢弃。"""
    if not href:
        return "", ""
    parts = urlsplit(href)
    return unquote(parts.path), unquote(parts.fragment)


def resolve_href(base_dir: str, href: str) -> tuple[str, str]:
    """相对文档基址解析引用，返回（归档路径, fragment）。"""
    path, frag = split_href(href)
    if not path:
        return norm_zip_path(base_dir), frag
    if path.startswith("/"):
        joined = path
    elif base_dir:
        joined = posixpath.join(base_dir, path)
    else:
        joined = path
    return norm_zip_path(joined), frag


def decode_markup(data: bytes) -> str:
    """按 BOM / XML 声明 / UTF-8 解码文本资源。返回 str（坏字节替换）。"""
    if data.startswith(b"\xef\xbb\xbf"):
        return data[3:].decode("utf-8", "replace")
    if data.startswith(b"\xff\xfe"):
        return data[2:].decode("utf-16-le", "replace")
    if data.startswith(b"\xfe\xff"):
        return data[2:].decode("utf-16-be", "replace")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        m = re.match(rb"<\?xml[^>]*encoding=[\"']([A-Za-z0-9._-]+)", data[:256])
        if m:
            try:
                return data.decode(m.group(1).decode("ascii"), "replace")
            except LookupError:
                pass
        return data.decode("utf-8", "replace")


# --- DOCTYPE 内部子集里的参数实体 -----------------------------------------
#
# XML 1.0 §2.8 允许参数实体引用出现在**标记声明之间**（DeclSep），§4.4.8 规定
# 引用处把替换文本（前后各补一个空格）包含进来继续读。所以
#
#   <!DOCTYPE package [
#     <!ENTITY % defs "<!ENTITY title 'Moon'>">
#     %defs;
#   ]>
#
# 之后的 `&title;` 是**合法**输入，必须解析出 Moon。Python 的 expat 默认不展开
# 内部子集的参数实体（XML_SetParamEntityParsing 需显式开启），ElementTree 也没有
# 开关；这里在解析前按同一条规则把 DeclSep 位置的 `%name;` 就地展开，
# 让 expat 直接看到 `<!ENTITY title 'Moon'>`。

_DECL_KEYWORDS = ("ELEMENT", "ATTLIST", "ENTITY", "NOTATION")


def _skip_quoted(text: str, i: int) -> int:
    """i 指向引号，返回配对引号之后的下标。"""
    q = text[i]
    j = text.find(q, i + 1)
    return len(text) if j < 0 else j + 1


def _skip_markup(text: str, i: int) -> int:
    """跳过注释 / PI / `<!…>` 声明，返回之后的下标；无法跳过则返回 i+1。"""
    if text.startswith("<!--", i):
        j = text.find("-->", i + 4)
        return len(text) if j < 0 else j + 3
    if text.startswith("<?", i):
        j = text.find("?>", i + 2)
        return len(text) if j < 0 else j + 2
    j = i
    while j < len(text):
        c = text[j]
        if c in "\"'":
            j = _skip_quoted(text, j)
            continue
        if c == ">":
            return j + 1
        j += 1
    return len(text)


def _find_internal_subset(text: str) -> tuple[int, int]:
    """返回 DOCTYPE 内部子集 `[` / `]` 的下标；没有内部子集返回 (-1, -1)。

    EXP-02：注释 / 处理指令里的 `<!DOCTYPE` 不是声明，必须先跳过再找。
    """
    upper = text.upper()
    start = -1
    i = 0
    while i < len(text):
        if text.startswith("<!--", i) or text.startswith("<?", i):
            i = _skip_markup(text, i)
            continue
        if upper.startswith("<!DOCTYPE", i):
            start = i
            break
        i += 1
    if start < 0:
        return -1, -1
    i = start
    while i < len(text):
        c = text[i]
        if c in "\"'":
            i = _skip_quoted(text, i)
            continue
        if text.startswith("<!--", i) or text.startswith("<?", i):
            i = _skip_markup(text, i)
            continue
        if c == "[":
            break
        if c == ">":
            return -1, -1
        i += 1
    if i >= len(text):
        return -1, -1
    lb = i
    depth = 0
    j = lb
    while j < len(text):
        c = text[j]
        if c in "\"'":
            j = _skip_quoted(text, j)
            continue
        if text.startswith("<!--", j) or text.startswith("<?", j):
            j = _skip_markup(text, j)
            continue
        if c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
            if depth == 0:
                return lb, j
        j += 1
    return -1, -1


def _read_pe_name(text: str, i: int) -> tuple[str, int]:
    """i 指向 `%`，返回（引用名，`;` 之后的下标）；不是 `%name;` 时名字为空串。"""
    j = i + 1
    while j < len(text) and (text[j].isalnum() or text[j] in "._-:"):
        j += 1
    if j > i + 1 and j < len(text) and text[j] == ";":
        return text[i + 1:j], j + 1
    return "", i + 1


def _entity_decl(text: str, i: int) -> tuple[str, str, bool, int]:
    """解析 `<!ENTITY …>`；返回（名字，值，是否参数实体，声明之后的下标）。"""
    j = i + len("<!ENTITY")
    while j < len(text) and text[j].isspace():
        j += 1
    is_param = j < len(text) and text[j] == "%"
    if is_param:
        j += 1
        while j < len(text) and text[j].isspace():
            j += 1
    k = j
    while k < len(text) and not text[k].isspace() and text[k] not in "\"'>":
        k += 1
    name = text[j:k]
    while k < len(text) and text[k].isspace():
        k += 1
    value = ""
    if k < len(text) and text[k] in "\"'":
        end = _skip_quoted(text, k)
        value = text[k + 1:end - 1]
    return name, value, is_param, _skip_markup(text, i)


def _expand_pe_values(subset: str, params: dict[str, str], limit: int = 8) -> str:
    """把参数实体值里的 `%name;` 展开（值内的引用只影响该值本身）。"""
    if limit <= 0:
        return subset
    out = []
    i = 0
    while i < len(subset):
        if subset[i] == "%":
            name, nxt = _read_pe_name(subset, i)
            if name and name in params:
                out.append(params[name])
                i = nxt
                continue
        out.append(subset[i])
        i += 1
    expanded = "".join(out)
    if expanded != subset:
        return _expand_pe_values(expanded, params, limit - 1)
    return expanded


def _expand_subset_once(subset: str, params: dict[str, str]) -> str:
    out = []
    i = 0
    while i < len(subset):
        if subset.startswith("<!--", i) or subset.startswith("<?", i):
            end = _skip_markup(subset, i)
            out.append(subset[i:end])
            i = end
            continue
        # EXP-02：实体声明关键字大小写不敏感（`<!entity` 也是合法写法）。
        if subset.upper().startswith("<!ENTITY", i):
            name, value, is_param, end = _entity_decl(subset, i)
            if is_param and name:
                params[name] = _expand_pe_values(value, params)
            out.append(subset[i:end])
            i = end
            continue
        if subset.startswith("<!", i):
            end = _skip_markup(subset, i)
            out.append(subset[i:end])
            i = end
            continue
        if subset[i] == "%":
            name, nxt = _read_pe_name(subset, i)
            if name and name in params:
                # §4.4.8：替换文本按前后各补一个空格的方式包含。
                out.append(" " + params[name] + " ")
                i = nxt
                continue
        out.append(subset[i])
        i += 1
    return "".join(out)


def expand_doctype_pes(text: str) -> str:
    """把 DOCTYPE 内部子集中 DeclSep 位置的参数实体引用就地展开。"""
    if "%" not in text or "<!ENTITY" not in text.upper():
        return text
    lb, rb = _find_internal_subset(text)
    if lb < 0:
        return text
    subset = text[lb + 1:rb]
    budget = len(subset) * 4 + 4096
    params: dict[str, str] = {}
    for _ in range(32):
        new = _expand_subset_once(subset, params)
        if new == subset:
            break
        if len(new) > budget:
            break
        subset = new
    return text[:lb + 1] + subset + text[rb:]


def xml_root(data: bytes):
    """解码 + 展开内部子集参数实体 + 解析。"""
    return ET.fromstring(expand_doctype_pes(decode_markup(data)))


# XML 属性名带 `{uri}` 前缀；转回 `prefix:local` 供读取层统一处理。
_NS_PREFIX = {
    "http://www.w3.org/XML/1998/namespace": "xml",
    "http://www.w3.org/1999/xlink": "xlink",
    "http://www.idpf.org/2007/ops": "epub",
    "http://www.w3.org/1999/xhtml": "",
    "http://www.w3.org/2000/svg": "",
    "http://www.w3.org/1998/Math/MathML": "",
}


def et_attr_key(key: str) -> str:
    if key.startswith("{"):
        uri, _, local = key[1:].partition("}")
        prefix = _NS_PREFIX.get(uri)
        return ("%s:%s" % (prefix, local)) if prefix else local
    return key


def node_from_element(el) -> Node:
    """把 ElementTree 元素（内部实体/CDATA 已由 expat 正确展开）转成 Node 树。

    H02：CDATA 正文在 HTMLParser 下落到 handle_decl 被整段丢弃，改用 XML 解析后
    CDATA 合并进 `.text`；H03：内部一般实体由 expat 展开；H06：保留内联子树，
    隐藏后代与 id 都能被后续统一规则处理。
    """
    node = Node(local_name(el.tag), [(et_attr_key(k), v) for k, v in el.attrib.items()])
    if el.text:
        node.children.append(Node("#text", text=el.text))
    for child in el:
        node.children.append(node_from_element(child))
        if child.tail:
            node.children.append(Node("#text", text=child.tail))
    return node


def kids(el, name: str):
    return [c for c in list(el) if local_name(c.tag) == name]


def first(el, name: str):
    for c in list(el):
        if local_name(c.tag) == name:
            return c
    return None


def iter_all(el, name: str):
    for c in el.iter():
        if local_name(c.tag) == name:
            yield c


def attr(el, name: str, default: str = "") -> str:
    """取无命名空间属性；`xml:lang` 等带命名空间的按本地名兜底取一次。"""
    if name in el.attrib:
        return el.attrib[name]
    for k, v in el.attrib.items():
        if local_name(k) == name.lower():
            return v
    return default


# --------------------------------------------------------------------------
# OPF / container
# --------------------------------------------------------------------------

# --- 归档文件名 -----------------------------------------------------------
#
# OCF 规定 ZIP 条目名是 UTF-8。通用标志位 11（0x800）置位时 zipfile 按 UTF-8
# 解码；未置位时它按 CP437 解，中文/非 ASCII 名就变成乱码，`OEBPS/雪.xhtml`
# 之类合法名字查不到。这里按字节重解一次，两种标志位都能定位到同一个条目。

def fix_zip_name(info: zipfile.ZipInfo) -> str:
    if info.flag_bits & 0x800:
        return info.filename
    try:
        return info.filename.encode("cp437").decode("utf-8")
    except (UnicodeEncodeError, UnicodeDecodeError):
        return info.filename


class ZipBook:
    """以「规范化后的 UTF-8 归档路径」为键的只读视图。"""

    def __init__(self, z: zipfile.ZipFile) -> None:
        self._z = z
        self._by_name: dict[str, zipfile.ZipInfo] = {}
        for info in z.infolist():
            key = norm_zip_path(fix_zip_name(info))
            # EXP-02：重名条目取**首条**（与内核一致）；旧实现取尾条。
            if key not in self._by_name:
                self._by_name[key] = info
        # EXP-02：mimetype 一致性（首个条目 + 精确内容）。只记录，不阻断导出，
        # 免得纯图片 CBZ 之类没有 mimetype 的输入被判失败。
        self.mimetype_warning: str | None = None
        names = list(self._by_name)
        if names and names[0] != "mimetype":
            self.mimetype_warning = "mimetype 不是第一个条目（违反 EPUB 规范）"
        elif names:
            try:
                raw = self._z.read(self._by_name["mimetype"])
            except Exception:
                raw = b""
            if raw != b"application/epub+zip":
                self.mimetype_warning = (
                    "mimetype 内容必须精确为 application/epub+zip"
                )

    def namelist(self) -> list[str]:
        return list(self._by_name)

    def getinfo(self, name: str) -> zipfile.ZipInfo:
        key = norm_zip_path(name)
        if key not in self._by_name:
            raise KeyError(name)
        return self._by_name[key]

    def read(self, name) -> bytes:
        if isinstance(name, zipfile.ZipInfo):
            return self._z.read(name)
        return self._z.read(self.getinfo(name))


def find_rootfile(z: zipfile.ZipFile) -> str:
    """按 OCF 读 container.xml 的 rootfile；缺失才退回首个 .opf。"""
    try:
        raw = z.read("META-INF/container.xml")
    except KeyError:
        raw = None
    if raw is not None:
        try:
            root = xml_root(raw)
            for rf in iter_all(root, "rootfile"):
                if not is_ns(rf, "rootfile", "urn:oasis:names:tc:opendocument:xmlns:container"):
                    continue
                full = ns_attr(rf, "full-path", "urn:oasis:names:tc:opendocument:xmlns:container") or attr(rf, "full-path")
                if full:
                    return resolve_href("", full)[0]
        except ET.ParseError:
            pass
    for n in z.namelist():
        if n.lower().endswith(".opf"):
            return norm_zip_path(n)
    raise ValueError("EPUB 中没有 .opf 文件（container.xml 缺失且无 .opf）")


def parse_opf(z: zipfile.ZipFile, opf_path: str) -> dict:
    root = xml_root(z.read(opf_path))
    base = posixpath.dirname(opf_path)

    package = root
    if not is_ns(root, "package", W_OPF):
        package = next((p for p in iter_all(root, "package")
                        if is_ns(p, "package", W_OPF)), root)

    md = first_ns(package, "metadata", W_OPF)
    title = ""
    author = ""
    refines = []
    if md is not None:
        for t in iter_all(md, "title"):
            if not is_ns(t, "title", W_DC):
                continue
            title = "".join(t.itertext()).strip()
            break
        for c in iter_all(md, "creator"):
            if not is_ns(c, "creator", W_DC):
                continue
            author = "".join(c.itertext()).strip()
            break
        # EXP-02：meta refines 不能丢；宿主可据此还原 role / file-as 等修饰关系。
        for m in iter_all(md, "meta"):
            if not is_ns(m, "meta", W_OPF):
                continue
            target = ns_attr(m, "refines", W_OPF) or attr(m, "refines")
            if not target:
                continue
            refines.append({
                "target": target.lstrip("#"),
                "property": ns_attr(m, "property", W_OPF) or attr(m, "property"),
                "scheme": ns_attr(m, "scheme", W_OPF) or attr(m, "scheme"),
                "value": re.sub(r"\s+", " ", "".join(m.itertext())).strip(),
            })
    unique_id = ns_attr(package, "unique-identifier", W_OPF) or attr(package, "unique-identifier")
    identifiers = []
    if md is not None:
        for ident in iter_all(md, "identifier"):
            if not is_ns(ident, "identifier", W_DC):
                continue
            identifiers.append({
                "id": attr(ident, "id"),
                "value": "".join(ident.itertext()).strip(),
                "scheme": ns_attr(ident, "scheme", W_OPF) or attr(ident, "scheme"),
            })
    book_id = ""
    for it in identifiers:
        if unique_id and it["id"] == unique_id:
            book_id = it["value"]
            break
    if not book_id and identifiers:
        book_id = identifiers[0]["value"]

    manifest = {}
    man = first_ns(package, "manifest", W_OPF)
    items = kids_ns(man, "item", W_OPF) if man is not None else []
    for it in items:
        iid = attr(it, "id")
        if not iid:
            continue
        href = attr(it, "href")
        path, _frag = resolve_href(base, href)
        manifest[iid] = {
            "id": iid,
            "href": href,
            "path": path,
            "media_type": attr(it, "media-type").strip().lower(),
            "properties": attr(it, "properties").split(),
            "fallback": attr(it, "fallback"),
        }
    media = {v["path"].lower(): v["media_type"] for v in manifest.values()}

    spine_el = first_ns(package, "spine", W_OPF)
    spine = []
    toc_id = attr(spine_el, "toc") if spine_el is not None else ""
    if spine_el is not None:
        for ir in kids_ns(spine_el, "itemref", W_OPF):
            idref = attr(ir, "idref")
            it = manifest.get(idref)
            spine.append({
                "idref": idref,
                "linear": attr(ir, "linear", "yes").strip().lower() != "no",
                "properties": attr(ir, "properties").split(),
                "item": it,
            })
    return {
        "base": base,
        "title": title,
        "author": author,
        "refines": refines,
        "book_id": book_id,
        "manifest": manifest,
        "media": media,
        "spine": spine,
        "toc_id": toc_id,
        "version": attr(package, "version"),
    }


# --------------------------------------------------------------------------
# XHTML -> 保留结构的片段
# --------------------------------------------------------------------------

VOID = {"br", "hr", "img", "area", "base", "col", "embed", "input", "link",
        "meta", "param", "source", "track", "wbr"}

DROP = {"script", "head", "title", "meta", "link", "template",
        "noscript", "iframe", "object", "audio", "video", "canvas"}

KEEP = {
    "h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "blockquote", "pre",
    "ul", "ol", "li", "dl", "dt", "dd", "table", "caption", "thead",
    "tbody", "tfoot", "tr", "td", "th", "figure", "figcaption", "hr",
    "section", "article", "header", "footer", "aside", "main", "nav",
    "a", "em", "strong", "i", "b", "u", "s", "span", "sup", "sub", "code",
    "kbd", "samp", "mark", "q", "cite", "abbr", "time", "small", "big",
    "ruby", "rt", "rp", "bdi", "bdo", "br", "img", "style",
}

BLOCK = {"h1", "h2", "h3", "h4", "h5", "h6", "p", "div", "blockquote",
         "pre", "ul", "ol", "li", "dl", "dt", "dd", "table", "tr", "td",
         "th", "figure", "figcaption", "hr", "section", "article", "header",
         "footer", "aside", "main", "nav", "caption"}


class Node:
    __slots__ = ("tag", "attrs", "children", "text")

    def __init__(self, tag, attrs=None, text=""):
        self.tag = tag
        self.attrs = dict(attrs or {})
        self.children = []
        self.text = text


class TreeBuilder(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("#root")
        self.stack = [self.root]

    def handle_starttag(self, tag, attrs):
        tag = local_name(tag)
        node = Node(tag, attrs)
        self.stack[-1].children.append(node)
        if tag not in VOID:
            self.stack.append(node)

    def handle_startendtag(self, tag, attrs):
        self.stack[-1].children.append(Node(local_name(tag), attrs))

    def handle_endtag(self, tag):
        tag = local_name(tag)
        for i in range(len(self.stack) - 1, 0, -1):
            if self.stack[i].tag == tag:
                del self.stack[i:]
                return

    def handle_data(self, data):
        if data:
            self.stack[-1].children.append(Node("#text", text=data))


# CSS `display` / `visibility` 的隐藏值。H14：同一 style 里多次声明时以
# **最后一次**为准（`display:none;display:block` 必须可见），不能用子串匹配。
_HIDDEN_DISPLAY = {"none"}
_HIDDEN_VISIBILITY = {"hidden", "collapse"}


# EXP-02：CSS 注释里的声明不生效，级联前先剥掉。
_CSS_COMMENT = re.compile(r"/\*.*?\*/", re.S)


# EXP-02/SEC：书籍 CSS 进入单文件阅读器前的安全清洗。
#
# EXP-01 曾因「SVG <style> 可用 url(...) 外发信息、隐藏外壳 UI」而把 SVG style
# 列入 _SVG_ACTIVE 主动丢弃。EXP-02 为保留排版语义放行了正文 <style> 与 .css，
# 同一攻击面从正文重新打开。这里按 at-rule / 规则块 / 声明三级白名单过滤：
#   - 禁 @import、外部 url()、expression()/behavior/-moz-binding 等脚本式 CSS；
#   - 禁命中阅读器外壳（#bar/#meta/#page/.toc-item…）与 html/body/* 的布局属性；
#   - 保留 @media / @supports / @font-face / @keyframes 与常规排版声明。
# 尖括号仍转义，保证 CSS 不能闭合 <style>。

_CSS_ESCAPE_RE = re.compile(r"\\([0-9a-fA-F]{1,6})\s?|\\(.)", re.S)
_SHELL_IDS = frozenset({
    "bar", "meta", "main", "side", "read", "reader", "page", "nav", "toclist",
    "tocbtn", "smaller", "bigger", "night", "prev", "next", "pos",
})
_SHELL_CLASSES = frozenset({
    "btn", "spacer", "toc-item", "toc-group", "target", "hide", "pos", "night",
})
_ALLOWED_AT_RULES = frozenset({
    "@media", "@supports", "@font-face", "@keyframes", "@-webkit-keyframes", "@page",
})
_SCRIPT_PROPS = frozenset({
    "behavior", "-ms-behavior", "-moz-binding", "-webkit-binding", "binding",
    "expression",
})
_SHELL_LAYOUT_PROPS = frozenset({
    "display", "visibility", "opacity", "position", "z-index", "transform",
})
_ROOT_SELECTORS = frozenset({"html", "body", "*"})


def _css_unescape(text: str) -> str:
    """解 CSS 转义，供检测使用；引号保留转义以维持字符串边界。"""
    def repl(m: re.Match) -> str:
        raw = m.group(0)
        if m.group(1):
            try:
                ch = chr(int(m.group(1), 16))
            except ValueError:
                return raw
            if ch in ('"', "'"):
                return raw
            return ch
        ch = m.group(2) or ""
        return raw if ch in ('"', "'") else ch
    return _CSS_ESCAPE_RE.sub(repl, text)


def _strip_css_comments(text: str) -> str:
    """剥 CSS 注释，但不碰字符串里的 /* 字面量。"""
    out: list[str] = []
    i = 0
    n = len(text)
    quote = ""
    while i < n:
        ch = text[i]
        if quote:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == quote:
                quote = ""
            i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            end = text.find("*/", i + 2)
            i = n if end < 0 else end + 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _css_statements(text: str):
    """把 CSS 切成 (kind, prelude, block)；kind 为 'block' 或 'decl'。"""
    i = 0
    n = len(text)
    start = 0
    paren = 0
    quote = ""
    while i < n:
        ch = text[i]
        if quote:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == quote:
                quote = ""
            i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            i += 1
            continue
        if ch == "(":
            paren += 1
            i += 1
            continue
        if ch == ")":
            paren = max(0, paren - 1)
            i += 1
            continue
        if ch == "{":
            prelude = text[start:i]
            j = i + 1
            depth = 1
            inner_quote = ""
            while j < n and depth > 0:
                c = text[j]
                if inner_quote:
                    if c == "\\" and j + 1 < n:
                        j += 2
                        continue
                    if c == inner_quote:
                        inner_quote = ""
                elif c in ('"', "'"):
                    inner_quote = c
                elif c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                j += 1
            yield "block", prelude, text[i + 1:j - 1]
            i = j
            start = i
            continue
        if ch == ";" and paren == 0:
            yield "decl", text[start:i], ""
            i += 1
            start = i
            continue
        i += 1
    tail = text[start:].strip()
    if tail:
        yield "decl", tail, ""


def _css_url_ok(raw: str) -> bool:
    u = _strip_url_control_chars(raw.strip().strip("\"'"))
    low = u.lower()
    if not low or low.startswith("#"):
        return True
    if low.startswith("data:"):
        # 书内嵌字体同样安全；可执行类型沿用 EXP-01 的 data 白名单。
        if _is_safe_data_type(u):
            return True
        return low.split(",", 1)[0].split(";", 1)[0] in _CSS_FONT_TYPES
    if low.startswith("//"):
        return False
    if _url_scheme(u):
        return False
    return True


_CSS_FONT_TYPES = frozenset({
    "data:font/woff", "data:font/woff2", "data:font/ttf", "data:font/otf",
    "data:application/font-woff", "data:application/x-font-ttf",
})


def _css_decls_ok(value: str) -> bool:
    low = value.lower()
    if "expression(" in low or "expression (" in low:
        return False
    for m in re.finditer(r"url\s*\(\s*([^)]*)\)", value, re.I | re.S):
        if not _css_url_ok(m.group(1)):
            return False
    return True


def _css_safe_selector(sel: str) -> str | None:
    for m in re.finditer(r"#([A-Za-z_][\w-]*)", sel):
        if m.group(1).lower() in _SHELL_IDS:
            return None
    for m in re.finditer(r"\.([A-Za-z_][\w-]*)", sel):
        if m.group(1).lower() in _SHELL_CLASSES:
            return None
    for m in re.finditer(r"(?:id|class)\s*=\s*[\"']?([^\"'\] ]+)", sel, re.I):
        val = m.group(1).lower()
        if val in _SHELL_IDS or val in _SHELL_CLASSES:
            return None
    return sel


def _split_css_decls(text: str) -> list[str]:
    """按分号拆声明，但不拆 data: URI 的参数分号与字符串里的分号。"""
    out: list[str] = []
    start = 0
    paren = 0
    quote = ""
    i = 0
    while i < len(text):
        ch = text[i]
        if quote:
            if ch == "\\" and i + 1 < len(text):
                i += 2
                continue
            if ch == quote:
                quote = ""
        elif ch in ('"', "'"):
            quote = ch
        elif ch == "(":
            paren += 1
        elif ch == ")":
            paren = max(0, paren - 1)
        elif ch == ";" and paren == 0:
            out.append(text[start:i])
            start = i + 1
        i += 1
    out.append(text[start:])
    return out


def _sanitize_css_decls(text: str, root_rule: bool = False) -> str:
    kept: list[str] = []
    for part in _split_css_decls(text):
        if ":" not in part:
            continue
        prop, _, value = part.partition(":")
        prop = prop.strip().lower()
        value = value.strip()
        if not prop or not value or prop in _SCRIPT_PROPS:
            continue
        if root_rule and prop in _SHELL_LAYOUT_PROPS:
            continue
        if not _css_decls_ok(value):
            continue
        kept.append(prop + ":" + value)
    return ";".join(kept) + (";" if kept else "")


def _sanitize_css_tree(text: str) -> str:
    out: list[str] = []
    for kind, prelude, body in _css_statements(text):
        p = prelude.strip()
        if not p:
            continue
        low = p.lower()
        if kind == "block":
            if low.startswith("@"):
                # 匹配 at-rule 名本身，@keyframes abc / @media(...) 都要取到关键字。
                name = re.match(r"@[\w-]+", low)
                if name is None or name.group(0) not in _ALLOWED_AT_RULES:
                    continue
                inner = _sanitize_css_tree(body)
                if inner:
                    out.append(p + "{" + inner + "}")
            else:
                sel = _css_safe_selector(p)
                if sel is None:
                    continue
                root = all(s.strip().lower() in _ROOT_SELECTORS for s in sel.split(","))
                decls = _sanitize_css_decls(body, root_rule=root)
                if decls:
                    out.append(sel + "{" + decls + "}")
        elif not low.startswith("@"):
            decls = _sanitize_css_decls(p)
            if decls:
                out.append(decls)
    return "\n".join(out)


def sanitize_css(css: str) -> str:
    """把书内 CSS 安全放进 <style>：白名单过滤 + 尖括号转义（EXP-01/EXP-02）。

    合法排版（字体、颜色、@media、@font-face、data: 图）保留；会外发信息、
    执行脚本或遮盖阅读器外壳的构造被移除。尖括号转义保证不能闭合标签。
    """
    cleaned = _strip_css_comments(_css_unescape(css or ""))
    safe = _sanitize_css_tree(cleaned)
    return safe.replace("<", "\\3c ").replace(">", "\\3e ")


def _style_cascade(style: str) -> dict[str, str]:
    """把内联 style 解析成「属性 -> 最后一次声明值」；非法片段忽略。

    EXP-02：先剥离 CSS 注释 `/* … */`，并让 `!important` 声明胜过同属性的
    普通声明（旧实现把 `display: none !important` 当成 `none !important`）。
    """
    out: dict[str, str] = {}
    important: set[str] = set()
    cleaned = _CSS_COMMENT.sub("", style or "")
    for decl in cleaned.split(";"):
        if ":" not in decl:
            continue
        prop, _, value = decl.partition(":")
        prop = prop.strip().lower()
        value = value.strip().lower()
        is_important = False
        if value.endswith("!important"):
            value = value[: -len("!important")].strip()
            is_important = True
        if not prop or not value:
            continue
        if prop in important and not is_important:
            # 已有 !important 声明，普通声明不能覆盖它。
            continue
        out[prop] = value
        if is_important:
            important.add(prop)
    return out


def is_hidden(node: Node) -> bool:
    """**视觉**可见性判断，不掺入无障碍语义。

    H04：`aria-hidden="true"` 只影响辅助技术，内容仍然视觉可见，不能删除；
    该属性由 add_common 原样保留。H14：display/visibility 按级联取最后一次声明。
    """
    a = node.attrs
    if "hidden" in a:
        return True
    cascade = _style_cascade(a.get("style", ""))
    if cascade.get("display", "") in _HIDDEN_DISPLAY:
        return True
    if cascade.get("visibility", "") in _HIDDEN_VISIBILITY:
        return True
    return False


# SVG/MathML 里可能触发脚本的元素：主动内容一律不进导出物（H13）。
_SVG_ACTIVE = {
    "script", "handler", "foreignobject", "animate", "animatetransform",
    "animatecolor", "animatemotion", "set", "discard",
    # EXP-01：SVG <style> 可向单文件阅读器注入任意全局 CSS（隐藏外壳 UI、
    # 用 url(...) 外发信息）；MathML <annotation-xml> 可夹带 XHTML/SVG 内容。
    "style", "annotation-xml",
}
# 资源引用属性：要做白名单 URL 校验与归档内解析。
_SVG_HREF = {"href", "xlink:href", "src"}
# data: 图中允许的内嵌媒体类型。
_DATA_IMAGE_TYPES = {
    "image/png", "image/jpeg", "image/gif", "image/webp",
    "image/x-icon", "image/bmp",
}
# data: 里可执行 / 可导航的类型：点击或嵌套即可在单文件阅读器里执行脚本（EXP-01）。
_DATA_BLOCKED_TYPES = {
    "image/svg+xml", "application/xhtml+xml", "application/xhtml",
    "text/html", "text/xml", "application/xml",
    "text/javascript", "application/javascript", "text/ecmascript",
    "application/ecmascript",
}
# <a href> 允许的协议白名单（EXP-01）：只放行 #片段、相对路径与下列 scheme。
_NAV_SCHEMES = ("http:", "https:", "mailto:")


def _strip_url_control_chars(url: str) -> str:
    """按 WHATWG URL 解析行为剥离控制字符（EXP-01）。

    浏览器会先去掉首尾 C0 控制字符与空格，并删除所有 ASCII tab / LF / CR，
    再判定协议——所以 `java\\tscript:alert(1)`、`\\x01javascript:alert(1)`
    这类变体能绕过「按前缀比黑名单」的旧实现。
    """
    u = url.strip("".join(chr(c) for c in range(0x00, 0x21)))
    return u.replace("\t", "").replace("\n", "").replace("\r", "")


def _url_scheme(u: str) -> str:
    """取小写 scheme（含冒号）；无 scheme 返回空串。"""
    i = 0
    n = len(u)
    while i < n and (u[i].isalnum() or u[i] in "+-."):
        i += 1
    if i > 0 and i < n and u[i] == ":":
        return u[: i + 1].lower()
    return ""


def _is_safe_data_type(url: str) -> bool:
    """data: 载荷的类型是否安全：只放行栅格图片。"""
    head = url[5:].split(",", 1)[0]
    mime = head.split(";", 1)[0].strip().lower()
    if not mime or mime in _DATA_BLOCKED_TYPES:
        return False
    return mime in _DATA_IMAGE_TYPES


def _safe_nav_href(href: str) -> str:
    """<a href> 的协议白名单（EXP-01）。

    返回可安全输出的 href；不安全时返回 `"#"`。只允许 `#fragment`、无 scheme 的
    相对路径（`//host` 形式的协议相对 URL 不算）与 http/https/mailto。
    """
    u = _strip_url_control_chars(href)
    if not u:
        return ""
    if u.startswith("#"):
        return u
    scheme = _url_scheme(u)
    if scheme == "":
        return "#" if u.startswith("//") else u
    if scheme in _NAV_SCHEMES:
        return u
    return "#"


def _safe_url(url: str) -> bool:
    """仅允许相对路径 / 片段 / 安全 data: 图；拒绝脚本与外部协议（H13/EXP-01）。"""
    u = _strip_url_control_chars(url).lower()
    if not u or u.startswith("#"):
        return True
    if u.startswith("data:"):
        return _is_safe_data_type(u)
    if "://" in u or u.startswith("//") or ":" in u.split("/", 1)[0]:
        return False
    return True


def raw_xml(node: Node, exporter: "Exporter | None" = None) -> str:
    """按原结构回写 SVG / MathML 子树（H2），并做面向矢量图的安全清洗（H13）
    与归档内资源内嵌（H08）。"""
    if node.tag == "#text":
        return htmlescape(node.text)
    if node.tag in _SVG_ACTIVE:
        return ""
    parts = []
    for name, value in node.attrs.items():
        low = name.lower()
        if low.startswith(_ACTIVE_PREFIX):  # onload / onclick / ...（H13）
            continue
        if low in _SVG_HREF:
            if not _safe_url(value):
                continue
            resolved = exporter.inline_foreign_resource(value) if exporter else ""
            if resolved:
                parts.append(' href="%s"' % resolved)
                continue
            if value.strip().lower().startswith("data:"):
                parts.append(' href="%s"' % htmlescape(value, quote=True))
            continue
        parts.append(' %s="%s"' % (name, htmlescape(value, quote=True)))
    body = "".join(raw_xml(c, exporter) for c in node.children)
    return "<%s%s>%s</%s>" % (node.tag, "".join(parts), body, node.tag)


class Exporter:
    """把 DOM 转成受限的 HTML 片段；链接改写成章节跳转，图片内嵌为 data URI。"""

    def __init__(self, z: zipfile.ZipFile, base: str, chapter_paths: list[str],
                 embed_images: bool = True, budget: int = 12 * 1024 * 1024):
        self.z = z
        self.base = base
        self.chapter_paths = chapter_paths
        self.embed_images = embed_images
        self.budget = budget
        self.names = set(z.namelist())
        self.base_doc = ""  # 纯 #frag 指向的文档，由章节解析时设置（H09）

    def rewrite_link(self, href: str) -> tuple[int, str] | None:
        # H01/H09：带文件名的同章 / 跨章链接按有效基址（含 <base href>）解析；
        # 纯 #frag 指向 base_doc 而非链接所在的章节自身。
        path, frag = resolve_href(self.base, href)
        if href.startswith("#"):
            path = self.base_doc or path
        for i, p in enumerate(self.chapter_paths):
            if p == path:
                return i, frag
        return None

    def inline_foreign_resource(self, href: str) -> str:
        """把 SVG 子树里指向归档图片的相对 URL 变成 data URI（H08）。"""
        if not self.embed_images or not href:
            return ""
        path, _frag = resolve_href(self.base, href)
        if path not in self.names:
            return ""
        info = self.z.getinfo(path)
        if info.file_size > self.budget:
            return ""
        data = self.z.read(path)
        self.budget -= len(data)
        mime = guess_mime(path)
        b64 = base64.b64encode(data).decode("ascii")
        return "data:%s;base64,%s" % (mime, b64)

    def image_html(self, node: Node) -> str:
        src = node.attrs.get("src", "")
        has_alt = "alt" in node.attrs
        alt = node.attrs.get("alt", "")
        path, _frag = resolve_href(self.base, src)
        # H15：显式空 alt 是装饰性图像的语义，不能替换成文件名。
        label = alt if has_alt else (posixpath.basename(path) or "图片")
        label = htmlescape(label)
        # 图片自身的 id 是目录锚点的目标，导出时必须保留（H3）。
        ident = node.attrs.get("id", "").strip()
        id_attr = ' id="%s"' % htmlescape(ident, quote=True) if ident else ""
        # H07：合法 data: 图直接保留，不再当归档缺失。
        if src.strip().lower().startswith("data:"):
            mime = src[5:].split(";", 1)[0].split(",", 1)[0].strip().lower()
            if mime in _DATA_IMAGE_TYPES:
                return '<img%s alt="%s" src="%s">' % (
                    id_attr, label, htmlescape(src, quote=True),
                )
        if self.embed_images and path in self.names:
            info = self.z.getinfo(path)
            if info.file_size <= self.budget:
                data = self.z.read(path)
                self.budget -= len(data)
                mime = attr_simple(node, "media-type") or guess_mime(path)
                b64 = base64.b64encode(data).decode("ascii")
                return '<img%s alt="%s" src="data:%s;base64,%s">' % (
                    id_attr, label, mime, b64,
                )
        return '<span%s class="missing-image">［图片：%s］</span>' % (
            id_attr, label,
        )

    def walk(self, node: Node, out: list[str]) -> None:
        tag = node.tag
        if tag == "#text":
            out.append(htmlescape(node.text))
            return
        if tag == "#root":
            for c in node.children:
                self.walk(c, out)
            return
        if tag == "head":
            # EXP-02：head 不是正文，但其中的 <style> 是书籍排版语义。
            for c in node.children:
                if c.tag == "style":
                    self.walk(c, out)
            return
        if tag in DROP or is_hidden(node):
            return
        if tag == "style":
            out.append("<style>%s</style>" % sanitize_css("".join(text_of(node))))
            return
        if tag in ("svg", "math"):
            out.append(raw_xml(node, self))
            return
        if tag == "br":
            out.append("<br>")
            return
        if tag == "img":
            out.append(self.image_html(node))
            return
        if tag == "a":
            href = node.attrs.get("href", "")
            # EXP-01：先剥控制字符再判协议；白名单外的 scheme（javascript:、
            # vbscript:、data: 等）一律降级为 "#"，并且不交给 rewrite_link。
            cleaned = _strip_url_control_chars(href) if href else ""
            scheme = _url_scheme(cleaned) if cleaned else ""
            nav_ok = (
                not cleaned
                or cleaned.startswith("#")
                or scheme == ""
                or scheme in _NAV_SCHEMES
            )
            target = self.rewrite_link(href) if (href and nav_ok) else None
            attrs = []
            if target is not None:
                attrs.append('data-ch="%d"' % target[0])
                if target[1]:
                    attrs.append('data-frag="%s"' % htmlescape(target[1], quote=True))
                attrs.append('href="#"')
            elif href:
                # H13/EXP-01：书籍内容与阅读器外壳隔离，javascript:/data: 等非导航
                # URL 不能进入导出物成为可执行的点击目标。
                safe = _safe_nav_href(href) if nav_ok else "#"
                if safe and safe != "#":
                    attrs.append('href="%s"' % htmlescape(safe, quote=True))
                else:
                    attrs.append('href="#"')
            add_common(node, attrs)
            out.append("<a %s>" % " ".join(attrs) if attrs else "<a>")
            for c in node.children:
                self.walk(c, out)
            out.append("</a>")
            return
        if tag not in KEEP:
            for c in node.children:
                self.walk(c, out)
            return
        attrs = []
        add_common(node, attrs)
        open_tag = "<%s%s>" % (tag, (" " + " ".join(attrs)) if attrs else "")
        close_tag = "</%s>" % tag
        out.append(open_tag)
        # H06：pre 保留内联子树（子节点的 id、隐藏后代统一按可见性规则处理），
        # 不再用 text_of 把整段拍成纯文本——那会让 hidden 后代重新出现、id 消失。
        for c in node.children:
            self.walk(c, out)
        out.append(close_tag)


def attr_simple(node: Node, name: str) -> str:
    return node.attrs.get(name, "")


def text_of(node: Node) -> list[str]:
    if node.tag == "#text":
        return [node.text]
    out = []
    for c in node.children:
        out.extend(text_of(c))
    return out


# 允许原样保留的语义属性。H05：`reversed` 是有序列表升降序语义，必须保留。
# H11：abbr@title、time@datetime、aria-label 与 role 承载说明 / 机器可读日期 /
# 无障碍关系，视觉文字仍在但语义不能丢。
_SAFE_ATTRS = {
    "id", "lang", "dir", "class", "start", "value", "colspan", "rowspan",
    "scope", "xml:lang", "reversed", "title", "datetime", "aria-label",
    "aria-hidden", "role", "headers", "abbr", "cite",
}
# 主动内容 / 事件属性永远不保留（H13）。
_ACTIVE_PREFIX = ("on",)


def _is_safe_attr(name: str) -> bool:
    low = name.lower()
    if low.startswith(_ACTIVE_PREFIX):
        return False
    return low in _SAFE_ATTRS


def _attr_any(node: Node, name: str):
    """属性查找：先逐字匹配，再退到大小写无关（脏语料兼容，与内核 `attr_ci` 一致）。

    EXP-02：旧实现只做逐字匹配，XML 路径上的 `HREF` / `ID` 取不到。
    """
    attrs = node.attrs
    if name in attrs:
        return attrs[name]
    low = name.lower()
    for k, v in attrs.items():
        if k.lower() == low:
            return v
    return None


def add_common(node: Node, attrs: list[str]) -> None:
    """按白名单保留结构 + 语义属性，杜绝事件属性等主动内容。"""
    emitted: set[str] = set()
    # EXP-02：xml:lang 优先；它与无前缀 lang 同时存在时只输出一个 lang，
    # 旧实现会输出两个重复的 lang 属性。
    order = ["xml:lang"] + [n for n in _SAFE_ATTRS if n != "xml:lang"]
    for name in order:
        v = _attr_any(node, name)
        if v is None or v == "":
            # reversed 等布尔属性即使空值也要保留语义
            if name == "reversed" and _attr_any(node, name) is not None:
                attrs.append("reversed")
                emitted.add("reversed")
            continue
        key = "lang" if name == "xml:lang" else name
        if key in emitted:
            continue
        emitted.add(key)
        attrs.append('%s="%s"' % (key, htmlescape(v, quote=True)))
    # epub:type → data-epub-type（脚注 / 术语等角色语义）。
    v = _attr_any(node, "epub:type")
    if v:
        attrs.append('data-epub-type="%s"' % htmlescape(v, quote=True))


def guess_mime(path: str) -> str:
    ext = posixpath.splitext(path.lower())[1]
    return {
        ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
        ".gif": "image/gif", ".svg": "image/svg+xml", ".webp": "image/webp",
        ".woff": "font/woff", ".woff2": "font/woff2", ".ttf": "font/ttf",
        ".otf": "font/otf", ".css": "text/css",
    }.get(ext, "application/octet-stream")


def clean_title_text(node: Node) -> str:
    return re.sub(r"\s+", " ", "".join(text_of(node))).strip()


# --------------------------------------------------------------------------
# 导航：EPUB3 nav 与 EPUB2 NCX
# --------------------------------------------------------------------------

def node_label(node) -> str:
    """按内容顺序合并字符数据与图片 alt，作为目录标签（H10）。

    nav 项内容模型允许图文混排（`<a>图<img alt="混排"/>目录</a>`）。旧实现
    先取纯字符数据，图片 alt 夹在中间就被整段丢掉；现在沿文档顺序把 img /
    svg image 的 alt 与文字片段拼起来，装饰性空 alt 不贡献文字。
    """
    pieces: list[str] = []

    def walk(el) -> None:
        if el.text:
            pieces.append(el.text)
        for child in el:
            name = local_name(child.tag)
            if name in ("img", "image"):
                alt = attr(child, "alt").strip()
                if alt:
                    pieces.append(alt)
                # 嵌入资源的 tail 仍是标签文字
                if child.tail:
                    pieces.append(child.tail)
                continue
            walk(child)
            if child.tail:
                pieces.append(child.tail)

    walk(node)
    text = re.sub(r"\s+", " ", "".join(pieces)).strip()
    if text:
        return text
    for d in node.iter():
        if local_name(d.tag) == "title":
            t = re.sub(r"\s+", " ", "".join(d.itertext())).strip()
            if t:
                return t
    return attr(node, "aria-label").strip()


def doc_base_dir(root, path: str) -> tuple[str, str]:
    """返回 (相对链接的基址目录, 纯锚点指向的文档)。

    `<base href>` 以 `/` 结尾是目录基址；否则是文件基址，纯 `#frag`
    指向该文件而不是当前文档本身（H3）。
    """
    for b in iter_all(root, "base"):
        if not is_ns(b, "base", W_XHTML):
            continue
        href = attr(b, "href").strip()
        if href:
            p, _frag = resolve_href(posixpath.dirname(path), href)
            if href.endswith("/"):
                return p, path
            return posixpath.dirname(p), p
    d = posixpath.dirname(path)
    return d, path


def _elem_hidden(el) -> bool:
    """ElementTree 元素的 `hidden` / `display:none` / `visibility:hidden` 判断。

    EXP-02：parse_nav 拿到的是 ElementTree 元素（不是 `Node`），不能直接用
    `is_hidden`；`hidden="false"` 按内核口径不算隐藏。
    """
    a = el.attrib
    style = ""
    for k, v in a.items():
        if local_name(k) == "hidden" and v.strip().lower() != "false":
            return True
        if local_name(k) == "style":
            style = v
    if not style:
        return False
    cascade = _style_cascade(style)
    return (cascade.get("display", "") in _HIDDEN_DISPLAY
            or cascade.get("visibility", "") in _HIDDEN_VISIBILITY)


def parse_nav(z: zipfile.ZipFile, path: str, base: str) -> list[dict]:
    root = xml_root(z.read(path))
    base, base_doc = doc_base_dir(root, path)
    nav = None
    nav_candidates = [c for c in iter_all(root, "nav") if is_ns(c, "nav", W_XHTML)]
    for cand in nav_candidates:
        etype = ns_attr(cand, "type", W_EPUB) or attr(cand, "type")
        if "toc" in etype.split():
            nav = cand
            break
    if nav is None and nav_candidates:
        nav = nav_candidates[0]
    if nav is None:
        return []
    out = []

    def walk(ol, level, hidden):
        for li in kids_ns(ol, "li", W_XHTML):
            # EXP-02：hidden 要沿 <nav> → <ol> → 父 <li> 向下继承。
            li_hidden = hidden or _elem_hidden(li)
            label = ""
            target = ""
            is_anchor = False
            for c in li:
                if is_ns(c, "a", W_XHTML):
                    label = node_label(c)
                    target = attr(c, "href")
                    is_anchor = True
                    break
                if is_ns(c, "span", W_XHTML):
                    label = node_label(c)
                    target = ""
                    is_anchor = False
                    break
            if label and not li_hidden:
                t = target.strip()
                if not t:
                    # EXP-02：空 href 的 <a> 指向基址文档自身；分组 <span> 没有目标。
                    p, frag = (base_doc, "") if is_anchor else ("", "")
                elif t.startswith("#"):
                    # 纯锚点：文件型 base 下指向 base 文档，不是 nav 自身。
                    p, frag = base_doc, unquote(t[1:])
                else:
                    p, frag = resolve_href(base, target)
                out.append({"level": level, "title": label, "path": p, "frag": frag})
            for sub in kids_ns(li, "ol", W_XHTML):
                walk(sub, level + 1, li_hidden or _elem_hidden(sub))

    for ol in kids_ns(nav, "ol", W_XHTML):
        walk(ol, 0, _elem_hidden(nav) or _elem_hidden(ol))
        break
    return out


def parse_ncx(z: zipfile.ZipFile, path: str, base: str) -> list[dict]:
    root = xml_root(z.read(path))
    navmap = next((n for n in iter_all(root, "navmap") if is_ns(n, "navMap", W_NCX)), None)
    out = []

    def walk(parent, level):
        for np in kids_ns(parent, "navpoint", W_NCX):
            label = ""
            # EXP-02：只取该 navPoint 的**直接子** navLabel/text。旧实现用
            # iter_all(np, "text")，父节点缺标题时会误抓子节点的标题。
            for nl in kids_ns(np, "navlabel", W_NCX):
                t = first_ns(nl, "text", W_NCX)
                if t is not None:
                    label = re.sub(r"\s+", " ", "".join(t.itertext())).strip()
                break
            c = first_ns(np, "content", W_NCX)
            src = attr(c, "src") if c is not None else ""
            p, frag = resolve_href(base, src)
            out.append({"level": level, "title": label or posixpath.basename(p),
                        "path": p, "frag": frag})
            walk(np, level + 1)

    if navmap is not None:
        walk(navmap, 0)
    return out


def choose_toc(z, opf, names):
    """按 EPUB3 nav → spine@toc NCX → 任意 NCX 的顺序选一份目录。"""
    manifest = opf["manifest"]
    base = opf["base"]
    # 1) manifest 中 properties 含 nav 的 XHTML
    for it in manifest.values():
        if "nav" in it["properties"] and it["path"] in names:
            try:
                items = parse_nav(z, it["path"], posixpath.dirname(it["path"]))
                if items:
                    return items, "nav"
            except (ET.ParseError, KeyError):
                pass
    # 2) spine@toc 指向的 NCX
    candidates = []
    if opf["toc_id"] and opf["toc_id"] in manifest:
        candidates.append(manifest[opf["toc_id"]]["path"])
    # 3) 其余 NCX
    for it in manifest.values():
        if it["path"].lower().endswith(".ncx"):
            candidates.append(it["path"])
    seen = set()
    for path in candidates:
        if path in seen or path not in names:
            continue
        seen.add(path)
        try:
            items = parse_ncx(z, path, posixpath.dirname(path))
        except (ET.ParseError, KeyError):
            items = []
        if items:
            return items, "ncx"
    return [], ""


# --------------------------------------------------------------------------
# 正文
# --------------------------------------------------------------------------

def build_chapters(z: zipfile.ZipFile, opf: dict, names: set[str]) -> tuple[list[dict], list[str], list[str]]:
    warnings = []
    # 先确定要读的 xhtml/svg 章节（跟随 fallback 链）
    plan = []
    for entry in opf["spine"]:
        # EXP-02：linear="no" 是辅助阅读序列（封面、索引等），不进主翻页。
        if not entry.get("linear", True):
            continue
        it = entry["item"]
        if it is None:
            warnings.append("spine 引用了不存在的 manifest id：%s" % entry["idref"])
            continue
        cur = it
        chain = 0
        while cur is not None and cur["media_type"] not in (XHTML_TYPES | {SVG_TYPE}):
            fb = opf["manifest"].get(cur.get("fallback") or "")
            if fb is None or chain > 8:
                cur = None
                break
            cur = fb
            chain += 1
        if cur is None:
            warnings.append("资源 %s 的媒体类型 %s 不可阅读且无可用 fallback"
                            % (it["path"], it["media_type"] or "（未声明）"))
            continue
        plan.append((entry, cur))

    # H01：链接改写必须基于**完整**章节索引。先在读完所有章节前确定会成功
    # 输出的路径表，再逐章解析；否则「指向后续章的链接」在解析当章时还不在
    # 表里，浏览器里仍指向未导出的 XHTML。缺章被跳过不留错位索引（N3）。
    paths = [item["path"] for _entry, item in plan if item["path"] in names]
    for _entry, item in plan:
        if item["path"] not in names:
            warnings.append("章节文件缺失：%s" % item["path"])

    exporter = Exporter(z, "", paths)
    chapters = []
    for entry, item in plan:
        path = item["path"]
        if path not in names:
            continue
        raw = z.read(path)
        title = ""
        lang = ""
        direction = ""
        if item["media_type"] == SVG_TYPE:
            # EXP-02：独立 SVG 章节要内联 DOM，不能降级成 data: 图片——否则
            # SVG 内部文字与锚点全部丢失。解析失败才退回图片，保证至少一页。
            try:
                svg_root = node_from_element(xml_root(raw))
                for t in iter_all_html(svg_root, "title"):
                    title = clean_title_text(t)
                    if title:
                        break
                exporter.base = posixpath.dirname(path)
                exporter.base_doc = path
                svg_out: list[str] = []
                exporter.walk(svg_root, svg_out)
                html = "".join(svg_out)
            except ET.ParseError:
                b64 = base64.b64encode(raw).decode("ascii")
                html = ('<div class="svg-page"><img alt="%s" src="data:image/svg+xml;base64,%s"></div>'
                        % (htmlescape(posixpath.basename(path)), b64))
        else:
            root_node, base, base_doc = parse_chapter_tree(raw, path)
            body = None
            for n in iter_all_html(root_node, "body"):
                body = n
                break
            body = body or root_node
            for h in ("h1", "h2", "h3"):
                found = next(iter_nodes(body, h), None)
                if found is not None:
                    title = clean_title_text(found)
                    if title:
                        break
            # 语言/方向：`xml:lang` 与 `dir` 通常写在 `<html>` 上，body 上没有时
            # 沿祖先取第一个声明（EPUB 3 允许两者任一处，都是继承语义）。
            roots = [body]
            roots.extend(iter_all_html(root_node, "html"))
            roots.append(root_node)
            for n in roots:
                if not lang:
                    lang = n.attrs.get("lang", "") or n.attrs.get("xml:lang", "")
                if not direction:
                    direction = n.attrs.get("dir", "")
                if lang and direction:
                    break
            exporter.base = base
            exporter.base_doc = base_doc
            out: list[str] = []
            # H12：`html` / `body` 被降为容器，但其合法锚点 id 不能丢——
            # 用零尺寸的 span 承载，供目录/链接定位；查询只在本书正文内进行。
            for container in roots:
                ident = container.attrs.get("id", "").strip()
                if ident:
                    out.append('<span class="anchor" id="%s"></span>'
                               % htmlescape(ident, quote=True))
            # EXP-02：<head><style> 是书籍排版语义，正文循环只走 body，
            # 这里显式把 head 里的样式表补进章节。
            for head in iter_all_html(root_node, "head"):
                for c in head.children:
                    if c.tag == "style":
                        exporter.walk(c, out)
            for c in body.children:
                exporter.walk(c, out)
            html = "".join(out)
        chapters.append({"title": title, "html": html, "lang": lang, "dir": direction})
    return chapters, paths, warnings


def collect_book_css(z: zipfile.ZipFile, opf: dict, names: set[str]) -> str:
    """收集 manifest 中的 .css 样式表，注入单文件阅读器（EXP-02）。"""
    parts: list[str] = []
    for it in opf["manifest"].values():
        path = it["path"]
        mt = it.get("media_type", "").split(";", 1)[0].strip().lower()
        if path not in names or (mt != "text/css" and not path.lower().endswith(".css")):
            continue
        parts.append(decode_markup(z.read(path)))
    return "\n".join(parts)


def iter_all_html(node: Node, tag: str):
    if node.tag == tag:
        yield node
    for c in node.children:
        yield from iter_all_html(c, tag)


def iter_nodes(node: Node, tag: str):
    return iter_all_html(node, tag)


def node_doc_base_dir(root: Node, path: str) -> tuple[str, str]:
    """Node 树版 doc_base_dir，供 HTMLParser 容错路径使用（H09）。"""
    for b in iter_all_html(root, "base"):
        href = b.attrs.get("href", "").strip()
        if href:
            p, _frag = resolve_href(posixpath.dirname(path), href)
            if href.endswith("/"):
                return p, path
            return posixpath.dirname(p), p
    return posixpath.dirname(path), path


def parse_chapter_tree(raw: bytes, path: str) -> tuple[Node, str, str]:
    """解析章节正文，返回 (Node 树, 有效基址目录, 纯锚点基准文档)。

    H02/H03：合法 XHTML 走 XML 解析——CDATA 正文与内部一般实体由 expat 正确
    处理；只有 XML 解析失败才按明确容错政策退回 HTMLParser。两条路径都用
    `<base href>` 计算有效基址（H09）。
    """
    try:
        root = xml_root(raw)
        base, base_doc = doc_base_dir(root, path)
        return node_from_element(root), base, base_doc
    except ET.ParseError:
        text = decode_markup(raw)
        builder = TreeBuilder()
        builder.feed(text)
        builder.close()
        node_root = builder.root
        base, base_doc = node_doc_base_dir(node_root, path)
        return node_root, base, base_doc


# --------------------------------------------------------------------------
# 模板
# --------------------------------------------------------------------------

HTML_TEMPLATE = r'''<!DOCTYPE html>
<html lang="__LANG__">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>__TITLE__</title>
<style>
:root{
  --bg:#f4f1ea; --paper:#fffdf8; --ink:#2b2620; --muted:#8a8175;
  --line:#e6dfd2; --accent:#8a5a2b; --shadow:0 2px 16px rgba(60,45,25,.08);
}
*{box-sizing:border-box}
html,body{margin:0;height:100%}
body{
  font-family:"Noto Serif SC","Songti SC","SimSun",Georgia,serif;
  background:var(--bg); color:var(--ink);
  display:flex; flex-direction:column; overflow:hidden;
}
#bar{
  flex:0 0 auto; display:flex; align-items:center; gap:14px;
  padding:10px 18px; background:var(--paper); border-bottom:1px solid var(--line);
  box-shadow:var(--shadow); z-index:5;
}
#bar .btn{
  border:1px solid var(--line); background:#fff; color:var(--ink);
  border-radius:8px; padding:6px 12px; cursor:pointer; font-size:13px;
  font-family:inherit; white-space:nowrap;
}
#bar .btn:hover{border-color:var(--accent); color:var(--accent)}
#bar .btn:disabled{opacity:.4; cursor:not-allowed}
#bar .spacer{flex:1}
#meta{text-align:center; min-width:0}
#meta .t{font-size:14px; font-weight:600; max-width:46vw; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; margin:0 auto}
#meta .a{font-size:11px; color:var(--muted); margin-top:2px}
#main{flex:1; display:flex; min-height:0}
#side{
  width:290px; flex:0 0 290px; background:var(--paper); border-right:1px solid var(--line);
  overflow-y:auto; padding:14px 8px 40px; transition:margin-left .2s;
}
#side.hide{margin-left:-290px}
#side h3{font-size:12px; color:var(--muted); letter-spacing:2px; margin:8px 12px 12px; font-weight:600}
.toc-item{
  display:block; width:100%; text-align:left; border:0; background:none; cursor:pointer;
  font-family:inherit; font-size:13px; line-height:1.5; color:var(--ink);
  padding:6px 12px; border-radius:6px;
}
.toc-item:hover{background:#f0e9db}
.toc-group{cursor:default; font-weight:600; opacity:.8}
.toc-group:hover{background:none}
.toc-item.active{background:var(--accent); color:#fff}
.toc-item.lv1{padding-left:26px; color:#555; font-size:12px}
.toc-item.lv2{padding-left:40px; color:#777; font-size:12px}
#read{flex:1; overflow-y:auto; position:relative}
#page{
  max-width:760px; margin:0 auto; padding:48px 56px 120px;
  font-size:18px; line-height:2.0; letter-spacing:.02em;
}
#page h1,#page h2,#page h3,#page h4{line-height:1.5; margin:1.6em 0 .8em; font-weight:600}
#page h1{font-size:26px; text-align:center; letter-spacing:.08em; margin-top:0}
#page h2{font-size:23px}
#page h3{font-size:20px}
#page p{margin:0 0 1.05em; text-indent:2em; text-align:justify}
#page li p{text-indent:0}
#page ul,#page ol{margin:0 0 1.05em 1.4em; padding:0}
#page table{border-collapse:collapse; margin:0 0 1.2em; width:100%}
#page td,#page th{border:1px solid var(--line); padding:6px 10px; text-align:left}
#page blockquote{margin:0 0 1.05em; padding-left:1em; border-left:3px solid var(--line); color:#555}
#page pre{white-space:pre-wrap; background:#f7f2e7; padding:12px; overflow-x:auto}
#page img{max-width:100%; height:auto; display:block; margin:0 auto}
#page .missing-image{color:var(--muted); font-size:13px}
#nav{
  flex:0 0 auto; display:flex; align-items:center; justify-content:center; gap:18px;
  padding:10px; background:var(--paper); border-top:1px solid var(--line);
}
#nav .pos{font-size:12px; color:var(--muted); min-width:120px; text-align:center}
body.night{--bg:#1b1a18; --paper:#24221f; --ink:#d8d2c6; --muted:#8f887c; --line:#3a3731; --accent:#c99a5b}
body.night #bar .btn{background:#2c2925}
body.night .toc-item:hover{background:#33302a}
body.night #page pre{background:#2c2925}
@keyframes flash{from{background:#ffe9a8}to{background:transparent}}
.target{animation:flash 1.2s ease-out}
@media(max-width:820px){
  #side{position:absolute; z-index:4; height:100%}
  #page{padding:28px 22px 90px; font-size:17px}
  #meta .t{max-width:40vw}
}
/* 书籍自带样式表：在原样式之后注入，允许覆盖默认排版。 */
__BOOK_CSS__
</style>
</head>
<body>
<div id="bar">
  <button class="btn" id="tocBtn">目录</button>
  <div id="meta"><div class="t">__TITLE__</div><div class="a">__AUTHOR__</div></div>
  <div class="spacer"></div>
  <button class="btn" id="smaller">A−</button>
  <button class="btn" id="bigger">A＋</button>
  <button class="btn" id="night">夜间</button>
</div>
<div id="main">
  <aside id="side"><h3>目 录</h3><div id="tocList"></div></aside>
  <div id="read"><article id="page"></article></div>
</div>
<div id="nav">
  <button class="btn" id="prev">← 上一章</button>
  <span class="pos" id="pos"></span>
  <button class="btn" id="next">下一章 →</button>
</div>
<script>
var chapters = __CHAPTERS__;
var toc = __TOC__;
var idx = 0;
var read = document.getElementById('read');
var page = document.getElementById('page');
function esc(s){var d=document.createElement('div');d.textContent=s;return d.innerHTML;}
// H12：锚点查询只在当前书正文 #page 内进行，避免阅读器外壳同 id 抢先命中。
function findAnchor(frag){
  if(!frag) return null;
  var names=[frag];
  try { var d=decodeURIComponent(frag); if(d!==frag) names.push(d); } catch(e){}
  var all=page.querySelectorAll('[id]');
  for(var n=0;n<names.length;n++){
    for(var k=0;k<all.length;k++){ if(all[k].id===names[n]) return all[k]; }
  }
  return null;
}
function show(i, frag){
  if(!(i>=0 && i<chapters.length)) return;
  idx = i;
  var c = chapters[idx];
  // 章节自身的 xml:lang / dir 要落到阅读容器上，阿文等 RTL 文档不再被当 LTR（H2）。
  page.lang = c.lang || '';
  page.dir = c.dir || '';
  var html = '';
  if(!c.titleHtml && c.title && !/^<h[1-3][\s>]/i.test((c.html||'').trim())) html += '<h2>' + esc(c.title) + '</h2>';
  html += c.html;
  page.innerHTML = html;
  var target = findAnchor(frag);
  if(target){ target.scrollIntoView({block:'start'}); target.classList.add('target'); }
  else { read.scrollTop = 0; }
  document.getElementById('pos').textContent = (idx+1) + ' / ' + chapters.length + ' 章';
  document.getElementById('prev').disabled = idx<=0;
  document.getElementById('next').disabled = idx>=chapters.length-1;
  var nodes = document.querySelectorAll('.toc-item');
  for (var j=0;j<nodes.length;j++){
    nodes[j].classList.toggle('active', Number(nodes[j].dataset.idx)===idx);
  }
}
function goto(i, frag){ show(i, frag); }
function buildToc(){
  var box = document.getElementById('tocList');
  if(!toc.length){
    for(var k=0;k<chapters.length;k++){
      toc.push({level:0, title:chapters[k].title || ('第 '+(k+1)+' 章'), idx:k, frag:''});
    }
  }
  for (var i=0;i<toc.length;i++){
    var t = toc[i];
    if (t.idx===null || t.idx===undefined){
      // 无链接的分组标题也要留在侧栏，只是不可点击（H3）。
      if (!t.title) continue;
      var g = document.createElement('div');
      g.className = 'toc-item toc-group' + (t.level>0?(' lv'+Math.min(t.level,2)):'');
      g.textContent = t.title;
      box.appendChild(g);
      continue;
    }
    var b = document.createElement('button');
    b.className = 'toc-item' + (t.level>0?(' lv'+Math.min(t.level,2)):'');
    b.textContent = t.title || ('第 '+(t.idx+1)+' 章');
    b.dataset.idx = t.idx;
    b.onclick = (function(k,f){ return function(){ goto(k,f); }; })(t.idx, t.frag||'');
    box.appendChild(b);
  }
}
page.addEventListener('click', function(ev){
  var a = ev.target.closest ? ev.target.closest('a[data-ch]') : null;
  if(!a) return;
  ev.preventDefault();
  goto(Number(a.dataset.ch), a.dataset.frag || '');
});
document.getElementById('prev').onclick = function(){ goto(idx-1, ''); };
document.getElementById('next').onclick = function(){ goto(idx+1, ''); };
document.getElementById('tocBtn').onclick = function(){ document.getElementById('side').classList.toggle('hide'); };
document.getElementById('smaller').onclick = function(){
  var s = parseFloat(getComputedStyle(page).fontSize); if(s>14) page.style.fontSize=(s-2)+'px';
};
document.getElementById('bigger').onclick = function(){
  var s = parseFloat(getComputedStyle(page).fontSize); if(s<28) page.style.fontSize=(s+2)+'px';
};
document.getElementById('night').onclick = function(){ document.body.classList.toggle('night'); };
document.addEventListener('keydown', function(e){
  if(e.key==='ArrowLeft') goto(idx-1, '');
  if(e.key==='ArrowRight') goto(idx+1, '');
});
buildToc();
show(0, '');
</script>
</body>
</html>
'''


# --------------------------------------------------------------------------
# 入口
# --------------------------------------------------------------------------

def jdump(obj) -> str:
    """JS 上下文安全编码：`</` 打断 `<script>` 必须转义为 `<\\/`。"""
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/")


def fill_template(template: str, values: dict[str, str]) -> str:
    """单次扫描原模板做替换（H16）：替换值里的 `__CHAPTERS__` 等不会被二次
    解析，标题里含这些字面串时不再被后面的章节 JSON 吞掉。按上下文分别编码
    已经由调用方完成（HTML 用 htmlescape，JS 用 jdump）。
    """
    pattern = re.compile("|".join(re.escape(k) for k in sorted(values, key=len, reverse=True)))
    return pattern.sub(lambda m: values[m.group(0)], template)


def parse_epub(epub_path: Path) -> dict:
    with zipfile.ZipFile(epub_path) as raw_zip:
        z = ZipBook(raw_zip)
        names = set(z.namelist())
        opf_path = find_rootfile(z)
        opf = parse_opf(z, opf_path)
        chapters, ch_paths, warnings = build_chapters(z, opf, names)
        if not chapters:
            raise ValueError("没有可阅读的章节（spine 为空或全部资源不可读）")
        toc_items, source = choose_toc(z, opf, names)
        index_of = {ch: i for i, ch in enumerate(ch_paths)}
        toc = []
        for it in toc_items:
            idx = index_of.get(it["path"])
            toc.append({"level": it["level"], "title": it["title"],
                        "idx": idx, "frag": it["frag"], "path": it["path"]})
        # 章节标题：正文 h1–h3 → 目录首个指向该项的标题 → 文件名
        by_idx = {}
        for t in toc:
            if t.get("idx") is not None and t["title"]:
                by_idx.setdefault(t["idx"], t["title"])
        for i, c in enumerate(chapters):
            if not c["title"] and i in by_idx:
                c["title"] = by_idx[i]
        return {
            "title": opf["title"] or "（无标题）",
            "author": opf["author"],
            "refines": opf.get("refines", []),
            "book_id": opf["book_id"],
            "chapters": chapters,
            "book_css": sanitize_css(collect_book_css(z, opf, names)),
            "toc": toc,
            "toc_source": source or "none",
            "warnings": warnings,
            "total_chars": sum(len(re.sub(r"<[^>]+>", "", c["html"])) for c in chapters),
        }


def kernel_report(epub_path: Path) -> dict:
    """调用 MoonBit 内核 CLI 获取完整 JSON 报告（P0：内核是唯一事实源）。"""
    repo = Path(__file__).resolve().parent.parent
    cmd = [
        os.environ.get("MOON", "moon"),
        "run",
        "--target",
        "native",
        "apps/kernel-json",
        str(epub_path),
    ]
    proc = subprocess.run(
        cmd,
        cwd=str(repo),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if proc.returncode != 0:
        raise ValueError(
            "内核 CLI 失败（退出码 %d）：%s"
            % (proc.returncode, (proc.stderr or proc.stdout)[-500:])
        )
    text = proc.stdout
    start = text.find("{")
    if start < 0:
        raise ValueError("内核 CLI 没有输出 JSON")
    return json.loads(text[start:])


class _NoZip:
    """无归档时的空资源视图：只跑 Exporter 的清洗路径（图片降级占位）。"""

    def namelist(self):
        return []

    def getinfo(self, name):
        raise KeyError(name)

    def read(self, name):
        raise KeyError(name)


def sanitize_kernel_html(
    html_text: str,
    z=None,
    base: str = "",
    base_doc: str = "",
    chapter_paths=(),
) -> str:
    """对内核返回的 HTML 片段复用导出器同一套白名单清洗器（SEC/EXP-01）。

    内核门面已经输出「已清洗的静态 HTML」；这里再做一次导出器侧清洗，
    保证 javascript:、on*、主动 SVG、未内嵌图片与链接改写都由同一实现兜底。
    """
    builder = TreeBuilder()
    builder.feed(html_text or "")
    builder.close()
    exporter = Exporter(
        z if z is not None else _NoZip(),
        base,
        list(chapter_paths),
    )
    exporter.base = base
    exporter.base_doc = base_doc
    out: list[str] = []
    exporter.walk(builder.root, out)
    return "".join(out)


def parse_epub_kernel(epub_path: Path) -> dict:
    """用内核 JSON 报告构造与 parse_epub 相同的导出结构。"""
    report = kernel_report(epub_path)
    md = report.get("metadata", {})
    ok_chapters = [
        ch for ch in report.get("chapters", []) if "error" not in ch
    ]
    chapter_paths = [ch.get("chapter_path", "") for ch in ok_chapters]
    chapters = []
    with zipfile.ZipFile(epub_path) as raw_zip:
        z = ZipBook(raw_zip)
        for ch in ok_chapters:
            path = ch.get("chapter_path", "")
            chapters.append({
                "title": ch.get("title", ""),
                "html": sanitize_kernel_html(
                    ch.get("html", ""),
                    z=z,
                    base=posixpath.dirname(path),
                    base_doc=path,
                    chapter_paths=chapter_paths,
                ),
                "lang": ch.get("lang", ""),
                "dir": ch.get("dir", ""),
            })
    if not chapters:
        raise ValueError("内核没有返回任何可阅读章节")
    path_to_idx = {}
    for ch in report.get("chapters", []):
        if "error" not in ch:
            path_to_idx.setdefault(ch.get("chapter_path", ""), ch.get("chapter_index", 0))
    toc = []
    for it in report.get("toc", {}).get("entries", []):
        toc.append({
            "level": it.get("level", 0),
            "title": it.get("label", ""),
            "idx": path_to_idx.get(it.get("path", "")),
            "frag": it.get("fragment", ""),
        })
    css_parts = [c.get("text", "") for c in report.get("css", [])]
    css_parts.extend(ch.get("chapter_css", "") for ch in ok_chapters)
    css_text = "\n".join(css_parts)
    warnings = []
    for w in report.get("warnings", {}).get("epub", []):
        warnings.append(w)
    for w in report.get("warnings", {}).get("toc", []):
        warnings.append(w)
    return {
        "title": md.get("title", "") or "（无标题）",
        "author": ", ".join(md.get("authors", [])),
        "refines": [],
        "book_id": md.get("book_key", ""),
        "chapters": chapters,
        "book_css": sanitize_css(css_text),
        "toc": toc,
        "toc_source": report.get("toc", {}).get("source", "none"),
        "warnings": warnings,
        "total_chars": sum(
            len(re.sub(r"<[^>]+>", "", c["html"])) for c in chapters
        ),
    }


def _chapter_paths(opf: dict) -> list[str]:
    out = []
    for entry in opf["spine"]:
        it = entry["item"]
        if it is None:
            continue
        cur = it
        chain = 0
        while cur is not None and cur["media_type"] not in (XHTML_TYPES | {SVG_TYPE}):
            cur = opf["manifest"].get(cur.get("fallback") or "")
            chain += 1
            if chain > 8:
                cur = None
        if cur is not None:
            out.append(cur["path"])
    return out


class SameFileError(ValueError):
    """输出与输入指向同一文件；写盘前必须拒绝，保留原书字节。"""


def render(epub_path: Path, out_path: Path, use_kernel: bool = False) -> dict:
    # 同文件检查必须落在真正写盘的函数里：CLI 自己查过，但宿主直接
    # 调用 render(path, path) 仍会覆盖原 EPUB（H1）。
    if same_file(epub_path, out_path):
        raise SameFileError(
            "输出路径与输入 EPUB 是同一个文件，拒绝覆盖原书：%s" % out_path
        )
    info = parse_epub_kernel(epub_path) if use_kernel else parse_epub(epub_path)
    lang = next((c["lang"] for c in info["chapters"] if c["lang"]), "zh-CN")
    doc = fill_template(HTML_TEMPLATE, {
        "__LANG__": htmlescape(lang),
        "__TITLE__": htmlescape(info["title"]),
        "__AUTHOR__": htmlescape(info["author"]),
        "__BOOK_CSS__": info.get("book_css", ""),
        "__CHAPTERS__": jdump(info["chapters"]),
        "__TOC__": jdump(info["toc"]),
    })
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".moonread-", suffix=".html", dir=str(out_path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(doc)
        os.replace(tmp, out_path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return {
        "out": str(out_path),
        "bytes": out_path.stat().st_size,
        "chapters": len(info["chapters"]),
        "toc_items": len(info["toc"]),
        "body_chars": info["total_chars"],
        "title": info["title"],
        "author": info["author"],
        "toc_source": info["toc_source"],
        "warnings": info["warnings"],
    }


def same_file(a: Path, b: Path) -> bool:
    try:
        if a.exists() and b.exists():
            return os.path.samefile(a, b)
    except OSError:
        pass
    try:
        return a.resolve() == b.resolve()
    except OSError:
        return False


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="把本地 EPUB 渲染成单文件、可翻章的 HTML 阅读器（纯 Python 标准库）。"
    )
    parser.add_argument("epub", type=Path, help="输入 .epub 文件路径")
    parser.add_argument("-o", "--output", type=Path, help="输出 .html 路径；默认与 EPUB 同名同目录")
    parser.add_argument(
        "--kernel",
        action="store_true",
        help="通过 MoonBit 内核 JSON 门面解析（需要 moon 工具链；默认使用纯 Python 独立模式）",
    )
    args = parser.parse_args(argv)

    if not args.epub.is_file():
        print("错误：找不到 EPUB 文件：%s" % args.epub, file=sys.stderr)
        return 2
    out = args.output or args.epub.with_suffix(".html")
    if same_file(args.epub, out):
        print("错误：输出路径与输入 EPUB 是同一个文件，拒绝覆盖原书：%s" % out,
              file=sys.stderr)
        return 4

    try:
        info = render(args.epub, out, use_kernel=args.kernel)
    except SameFileError as exc:
        print("错误：%s" % exc, file=sys.stderr)
        return 4
    except (zipfile.BadZipFile, ValueError, ET.ParseError, KeyError) as exc:
        print("错误：解析 EPUB 失败：%s" % exc, file=sys.stderr)
        return 3

    for w in info["warnings"]:
        print("告警：%s" % w, file=sys.stderr)
    print("输出：%s" % info["out"])
    print("大小：%.2f MB" % (info["bytes"] / 1024 / 1024))
    print("书名：%s" % info["title"])
    print("作者：%s" % info["author"])
    print("章节：%d，目录项：%d（来源 %s），正文约 %d 字" % (
        info["chapters"], info["toc_items"], info["toc_source"], info["body_chars"]
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
