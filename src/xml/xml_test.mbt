///|
/// XML 子集解析测试。覆盖 EPUB 三类输入：container.xml / OPF / nav.xhtml。
///
/// 刻意不用多行字符串字面量：跨工具链版本的转义与空白规则不稳定，
/// 用 `@util.join_nl` 拼行可以让断言完全可预测。
fn doc_ok(text : String) -> Bool {
  match @xml.parse_document(text) {
    Ok(_) => true
    Err(_) => false
  }
}

///|
fn doc_err_text(text : String) -> String {
  match @xml.parse_document(text) {
    Ok(_) => ""
    Err(e) => e
  }
}

///|
fn lenient_err_text(text : String) -> String {
  match @xml.parse_document_lenient(text) {
    Ok(_) => ""
    Err(e) => e
  }
}

///|
fn doc_ok_lenient(text : String) -> Bool {
  match @xml.parse_document_lenient(text) {
    Ok(_) => true
    Err(_) => false
  }
}

///|
fn doc_err_text_lenient(text : String) -> String {
  lenient_err_text(text)
}

///|
fn first_child_tag(text : String) -> String {
  match @xml.parse_document(text) {
    Ok(el) => el.tag
    Err(_) => "<失败>"
  }
}

///|
fn attr_of(text : String, name : String) -> String {
  match @xml.parse_document(text) {
    Ok(el) =>
      match @xml.get_attr(el, name) {
        Some(v) => v
        None => "<无>"
      }
    Err(_) => "<失败>"
  }
}

///|
fn opt_str_eq(r : String?, want : String) -> Bool {
  match r {
    Some(v) => v == want
    None => false
  }
}

///|
fn opt_none_str(r : String?) -> Bool {
  match r {
    Some(_) => false
    None => true
  }
}

///|
/// 取 `parent_tag` 下 `child_tag` 的数量，避免在测试体里使用 `?`。
fn count_children_of(
  root : @xml.Element,
  parent_tag : String,
  child_tag : String,
) -> Int32 {
  match @xml.find_child(root, parent_tag) {
    None => -1
    Some(p) => @xml.find_all_child(p, child_tag).length()
  }
}

///|
fn container_xml() -> String {
  @util.join_nl([
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\">",
    "  <rootfiles>", "    <rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/>",
    "  </rootfiles>", "</container>",
  ])
}

///|
fn opf_xml() -> String {
  @util.join_nl([
    "<?xml version=\"1.0\" encoding=\"utf-8\"?>",
    "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"uid\">",
    "  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
    "    <dc:identifier id=\"uid\">urn:uuid:1234</dc:identifier>",
    "    <dc:title>Spike Book</dc:title>",
    "    <dc:creator>MOONBIT</dc:creator>",
    "    <meta property=\"dcterms:modified\">2026-11-19T00:00:00Z</meta>",
    "  </metadata>",
    "  <manifest>",
    "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
    "    <item id=\"ch1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/>",
    "    <item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>",
    "  </manifest>",
    "  <spine>",
    "    <itemref idref=\"nav\" linear=\"no\"/>",
    "    " + "<itemref idref=\"ch1\"/>",
    "  </spine>",
    "</package>",
  ])
}

///|
test "container.xml 解析" {
  match @xml.parse_document(container_xml()) {
    Err(_) => panic()
    Ok(root) => {
      assert_true(root.tag == "container", msg="根元素名")
      assert_true(
        opt_str_eq(@xml.get_attr(root, "version"), "1.0"),
        msg="version 属性",
      )
      match @xml.find_descendant(root, "rootfile") {
        None => panic()
        Some(rf) => {
          assert_true(
            opt_str_eq(@xml.get_attr(rf, "full-path"), "OEBPS/content.opf"),
            msg="full-path",
          )
          assert_true(
            opt_str_eq(
              @xml.get_attr(rf, "media-type"),
              "application/oebps-package+xml",
            ),
            msg="media-type",
          )
        }
      }
    }
  }
}

///|
test "OPF 解析与结构统计" {
  match @xml.parse_document(opf_xml()) {
    Err(_) => panic()
    Ok(root) => {
      assert_true(@xml.tag_is(root, "package"), msg="package 根元素")
      assert_true(
        opt_str_eq(@xml.get_attr(root, "unique-identifier"), "uid"),
        msg="unique-identifier",
      )
      match @xml.find_descendant(root, "title") {
        None => panic()
        Some(t) =>
          assert_true(@xml.text_content(t) == "Spike Book", msg="标题文本")
      }
      assert_true(
        count_children_of(root, "manifest", "item") == 3,
        msg="manifest 三项",
      )
      assert_true(
        count_children_of(root, "spine", "itemref") == 2,
        msg="spine 两项",
      )
      assert_true(
        count_children_of(root, "missing", "item") == -1,
        msg="缺失父元素返回 -1",
      )
    }
  }
}

///|
test "命名空间前缀处理" {
  assert_true(@xml.local_name("dc:title") == "title", msg="local_name")
  assert_true(@xml.local_name("title") == "title", msg="无前缀")
  assert_true(@xml.local_name("xmlns:epub") == "epub", msg="xmlns 前缀")
  // 未绑定前缀按 XML Namespaces 是**非良构**的：strict 必须报告，
  // 宽松入口才把 `dc:title` 当历史语料按 local name 匹配（X8）。
  assert_true(
    doc_err_text("<a><dc:title>T</dc:title></a>").contains(
      "未绑定的命名空间前缀",
    ),
    msg="strict 应拒绝未绑定前缀：" +
      doc_err_text("<a><dc:title>T</dc:title></a>"),
  )
  match @xml.parse_document_lenient("<a><dc:title>T</dc:title></a>") {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_child(root, "title") {
        None => panic()
        Some(t) =>
          assert_true(@xml.text_content(t) == "T", msg="按 local name 命中")
      }
  }
}

///|
test "实体解码" {
  match @xml.parse_document("<p>&lt;tag&gt; &amp; A &#65; &#x4e2d;</p>") {
    Err(_) => panic()
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "<tag> & A A 中",
        msg="文本实体：" + @xml.text_content(root),
      )
  }
  assert_true(
    !doc_ok("<p>&unknown;</p>"),
    msg="严格模式应拒绝未声明实体",
  )
  assert_true(
    match @xml.parse_document_lenient("<p>&unknown;</p>") {
      Ok(el) => @xml.text_content(el) == "&unknown;"
      Err(_) => false
    },
    msg="lenient 模式按字面保留",
  )
  assert_true(
    match @xml.parse_document_lenient("<p>&nbsp;x</p>") {
      Ok(el) => @xml.text_content(el) == "\u{a0}x"
      Err(_) => false
    },
    msg="lenient 支持 nbsp",
  )
  assert_true(
    doc_err_text("<p>&#xZZ;</p>").length() > 0,
    msg="非法数字实体应报错",
  )
  assert_true(
    doc_err_text("<p>&#x;").length() > 0,
    msg="空数字实体应报错",
  )
  assert_true(
    doc_err_text("<p>&#xD800;</p>").length() > 0,
    msg="代理区码位应报错",
  )
  assert_true(doc_err_text("<p>&amp").length() > 0, msg="实体缺少分号")
}

///|
test "注释 / CDATA / 处理指令 / 前言" {
  match
    @xml.parse_document("<a><!-- 说明 --><b>1</b><![CDATA[ x < y ]]></a>") {
    Err(_) => panic()
    Ok(root) => {
      assert_true(
        @xml.child_elements(root).length() == 1,
        msg="注释不入树",
      )
      assert_true(
        @xml.text_content(root) == "1 x < y ",
        msg="CDATA 原样保留：" + @xml.text_content(root),
      )
    }
  }
  assert_true(
    doc_ok("<?xml version=\"1.0\"?><a/>"),
    msg="前言 + 自闭合根",
  )
  assert_true(doc_ok("<!DOCTYPE html><a><br/></a>"), msg="DOCTYPE 前言")
  assert_true(
    doc_ok("<!DOCTYPE html [ <!ENTITY x \"y\"> ]><a/>"),
    msg="DOCTYPE 内部子集",
  )
  assert_true(
    doc_ok("<?xml version=\"1.0\"?><!-- c --><a/>"),
    msg="PI + 注释混合前言",
  )
  assert_true(
    doc_err_text("<a><!-- 未闭合").length() > 0,
    msg="未闭合注释应报错",
  )
  assert_true(
    doc_err_text("<a><![CDATA[ 未闭合</a>").length() > 0,
    msg="未闭合 CDATA 应报错",
  )
}

///|
test "lenient 模式容忍 HTML 空元素与大小写" {
  assert_true(
    match
      @xml.parse_document_lenient("<body><p>a<br>b<img src=\"x\"></p></body>") {
      Ok(_) => true
      Err(_) => false
    },
    msg="无斜杠空元素",
  )
  assert_true(
    match @xml.parse_document_lenient("<A><b>x</B></A>") {
      Ok(_) => true
      Err(_) => false
    },
    msg="结束标签大小写不一致",
  )
  // P8：宽松模式对真正错配做隐式闭合恢复，保证脏 XHTML 整章可读；
  // strict 侧仍必须明确报「不匹配」。
  assert_true(
    match @xml.parse_document_lenient("<A><b>x</c></A>") {
      Ok(_) => true
      Err(_) => false
    },
    msg="宽松模式应从错配中恢复",
  )
  assert_true(
    @util.contains(doc_err_text("<A><b>x</c></A>"), "不匹配"),
    msg="strict 仍应报告错配",
  )
  assert_true(
    match @xml.parse_document_lenient("<body><p>a<br>b</p></body>") {
      Ok(root) => @xml.descendants(root).length() == 2
      Err(_) => false
    },
    msg="空元素应成为子节点",
  )
  assert_true(
    match @xml.parse_document_lenient("<input disabled>") {
      Ok(root) => opt_str_eq(@xml.get_attr(root, "disabled"), "disabled")
      Err(_) => false
    },
    msg="无值属性按同名空值处理",
  )
}

