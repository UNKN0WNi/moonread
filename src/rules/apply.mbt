///|
/// 规则匹配与施加（L4）。
///
/// ## 元素身份
///
/// 规则效果（断页、注记、重定向）必须能回指到具体元素，但 EPUB 章节里多数
/// 元素没有 `id`。因此这里用**结构路径**做身份：`html[0]/body[0]/p[2]/img[0]`。
/// 路径在同一文档内唯一且稳定，满足 不变式 4（幂等）的前提。
///
/// ## text_regex 的真实语义
///
/// 的示例是 `"subscribe|订阅|newsletter"` —— 实际用法是**字面量
/// 交替**，不是完整正则。本实现按 `|` 分隔的字面量、ASCII 大小写无关包含匹配
/// 处理，并在文档里明确写出这个边界（docs/EPUB-COVERAGE.md）。
/// 需要完整正则时应引入生态里的正则包，而不是在这里假装支持。
#derive(Debug, Eq)
pub(all) struct RuleEffects {
  /// 需要在其前断页的元素路径（对应 `page_break_before`）
  breaks_before : Array[String]
  breaks_after : Array[String]
  /// `(元素路径, 注记标签)`
  annotations : Array[(String, String)]
  /// `(元素路径, 原 href, 新目标)`
  redirects : Array[(String, String, String)]
  /// 被移除的元素路径
  removed : Array[String]
  /// 被隐藏的元素路径
  hidden : Array[String]
  /// 规则执行过程中的降级说明（例如选择器命中 0 个元素不算错误，但要能查到）
  notes : Array[String]
  /// 实际命中的规则 id（按数组顺序，可重复）
  fired : Array[String]
}

///|
#derive(Debug, Eq)
pub(all) struct Applied {
  doc : @xml.Element
  effects : RuleEffects
}

///|
pub fn empty_effects() -> RuleEffects {
  RuleEffects::{
    breaks_before: [],
    breaks_after: [],
    annotations: [],
    redirects: [],
    removed: [],
    hidden: [],
    notes: [],
    fired: [],
  }
}

// ---------------- 选择器匹配 ----------------

///|
/// 栈上的一层：元素 + 它在父元素子节点中的**位置**。
///
/// 只带元素本身不够：两个内容完全相同的兄弟 `p` 在值语义下相等，
/// 用「在兄弟数组里找到与自己相等的元素」来判定 `:first-child` / `:last-child`
/// 会让两者都命中第一项（前者两次命中、后者零次）——旧实现正是这样（U2）。
/// 位置必须由遍历过程给出，不能事后从结构反推。
#derive(Debug, Eq)
pub(all) struct NodePos {
  el : @xml.Element
  /// 在父元素**元素子节点**中的序号，0 起；根元素为 0。
  index : Int32
  /// 父元素的元素子节点总数；根元素为 1。
  siblings : Int32
}

///|
/// 单个复合选择器是否命中 `stack[si]`。
fn compound_matches(c : Compound, stack : Array[NodePos], si : Int32) -> Bool {
  let el = stack[si].el
  match c.tag {
    Some(t) =>
      if @util.ascii_lower(@xml.local_name(el.tag)) != @util.ascii_lower(t) {
        return false
      }
    None => ()
  }
  match c.id {
    Some(i) =>
      match @xml.attr_ci(el, "id") {
        Some(v) => if v != i { return false }
        None => return false
      }
    None => ()
  }
  if c.classes.length() > 0 {
    let class_attr = match @xml.attr_ci(el, "class") {
      Some(v) => v
      None => ""
    }
    for want in c.classes {
      if !has_word(class_attr, want) {
        return false
      }
    }
  }
  for a in c.attrs {
    let name = a.0
    let op = a.1
    let want = a.2
    let actual = @xml.attr_ci(el, name)
    match actual {
      None => return false
      Some(v) =>
        if op == "exists" {
          ()
        } else if op == "=" {
          if v != want {
            return false
          }
        } else if op == "^=" {
          if !@util.starts_with(v, want) {
            return false
          }
        } else if op == "$=" {
          if !@util.ends_with(v, want) {
            return false
          }
        } else if op == "*=" {
          if !@util.contains(v, want) {
            return false
          }
        } else if op == "~=" {
          if !has_word(v, want) {
            return false
          }
        } else {
          return false
        }
    }
  }
  for ps in c.pseudo {
    if ps == "first-child" {
      if !is_edge(stack, si, 0) {
        return false
      }
    } else if ps == "last-child" {
      if !is_edge(stack, si, 1) {
        return false
      }
    } else if ps == "root" {
      // 根元素是栈底。旧实现把栈底排除在规则应用之外，
      // 于是 `:root` 规则永远命中 0 次（U2）。
      if si != 0 {
        return false
      }
    }
  }
  true
}

