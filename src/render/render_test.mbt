///|
/// 度量后端的确定性近似测试。重点钉死 P0-2：汉字此前按 1 个 ASCII 宽度计数，
/// 导致中文行数与页数低估约 2 倍。

///|
fn repeat(text : String, n : Int32) -> String {
  let mut out = ""
  let mut i = 0
  while i < n {
    out = out + text
    i = i + 1
  }
  out
}

///|
test "汉字显示宽度是 ASCII 的两倍" {
  assert_true(@render.display_width('A') == 1, msg="ASCII 记 1")
  assert_true(@render.display_width('中') == 2, msg="汉字记 2")
  assert_true(@render.display_width('あ') == 2, msg="假名记 2")
  assert_true(@render.display_width('한') == 2, msg="韩文记 2")
  assert_true(@render.display_width('．') == 2, msg="全角标点记 2")
}

///|
/// 每行 40 个 ASCII 宽度单位：40 个 ASCII = 1 行，40 个汉字 = 2 行。
test "同等字符数下中文行数是 ASCII 的两倍" {
  let cpl = 40
  let ascii = @render.lines_of(repeat("a", 40), cpl)
  let cjk = @render.lines_of(repeat("中", 40), cpl)
  assert_true(ascii == 1, msg="40 ASCII => 1 行，实际 " + ascii.to_string())
  assert_true(cjk == 2, msg="40 汉字 => 2 行，实际 " + cjk.to_string())
}

///|
/// 3000 字中文在每行 40 单位时约 150 行；旧实现（每字 1 单位）只给 75 行。
test "整章中文的行数不再低估一半" {
  let cpl = 40
  let lines = @render.lines_of(repeat("字", 3000), cpl)
  assert_true(
    lines == 150,
    msg="3000 汉字 => 150 行，实际 " + lines.to_string(),
  )
}

///|
/// HTML5 混合内容：块容器里块子节点前后的裸文本必须各自成为度量块。
test "块容器内的裸文本不再丢失" {
  let doc = @xml.parse_document(
    "<html><body><div>段前文字<p>块内段落</p>段后文字</div></body></html>",
  )
  match doc {
    Err(_) => panic()
    Ok(root) =>
      match
        @render.measure(@render.Null, @render.RenderRequest::{
          doc: root,
          viewport_width: 400.0,
          line_height: 20.0,
          font_size_px: 16.0,
          avg_char_width_ratio: 0.5,
        }) {
        Err(_) => panic()
        Ok(blocks) => {
          assert_true(blocks.length() == 3, msg="应有 3 个度量块")
          let mut text_blocks = 0
          for b in blocks {
            if @util.contains(b.path, "#text") {
              text_blocks = text_blocks + 1
            }
          }
          assert_true(text_blocks == 2, msg="段前/段后各一个文本块")
        }
      }
  }
}

///|
test "混合文本按累计宽度折行，空串仍占一行" {
  assert_true(@render.lines_of("", 40) == 1, msg="空串 1 行")
  assert_true(@render.lines_of("a中b", 40) == 1, msg="短混合 1 行")
  // 每行 3 单位：a(1) 中(2) b(1) => a+中 占满 3，b 换到第二行
  assert_true(
    @render.lines_of("a中b", 3) == 2,
    msg="a+中 一行，b 第二行",
  )
  assert_true(
    @render.lines_of("abc", 0) == 1,
    msg="非法每行宽度退化为 1 行",
  )
}

///|
fn measure_doc(xml : String) -> Array[@render.MeasuredBlock] {
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      match
        @render.measure(@render.Null, @render.RenderRequest::{
          doc: root,
          viewport_width: 400.0,
          line_height: 20.0,
          font_size_px: 16.0,
          avg_char_width_ratio: 0.5,
        }) {
        Err(_) => panic()
        Ok(blocks) => blocks
      }
  }
}

///|
/// `<br>` 贡献真实换行，`<pre>` 保留连续空白。
test "br 与 pre 的文本语义不再丢失" {
  let br_doc = @xml.parse_document(
    "<html><body><p>第一行<br/>第二行</p></body></html>",
  )
  match br_doc {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_descendant(root, "p") {
        None => panic()
        Some(p) => {
          let text = @render.collapsed_text(p)
          assert_true(
            @util.contains(text, "\n"),
            msg="br 应产生换行：" + text,
          )
          assert_true(@render.lines_of(text, 40) == 2, msg="两行")
        }
      }
  }
  let pre_doc = @xml.parse_document(
    "<html><body><pre>行一  行二</pre></body></html>",
  )
  match pre_doc {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_descendant(root, "pre") {
        None => panic()
        Some(pre) => {
          let text = @render.preserved_text(pre)
          assert_true(
            @util.contains(text, "行一  行二"),
            msg="pre 空白保留：" + text,
          )
        }
      }
  }
}

