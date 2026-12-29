///|
/// A table of names to values: what a scope binds, what an env value carries,
/// and what a frame's subject or ambient supplies.
type EnvTable = @sorted_map.SortedMap[String, Value]

///|
/// A flat list of name-value pairs, as the scope tables are built from.
type ValueEntries = Array[(String, Value)]

///|
/// An empty scope overlay. Value scopes store only their own names over the
/// shared initial builtin table, so `None` and an empty table are the same.
let empty_env_table : EnvTable = @sorted_map.SortedMap::empty()

///|
/// A private box around an imported container type, so the payload enum can be
/// a value type: a value enum's inline fields must be concrete, and a one-field
/// private enum is a concrete pointer to the abstract container.
#unsafe_cycle_free
priv enum VectorValue {
  VectorValue(@vector.Vector[Value])
}

///|
#unsafe_cycle_free
priv enum MapValue {
  MapValue(EnvTable)
}

///|
/// What a value is: the data its operations, type and display describe.
///
/// A value's scope is not part of this payload: attaching fields or methods
/// leaves the payload — and therefore the value — unchanged. The enum is a
/// value type, so a `Value` block holds the tag and the payload inline instead
/// of a second heap block per number.
#valtype
#unsafe_cycle_free
priv enum Payload {
  PNil
  PBool(Bool)
  PNumber(Double)
  PString(String)
  PVector(VectorValue)
  PMap(MapValue)
  /// A pure scope/namespace value: the payload of an environment value.
  PScope
  /// An opaque handle to a spawned Frost task.
  PTask(TaskHandleValue)
  /// A plain function entry: a definition, a builtin or a host async function.
  PFunction(FuncKind)
}

///|
/// A first-class Frost value: a payload together with the optional scope
/// overlay it carries. `scope = None` means no own names over the shared initial
/// builtin table; a value extended by a dot block or a callable wrapper carries
/// only its own names in that table. `nil` never carries a scope: attaching one
/// to it produces an env value instead.
///
/// The representation is deliberately hidden: user programs can only build
/// values through the language, and library users inspect results through
/// `display` and `type_name`. The type is declared without `pub`, the way the
/// standard library declares its own containers: another package sees the type
/// name and the methods, not the fields.
#unsafe_cycle_free
struct Value {
  payload : Payload
  scope : EnvTable?
}

///|
/// What a function entry is. A `Plain` function stores only its parameter names
/// and body: because Frost uses dynamic scope for plain functions, it carries no
/// captured definition environment and no name either — binding it into the
/// table that holds it does not stamp one on the value. Reading it as a value
/// wraps it into a callable value over the reader's payload and scope. A builtin
/// is the exception: its name is part of what it is, so it carries it.
///
/// A builtin also says what it reads: `Pure` reads only its receiver and its
/// arguments, so the frame a dot would open is unobservable and is not built;
/// `Callback` calls a Frost function, which runs in that frame, so the builtin
/// carries the caller's environment to make that call.
#unsafe_cycle_free
priv enum FuncKind {
  Plain(Array[CoreParam], CoreNode)
  Builtin(String, BuiltinShape, BuiltinFn)
}

///|
/// What a builtin reads beside its arguments.
priv enum BuiltinShape {
  /// Reads the receiver and the arguments only: it never calls back into Frost.
  Pure
  /// Calls a Frost function, which then runs in the frame the dot opened.
  Callback
}

///|
/// `Value` is immutable, so the constants can be shared: every `nil`, `true`
/// and `false` the interpreter produces is one of these three values.
let nil_value : Value = { payload: PNil, scope: None, }

///|
let true_value : Value = { payload: PBool(true), scope: None, }

///|
let false_value : Value = { payload: PBool(false), scope: None, }

///|
/// The `nil` value. Every `nil` the interpreter produces is this shared value.
#inline
pub fn Value::nil() -> Value {
  nil_value
}

///|
/// Build a boolean value; `true` and `false` are shared constants.
#inline
pub fn Value::boolean(value : Bool) -> Value {
  if value {
    true_value
  } else {
    false_value
  }
}

///|
/// The integral range whose numbers are shared as constants: the way a host
/// runtime caches small integers, and equally unobservable here because Frost
/// numbers are immutable and compare by value.
const SMALL_NUMBER_MIN : Int32 = -16

///|
const SMALL_NUMBER_MAX : Int32 = 2048

///|
const SMALL_NUMBER_MIN_DOUBLE : Double = -16.0

///|
const SMALL_NUMBER_MAX_DOUBLE : Double = 2048.0

///|
/// The shared values of the small integral numbers, built once.
let small_numbers : Array[Value] = Array::makei(
  SMALL_NUMBER_MAX - SMALL_NUMBER_MIN + 1,
  index => {
    payload: PNumber((SMALL_NUMBER_MIN + index).to_double()),
    scope: None,
  },
)

