///|
/// The arguments of one builtin call. Zero, one or two positional arguments
/// live in the call record itself, the way a small plain call keeps its values,
/// and a longer or named call carries its array; `length` and indexing read
/// both shapes, so every builtin is written once.
#valtype
priv struct BuiltinArguments {
  /// The number of inline arguments (one or two), or `-1` when `array` holds
  /// them.
  inline_count : Int32
  arg0 : Value
  arg1 : Value
  array : Array[Value]
}

///|
/// One or two positional arguments kept inline.
#inline
fn BuiltinArguments::small(
  count : Int32,
  arg0 : Value,
  arg1 : Value,
) -> BuiltinArguments {
  { inline_count: count, arg0, arg1, array: empty_arguments, }
}

///|
/// Any other argument list, already in an array.
#inline
fn BuiltinArguments::from_array(values : Array[Value]) -> BuiltinArguments {
  { inline_count: -1, arg0: Value::nil(), arg1: Value::nil(), array: values, }
}

///|
/// How many arguments the call wrote.
#inline
fn BuiltinArguments::length(self : BuiltinArguments) -> Int32 {
  if self.inline_count >= 0 {
    self.inline_count
  } else {
    self.array.length()
  }
}

///|
/// Read an argument; the caller has already checked the count, so the index is
/// in range.
#inline
#alias("_[_]")
fn BuiltinArguments::at(self : BuiltinArguments, index : Int32) -> Value {
  if self.inline_count >= 0 {
    if index == 0 {
      self.arg0
    } else {
      self.arg1
    }
  } else {
    self.array[index]
  }
}

///|
/// What a builtin receives: the interpreter for output, the caller's
/// environment for callbacks, the arguments, and the position diagnostics
/// point at. It is a value type, so passing it does not allocate a record.
#valtype
priv struct BuiltinCall {
  interp : Interpreter
  caller : Env
  /// The value a dot called this builtin on, when the call came through one.
  receiver : Value?
  arguments : BuiltinArguments
  pos : Position
}

///|
/// The implementation of a builtin: it receives the call record and answers a
/// value, raising what a Frost program can raise.
type BuiltinFn = (BuiltinCall) -> Value raise FrostError

///|
/// One row of a builtin table: the name, what the builtin reads, and its
/// implementation.
type BuiltinEntry = (String, BuiltinShape, BuiltinFn)

///|
/// Run one builtin with the call it received. A direct call, a dot fast path and
/// the trampoline all hand their call through here so a builtin sees one shape.
#inline
fn call_builtin(
  builtin : BuiltinFn,
  interp : Interpreter,
  caller : Env,
  receiver : Value?,
  arguments : BuiltinArguments,
  pos : Position,
) -> Value raise FrostError {
  builtin({ interp, caller, receiver, arguments, pos, })
}

///|
/// The most items a builtin will build in one call. A program asks for the
/// length, so the interpreter has to refuse one that would exhaust memory.
const MAX_ITEMS : Int32 = 1_000_000

///|
/// Refuse a count that would build more values than the interpreter allows.
fn check_item_limit(
  name : StringView,
  count : Int64,
  pos : Position,
) -> Unit raise FrostError {
  if count > MAX_ITEMS.to_int64() {
    raise eval_error(
      pos,
      "`\{name}` would create \{count} items; the limit is \{MAX_ITEMS}",
    )
  }
}

