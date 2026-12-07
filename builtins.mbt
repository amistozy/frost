///|
/// What a builtin receives: the interpreter for output, the caller's
/// environment for callbacks, the arguments, and the position diagnostics
/// point at.
priv struct BuiltinCall {
  interp : Interpreter
  caller : Env
  /// The value a dot called this builtin on, when the call came through one.
  receiver : Value?
  arguments : Array[Value]
  pos : Position
}

///|
/// The builtin methods, in the order they are installed. Each entry names the
/// method and holds its implementation, so installing a builtin and writing it
/// cannot drift apart.
///
/// A method works on a subject, which it reads from `self`, so a dot is the only
/// way to hand it one. These names are also the ones a dot resolves before it
/// looks at the call site, so no binding can take `length` or `map` away from a
/// value — see `Interpreter.methods`.
fn method_builtins() -> Array[(String, (BuiltinCall) -> Value raise FrostError)] {
  [
    ("str", builtin_str),
    ("repr", builtin_repr),
    ("type", builtin_type),
    ("length", builtin_length),
    ("is_empty", builtin_is_empty),
    ("get", builtin_get),
    ("push", builtin_push),
    ("pop", builtin_pop),
    ("peek", builtin_peek),
    ("concat", builtin_concat),
    ("slice", builtin_slice),
    ("take", builtin_take),
    ("drop", builtin_drop),
    ("rev", builtin_rev),
    ("map", builtin_map),
    ("filter", builtin_filter),
    ("fold", builtin_fold),
    ("contains", builtin_contains),
    ("set", builtin_set),
    ("remove", builtin_remove),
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
  ]
}

///|
/// The builtins with no subject: they take everything they need as arguments, so
/// a plain call is the natural spelling and a dot reaches them only if the
/// method table misses — which it never does, because the two sets of names are
/// disjoint. They are listed separately so the method namespace stays visible in
/// one place.
fn plain_builtins() -> Array[(String, (BuiltinCall) -> Value raise FrostError)] {
  [
    ("print", builtin_print),
    ("println", builtin_println),
    ("make", builtin_make),
    ("makei", builtin_makei),
    ("singleton", builtin_singleton),
    ("range", builtin_range),
    ("min", builtin_min),
    ("max", builtin_max),
    ("assert", builtin_assert),
    ("error", builtin_error),
  ]
}

///|
/// Install both sets. Every entry becomes one function value with its own id,
/// and the method table holds the same values the environment holds, so a
/// builtin reached through a dot and through a plain call is one function for
/// `==`.
///
/// Each table is built in a single persistent-map build, instead of one
/// insertion per name.
fn install_builtins(interp : Interpreter) -> Unit {
  let entries : Array[(String, Value)] = []
  let methods : Array[(String, Value)] = []
  for entry in method_builtins() {
    let (name, body) = entry
    let key = "&" + name
    let value = Value::function_value({
      id: interp.fresh_id(),
      name,
      kind: Builtin(body),
    })
    methods.push((key, value))
    entries.push((key, value))
  }
  for entry in plain_builtins() {
    let (name, body) = entry
    entries.push(
      (
        "&" + name,
        Value::function_value({
          id: interp.fresh_id(),
          name,
          kind: Builtin(body),
        }),
      ),
    )
  }
  interp.methods = Env::from_bindings(methods)
  interp.global = Env::from_bindings(entries)
}

///|
fn expect_arity(
  name : String,
  arguments : Array[Value],
  expected : Int32,
  pos : Position,
) -> Unit raise FrostError {
  if arguments.length() != expected {
    raise eval_error(
      pos,
      "`\{name}` expects \{expected} argument(s), got \{arguments.length()}",
    )
  }
}

