///|
/// 规则包单元测试（黑盒：一律经 @rules 公开 API）。
/// rules 曾 1144 行零测试——而它正是 P0-1（断页路径）与 P1-1（空壳动作）
/// 的出事模块。这里覆盖加载、选择器、8 种动作与诊断函数的真实行为。

///|
fn rules(text : String) -> @rules.RuleSet {
  match @rules.load_rules(text) {
    Ok(r) => r
    Err(_) => panic()
  }
}

///|
fn doc(text : String) -> @xml.Element {
  match @xml.parse_document(text) {
    Ok(d) => d
    Err(_) => panic()
  }
}

///|
fn count(arr : Array[String]) -> Int32 {
  let mut n = 0
  for _x in arr {
    n = n + 1
  }
  n
}

// ---------- 加载与校验 ----------

///|
test "8 种动作类型被支持，未知类型报错带规则 id" {
  let types = @rules.supported_action_types()
  assert_true(
    types.length() == 8,
    msg="应有 8 种动作，实际 " + types.length().to_string(),
  )
  for
    want in [
      "remove", "hide", "set_style", "page_break_before", "page_break_after", "replace_text",
      "annotate", "redirect",
    ] {
    let mut found = false
    for t in types {
      if t == want {
        found = true
      }
    }
    assert_true(found, msg="缺少动作 " + want)
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"oops\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"teleport\"}}]}",
    ) {
    Ok(_) => panic()
    Err(e) =>
      assert_true(
        @util.contains(e, "oops") && @util.contains(e, "teleport"),
        msg="错误带 id 与类型：" + e,
      )
  }
}

///|
/// `id` 可省略（缺省用 `$.rules[i]`），但**显式重复必须拒绝**：
/// id 是命中统计与调试输出的键，重复会让两条规则的计数合并（U6）。
test "非法 selector 被拒绝，id 可省略但不可重复" {
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"s\",\"match\":{\"selector\":\"\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(_) => panic()
    Err(_) => assert_true(true, msg="空 selector 被拒绝")
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(_) => assert_true(true, msg="省略 id 可加载")
    Err(_) => panic()
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[" +
      "{\"id\":\"dup\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}}," +
      "{\"id\":\"dup\",\"match\":{\"selector\":\"div\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(set) =>
      fail(
        "重复 id 应被拒绝，实际加载了 " +
        set.rules.length().to_string() +
        " 条",
      )
    Err(e) =>
      if !@util.contains(e, "重复") || !@util.contains(e, "dup") {
        fail("错误信息应指出重复的 id，实际：" + e)
      }
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"  \",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}}]}",
    ) {
    Ok(_) => fail("空字符串 id 应被拒绝")
    Err(_) => ()
  }
}

// ---------- 选择器与 text_regex ----------

///|
test "字面量交替匹配：大小写无关、按 | 分段" {
  assert_true(
    @rules.matches_alternation("Please SUBSCRIBE now", "subscribe|订阅"),
    msg="大小写无关命中",
  )
  assert_true(
    @rules.matches_alternation("订阅 newsletter", "subscribe|订阅"),
    msg="中文分支命中",
  )
  assert_true(
    !@rules.matches_alternation("hello", "subscribe|订阅"),
    msg="不命中",
  )
  assert_true(@rules.matches_alternation("anything", ""), msg="空模式恒真")
}

///|
/// 通过 load_rules 验证（逗号列表由加载器拆分，parse_selector 只吃单条）。
test "加载器接受 class/id/属性/伪类/组合子与逗号列表" {
  for
    s in [
      "p", "#main", ".note", "div.promo", "a[href^='#fn']", "a[href$=pdf]", "p:first-child",
      ":root", "body > p", "div p", "p, h1",
    ] {
    let js = "{\"version\":1,\"rules\":[{\"id\":\"s\",\"match\":{\"selector\":\"" +
      s +
      "\"},\"action\":{\"type\":\"hide\"}}]}"
    match @rules.load_rules(js) {
      Ok(_) => ()
      Err(_) => panic()
    }
  }
}

