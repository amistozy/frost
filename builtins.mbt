///|
/// What a builtin receives: the interpreter for output, the caller's
/// environment for callbacks, the arguments, and the line for diagnostics.
priv struct BuiltinCall {
  interp : Interpreter
  caller : Env
  arguments : Array[Value]
  line : Int32
}

///|
/// The builtin table. Each entry names a function and holds its
/// implementation, so installing a builtin and implementing it cannot drift
/// apart.
fn install_builtins(interp : Interpreter) -> Unit {
  let builtins : Array[(String, (BuiltinCall) -> Value raise FrostError)] = [
    ("print", builtin_print),
    ("println", builtin_println),
    ("str", builtin_str),
    ("repr", builtin_repr),
    ("type", builtin_type),
    ("length", builtin_length),
    ("cons", builtin_cons),
    ("first", builtin_first),
    ("rest", builtin_rest),
    ("nth", builtin_nth),
    ("append", builtin_append),
    ("reverse", builtin_reverse),
    ("map", builtin_map),
    ("filter", builtin_filter),
    ("reduce", builtin_reduce),
    ("range", builtin_range),
    ("contains", builtin_contains),
    ("get", builtin_get),
    ("put", builtin_put),
    ("remove", builtin_remove),
    ("has", builtin_has),
    ("keys", builtin_keys),
    ("values", builtin_values),
    ("split", builtin_split),
    ("join", builtin_join),
    ("trim", builtin_trim),
    ("upper", builtin_upper),
    ("lower", builtin_lower),
    ("substring", builtin_substring),
    ("starts_with", builtin_starts_with),
    ("ends_with", builtin_ends_with),
    ("parse_number", builtin_parse_number),
    ("abs", builtin_abs),
    ("min", builtin_min),
    ("max", builtin_max),
    ("assert", builtin_assert),
    ("error", builtin_error),
  ]
  let mut env = interp.global
  for entry in builtins {
    let (name, body) = entry
    env = env.bind(
      name,
      Value::function({ id: interp.fresh_id(), name, kind: Builtin(body), }),
    )
  }
  interp.global = env
}

///|
fn expect_arity(
  name : String,
  arguments : Array[Value],
  expected : Int32,
  line : Int32,
) -> Unit raise FrostError {
  if arguments.length() != expected {
    raise eval_error(
      line,
      "`\{name}` expects \{expected} argument(s), got \{arguments.length()}",
    )
  }
}

///|
fn expect_list(
  value : Value,
  name : String,
  line : Int32,
) -> FList raise FrostError {
  match value.repr {
    VList(items) => items
    _ =>
      raise eval_error(
        line,
        "`\{name}` expects a list, got \{value.type_name()}",
      )
  }
}

///|
fn expect_string(
  value : Value,
  name : String,
  line : Int32,
) -> String raise FrostError {
  match value.repr {
    VString(text) => text
    _ =>
      raise eval_error(
        line,
        "`\{name}` expects a string, got \{value.type_name()}",
      )
  }
}

///|
fn expect_map(
  value : Value,
  name : String,
  line : Int32,
) -> PMap raise FrostError {
  match value.repr {
    VMap(entries) => entries
    _ =>
      raise eval_error(
        line,
        "`\{name}` expects a map, got \{value.type_name()}",
      )
  }
}

///|
fn expect_number(
  value : Value,
  name : String,
  line : Int32,
) -> Double raise FrostError {
  match value.repr {
    VNumber(number) => number
    _ =>
      raise eval_error(
        line,
        "`\{name}` expects a number, got \{value.type_name()}",
      )
  }
}

///|
fn expect_function(
  value : Value,
  name : String,
  line : Int32,
) -> Unit raise FrostError {
  match value.repr {
    VFunction(_) => ()
    _ =>
      raise eval_error(
        line,
        "`\{name}` expects a function, got \{value.type_name()}",
      )
  }
}

///|
fn expect_integer(
  value : Value,
  name : String,
  line : Int32,
) -> Int32 raise FrostError {
  let number = expect_number(value, name, line)
  if number.is_nan() ||
    number < -2147483648.0 ||
    number > 2147483647.0 ||
    number != number.floor() {
    raise eval_error(
      line,
      "`\{name}` expects an integer, got \{number.to_string()}",
    )
  }
  number.to_int()
}

///|
fn expect_index(
  value : Value,
  name : String,
  line : Int32,
) -> Int32 raise FrostError {
  let index = expect_integer(value, name, line)
  if index < 0 {
    raise eval_error(
      line,
      "`\{name}` expects a non-negative index, got \{index}",
    )
  }
  index
}

///|
fn try_parse_number(text : String) -> Double? {
  let value : Double = @string.parse_double(text.trim()) catch {
    _ => return None
  }
  Some(value)
}

///|
fn builtin_print(call : BuiltinCall) -> Value raise FrostError {
  let { interp, arguments, line, .. } = call
  expect_arity("print", arguments, 1, line)
  interp.write(arguments[0].display())
  Value::nil()
}