///|
test "严格模式拒绝脏输入并给出偏移" {
  assert_true(!doc_ok("<a><b></a>"), msg="标签不匹配")
  assert_true(!doc_ok("<a><b>"), msg="未闭合")
  assert_true(!doc_ok("<a>x</a><b/>"), msg="多个根元素")
  assert_true(!doc_ok(""), msg="空文档")
  assert_true(!doc_ok("   "), msg="只有空白")
  assert_true(!doc_ok("<a attr=no-quote/>"), msg="属性值未加引号")
  assert_true(!doc_ok("<a><b></c></b></a>"), msg="结束标签不匹配")
  assert_true(!doc_ok("<a b=\"1\""), msg="根标签未闭合")
  assert_true(!doc_ok("<>"), msg="空标签名")
  assert_true(
    @util.contains(doc_err_text("<a><b></c></b></a>"), "不匹配"),
    msg="错误信息应说明不匹配",
  )
  assert_true(
    doc_err_text("<a><b></c></b></a>").length() > 0,
    msg="错误信息非空",
  )
}

///|
test "合法深层嵌套通过，超 512 层才拒绝" {
  let mut ok = ""
  let mut j = 0
  while j < 120 {
    ok = ok + "<a>"
    j = j + 1
  }
  let mut m = 0
  while m < 120 {
    ok = ok + "</a>"
    m = m + 1
  }
  assert_true(doc_ok(ok), msg="120 层是合法 XML，必须接受")
  let mut deep = ""
  let mut i = 0
  while i < 600 {
    deep = deep + "<a>"
    i = i + 1
  }
  let mut k = 0
  while k < 600 {
    deep = deep + "</a>"
    k = k + 1
  }
  assert_true(!doc_ok(deep), msg="600 层构造输入应被拒绝")
}

///|
test "访问器行为" {
  match
    @xml.parse_document(
      "<r><c id=\"1\">t1</c><c id=\"2\"><g id=\"3\">t2</g></c></r>",
    ) {
    Err(_) => panic()
    Ok(root) => {
      assert_true(
        @xml.find_all_child(root, "c").length() == 2,
        msg="find_all_child",
      )
      assert_true(
        @xml.descendants(root).length() == 3,
        msg="descendants 数量",
      )
      assert_true(
        @xml.count_elements(root) == 4,
        msg="count_elements 含自身",
      )
      match @xml.find_by_id(root, "3") {
        None => panic()
        Some(g) => {
          assert_true(g.tag == "g", msg="find_by_id 命中标签")
          assert_true(
            @xml.text_content(g) == "t2",
            msg="find_by_id 命中内容",
          )
        }
      }
      match @xml.find_by_id(root, "9") {
        None => ()
        Some(_) => panic()
      }
      assert_true(opt_none_str(@xml.attr_ci(root, "ID")), msg="根元素无 id")
      assert_true(
        @xml.child_text(root) == "",
        msg="根元素直接文本为空",
      )
    }
  }
  match @xml.parse_document("<r ID=\"x\" href=\"y\"/>") {
    Err(_) => panic()
    Ok(root) => {
      assert_true(
        opt_none_str(@xml.attr_ci(root, "id")),
        msg="attr_ci 大小写敏感",
      )
      assert_true(
        opt_str_eq(@xml.attr_ci_forgiving(root, "id"), "x"),
        msg="兼容入口仍可大小写无关回退",
      )
      assert_true(
        opt_str_eq(@xml.get_attr(root, "ID"), "x"),
        msg="get_attr 精确匹配",
      )
      assert_true(
        opt_none_str(@xml.get_attr(root, "id")),
        msg="get_attr 大小写敏感",
      )
    }
  }
}

///|
test "片段解析入口" {
  match @xml.parse_fragment("<p>hi</p><p>there</p>", @xml.lenient_options()) {
    Err(_) => panic()
    Ok(root) => {
      assert_true(
        root.tag == "moonread-fragment",
        msg="片段包裹在合成根下",
      )
      assert_true(@xml.child_elements(root).length() == 2, msg="两个 p")
    }
  }
}

///|
test "辅助函数与属性内实体" {
  assert_true(
    first_child_tag("<opf:package xmlns:opf=\"urn:opf\" a=\"1\"/>") ==
    "opf:package",
    msg="前缀保留在 tag",
  )
  assert_true(attr_of("<a href=\"x\"/>", "href") == "x", msg="attr_of")
  assert_true(attr_of("<a/>", "href") == "<无>", msg="缺失属性")
  assert_true(doc_ok("<a b=\"&quot;\"/>"), msg="属性内实体")
  assert_true(
    doc_err_text("<a b=\"x<y\"/>").length() > 0,
    msg="属性值内裸尖括号应报错",
  )
  assert_true(
    doc_err_text("<a b=\"unclosed/>").length() > 0,
    msg="属性引号未闭合应报错",
  )
}

///|
/// EPUB 3.3「XML conformance」：内部 DTD 实体是合法输入，必须按语义展开。
test "DOCTYPE 内部实体：标题与属性按语义展开" {
  let xml = @util.join_nl([
    "<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<!DOCTYPE package [", "  <!ENTITY booktitle \"月亮与六便士\">",
    "  <!ENTITY author \"毛姆\">", "  <!ENTITY lang \"zh\">", "]>", "<package xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
    "  <dc:title xml:lang=\"&lang;\">&booktitle;</dc:title>", "  <dc:creator>&author;</dc:creator>",
    "</package>",
  ])
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) => {
      match @xml.find_child(root, "title") {
        None => panic()
        Some(t) => {
          assert_true(
            @xml.text_content(t) == "月亮与六便士",
            msg="内部实体标题展开：" + @xml.text_content(t),
          )
          assert_true(
            @xml.attr_or_empty(t, "lang") == "zh",
            msg="属性值中的内部实体展开：" +
              @xml.attr_or_empty(t, "lang"),
          )
        }
      }
      match @xml.find_child(root, "creator") {
        None => panic()
        Some(c) =>
          assert_true(
            @xml.text_content(c) == "毛姆",
            msg="内部实体作者展开",
          )
      }
    }
  }
}

///|
/// 内部实体值可再含实体引用，按 XML 规则递归展开。
test "DOCTYPE 内部实体：嵌套引用递归展开" {
  let xml = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY who \"世界\">", "  <!ENTITY greeting \"你好，&who;！\">",
    "]>", "<a><p>&greeting;</p></a>",
  ])
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "你好，世界！",
        msg="嵌套展开：" + @xml.text_content(root),
      )
  }
}

///|
/// 规范 MUST NOT：internal DTD subset 不得含 external entity declaration。
test "DOCTYPE 外部实体：按 EPUB 规范拒绝" {
  let sys = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY xxe SYSTEM \"file:///etc/passwd\">", "]>", "<a>&xxe;</a>",
  ])
  let pub_ext = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY xxe PUBLIC \"-//EVIL//DTD\" \"http://evil.example/x.dtd\">",
    "]>", "<a>&xxe;</a>",
  ])
  assert_true(
    doc_err_text(sys).contains("禁止外部实体声明"),
    msg="SYSTEM 外部实体应报错：" + doc_err_text(sys),
  )
  assert_true(
    doc_err_text(pub_ext).contains("禁止外部实体声明"),
    msg="PUBLIC 外部实体应报错：" + doc_err_text(pub_ext),
  )
  assert_true(
    lenient_err_text(sys).contains("禁止外部实体声明"),
    msg="lenient 模式也不放宽 XXE 禁令",
  )
}

///|
/// EPUB 3.3 §3.9 只禁 external entity declaration：带 SYSTEM/PUBLIC 的
/// 参数实体属于外部实体，必须拒绝；一般实体的循环引用也要挡住，不 panic。
test "DOCTYPE 外部参数实体与循环引用被拒绝" {
  let param = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY % ext SYSTEM \"http://evil.example/x.dtd\">", "]>",
    "<a/>",
  ])
  let cyclic = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY loop \"&loop;\">", "]>", "<a>&loop;</a>",
  ])
  assert_true(
    doc_err_text(param).contains("禁止外部实体声明"),
    msg="外部参数实体应报错：" + doc_err_text(param),
  )
  assert_true(
    doc_err_text(param).contains("参数实体"),
    msg="应标明是参数实体：" + doc_err_text(param),
  )
  // 自引用实体在替换时按深度上限拒绝，不死循环、不 panic
  assert_true(
    doc_err_text(cyclic).length() > 0,
    msg="循环实体应被拒绝：" + doc_err_text(cyclic),
  )
}