///|
test "rule_matches 区分命中与 text_regex 过滤" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"t\",\"match\":{\"selector\":\"p\",\"text_regex\":\"订阅\"},\"action\":{\"type\":\"remove\"}}]}",
  )
  let d = doc(
    "<html><body><p>普通段落</p><p>欢迎订阅</p></body></html>",
  )
  let paras : Array[@xml.Element] = []
  for e in @xml.descendants(d) {
    if @xml.tag_is(e, "p") {
      paras.push(e)
    }
  }
  let mut hit = 0
  for p in paras {
    if @rules.rule_matches(set.rules[0], [
        @rules.NodePos::{ el: d, index: 0, siblings: 1, },
        @rules.NodePos::{ el: p, index: 0, siblings: 1, },
      ]) {
      hit = hit + 1
    }
  }
  assert_true(
    hit == 1,
    msg="只有含'订阅'的段落命中，实际 " + hit.to_string(),
  )
}

// ---------- 八种动作 ----------

///|
test "remove / hide / set_style 真正改写 DOM" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"r1\",\"match\":{\"selector\":\"div.promo\"},\"action\":{\"type\":\"remove\"}},{\"id\":\"r2\",\"match\":{\"selector\":\"p.hide\"},\"action\":{\"type\":\"hide\"}},{\"id\":\"r3\",\"match\":{\"selector\":\"h1\"},\"action\":{\"type\":\"set_style\",\"style\":{\"color\":\"red\"}}}]}",
  )
  let d = doc(
    "<html><body><div class=\"promo\">广告</div><p class=\"hide\">隐藏</p><h1>标题</h1></body></html>",
  )
  let ap = @rules.apply_rules(d, set)
  assert_true(count(ap.effects.removed) == 1, msg="移除 1 个")
  assert_true(count(ap.effects.hidden) == 1, msg="隐藏 1 个")
  let mut has_promo = false
  let mut hidden_style = ""
  let mut heading_style = ""
  for e in @xml.descendants(ap.doc) {
    if @xml.tag_is(e, "div") &&
      @util.contains(@xml.attr_or_empty(e, "class"), "promo") {
      has_promo = true
    }
    if @xml.tag_is(e, "p") &&
      @util.contains(@xml.attr_or_empty(e, "class"), "hide") {
      hidden_style = @xml.attr_or_empty(e, "style")
    }
    if @xml.tag_is(e, "h1") {
      heading_style = @xml.attr_or_empty(e, "style")
    }
  }
  assert_true(!has_promo, msg="promo 已从 DOM 移除")
  assert_true(
    @util.contains(hidden_style, "none"),
    msg="hide 写入 display:none",
  )
  assert_true(
    @util.contains(heading_style, "red"),
    msg="set_style 写入 color:red",
  )
}

///|
test "page_break_before / after 记录真实路径" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"b1\",\"match\":{\"selector\":\"p.a\"},\"action\":{\"type\":\"page_break_before\"}},{\"id\":\"b2\",\"match\":{\"selector\":\"p.b\"},\"action\":{\"type\":\"page_break_after\"}}]}",
  )
  let d = doc(
    "<html><body><p class=\"a\">A</p><p class=\"b\">B</p></body></html>",
  )
  let ap = @rules.apply_rules(d, set)
  assert_true(count(ap.effects.breaks_before) == 1, msg="1 个段前断页")
  assert_true(count(ap.effects.breaks_after) == 1, msg="1 个段后断页")
  assert_true(
    @util.contains(ap.effects.breaks_before[0], "/p[0]"),
    msg="路径含 body 前缀与元素序号：" + ap.effects.breaks_before[0],
  )
}

