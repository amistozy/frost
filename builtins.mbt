///|
/// Names of the functions installed in every fresh interpreter.
fn builtin_names() -> Array[String] {
  [
    "print", "println", "str", "repr", "type", "length", "cons", "first", "rest",
    "nth", "append", "reverse", "map", "filter", "reduce", "range", "contains", "get",
    "put", "remove", "has", "keys", "values", "split", "join", "trim", "upper", "lower",
    "substring", "starts_with", "ends_with", "parse_number", "abs", "min", "max",
    "assert", "error",
  ]
}

///|
fn install_builtins(interp : Interpreter) -> Unit {
  let mut env = interp.global
  for name in builtin_names() {
    env = env.bind(
      name,
      Value::function({ id: interp.fresh_id(), name, kind: Builtin, }),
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
/// Dispatch for builtin function values. `env` is the caller's environment,
/// which is handed to `apply` when a builtin calls a Frost function, so callbacks
/// follow the same dynamic scoping rule as ordinary calls.
fn call_builtin(
  interp : Interpreter,
  env : Env,
  name : String,
  arguments : Array[Value],
  line : Int32,
) -> Value raise FrostError {
  match name {
    "print" => {
      expect_arity(name, arguments, 1, line)
      interp.write(arguments[0].display())
      Value::nil()
    }
    "println" =>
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
    "str" => {
      expect_arity(name, arguments, 1, line)
      Value::string(arguments[0].display())
    }
    "repr" => {
      expect_arity(name, arguments, 1, line)
      Value::string(arguments[0].repr())
    }
    "type" => {
      expect_arity(name, arguments, 1, line)
      Value::string(arguments[0].type_name())
    }
    "length" => {
      expect_arity(name, arguments, 1, line)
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
    "cons" => {
      expect_arity(name, arguments, 2, line)
      let items = expect_list(arguments[1], name, line)
      Value::list(FCons(arguments[0], items))
    }
    "first" => {
      expect_arity(name, arguments, 1, line)
      match expect_list(arguments[0], name, line) {
        FNil => raise eval_error(line, "`first` of an empty list")
        FCons(head, _) => head
      }
    }
    "rest" => {
      expect_arity(name, arguments, 1, line)
      match expect_list(arguments[0], name, line) {
        FNil => raise eval_error(line, "`rest` of an empty list")
        FCons(_, tail) => Value::list(tail)
      }
    }
    "nth" => {
      expect_arity(name, arguments, 2, line)
      let items = expect_list(arguments[0], name, line)
      let index = expect_index(arguments[1], name, line)
      match flist_get(items, index) {
        Some(value) => value
        None =>
          raise eval_error(
            line,
            "`nth` index \{index} is out of range for a list of length \{flist_length(items)}",
          )
      }
    }
    "append" => {
      expect_arity(name, arguments, 2, line)
      let first = expect_list(arguments[0], name, line)
      let second = expect_list(arguments[1], name, line)
      Value::list(flist_append(first, second))
    }
    "reverse" => {
      expect_arity(name, arguments, 1, line)
      Value::list(flist_rev(expect_list(arguments[0], name, line)))
    }
    "map" => {
      expect_arity(name, arguments, 2, line)
      let items = expect_list(arguments[0], name, line)
      expect_function(arguments[1], name, line)
      let function = arguments[1]
      let mapped = []
      for item in flist_to_array(items) {
        mapped.push(apply(interp, env, function, [item], line))
      }
      Value::list(flist_from_array(mapped))
    }
    "filter" => {
      expect_arity(name, arguments, 2, line)
      let items = expect_list(arguments[0], name, line)
      expect_function(arguments[1], name, line)
      let function = arguments[1]
      let kept = []
      for item in flist_to_array(items) {
        if apply(interp, env, function, [item], line).is_truthy() {
          kept.push(item)
        }
      }
      Value::list(flist_from_array(kept))
    }
    "reduce" => {
      expect_arity(name, arguments, 3, line)
      let items = expect_list(arguments[0], name, line)
      let initial = arguments[1]
      expect_function(arguments[2], name, line)
      let function = arguments[2]
      let mut accumulator = initial
      for item in flist_to_array(items) {
        accumulator = apply(interp, env, function, [accumulator, item], line)
      }
      accumulator
    }
    "range" => {
      expect_arity(name, arguments, 2, line)
      let start = expect_integer(arguments[0], name, line)
      let end = expect_integer(arguments[1], name, line)
      let length = end.to_int64() - start.to_int64()
      if length > 1_000_000 {
        raise eval_error(
          line,
          "`range` would create \{length} items; the limit is 1000000",
        )
      }
      let items = []
      let mut current = start
      while current < end {
        items.push(Value::number(current.to_double()))
        current += 1
      }
      Value::list(flist_from_array(items))
    }
    "contains" => {
      expect_arity(name, arguments, 2, line)
      match arguments[0].repr {
        VList(items) => Value::boolean(flist_contains(items, arguments[1]))
        VString(text) => {
          let needle = expect_string(arguments[1], name, line)
          Value::boolean(text.contains(needle.to_string_view()))
        }
        _ =>
          raise eval_error(
            line,
            "`contains` expects a list or string as its first argument, got \{arguments[0].type_name()}",
          )
      }
    }
    "get" => {
      expect_arity(name, arguments, 2, line)
      let entries = expect_map(arguments[0], name, line)
      let key = key_of(arguments[1], line)
      match pmap_get(entries, key) {
        Some(value) => value
        None => Value::nil()
      }
    }
    "put" => {
      expect_arity(name, arguments, 3, line)
      let entries = expect_map(arguments[0], name, line)
      let key = key_of(arguments[1], line)
      Value::map(pmap_put(entries, key, arguments[2]))
    }
    "remove" => {
      expect_arity(name, arguments, 2, line)
      let entries = expect_map(arguments[0], name, line)
      let key = key_of(arguments[1], line)
      Value::map(pmap_remove(entries, key))
    }
    "has" => {
      expect_arity(name, arguments, 2, line)
      let entries = expect_map(arguments[0], name, line)
      let key = key_of(arguments[1], line)
      Value::boolean(
        match pmap_get(entries, key) {
          Some(_) => true
          None => false
        },
      )
    }
    "keys" => {
      expect_arity(name, arguments, 1, line)
      let entries = expect_map(arguments[0], name, line)
      let keys = []
      for entry in pmap_entries(entries) {
        let (key, _) = entry
        keys.push(key.to_value())
      }
      Value::list(flist_from_array(keys))
    }
    "values" => {
      expect_arity(name, arguments, 1, line)
      let entries = expect_map(arguments[0], name, line)
      let values = []
      for entry in pmap_entries(entries) {
        let (_, value) = entry
        values.push(value)
      }
      Value::list(flist_from_array(values))
    }
    "split" => {
      expect_arity(name, arguments, 2, line)
      let text = expect_string(arguments[0], name, line)
      let separator = expect_string(arguments[1], name, line)
      if separator == "" {
        raise eval_error(line, "`split` needs a non-empty separator")
      }
      let parts = []
      for part in text.split(separator.to_string_view()) {
        parts.push(Value::string(part.to_owned()))
      }
      Value::list(flist_from_array(parts))
    }
    "join" => {
      expect_arity(name, arguments, 2, line)
      let items = expect_list(arguments[0], name, line)
      let separator = expect_string(arguments[1], name, line)
      let buffer = StringBuilder()
      let mut index = 0
      for item in flist_to_array(items) {
        let text = expect_string(item, name, line)
        if index > 0 {
          buffer.write_string(separator)
        }
        buffer.write_string(text)
        index += 1
      }
      Value::string(buffer.to_string())
    }
    "trim" => {
      expect_arity(name, arguments, 1, line)
      let text = expect_string(arguments[0], name, line)
      Value::string(text.trim().to_owned())
    }
    "upper" => {
      expect_arity(name, arguments, 1, line)
      Value::string(expect_string(arguments[0], name, line).to_upper())
    }
    "lower" => {
      expect_arity(name, arguments, 1, line)
      Value::string(expect_string(arguments[0], name, line).to_lower())
    }
    "substring" => {
      expect_arity(name, arguments, 3, line)
      let text = expect_string(arguments[0], name, line)
      let start = expect_index(arguments[1], name, line)
      let end = expect_index(arguments[2], name, line)
      let length = text.char_length()
      if start > end || end > length {
        raise eval_error(
          line,
          "`substring` range \{start}..\{end} is out of bounds for length \{length}",
        )
      }
      let buffer = StringBuilder()
      let mut index = 0
      for character in text {
        if index >= start && index < end {
          buffer.write_char(character)
        }
        index += 1
      }
      Value::string(buffer.to_string())
    }
    "starts_with" => {
      expect_arity(name, arguments, 2, line)
      let text = expect_string(arguments[0], name, line)
      let prefix = expect_string(arguments[1], name, line)
      Value::boolean(text.has_prefix(prefix.to_string_view()))
    }
    "ends_with" => {
      expect_arity(name, arguments, 2, line)
      let text = expect_string(arguments[0], name, line)
      let suffix = expect_string(arguments[1], name, line)
      Value::boolean(text.has_suffix(suffix.to_string_view()))
    }
    "parse_number" => {
      expect_arity(name, arguments, 1, line)
      match try_parse_number(expect_string(arguments[0], name, line)) {
        Some(number) => Value::number(number)
        None => Value::nil()
      }
    }
    "abs" => {
      expect_arity(name, arguments, 1, line)
      Value::number(expect_number(arguments[0], name, line).abs())
    }
    "min" => {
      expect_arity(name, arguments, 2, line)
      let first = expect_number(arguments[0], name, line)
      let second = expect_number(arguments[1], name, line)
      Value::number(if first < second { first } else { second })
    }
    "max" => {
      expect_arity(name, arguments, 2, line)
      let first = expect_number(arguments[0], name, line)
      let second = expect_number(arguments[1], name, line)
      Value::number(if first > second { first } else { second })
    }
    "assert" => {
      expect_arity(name, arguments, 2, line)
      if arguments[0].is_truthy() {
        Value::nil()
      } else {
        raise eval_error(line, "assertion failed: \{arguments[1].display()}")
      }
    }
    "error" => {
      expect_arity(name, arguments, 1, line)
      raise eval_error(line, arguments[0].display())
    }
    _ => raise eval_error(line, "unknown builtin `\{name}`")
  }
}