///|
/// XML 1.0 §2.8 良构约束「PEs in Internal Subset」：内部 DTD 子集中，参数实体
/// 引用不得出现在标记声明内部。实体声明也是标记声明，所以
/// `<!ENTITY t "…%p;">` 是**非良构输入**，不是合法输入：
/// strict 必须报告；lenient 作为脏输入恢复，在实体值内按语义展开。
test "实体声明内的参数实体引用：strict 报错，lenient 展开" {
  let xml = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY % book.title \"月亮与六便士\">", "  <!ENTITY title \"书名：%book.title;\">",
    "]>", "<a>&title;</a>",
  ])
  let err = doc_err_text(xml)
  assert_true(
    err.contains("PEs in Internal Subset"),
    msg="strict 应报告 WFC：" + err,
  )
  match @xml.parse_document_lenient(xml) {
    Err(_) => panic()
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "书名：月亮与六便士",
        msg="lenient 恢复后的展开结果：" + @xml.text_content(root),
      )
  }
  // 参数实体的值同样是标记声明内部：参数实体引用另一个参数实体也一样非良构。
  let pe_to_pe = "<!DOCTYPE a [<!ENTITY % p \"x\"><!ENTITY % q \"%p;y\">]><a/>"
  assert_true(
    doc_err_text(pe_to_pe).contains("PEs in Internal Subset"),
    msg="参数实体值内的参数实体引用 strict 也应报错：" +
      doc_err_text(pe_to_pe),
  )
  assert_true(
    doc_ok_lenient(pe_to_pe),
    msg="lenient 应恢复：" + doc_err_text_lenient(pe_to_pe),
  )
}

///|
/// 只有声明、没有引用的内部参数实体是良构输入（实体声明本身是标记声明），
/// 不进入正文实体表，不影响文档解析。
test "仅声明的内部参数实体合法且不影响文档解析" {
  let xml = @util.join_nl([
    "<!DOCTYPE a [", "  <!ENTITY % unused \"片段\">", "]>", "<a>正文</a>",
  ])
  assert_true(
    doc_ok(xml),
    msg="仅声明的内部参数实体应正常解析：" + doc_err_text(xml),
  )
}

///|
/// 参数实体引用出现在标记声明之间（intSubset → DeclSep）是良构的。
///
/// XML 1.0 §4.4.8「Included as PE」：引用处把替换文本（前后各补一个空格）
/// 包含进来继续读，其中的 `<!ENTITY …>` 就是后续可用的声明。所以
/// `<!ENTITY % defs "<!ENTITY title 'Moon'>">%defs;` 之后正文里的 `&title;`
/// 必须解析成 Moon——这与 Expat / EPUBCheck 的参考结果一致；旧实现「不读取
/// 参数实体、留下字面 `&title;`」是错的（X3）。
///
/// 反过来，引用**未声明**的参数实体时，§5.1 规定其后的声明 MUST NOT 处理：
/// strict 报未声明，lenient 保留字面。
test "声明之间的参数实体引用被包含，其中的声明可用" {
  let incl = @util.join_nl([
    "<!DOCTYPE doc [", "  <!ENTITY % defs \"<!ENTITY title 'Moon'>\">", "  %defs;",
    "]><doc>&title;</doc>",
  ])
  match @xml.parse_document(incl) {
    Err(e) =>
      assert_true(false, msg="声明之间的 PE 引用应被接受：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "Moon",
        msg="PE 里声明的一般实体应生效：" + @xml.text_content(root),
      )
  }
  // 只有引用、没有正文引用：照样良构，正文不变。
  match
    @xml.parse_document(
      "<!DOCTYPE doc [<!ENTITY % d '<!ENTITY ghost \"x\">'>%d;]><doc>正文</doc>",
    ) {
    Err(e) =>
      assert_true(false, msg="声明之间的 PE 引用应被接受：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "正文",
        msg="正文不受参数实体影响：" + @xml.text_content(root),
      )
  }
  // 引用未声明的参数实体：strict 报错。
  let undeclared = "<!DOCTYPE doc [%missing;<!ENTITY later \"L\">]><doc>&later;</doc>"
  assert_true(
    doc_err_text(undeclared).contains("未声明的参数实体"),
    msg="strict 应报告未声明的参数实体：" + doc_err_text(undeclared),
  )
}

///|
/// PITarget "xml" 是保留名：XML 声明只能是文档的第一个构成，
/// 根元素之后、前言中段、元素内容里出现都非良构（Misc 不含 XMLDecl）。
test "根元素之后或内容内的 XML 声明被拒绝" {
  assert_true(
    doc_err_text("<a/><?xml version=\"1.0\"?>").contains("XML 声明"),
    msg="根元素之后：" + doc_err_text("<a/><?xml version=\"1.0\"?>"),
  )
  assert_true(
    doc_err_text("<!-- c --><?xml version=\"1.0\"?><a/>").contains("XML 声明"),
    msg="前言中段：" +
      doc_err_text("<!-- c --><?xml version=\"1.0\"?><a/>"),
  )
  assert_true(
    doc_err_text("<a><?xMl version=\"1.0\"?></a>").contains("'xml'"),
    msg="元素内容内（任意大小写）：" +
      doc_err_text("<a><?xMl version=\"1.0\"?></a>"),
  )
  // 普通 PI 与 xml-stylesheet 不受影响。
  assert_true(
    doc_ok("<?xml-stylesheet href=\"a.css\"?><a><?pi x?></a>"),
    msg="普通 PI 应被接受：" +
      doc_err_text("<?xml-stylesheet href=\"a.css\"?><a><?pi x?></a>"),
  )
}

///|
/// 标记声明必须在内部子集结束前闭合；只检查到一半的声明非良构。
test "内部子集未闭合的标记声明 strict 报错" {
  assert_true(
    doc_err_text("<!DOCTYPE doc [<!ELEMENT a (]><doc/>").contains(
      "没有闭合",
    ),
    msg="ELEMENT 未闭合：" +
      doc_err_text("<!DOCTYPE doc [<!ELEMENT a (]><doc/>"),
  )
  assert_true(
    doc_err_text("<!DOCTYPE doc [<!ENTITY x \"v\"]><doc/>").contains(
      "没有闭合",
    ),
    msg="ENTITY 未闭合：" +
      doc_err_text("<!DOCTYPE doc [<!ENTITY x \"v\"]><doc/>"),
  )
}

///|
/// WFC「PEs in Internal Subset」同样覆盖元素 / 属性表 / 记法声明。
test "内部子集 ELEMENT 声明内的参数实体引用 strict 报错" {
  let xml = "<!DOCTYPE doc [<!ENTITY % m \"EMPTY\"><!ELEMENT a %m;>]><doc/>"
  let err = doc_err_text(xml)
  assert_true(err.contains("PEs in Internal Subset"), msg="strict：" + err)
  assert_true(
    doc_ok_lenient(xml),
    msg="lenient 应恢复：" + doc_err_text(xml),
  )
}

///|
/// 条件段只能出现在外部子集 / 外部参数实体（intSubset 不含 conditionalSect）。
test "内部子集不允许条件段" {
  let xml = "<!DOCTYPE doc [<![INCLUDE[ <!ELEMENT a EMPTY> ]]>]><doc/>"
  assert_true(
    doc_err_text(xml).contains("条件段"),
    msg="strict：" + doc_err_text(xml),
  )
  assert_true(
    doc_err_text_lenient(xml).contains("条件段"),
    msg="lenient 也应拒绝：条件段不是内部子集的语法",
  )
}

///|
/// prolog 产生式：doctypedecl 至多一次，且只能出现在根元素之前。
test "根元素之后或重复出现的 DOCTYPE 被拒绝" {
  assert_true(
    doc_err_text("<!DOCTYPE a><!DOCTYPE a><a/>").contains("DOCTYPE"),
    msg="重复 DOCTYPE：" + doc_err_text("<!DOCTYPE a><!DOCTYPE a><a/>"),
  )
  assert_true(
    doc_err_text("<!DOCTYPE a><a/><!DOCTYPE a>").contains("DOCTYPE"),
    msg="根元素之后的 DOCTYPE：" +
      doc_err_text("<!DOCTYPE a><a/><!DOCTYPE a>"),
  )
}

///|
/// CharData 产生式不得包含 `]]>`；strict 报告，lenient 保留。
test "字符数据中的 ]]> strict 报错" {
  assert_true(
    doc_err_text("<a>x]]>y</a>").contains("]]>"),
    msg="strict：" + doc_err_text("<a>x]]>y</a>"),
  )
  assert_true(
    doc_ok_lenient("<a>x]]>y</a>"),
    msg="lenient 应保留：" + doc_err_text_lenient("<a>x]]>y</a>"),
  )
}

///|
/// 注释体内不得出现 `--`（XML 1.0 §2.5）；strict 报告，lenient 保留。
test "注释内的双连字符 strict 报错" {
  assert_true(
    doc_err_text("<a><!-- x -- y --></a>").contains("--"),
    msg="strict：" + doc_err_text("<a><!-- x -- y --></a>"),
  )
  assert_true(
    doc_ok_lenient("<a><!-- x -- y --></a>"),
    msg="lenient 应保留：" + doc_err_text_lenient("<a><!-- x -- y --></a>"),
  )
}

///|
/// 处理指令同样是词法单位：内部子集里的 `<?pi <!ENTITY … SYSTEM …> ?>`
/// 只是 PI 文本，参数实体引用与声明在 PI 内都不被识别。
test "内部子集处理指令内的外部实体样例不触发禁令" {
  let xml = @util.join_nl([
    "<!DOCTYPE doc [", "  <?hint 示例：<!ENTITY xxe SYSTEM \"file:///etc/passwd\"> ?>",
    "  <!ENTITY ok \"yes\">", "]>", "<doc>&ok;</doc>",
  ])
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="PI 不应触发外部实体禁令：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "yes",
        msg="PI 后的实体仍被解析",
      )
  }
}