///|
/// The value a dot called this builtin on. A builtin that works on a subject
/// reads it from here, so the prefix form `map(xs, f)` is not part of the
/// language: the dot is the only way to hand a value to a method. A plain call
/// still works when `self` is bound in the calling environment, which keeps
/// `self` an ordinary name rather than a keyword.
fn receiver_of(call : BuiltinCall, name : String) -> Value raise FrostError {
  if call.receiver is Some(value) {
    return value
  }
  if call.caller.lookup("$self") is Some(value) {
    return value
  }
  raise eval_error(
    call.pos,
    "`\{name}` works on a value; call it as `value.\{name}(...)`",
  )
}

///|
/// The receiver followed by the arguments the caller wrote, so a method body
/// keeps indexing its subject at 0 exactly like a plain function would.
fn with_receiver(
  call : BuiltinCall,
  name : String,
) -> Array[Value] raise FrostError {
  let receiver = receiver_of(call, name)
  let values : Array[Value] = Array(capacity=1 + call.arguments.length())
  values.push(receiver)
  values.append(call.arguments)
  values
}

///|
/// `expect_arity` for a method: the count the caller wrote leaves the receiver
/// out, so an error has to count it that way too.
fn expect_method_arity(
  name : String,
  values : Array[Value],
  expected : Int32,
  pos : Position,
) -> Unit raise FrostError {
  if values.length() != expected {
    raise eval_error(
      pos,
      "`\{name}` expects \{expected - 1} argument(s), got \{values.length() - 1}",
    )
  }
}

///|
/// `expect_method_arity` for a method that takes no arguments of its own: the
/// receiver is the only value the call carries, so no argument array is built.
fn expect_no_arguments(
  call : BuiltinCall,
  name : String,
) -> Unit raise FrostError {
  if !call.arguments.is_empty() {
    raise eval_error(
      call.pos,
      "`\{name}` expects 0 argument(s), got \{call.arguments.length()}",
    )
  }
}

///|
fn expect_vector(
  value : Value,
  name : String,
  pos : Position,
) -> @vector.Vector[Value] raise FrostError {
  match value.repr {
    VVector(items) => items
    _ =>
      raise eval_error(
        pos,
        "`\{name}` expects a vector, got \{value.type_name()}",
      )
  }
}

///|
fn expect_string(
  value : Value,
  name : String,
  pos : Position,
) -> String raise FrostError {
  match value.repr {
    VString(text) => text
    _ =>
      raise eval_error(
        pos,
        "`\{name}` expects a string, got \{value.type_name()}",
      )
  }
}

///|
fn expect_map(
  value : Value,
  name : String,
  pos : Position,
) -> @sorted_map.SortedMap[String, Value] raise FrostError {
  match value.repr {
    VMap(entries) => entries
    _ =>
      raise eval_error(pos, "`\{name}` expects a map, got \{value.type_name()}")
  }
}

///|
fn expect_number(
  value : Value,
  name : String,
  pos : Position,
) -> Double raise FrostError {
  match value.repr {
    VNumber(number) => number
    _ =>
      raise eval_error(
        pos,
        "`\{name}` expects a number, got \{value.type_name()}",
      )
  }
}

///|
fn expect_function(
  value : Value,
  name : String,
  pos : Position,
) -> Unit raise FrostError {
  match value.repr {
    VRef(_) => ()
    _ =>
      raise eval_error(
        pos,
        "`\{name}` expects a function, got \{value.type_name()}",
      )
  }
}

///|
fn expect_integer(
  value : Value,
  name : String,
  pos : Position,
) -> Int32 raise FrostError {
  let number = expect_number(value, name, pos)
  if number.is_nan() ||
    number < -2147483648.0 ||
    number > 2147483647.0 ||
    number != number.floor() {
    raise eval_error(
      pos,
      "`\{name}` expects an integer, got \{number.to_string()}",
    )
  }
  number.to_int()
}

