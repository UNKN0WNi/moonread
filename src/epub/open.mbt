/// EPUB 打开流程。
///
/// `open` 的策略：先按严格模式解析，任一步失败**自动降级**到 lenient 重试，
/// 并把两次尝试的差异记入 `warnings`。这样既满足「规范文档严格解析」，
/// 又满足  的「缺 nav、缺 spine、重复 id、非法 XML —— 降级可用，不 panic」。

///|
/// 严格模式打开。失败即返回 Err，不做降级。
pub fn open_strict(a : @container.Archive) -> Result[EpubBook, String] {
  open_with(a, false)
}

///|
/// 默认入口：严格失败则 lenient 重试。
pub fn open(a : @container.Archive) -> Result[EpubBook, String] {
  match open_with(a, false) {
    Ok(b) => Ok(b)
    Err(strict_err) =>
      match open_with(a, true) {
        Ok(b) => {
          // `warnings` 是 Array 字段，push 原地生效，无需可变绑定
          b.warnings.push(
            "严格模式失败（" +
            strict_err +
            "），已按宽松模式重新解析",
          )
          Ok(b)
        }
        Err(lenient_err) =>
          Err(
            "无法打开：严格模式 " +
            strict_err +
            "；宽松模式 " +
            lenient_err,
          )
      }
  }
}

///|
pub fn open_with(
  a : @container.Archive,
  lenient : Bool,
) -> Result[EpubBook, String] {
  let all_warnings : Array[String] = []
  // --- 1. container.xml ---
  let container_info = match @container.read(a, "META-INF/container.xml") {
    Err(_) => {
      if !lenient {
        return Err("缺少 META-INF/container.xml")
      }
      push_warning(
        all_warnings, "缺少 META-INF/container.xml，改为在归档内搜索 *.opf",
      )
      match find_opf_by_scan(a) {
        None => return Err("归档内找不到任何 .opf 文件")
        Some(p) => ContainerInfo::{ opf_path: p, version: "", warnings: [], }
      }
    }
    Ok(text) =>
      match parse_container(text, lenient) {
        Err(e) => return Err(e)
        Ok(ci) => {
          for w in ci.warnings {
            push_warning(all_warnings, w)
          }
          ci
        }
      }
  }
  // --- 2. OPF ---
  let opf_text = match @container.read(a, container_info.opf_path) {
    Err(e) => return Err(e)
    Ok(t) => t
  }
  let opf = match parse_opf(container_info.opf_path, opf_text, lenient) {
    Err(e) => return Err(e)
    Ok(o) => {
      for w in o.warnings {
        push_warning(all_warnings, w)
      }
      o
    }
  }
  // --- 3. nav（EPUB3） ---
  let nav_toc : Array[NavPoint] = []
  let nav_sections : Array[NavSection] = []
  let mut nav_source_path = ""
  let nav_href = find_nav_item(opf.manifest)
  match nav_href {
    None =>
      if is_epub3_package(opf.package_version) {
        push_warning(all_warnings, "EPUB3 文档缺少 properties=nav 的 item")
      }
    Some(item) =>
      match @container.read(a, item.path) {
        Err(e) => push_warning(all_warnings, "nav 文档读取失败：" + e)
        Ok(text) =>
          match parse_nav_sections(item.path, text) {
            Err(e) => push_warning(all_warnings, e)
            Ok((sections, ws)) => {
              for w in ws {
                push_warning(all_warnings, w)
              }
              nav_source_path = item.path
              for s in sections {
                nav_sections.push(s)
              }
            }
          }
      }
  }
  // --- 4. NCX（EPUB2） ---
  let ncx_toc : Array[NavPoint] = []
  let ncx_sections : Array[NavSection] = []
  let mut ncx_source_path = ""
  let ncx_item = find_ncx_item(opf.manifest, opf.ncx_id, all_warnings)
  match ncx_item {
    None => ()
    Some(item) =>
      match @container.read(a, item.path) {
        Err(e) => push_warning(all_warnings, "NCX 文档读取失败：" + e)
        Ok(text) =>
          match parse_ncx_sections(item.path, text) {
            Err(e) => push_warning(all_warnings, e)
            Ok((sections, ws)) => {
              for w in ws {
                push_warning(all_warnings, w)
              }
              ncx_source_path = item.path
              for s in sections {
                ncx_sections.push(s)
              }
            }
          }
      }
  }
  // --- 5. 选定目录来源 ---
  // `epub:type=toc` 才是目录；没有它时**先看 NCX**，再退回「第一个 nav」。
  // 旧实现无条件拿第一个 nav 顶替，会把一份坏 EPUB 3 里的 landmarks
  // 当成目录，反而遮住可用的 NCX（B6）。
  for p in nav_section_of(nav_sections, "toc") {
    nav_toc.push(p)
  }
  for p in nav_section_of(ncx_sections, "navMap") {
    ncx_toc.push(p)
  }
  let mut toc_source = "none"
  if nav_toc.length() > 0 {
    toc_source = "nav"
  } else if ncx_toc.length() > 0 {
    toc_source = "ncx"
  } else {
    // 两者都没有目录项：看有没有「无名 / 非 toc 的 nav」可以降级使用。
    let mut fallback : Array[NavPoint] = []
    for s in nav_sections {
      if s.points.length() > 0 {
        fallback = s.points
        break
      }
    }
    if fallback.length() > 0 {
      push_warning(
        all_warnings, "nav 文档没有 epub:type=toc 且无可用 NCX，退回第一个 nav 元素",
      )
      for p in fallback {
        nav_toc.push(p)
      }
      toc_source = "nav"
    }
  }
  if nav_toc.length() == 0 && ncx_toc.length() == 0 {
    push_warning(
      all_warnings, "既无 nav 也无 NCX，目录树为空（正文仍可阅读）",
    )
  }
  // --- 6. 加密声明 ---
  let enc = detect_encryption(a, container_info.opf_path)
  // 字体混淆不是内容加密（A9）：正文可读，但字形可能错乱，同样要让用户知道。
  if enc.encrypted || enc.entries.length() > 0 {
    push_warning(all_warnings, enc.message)
  }
  // --- 7. mimetype 一致性（规范硬性要求，读取侧只告警） ---
  if !@container.has(a, "mimetype") {
    push_warning(all_warnings, "归档缺少 mimetype 条目")
  } else {
    if !@container.mimetype_is_first(a) {
      push_warning(
        all_warnings, "mimetype 不是第一个条目（违反 EPUB 规范，读取侧容忍）",
      )
    }
    // EPUB-07：`open_with` 直接接收 Archive 时绕过了 zipio 的字节级校验，
    // 这里补上内容校验——必须精确为 application/epub+zip。
    match @container.read(a, "mimetype") {
      Ok(v) =>
        if v != "application/epub+zip" {
          push_warning(
            all_warnings,
            "mimetype 内容必须精确为 application/epub+zip，实际是 '" +
            v +
            "'",
          )
        }
      Err(_) => ()
    }
  }
  Ok(EpubBook::{
    opf_path: container_info.opf_path,
    container_version: container_info.version,
    package_version: opf.package_version,
    unique_id: opf.unique_id,
    metadata: opf.metadata,
    manifest: opf.manifest,
    spine: opf.spine,
    guide: opf.guide,
    bindings: opf.bindings,
    nav_toc,
    ncx_toc,
    nav_sections,
    ncx_sections,
    nav_source_path,
    ncx_source_path,
    toc_source,
    encryption: enc,
    warnings: all_warnings,
    archive: a,
  })
}

