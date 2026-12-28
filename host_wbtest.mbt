///|
test "http url host parsing supports schemes, ports and IPv6" {
  assert_true(
    http_url_host("https://Example.COM:8080/path?q=1#frag") ==
    Some("example.com"),
  )
  assert_true(http_url_host("HTTP://example.com") == Some("example.com"))
  assert_true(http_url_host("http://[::1]:80/x") == Some("[::1]"))
  assert_true(http_url_host("ftp://example.com/") is None)
  assert_true(http_url_host("https://user@example.com/") is None)
  assert_true(http_url_host("https:///missing-host") is None)
  assert_true(http_url_host("example.com/path") is None)
  assert_true(http_url_allowed("https://example.com/x", ["example.com"]))
  assert_true(http_url_allowed("http://EXAMPLE.com:80", ["example.com"]))
  assert_false(http_url_allowed("https://other.example/x", ["example.com"]))
  assert_false(http_url_allowed("ftp://example.com/", ["example.com"]))
}

///|
test "capability builder normalizes http hosts and resets allowlists" {
  let restricted = Interpreter::builder().allow_http_hosts([
    "Example.COM", "LOCALHOST",
  ])
  assert_true(restricted.http_hosts == Some(["example.com", "localhost"]))
  let unrestricted = restricted.allow_http()
  assert_true(unrestricted.http_hosts is None)
  let process = Interpreter::builder().allow_process_commands(["moon"])
  assert_true(process.process_commands == Some(["moon"]))
  let unlimited = process.allow_process()
  assert_true(unlimited.process_commands is None)
}
