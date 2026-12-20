///|
test "P1 CSS：rewrite_css_ids 只改选择器并跳过注释/字符串/url/颜色" {
  let pairs = [("d41d8c", "__mr_0"), ("x", "__mr_1")]
  let css = "/* #d41d8c */ p { color: #d41d8c; background: url(#d41d8c); content: \"#d41d8c\"; } #d41d8c, #x { font-size: 20px; } @media screen { #x { line-height: 30px; } }"
  let want = "/* #d41d8c */ p { color: #d41d8c; background: url(#d41d8c); content: \"#d41d8c\"; } #__mr_0, #__mr_1 { font-size: 20px; } @media screen { #__mr_1 { line-height: 30px; } }"
  let got = rewrite_css_ids(css, pairs)
  assert_true(got == want, msg="got: " + got)
}
