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
/// The implementation of a builtin: it receives the call record and answers a
/// value, raising what a Frost program can raise.
type BuiltinFn = (BuiltinCall) -> Value raise FrostError

///|
/// One row of a builtin table: the name, what the builtin reads, and its
/// implementation.
type BuiltinEntry = (String, BuiltinShape, BuiltinFn)

///|
/// The most items a builtin will build in one call. A program asks for the
/// length, so the interpreter has to refuse one that would exhaust memory.
const MAX_ITEMS : Int32 = 1_000_000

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
    ("keys", Pure, builtin_keys),
    ("values", Pure, builtin_values),
    ("split", Pure, builtin_split),
    ("join", Pure, builtin_join),
    ("trim", Pure, builtin_trim),
    ("upper", Pure, builtin_upper),
    ("lower", Pure, builtin_lower),
    ("substring", Pure, builtin_substring),
    ("starts_with", Pure, builtin_starts_with),
    ("ends_with", Pure, builtin_ends_with),
    ("parse_number", Pure, builtin_parse_number),
    ("abs", Pure, builtin_abs),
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
    ("min", Pure, builtin_min),
    ("max", Pure, builtin_max),
    ("assert", Pure, builtin_assert),
    ("error", Pure, builtin_error),
  ]
}

///|
/// The table the program starts from: every builtin under its `&` name, built
/// in a single pass instead of one insertion per name.
///
/// It becomes the initial environment — the builtins and nothing else, frozen
/// — and the program runs in a frame over it, with the builtins themselves as
/// its subject, so `self` is that environment. The program's frame grows from
/// there; this table never does.
fn builtin_environment() -> @sorted_map.SortedMap[String, Value] {
  @sorted_map.from_iter(
    method_builtins()
    .iter()
    .concat(plain_builtins().iter())
    .map(entry => {
      let (name, shape, body) = entry
      ("&" + name, Value::function(Builtin(name, shape, body)))
    }),
  )
}

///|
/// The table every interpreter starts from, built once for the whole program.
/// Nothing in it is per-interpreter — a builtin carries its name, its shape and
/// its implementation, and the table is immutable — so a `new` shares it and
/// only the frame that grows on top of it belongs to that interpreter. Building
/// it per interpreter would cost some forty closures and a map each time a REPL
/// starts or a host runs one more program.
let builtin_table : @sorted_map.SortedMap[String, Value] = builtin_environment()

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
/// The value the call is about: what a dot handed over, or else `self` in the
/// frame that wrote the call. Every frame carries a subject — the program's is the
/// builtin environment — so a bare call always has one, and a frame whose subject
/// is an env answers the environment it has built, the way reading `self` does.
#inline
fn receiver_of(call : BuiltinCall) -> Value {
  if call.receiver is Some(value) {
    value
  } else {
    call.caller.subject_value()
  }
}

///|
/// The arguments a call wrote, after checking how many. A method call does not
/// count its receiver: it is not in this array, so `$xs.get(1)` wrote one
/// argument and `$xs.get` wrote none.
fn expect_arguments(
  call : BuiltinCall,
  name : StringView,
  expected : Int32,
) -> Array[Value] raise FrostError {
  if call.arguments.length() != expected {
    arity_error(name, expected, call.arguments.length(), call.pos)
  }
  call.arguments
}

///|
/// A method that takes no arguments of its own: the receiver is the only value
/// the call carries, so no argument array is built.
fn expect_no_arguments(
  call : BuiltinCall,
  name : StringView,
) -> Unit raise FrostError {
  if !call.arguments.is_empty() {
    arity_error(name, 0, call.arguments.length(), call.pos)
  }
}

///|
fn expect_vector(
  value : Value,
  name : StringView,
  pos : Position,
) -> @vector.Vector[Value] raise FrostError {
  guard value is VVector(items) else {
    raise eval_error(
      pos,
      "`\{name}` expects a vector, got \{value.type_name()}",
    )
  }
  items
}

///|
fn expect_string(
  value : Value,
  name : StringView,
  pos : Position,
) -> String raise FrostError {
  guard value is VString(text) else {
    raise eval_error(
      pos,
      "`\{name}` expects a string, got \{value.type_name()}",
    )
  }
  text
}

///|
fn expect_map(
  value : Value,
  name : StringView,
  pos : Position,
) -> @sorted_map.SortedMap[String, Value] raise FrostError {
  guard value is VMap(entries) else {
    raise eval_error(pos, "`\{name}` expects a map, got \{value.type_name()}")
  }
  entries
}

///|
fn expect_number(
  value : Value,
  name : StringView,
  pos : Position,
) -> Double raise FrostError {
  guard value is VNumber(number) else {
    raise eval_error(
      pos,
      "`\{name}` expects a number, got \{value.type_name()}",
    )
  }
  number
}