///|
fn has_word(text : String, want : String) -> Bool {
  for w in @util.split_xml_ws(text) {
    if w == want {
      return true
    }
  }
  false
}

///|
/// `which` = 0 表示「是第一个元素子节点」，1 表示「是最后一个」。
///
/// 位置来自遍历时记录的 `index` / `siblings`，不做任何结构相等比较。
fn is_edge(stack : Array[NodePos], si : Int32, which : Int32) -> Bool {
  if si == 0 {
    // 根元素既是第一个也是最后一个元素子节点。
    return true
  }
  let me = stack[si]
  if me.siblings <= 0 {
    return false
  }
  if which == 0 {
    me.index == 0
  } else {
    me.index == me.siblings - 1
  }
}

///|
/// 从右往左匹配整条选择器。
fn matches_selector(sel : Selector, stack : Array[NodePos]) -> Bool {
  let n = sel.parts.length()
  if n == 0 || stack.length() == 0 {
    return false
  }
  match_suffix(sel, n - 1, stack, stack.length() - 1)
}

///|
fn match_suffix(
  sel : Selector,
  pi : Int32,
  stack : Array[NodePos],
  si : Int32,
) -> Bool {
  if si < 0 {
    return false
  }
  if !compound_matches(sel.parts[pi], stack, si) {
    return false
  }
  if pi == 0 {
    return true
  }
  let comb = sel.combinators[pi - 1]
  match comb {
    Child => match_suffix(sel, pi - 1, stack, si - 1)
    Descendant => {
      let mut k = si - 1
      while k >= 0 {
        if match_suffix(sel, pi - 1, stack, k) {
          return true
        }
        k = k - 1
      }
      false
    }
  }
}

///|
/// 任一选择器命中即为命中（逗号选择器列表）。
pub fn rule_matches(rule : Rule, stack : Array[NodePos]) -> Bool {
  let mut hit = false
  for sel in rule.match_.selector {
    if matches_selector(sel, stack) {
      hit = true
    }
  }
  if !hit {
    return false
  }
  if !rule.match_.has_text_regex {
    return true
  }
  // text_regex：作用于该元素及其后代的文本内容
  let el = stack[stack.length() - 1].el
  let text = @xml.text_content(el)
  matches_alternation(text, rule.match_.text_regex)
}

///|
/// `|` 分隔的字面量交替，ASCII 大小写无关包含匹配。
pub fn matches_alternation(text : String, pattern : String) -> Bool {
  if pattern.length() == 0 {
    return true
  }
  let hay = @util.ascii_lower(text)
  for alt in @util.split_char(pattern, '|') {
    let needle = @util.ascii_lower(@util.trim(alt))
    if needle.length() == 0 {
      continue
    }
    if @util.contains(hay, needle) {
      return true
    }
  }
  false
}

// ---------------- 施加 ----------------

///|
/// 按数组顺序依次应用规则；后一条看到前一条的结果。
///
/// 三个必须成立的性质：
/// 1. **顺序可见**：第 2 条规则匹配的是第 1 条改写后的元素（U3）；
/// 2. **位置真实**：`:first-child` / `:last-child` 用遍历位置判定（U2）；
/// 3. **目标稳定**：断页/注记/重定向记录下来的是**最终路径**，
///    前面删掉一个兄弟节点不会让后面的标记落到错误元素上（U4）。
pub fn apply_rules(root : @xml.Element, set : RuleSet) -> Applied {
  let effects = empty_effects()
  let stack : Array[NodePos] = []
  let doc = rebuild(root, "", stack, 0, 1, set, effects)
  // 第 3 条性质：`effects` 里的路径是在**改写前**的树上记录的，
  // 而 `removed` 里的删除会让后续兄弟的序号前移。这里统一换算成最终路径。
  remap_effects(effects)
  Applied::{ doc, effects, }
}