///|
/// The builtin methods, in the order they are installed. Each entry names the
/// method, says what it reads, and holds its implementation, so installing a
/// builtin and writing it cannot drift apart.
///
/// A method works on a subject, which it reads as `self`, so a dot is the way to
/// hand it one; a bare call takes the subject of the frame that wrote it. These
/// names are also the ones a dot resolves in the initial environment before it
/// looks at the call site, so no binding can take `length` or `map` away from a
/// value — see `Interpreter.initial`.
fn method_builtins() -> Array[BuiltinEntry] {
  [
    ("str", Pure, builtin_str),
    ("type", Pure, builtin_type),
    ("length", Pure, builtin_length),
    ("is_empty", Pure, builtin_is_empty),
    ("get", Pure, builtin_get),
    ("push", Pure, builtin_push),
    ("pop", Pure, builtin_pop),
    ("peek", Pure, builtin_peek),
    ("concat", Pure, builtin_concat),
    ("slice", Pure, builtin_slice),
    ("take", Pure, builtin_take),
    ("drop", Pure, builtin_drop),
    ("rev", Pure, builtin_rev),
    ("map", Callback, builtin_map),
    ("filter", Callback, builtin_filter),
    ("fold", Callback, builtin_fold),
    ("each", Callback, builtin_each),
    ("sort", Callback, builtin_sort),
    ("sort_by", Callback, builtin_sort_by),
    ("contains", Pure, builtin_contains),
    ("set", Pure, builtin_set),
    ("remove", Pure, builtin_remove),
    ("merge", Pure, builtin_merge),
    ("keys", Pure, builtin_keys),
    ("values", Pure, builtin_values),
    ("split", Pure, builtin_split),
    ("join", Pure, builtin_join),
    ("trim", Pure, builtin_trim),
    ("trim_start", Pure, builtin_trim_start),
    ("trim_end", Pure, builtin_trim_end),
    ("to_upper", Pure, builtin_to_upper),
    ("to_lower", Pure, builtin_to_lower),
    ("has_prefix", Pure, builtin_has_prefix),
    ("has_suffix", Pure, builtin_has_suffix),
    ("replace", Pure, builtin_replace),
    ("replace_all", Pure, builtin_replace_all),
    ("repeat", Pure, builtin_repeat),
    ("parse_number", Pure, builtin_parse_number),
    ("abs", Pure, builtin_abs),
    ("ceil", Pure, builtin_ceil),
    ("floor", Pure, builtin_floor),
    ("round", Pure, builtin_round),
    ("trunc", Pure, builtin_trunc),
    ("sqrt", Pure, builtin_sqrt),
    ("signum", Pure, builtin_signum),
    ("is_nan", Pure, builtin_is_nan),
    ("is_inf", Pure, builtin_is_inf),
    ("is_finite", Pure, builtin_is_finite),
    ("min", Pure, builtin_min),
    ("max", Pure, builtin_max),
    ("clamp", Pure, builtin_clamp),
    ("wait", Callback, builtin_wait),
    ("cancel", Callback, builtin_cancel),
    ("wait_timeout", Callback, builtin_wait_timeout),
  ]
}

///|
/// The builtins with no subject: they take everything they need as arguments, so
/// a plain call is the natural spelling and a dot reaches them only if the
/// method table misses — which it never does, because the two sets of names are
/// disjoint. They are listed separately so the method namespace stays visible in
/// one place.
fn plain_builtins() -> Array[BuiltinEntry] {
  [
    ("print", Pure, builtin_print),
    ("println", Pure, builtin_println),
    ("make", Pure, builtin_make),
    ("makei", Callback, builtin_makei),
    ("singleton", Pure, builtin_singleton),
    ("range", Pure, builtin_range),
    ("fail", Pure, builtin_fail),
    ("why", Pure, builtin_why),
    ("spawn", Callback, builtin_spawn),
    ("wait_any", Callback, builtin_wait_any),
    ..async_plain_builtin_entries(),
    ..fs_plain_builtin_entries(),
  ]
}

///|
/// Append one builtin under its `&` name to the pairs the initial map is
/// built from.
fn append_builtin_entry(
  pairs : ValueEntries,
  name : String,
  shape : BuiltinShape,
  body : BuiltinFn,
) -> Unit {
  pairs.push(("&\{name}", Value::function(Builtin(name, shape, body))))
}

///|
/// Append one builtin table's entries into the pairs the initial map is built
/// from.
fn append_builtin_entries(
  pairs : ValueEntries,
  builtins : Array[BuiltinEntry],
) -> Unit {
  for (name, shape, body) in builtins {
    append_builtin_entry(pairs, name, shape, body)
  }
}

///|
/// Whether a builtin is available under the selected capabilities.
fn builtin_allowed(
  name : String,
  filesystem : Bool,
  process : Bool,
  http : Bool,
) -> Bool {
  match name {
    "read_text" | "write_text" | "exists" | "read_dir" => filesystem
    "run_process" => process
    "http_get" => http
    _ => true
  }
}

///|
/// Append only the plain builtins the selected capabilities allow.
fn append_allowed_plain_builtins(
  pairs : ValueEntries,
  builtins : Array[BuiltinEntry],
  filesystem : Bool,
  process : Bool,
  http : Bool,
) -> Unit {
  for (name, shape, body) in builtins {
    if builtin_allowed(name, filesystem, process, http) {
      append_builtin_entry(pairs, name, shape, body)
    }
  }
}

