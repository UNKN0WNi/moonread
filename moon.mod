name = "moonread/moonread"

version = "0.1.0"

description = "MoonRead —— EPUB / 漫画阅读内核（MoonBit）。解析 EPUB/CBZ，复用生态渲染能力，补齐分页。"

license = "Apache-2.0"

keywords = [
  "epub",
  "cbz",
  "reader",
  "pagination",
  "ebook",
  "manga",
  "moonbit",
]

repository = "https://github.com/UNKN0WNi/moonread"

options(
  "moonbit-dependencies": { },
)

import {
  "hustcer/fzip@0.8.8",
  "moonbitlang/x@0.5.7",
  "mizchi/crater-dom@0.19.3",
  "mizchi/crater-renderer@0.19.3",
  "mizchi/crater-core@0.19.3",
  "moonbit-community/unicode@0.9.0",
  "moonbit-community/unicode-data@0.9.0",
}