///|
fn rebuild(
  el : @xml.Element,
  my_path : String,
  parent_stack : Array[NodePos],
  my_index : Int32,
  my_siblings : Int32,
  set : RuleSet,
  effects : RuleEffects,
) -> @xml.Element {
  let stack = push_pos(parent_stack, NodePos::{
    el,
    index: my_index,
    siblings: my_siblings,
  })
  // 1) 先在本元素上按序施加规则：每条都拿到上一条改写后的 DOM。
  //    同时把更新后的元素放进栈里，后代规则也能看到父级的注记/样式（U3）。
  let mut work = el
  for r in set.rules {
    let st = with_top(stack, work)
    if rule_matches(r, st) {
      effects.fired.push(r.id)
      work = apply_one(r, my_path, work, effects)
    }
  }
  if contains_path(effects.removed, my_path) {
    return work
  }
  let child_stack = with_top(stack, work)
  // 2) 再递归重建子元素。路径按**原始**元素序号记录（effects 要能换算），
  //    但 :first-child / :last-child 用删除后的实时序号判定（U3/U4）。
  let orig_elems : Array[(String, Int32)] = []
  {
    let mut k = 0
    for c in el.children {
      match c {
        @xml.EElement(e) => {
          orig_elems.push((e.tag, k))
          k = k + 1
        }
        _ => ()
      }
    }
  }
  let live_count = count_element_children(work)
  let children : Array[@xml.Node] = []
  let mut oi = 0
  let mut li = 0
  let mut removed_live = 0
  for c in work.children {
    match c {
      @xml.EPi(a, b) => children.push(@xml.EPi(a, b))
      @xml.EText(t) => children.push(@xml.EText(t))
      @xml.EElement(child) => {
        while oi < orig_elems.length() &&
              contains_path(
                effects.removed,
                @xml.child_path(my_path, orig_elems[oi].0, orig_elems[oi].1),
              ) {
          oi = oi + 1
        }
        if oi >= orig_elems.length() {
          continue
        }
        let orig = orig_elems[oi]
        let cp = @xml.child_path(my_path, orig.0, orig.1)
        oi = oi + 1
        // R3：删除只在当前子树里生效时，后续兄弟必须立刻用新的 live 序号
        // 和兄弟总数重新判定 first/last-child；旧实现提前递增 li，
        // 让「先删首段、再跑 p:first-child」永远不命中。
        let live_index = li
        let kept = rebuild(
          child,
          cp,
          child_stack,
          live_index,
          live_count - removed_live,
          set,
          effects,
        )
        if contains_path(effects.removed, cp) {
          removed_live = removed_live + 1
        } else {
          li = li + 1
          children.push(@xml.EElement(kept))
        }
      }
    }
  }
  @xml.Element::{ tag: work.tag, attrs: work.attrs, children, ns: work.ns, }
}

///|
fn count_element_children(el : @xml.Element) -> Int32 {
  let mut n = 0
  for c in el.children {
    match c {
      @xml.EElement(_) => n = n + 1
      @xml.EText(_) => ()
      @xml.EPi(_, _) => ()
    }
  }
  n
}

///|
fn push_pos(stack : Array[NodePos], p : NodePos) -> Array[NodePos] {
  let out : Array[NodePos] = []
  for e in stack {
    out.push(e)
  }
  out.push(p)
  out
}

///|
/// 复制栈并把栈顶元素换成 `el`（同位置、同兄弟数）。
fn with_top(stack : Array[NodePos], el : @xml.Element) -> Array[NodePos] {
  let out : Array[NodePos] = []
  let n = stack.length()
  let mut i = 0
  while i < n {
    if i == n - 1 {
      let top = stack[i]
      out.push(NodePos::{ el, index: top.index, siblings: top.siblings, })
    } else {
      out.push(stack[i])
    }
    i = i + 1
  }
  out
}

///|
/// 原始路径 -> 最终路径；节点（或其祖先）被删除时返回 `None`。
///
/// 每段的最终序号 = 原序号 - 同一父元素下**排在它前面**的被删兄弟数。
fn map_path(orig : String, removed : Array[String]) -> String? {
  if orig.length() == 0 {
    return Some("")
  }
  for r in removed {
    if r == orig {
      return None
    }
    if @util.starts_with(orig, r + "/") {
      return None
    }
  }
  let segs = @util.split_char(orig, '/')
  let out : Array[String] = []
  // 查被删兄弟必须用**原始**父路径：父层自己已经位移后，拿新路径去查
  // 会把下一层兄弟的序号再减一次（U4）。
  let mut orig_prefix = ""
  for seg in segs {
    let (tag, k) = match split_seg(seg) {
      Some(v) => v
      None => return Some(orig)
    }
    let mut shift = 0
    for r in removed {
      match child_index_of(r, orig_prefix) {
        Some(j) => if j < k { shift = shift + 1 }
        None => ()
      }
    }
    let seg2 = tag + "[" + (k - shift).to_string() + "]"
    let orig_seg = tag + "[" + k.to_string() + "]"
    orig_prefix = if orig_prefix.length() == 0 {
      orig_seg
    } else {
      orig_prefix + "/" + orig_seg
    }
    out.push(seg2)
  }
  Some(join_slash(out))
}

