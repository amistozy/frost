///|
/// Convert an array of MoonBit strings into a Frost vector of strings.
fn string_vector_value(items : Array[String]) -> Value {
  let values : Array[Value] = Array(capacity=items.length())
  for item in items {
    values.push(Value::string(item))
  }
  Value::vector(@vector.from_array(values))
}

///|
async fn builtin_async_fs_read_text(args : Array[Value]) -> AsyncResult {
  if args.length() != 1 {
    return AsyncFailed(
      "`fs_read_text` expects 1 argument, got \{args.length()}",
    )
  }
  guard args[0].as_string() is Some(path) else {
    return AsyncFailed("`fs_read_text` expects a string path")
  }
  let text = @fs.read_text(path)
  AsyncOk(Value::string(text))
}

///|
async fn builtin_async_fs_write_text(args : Array[Value]) -> AsyncResult {
  if args.length() != 2 {
    return AsyncFailed(
      "`fs_write_text` expects 2 arguments, got \{args.length()}",
    )
  }
  guard args[0].as_string() is Some(path) else {
    return AsyncFailed("`fs_write_text` expects a string path")
  }
  guard args[1].as_string() is Some(text) else {
    return AsyncFailed("`fs_write_text` expects a string text")
  }
  @fs.write_text(path, text)
  AsyncOk(Value::nil())
}

///|
async fn builtin_async_fs_exists(args : Array[Value]) -> AsyncResult {
  if args.length() != 1 {
    return AsyncFailed("`fs_exists` expects 1 argument, got \{args.length()}")
  }
  guard args[0].as_string() is Some(path) else {
    return AsyncFailed("`fs_exists` expects a string path")
  }
  let exists = @fs.exists(path)
  AsyncOk(Value::boolean(exists))
}

///|
async fn builtin_async_fs_readdir(args : Array[Value]) -> AsyncResult {
  if args.length() != 1 {
    return AsyncFailed("`fs_readdir` expects 1 argument, got \{args.length()}")
  }
  guard args[0].as_string() is Some(path) else {
    return AsyncFailed("`fs_readdir` expects a string path")
  }
  let names = @fs.readdir(path)
  AsyncOk(string_vector_value(names))
}

///|
/// The built-in async file operations shared by the supported native and wasm
/// backends.
fn platform_async_builtins() -> Array[(String, AsyncHostMode, AsyncHostFn)] {
  [
    ("fs_read_text", Pooled, builtin_async_fs_read_text),
    ("fs_write_text", Pooled, builtin_async_fs_write_text),
    ("fs_exists", Pooled, builtin_async_fs_exists),
    ("fs_readdir", Pooled, builtin_async_fs_readdir),
  ]
}