///|
/// 列表真正产出 BKList，带有序标记、层级与序号。
test "有序列表产出带序号的 BKList 块" {
  let blocks = measure_doc(
    "<html><body><ol><li>第一章</li><li>第二章</li></ol></body></html>",
  )
  assert_true(blocks.length() == 2, msg="两项")
  let mut i = 0
  while i < 2 {
    assert_true(blocks[i].block.kind == @paginate.BKList, msg="列表块类型")
    assert_true(blocks[i].block.list_ordered, msg="有序列表")
    assert_true(blocks[i].block.list_index == i + 1, msg="序号")
    assert_true(blocks[i].block.list_depth == 0, msg="层级")
    i = i + 1
  }
}

///|
/// 表格单元格文字在块模型里有载体（BKTable.text）。
test "表格单元格文字进入块模型" {
  let blocks = measure_doc(
    "<html><body><table><tr><td>单元格甲</td><td>单元格乙</td></tr></table></body></html>",
  )
  assert_true(blocks.length() == 1, msg="一个表格块")
  assert_true(blocks[0].block.kind == @paginate.BKTable, msg="表格块类型")
  assert_true(
    @util.contains(blocks[0].block.text, "单元格甲") &&
    @util.contains(blocks[0].block.text, "单元格乙"),
    msg="单元格文字：" + blocks[0].block.text,
  )
}

///|
/// 内容层不变式能识别 DOM 文本是否全部进入度量块。
test "可见字符不丢失不变式" {
  let root = @xml.parse_document(
    "<html><body><div>段前文字<p>块内段落</p>段后文字</div></body></html>",
  )
  match root {
    Err(_) => panic()
    Ok(doc) => {
      let blocks = measure_doc(
        "<html><body><div>段前文字<p>块内段落</p>段后文字</div></body></html>",
      )
      assert_true(
        @render.invariant_visible_text_preserved(doc, blocks),
        msg="修复后所有可见字符都在块里",
      )
    }
  }
}

///|
/// T3：把等高块 A、B 的输出换成 A、A，旧校验（字符计数下界）仍通过。
/// 有序连续比对必须发现它，也要发现错序。
test "T3 等高块被替换或错序时可见文字不变式失败" {
  let src = "<html><body><p>Alpha</p><p>Bravo</p></body></html>"
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let good = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, good),
    msg="正常度量应通过",
  )
  assert_true(
    good.length() == 2,
    msg="两个块，实际 " + good.length().to_string(),
  )
  // 伪造 1：第二块换成第一块的文字（等高、字符计数完全相同）。
  let dup = [
    good[0],
    @render.MeasuredBlock::{
      path: good[1].path,
      block: @paginate.with_text(
        @paginate.text_block(good[1].block.id, 1, 20.0),
        "Alpha",
      ),
    },
  ]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, dup),
    msg="换成 A、A 必须被发现",
  )
  // 伪造 2：两块顺序颠倒。
  let swapped = [good[1], good[0]]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, swapped),
    msg="错序必须被发现",
  )
}

///|
fn panic_blocks(msg : String) -> Array[@render.MeasuredBlock] raise {
  assert_true(false, msg~)
  []
}

///|
fn measure_text(xml : String) -> Array[String] raise {
  let root = match @xml.parse_document(xml) {
    Err(e) => panic_path(e)
    Ok(r) => r
  }
  let blocks = match
    @render.measure(@render.Null, @render.RenderRequest::{
      doc: root,
      viewport_width: 400.0,
      line_height: 20.0,
      font_size_px: 16.0,
      avg_char_width_ratio: 0.5,
    }) {
    Err(e) => panic_blocks(e)
    Ok(bs) => bs
  }
  let out : Array[String] = []
  for b in blocks {
    out.push(b.block.text)
  }
  out
}

///|
fn panic_path(msg : String) -> @xml.Element raise {
  assert_true(false, msg~)
  @xml.Element::{ tag: "", attrs: [], children: [], ns: [], }
}

///|
/// R1：行内图片的替代文字与单一 SVG 画布都要进入块模型。
test "R1 行内图片与多图元画布不丢内容也不被拆页" {
  let texts = measure_text(
    "<html><body><p><a><img alt=\"diagram\"/></a></p><svg viewBox=\"0 0 10 10\"><rect x=\"1\"/><circle r=\"2\"/><path d=\"M0 0\"/></svg></body></html>",
  )
  let mut has_alt = false
  for t in texts {
    if @util.contains(t, "diagram") {
      has_alt = true
    }
  }
  assert_true(has_alt, msg="图片替代文字不能在正文里消失")
  assert_true(texts.length() == 2, msg="三个图元应合成一个画布块")
}