///|
/// Build the builtin environment with the selected host capabilities. Core
/// language builtins and collection methods are always present; filesystem,
/// process and HTTP builtins are installed only when their capability is true.
fn builtin_environment_with(
  filesystem : Bool,
  process : Bool,
  http : Bool,
) -> EnvTable {
  let methods = method_builtins()
  let plains = plain_builtins()
  let pairs : ValueEntries = Array(capacity=methods.length() + plains.length())
  append_builtin_entries(pairs, methods)
  append_allowed_plain_builtins(pairs, plains, filesystem, process, http)
  @sorted_map.SortedMap(pairs)
}

///|
/// The table the program starts from: every builtin under its `&` name, built
/// in a single pass instead of one insertion per name.
///
/// It becomes the initial environment — the builtins and nothing else, frozen
/// — and the program runs in a frame over it, with the builtins themselves as
/// its subject, so `self` is that environment. The program's frame grows from
/// there; this table never does. A restricted interpreter builds its own
/// filtered table through `Interpreter::builder`.
let builtin_table : EnvTable = builtin_environment_with(true, true, true)

///|
/// Report a call that wrote the wrong number of arguments. A method call does
/// not count its receiver, which is not among the arguments it wrote.
fn arity_error(
  name : StringView,
  expected : Int32,
  got : Int32,
  pos : Position,
) -> Unit raise FrostError {
  raise eval_error(pos, "`\{name}` expects \{expected} argument(s), got \{got}")
}

///|
/// Report a value whose type a builtin cannot use, naming the builtin and the
/// type it expected.
fn type_error(
  name : StringView,
  expected : StringView,
  value : Value,
  pos : Position,
) -> FrostError {
  eval_error(pos, "`\{name}` expects \{expected}, got \{value.type_name()}")
}

///|
/// The value the call is about: what a dot handed over, or else `self` in the
/// frame that wrote the call. Every frame carries a subject — the program's is the
/// builtin scope value — so a bare call always has one.
#inline
fn receiver_of(call : BuiltinCall) -> Value {
  let { receiver, caller, .. } = call
  if receiver is Some(value) {
    value
  } else {
    caller.subject_value()
  }
}

///|
/// The arguments a call wrote, after checking how many. A method call does not
/// count its receiver: it is not in this array, so `$xs.get(1)` wrote one
/// argument and `$xs.get` wrote none.
#inline
fn expect_arguments(
  call : BuiltinCall,
  name : StringView,
  expected : Int32,
) -> BuiltinArguments raise FrostError {
  let { arguments, pos, .. } = call
  let count = arguments.length()
  if count != expected {
    arity_error(name, expected, count, pos)
  }
  arguments
}

///|
/// A method that takes no arguments of its own: the receiver is the only value
/// the call carries, so no argument array is built.
#inline
fn expect_no_arguments(
  call : BuiltinCall,
  name : StringView,
) -> Unit raise FrostError {
  let { arguments, pos, .. } = call
  let count = arguments.length()
  if count != 0 {
    arity_error(name, 0, count, pos)
  }
}

///|
#inline
fn expect_vector(
  value : Value,
  name : StringView,
  pos : Position,
) -> @vector.Vector[Value] raise FrostError {
  guard value.payload is PVector(VectorValue(items)) else {
    raise type_error(name, "a vector", value, pos)
  }
  items
}

///|
#inline
fn expect_string(
  value : Value,
  name : StringView,
  pos : Position,
) -> String raise FrostError {
  guard value.payload is PString(text) else {
    raise type_error(name, "a string", value, pos)
  }
  text
}

///|
/// The substring between two code-point indices, which the caller has already
/// checked are ordered and in bounds. `offset_of_nth_char` maps each code-point
/// index to a UTF-16 code-unit offset and `clamped_view` takes the slice.
fn char_slice(text : String, start : Int32, end : Int32) -> String {
  let start_offset = text.offset_of_nth_char(start).unwrap_or(text.length())
  let end_offset = text.offset_of_nth_char(end).unwrap_or(text.length())
  text.clamped_view(start=start_offset, end=end_offset).to_owned()
}

///|
#inline
fn expect_map(
  value : Value,
  name : StringView,
  pos : Position,
) -> EnvTable raise FrostError {
  guard value.payload is PMap(MapValue(entries)) else {
    raise type_error(name, "a map", value, pos)
  }
  entries
}

///|
#inline
fn expect_number(
  value : Value,
  name : StringView,
  pos : Position,
) -> Double raise FrostError {
  guard value.payload is PNumber(number) else {
    raise type_error(name, "a number", value, pos)
  }
  number
}

