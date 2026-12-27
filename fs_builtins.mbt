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
/// Turn a synchronous filesystem error into a Frost runtime error.
fn fs_failure(pos : Position, name : StringView, error : Error) -> FrostError {
  let reason = match error {
    @fs.IOError(message) => message
    error => error.to_string()
  }
  eval_error(pos, "`\{name}` failed: \{reason}")
}

///|
fn builtin_read_text(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "read_text", 1)
  let path = expect_string(arguments[0], "read_text", pos)
  let text = @fs.read_file_to_string(path) catch {
    error => raise fs_failure(pos, "read_text", error)
  }
  Value::string(text)
}

///|
fn builtin_write_text(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "write_text", 2)
  let path = expect_string(arguments[0], "write_text", pos)
  let text = expect_string(arguments[1], "write_text", pos)
  @fs.write_string_to_file(path, text) catch {
    error => raise fs_failure(pos, "write_text", error)
  }
  Value::nil()
}

///|
fn builtin_exists(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "exists", 1)
  let path = expect_string(arguments[0], "exists", pos)
  Value::boolean(@fs.path_exists(path))
}

///|
fn builtin_read_dir(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "read_dir", 1)
  let path = expect_string(arguments[0], "read_dir", pos)
  let names = (@fs.read_dir(path) catch {
    error => raise fs_failure(pos, "read_dir", error)
  }).to_owned()
  string_vector_value(names)
}

///|
/// The built-in synchronous file operations shared by the supported native and
/// wasm backends.
fn fs_plain_builtin_entries() -> Array[BuiltinEntry] {
  [
    ("read_text", Pure, builtin_read_text),
    ("write_text", Pure, builtin_write_text),
    ("exists", Pure, builtin_exists),
    ("read_dir", Pure, builtin_read_dir),
  ]
}