///|
/// U+FEFF 签名是编码标记（XML 1.0 §4.3.3），不是文档字符；
/// 带 BOM 的合法文档必须可解析。
test "带 UTF-8 BOM 的文档可解析" {
  let xml = "\u{feff}<?xml version=\"1.0\"?><a>BOM</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="BOM 文档应可解析：" + e)
    Ok(root) =>
      assert_true(@xml.text_content(root) == "BOM", msg="BOM 不进入文本")
  }
}

///|
/// Name 产生式没有长度上限；旧实现把实体名截断在 32 字符，导致合法的长名被拒。
test "长实体名可解析" {
  let name = "a_very_long_internal_entity_name_used_by_real_books_0000000000"
  let xml = "<!DOCTYPE a [<!ENTITY " + name + " \"v\">]><a>&" + name + ";</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="长实体名应可解析：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "v",
        msg="展开结果：" + @xml.text_content(root),
      )
  }
}

///|
/// 只有属性值做空白归一化；实体替换文本里的 TAB / 换行原样保留，
/// CRLF / CR 归一成 LF（XML 1.0 §2.11、§3.3.3）。
test "实体值中的换行与制表符保留" {
  let xml = "<!DOCTYPE a [<!ENTITY t \"x\ty\nz\">]><a>&t;</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应可解析：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "x\ty\nz",
        msg="实体值空白：" + @xml.text_content(root),
      )
  }
  assert_true(
    doc_ok("<a k=\"x\r\ny\"/>"),
    msg="属性值里的 CRLF 归一为单个空格：" +
      doc_err_text("<a k=\"x\r\ny\"/>"),
  )
}

///|
/// 外部标识符的 DOCTYPE（EPUB 规范允许）不应被误判为外部实体。
test "DOCTYPE 外部标识符仍可解析" {
  let xml = @util.join_nl([
    "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\"", "  \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">",
    "<html><body><p>ok</p></body></html>",
  ])
  assert_true(
    doc_ok(xml),
    msg="外部标识符 DOCTYPE 合法：" + doc_err_text(xml),
  )
}

///|
/// XML 1.0 §4.4.5：内部实体在正文中的替换文本要作为标记重新解析。
/// expat 对同一输入解析成功并产生 <b> 元素；旧实现误拒为非法输入。
test "正文中的内部实体替换文本作为标记重新解析" {
  let xml = @util.join_nl([
    "<!DOCTYPE doc [", "  <!ENTITY frag \"<b>粗体</b>文字\">", "]>", "<doc>前&frag;后</doc>",
  ])
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(kids.length() == 1, msg="b 元素应被解析出来")
      assert_true(kids[0].tag == "b", msg="标签：" + kids[0].tag)
      assert_true(
        @xml.text_content(kids[0]) == "粗体",
        msg="实体内标记文本：" + @xml.text_content(kids[0]),
      )
      assert_true(
        @xml.text_content(root) == "前粗体文字后",
        msg="全文：" + @xml.text_content(root),
      )
    }
  }
}

///|
/// 同一个实体用于属性值时仍必须拒绝（WFC: No < in Attribute Values）。
test "属性值内引用含标记的内部实体仍被拒绝" {
  let xml = @util.join_nl([
    "<!DOCTYPE doc [", "  <!ENTITY frag \"<b>x</b>\">", "]>", "<doc title=\"&frag;\"/>",
  ])
  assert_true(doc_err_text(xml).length() > 0, msg="属性值不得出现 '<'")
}

///|
/// DOCTYPE 内部子集扫描必须按 XML 词法识别引号：实体值里的 `]` / `>`
/// 不是子集/前言的终点，否则后续声明会被静默丢弃。
test "DOCTYPE 实体值内的 ] 与 > 不提前结束内部子集" {
  let xml = @util.join_nl([
    "<!DOCTYPE doc [<!ENTITY a \"含]符号\"><!ENTITY b \"a > b\">]>", "<doc>&a;|&b;</doc>",
  ])
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应接受合法内部实体：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "含]符号|a > b",
        msg="全部内部实体按语义展开：" + @xml.text_content(root),
      )
  }
}

///|
/// 注释是词法单位：其中的 `<!ENTITY … SYSTEM …>` 只是示例文字，
/// 不得被误判为外部实体声明而拒绝合法文档。
test "DOCTYPE 注释中的外部实体样例不触发禁令" {
  let xml = @util.join_nl([
    "<!DOCTYPE doc [", "  <!-- 示例：<!ENTITY xxe SYSTEM \"file:///etc/passwd\"> 仅作说明 -->",
    "  <!ENTITY ok \"yes\">", "]>", "<doc>&ok;</doc>",
  ])
  match @xml.parse_document(xml) {
    Err(e) =>
      assert_true(false, msg="注释不应触发外部实体禁令：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "yes",
        msg="注释后的合法实体仍被解析：" + @xml.text_content(root),
      )
  }
}

///|
/// XML WFC: No Duplicate Attributes 与 §2.2 Char production。
test "重复属性与 &#x0; 被拒绝" {
  assert_true(
    doc_err_text("<p id=\"a\" id=\"b\"/>").length() > 0,
    msg="重复属性",
  )
  assert_true(doc_err_text("<p v=\"&#x0;\"/>").length() > 0, msg="非法码位")
  assert_true(doc_ok("<p v=\"&#x9;\"/>"), msg="制表符引用合法")
}

///|
/// XML §3.3.3：属性值中的字面换行/制表归一化为空格。
test "属性值空白按 XML 规则归一化" {
  let xml = "<p a=\"x\ny\tz\"/>"
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      assert_true(
        @xml.attr_or_empty(root, "a") == "x y z",
        msg="归一化结果：" + @xml.attr_or_empty(root, "a"),
      )
  }
}

///|
/// `xml:id` 不应被当成普通 `id` 被 find_by_id 命中。
test "find_by_id 不混用 xml:id 与 id" {
  let xml = "<r><a xml:id=\"same\"/><b id=\"same\"/></r>"
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_by_id(root, "same") {
        None => panic()
        Some(el) =>
          assert_true(el.tag == "b", msg="只命中无前缀的 id：" + el.tag)
      }
  }
}

///|
/// XML Namespaces 1.0：元素身份 = {URI}local name。外来命名空间同名入口
/// （<x:title> 绑定到 non-DC URI）不得被 element_is 判定为 dc:title。
test "命名空间：外来同名入口不命中标准词汇" {
  let xml = @util.join_nl([
    "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"", " xmlns:x=\"urn:foreign\">",
    "  <dc:title>合法</dc:title>", "  <x:title>外来</x:title>", "</metadata>",
  ])
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(kids.length() == 2, msg="两个同名子元素")
      assert_true(
        @xml.element_is(kids[0], "title", @xml.DC_NS),
        msg="dc:title 命中 DC 命名空间",
      )
      assert_true(
        !@xml.element_is(kids[1], "title", @xml.DC_NS),
        msg="x:title(urn:foreign) 不冒充 dc:title",
      )
      assert_true(
        @xml.namespace_uri(kids[1]) == "urn:foreign",
        msg="前缀按作用域解析：" + @xml.namespace_uri(kids[1]),
      )
    }
  }
}

///|
/// XML 前缀区分大小写：`xmlns:X` 绑定的是 `X`，不是 `x`。
/// 旧实现把绑定键小写化，却按原样查 `<X:title>` 的前缀，导致 URI 为空、
/// 被当成历史语料命中 dc:title——正是外来命名空间守卫要防住的绕过。
test "命名空间：大小写前缀按原样绑定，不能绕过外来识别" {
  let xml = @util.join_nl([
    "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"", " xmlns:X=\"urn:foreign\">",
    "  <dc:title>合法</dc:title>", "  <X:title>外来</X:title>", "  <x:title>无绑定</x:title>",
    "</metadata>",
  ])
  // `<x:title>` 用了未绑定前缀：strict 拒绝（非良构），这里用宽松入口验证
  // 兼容路径不会把未绑定的 x 借给 X 的绑定。
  assert_true(
    doc_err_text(xml).contains("未绑定的命名空间前缀"),
    msg="strict 应拒绝未绑定前缀：" + doc_err_text(xml),
  )
  match @xml.parse_document_lenient(xml) {
    Err(_) => panic()
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(kids.length() == 3, msg="三个同名子元素")
      assert_true(
        @xml.element_is(kids[0], "title", @xml.DC_NS),
        msg="dc:title 命中 DC 命名空间",
      )
      assert_true(
        @xml.namespace_uri(kids[1]) == "urn:foreign",
        msg="X 前缀按原样绑定：" + @xml.namespace_uri(kids[1]),
      )
      assert_true(
        !@xml.element_is(kids[1], "title", @xml.DC_NS),
        msg="X:title(urn:foreign) 不冒充 dc:title",
      )
      assert_true(
        @xml.namespace_uri(kids[2]) == "",
        msg="未声明的 x 前缀不应借用 X 的绑定",
      )
    }
  }
}