///|
/// Build a numeric value, reusing shared constants for small integral numbers.
#inline
pub fn Value::number(value : Double) -> Value {
  if value >= SMALL_NUMBER_MIN_DOUBLE && value <= SMALL_NUMBER_MAX_DOUBLE {
    let whole = value.to_int()
    if whole.to_double() == value && !(value == 0.0 && 1.0 / value < 0.0) {
      return small_numbers[whole - SMALL_NUMBER_MIN]
    }
  }
  { payload: PNumber(value), scope: None, }
}

///|
/// Build a string value.
#inline
pub fn Value::string(value : String) -> Value {
  { payload: PString(value), scope: None, }
}

///|
/// Build a vector value from an array of values. The array is copied, so the
/// host may reuse it after the call.
pub fn Value::from_array(items : Array[Value]) -> Value {
  Value::vector(@vector.from_iter(items.iter()))
}

///|
/// Build a map value from string-keyed entries. Every entry is normalized the
/// way a map literal keys its entries and iteration follows sorted key order.
pub fn Value::from_map(entries : Array[(String, Value)]) -> Value {
  Value::map(@sorted_map.SortedMap(entries))
}

///|
/// Build a pure environment value from its names. Keys are stored as written in
/// the language: `$x` for a value name and `&f` for a callable name.
pub fn Value::from_env(entries : Array[(String, Value)]) -> Value {
  Value::env(@sorted_map.SortedMap(entries))
}

///|
#inline
fn Value::vector(value : @vector.Vector[Value]) -> Value {
  { payload: PVector(VectorValue(value)), scope: None, }
}

///|
#inline
fn Value::map(value : EnvTable) -> Value {
  { payload: PMap(MapValue(value)), scope: None, }
}

///|
/// A pure scope value: its table is the names in scope, its payload is the
/// scope marker. It prints as `<env>`, and it is callable when its scope carries
/// a `&call` field, the way any value can be.
#inline
fn Value::env(value : EnvTable) -> Value {
  { payload: PScope, scope: Some(value), }
}

///|
/// A plain function entry stored in a scope table. Reading it as a value wraps
/// it in a callable value — the reader's payload and scope plus `&call` — so the
/// entry itself stays internal.
#inline
fn Value::function(value : FuncKind) -> Value {
  { payload: PFunction(value), scope: None, }
}

///|
/// The same payload with a new scope table. `nil` cannot carry a scope, so
/// attaching names to it produces a pure env with that scope instead.
#inline
fn Value::with_scope(self : Value, scope : EnvTable) -> Value {
  if self.payload is PNil {
    Value::env(scope)
  } else {
    { payload: self.payload, scope: Some(scope), }
  }
}

///|
/// This value made callable by putting `function` under `&call` in its scope.
/// The payload is untouched for non-`nil` values; a `nil` receiver becomes a
/// callable pure env instead.
#inline
fn Value::with_call(self : Value, base : EnvTable, function : Value) -> Value {
  self.with_scope(base.insert("&call", function))
}

///|
/// The value's scope hook `name`, if its own scope overlay binds one. Literal
/// values have no overlay of their own, so they bind no hooks.
#inline
fn Value::hook(self : Value, name : String) -> Value? {
  if self.scope is Some(table) {
    table.get(name)
  } else {
    None
  }
}

///|
/// Whether this value is a raw function entry (a plain function or a builtin).
/// Raw entries are wrapped as callable values when read as values.
#inline
fn Value::is_function(self : Value) -> Bool {
  self.payload is PFunction(_)
}

///|
/// Whether the value can be called: a plain function entry, a builtin, or a
/// value whose scope binds `&call`.
pub fn Value::is_callable(self : Value) -> Bool {
  is_callable(self)
}

///|
/// The name Frost uses for a value's type in diagnostics and via `type`.
pub fn Value::type_name(self : Value) -> String {
  match self.payload {
    PNil => "nil"
    PBool(_) => "bool"
    PNumber(_) => "number"
    PString(_) => "string"
    PVector(_) => "vector"
    PMap(_) => "map"
    PScope => "env"
    PTask(_) => "task"
    PFunction(_) => "function"
  }
}

///|
/// The string payload of a value, or `None` when it is not a string. A host
/// wrapper uses this to decode arguments received from Frost.
pub fn Value::as_string(self : Value) -> String? {
  match self.payload {
    PString(text) => Some(text)
    _ => None
  }
}

///|
/// The number payload of a value, or `None` when it is not a number.
pub fn Value::as_number(self : Value) -> Double? {
  match self.payload {
    PNumber(number) => Some(number)
    _ => None
  }
}

///|
/// The boolean payload of a value, or `None` when it is not a boolean.
pub fn Value::as_bool(self : Value) -> Bool? {
  match self.payload {
    PBool(value) => Some(value)
    _ => None
  }
}