///|
fn expect_index(
  value : Value,
  name : String,
  pos : Position,
) -> Int32 raise FrostError {
  let index = expect_integer(value, name, pos)
  if index < 0 {
    raise eval_error(
      pos,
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
  let { interp, arguments, pos, .. } = call
  expect_arity("print", arguments, 1, pos)
  interp.write(arguments[0].display())
  Value::nil()
}

///|
fn builtin_println(call : BuiltinCall) -> Value raise FrostError {
  let { interp, arguments, pos, .. } = call
  if arguments.length() == 0 {
    interp.write("\n")
    Value::nil()
  } else if arguments.length() == 1 {
    interp.write(arguments[0].display())
    interp.write("\n")
    Value::nil()
  } else {
    raise eval_error(
      pos,
      "`println` expects 0 or 1 argument(s), got \{arguments.length()}",
    )
  }
}

///|
fn builtin_str(call : BuiltinCall) -> Value raise FrostError {
  let receiver = receiver_of(call, "str")
  expect_no_arguments(call, "str")
  Value::string(receiver.display())
}

///|
fn builtin_repr(call : BuiltinCall) -> Value raise FrostError {
  let receiver = receiver_of(call, "repr")
  expect_no_arguments(call, "repr")
  Value::string(receiver.repr())
}

///|
fn builtin_type(call : BuiltinCall) -> Value raise FrostError {
  let receiver = receiver_of(call, "type")
  expect_no_arguments(call, "type")
  Value::string(receiver.type_name())
}

///|
fn builtin_length(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "length")
  expect_no_arguments(call, "length")
  match receiver.repr {
    VString(text) => Value::number(text.char_length().to_double())
    VVector(items) => Value::number(items.length().to_double())
    VMap(entries) => Value::number(entries.length().to_double())
    _ =>
      raise eval_error(
        pos,
        "`length` expects a string, vector or map, got \{receiver.type_name()}",
      )
  }
}

///|
/// `get` follows the standard library: an index or key that is not there is
/// `nil`, not an error.
fn builtin_get(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "get")
  expect_method_arity("get", arguments, 2, pos)
  match arguments[0].repr {
    VVector(items) => {
      let index = expect_integer(arguments[1], "get", pos)
      items.get(index).unwrap_or(Value::nil())
    }
    VMap(entries) => {
      guard map_key(arguments[1]) is Some(key) else {
        raise eval_error(pos, "env cannot be used as a map key")
      }
      entries.get(key).unwrap_or(Value::nil())
    }
    _ =>
      raise eval_error(
        pos,
        "`get` expects a vector or map, got \{arguments[0].type_name()}",
      )
  }
}

///|
fn builtin_push(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "push")
  expect_method_arity("push", arguments, 2, pos)
  let items = expect_vector(arguments[0], "push", pos)
  Value::vector(items.push(arguments[1]))
}

///|
fn builtin_pop(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "pop")
  expect_no_arguments(call, "pop")
  let items = expect_vector(receiver, "pop", pos)
  if items.pop() is Some(rest) {
    Value::vector(rest)
  } else {
    Value::nil()
  }
}

///|
fn builtin_peek(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "peek")
  expect_no_arguments(call, "peek")
  let items = expect_vector(receiver, "peek", pos)
  if items.peek() is Some(value) {
    value
  } else {
    Value::nil()
  }
}

///|
fn builtin_concat(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "concat")
  expect_method_arity("concat", arguments, 2, pos)
  let first = expect_vector(arguments[0], "concat", pos)
  let second = expect_vector(arguments[1], "concat", pos)
  Value::vector(first.concat(second))
}

///|
fn builtin_slice(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "slice")
  expect_method_arity("slice", arguments, 3, pos)
  let items = expect_vector(arguments[0], "slice", pos)
  let start = expect_integer(arguments[1], "slice", pos)
  let end = expect_integer(arguments[2], "slice", pos)
  if start < 0 || start > end || end > items.length() {
    raise eval_error(
      pos,
      "`slice` range \{start}..\{end} is out of bounds for a vector of length \{items.length()}",
    )
  }
  Value::vector(items.slice(start, end))
}

///|
fn builtin_take(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "take")
  expect_method_arity("take", arguments, 2, pos)
  let items = expect_vector(arguments[0], "take", pos)
  let count = expect_integer(arguments[1], "take", pos)
  Value::vector(items.take(count))
}

