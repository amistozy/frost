///|
/// Perform an HTTP GET and collect the response body as a Frost env.
async fn builtin_async_http_get(args : Array[Value]) -> Result[Value, String] {
  guard args.length() == 1 else {
    return Err("`http_get` expects 1 argument, got \{args.length()}")
  }
  guard args[0].as_string() is Some(url) else {
    return Err("`http_get` expects a string URL")
  }
  let (header, body) = @http.get(url)
  let text = body.text()
  Ok(
    Value::env(
      @sorted_map.SortedMap([
        ("$status", Value::number(header.code.to_double())),
        ("$body", Value::string(text)),
      ]),
    ),
  )
}

///|
/// The lowercased host of an absolute `http://` or `https://` URL without its
/// port, or `None` when the URL has no supported scheme or host. Userinfo is
/// rejected.
fn http_url_host(url : String) -> String? {
  let scheme_end = match url.find("://") {
    Some(at) => at
    None => return None
  }
  let scheme = url[:scheme_end].to_lower()
  if scheme != "http" && scheme != "https" {
    return None
  }
  let rest = url[scheme_end + 3:]
  let mut end = rest.length()
  for delimiter in ["/", "?", "#"] {
    if rest.find(delimiter) is Some(at) && at < end {
      end = at
    }
  }
  let authority = rest[:end].to_owned()
  if authority.is_empty() || authority.contains("@") {
    return None
  }
  let host = if authority.has_prefix("[") {
    match authority.find("]") {
      Some(at) => authority[:at + 1].to_owned()
      None => return None
    }
  } else {
    match authority.find(":") {
      Some(at) => authority[:at].to_owned()
      None => authority
    }
  }
  if host.is_empty() {
    None
  } else {
    Some(host.to_lower())
  }
}

///|
fn http_url_allowed(url : String, hosts : Array[String]) -> Bool {
  match http_url_host(url) {
    Some(host) => hosts.contains(host)
    None => false
  }
}

///|
/// Wrap the HTTP builtin with a host allowlist. Only absolute `http://` and
/// `https://` URLs whose lowercased host is listed are permitted; ports are
/// ignored.
fn restricted_http_get_builtin(hosts : Array[String]) -> BuiltinFn {
  async_host_builtin_fn("http_get", async fn(args) {
    guard args.length() == 1 else { return builtin_async_http_get(args) }
    guard args[0].as_string() is Some(url) else {
      return builtin_async_http_get(args)
    }
    guard http_url_allowed(url, hosts) else {
      return Err("`http_get` URL `\{url}` is not allowed by this interpreter")
    }
    builtin_async_http_get(args)
  })
}
