# MoonRead EPUB 复核样本 v1

这些 EPUB 均为本轮使用的最小样本，EPUBCheck 5.3.0 逐本检查，fatal 和 error 均为 0。control.epub 为普通对照。检查器警告数量与 MoonRead native CLI 退出码见 results.csv。退出码 0 的样本也可能包含章节读取失败、空页或空目录。

books/ 是原始 EPUB。observed/ 是审查提交 fe511a7355c24795c8182b8ac5f1c6ea9ffdcee2 的 native CLI 输出及 Python 导出器所提取的数据。有些问题只在公开 API 可见，查看主报告定位对应字段。两份原始输入都只用于比较时，以 flag_on/flag_off 为配对。改变文件名不会改变 EPUB 内部路径。

## Windows PowerShell

在仓库根目录、安装 MoonBit 和 Java 后，按解压位置调整路径。

```powershell
java -jar C:\tools\epubcheck\epubcheck.jar .\books\escaped-attr.epub
moon run --target native apps/epub-cli .\books\escaped-attr.epub
py tools/render_html.py .\books\mixed.epub -o .\mixed-preview.html
```

mixed 导出页应可看见原章节的列表和表格。escaped-attr 章节应能打开。vector 应能取得至少一页。目录附录、图片替代文字、语言和作者角色等 API 验收详见报告。