///|
fn expect_function(
  value : Value,
  name : StringView,
  pos : Position,
) -> Unit raise FrostError {
  guard value is VRef(_) else {
    raise eval_error(
      pos,
      "`\{name}` expects a function, got \{value.type_name()}",
    )
  }
}

///|
fn expect_integer(
  value : Value,
  name : StringView,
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
fn try_parse_number(text : String) -> Double? {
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
  receiver_of(call)
}

///|
fn builtin_println(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, arguments, pos, .. } = call
  match arguments {
    [] => interp.write("\n")
    [value] => {
      interp.print_value(caller, value, pos)
      interp.write("\n")
    }
    _ =>
      raise eval_error(
        pos,
        "`println` expects 0 or 1 argument(s), got \{arguments.length()}",
      )
  }
  receiver_of(call)
}

///|
fn builtin_str(call : BuiltinCall) -> Value raise FrostError {
  let receiver = receiver_of(call)
  expect_no_arguments(call, "str")
  Value::string(call.interp.display_in(call.caller, receiver, call.pos))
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
  match receiver {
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
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "get", 1)
  match receiver {
    VVector(items) => {
      let index = expect_integer(arguments[0], "get", pos)
      items.get(index).unwrap_or(Value::nil())
    }
    VMap(entries) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      entries.get(key).unwrap_or(Value::nil())
    }
    _ =>
      raise eval_error(
        pos,
        "`get` expects a vector or map, got \{receiver.type_name()}",
      )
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
  if items.pop() is Some(rest) {
    Value::vector(rest)
  } else {
    Value::nil()
  }
}

///|
fn builtin_peek(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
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
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "concat", 1)
  let first = expect_vector(receiver, "concat", pos)
  let second = expect_vector(arguments[0], "concat", pos)
  Value::vector(first.concat(second))
}

///|
fn builtin_slice(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "slice", 2)
  let items = expect_vector(receiver, "slice", pos)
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

///|
fn builtin_take(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "take", 1)
  let items = expect_vector(receiver, "take", pos)
  let count = expect_integer(arguments[0], "take", pos)
  Value::vector(items.take(count))
}

///|
fn builtin_drop(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "drop", 1)
  let items = expect_vector(receiver, "drop", pos)
  let count = expect_integer(arguments[0], "drop", pos)
  Value::vector(items.drop(count))
}

///|
fn builtin_rev(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "rev")
  Value::vector(expect_vector(receiver, "rev", pos).rev())
}

///|
fn builtin_is_empty(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "is_empty")
  match receiver {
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
  let { pos, .. } = call
  let arguments = expect_arguments(call, "make", 2)
  let count = expect_index(arguments[0], "make", pos)
  if count > MAX_ITEMS {
    raise eval_error(
      pos,
      "`make` would create \{count} items; the limit is \{MAX_ITEMS}",
    )
  }
  Value::vector(@vector.make(count, arguments[1]))
}