///|
/// The elements of a vector value, or `None` when it is not a vector.
pub fn Value::as_vector(self : Value) -> Array[Value]? {
  match self.payload {
    PVector(VectorValue(items)) => Some(items.to_array())
    _ => None
  }
}

///|
/// The entries of a map value in sorted key order, or `None` when it is not a
/// map.
pub fn Value::as_map(self : Value) -> Array[(String, Value)]? {
  match self.payload {
    PMap(MapValue(entries)) => Some(entries.to_array())
    _ => None
  }
}

///|
/// The bindings of a pure environment value in sorted name order, or `None`
/// when the value is not an environment.
pub fn Value::as_env(self : Value) -> Array[(String, Value)]? {
  match self.payload {
    PScope => Some(self.scope.unwrap_or(empty_env_table).to_array())
    _ => None
  }
}

///|
/// The binding stored under `name` in this value's scope, or `None` when it has
/// no such binding. Host code names slots as the language does: `$x` for a
/// value and `&f` for a callable.
pub fn Value::get_field(self : Value, name : String) -> Value? {
  self.scope.bind(table => table.get(name))
}

///|
/// Frost's truth rule: only `false` and `nil` are false. Empty collections and
/// zero are truthy, which keeps conditions explicit.
#inline
pub fn Value::is_truthy(self : Value) -> Bool {
  match self.payload {
    PNil => false
    PBool(value) => value
    _ => true
  }
}

///|
/// The text a value shows: a string is its own text, a collection its notation
/// with the entries written the same way, an env its opaque form and a builtin
/// its `<builtin name>` form. A plain function never reaches here on its own:
/// reading it as a value wraps it into a callable env first. Because a string
/// keeps no quotes anywhere, the text is for a reader
/// rather than for reading back as source: `@{1, "2"}` and `@{1, 2}` both print
/// `@{1, 2}`, and a map key is written as it is.
pub fn Value::display(self : Value) -> String {
  match self.payload {
    // The scalar cases are the same text `write_text` writes; they are answered
    // here without a builder, so a map key or a host display does not allocate
    // one for them.
    PNil => "nil"
    PBool(value) => if value { "true" } else { "false" }
    PNumber(value) => value.to_string()
    // A string is its own text: hand it over instead of copying it.
    PString(text) => text
    _ => {
      let builder = StringBuilder()
      self.write_text(builder)
      builder.to_string()
    }
  }
}

///|
/// Write one decimal digit.
#inline
fn write_digit(builder : StringBuilder, digit : Int32) -> Unit {
  builder.write_char(('0'.to_int() + digit).unsafe_to_char())
}

///|
/// Write a two-digit group `00`..`99`, zero padded.
#inline
fn write_pair(builder : StringBuilder, value : Int32) -> Unit {
  let tens = value / 10
  write_digit(builder, tens)
  write_digit(builder, value - tens * 10)
}

///|
/// Write a four-digit group `0000`..`9999`, zero padded.
#inline
fn write_four(builder : StringBuilder, value : Int32) -> Unit {
  let high = value / 100
  write_pair(builder, high)
  write_pair(builder, value - high * 100)
}

///|
/// Write an unsigned value below `10000` without leading zeros.
fn write_small(builder : StringBuilder, value : Int32) -> Unit {
  if value >= 1000 {
    let thousands = value / 1000
    let rest = value - thousands * 1000
    write_digit(builder, thousands)
    let high = rest / 10
    write_pair(builder, high)
    write_digit(builder, rest - high * 10)
  } else if value >= 100 {
    let hundreds = value / 100
    write_digit(builder, hundreds)
    write_pair(builder, value - hundreds * 100)
  } else if value >= 10 {
    write_pair(builder, value)
  } else {
    write_digit(builder, value)
  }
}

///|
/// Write an unsigned integer in decimal, most significant digit first. The
/// caller's range gives it at most ten digits, so it splits into at most three
/// four-digit groups the way the standard library's decimal writer groups
/// digits. Every divisor is a constant, which lets the compiler strength-reduce
/// the division instead of running a variable-divisor loop per digit.
fn write_digits(builder : StringBuilder, value : Int64) -> Unit {
  if value >= 100_000_000L {
    let high = (value / 100_000_000L).to_int()
    let rest = (value - high.to_int64() * 100_000_000L).to_int()
    write_small(builder, high)
    let middle = rest / 10000
    write_four(builder, middle)
    write_four(builder, rest - middle * 10000)
  } else if value >= 10_000L {
    let small = value.to_int()
    let high = small / 10000
    write_small(builder, high)
    write_four(builder, small - high * 10000)
  } else {
    write_small(builder, value.to_int())
  }
}

///|
/// The doubles whose integral values take the decimal integer writer; this is
/// the same fast range the standard library's `Double::to_string` uses.
const INTEGER_PRINT_MIN : Double = -2147483648.0

