///|
/// 内核 JSON 报告 CLI。
///
/// 用法：moon run --target native apps/kernel-json <book.epub> [--crater]
/// 输出：core.book_report_to_json（元数据、目录树、章节文本、分页、锚点落页）。
fn main {
  let args = @env.args()
  if args.length() < 2 {
    eprintln(
      "用法：moon run --target native apps/kernel-json <book.epub> [--crater]",
    )
    @env.exit(2)
    return
  }
  let mut path = ""
  let mut backend = "null"
  for a in args[1:] {
    if a == "--crater" {
      backend = "crater"
    } else {
      path = a
    }
  }
  let raw = @fs.read_file_to_bytes(path) catch {
    _ => {
      eprintln("moonread-kernel-json: 无法读取文件：" + path)
      @env.exit(2)
      return
    }
  }
  match @core.open_book_from_json(path, raw, "", "", backend) {
    Err(e) => {
      eprintln("moonread-kernel-json: " + e)
      @env.exit(1)
    }
    Ok(book) => println(@core.book_report_to_json(book))
  }
}