///|
/// `p[3]` -> `("p", 3)`；格式不符返回 None。
fn split_seg(seg : String) -> (String, Int32)? {
  let open = match @util.index_of(seg, "[") {
    Some(i) => i
    None => return None
  }
  let n = @util.to_chars(seg).length()
  if n < open + 3 || @util.char_at(seg, n - 1) != Some(']') {
    return None
  }
  let tag = @util.slice_string(seg, 0, open)
  let digits = @util.slice_string(seg, open + 1, n - 1)
  match @util.parse_int(digits) {
    Some(k) => Some((tag, k))
    None => None
  }
}

///|
/// `path` 是否为 `parent` 的**直接**子元素，是则返回原序号。
fn child_index_of(path : String, parent : String) -> Int32? {
  let rest = if parent.length() == 0 {
    path
  } else if @util.starts_with(path, parent + "/") {
    @util.slice_string(
      path,
      @util.to_chars(parent).length() + 1,
      @util.to_chars(path).length(),
    )
  } else {
    return None
  }
  if @util.contains(rest, "/") {
    return None
  }
  match split_seg(rest) {
    Some(kv) => Some(kv.1)
    None => None
  }
}

///|
fn join_slash(xs : Array[String]) -> String {
  let mut out = ""
  for x in xs {
    if out.length() > 0 {
      out = out + "/"
    }
    out = out + x
  }
  out
}

///|
fn clear_strings(xs : Array[String]) -> Unit {
  while xs.length() > 0 {
    let _ = xs.pop()
  }
}

///|
/// 把 `effects` 里记录的（改写前）路径统一换算成（改写后）最终路径。
fn remap_effects(effects : RuleEffects) -> Unit {
  let removed = effects.removed
  let before : Array[String] = []
  for p in effects.breaks_before {
    match map_path(p, removed) {
      Some(v) => before.push(v)
      None => ()
    }
  }
  clear_strings(effects.breaks_before)
  for v in before {
    effects.breaks_before.push(v)
  }
  let after : Array[String] = []
  for p in effects.breaks_after {
    match map_path(p, removed) {
      Some(v) => after.push(v)
      None => ()
    }
  }
  clear_strings(effects.breaks_after)
  for v in after {
    effects.breaks_after.push(v)
  }
  let hidden : Array[String] = []
  for p in effects.hidden {
    match map_path(p, removed) {
      Some(v) => hidden.push(v)
      None => ()
    }
  }
  clear_strings(effects.hidden)
  for v in hidden {
    effects.hidden.push(v)
  }
  let notes : Array[(String, String)] = []
  for kv in effects.annotations {
    match map_path(kv.0, removed) {
      Some(v) => notes.push((v, kv.1))
      None => ()
    }
  }
  while effects.annotations.length() > 0 {
    let _ = effects.annotations.pop()
  }
  for kv in notes {
    effects.annotations.push(kv)
  }
  let redirects : Array[(String, String, String)] = []
  for kv in effects.redirects {
    match map_path(kv.0, removed) {
      Some(v) => redirects.push((v, kv.1, kv.2))
      None => ()
    }
  }
  while effects.redirects.length() > 0 {
    let _ = effects.redirects.pop()
  }
  for kv in redirects {
    effects.redirects.push(kv)
  }
}

///|
fn contains_path(arr : Array[String], p : String) -> Bool {
  let mut found = false
  for x in arr {
    if x == p {
      found = true
    }
  }
  found
}

///|
fn apply_one(
  r : Rule,
  path : String,
  el : @xml.Element,
  effects : RuleEffects,
) -> @xml.Element {
  match r.action {
    Remove => {
      effects.removed.push(path)
      el
    }
    Hide => {
      effects.hidden.push(path)
      merge_style(el, "display", "none")
    }
    SetStyle(pairs) => {
      let mut out = el
      for kv in pairs {
        out = merge_style(out, kv.0, kv.1)
      }
      out
    }
    PageBreakBefore => {
      effects.breaks_before.push(path)
      el
    }
    PageBreakAfter => {
      effects.breaks_after.push(path)
      el
    }
    ReplaceText(find, repl) => replace_in_subtree(el, find, repl)
    Annotate(label) => {
      // 真正改写 DOM：把注记标签写到属性上，渲染宿主可据此画边注/角标。
      // 曾经这里只 push effects、原样返回 el，动作等于空转。
      effects.annotations.push((path, label))
      set_attr(el, "data-moonread-note", label)
    }
    Redirect(target) => {
      // schema 禁止空 target；即便规则由代码构造，也不能把有效链接改空（U6）。
      if @util.trim(target).length() == 0 {
        effects.notes.push("重定向目标为空，已忽略：" + path)
        return el
      }
      let href = match @xml.attr_ci(el, "href") {
        Some(v) => v
        None => ""
      }
      // 真正改写 DOM：把 href 指向 target，链接重定向才生效。
      effects.redirects.push((path, href, target))
      set_attr(el, "href", target)
    }
  }
}

