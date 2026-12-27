///|
/// Perform an HTTP GET and collect the response body as a Frost env.
async fn builtin_async_http_get(args : Array[Value]) -> Result[Value, String] {
  if args.length() != 1 {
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