///|
/// 作用域继承：子元素未重复声明前缀时，沿用祖先的 xmlns 绑定。
test "命名空间：前缀绑定沿作用域继承" {
  let xml = @util.join_nl([
    "<package xmlns:dc=\"http://purl.org/dc/elements/1.1/\">", "  <metadata><dc:title>继承</dc:title></metadata>",
    "</package>",
  ])
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_descendant(root, "title") {
        None => panic()
        Some(t) =>
          assert_true(
            @xml.element_is(t, "title", @xml.DC_NS),
            msg="祖先绑定的 dc 前缀在后代仍有效",
          )
      }
  }
}

///|
/// 未声明命名空间的历史语料保持兼容：URI 为空时按 local name 命中。
test "命名空间：严格入口不混用无命名空间，兼容入口仍可回退" {
  let xml = "<metadata><title>兼容</title></metadata>"
  match @xml.parse_document(xml) {
    Err(_) => panic()
    Ok(root) =>
      match @xml.find_child(root, "title") {
        None => panic()
        Some(t) => {
          assert_true(
            !@xml.element_is(t, "title", @xml.DC_NS),
            msg="严格入口不应把无命名空间 title 当成 dc:title",
          )
          assert_true(
            @xml.element_is_legacy(t, "title", @xml.DC_NS),
            msg="兼容入口按 local name 命中",
          )
        }
      }
  }
}

// ---------------- 复审 58 组：X5/X6/X7/X8/X9 回归 ----------------

///|
fn attr_or_dash(el : @xml.Element, name : String) -> String {
  match @xml.get_attr(el, name) {
    Some(v) => v
    None => "<无>"
  }
}

///|
/// X5：内部实体的替换文本必须**作为标记重新解析**（XML 1.0 §4.4.5）。
/// 旧实现把 `<!ENTITY e "<strong>hi</strong>">` 展开成可见字符串，
/// 得到"strong hi"文本、DOM 零子元素。
test "X5 实体替换文本按标记重新解析为元素" {
  let xml = "<!DOCTYPE a [<!ENTITY e \"<strong>hi</strong>\">]><a>&e;</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(kids.length() == 1, msg="应得到 1 个元素子节点")
      assert_true(
        kids[0].tag == "strong",
        msg="替换文本里的标签成为元素",
      )
      assert_true(
        @xml.text_content(kids[0]) == "hi",
        msg="元素文本：" + @xml.text_content(kids[0]),
      )
      assert_true(
        @xml.text_content(root) == "hi",
        msg="可见文本：" + @xml.text_content(root),
      )
    }
  }
}

///|
/// X5：实体值里的字面换行属于替换文本的一部分，不能提前折成空格。
test "X5 实体替换文本保留字面换行" {
  let xml = "<!DOCTYPE a [<!ENTITY e \"l1\nl2\">]><a>&e;</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "l1\nl2",
        msg="换行应保留：" + @xml.text_content(root),
      )
  }
}

///|
/// X5：DTD 里的处理指令必须整段跳过。旧实现只按字面扫描 `<!ENTITY`，
/// `<?pi <!ENTITY t "WRONG"> ?>` 里的内容会冒充声明，把 RIGHT 改成 WRONG。
test "X5 DTD 处理指令里的字面声明不生效" {
  let xml = @util.join_nl([
    "<!DOCTYPE a [", "  <?pi <!ENTITY t \"WRONG\"> ?>", "  <!ENTITY t \"RIGHT\">",
    "]><a>&t;</a>",
  ])
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "RIGHT",
        msg="PI 内容不得冒充声明：" + @xml.text_content(root),
      )
  }
}

///|
/// X6：XML 1.0 §2.11 行尾归一 + §3.3.3 属性值归一。
/// 旧实现让 Windows CRLF 在属性里变成两个空格、在正文里留下 CR。
test "X6 CRLF 行尾在正文与属性值里都归一成一个 LF / 空格" {
  match @xml.parse_document("<a k=\"x\r\ny\">l1\r\nl2</a>") {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) => {
      assert_true(
        !@util.contains(@xml.text_content(root), "\r"),
        msg="正文不应残留 CR：" + @xml.text_content(root),
      )
      assert_true(
        @xml.text_content(root) == "l1\nl2",
        msg="正文 CRLF -> 单个 LF：" + @xml.text_content(root),
      )
      assert_true(
        @xml.get_attr(root, "k") == Some("x y"),
        msg="属性 CRLF -> 单个空格：" + attr_or_dash(root, "k"),
      )
    }
  }
}

///|
/// X6：内部 ATTLIST 声明的默认属性必须出现在 DOM 上（§3.3.3）。
test "X6 ATTLIST 默认属性出现在 DOM" {
  let xml = "<!DOCTYPE a [<!ATTLIST a k CDATA \"dv\">]><a>x</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) =>
      assert_true(
        @xml.get_attr(root, "k") == Some("dv"),
        msg="默认属性应补上：值=" + attr_or_dash(root, "k"),
      )
  }
}

///|
/// X6：NMTOKENS 等非 CDATA 类型要去掉首尾空白并折叠连续空白（§3.3.3），
/// CDATA 类型不折叠。声明值与显式值都要归一。
test "X6 非 CDATA 属性值按类型折叠空白" {
  let decl = "<!DOCTYPE a [<!ATTLIST a k NMTOKENS #IMPLIED c CDATA #IMPLIED>]>"
  let given = "<a k=\" a   b \" c=\" a   b \"/>"
  match @xml.parse_document(decl + given) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) => {
      assert_true(
        @xml.get_attr(root, "k") == Some("a b"),
        msg="NMTOKENS 归一：值=" + attr_or_dash(root, "k"),
      )
      assert_true(
        @xml.get_attr(root, "c") == Some(" a   b "),
        msg="CDATA 不折叠：值=" + attr_or_dash(root, "c"),
      )
    }
  }
}

///|
/// X7：strict 入口必须拒绝下列非良构输入（旧实现全部按成功返回）。
test "X7 strict 拒绝非良构输入" {
  let cases : Array[(String, String)] = [
    ("<1a/>", "数字开头元素名"),
    ("<a 1b=\"x\"/>", "属性名数字开头"),
    ("< a/>", "标签后空格"),
    ("<a b=\"1\"c=\"2\"/>", "相邻属性无空白"),
    ("<a/><!DOCTYPE a []>", "根后 DOCTYPE"),
    ("<a><?xml version=\"1.0\"?></a>", "正文 XML 声明"),
    ("<a><!-- x -- y --></a>", "注释内 --"),
    ("<a>]]></a>", "正文裸 ]]>"),
    ("<a></ a>", "结束标签前空格"),
  ]
  for c in cases {
    assert_true(!doc_ok(c.0), msg="strict 应拒绝（" + c.1 + "）：" + c.0)
  }
  // 控制字符：U+0001 不在 XML Char 产生式里。
  let ctrl = @util.char_to_string(
    match @util.codepoint_to_char(1) {
      Some(c) => c
      None => '?'
    },
  )
  assert_true(
    !doc_ok("<a>" + ctrl + "</a>"),
    msg="strict 应拒绝控制字符",
  )
  // 越界数字引用必须报错，不能在 Int32 里回绕成合法字母。
  assert_true(
    !doc_ok("<a>&#xFFFFFFFFF;</a>"),
    msg="越界数字引用应报错",
  )
}

///|
/// X8：命名空间良构性——未绑定前缀、重绑保留前缀、同一展开名重复属性。
test "X8 strict 拒绝命名空间非良构用法" {
  let cases : Array[(String, String)] = [
    ("<p:x/>", "未绑定前缀"),
    ("<a xmlns:xml=\"urn:x\"/>", "重绑 xml 前缀"),
    ("<a xmlns:p=\"\" />", "空串取消前缀绑定"),
    (
      "<a xmlns:p=\"u\" p:k=\"1\" xmlns:q=\"u\" q:k=\"2\"/>", "展开名重复属性",
    ),
  ]
  for c in cases {
    assert_true(!doc_ok(c.0), msg="strict 应拒绝（" + c.1 + "）：" + c.0)
    assert_true(
      doc_ok_lenient(c.0),
      msg="lenient 应恢复（" + c.1 + "）：" + doc_err_text(c.0),
    )
  }
  // 合法绑定不受影响。
  assert_true(
    doc_ok("<a xmlns:p=\"u\" p:k=\"1\" p:j=\"2\"/>"),
    msg="同前缀不同 local 不冲突：" +
      doc_err_text("<a xmlns:p=\"u\" p:k=\"1\" p:j=\"2\"/>"),
  )
  assert_true(
    doc_ok("<a xml:lang=\"zh\"/>"),
    msg="xml 前缀隐式绑定：" + doc_err_text("<a xml:lang=\"zh\"/>"),
  )
}

///|
/// X9：Name 产生式没有长度上限，36 个字符的实体名不能被截断。
test "X9 长实体名不截断" {
  let name = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let xml = "<!DOCTYPE a [<!ENTITY " + name + " \"V\">]><a>&" + name + ";</a>"
  match @xml.parse_document(xml) {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "V",
        msg="长实体名应正常展开：" + @xml.text_content(root),
      )
  }
}