///|
#inline
fn expect_function(
  value : Value,
  name : StringView,
  pos : Position,
) -> Unit raise FrostError {
  guard is_callable(value) else {
    raise type_error(name, "a function", value, pos)
  }
}

///|
#inline
fn expect_integer(
  value : Value,
  name : StringView,
  pos : Position,
) -> Int32 raise FrostError {
  let number = expect_number(value, name, pos)
  if !number.is_finite() ||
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
#inline
fn expect_index(
  value : Value,
  name : StringView,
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
fn try_parse_number(text : StringView) -> Double? {
  let value : Double = @string.parse_double(text.trim()) catch {
    _ => return None
  }
  Some(value)
}

///|
fn builtin_print(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "print", 1)
  interp.print_value(caller, arguments[0], pos)
  Value::nil()
}

///|
fn builtin_println(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, pos, .. } = call
  let count = arguments.length()
  if count == 0 {
    interp.write_char('\n')
    interp.check_output_limit(pos)
  } else if count == 1 {
    interp.print_value(caller, arguments[0], pos)
    interp.write_char('\n')
    interp.check_output_limit(pos)
  } else {
    raise eval_error(pos, "`println` expects 0 or 1 argument(s), got \{count}")
  }
  Value::nil()
}

///|
fn builtin_str(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "str")
  Value::string(interp.display_in(caller, receiver, pos))
}

///|
fn builtin_type(call : BuiltinCall) -> Value raise FrostError {
  let receiver = receiver_of(call)
  expect_no_arguments(call, "type")
  Value::string(receiver.type_name())
}

///|
fn builtin_length(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "length")
  match receiver.payload {
    PString(text) => Value::number(text.char_length().to_double())
    PVector(VectorValue(items)) => Value::number(items.length().to_double())
    PMap(MapValue(entries)) => Value::number(entries.length().to_double())
    _ => raise type_error("length", "a string, vector or map", receiver, pos)
  }
}

///|
/// `get` follows the standard library: an index or key that is not there is
/// `nil`, not an error. A string or vector index may be negative; a missing or
/// out-of-range index answers `nil` rather than raising.
fn builtin_get(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "get", 1)
  match receiver.payload {
    PString(text) => {
      let index = expect_integer(arguments[0], "get", pos)
      text
      .get_char(index)
      .map(char => Value::string(char.to_string()))
      .unwrap_or(Value::nil())
    }
    PVector(VectorValue(items)) => {
      let index = expect_integer(arguments[0], "get", pos)
      items.get(index).unwrap_or(Value::nil())
    }
    PMap(MapValue(entries)) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      entries.get(key).unwrap_or(Value::nil())
    }
    _ => raise type_error("get", "a string, vector or map", receiver, pos)
  }
}

///|
fn builtin_push(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "push", 1)
  let items = expect_vector(receiver, "push", pos)
  Value::vector(items.push(arguments[0]))
}

///|
fn builtin_pop(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "pop")
  let items = expect_vector(receiver, "pop", pos)
  items.pop().map(Value::vector).unwrap_or(Value::nil())
}

///|
fn builtin_peek(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "peek")
  let items = expect_vector(receiver, "peek", pos)
  items.peek().unwrap_or(Value::nil())
}

///|
fn builtin_concat(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "concat", 1)
  match receiver.payload {
    PVector(VectorValue(first)) => {
      let second = expect_vector(arguments[0], "concat", pos)
      Value::vector(first.concat(second))
    }
    PString(text) => {
      let suffix = expect_string(arguments[0], "concat", pos)
      Value::string(text + suffix)
    }
    _ => raise type_error("concat", "a vector or string", receiver, pos)
  }
}

///|
fn builtin_slice(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "slice", 2)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let start = expect_integer(arguments[0], "slice", pos)
      let end = expect_integer(arguments[1], "slice", pos)
      if start < 0 || start > end || end > items.length() {
        raise eval_error(
          pos,
          "`slice` range \{start}..\{end} is out of bounds for a vector of length \{items.length()}",
        )
      }
      Value::vector(items.slice(start, end))
    }
    PString(text) => {
      let start = expect_integer(arguments[0], "slice", pos)
      let end = expect_integer(arguments[1], "slice", pos)
      let length = text.char_length()
      if start < 0 || start > end || end > length {
        raise eval_error(
          pos,
          "`slice` range \{start}..\{end} is out of bounds for a string of length \{length}",
        )
      }
      Value::string(char_slice(text, start, end))
    }
    _ => raise type_error("slice", "a vector or string", receiver, pos)
  }
}