///|
fn builtin_drop(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "drop")
  expect_method_arity("drop", arguments, 2, pos)
  let items = expect_vector(arguments[0], "drop", pos)
  let count = expect_integer(arguments[1], "drop", pos)
  Value::vector(items.drop(count))
}

///|
fn builtin_rev(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "rev")
  expect_no_arguments(call, "rev")
  Value::vector(expect_vector(receiver, "rev", pos).rev())
}

///|
fn builtin_is_empty(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "is_empty")
  expect_no_arguments(call, "is_empty")
  match receiver.repr {
    VString(text) => Value::boolean(text.is_empty())
    VVector(items) => Value::boolean(items.is_empty())
    VMap(entries) => Value::boolean(entries.is_empty())
    _ =>
      raise eval_error(
        pos,
        "`is_empty` expects a string, vector or map, got \{receiver.type_name()}",
      )
  }
}

///|
fn builtin_make(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("make", arguments, 2, pos)
  let count = expect_index(arguments[0], "make", pos)
  if count > 1_000_000 {
    raise eval_error(
      pos,
      "`make` would create \{count} items; the limit is 1000000",
    )
  }
  Value::vector(@vector.make(count, arguments[1]))
}

///|
fn builtin_makei(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, pos, .. } = call
  expect_arity("makei", arguments, 2, pos)
  let count = expect_index(arguments[0], "makei", pos)
  expect_function(arguments[1], "makei", pos)
  if count > 1_000_000 {
    raise eval_error(
      pos,
      "`makei` would create \{count} items; the limit is 1000000",
    )
  }
  let function = arguments[1]
  Value::vector(
    @vector.makei(count, index => {
      apply(
        interp,
        caller,
        function,
        [{ name: None, value: Value::number(index.to_double()), }],
        pos,
      )
    }),
  )
}

///|
fn builtin_singleton(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("singleton", arguments, 1, pos)
  Value::vector(@vector.singleton(arguments[0]))
}

///|
fn builtin_map(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = with_receiver(call, "map")
  expect_method_arity("map", arguments, 2, pos)
  let items = expect_vector(arguments[0], "map", pos)
  expect_function(arguments[1], "map", pos)
  let function = arguments[1]
  // One argument array for the whole run: `apply` finishes with it before the
  // next element, so the slot can be rewritten instead of allocating an array
  // per element.
  let call_arguments : Array[Arg[Value]] = [
    { name: None, value: Value::nil(), },
  ]
  Value::vector(
    items.map(item => {
      call_arguments[0] = { name: None, value: item, }
      apply(interp, caller, function, call_arguments, pos)
    }),
  )
}

///|
fn builtin_filter(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = with_receiver(call, "filter")
  expect_method_arity("filter", arguments, 2, pos)
  let items = expect_vector(arguments[0], "filter", pos)
  expect_function(arguments[1], "filter", pos)
  let function = arguments[1]
  let call_arguments : Array[Arg[Value]] = [
    { name: None, value: Value::nil(), },
  ]
  Value::vector(
    items.filter(item => {
      call_arguments[0] = { name: None, value: item, }
      apply(interp, caller, function, call_arguments, pos).is_truthy()
    }),
  )
}

///|
fn builtin_fold(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = with_receiver(call, "fold")
  expect_method_arity("fold", arguments, 3, pos)
  let initial = arguments[1]
  expect_function(arguments[2], "fold", pos)
  let function = arguments[2]
  match arguments[0].repr {
    VVector(items) => {
      let call_arguments : Array[Arg[Value]] = [
        { name: None, value: Value::nil(), },
        { name: None, value: Value::nil(), },
      ]
      items.fold(init=initial, (accumulator, item) => {
        call_arguments[0] = { name: None, value: accumulator, }
        call_arguments[1] = { name: None, value: item, }
        apply(interp, caller, function, call_arguments, pos)
      })
    }
    VMap(entries) => {
      let call_arguments : Array[Arg[Value]] = [
        { name: None, value: Value::nil(), },
        { name: None, value: Value::nil(), },
        { name: None, value: Value::nil(), },
      ]
      entries.fold(init=initial, (accumulator, key, value) => {
        call_arguments[0] = { name: None, value: accumulator, }
        call_arguments[1] = { name: None, value: Value::string(key), }
        call_arguments[2] = { name: None, value, }
        apply(interp, caller, function, call_arguments, pos)
      })
    }
    _ =>
      raise eval_error(
        pos,
        "`fold` expects a vector or map, got \{arguments[0].type_name()}",
      )
  }
}