///|
/// X5：处理指令要作为节点保留，宿主才能按 `<?pagebreak?>` 一类指令定位；
/// PI 的 data 不是可见正文，不进入 text_content。
test "X5 处理指令保留为可查询节点" {
  match @xml.parse_document("<a><?pagebreak p12?>t</a>") {
    Err(e) => assert_true(false, msg="应解析成功：" + e)
    Ok(root) => {
      let mut pi_count = 0
      let mut pi_target = ""
      let mut pi_data = ""
      for c in root.children {
        match c {
          @xml.EPi(t, d) => {
            pi_count = pi_count + 1
            pi_target = t
            pi_data = d
          }
          _ => ()
        }
      }
      assert_true(pi_count == 1, msg="应保留 1 个 PI 节点")
      assert_true(pi_target == "pagebreak", msg="PI target：" + pi_target)
      assert_true(pi_data == "p12", msg="PI data：" + pi_data)
      assert_true(
        @xml.text_content(root) == "t",
        msg="PI data 不算可见文本：" + @xml.text_content(root),
      )
    }
  }
}

///|
/// B14：声明 XHTML 1.1 DTD 的 EPUB 2 文档里，`&eacute;` / `&copy;` 合法。
///
/// 旧实现只认 5 个 XML 预定义实体，这些字符留在正文里成了字面 `&eacute;`，
/// 而整本书是通过 EPUBCheck 的。
test "B14 XHTML DTD 声明的命名实体解析为字符" {
  let src = @util.join_nl([
    "<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">",
    "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Caf&eacute;</title></head>",
    "<body><p>Caf&eacute; &copy; 2008 &mdash; &hellip;</p>", "<p title=\"R&eacute;sum&eacute;\">属性里同样要解码</p></body></html>",
  ])
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(_) => panic()
    Ok(root) => {
      let all = @xml.text_content(root)
      assert_true(
        @util.contains(all, "Café"),
        msg="正文实体解码：" + all,
      )
      assert_true(@util.contains(all, "©"), msg="版权符号")
      assert_true(@util.contains(all, "—"), msg="mdash")
      assert_true(@util.contains(all, "…"), msg="hellip")
      assert_true(
        !@util.contains(all, "&eacute;"),
        msg="不应留下字面实体",
      )
      let ps = @xml.descendants(root)
      let mut attr_ok = false
      for p in ps {
        match @xml.attr_ci(p, "title") {
          Some(v) => if @util.contains(v, "Résumé") { attr_ok = true }
          None => ()
        }
      }
      assert_true(attr_ok, msg="属性值内的命名实体同样解码")
    }
  }
}

///|
/// B14 的边界：没有声明 XHTML DTD 的文档里，`&eacute;` 仍是未定义实体。
test "B14 未声明 XHTML DTD 时仍按未定义实体处理" {
  let src = @util.join_nl([
    "<?xml version=\"1.0\"?>", "<html><body><p>Caf&eacute;</p></body></html>",
  ])
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) =>
      assert_true(
        @util.contains(e, "eacute") || @util.contains(e, "未定义"),
        msg="strict 应报未定义实体：" + e,
      )
    Ok(_) => panic()
  }
}

///|
/// X1：预定义实体经一般实体间接引用，展开出来的是**字符**，不能当标记重解析。
/// 与 Expat 对照：`<!ENTITY compare "&lt;">` 在正文和属性里都得到 `1 < 2`。
test "X1 间接引用预定义实体给出字符而不是标记" {
  let src = "<!DOCTYPE x [<!ENTITY compare \"&lt;\">]><x><p a=\"1 &compare; 2\">1 &compare; 2</p></x>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X1 不应拒绝：" + e)
    Ok(root) => {
      let ps = @xml.child_elements(root)
      assert_true(ps.length() == 1, msg="一个 p")
      let p = ps[0]
      assert_true(@xml.text_content(p) == "1 < 2", msg="正文")
      match @xml.get_attr(p, "a") {
        Some(v) => assert_true(v == "1 < 2", msg="属性：" + v)
        None => assert_true(false, msg="属性丢了")
      }
    }
  }
}

///|
/// X01：属性值里**直接**的字符引用给字符数据，不是 WFC 禁止的标记。
/// 与 Expat 对照：`a="1 &#60; 2"` 合法，得到字面小于号。
test "X01 属性值里的直接数字字符引用给出字面小于号" {
  let src = "<x a=\"1 &#60; 2\"/>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X01 不应拒绝：" + e)
    Ok(root) =>
      match @xml.get_attr(root, "a") {
        Some(v) => assert_true(v == "1 < 2", msg="属性值：" + v)
        None => assert_true(false, msg="属性丢了")
      }
  }
  // 实体值里的 `&#60;` 在 §4.5 声明期展开为字面 '<'，经一般实体引入属性值
  // 违反 WFC「No < in Attribute Values」——Expat 同样拒绝（XML-02）。
  let indirect = "<!DOCTYPE x [<!ENTITY cmp \"&#60;\">]><x a=\"1 &cmp; 2\"/>"
  match @xml.parse_document_with(indirect, @xml.strict_options()) {
    Err(e) =>
      assert_true(@util.contains(e, "WFC"), msg="strict 应报 WFC：" + e)
    Ok(_) => assert_true(false, msg="实体内 &#60; 引入属性必须拒绝")
  }
  // lenient 降级可用：仍给出字符数据。
  match @xml.parse_document_lenient(indirect) {
    Ok(root) =>
      assert_true(
        @xml.get_attr(root, "a") == Some("1 < 2"),
        msg="lenient 应恢复为字符",
      )
    Err(e) => assert_true(false, msg="lenient 不应拒绝：" + e)
  }
  // 对照：`&lt;` 是一般实体引用，展开为字符数据，strict 也合法（X1）。
  match
    @xml.parse_document_with(
      "<!DOCTYPE x [<!ENTITY cmp \"&lt;\">]><x a=\"1 &cmp; 2\"/>",
      @xml.strict_options(),
    ) {
    Ok(root) =>
      assert_true(@xml.get_attr(root, "a") == Some("1 < 2"), msg="&lt; 合法")
    Err(e) =>
      assert_true(false, msg="&lt; 经实体引入属性不应拒绝：" + e)
  }
  // 替换文本里的字面 '<' 仍违反 WFC。
  let bad = "<!DOCTYPE x [<!ENTITY cmp \"<\">]><x a=\"&cmp;\"/>"
  match @xml.parse_document_with(bad, @xml.strict_options()) {
    Err(e) => assert_true(@util.contains(e, "WFC"), msg=e)
    Ok(_) => assert_true(false, msg="字面 '<' 仍必须拒绝")
  }
}

///|
/// X5：内部实体替换文本里的数字引用先变成字符，再按标记解析。
test "X5 实体值里的数字引用生成真正的元素" {
  let src = "<!DOCTYPE x [<!ENTITY b \"&#60;strong&#62;Bold&#60;/strong&#62;\">]><x>&b;</x>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X5 不应拒绝：" + e)
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(kids.length() == 1, msg="strong 元素")
      assert_true(@xml.tag_is(kids[0], "strong"), msg="标签名")
      assert_true(@xml.text_content(kids[0]) == "Bold", msg="文字")
    }
  }
}

///|
/// X6：一般实体替换文本里的字面换行按 §3.3.3 折成空格；数字引用不折。
test "X6 实体替换文本里的字面换行按属性规则归一" {
  let src = "<!DOCTYPE x [<!ENTITY nl \"one\ntwo\">]><x a=\"&nl;\"/>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X6 不应拒绝：" + e)
    Ok(root) =>
      match @xml.get_attr(root, "a") {
        Some(v) => assert_true(v == "one two", msg="属性值：" + v)
        None => assert_true(false, msg="属性丢了")
      }
  }
}

///|
/// B14：声明了 XHTML DTD 时词表里的 `lt` 也是预定义实体，
/// 不能因为词表把它当成一般实体就按标记重解析。
test "B14 XHTML DTD 下的 &lt; 只给字符" {
  let src = "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\"><html><body><p>1 &lt; 2</p></body></html>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="B14 不应拒绝：" + e)
    Ok(root) => {
      let ps = @xml.descendants(root)
      let mut found = false
      for p in ps {
        if @xml.tag_is(p, "p") && @xml.text_content(p) == "1 < 2" {
          found = true
        }
      }
      assert_true(found, msg="比较式应是可读正文")
    }
  }
}

///|
/// X7：XMLDecl 有严格产生式。`<?xml?>` 这类写法 EPUBCheck 报 FATAL，
/// strict 模式不能因为「跳过到 ?>」就算通过。
test "X7 缺 version 的 XML 声明被 strict 拒绝" {
  for
    src in [
      "<?xml?><x/>", "<?xml encoding=\"utf-8\"?><x/>", "<?xml version=\"2.0\"?><x/>",
    ] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(e) => assert_true(@util.contains(e, "version"), msg=e)
      Ok(_) => assert_true(false, msg="不应接受：" + src)
    }
  }
  match
    @xml.parse_document_with(
      "<?xml version=\"1.0\"?><x/>",
      @xml.strict_options(),
    ) {
    Ok(_) => ()
    Err(e) => assert_true(false, msg=e)
  }
}

///|
/// X7：doctypedecl 必须有 S Name；`<!DOCTYPE>` 不是合法声明。
test "X7 空 DOCTYPE 被 strict 拒绝" {
  match @xml.parse_document_with("<!DOCTYPE><x/>", @xml.strict_options()) {
    Err(e) => assert_true(@util.contains(e, "DOCTYPE"), msg=e)
    Ok(_) => assert_true(false, msg="空 DOCTYPE 不应通过")
  }
}