///|
fn builtin_makei(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "makei", 2)
  let count = expect_index(arguments[0], "makei", pos)
  expect_function(arguments[1], "makei", pos)
  if count > MAX_ITEMS {
    raise eval_error(
      pos,
      "`makei` would create \{count} items; the limit is \{MAX_ITEMS}",
    )
  }
  let function = arguments[1]
  Value::vector(
    @vector.makei(count, index => {
      call_function(
        interp,
        caller,
        function,
        [Value::number(index.to_double())],
        pos,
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
  let items = expect_vector(receiver, "map", pos)
  expect_function(arguments[0], "map", pos)
  let function = arguments[0]
  // One argument array for the whole run: `apply` finishes with it before the
  // next element, so the slot can be rewritten instead of allocating an array
  // per element.
  let call_arguments : Array[Value] = [Value::nil()]
  Value::vector(
    items.map(item => {
      call_arguments[0] = item
      call_function(interp, caller, function, call_arguments, pos)
    }),
  )
}

///|
fn builtin_filter(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "filter", 1)
  let items = expect_vector(receiver, "filter", pos)
  expect_function(arguments[0], "filter", pos)
  let function = arguments[0]
  let call_arguments : Array[Value] = [Value::nil()]
  Value::vector(
    items.filter(item => {
      call_arguments[0] = item
      call_function(interp, caller, function, call_arguments, pos).is_truthy()
    }),
  )
}

///|
fn builtin_fold(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "fold", 2)
  let initial = arguments[0]
  expect_function(arguments[1], "fold", pos)
  let function = arguments[1]
  match receiver {
    VVector(items) => {
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      items.fold(init=initial, (accumulator, item) => {
        call_arguments[0] = accumulator
        call_arguments[1] = item
        call_function(interp, caller, function, call_arguments, pos)
      })
    }
    VMap(entries) => {
      let call_arguments : Array[Value] = [
        Value::nil(),
        Value::nil(),
        Value::nil(),
      ]
      entries.fold(init=initial, (accumulator, key, value) => {
        call_arguments[0] = accumulator
        call_arguments[1] = Value::string(key)
        call_arguments[2] = value
        call_function(interp, caller, function, call_arguments, pos)
      })
    }
    _ =>
      raise eval_error(
        pos,
        "`fold` expects a vector or map, got \{receiver.type_name()}",
      )
  }
}

///|
/// Walk a collection for what the callback does: a vector hands it the element, a
/// map its key and value in key order. Like a block's expression statements, an
/// env a callback answers is applied to the environment the next call runs in;
/// the walk answers the last non-nil result (or `nil` when none answered one).
/// `fold` is the one that accumulates, and the callback gets one argument array
/// for the whole walk, the way `map` and `fold` do.
fn builtin_each(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "each", 1)
  expect_function(arguments[0], "each", pos)
  let function = arguments[0]
  let mut current = caller
  let mut answer = Value::nil()
  match receiver {
    VVector(items) => {
      let call_arguments : Array[Value] = [Value::nil()]
      items.each(item => {
        call_arguments[0] = item
        let result = call_function(
          interp, current, function, call_arguments, pos,
        )
        if !result.is_nil() {
          if result is VEnv(_) {
            current = with_env(interp, current, result)
          }
          answer = result
        }
      })
    }
    VMap(entries) => {
      let call_arguments : Array[Value] = [Value::nil(), Value::nil()]
      entries.each((key, value) => {
        call_arguments[0] = Value::string(key)
        call_arguments[1] = value
        let result = call_function(
          interp, current, function, call_arguments, pos,
        )
        if !result.is_nil() {
          if result is VEnv(_) {
            current = with_env(interp, current, result)
          }
          answer = result
        }
      })
    }
    _ =>
      raise eval_error(
        pos,
        "`each` expects a vector or map, got \{receiver.type_name()}",
      )
  }
  answer
}

///|
/// Merge the runs `[start, middle)` and `[middle, stop)` of `source` into
/// `target`. An equal pair takes from the left run, so equal elements keep the
/// order they came in.
fn[A] merge_runs(
  source : Array[A],
  target : Array[A],
  start : Int32,
  middle : Int32,
  stop : Int32,
  compare : (A, A) -> Int32 raise FrostError,
) -> Unit raise FrostError {
  let mut left = start
  let mut right = middle
  let mut index = start
  while left < middle && right < stop {
    if compare(source[left], source[right]) <= 0 {
      target[index] = source[left]
      left += 1
    } else {
      target[index] = source[right]
      right += 1
    }
    index += 1
  }
  while left < middle {
    target[index] = source[left]
    left += 1
    index += 1
  }
  while right < stop {
    target[index] = source[right]
    right += 1
    index += 1
  }
}

///|
/// Sort `items`, using `scratch` as a workspace of the same length, and answer the
/// buffer that ended up holding the result: the two swap roles, so no pass
/// allocates. Runs of one more element merge on every pass, and the comparator may
/// raise, because an ordering reads an env's `key`, which is Frost code. The
/// standard library's `sort_by` takes a comparator that cannot raise, and
/// recursing instead would copy the items once per level.
fn[A] sort_values(
  items : Array[A],
  scratch : Array[A],
  compare : (A, A) -> Int32 raise FrostError,
) -> Array[A] raise FrostError {
  let count = items.length()
  if count <= 1 {
    return items
  }
  let mut source = items
  let mut target = scratch
  let mut width = 1
  while width < count {
    let mut start = 0
    while start < count {
      let middle = if start + width < count { start + width } else { count }
      let wide = start + width * 2
      let stop = if wide < count { wide } else { count }
      merge_runs(source, target, start, middle, stop, compare)
      start = wide
    }
    let merged = source
    source = target
    target = merged
    width *= 2
  }
  source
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
  let scratch : Array[Value] = Array::make(items.length(), Value::nil())
  let compare : (Value, Value) -> Int32 raise FrostError = (left, right) => {
    compare_values(interp, caller, left, right, "sort", pos, 0)
  }
  Value::vector(@vector.from_array(sort_values(items, scratch, compare)))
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
  let entries : Array[(Value, Value)] = []
  for item in items {
    call_arguments[0] = item
    let key = call_function(interp, caller, function, call_arguments, pos)
    entries.push((key, item))
  }
  let scratch : Array[(Value, Value)] = Array::make(
    entries.length(),
    (Value::nil(), Value::nil()),
  )
  let compare : ((Value, Value), (Value, Value)) -> Int32 raise FrostError = (
    left,
    right,
  ) => compare_values(interp, caller, left.0, right.0, "sort_by", pos, 0)
  let sorted = sort_values(entries, scratch, compare)
  Value::vector(@vector.from_array(sorted.map(entry => entry.1)))
}