///|
fn builtin_println(call : BuiltinCall) -> Value raise FrostError {
  let { interp, arguments, line, .. } = call
  if arguments.length() == 0 {
    interp.write("\n")
    Value::nil()
  } else if arguments.length() == 1 {
    interp.write(arguments[0].display())
    interp.write("\n")
    Value::nil()
  } else {
    raise eval_error(
      line,
      "`println` expects 0 or 1 argument(s), got \{arguments.length()}",
    )
  }
}

///|
fn builtin_str(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("str", arguments, 1, line)
  Value::string(arguments[0].display())
}

///|
fn builtin_repr(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("repr", arguments, 1, line)
  Value::string(arguments[0].repr())
}

///|
fn builtin_type(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("type", arguments, 1, line)
  Value::string(arguments[0].type_name())
}

///|
fn builtin_length(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("length", arguments, 1, line)
  match arguments[0].repr {
    VString(text) => Value::number(text.char_length().to_double())
    VList(items) => Value::number(flist_length(items).to_double())
    VMap(entries) => Value::number(pmap_size(entries).to_double())
    _ =>
      raise eval_error(
        line,
        "`length` expects a string, list or map, got \{arguments[0].type_name()}",
      )
  }
}

///|
fn builtin_cons(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("cons", arguments, 2, line)
  let items = expect_list(arguments[1], "cons", line)
  Value::list(FCons(arguments[0], items))
}

///|
fn builtin_first(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("first", arguments, 1, line)
  match expect_list(arguments[0], "first", line) {
    FNil => raise eval_error(line, "`first` of an empty list")
    FCons(head, _) => head
  }
}

///|
fn builtin_rest(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("rest", arguments, 1, line)
  match expect_list(arguments[0], "rest", line) {
    FNil => raise eval_error(line, "`rest` of an empty list")
    FCons(_, tail) => Value::list(tail)
  }
}

///|
fn builtin_nth(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("nth", arguments, 2, line)
  let items = expect_list(arguments[0], "nth", line)
  let index = expect_index(arguments[1], "nth", line)
  if flist_get(items, index) is Some(value) {
    value
  } else {
    raise eval_error(
      line,
      "`nth` index \{index} is out of range for a list of length \{flist_length(items)}",
    )
  }
}

///|
fn builtin_append(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("append", arguments, 2, line)
  let first = expect_list(arguments[0], "append", line)
  let second = expect_list(arguments[1], "append", line)
  Value::list(flist_append(first, second))
}

///|
fn builtin_reverse(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("reverse", arguments, 1, line)
  Value::list(flist_rev(expect_list(arguments[0], "reverse", line)))
}

///|
fn builtin_map(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, line, } = call
  expect_arity("map", arguments, 2, line)
  let items = expect_list(arguments[0], "map", line)
  expect_function(arguments[1], "map", line)
  let function = arguments[1]
  let mapped = []
  for item in flist_to_array(items) {
    mapped.push(apply(interp, caller, function, [item], line))
  }
  Value::list(flist_from_array(mapped))
}

///|
fn builtin_filter(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, line, } = call
  expect_arity("filter", arguments, 2, line)
  let items = expect_list(arguments[0], "filter", line)
  expect_function(arguments[1], "filter", line)
  let function = arguments[1]
  let kept = []
  for item in flist_to_array(items) {
    if apply(interp, caller, function, [item], line).is_truthy() {
      kept.push(item)
    }
  }
  Value::list(flist_from_array(kept))
}

///|
fn builtin_reduce(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, line, } = call
  expect_arity("reduce", arguments, 3, line)
  let items = expect_list(arguments[0], "reduce", line)
  let initial = arguments[1]
  expect_function(arguments[2], "reduce", line)
  let function = arguments[2]
  let mut accumulator = initial
  for item in flist_to_array(items) {
    accumulator = apply(interp, caller, function, [accumulator, item], line)
  }
  accumulator
}

///|
fn builtin_range(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("range", arguments, 2, line)
  let start = expect_integer(arguments[0], "range", line)
  let end = expect_integer(arguments[1], "range", line)
  let length = end.to_int64() - start.to_int64()
  if length > 1_000_000 {
    raise eval_error(
      line,
      "`range` would create \{length} items; the limit is 1000000",
    )
  }
  let mut items = FNil
  let mut current = end
  while current > start {
    current -= 1
    items = FCons(Value::number(current.to_double()), items)
  }
  Value::list(items)
}

///|
fn builtin_contains(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("contains", arguments, 2, line)
  match arguments[0].repr {
    VList(items) => Value::boolean(flist_contains(items, arguments[1]))
    VString(text) => {
      let needle = expect_string(arguments[1], "contains", line)
      Value::boolean(text.contains(needle.to_string_view()))
    }
    _ =>
      raise eval_error(
        line,
        "`contains` expects a list or string as its first argument, got \{arguments[0].type_name()}",
      )
  }
}