///|
fn builtin_range(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("range", arguments, 2, pos)
  let start = expect_integer(arguments[0], "range", pos)
  let end = expect_integer(arguments[1], "range", pos)
  let length = end.to_int64() - start.to_int64()
  if length > 1_000_000 {
    raise eval_error(
      pos,
      "`range` would create \{length} items; the limit is 1000000",
    )
  }
  let count = if length > 0 { length.to_int() } else { 0 }
  let items = @vector.makei(count, index => {
    Value::number((start + index).to_double())
  })
  Value::vector(items)
}

///|
fn builtin_contains(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "contains")
  expect_method_arity("contains", arguments, 2, pos)
  match arguments[0].repr {
    VVector(items) => Value::boolean(items.contains(arguments[1]))
    VMap(entries) => {
      guard map_key(arguments[1]) is Some(key) else {
        raise eval_error(pos, "env cannot be used as a map key")
      }
      Value::boolean(entries.contains(key))
    }
    VString(text) => {
      let needle = expect_string(arguments[1], "contains", pos)
      Value::boolean(text.contains(needle.to_string_view()))
    }
    _ =>
      raise eval_error(
        pos,
        "`contains` expects a vector, map or string as its first argument, got \{arguments[0].type_name()}",
      )
  }
}

///|
/// `set` updates one place in a collection: an index of a vector or a key of
/// a map, like the standard library's `Vector::set` and `SortedMap::insert`.
fn builtin_set(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "set")
  expect_method_arity("set", arguments, 3, pos)
  match arguments[0].repr {
    VVector(items) => {
      let index = expect_index(arguments[1], "set", pos)
      if index >= items.length() {
        raise eval_error(
          pos,
          "`set` index \{index} is out of range for a vector of length \{items.length()}",
        )
      }
      Value::vector(items.set(index, arguments[2]))
    }
    VMap(entries) => {
      guard map_key(arguments[1]) is Some(key) else {
        raise eval_error(pos, "env cannot be used as a map key")
      }
      Value::map(entries.insert(key, arguments[2]))
    }
    _ =>
      raise eval_error(
        pos,
        "`set` expects a vector or map, got \{arguments[0].type_name()}",
      )
  }
}

///|
fn builtin_remove(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "remove")
  expect_method_arity("remove", arguments, 2, pos)
  let entries = expect_map(arguments[0], "remove", pos)
  guard map_key(arguments[1]) is Some(key) else {
    raise eval_error(pos, "env cannot be used as a map key")
  }
  Value::map(entries.remove(key))
}

///|
fn builtin_keys(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "keys")
  expect_no_arguments(call, "keys")
  let entries = expect_map(receiver, "keys", pos)
  // The map's own key iterator feeds the vector directly.
  Value::vector(
    @vector.from_iter(entries.keys().map(key => Value::string(key))),
  )
}

///|
fn builtin_values(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "values")
  expect_no_arguments(call, "values")
  let entries = expect_map(receiver, "values", pos)
  Value::vector(@vector.from_iter(entries.values()))
}

///|
fn builtin_split(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "split")
  expect_method_arity("split", arguments, 2, pos)
  let text = expect_string(arguments[0], "split", pos)
  let separator = expect_string(arguments[1], "split", pos)
  if separator == "" {
    raise eval_error(pos, "`split` needs a non-empty separator")
  }
  let parts = text
    .split(separator.to_string_view())
    .map(part => Value::string(part.to_owned()))
  Value::vector(@vector.from_iter(parts))
}