///|
fn builtin_take(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "take", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let count = expect_integer(arguments[0], "take", pos)
      Value::vector(items.take(count))
    }
    PString(text) => {
      let count = expect_integer(arguments[0], "take", pos)
      let end = count.clamp(min=0, max=text.char_length())
      Value::string(char_slice(text, 0, end))
    }
    _ => raise type_error("take", "a vector or string", receiver, pos)
  }
}

///|
fn builtin_drop(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "drop", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let count = expect_integer(arguments[0], "drop", pos)
      Value::vector(items.drop(count))
    }
    PString(text) => {
      let count = expect_integer(arguments[0], "drop", pos)
      let length = text.char_length()
      let start = count.clamp(min=0, max=length)
      Value::string(char_slice(text, start, length))
    }
    _ => raise type_error("drop", "a vector or string", receiver, pos)
  }
}

///|
fn builtin_rev(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "rev")
  match receiver.payload {
    PVector(VectorValue(items)) => Value::vector(items.rev())
    PString(text) => Value::string(text.rev())
    _ => raise type_error("rev", "a vector or string", receiver, pos)
  }
}

///|
fn builtin_is_empty(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "is_empty")
  match receiver.payload {
    PString(text) => Value::boolean(text.is_empty())
    PVector(VectorValue(items)) => Value::boolean(items.is_empty())
    PMap(MapValue(entries)) => Value::boolean(entries.is_empty())
    _ => raise type_error("is_empty", "a string, vector or map", receiver, pos)
  }
}

///|
fn builtin_make(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "make", 2)
  let count = expect_index(arguments[0], "make", pos)
  check_item_limit("make", count.to_int64(), pos)
  Value::vector(@vector.make(count, arguments[1]))
}

///|
fn builtin_makei(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "makei", 2)
  let count = expect_index(arguments[0], "makei", pos)
  expect_function(arguments[1], "makei", pos)
  check_item_limit("makei", count.to_int64(), pos)
  let function = arguments[1]
  let call_arguments : Array[Value] = [Value::nil()]
  Value::vector(
    @vector.makei(count, index => {
      call_arguments[0] = Value::number(index.to_double())
      call_function(
        interp,
        caller,
        function,
        call_arguments,
        pos,
        name="callback",
      )
    }),
  )
}

///|
fn builtin_singleton(call : BuiltinCall) -> Value raise FrostError {
  let arguments = expect_arguments(call, "singleton", 1)
  Value::vector(@vector.singleton(arguments[0]))
}

///|
fn builtin_map(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "map", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "map", pos)
      let function = arguments[0]
      // One argument array for the whole run: `apply` finishes with it before
      // the next element, so the slot can be rewritten instead of allocating an
      // array per element.
      let call_arguments : Array[Value] = [Value::nil()]
      Value::vector(
        items.map(item => {
          call_arguments[0] = item
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          )
        }),
      )
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "map", pos)
      let function = arguments[0]
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      Value::map(
        entries.map((key, value) => {
          call_arguments[0] = Value::string(key)
          call_arguments[1] = value
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          )
        }),
      )
    }
    _ => raise type_error("map", "a vector or map", receiver, pos)
  }
}

///|
fn builtin_filter(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "filter", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      expect_function(arguments[0], "filter", pos)
      let function = arguments[0]
      let call_arguments : Array[Value] = [Value::nil()]
      Value::vector(
        items.filter(item => {
          call_arguments[0] = item
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          ).is_truthy()
        }),
      )
    }
    PMap(MapValue(entries)) => {
      expect_function(arguments[0], "filter", pos)
      let function = arguments[0]
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      Value::map(
        entries.filter((key, value) => {
          call_arguments[0] = Value::string(key)
          call_arguments[1] = value
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          ).is_truthy()
        }),
      )
    }
    _ => raise type_error("filter", "a vector or map", receiver, pos)
  }
}

///|
fn builtin_fold(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "fold", 2)
  let initial = arguments[0]
  expect_function(arguments[1], "fold", pos)
  let function = arguments[1]
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      items.fold(init=initial, (accumulator, item) => {
        call_arguments[0] = accumulator
        call_arguments[1] = item
        call_function(
          interp,
          caller,
          function,
          call_arguments,
          pos,
          name="callback",
        )
      })
    }
    PMap(MapValue(entries)) => {
      let call_arguments : Array[Value] = [
        Value::nil(),
        Value::nil(),
        Value::nil(),
      ]
      entries.fold(init=initial, (accumulator, key, value) => {
        call_arguments[0] = accumulator
        call_arguments[1] = Value::string(key)
        call_arguments[2] = value
        call_function(
          interp,
          caller,
          function,
          call_arguments,
          pos,
          name="callback",
        )
      })
    }
    _ => raise type_error("fold", "a vector or map", receiver, pos)
  }
}