///|
test "replace_text 递归替换后代文本" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"rt\",\"match\":{\"selector\":\"div\"},\"action\":{\"type\":\"replace_text\",\"find\":\"ﬁ\",\"replace\":\"fi\"}}]}",
  )
  let d = doc("<html><body><div><p>ﬁle</p></div></body></html>")
  let ap = @rules.apply_rules(d, set)
  assert_true(
    @util.contains(@xml.text_content(ap.doc), "file"),
    msg="连字被替换",
  )
  assert_true(
    !@util.contains(@xml.text_content(ap.doc), "ﬁ"),
    msg="旧连字消失",
  )
}

///|
test "annotate / redirect 改写属性并写入 effects" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"an\",\"match\":{\"selector\":\"a[href^='#fn']\"},\"action\":{\"type\":\"annotate\",\"label\":\"脚注\"}},{\"id\":\"rd\",\"match\":{\"selector\":\"a[href^='http']\"},\"action\":{\"type\":\"redirect\",\"target\":\"external://\"}}]}",
  )
  let d = doc(
    "<html><body><a href=\"#fn1\">1</a><a href=\"http://x\">x</a></body></html>",
  )
  let ap = @rules.apply_rules(d, set)
  assert_true(ap.effects.annotations.length() == 1, msg="1 个注记")
  assert_true(ap.effects.redirects.length() == 1, msg="1 个重定向")
  let note = @rules.empty_effects()
  assert_true(count(note.fired) == 0, msg="空 effects 无命中")
}

///|
test "set_attr 覆盖同名属性、merge_style 合并样式" {
  let el = doc("<html><body><a href=\"old\" HREF=\"dup\">x</a></body></html>")
  let link = match @xml.find_descendant(el, "a") {
    Some(a) => a
    None => panic()
  }
  let changed = @rules.set_attr(link, "href", "new")
  assert_true(
    @xml.attr_ci(changed, "href") == Some("new"),
    msg="href 被覆盖",
  )
  let styled = @rules.merge_style(changed, "color", "blue")
  assert_true(
    @util.contains(@xml.attr_or_empty(styled, "style"), "color:blue"),
    msg="样式写入",
  )
}

// ---------- 诊断 ----------

///|
test "fired_count / unfired_rules 反映命中情况" {
  let set = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"yes\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"hide\"}},{\"id\":\"no\",\"match\":{\"selector\":\"table\"},\"action\":{\"type\":\"hide\"}}]}",
  )
  let d = doc("<html><body><p>x</p></body></html>")
  let ap = @rules.apply_rules(d, set)
  assert_true(
    @rules.fired_count(ap.effects, "yes") == 1,
    msg="yes 命中 1 次",
  )
  assert_true(@rules.fired_count(ap.effects, "no") == 0, msg="no 命中 0 次")
  let unfired = @rules.unfired_rules(set, ap.effects)
  assert_true(count(unfired) == 1, msg="1 条未命中")
  assert_true(unfired[0] == "no", msg="未命中的是 no")
}

// ---------- U1：选择器子集 ----------

///|
/// U1：`[role=note]`、`*`、含空格的引号属性值都必须能加载。
test "U1 属性选择器、通配符与含空格的引号值都能解析" {
  for
    sel in [
      "[role=note]", "*", "[role=\"a b\"]", "*[role=note]", "div > *", "p [role=note]",
      "[data-x='a b'] > span",
    ] {
    match @rules.parse_selector(sel) {
      Ok(_) => ()
      Err(_) => panic()
    }
  }
  // 通配符必须真的命中任意元素。
  match @rules.parse_selector("*") {
    Err(_) => panic()
    Ok(s) => {
      let d = doc("<html><body><p>x</p></body></html>")
      let rule = @rules.Rule::{
        id: "r",
        match_: @rules.RuleMatch::{
          selector: [s],
          text_regex: "",
          has_text_regex: false,
        },
        action: @rules.Hide,
      }
      assert_true(
        @rules.rule_matches(rule, [
          @rules.NodePos::{ el: d, index: 0, siblings: 1, },
        ]),
        msg="* 应命中根元素",
      )
    }
  }
}