///|
fn builtin_join(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "join")
  expect_method_arity("join", arguments, 2, pos)
  let items = expect_vector(arguments[0], "join", pos)
  let separator = expect_string(arguments[1], "join", pos)
  // One pass over the vector into the result, instead of an array of the
  // pieces and a second pass to join them.
  let builder = StringBuilder()
  let mut first = true
  for item in items {
    if !first {
      builder.write_string(separator)
    }
    first = false
    builder.write_string(expect_string(item, "join", pos))
  }
  Value::string(builder.to_string())
}

///|
fn builtin_trim(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "trim")
  expect_no_arguments(call, "trim")
  let text = expect_string(receiver, "trim", pos)
  Value::string(text.trim().to_owned())
}

///|
fn builtin_upper(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "upper")
  expect_no_arguments(call, "upper")
  Value::string(expect_string(receiver, "upper", pos).to_upper())
}

///|
fn builtin_lower(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "lower")
  expect_no_arguments(call, "lower")
  Value::string(expect_string(receiver, "lower", pos).to_lower())
}

///|
fn builtin_substring(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "substring")
  expect_method_arity("substring", arguments, 3, pos)
  let text = expect_string(arguments[0], "substring", pos)
  let start = expect_index(arguments[1], "substring", pos)
  let end = expect_index(arguments[2], "substring", pos)
  let length = text.char_length()
  if start > end || end > length {
    raise eval_error(
      pos,
      "`substring` range \{start}..\{end} is out of bounds for length \{length}",
    )
  }
  // Both ends are code-point indices, while a slice is taken in UTF-16 code
  // units; the offset scan skips a surrogate pair as one character, so the
  // whole string never has to be copied into an array. The bounds check above
  // means `None` can only mean "the end of the string".
  let start_offset = text.offset_of_nth_char(start).unwrap_or(text.length())
  let end_offset = text.offset_of_nth_char(end).unwrap_or(text.length())
  Value::string(text[start_offset:end_offset].to_owned())
}

///|
fn builtin_starts_with(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "starts_with")
  expect_method_arity("starts_with", arguments, 2, pos)
  let text = expect_string(arguments[0], "starts_with", pos)
  let prefix = expect_string(arguments[1], "starts_with", pos)
  Value::boolean(text.has_prefix(prefix.to_string_view()))
}

///|
fn builtin_ends_with(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = with_receiver(call, "ends_with")
  expect_method_arity("ends_with", arguments, 2, pos)
  let text = expect_string(arguments[0], "ends_with", pos)
  let suffix = expect_string(arguments[1], "ends_with", pos)
  Value::boolean(text.has_suffix(suffix.to_string_view()))
}

///|
fn builtin_parse_number(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "parse_number")
  expect_no_arguments(call, "parse_number")
  if try_parse_number(expect_string(receiver, "parse_number", pos))
    is Some(number) {
    Value::number(number)
  } else {
    Value::nil()
  }
}

///|
fn builtin_abs(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call, "abs")
  expect_no_arguments(call, "abs")
  Value::number(expect_number(receiver, "abs", pos).abs())
}

///|
fn builtin_min(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("min", arguments, 2, pos)
  let first = expect_number(arguments[0], "min", pos)
  let second = expect_number(arguments[1], "min", pos)
  Value::number(if first < second { first } else { second })
}

///|
fn builtin_max(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("max", arguments, 2, pos)
  let first = expect_number(arguments[0], "max", pos)
  let second = expect_number(arguments[1], "max", pos)
  Value::number(if first > second { first } else { second })
}

///|
fn builtin_assert(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("assert", arguments, 2, pos)
  if arguments[0].is_truthy() {
    Value::nil()
  } else {
    raise eval_error(pos, "assertion failed: \{arguments[1].display()}")
  }
}

///|
fn builtin_error(call : BuiltinCall) -> Value raise FrostError {
  let { arguments, pos, .. } = call
  expect_arity("error", arguments, 1, pos)
  raise eval_error(pos, arguments[0].display())
}