///|
/// Walk a collection for what the callback does: a vector hands it the element, a
/// map its key and value in key order. The walk builds nothing and answers nil;
/// `fold` is the one that accumulates, and the callback gets one argument array
/// for the whole walk, the way `map` and `fold` do.
fn builtin_each(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "each", 1)
  expect_function(arguments[0], "each", pos)
  let function = arguments[0]
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let call_arguments : Array[Value] = [Value::nil()]
      items.each(item => {
        call_arguments[0] = item
        ignore(
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          ),
        )
      })
    }
    PMap(MapValue(entries)) => {
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      entries.each((key, value) => {
        call_arguments[0] = Value::string(key)
        call_arguments[1] = value
        ignore(
          call_function(
            interp,
            caller,
            function,
            call_arguments,
            pos,
            name="callback",
          ),
        )
      })
    }
    _ => raise type_error("each", "a vector or map", receiver, pos)
  }
  Value::nil()
}

///|
/// Sort `items` in place with the standard library's stable sort. The comparator
/// may raise, because an ordering reads an env's `key`, which is Frost code; the
/// first failure is saved, later comparisons become no-ops so no more Frost code
/// runs, and the error is raised after the sort returns.
fn[A] sort_values(
  items : Array[A],
  compare : (A, A) -> Int32 raise FrostError,
) -> Unit raise FrostError {
  let mut failure : FrostError? = None
  let view = items.mut_view()
  view.stable_sort_by((left, right) => {
    if failure is Some(_) {
      0
    } else {
      compare(left, right) catch {
        error => {
          failure = Some(error)
          0
        }
      }
    }
  })
  guard failure is Some(error) else { return }
  raise error
}

///|
/// Whether `value` is a number with a place in the order: NaN has none.
#inline
fn is_ordered_number(value : Value) -> Bool {
  value.payload is PNumber(number) && !number.is_nan()
}

///|
/// Compare two values that passed `is_ordered_number`.
#inline
fn compare_ordered_numbers(left : Value, right : Value) -> Int32 {
  match (left.payload, right.payload) {
    (PNumber(a), PNumber(b)) => a.compare(b)
    _ => abort("only ordered numbers compare here")
  }
}

///|
/// Compare entries whose keys passed `is_ordered_number`.
#inline
fn compare_ordered_entries(
  left : (Value, Value),
  right : (Value, Value),
) -> Int32 {
  compare_ordered_numbers(left.0, right.0)
}

///|
/// `sort` puts a vector in the order `<` reads, so the two cannot disagree:
/// `nil` first, then a bool, a number, a string, a vector and a map, and within
/// one type by contents. A value with no place in that order — a function, an env
/// whose `key` chain ends nowhere, NaN — is reported, the way `<` reports it.
fn builtin_sort(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "sort")
  let items = expect_vector(receiver, "sort", pos).to_array()
  if items.all(is_ordered_number) {
    let view = items.mut_view()
    view.stable_sort_by(compare_ordered_numbers)
  } else {
    let compare : (Value, Value) -> Int32 raise FrostError = (left, right) => {
      compare_values(interp, caller, left, right, "sort", pos, 0)
    }
    sort_values(items, compare)
  }
  Value::vector(@vector.from_array(items))
}

///|
/// `sort_by` orders a vector by what the function answers rather than by the
/// elements themselves: the function runs once per element, and `sort` compares
/// the answers, so an answer that is costly to build is built once. Elements
/// whose answers are equal keep the order the vector had.
fn builtin_sort_by(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "sort_by", 1)
  let items = expect_vector(receiver, "sort_by", pos)
  expect_function(arguments[0], "sort_by", pos)
  let function = arguments[0]
  let call_arguments : Array[Value] = [Value::nil()]
  let entries : Array[(Value, Value)] = Array(capacity=items.length())
  let mut numeric = true
  for item in items {
    call_arguments[0] = item
    let key = call_function(
      interp,
      caller,
      function,
      call_arguments,
      pos,
      name="callback",
    )
    numeric = numeric && is_ordered_number(key)
    entries.push((key, item))
  }
  if numeric {
    let view = entries.mut_view()
    view.stable_sort_by(compare_ordered_entries)
  } else {
    let compare : ((Value, Value), (Value, Value)) -> Int32 raise FrostError = (
      left,
      right,
    ) => compare_values(interp, caller, left.0, right.0, "sort_by", pos, 0)
    sort_values(entries, compare)
  }
  Value::vector(@vector.from_iter(entries.iter().map(entry => entry.1)))
}