///|
/// X8：QName 的前缀与局部名都必须是 NCName。
test "X8 strict 拒绝空前缀与数字开头的局部名" {
  for src in ["<:p/>", "<q:2thing xmlns:q=\"urn:x\"/>"] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(e) => assert_true(@util.contains(e, "NCName"), msg=e)
      Ok(_) => assert_true(false, msg="不应接受：" + src)
    }
  }
}

///|
/// X4：正文/nav/NCX 共用的 strict-first 入口要保留降级诊断。
test "X4 strict 成功无诊断，宽松恢复带回原诊断" {
  let good = "<?xml version=\"1.0\"?><x><p>ok</p></x>"
  match @xml.parse_document_strict_first(good) {
    (Ok(_), None) => ()
    _ => assert_true(false, msg="合法文档不应降级")
  }
  // 缺 version 的 XML 声明：strict 拒，lenient 收，诊断必须带回。
  let dirty = "<?xml?><x><p>ok</p></x>"
  match @xml.parse_document_strict_first(dirty) {
    (Ok(_), Some(e)) => assert_true(@util.contains(e, "version"), msg=e)
    _ => assert_true(false, msg="应宽松恢复并保留诊断")
  }
}

///|
/// X5：根元素前后的 PI 不再被丢弃。
test "X5 文档级处理指令按序保留" {
  let src = "<?before one?><x><?inside two?></x><?after three?>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) => {
      let names : Array[String] = []
      for n in root.children {
        match n {
          EPi(t, _) => names.push(t)
          _ => ()
        }
      }
      assert_true(names.length() == 3, msg="三个 PI")
      assert_true(names[0] == "before", msg="prolog PI")
      assert_true(names[1] == "inside", msg="元素内 PI")
      assert_true(names[2] == "after", msg="epilog PI")
    }
  }
}

///|
/// X02：一般实体的替换文本按词法上下文展开。属性里的 `&quot;` 仍是引号，
/// CDATA 里的字面实体引用保持原样，不能被提前展开。
test "X02 实体替换文本保留属性与 CDATA 边界" {
  let src = "<!DOCTYPE x [<!ENTITY e \"<p a='&quot;v&quot;'>ok<![CDATA[&raw;]]></p>\">]><x>&e;</x>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X02 不应拒绝：" + e)
    Ok(root) => {
      let ps = @xml.child_elements(root)
      assert_true(ps.length() == 1, msg="一个 p")
      let p = ps[0]
      match @xml.get_attr(p, "a") {
        Some(v) => assert_true(v == "\"v\"", msg="属性值：" + v)
        None => assert_true(false, msg="属性丢了")
      }
      assert_true(@xml.text_content(p) == "ok&raw;", msg="CDATA 字面引用")
    }
  }
}

///|
/// X03：XMLDecl 按产生式校验——standalone 可以直接跟在 version 后，
/// 但伪属性之间必须有空白，encoding 必须符合 EncName。
test "X03 XMLDecl 的独立可选字段与 EncName" {
  match
    @xml.parse_document_with(
      "<?xml version=\"1.0\" standalone=\"yes\"?><x/>",
      @xml.strict_options(),
    ) {
    Ok(_) => ()
    Err(e) => assert_true(false, msg="合法 standalone 声明：" + e)
  }
  for
    src in [
      "<?xml version=\"1.0\"standalone=\"yes\"?><x/>", "<?xml version=\"1.0\" encoding=\"1bad\"?><x/>",
    ] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(_) => ()
      Ok(_) => assert_true(false, msg="非法 XMLDecl 不应通过：" + src)
    }
  }
}

///|
/// X04：实体替换文本里的数字 TAB 在属性引用处归一成空格；
/// 源文档直接写的 `&#9;` 保留 TAB（与 Expat 一致）。
test "X04 数字 TAB 按引用来源归一化" {
  let via = "<!DOCTYPE x [<!ENTITY t \"&#9;\">]><x a=\"[&t;]\"/>"
  let direct = "<x a=\"[&#9;]\"/>"
  match @xml.parse_document_with(via, @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) =>
      match @xml.get_attr(root, "a") {
        Some(v) => assert_true(v == "[ ]", msg="实体来源：" + v)
        None => assert_true(false, msg="属性丢了")
      }
  }
  match @xml.parse_document_with(direct, @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) =>
      match @xml.get_attr(root, "a") {
        Some(v) => assert_true(v == "[\t]", msg="直接来源：" + v)
        None => assert_true(false, msg="属性丢了")
      }
  }
}

///|
/// X05：参数实体替换文本构造时先处理字符引用，由 `&#60;` 拼出的
/// 一般实体声明必须被识别。
test "X05 参数实体替换文本中的数字引用生成声明" {
  let src = "<!DOCTYPE x [<!ENTITY % defs \"&#60;!ENTITY t 'Moon'&#62;\">%defs;]><x>&t;</x>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg="X05 不应拒绝：" + e)
    Ok(root) =>
      assert_true(@xml.text_content(root) == "Moon", msg="实体应被声明")
  }
}

///|
/// X06：同一属性重复 ATTLIST 时首次绑定生效，后续 NMTOKENS 不能覆盖。
test "X06 ATTLIST 首次绑定生效" {
  let src = "<!DOCTYPE x [<!ATTLIST x a CDATA \" a   b \"><!ATTLIST x a NMTOKENS \"z\">]><x/>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) =>
      match @xml.get_attr(root, "a") {
        Some(v) => assert_true(v == " a   b ", msg="默认值：" + v)
        None => assert_true(false, msg="属性丢了")
      }
  }
}

///|
/// X07：PITarget 必须是合法 Name，且保留名 xml 不能当普通目标。
test "X07 strict 拒绝非法处理指令目标" {
  for src in ["<x><?1abc d?></x>", "<x><? d?></x>", "<x><?xml d?></x>"] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(_) => ()
      Ok(_) => assert_true(false, msg="非法 PI 目标不应通过：" + src)
    }
  }
  match @xml.parse_document_with("<x><?ok d?></x>", @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(_) => ()
  }
}

///|
/// X08：NameChar 使用 XML 1.0 的精确范围，U+0080 不是名称续字符。
test "X08 strict 拒绝 U+0080 名称字符" {
  let src = "<x a\u{80}=\"1\"/>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(_) => ()
    Ok(_) => assert_true(false, msg="U+0080 不应是 NameChar")
  }
}

///|
/// X09：命名空间声明逐字匹配大小写，XMLNS:p 不能绑定前缀。
test "X09 XMLNS 大写不算命名空间声明" {
  let src = "<x XMLNS:p=\"urn:x\"><p:y/></x>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(@util.contains(e, "未绑定"), msg=e)
    Ok(_) => assert_true(false, msg="未绑定前缀不应通过")
  }
}

///|
/// X10：DOCTYPE 头按产生式核验；未引用的内部实体也要检查字符引用。
test "X10 DOCTYPE 头与实体值字符引用" {
  for
    src in [
      "<!DOCTYPE x SYSTEM><x/>", "<!DOCTYPE x PUBLIC \"a\"><x/>", "<!DOCTYPE x [<!ENTITY unused \"&#0;\">]><x/>",
    ] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(_) => ()
      Ok(_) => assert_true(false, msg="非法 DOCTYPE 不应通过：" + src)
    }
  }
}

///|
/// X11：ATTLIST 默认值遵守 AttValue 文法，解码错误在 strict 上报。
test "X11 ATTLIST 默认值不得含裸尖括号或非法引用" {
  for
    src in [
      "<!DOCTYPE x [<!ATTLIST x a CDATA \"<\">]><x/>", "<!DOCTYPE x [<!ATTLIST x a CDATA \"&nope;\">]><x/>",
    ] {
    match @xml.parse_document_with(src, @xml.strict_options()) {
      Err(_) => ()
      Ok(_) => assert_true(false, msg="非法默认值不应通过：" + src)
    }
  }
}

///|
/// X12：实体展开有全局预算。超限返回可区分错误，而不是无界分配。
test "X12 实体展开预算耗尽返回错误" {
  let chars : Array[Char] = []
  let mut i = 0
  while i < 4194306 {
    chars.push('a')
    i = i + 1
  }
  let big = @util.from_chars(chars)
  let src = "<!DOCTYPE x [<!ENTITY big \"" + big + "\">]><x a=\"&big;\"/>"
  match @xml.parse_document_with(src, @xml.strict_options()) {
    Err(e) => assert_true(@util.contains(e, "预算"), msg=e)
    Ok(_) => assert_true(false, msg="超限实体不应成功")
  }
}