///|
/// U1：尾部与重复的组合符必须报错，不能静默吞掉。
test "U1 尾部或重复的组合符被拒绝" {
  for bad in ["p >", "> p", "p >> q", "p > > q", "p >"] {
    match @rules.parse_selector(bad) {
      Ok(_) => panic()
      Err(_) => ()
    }
  }
  // 合法的组合符仍然可用。
  match @rules.parse_selector("div > p") {
    Ok(_) => ()
    Err(_) => panic()
  }
}

// ---------- U2：位置伪类 ----------

///|
/// U2：两个内容完全相同的兄弟 `p`，`:first-child` 只命中第一个，
/// `:last-child` 只命中第二个，`:root` 能命中根元素。
test "U2 :first-child / :last-child 按真实兄弟位置判定" {
  let d = doc("<html><body><p>同文</p><p>同文</p></body></html>")
  let body = match @xml.find_descendant(d, "body") {
    None => panic()
    Some(b) => b
  }
  let kids = @xml.child_elements(body)
  assert_true(kids.length() == 2, msg="两个 p")
  let first = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"f\",\"match\":{\"selector\":\"p:first-child\"},\"action\":{\"type\":\"hide\"}}]}",
  )
  let last = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"l\",\"match\":{\"selector\":\"p:last-child\"},\"action\":{\"type\":\"hide\"}}]}",
  )
  let root = rules(
    "{\"version\":1,\"rules\":[{\"id\":\"r\",\"match\":{\"selector\":\":root\"},\"action\":{\"type\":\"annotate\",\"label\":\"根\"}}]}",
  )
  let stack0 = [
    @rules.NodePos::{ el: d, index: 0, siblings: 1, },
    @rules.NodePos::{ el: body, index: 0, siblings: 1, },
    @rules.NodePos::{ el: kids[0], index: 0, siblings: 2, },
  ]
  let stack1 = [
    @rules.NodePos::{ el: d, index: 0, siblings: 1, },
    @rules.NodePos::{ el: body, index: 0, siblings: 1, },
    @rules.NodePos::{ el: kids[1], index: 1, siblings: 2, },
  ]
  assert_true(
    @rules.rule_matches(first.rules[0], stack0),
    msg="first-child 命中第一个",
  )
  assert_true(
    !@rules.rule_matches(first.rules[0], stack1),
    msg="first-child 不命中第二个（旧实现两个都命中）",
  )
  assert_true(
    @rules.rule_matches(last.rules[0], stack1),
    msg="last-child 命中第二个",
  )
  assert_true(
    !@rules.rule_matches(last.rules[0], stack0),
    msg="last-child 不命中第一个（旧实现两个都不命中）",
  )
  // `:root` 规则必须真的触发。
  let applied = @rules.apply_rules(d, root)
  assert_true(
    @rules.fired_count(applied.effects, "r") == 1,
    msg=":root 应命中一次",
  )
}

// ---------- U3：顺序可见 ----------

///|
/// U3：第一条把 A 改成 B，第二条删除含 B 的段落，B 必须被删掉。
test "U3 后一条规则看到前一条的改写结果" {
  let d = doc("<html><body><p>A</p><p>Other</p></body></html>")
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"swap\",\"match\":{\"selector\":\"p\"},\"action\":{\"type\":\"replace_text\",\"find\":\"A\",\"replace\":\"B\"}}," +
    "{\"id\":\"kill\",\"match\":{\"selector\":\"p\",\"text_regex\":\"B\"},\"action\":{\"type\":\"remove\"}}" +
    "]}",
  )
  let applied = @rules.apply_rules(d, set)
  assert_true(
    @rules.fired_count(applied.effects, "swap") == 2,
    msg="替换规则应命中两段",
  )
  assert_true(
    @rules.fired_count(applied.effects, "kill") == 1,
    msg="删除规则应看到改写后的 B，命中数：" +
      @rules.fired_count(applied.effects, "kill").to_string(),
  )
  let text = @xml.text_content(applied.doc)
  assert_true(
    !@util.contains(text, "B"),
    msg="B 所在段落应被删除：" + text,
  )
  assert_true(@util.contains(text, "Other"), msg="Other 应保留：" + text)
}