///|
fn builtin_range(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "range", 2)
  let start = expect_integer(arguments[0], "range", pos)
  let end = expect_integer(arguments[1], "range", pos)
  let length = end.to_int64() - start.to_int64()
  check_item_limit("range", length, pos)
  let count = length.clamp(min=0, max=MAX_ITEMS.to_int64()).to_int()
  Value::vector(
    @vector.makei(count, index => Value::number((start + index).to_double())),
  )
}

///|
fn builtin_contains(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "contains", 1)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      // An env's `key` is what makes it equal, so the element it makes equal counts
      // here the way `==` counts it.
      let needle = arguments[0]
      Value::boolean(
        items
        .iter()
        .any(item => values_equal(interp, caller, item, needle, pos)),
      )
    }
    PMap(MapValue(entries)) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      Value::boolean(entries.contains(key))
    }
    PString(text) => {
      let needle = expect_string(arguments[0], "contains", pos)
      Value::boolean(text.contains(needle.to_string_view()))
    }
    _ =>
      raise type_error(
        "contains", "a vector, map or string as its first argument", receiver, pos,
      )
  }
}

///|
/// `set` updates one place in a collection: an index of a vector or a key of a
/// map, wrapping `Vector::set` and the immutable `SortedMap::insert`. It answers
/// the updated collection, which an index assignment uses as the new subject.
/// A vector index must be a non-negative integer inside the vector; a map key
/// is normalized like any map key.
fn builtin_set(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "set", 2)
  match receiver.payload {
    PVector(VectorValue(items)) => {
      let index = expect_index(arguments[0], "set", pos)
      if index >= items.length() {
        raise eval_error(
          pos,
          "`set` index \{index} is out of range for a vector of length \{items.length()}",
        )
      }
      Value::vector(items.set(index, arguments[1]))
    }
    PMap(MapValue(entries)) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      Value::map(entries.insert(key, arguments[1]))
    }
    _ => raise type_error("set", "a vector or map", receiver, pos)
  }
}

///|
fn builtin_merge(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "merge", 1)
  let entries = expect_map(receiver, "merge", pos)
  let other = expect_map(arguments[0], "merge", pos)
  Value::map(entries.merge(other))
}

///|
fn builtin_remove(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "remove", 1)
  let entries = expect_map(receiver, "remove", pos)
  let key = map_key_of(interp, caller, arguments[0], pos)
  Value::map(entries.remove(key))
}

///|
fn builtin_keys(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "keys")
  let entries = expect_map(receiver, "keys", pos)
  Value::vector(@vector.from_iter(entries.keys().map(Value::string)))
}

///|
fn builtin_values(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "values")
  let entries = expect_map(receiver, "values", pos)
  Value::vector(@vector.from_iter(entries.values()))
}

///|
fn builtin_split(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "split", 1)
  let text = expect_string(receiver, "split", pos)
  let separator = expect_string(arguments[0], "split", pos)
  Value::vector(
    @vector.from_iter(
      text
      .split(separator.to_string_view())
      .map(part => Value::string(part.to_owned())),
    ),
  )
}

///|
fn builtin_join(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "join", 1)
  let items = expect_vector(receiver, "join", pos)
  let separator = expect_string(arguments[0], "join", pos)
  let separator_view = separator.to_string_view()
  let builder = StringBuilder()
  items.eachi((index, item) => {
    if index > 0 {
      builder.write_stringview(separator_view)
    }
    builder.write_string(expect_string(item, "join", pos))
  })
  Value::string(builder.to_string())
}

///|
fn builtin_trim(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "trim")
  Value::string(expect_string(receiver, "trim", pos).trim().to_owned())
}

///|
fn builtin_trim_start(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "trim_start")
  Value::string(
    expect_string(receiver, "trim_start", pos).trim_start().to_owned(),
  )
}

///|
fn builtin_trim_end(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "trim_end")
  Value::string(expect_string(receiver, "trim_end", pos).trim_end().to_owned())
}

