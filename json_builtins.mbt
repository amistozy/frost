///|
/// Parse JSON text into Frost data. Objects become maps with string keys,
/// arrays become vectors, and JSON `null` becomes nil. Malformed JSON raises
/// a runtime error.
fn builtin_json_parse(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "json_parse", 1)
  let text = expect_string(arguments[0], "json_parse", pos)
  let json = @json.parse(text) catch {
    error => raise eval_error(pos, "`json_parse` failed: \{error.to_string()}")
  }
  Value::from_json(json)
}

///|
/// Render a data value as JSON text. Environments, functions, tasks and
/// non-finite numbers are not JSON data and raise a runtime error.
fn builtin_json_stringify(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "json_stringify", 1)
  let value = arguments[0]
  match value.to_json_string() {
    Some(text) => Value::string(text)
    None =>
      raise eval_error(
        pos,
        "`json_stringify` expects JSON data, got \{value.type_name()}",
      )
  }
}

///|
/// The JSON conversion builtins, available to every interpreter.
fn json_plain_builtin_entries() -> Array[BuiltinEntry] {
  [
    ("json_parse", Pure, builtin_json_parse),
    ("json_stringify", Pure, builtin_json_stringify),
  ]
}