// ---------- U4：目标稳定 ----------

///|
/// U4：先删除前面的广告段，再要求 Target 后断页——断页必须仍落在 Target 上。
test "U4 删除前序兄弟后断页仍落在目标段落" {
  let d = doc(
    "<html><body><p>广告</p><p>Target</p><p>Other</p></body></html>",
  )
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"ad\",\"match\":{\"selector\":\"p\",\"text_regex\":\"广告\"},\"action\":{\"type\":\"remove\"}}," +
    "{\"id\":\"brk\",\"match\":{\"selector\":\"p\",\"text_regex\":\"Target\"},\"action\":{\"type\":\"page_break_after\"}}" +
    "]}",
  )
  let applied = @rules.apply_rules(d, set)
  let body = match @xml.find_descendant(applied.doc, "body") {
    None => panic()
    Some(b) => b
  }
  let kids = @xml.child_elements(body)
  assert_true(kids.length() == 2, msg="广告已删除，剩两段")
  // 最终树里 Target 是 body[0]/p[0]，断页必须记在它身上。
  assert_true(
    applied.effects.breaks_after.length() == 1,
    msg="一条断页意图",
  )
  assert_true(
    applied.effects.breaks_after[0] == "body[0]/p[0]",
    msg="断页应落在 Target 的最终路径，实际 " +
      applied.effects.breaks_after[0],
  )
  assert_true(
    @xml.text_content(kids[0]) == "Target",
    msg="剩余首段是 Target",
  )
}

///|
/// U4：父层自己因删除而位移后，子层兄弟的换算仍要用原始父路径，
/// 否则断页会落到 Other 而不是 Target。
test "U4 嵌套兄弟删除后断页仍落在 Target" {
  let d = doc(
    "<html><body><div>广告</div><section><p>广告</p><p>Target</p><p>Other</p></section></body></html>",
  )
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"ad\",\"match\":{\"selector\":\"div,p\",\"text_regex\":\"广告\"},\"action\":{\"type\":\"remove\"}}," +
    "{\"id\":\"brk\",\"match\":{\"selector\":\"p\",\"text_regex\":\"Target\"},\"action\":{\"type\":\"page_break_after\"}}" +
    "]}",
  )
  let applied = @rules.apply_rules(d, set)
  let body = match @xml.find_descendant(applied.doc, "body") {
    None => panic()
    Some(b) => b
  }
  assert_true(
    @xml.child_elements(body).length() == 1,
    msg="body 层广告已删",
  )
  assert_true(
    applied.effects.breaks_after.length() == 1,
    msg="一条断页意图",
  )
  assert_true(
    applied.effects.breaks_after[0] == "body[0]/section[0]/p[0]",
    msg="断页应落在 Target 的最终路径，实际 " +
      applied.effects.breaks_after[0],
  )
  let sec = match @xml.find_descendant(applied.doc, "section") {
    None => panic()
    Some(s) => s
  }
  assert_true(
    @xml.text_content(@xml.child_elements(sec)[0]) == "Target",
    msg="section 首段是 Target",
  )
}