///|
/// 包版本是否 EPUB 3（`3.0` / `3.1` …）。
fn is_epub3_package(v : String) -> Bool {
  let t = @util.trim(v)
  t.length() > 0 && @util.starts_with(t, "3")
}

///|
fn find_nav_item(manifest : Array[ManifestItem]) -> ManifestItem? {
  let mut found : ManifestItem? = None
  for m in manifest {
    if m.resolve_error.length() == 0 && has_prop(m, "nav") {
      found = Some(m)
      break
    }
  }
  found
}

///|
fn find_ncx_item(
  manifest : Array[ManifestItem],
  ncx_id : String,
  warnings : Array[String],
) -> ManifestItem? {
  // OPF 2.0.1：`spine/@toc` 明确指定 NCX 的 manifest id。
  // 多份 NCX 时按「第一份」猜会取到错误目录。
  if ncx_id.length() > 0 {
    for m in manifest {
      if m.id == ncx_id &&
        m.resolve_error.length() == 0 &&
        @resource.media_type_base(m.media_type) == "application/x-dtbncx+xml" {
        return Some(m)
      }
    }
    push_warning(
      warnings,
      "spine@toc '" + ncx_id + "' 未指向可用的 NCX，退回第一份 NCX",
    )
  }
  for m in manifest {
    if m.resolve_error.length() == 0 &&
      @resource.media_type_base(m.media_type) == "application/x-dtbncx+xml" {
      return Some(m)
    }
  }
  None
}

///|
/// 降级路径：没有 container.xml 时按扩展名找 OPF。
fn find_opf_by_scan(a : @container.Archive) -> String? {
  let mut found : String? = None
  for n in @container.names(a) {
    if @util.ends_with_ci(n, ".opf") {
      found = Some(n)
      break
    }
  }
  found
}

///|
/// 读取章节源码（里「这就是渲染层的输入」）。
pub fn read_resource(
  a : @container.Archive,
  path : String,
) -> Result[String, String] {
  @container.read(a, path)
}

///|
/// 按章节序号读取；序号越界返回带上下标的错误。
pub fn read_chapter(b : EpubBook, index : Int32) -> Result[String, String] {
  let paths = chapter_paths(b)
  if index < 0 || index >= paths.length() {
    return Err(
      "章节序号 " +
      index.to_string() +
      " 越界（共 " +
      paths.length().to_string() +
      " 章）",
    )
  }
  @container.read(b.archive, paths[index])
}

///|
/// 全部 CSS 源码，按 manifest 顺序。渲染层据此做级联。
pub fn read_all_css(b : EpubBook) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for p in css_paths(b) {
    match @container.read(b.archive, p) {
      Ok(text) => out.push((p, text))
      Err(_) => ()
    }
  }
  out
}

///|
/// 打开结果的完整报告，用于 `moon run` 与语料回归（tools/corpus_check.py）。
pub fn report(b : EpubBook) -> String {
  let lines : Array[String] = []
  lines.push(describe(b))
  if b.warnings.length() > 0 {
    lines.push("--- 告警 ---")
    for w in b.warnings {
      lines.push("  ! " + w)
    }
  }
  @util.join_nl(lines)
}