///|
/// 设置/覆盖一个属性（按 local_name 大小写无关匹配），返回新元素。
/// 与 `merge_style` 同一思路，但作用于任意属性。
pub fn set_attr(
  el : @xml.Element,
  name : String,
  value : String,
) -> @xml.Element {
  let want = @util.ascii_lower(name)
  let want_has_prefix = @util.contains(name, ":")
  let attrs : Array[(String, String)] = []
  let mut replaced = false
  for kv in el.attrs {
    // RUL-01：按完整限定名匹配。旧实现按 local_name 匹配，设置 `href` 时会
    // 连带改写 `xlink:href`——XML Namespaces 1.0 下它们是两个不同属性。
    let same = if want_has_prefix {
      @util.ascii_lower(kv.0) == want
    } else {
      !@util.contains(kv.0, ":") && @util.ascii_lower(kv.0) == want
    }
    if same {
      attrs.push((kv.0, value))
      replaced = true
    } else {
      attrs.push(kv)
    }
  }
  if !replaced {
    attrs.push((name, value))
  }
  @xml.Element::{ tag: el.tag, attrs, children: el.children, ns: el.ns, }
}

///|
/// 把样式写进 `style` 属性（crater 的 style 桥接受内联样式，`set_style`）。
pub fn merge_style(
  el : @xml.Element,
  prop : String,
  value : String,
) -> @xml.Element {
  let decl = @util.ascii_lower(prop) + ":" + value
  let old = match @xml.attr_ci(el, "style") {
    Some(v) => v
    None => ""
  }
  let merged = if old.length() == 0 {
    decl
  } else {
    drop_prop(old, prop) + "; " + decl
  }
  let attrs : Array[(String, String)] = []
  let mut replaced = false
  for kv in el.attrs {
    if @util.ascii_lower(@xml.local_name(kv.0)) == "style" {
      attrs.push((kv.0, merged))
      replaced = true
    } else {
      attrs.push(kv)
    }
  }
  if !replaced {
    attrs.push(("style", merged))
  }
  @xml.Element::{ tag: el.tag, attrs, children: el.children, ns: el.ns, }
}

///|
fn drop_prop(style : String, prop : String) -> String {
  let want = @util.ascii_lower(prop) + ":"
  let out : Array[String] = []
  for d in @util.split_char(style, ';') {
    let t = @util.trim(d)
    if t.length() == 0 {
      continue
    }
    if @util.starts_with(@util.ascii_lower(t), want) {
      continue
    }
    out.push(t)
  }
  let mut acc = ""
  let mut i = 0
  while i < out.length() {
    if i > 0 {
      acc = acc + "; "
    }
    acc = acc + out[i]
    i = i + 1
  }
  acc
}

///|
fn replace_in_subtree(
  el : @xml.Element,
  find : String,
  repl : String,
) -> @xml.Element {
  let children : Array[@xml.Node] = []
  for c in el.children {
    match c {
      @xml.EPi(a, b) => children.push(@xml.EPi(a, b))
      @xml.EText(t) =>
        children.push(@xml.EText(@util.replace_all(t, find, repl)))
      @xml.EElement(e) =>
        children.push(@xml.EElement(replace_in_subtree(e, find, repl)))
    }
  }
  @xml.Element::{ tag: el.tag, attrs: el.attrs, children, ns: el.ns, }
}

///|
/// 某条规则的命中次数，供「规则是否真的生效」的可诊断性（精神）。
pub fn fired_count(effects : RuleEffects, rule_id : String) -> Int32 {
  let mut n = 0
  for f in effects.fired {
    if f == rule_id {
      n = n + 1
    }
  }
  n
}

///|
/// 一条都没命中的规则 id（降级提示，不是错误）。
pub fn unfired_rules(set : RuleSet, effects : RuleEffects) -> Array[String] {
  let out : Array[String] = []
  for r in set.rules {
    if fired_count(effects, r.id) == 0 {
      out.push(r.id)
    }
  }
  out
}