///|
/// U1：属性选择器运算符两侧允许空白；`[role = note]` 与 `[role=note]` 等价。
test "U1 属性选择器运算符两侧空白" {
  let d = doc(
    "<html><body><p role=\"note\">甲</p><p role=\"aside\">乙</p></body></html>",
  )
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"marked\",\"match\":{\"selector\":\"[role = note]\"},\"action\":{\"type\":\"annotate\",\"label\":\"note\"}}" +
    "]}",
  )
  let applied = @rules.apply_rules(d, set)
  assert_true(
    applied.effects.fired.length() == 1,
    msg="带空白的运算符应命中一次，实际 " +
      applied.effects.fired.length().to_string(),
  )
  assert_true(
    applied.effects.annotations.length() == 1 &&
    applied.effects.annotations[0].1 == "note",
    msg="注记落在 role=note 的段落",
  )
}

///|
/// U3：前一条规则给 section 加注记后，后一条规则要能在**后代**上看到
/// 更新后的整棵树，而不是原始 DOM。
test "U3 后代规则看到祖先的注记" {
  let d = doc("<html><body><section><p>Target</p></section></body></html>")
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"mark\",\"match\":{\"selector\":\"section\"},\"action\":{\"type\":\"annotate\",\"label\":\"marked\"}}," +
    "{\"id\":\"brk\",\"match\":{\"selector\":\"[data-moonread-note] p\",\"text_regex\":\"Target\"},\"action\":{\"type\":\"page_break_after\"}}" +
    "]}",
  )
  let applied = @rules.apply_rules(d, set)
  assert_true(
    applied.effects.breaks_after.length() == 1,
    msg="后代规则应命中注记后的 section，实际 " +
      applied.effects.breaks_after.length().to_string(),
  )
}

///|
/// U6：schema 标了 minLength:1 的字段，严格加载必须拒绝空串；
/// 代码构造的空 target 也不能把有效链接改空。
test "U6 空串字段按 schema 拒绝" {
  let base = "{\"version\":1,\"rules\":[{\"id\":\"r\",\"match\":{\"selector\":\"a\"},\"action\":{"
  let cases : Array[String] = [
    base + "\"type\":\"redirect\",\"target\":\"\"}}]}",
    base + "\"type\":\"replace_text\",\"find\":\"\",\"replace\":\"x\"}}]}",
    base + "\"type\":\"annotate\",\"label\":\"\"}}]}",
  ]
  for text in cases {
    match @rules.load_rules(text) {
      Err(_) => ()
      Ok(_) => panic()
    }
  }
  match
    @rules.load_rules(
      "{\"version\":1,\"rules\":[{\"id\":\"r\",\"match\":{\"selector\":\"\"},\"action\":{\"type\":\"remove\"}}]}",
    ) {
    Err(_) => ()
    Ok(_) => panic()
  }
}

///|
/// R3：删除首个子节点后，后续兄弟立即以新的 first-child 位置参与匹配。
test "R3 删除首段后下一条规则看到实时兄弟序号" {
  let set = rules(
    "{\"version\":1,\"rules\":[" +
    "{\"id\":\"del\",\"match\":{\"selector\":\"#first\"},\"action\":{\"type\":\"remove\"}}," +
    "{\"id\":\"mark\",\"match\":{\"selector\":\"p:first-child\"},\"action\":{\"type\":\"set_style\",\"style\":{\"color\":\"red\"}}}]}",
  )
  let d = doc(
    "<html><body><p id=\"first\">首段</p><p>次段</p></body></html>",
  )
  let applied = @rules.apply_rules(d, set)
  let ps : Array[@xml.Element] = []
  for e in @xml.descendants(applied.doc) {
    if @xml.tag_is(e, "p") {
      ps.push(e)
    }
  }
  assert_true(
    ps.length() == 1,
    msg="首段应被删除" +
      " tag=" +
      applied.doc.tag +
      " kids=" +
      applied.doc.children.length().to_string(),
  )
  match @xml.get_attr(ps[0], "style") {
    Some(v) =>
      assert_true(@util.contains(v, "red"), msg="次段应成为 first-child")
    None => assert_true(false, msg="次段未命中规则")
  }
}
