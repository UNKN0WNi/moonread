///|
/// 真实 EPUB 读取器：moon run --target native apps/epub-cli <path.epub>
/// JS 目标同样可用：node _build/js/debug/build/apps/epub-cli/epub-cli.js <path.epub>
///
/// 链路：@fs 读原始字节 -> @zipio(fzip) 解压 -> @core.open_book -> 结构报告。
/// 这是「fzip 已真正接入」的可执行证据：输入是磁盘上的真实 .epub，
/// 不再是内存 fixture。

///|
fn fail(msg : String) -> Unit {
  eprintln("moonread: " + msg)
  @env.exit(2)
}

///|
/// 取用户给的书路径。**按后端统一参数位置**（C01）：native 的 `@env.args()`
/// 是 `[程序, 书]`；JS 目标底层是 Node 的 `process.argv`，为
/// `[node, 脚本, 书]`——固定取 args[1] 在 JS 下会读到 CLI 自己的 .js 文件，
/// 于是「普通合法 EPUB」也报 ZIP 缺 EOCD。两种后端里书都在**最后一个**参数，
/// 取末位即可统一；native 仍保持原有行为。
fn book_path(args : Array[String]) -> String? {
  if args.length() < 2 {
    return None
  }
  Some(args[args.length() - 1])
}

///|
fn main {
  let args = @env.args()
  let path = match book_path(args) {
    Some(p) => p
    None => {
      fail("用法：moon run --target native apps/epub-cli <path.epub>")
      panic()
    }
  }
  let raw = @fs.read_file_to_bytes(path) catch {
    _ => {
      fail("无法读取文件：" + path)
      panic()
    }
  }

  let cfg = @config.default_config()
  let rules = match @rules.load_rules("{\"version\":1,\"rules\":[]}") {
    Ok(r) => r
    Err(_) => {
      fail("内置规则集加载失败")
      panic()
    }
  }

  let opened = @zipio.open_archive_from_bytes(
    path,
    raw,
    @zipio.DEFAULT_BUDGET_BYTES,
  )
  let report = match opened {
    Err(e) => {
      fail("ZIP 解压失败：" + e)
      panic()
    }
    Ok(r) => r
  }
  println("== ZIP ==")
  println("条目：" + @container.entry_count(report.archive).to_string())
  println(
    "mimetype 首位：" +
    bool_text(@container.mimetype_is_first(report.archive)),
  )
  println("解压总量：" + report.total_bytes.to_string() + " 字节")
  for w in report.warnings {
    println("告警：" + w)
  }

  let book = match @core.open_book(report.archive, cfg, rules, @render.Null) {
    Ok(b) => b
    Err(e) => {
      fail("内核打开失败：" + e)
      panic()
    }
  }
  println("")
  println("== EPUB ==")
  println(@epub.describe(book.epub))
  for w in book.epub.warnings {
    println("告警：" + w)
  }

  println("")
  println(
    "== 目录（来源 " +
    book.toc.source +
    "，共 " +
    @toc.total_items(book.toc).to_string() +
    " 项）==",
  )
  println(@toc.render_text(book.toc))

  let chapters = @core.chapters(book)
  println("")
  println(
    "== 逐章分页（共 " + chapters.length().to_string() + " 章）==",
  )
  let mut i = 0
  let mut failed = 0
  let mut empty_pages = 0
  let mut total_pages = 0
  // 书级告警同样是告警，摘要不能只数逐章的（H6）。
  let mut warn_total = report.warnings.length() + book.epub.warnings.length()
  while i < chapters.length() {
    match @core.render_chapter(book, i) {
      Ok(cp) => {
        let pages = @paginate.page_count(cp.paginated)
        total_pages = total_pages + pages
        println(
          (i + 1).to_string() +
          ". " +
          cp.title +
          "：块 " +
          cp.blocks.length().to_string() +
          " -> 页 " +
          pages.to_string(),
        )
        // 章节告警必须可见：此前成功章节的 warnings 被静默丢弃。
        for w in cp.warnings {
          println("   告警：" + w)
          warn_total = warn_total + 1
        }
        // 有阅读顺序却排不出页，属于「打开了但读不到」，同样不能算通过。
        if pages == 0 {
          empty_pages = empty_pages + 1
          println("   问题：该章没有可显示页面")
        }
      }
      Err(e) => {
        failed = failed + 1
        println((i + 1).to_string() + ". 失败：" + e)
      }
    }
    i = i + 1
  }
  println("")
  // 聚合逐章结果：任一章读取/解析/分页失败都返回非零，避免「打印失败却退出 0」。
  if failed > 0 {
    eprintln(
      "失败：" +
      failed.to_string() +
      " 章无法读取或解析（共 " +
      chapters.length().to_string() +
      " 章）",
    )
    @env.exit(1)
  }
  // 合法留白的一章可以是 0 页；只有「整本书一页都排不出来」才是失败。
  // 反过来，完全没有可读 spine 也必须非零退出，不能打印成功（H6）。
  if chapters.length() == 0 {
    eprintln("失败：本书没有可读取的章节")
    @env.exit(1)
  }
  if total_pages == 0 {
    eprintln(
      "失败：全部 " +
      chapters.length().to_string() +
      " 章都没有可显示页面",
    )
    @env.exit(1)
  }
  if empty_pages > 0 {
    println(
      "提示：" +
      empty_pages.to_string() +
      " 章没有可见页面（合法留白）",
    )
  }
  println(
    "验证通过：" +
    path +
    "（" +
    chapters.length().to_string() +
    " 章全部读取并分页，" +
    warn_total.to_string() +
    " 条告警）",
  )
}

///|
fn bool_text(b : Bool) -> String {
  if b {
    "true"
  } else {
    "false"
  }
}