///|
/// XML-07：元素/属性名大小写敏感；无命名空间元素不能冒充带 URI 的词汇；
/// `xml:id` 与 `id` 是两个不同属性，但可通过独立访问器查询。
test "XML-07 名称大小写敏感、命名空间身份与 xml:id 访问器" {
  match
    @xml.parse_document(
      "<r xmlns:dc=\"http://purl.org/dc/elements/1.1/\" id=\"plain\" xml:id=\"xmlonly\" LANG=\"en\"><dc:title>dc</dc:title><title>plain</title><P>up</P></r>",
    ) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) => {
      let kids = @xml.child_elements(root)
      assert_true(!@xml.tag_is(kids[2], "p"), msg="P 不应命中 p")
      assert_true(
        @xml.tag_is_forgiving(kids[2], "p"),
        msg="兼容入口仍可回退",
      )
      assert_true(
        !@xml.element_is(kids[1], "title", @xml.DC_NS),
        msg="无命名空间 title 不应命中 DC_NS",
      )
      assert_true(
        @xml.element_is_legacy(kids[1], "title", @xml.DC_NS),
        msg="兼容入口保留无命名空间历史语料",
      )
      assert_true(
        opt_none_str(@xml.attr_ci(root, "lang")),
        msg="LANG 不应命中 lang",
      )
      assert_true(
        opt_str_eq(@xml.attr_ci_forgiving(root, "lang"), "en"),
        msg="兼容入口保留大写属性回退",
      )
      assert_true(
        opt_str_eq(@xml.xml_id(root), "xmlonly"),
        msg="xml:id 独立可读",
      )
      match @xml.find_by_xml_id(root, "xmlonly") {
        Some(found) =>
          assert_true(found.tag == "r", msg="xml:id 查找命中根")
        None => assert_true(false, msg="xml:id 查找不应落空")
      }
      match @xml.find_by_id(root, "xmlonly") {
        Some(_) => assert_true(false, msg="find_by_id 不应混用 xml:id")
        None => ()
      }
    }
  }
}

///|
/// S1：lenient 在实体声明值里展开 `%name;` 时必须扣 EXPANSION_BUDGET。
/// 输入只有几百字节，旧的「引用期才扣费」实现会在声明期分配百 MB 字符串。
test "S1 参数实体声明期展开受预算约束" {
  let mut decls = "<!DOCTYPE x [<!ENTITY % p0 \"aaaaaaaaaa\">"
  let mut level = 0
  while level < 7 {
    let mut refs = ""
    let mut r = 0
    while r < 10 {
      refs = refs + "%p" + level.to_string() + ";"
      r = r + 1
    }
    decls = decls +
      "<!ENTITY % p" +
      (level + 1).to_string() +
      " \"" +
      refs +
      "\">"
    level = level + 1
  }
  let src = decls + "]><x/>"
  match @xml.parse_document_with(src, @xml.lenient_options()) {
    Err(e) => assert_true(@util.contains(e, "预算"), msg=e)
    Ok(_) => assert_true(false, msg="声明期放大不应绕过展开预算")
  }
}

///|
/// P1：章节正文带 XML 声明时，宽松兜底不能因为包装片段而被「声明必须在
/// 文档开头」的检查挡掉。
test "P1 parse_fragment 剥离前置 XML 声明" {
  let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><p>正文</p>"
  match @xml.parse_fragment(text, @xml.strict_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "正文",
        msg=@xml.text_content(root),
      )
  }
  match @xml.parse_fragment(text, @xml.lenient_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(root) =>
      assert_true(
        @xml.text_content(root) == "正文",
        msg=@xml.text_content(root),
      )
  }
}

///|
/// XML 1.0 §3.2 内部 DTD 子集语法：ELEMENT 内容模型（EMPTY / ANY / Mixed /
/// children）、NOTATION 外部标识符与 ATTLIST 完整属性类型都按产生式接受。
test "DTD 内部子集：合法标记声明通过 strict 语法核验" {
  let src = "<!DOCTYPE doc [" +
    "<!ELEMENT doc (#PCDATA|p|em)*>" +
    "<!ELEMENT p (em|span)+>" +
    "<!ELEMENT span EMPTY>" +
    "<!ELEMENT any ANY>" +
    "<!ELEMENT mix (#PCDATA)>" +
    "<!ELEMENT mix2 (#PCDATA)*>" +
    "<!ELEMENT seq (a,b?,c*,(d|e)+)>" +
    "<!ATTLIST doc id ID #IMPLIED class CDATA \"x\" " +
    "lang NOTATION (zh|en) #IMPLIED mode (a|b) \"a\" " +
    "fixed CDATA #FIXED \"v\" req CDATA #REQUIRED empty CDATA #IMPLIED>" +
    "<!NOTATION gif SYSTEM \"image/gif\">" +
    "<!NOTATION jpg PUBLIC \"-//X//Y//EN\">" +
    "<!NOTATION png PUBLIC \"-//X//Y//EN\" \"image/png\">" +
    "]><doc/>"
  assert_true(doc_ok(src), msg=doc_err_text(src))
}

///|
/// 不合 XML 1.0 标记声明产生式的内部子集：strict 必须判非良构。
test "DTD 内部子集：ELEMENT / NOTATION / ATTLIST 非法语法 strict 报错" {
  let bad : Array[String] = [
    "<!DOCTYPE x [<!ELEMENT x>]><x/>", "<!DOCTYPE x [<!ELEMENT x EMPTYX>]><x/>",
    "<!DOCTYPE x [<!ELEMENT x (#PCDATA|a)>]><x/>", "<!DOCTYPE x [<!ELEMENT x (a|b,c)>]><x/>",
    "<!DOCTYPE x [<!ELEMENT x (a b)>]><x/>", "<!DOCTYPE x [<!ELEMENT x ()>]><x/>",
    "<!DOCTYPE x [<!ELEMENT x (a|)>]><x/>", "<!DOCTYPE x [<!ELEMENT x (#PCDATA|)>]><x/>",
    "<!DOCTYPE x [<!ELEMENT x (a)**>]><x/>", "<!DOCTYPE x [<!ELEMENT x (a,b>]><x/>",
    "<!DOCTYPE x [<!NOTATION gif>]><x/>", "<!DOCTYPE x [<!NOTATION gif SYSTEM>]><x/>",
    "<!DOCTYPE x [<!NOTATION gif SYSTEM \"image/gif\" extra>]><x/>", "<!DOCTYPE x [<!NOTATION gif PUBLIC \"bad[pubid]\" \"image/gif\">]><x/>",
    "<!DOCTYPE x [<!NOTATION gif PUBLIC \"id\"\"sys\">]><x/>", "<!DOCTYPE x [<!NOTATION gif SYSTEM\"image/gif\">]><x/>",
    "<!DOCTYPE x [<!ATTLIST x a NOTATION gif #IMPLIED>]><x/>", "<!DOCTYPE x [<!ATTLIST x a NOTATION (a|) #IMPLIED>]><x/>",
    "<!DOCTYPE x [<!ATTLIST x a (a||b) \"a\">]><x/>", "<!DOCTYPE x [<!ATTLIST x a CDATA #FIXED\"v\">]><x/>",
    "<!DOCTYPE x [<!ATTLIST x a CDATA #BOGUS>]><x/>", "<!DOCTYPE x [<!ATTLIST x a FOO #IMPLIED>]><x/>",
    "<!DOCTYPE x [<!ATTLIST x a CDATA \"v\"b CDATA #IMPLIED>]><x/>", "<!DOCTYPE x [<!ATTLIST x a CDATA>]><x/>",
    "<!DOCTYPE x PUBLIC \"bad[pubid]\" \"sys\"><x/>", "<!DOCTYPE x SYSTEM \"sys\" junk><x/>",
    "<!DOCTYPE x PUBLIC \"id\"><x/>",
  ]
  for src in bad {
    let e = doc_err_text(src)
    assert_true(
      e.length() > 0,
      msg="非法标记声明不应通过 strict：" + src,
    )
  }
  // 诊断要指出具体声明类别，而不是笼统的「格式错误」。
  assert_true(
    doc_err_text("<!DOCTYPE x [<!ELEMENT x (a|b,c)>]><x/>").contains(
      "内容模型",
    ),
    msg="ELEMENT 诊断",
  )
  assert_true(
    doc_err_text("<!DOCTYPE x [<!NOTATION gif SYSTEM>]><x/>").contains(
      "NOTATION",
    ),
    msg="NOTATION 诊断",
  )
  assert_true(
    doc_err_text("<!DOCTYPE x [<!ATTLIST x a (a||b) \"a\">]><x/>").contains(
      "枚举属性类型",
    ),
    msg="ATTLIST 诊断",
  )
}

///|
/// lenient 对不合文法的 ELEMENT / NOTATION / ATTLIST 仍按脏输入恢复：
/// 声明本身跳过，不阻断阅读，也不把语法错误声明里的半截 ATTLIST 默认属性
/// 带进 DOM。
test "DTD 内部子集：非法标记声明 lenient 跳过恢复" {
  let src = "<!DOCTYPE x [" +
    "<!ELEMENT x (a|b,c)>" +
    "<!NOTATION bad SYSTEM>" +
    "<!ATTLIST x good CDATA \"v\" bad FOO #IMPLIED>" +
    "]><x/>"
  assert_true(
    doc_err_text(src).length() > 0,
    msg="strict 应拒绝非法声明",
  )
  assert_true(
    doc_ok_lenient(src),
    msg="lenient 应恢复：" + doc_err_text_lenient(src),
  )
  match @xml.parse_document_with(src, @xml.lenient_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(el) =>
      assert_true(
        el.attrs.length() == 0,
        msg="语法错误的 ATTLIST 不应留下半条默认属性",
      )
  }
  // 合法 ATTLIST 在 lenient 下仍要生效。
  let good = "<!DOCTYPE x [<!ATTLIST x a CDATA \"v\">]><x/>"
  match @xml.parse_document_with(good, @xml.lenient_options()) {
    Err(e) => assert_true(false, msg=e)
    Ok(el) =>
      assert_true(
        el.attrs.length() == 1 && el.attrs[0].1 == "v",
        msg="合法 ATTLIST 默认属性应保留",
      )
  }
}