///|
/// R2：`aria-hidden` 只影响辅助技术，视觉可见文字不能被删；嵌套 hidden 不测。
test "R2 aria-hidden 保留文字，hidden 子树排除" {
  let texts = measure_text(
    "<html><body><p aria-hidden=\"true\">可见文字</p><div hidden=\"\"><p>隐藏文字</p></div></body></html>",
  )
  assert_true(texts.length() == 1, msg="只留一个可见块")
  assert_true(
    @util.contains(texts[0], "可见文字"),
    msg="aria-hidden 不删视觉文字",
  )
}

///|
/// R4/R5：列表里的 br、图片替代文字与表格单元格边界都要保留。
test "R4/R5 列表换行、图片与表格边界" {
  let texts = measure_text(
    "<html><body><ul><li>five<br/>six<img alt=\"pic\"/></li></ul><table><tr><td>Cost</td><td>20</td></tr><tr><td>Tax</td><td>3</td></tr></table></body></html>",
  )
  let joined = @util.join_nl(texts)
  assert_true(
    @util.contains(joined, "five\nsix"),
    msg="li 里的 br 必须是换行",
  )
  assert_true(
    @util.contains(joined, "pic"),
    msg="列表里的 img 替代文字",
  )
  assert_true(@util.contains(joined, "Cost 20"), msg="单元格边界")
  assert_true(@util.contains(joined, "Tax 3"), msg="第二行单元格边界")
}

///|
/// R4：正文里合法的私用字符 U+E000 不是内部换行标记。
test "R4 私用字符 U+E000 不被当作硬换行" {
  let texts = measure_text("<html><body><p>A\u{E000}B</p></body></html>")
  assert_true(
    @util.contains(texts[0], "\u{E000}"),
    msg="合法字符应原样保留",
  )
}

///|
/// T3：完整性。三段 First/Middle/Last 去掉中段、或删光全部输出，
/// 都必须让可见内容不变式失败；只检查「输出可在源中按序找到」会漏掉。
test "T3 删中段或删光输出时可见文字不变式失败" {
  let src = "<html><body><p>First</p><p>Middle</p><p>Last</p></body></html>"
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let good = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, good),
    msg="完整输出应通过",
  )
  let without_middle = [good[0], good[2]]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, without_middle),
    msg="删掉中段必须失败",
  )
  let empty : Array[@render.MeasuredBlock] = []
  assert_true(
    !@render.invariant_visible_text_preserved(doc, empty),
    msg="删光输出必须失败",
  )
}

///|
/// T3：显式建模替代文字与 <br>。直接图片、段内 br 都是源文档可见内容，
/// 不应被新的一致性口径误报为「丢失」。
test "T3 图片替代文字与 br 不误报" {
  let src = "<html><body><p>A<br/>B</p><img alt=\"diagram\"/><p><img alt=\"inline\"/></p></body></html>"
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let blocks = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="替代文字与硬换行都应计入",
  )
  let missing_alt = [blocks[0], blocks[1]]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, missing_alt),
    msg="漏掉行内图片替代文字必须失败",
  )
}

///|
/// T3：列表序号不是源文档字符，但属于渲染后的可见内容。
/// 把 7、8 改成 7、7 时正文不变，只有独立重算的序号能发现。
test "T3 有序列表序号被复制时不变式失败" {
  let src = "<html><body><ol start=\"7\"><li>甲</li><li>乙</li></ol></body></html>"
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let good = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, good),
    msg="start=7 的两个条目应通过",
  )
  let dup = [
    good[0],
    @render.MeasuredBlock::{
      path: good[1].path,
      block: @paginate.with_text(
        @paginate.list_block(good[1].block.id, "乙", 1, 20.0, true, 0, 7),
        "乙",
      ),
    },
  ]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, dup),
    msg="序号 7、7 必须失败",
  )
}

///|
/// R01：隐藏兄弟仍占 DOM 序号，可见段落的测量路径必须是 p[1]。
test "R01 隐藏兄弟不改写后续段落的 DOM 路径" {
  let blocks = measure_doc(
    "<html><body><p hidden=\"hidden\">藏起来</p><p id=\"target\">可见段落</p></body></html>",
  )
  assert_true(blocks.length() == 1, msg="隐藏段不产生块")
  assert_true(
    @util.contains(blocks[0].path, "p[1]"),
    msg="路径应与 DOM 一致：" + blocks[0].path,
  )
}