///|
fn builtin_to_upper(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "to_upper")
  Value::string(expect_string(receiver, "to_upper", pos).to_upper())
}

///|
fn builtin_to_lower(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "to_lower")
  Value::string(expect_string(receiver, "to_lower", pos).to_lower())
}

///|
fn builtin_has_prefix(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "has_prefix", 1)
  let text = expect_string(receiver, "has_prefix", pos)
  let prefix = expect_string(arguments[0], "has_prefix", pos)
  Value::boolean(text.has_prefix(prefix.to_string_view()))
}

///|
fn builtin_has_suffix(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "has_suffix", 1)
  let text = expect_string(receiver, "has_suffix", pos)
  let suffix = expect_string(arguments[0], "has_suffix", pos)
  Value::boolean(text.has_suffix(suffix.to_string_view()))
}

///|
fn builtin_replace(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "replace", 2)
  let text = expect_string(receiver, "replace", pos)
  let old = expect_string(arguments[0], "replace", pos)
  let replacement = expect_string(arguments[1], "replace", pos)
  Value::string(
    text.replace(old=old.to_string_view(), new=replacement.to_string_view()),
  )
}

///|
fn builtin_replace_all(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "replace_all", 2)
  let text = expect_string(receiver, "replace_all", pos)
  let old = expect_string(arguments[0], "replace_all", pos)
  let replacement = expect_string(arguments[1], "replace_all", pos)
  Value::string(
    text.replace_all(old=old.to_string_view(), new=replacement.to_string_view()),
  )
}

///|
fn builtin_repeat(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "repeat", 1)
  let text = expect_string(receiver, "repeat", pos)
  let count = expect_index(arguments[0], "repeat", pos)
  Value::string(text.repeat(count))
}

///|
fn builtin_parse_number(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "parse_number")
  try_parse_number(expect_string(receiver, "parse_number", pos))
  .map(Value::number)
  .unwrap_or(Value::nil())
}

///|
fn builtin_abs(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "abs")
  Value::number(expect_number(receiver, "abs", pos).abs())
}

///|
fn builtin_ceil(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "ceil")
  Value::number(expect_number(receiver, "ceil", pos).ceil())
}

///|
fn builtin_floor(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "floor")
  Value::number(expect_number(receiver, "floor", pos).floor())
}

///|
fn builtin_round(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "round")
  Value::number(expect_number(receiver, "round", pos).round())
}

///|
fn builtin_trunc(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "trunc")
  Value::number(expect_number(receiver, "trunc", pos).trunc())
}

///|
fn builtin_sqrt(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "sqrt")
  Value::number(expect_number(receiver, "sqrt", pos).sqrt())
}

///|
fn builtin_signum(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "signum")
  Value::number(expect_number(receiver, "signum", pos).signum())
}

///|
fn builtin_is_nan(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "is_nan")
  Value::boolean(expect_number(receiver, "is_nan", pos).is_nan())
}

///|
fn builtin_is_inf(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "is_inf")
  Value::boolean(expect_number(receiver, "is_inf", pos).is_inf())
}

///|
fn builtin_is_finite(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "is_finite")
  Value::boolean(expect_number(receiver, "is_finite", pos).is_finite())
}

///|
fn builtin_min(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "min", 1)
  let first = expect_number(receiver, "min", pos)
  let second = expect_number(arguments[0], "min", pos)
  Value::number(first.min(second))
}

///|
fn builtin_max(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "max", 1)
  let first = expect_number(receiver, "max", pos)
  let second = expect_number(arguments[0], "max", pos)
  Value::number(first.max(second))
}

///|
fn builtin_clamp(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "clamp", 2)
  let number = expect_number(receiver, "clamp", pos)
  let low = expect_number(arguments[0], "clamp", pos)
  let high = expect_number(arguments[1], "clamp", pos)
  Value::number(number.clamp(min=low, max=high))
}

///|
/// Record a recoverable failure reason in the interpreter's error slot and
/// answer nil. Rendering the message follows the ordinary display rules.
fn builtin_fail(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "fail", 1)
  let text = interp.display_in(caller, arguments[0], pos)
  interp.record_failure(text)
  Value::nil()
}

///|
/// Answer the text recorded by the most recent `fail`, or nil when none has
/// been recorded. Reading the slot leaves it unchanged.
fn builtin_why(call : BuiltinCall) -> Value raise FrostError {
  let { interp, .. } = call
  expect_no_arguments(call, "why")
  interp.failure_reason().map(Value::string).unwrap_or(Value::nil())
}