///|
const INTEGER_PRINT_MAX : Double = 2147483647.0

///|
/// Write a number the way `Double::to_string` writes it, taking the integer
/// path directly into the builder for the 32-bit range so printing an integer
/// does not build a temporary string first.
fn write_number(builder : StringBuilder, number : Double) -> Unit {
  if number >= INTEGER_PRINT_MIN && number <= INTEGER_PRINT_MAX {
    let whole = number.to_int()
    if whole.to_double() == number {
      if whole < 0 {
        builder.write_char('-')
        write_digits(builder, -whole.to_int64())
      } else {
        write_digits(builder, whole.to_int64())
      }
      return
    }
  }
  builder.write_object(number)
}

///|
/// The same text `display` returns, written into a builder, so a host that
/// already has a buffer — `print`, `println` — writes the value into it instead
/// of building a string that is copied in afterwards. A collection hands the
/// builder to its entries instead of asking each of them for a string, so
/// rendering a nested value costs one buffer rather than one string per node.
///
/// This rendering cannot run Frost code, so a scope payload is `<env>`; the
/// interpreter's rendering asks a value's own `&str` hook first.
fn Value::write_text(self : Value, builder : StringBuilder) -> Unit {
  match self.payload {
    PNil => builder.write_string("nil")
    PBool(value) => builder.write_string(if value { "true" } else { "false" })
    PNumber(value) => write_number(builder, value)
    PString(text) => builder.write_string(text)
    PVector(VectorValue(items)) => {
      builder.write_string("@{")
      items.eachi((index, item) => {
        if index > 0 {
          builder.write_string(", ")
        }
        item.write_text(builder)
      })
      builder.write_char('}')
    }
    PMap(MapValue(entries)) => {
      builder.write_string("#{")
      entries.eachi((index, key, value) => {
        if index > 0 {
          builder.write_string(", ")
        }
        builder.write_string(key)
        builder.write_string(": ")
        value.write_text(builder)
      })
      builder.write_char('}')
    }
    PScope => builder.write_string("<env>")
    PTask(_) => builder.write_string("<task>")
    PFunction(Builtin(name, _, _)) => builder.write_string("<builtin \{name}>")
    PFunction(Plain(_)) =>
      abort("a plain function escapes only as a callable value")
  }
}

///|
/// The text a map stores for a value that can be keyed without running Frost
/// code: a string is itself, and every other value writes as its display form.
/// This is the pure fallback a caller uses when it already knows it holds data;
/// `map_key_of` is what the language uses, because an env's text form is Frost
/// code.
fn key_text(value : Value) -> String {
  match value.payload {
    PString(text) => text
    _ => value.display()
  }
}

///|
/// The string a map stores for `value`: a string is itself, and a value with a
/// scope runs its `&str` hook (which may raise, the way `str` can). Every other
/// value is its display text, a collection included, so a collection used as a
/// key is its display form and two values that render alike share an entry.
#inline
fn map_key_of(
  interp : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> String raise FrostError {
  if value.payload is PString(text) {
    text
  } else if value.scope is Some(_) {
    interp.display_in(caller, value, pos)
  } else {
    key_text(value)
  }
}

///|
/// Structural equality: numbers and strings by value, vectors and maps by
/// contents. A function and an env are not data, so a host asking this
/// implementation never finds two of them equal — not even a value with
/// itself. A program's `==` is `values_equal` in `eval.mbt`, which asks an
/// env's `key` first and otherwise applies this same rule: `&f == &f` is still
/// false, and two envs whose keys are equal are equal.
pub impl Eq for Value with fn equal(self, other) {
  match (self.payload, other.payload) {
    (PNil, PNil) => true
    (PBool(a), PBool(b)) => a == b
    (PNumber(a), PNumber(b)) => a == b
    (PString(a), PString(b)) => a == b
    (PVector(VectorValue(a)), PVector(VectorValue(b))) => a == b
    (PMap(MapValue(a)), PMap(MapValue(b))) => a == b
    _ => false
  }
}

///|
/// Whether this value can be called: a raw function entry, or any value whose
/// scope carries `&call`. Calling any other value is a runtime error.
fn is_callable(value : Value) -> Bool {
  value.is_function() || value.hook("&call") is Some(_)
}

///|
/// Whether this value is `nil`. Useful for hosts that print results only when
/// there is a result to show (for example `-e`).
pub fn Value::is_nil(self : Value) -> Bool {
  self.payload is PNil
}

///|
/// Frost's text: `Show` returns the same text as `display`, so a host that
/// interpolates a value gets what `println` writes. `Debug` is deliberately
/// absent: the text is meant for a reader, not a `@debug.Repr` tree.
pub impl Show for Value with fn to_string(self) {
  self.display()
}