///|
fn builtin_get(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("get", arguments, 2, line)
  let entries = expect_map(arguments[0], "get", line)
  let key = key_of(arguments[1], line)
  if pmap_get(entries, key) is Some(value) {
    value
  } else {
    Value::nil()
  }
}

///|
fn builtin_put(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("put", arguments, 3, line)
  let entries = expect_map(arguments[0], "put", line)
  let key = key_of(arguments[1], line)
  Value::map(pmap_put(entries, key, arguments[2]))
}

///|
fn builtin_remove(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("remove", arguments, 2, line)
  let entries = expect_map(arguments[0], "remove", line)
  let key = key_of(arguments[1], line)
  Value::map(pmap_remove(entries, key))
}

///|
fn builtin_has(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("has", arguments, 2, line)
  let entries = expect_map(arguments[0], "has", line)
  let key = key_of(arguments[1], line)
  Value::boolean(pmap_get(entries, key) is Some(_))
}

///|
fn builtin_keys(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("keys", arguments, 1, line)
  let entries = expect_map(arguments[0], "keys", line)
  let keys = []
  for entry in pmap_entries(entries) {
    let (key, _) = entry
    keys.push(key.to_value())
  }
  Value::list(flist_from_array(keys))
}

///|
fn builtin_values(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("values", arguments, 1, line)
  let entries = expect_map(arguments[0], "values", line)
  let values = []
  for entry in pmap_entries(entries) {
    let (_, value) = entry
    values.push(value)
  }
  Value::list(flist_from_array(values))
}

///|
fn builtin_split(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("split", arguments, 2, line)
  let text = expect_string(arguments[0], "split", line)
  let separator = expect_string(arguments[1], "split", line)
  if separator == "" {
    raise eval_error(line, "`split` needs a non-empty separator")
  }
  let parts = []
  for part in text.split(separator.to_string_view()) {
    parts.push(Value::string(part.to_owned()))
  }
  Value::list(flist_from_array(parts))
}

///|
fn builtin_join(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("join", arguments, 2, line)
  let items = expect_list(arguments[0], "join", line)
  let separator = expect_string(arguments[1], "join", line)
  let texts = []
  for item in flist_to_array(items) {
    texts.push(expect_string(item, "join", line))
  }
  Value::string(texts.join(separator.to_string_view()))
}

///|
fn builtin_trim(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("trim", arguments, 1, line)
  let text = expect_string(arguments[0], "trim", line)
  Value::string(text.trim().to_owned())
}

///|
fn builtin_upper(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("upper", arguments, 1, line)
  Value::string(expect_string(arguments[0], "upper", line).to_upper())
}

///|
fn builtin_lower(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("lower", arguments, 1, line)
  Value::string(expect_string(arguments[0], "lower", line).to_lower())
}

///|
fn builtin_substring(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("substring", arguments, 3, line)
  let text = expect_string(arguments[0], "substring", line)
  let start = expect_index(arguments[1], "substring", line)
  let end = expect_index(arguments[2], "substring", line)
  let characters = text.to_array()
  let length = characters.length()
  if start > end || end > length {
    raise eval_error(
      line,
      "`substring` range \{start}..\{end} is out of bounds for length \{length}",
    )
  }
  Value::string(String::from_array(characters[start:end]))
}

///|
fn builtin_starts_with(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("starts_with", arguments, 2, line)
  let text = expect_string(arguments[0], "starts_with", line)
  let prefix = expect_string(arguments[1], "starts_with", line)
  Value::boolean(text.has_prefix(prefix.to_string_view()))
}

///|
fn builtin_ends_with(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("ends_with", arguments, 2, line)
  let text = expect_string(arguments[0], "ends_with", line)
  let suffix = expect_string(arguments[1], "ends_with", line)
  Value::boolean(text.has_suffix(suffix.to_string_view()))
}

///|
fn builtin_parse_number(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("parse_number", arguments, 1, line)
  if try_parse_number(expect_string(arguments[0], "parse_number", line))
    is Some(number) {
    Value::number(number)
  } else {
    Value::nil()
  }
}

///|
fn builtin_abs(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("abs", arguments, 1, line)
  Value::number(expect_number(arguments[0], "abs", line).abs())
}

///|
fn builtin_min(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("min", arguments, 2, line)
  let first = expect_number(arguments[0], "min", line)
  let second = expect_number(arguments[1], "min", line)
  Value::number(if first < second { first } else { second })
}

///|
fn builtin_max(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("max", arguments, 2, line)
  let first = expect_number(arguments[0], "max", line)
  let second = expect_number(arguments[1], "max", line)
  Value::number(if first > second { first } else { second })
}

///|
fn builtin_assert(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("assert", arguments, 2, line)
  if arguments[0].is_truthy() {
    Value::nil()
  } else {
    raise eval_error(line, "assertion failed: \{arguments[1].display()}")
  }
}

///|
fn builtin_error(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, line, .. } = call
  expect_arity("error", arguments, 1, line)
  raise eval_error(line, arguments[0].display())
}