///|
fn builtin_range(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "range", 2)
  let start = expect_integer(arguments[0], "range", pos)
  let end = expect_integer(arguments[1], "range", pos)
  let length = end.to_int64() - start.to_int64()
  if length > MAX_ITEMS.to_int64() {
    raise eval_error(
      pos,
      "`range` would create \{length} items; the limit is \{MAX_ITEMS}",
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
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "contains", 1)
  match receiver {
    VVector(items) => {
      // An env's `key` is what makes it equal, so the element it makes equal counts
      // here the way `==` counts it.
      let needle = arguments[0]
      let mut found = false
      for item in items {
        if values_equal(interp, caller, item, needle, pos) {
          found = true
          break
        }
      }
      Value::boolean(found)
    }
    VMap(entries) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      Value::boolean(entries.contains(key))
    }
    VString(text) => {
      let needle = expect_string(arguments[0], "contains", pos)
      Value::boolean(text.contains(needle.to_string_view()))
    }
    _ =>
      raise eval_error(
        pos,
        "`contains` expects a vector, map or string as its first argument, got \{receiver.type_name()}",
      )
  }
}

///|
/// `set` updates one place in a collection: an index of a vector or a key of
/// a map, like the standard library's `Vector::set` and `SortedMap::insert`.
fn builtin_set(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "set", 2)
  match receiver {
    VVector(items) => {
      let index = expect_index(arguments[0], "set", pos)
      if index >= items.length() {
        raise eval_error(
          pos,
          "`set` index \{index} is out of range for a vector of length \{items.length()}",
        )
      }
      Value::vector(items.set(index, arguments[1]))
    }
    VMap(entries) => {
      let key = map_key_of(interp, caller, arguments[0], pos)
      Value::map(entries.insert(key, arguments[1]))
    }
    _ =>
      raise eval_error(
        pos,
        "`set` expects a vector or map, got \{receiver.type_name()}",
      )
  }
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
  // The map's own key iterator feeds the vector directly.
  Value::vector(
    @vector.from_iter(entries.keys().map(key => Value::string(key))),
  )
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
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "join", 1)
  let items = expect_vector(receiver, "join", pos)
  let separator = expect_string(arguments[0], "join", pos)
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
  let receiver = receiver_of(call)
  expect_no_arguments(call, "trim")
  let text = expect_string(receiver, "trim", pos)
  Value::string(text.trim().to_owned())
}

///|
fn builtin_upper(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "upper")
  Value::string(expect_string(receiver, "upper", pos).to_upper())
}

///|
fn builtin_lower(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  expect_no_arguments(call, "lower")
  Value::string(expect_string(receiver, "lower", pos).to_lower())
}

///|
fn builtin_substring(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "substring", 2)
  let text = expect_string(receiver, "substring", pos)
  let start = expect_index(arguments[0], "substring", pos)
  let end = expect_index(arguments[1], "substring", pos)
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
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "starts_with", 1)
  let text = expect_string(receiver, "starts_with", pos)
  let prefix = expect_string(arguments[0], "starts_with", pos)
  Value::boolean(text.has_prefix(prefix.to_string_view()))
}

///|
fn builtin_ends_with(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
  let arguments = expect_arguments(call, "ends_with", 1)
  let text = expect_string(receiver, "ends_with", pos)
  let suffix = expect_string(arguments[0], "ends_with", pos)
  Value::boolean(text.has_suffix(suffix.to_string_view()))
}

///|
fn builtin_parse_number(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let receiver = receiver_of(call)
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
  let receiver = receiver_of(call)
  expect_no_arguments(call, "abs")
  Value::number(expect_number(receiver, "abs", pos).abs())
}

///|
fn builtin_min(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "min", 2)
  let first = expect_number(arguments[0], "min", pos)
  let second = expect_number(arguments[1], "min", pos)
  Value::number(if first < second { first } else { second })
}

///|
fn builtin_max(call : BuiltinCall) -> Value raise FrostError {
  let { pos, .. } = call
  let arguments = expect_arguments(call, "max", 2)
  let first = expect_number(arguments[0], "max", pos)
  let second = expect_number(arguments[1], "max", pos)
  Value::number(if first > second { first } else { second })
}

///|
fn builtin_assert(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "assert", 2)
  if arguments[0].is_truthy() {
    Value::nil()
  } else {
    let text = interp.display_in(caller, arguments[1], pos)
    raise eval_error(pos, "assertion failed: \{text}")
  }
}

///|
fn builtin_error(call : BuiltinCall) -> Value raise FrostError {
  let { interp, caller, pos, .. } = call
  let arguments = expect_arguments(call, "error", 1)
  let text = interp.display_in(caller, arguments[0], pos)
  raise eval_error(pos, text)
}
