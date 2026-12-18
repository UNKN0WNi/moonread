///|
test "P1 CSS：@font-face 相对 url 校验存在但保持原样可解析" {
  let css = "@font-face{font-family:X;src:url('../fonts/x.woff')} p{background:url(img/bg.png)}"
  let (out, warnings) = @resource.process_css(
    css,
    "OEBPS/css/style.css",
    fn(p) { p == "OEBPS/fonts/x.woff" || p == "OEBPS/css/img/bg.png" },
    false,
  )
  assert_true(warnings.length() == 0, msg="不应有告警")
  assert_true(
    out == css,
    msg="存在的相对 URL 应原样保留，供宿主相对 CSS 文件解析：" +
      out,
  )
}

///|
test "P1 CSS：缺失资源降级为空 url 并告警" {
  let (out, warnings) = @resource.process_css(
    "@font-face{src:url(missing.woff)}",
    "OEBPS/style.css",
    fn(_p) { false },
    false,
  )
  assert_true(out.contains("url(\"\")"), msg="降级为空 url：" + out)
  assert_true(warnings.length() == 1, msg="一条告警")
  assert_true(
    warnings[0].contains("不存在"),
    msg="告警说明：" + warnings[0],
  )
}

///|
test "P1 CSS：远程 url 按策略拒绝，data: 与注释内 url 保留" {
  let (out, w1) = @resource.process_css(
    "p{background:url(https://example.com/a.png)}",
    "OEBPS/style.css",
    fn(_p) { false },
    false,
  )
  assert_true(out.contains("url(\"\")"), msg="远程降级")
  assert_true(w1.length() == 1 && w1[0].contains("远程"), msg="远程告警")
  let (out2, w2) = @resource.process_css(
    "/* url(https://x/y) */ p{background:url(data:image/png;base64,AA)}",
    "OEBPS/style.css",
    fn(_p) { false },
    true,
  )
  assert_true(w2.length() == 0, msg="data 与注释不告警")
  assert_true(out2.contains("url(data:image/png;base64,AA)"), msg="data 保留")
}

///|
test "P1 CSS：@import 整条剥离并告警，不残留 url" {
  let (out, warnings) = @resource.process_css(
    "@import url(extra.css); p{color:red}",
    "OEBPS/style.css",
    fn(_p) { true },
    false,
  )
  let mut found = false
  for w in warnings {
    if w.contains("@import") {
      found = true
    }
  }
  assert_true(found, msg="应有 @import 告警")
  assert_true(!out.contains("@import"), msg="@import 应被剥离：" + out)
  assert_true(
    !out.contains("extra.css"),
    msg="不应残留被导入 URL：" + out,
  )
  assert_true(out.contains("p{color:red}"), msg="后续规则保留")
}

///|
test "P1 CSS：data: SVG/脚本被拒绝，安全引号形式保留" {
  let (out, w) = @resource.process_css(
    "p{background:url(\"data:image/svg+xml;base64,PHN2Zz4=\")}",
    "OEBPS/style.css",
    fn(_p) { true },
    true,
  )
  assert_true(out.contains("url(\"\")"), msg="data SVG 降级：" + out)
  assert_true(w.length() == 1 && w[0].contains("data:"), msg="data 告警")
  let css = "p{background:url(\"data:image/png;base64,AA)\"}"
  let (out2, w2) = @resource.process_css(
    css,
    "OEBPS/style.css",
    fn(_p) { true },
    false,
  )
  assert_true(
    w2.length() == 0 && out2 == css,
    msg="安全 data 图片原样保留：" + out2,
  )
}