///|
/// R02：规则 Hide 写出的 display:none 与 hidden 同义；同一样式里最后
/// 一条 display 声明生效；入口容器自身隐藏时整章没有可见块。
test "R02 隐藏策略统一" {
  let hidden = @xml.parse_document(
    "<html><body style=\"display:block;display:none\"><p>正文</p></body></html>",
  )
  let shown = @xml.parse_document(
    "<html><body style=\"display:none;display:block\"><p>正文</p></body></html>",
  )
  match (hidden, shown) {
    (Ok(h), Ok(s)) => {
      assert_true(
        @render.is_hidden_element(@xml.find_descendant(h, "body").unwrap()),
        msg="最后的 display:none 生效",
      )
      assert_true(
        !@render.is_hidden_element(@xml.find_descendant(s, "body").unwrap()),
        msg="最后的 display:block 生效",
      )
    }
    _ => panic()
  }
  let blocks = measure_doc(
    "<html><body hidden=\"hidden\"><p>正文</p></body></html>",
  )
  assert_true(blocks.length() == 0, msg="body 自身隐藏时没有可见块")
}

///|
/// R6：缩进/紧凑的块边界统一；真的删除正文仍必须失败。
test "R6 缩进不误报，删段仍失败" {
  let src = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html><body>", "  <p>First</p>", "  <p>Middle</p>",
    "  <p>Last</p>", "</body></html>",
  ])
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let blocks = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="缩进不应造成误报",
  )
  let cut = [blocks[0], blocks[2]]
  assert_true(
    !@render.invariant_visible_text_preserved(doc, cut),
    msg="删掉中段必须失败",
  )
}

///|
/// R7/R8/R9：嵌套列表按文档顺序编号；start=-1 与 li 内多段都保真。
test "R7/R8/R9 列表序号与块边界" {
  let src = "<html><body><ol start=\"-1\"><li>甲<ol><li>子</li></ol><p>续</p></li><li>乙</li></ol></body></html>"
  let doc = match @xml.parse_document(src) {
    Err(_) => panic()
    Ok(d) => d
  }
  let blocks = measure_doc(src)
  assert_true(
    @render.invariant_visible_text_preserved(doc, blocks),
    msg="负序号、嵌套与续段都应保真",
  )
  let mut first_text = ""
  for b in blocks {
    if @util.contains(b.path, "li[0]") && @util.contains(b.block.text, "甲") {
      first_text = b.block.text
    }
  }
  assert_true(
    first_text == "甲",
    msg="两段不能压成 FirstSecond：" + first_text,
  )
}

///|
/// REN-03：相邻行内元素与其间纯空白文本应合并成一个可见文本块。
test "相邻行内元素合并并保留空白间隔" {
  let blocks = measure_doc(
    "<html><body><div><span>A</span> <span>B</span><p>C</p></div></body></html>",
  )
  assert_true(
    blocks.length() == 2,
    msg="合并后的行内文本 + p，共两块",
  )
  assert_true(
    blocks[0].block.text == "A B",
    msg="空白间隔：" + blocks[0].block.text,
  )
  assert_true(blocks[1].block.text == "C", msg="块级边界仍独立")
}

///|
/// REN-03：caption 属于块级词汇，但带 caption 的 table 仍保持一个表格块。
test "caption 不破坏表格的原子块模型" {
  let blocks = measure_doc(
    "<html><body><table><caption>表题</caption><tr><td>值</td></tr></table></body></html>",
  )
  assert_true(blocks.length() == 1, msg="表格仍是一个块")
  assert_true(blocks[0].block.kind == @paginate.BKTable, msg="表格块类型")
  assert_true(
    @util.contains(blocks[0].block.text, "表题") &&
    @util.contains(blocks[0].block.text, "值"),
    msg="caption 与单元格文字都要保留：" + blocks[0].block.text,
  )
}

///|
/// PAG-01：所有 h1–h6 都是强制断页的标题块。
test "h1 到 h6 均强制断页" {
  let blocks = measure_doc(
    "<html><body><h1>一</h1><h2>二</h2><h3>三</h3><h4>四</h4><h5>五</h5><h6>六</h6></body></html>",
  )
  assert_true(blocks.length() == 6, msg="六个标题块")
  for b in blocks {
    assert_true(b.block.kind == @paginate.BKHeading, msg="标题块类型")
    assert_true(b.block.break_before, msg="标题必须强制断页")
  }
}
