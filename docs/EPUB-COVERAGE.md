# EPUB 支持范围

本文按代码位置说明 EPUB / CBZ 的支持矩阵。目标是「内核可解析、可降级」，不是完整
阅读器界面。

## 1. 支持矩阵

| 能力 | 状态 | 代码位置 |
|---|---|---|
| `mimetype` 首位、ZIP 条目读取 | ✅ | `src/zipio`、`src/container` |
| `META-INF/container.xml` | ✅ | `src/epub/parse.mbt` |
| OPF 2.0 / 3.0 `manifest` / `spine` / `metadata` | ✅ | `src/epub/parse.mbt` |
| 多个 `dc:title` + `xml:lang`（合法多语言/分部标题） | ✅ 全保留 | `src/epub/parse.mbt`、`Metadata.titles` |
| `<meta refines>` 角色/别名/file-as/identifier-type | ✅ 全保留 | `Metadata.refines`、`refine`/`refine_all` |
| `nav` 目录 | ✅ | `src/epub/parse.mbt` |
| nav `span` 分组标题 / `hidden` 分支 | ✅ 语义保留 | `NavPoint.is_group` / `hidden` |
| NCX 目录（EPUB2） | ✅ | `src/epub/parse.mbt` |
| 章节 XHTML 读取 | ✅ | `src/epub/open.mbt` |
| 资源相对路径 / URL 编码 / base64 | ✅ | `src/resource` |
| DRM / 加密声明检测 | ✅ 仅检测并提示 | `src/epub/parse.mbt` |
| 字体混淆（IDPF / Adobe）与内容加密分列 | ✅ `EncryptionInfo.entries`、`obfuscated_fonts()`、`encrypted_paths()`；字体混淆不算「整本加密」 | `src/epub/model.mbt`、`src/epub/parse.mbt` |
| 缺 nav / 缺 spine / 重复 id / 非法 XML 降级 | ✅ 告警不 panic | `src/epub/parse.mbt` |
| CBZ 页面顺序 / RTL / 跨页 | ✅ 接口与数据 | `src/comic` |
| 真实 ZIP 解压（STORED / DEFLATE，含 mimetype 首位） | ✅ 已接入 | `src/zipio/fzip_adapter.mbt`（`hustcer/fzip`）；真实书经 `apps/epub-cli` 验证 |
| OPF `collection` / 多文档 | ❌ 未实现 | — |
| DRM 解密 | ❌ 非目标 | — |
| RAR / 7z 解码 | ❌ 非目标 | — |

## 2. 容错策略

畸形输入不 panic，而是返回 `Ok(book) + warnings`：

- 缺 `container.xml`：清晰报错；
- 缺 nav：回退到 NCX，再回退到 spine 顺序；
- 重复 manifest id：跳过重复项并记录告警；
- `<meta>...</meta>` 按普通 XML 元素处理，不当 HTML void tag；
- 加密声明：只提示，不尝试解密；**字体混淆与内容加密分开报告**——只混淆字体的开放 EPUB
  正文照常可读，`encryption.encrypted` 为 `false`，受影响字体见 `obfuscated_fonts()`。

## 3. 测试语料

`tools/gen_fixtures.py` 生成 27 本最小 EPUB，覆盖：

- EPUB2 + NCX / EPUB3 + nav / 双目录 / 无目录；
- 零章节 / 三十章节；
- mimetype 位置异常 / 坏 idref / 重复 id；
- 加密声明 / 封面 / 无 CSS / 实体标题 / DOCTYPE 内部实体标题与命名空间；
- 缺 creator / language / container / OPF 畸形；
- **rich-metadata**：多 `dc:title` + `xml:lang`、`meta refines` 角色/别名/file-as、nav `span` 分组与 `hidden` 分支；
- **semantic-fallback / semantic-svg**：外国内容文档 fallback 链与 SVG 核心内容文档都计入阅读顺序，替换有告警；
- **semantic-nav-multivalue**：`epub:type="toc landmarks"` 按 token 命中正确的 toc nav；
- **semantic-nav-prefix**：`xmlns:o=OPS` + `o:type="toc landmarks"`，命名空间前缀不是语义的一部分；
- **semantic-scheme-substring**：scheme 含 `marc:relators` 子串但不是该词汇表，角色回退 `aut`；
- **semantic-cover-legacy / semantic-package-lang / semantic-multivalue-dc**：EPUB2 封面 `content`、`package@xml:lang` 默认语言、可重复 Dublin Core 的逐项对账。
每条语义夹具只针对一个规范条款，避免另一条路径恰好通过掩盖缺陷。

规范条款与合法输入/预期结果的逐条对照见 [EPUB-CONFORMANCE.md](EPUB-CONFORMANCE.md)。

清单在 `tests/fixtures/manifest.json`。用下面命令检查：

```bash
python3 tools/gen_fixtures.py
python3 tools/corpus_check.py --require-manifest --require-probe
```

另有 2 本第三方公开 EPUB（公版排版测试书及其 Kobo 变体），见
`tests/corpus/manifest.json`。清单钉死来源与 SHA-256，避免上游静默变更。

`--require-probe` 会调用 `tools/probe`，把磁盘上的 EPUB 经 fzip + 内核完整解析，
再与 manifest 的标题 / 章节数 / 目录项数 / 资源数 / 封面 / 标题语言 / 多值 publisher / 首作者角色逐项对账。CI 强制开启，
不再只看 manifest 自检。fixture 的期望值曾把章节数误写成常量 1，正是这一步查出的。
