///|
/// A first-class Frost value.
///
/// The representation is deliberately hidden: user programs can only build
/// values through the language, and library users inspect results through
/// `display`, `repr` and `type_name`. The variants live in the interpreter so
/// future additions do not break the public API. A value is one enum rather
/// than a struct around one — one tagged word instead of two — so building a
/// value costs one allocation and reading it costs no indirection.
///
/// It is declared without `pub`, the way the standard library declares its own
/// containers: another package sees the type name and the methods, not the
/// constructors, so `Value` stays as opaque as it was with a private field.
enum Value {
  VNil
  VBool(Bool)
  VNumber(Double)
  VString(String)
  VVector(@vector.Vector[Value])
  VMap(@sorted_map.SortedMap[String, Value])
  VEnv(@sorted_map.SortedMap[String, Value])
  /// A function value: a lambda literal, a definition or a builtin.
  VRef(FuncKind)
}

///|
/// What a function is. A closure stores only its parameter names and body:
/// because Frost uses dynamic scope, there is no captured definition
/// environment, and no name either — a binding does not stamp one on the value
/// it holds. A builtin is the exception: its name is part of what it is, so it
/// carries it, and only it prints as `<builtin map>`.
///
/// A builtin also says what it reads: `Pure` reads only its receiver and its
/// arguments, so the frame a dot would open is unobservable and is not built;
/// `Callback` calls a Frost function, which runs in that frame, so the builtin
/// carries the caller's environment to make that call.
priv enum FuncKind {
  Closure(Array[CoreParam], CoreNode)
  Builtin(String, BuiltinShape, (BuiltinCall) -> Value raise FrostError)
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
let nil_value : Value = VNil

///|
let true_value : Value = VBool(true)

///|
let false_value : Value = VBool(false)

///|
fn Value::nil() -> Value {
  nil_value
}

///|
fn Value::boolean(value : Bool) -> Value {
  if value {
    true_value
  } else {
    false_value
  }
}

///|
fn Value::number(value : Double) -> Value {
  VNumber(value)
}

///|
fn Value::string(value : String) -> Value {
  VString(value)
}

///|
fn Value::vector(value : @vector.Vector[Value]) -> Value {
  VVector(value)
}

///|
fn Value::map(value : @sorted_map.SortedMap[String, Value]) -> Value {
  VMap(value)
}

///|
/// An environment is a value, but not data: it holds names to look up, not
/// entries to read, so it cannot be printed, compared, or used as a map key. The
/// value is the names the scope bound; the link a dot block opens to its call
/// site belongs to the frame the body runs in, not to the value.
fn Value::env(value : @sorted_map.SortedMap[String, Value]) -> Value {
  VEnv(value)
}

///|
/// A **function value**: what a lambda literal, a definition and a builtin
/// produce. Reading a name that holds one yields the function itself, so it can
/// be passed, returned and stored; calling it is the job of a call, which only a
/// name spelling can make.
fn Value::function_value(value : FuncKind) -> Value {
  VRef(value)
}

///|
/// The name Frost uses for a value's type in diagnostics and via `type`.
pub fn Value::type_name(self : Value) -> String {
  match self {
    VNil => "nil"
    VBool(_) => "bool"
    VNumber(_) => "number"
    VString(_) => "string"
    VVector(_) => "vector"
    VMap(_) => "map"
    VEnv(_) => "env"
    VRef(_) => "function"
  }
}

///|
/// Frost's truth rule: only `false` and `nil` are false. Empty collections and
/// zero are truthy, which keeps conditions explicit.
pub fn Value::is_truthy(self : Value) -> Bool {
  match self {
    VNil => false
    VBool(value) => value
    _ => true
  }
}

///|
/// Rendering used by `println` and `str`: strings appear without quotes,
/// collections render their elements with `repr`. This is the named form of
/// `Show`, which holds the implementation.
pub fn Value::display(self : Value) -> String {
  let builder = StringBuilder()
  self.write_display(builder)
  builder.to_string()
}

///|
/// The same text `display` returns, written into a builder. A string is copied
/// without quotes and every other value writes its `repr` form, so a host that
/// already has a buffer — `print`, `println` — writes the value into it instead
/// of building a string that is copied in afterwards.
fn Value::write_display(self : Value, builder : StringBuilder) -> Unit {
  match self {
    VString(text) => builder.write_string(text)
    _ => self.write_repr(builder)
  }
}

///|
/// The string a map stores for `value`: its display form, which is also what
/// the environment gives a name. A key of another type is therefore rendered
/// the way `str` renders it, so `1` and `"1"` name the same entry and `m[true]`
/// is `m["true"]`; a collection used as a key is its text form, so two values
/// that print alike share an entry. An env has no text form at all, so it is not
/// a key: `None` asks the caller to report that.
fn map_key(value : Value) -> String? {
  match value {
    VEnv(_) => None
    _ => Some(value.display())
  }
}

///|
/// The string a map stores for `value`, or the error that says an env has no
/// text form and so cannot be a key. Every place that takes a key reports it the
/// same way: `#{$e: 1}`, `$m.get($e)`, `$m.contains($e)`, `$m.set($e, 1)` and
/// `$m.remove($e)` say one thing.
fn map_key_of(value : Value, pos : Position) -> String raise FrostError {
  guard map_key(value) is Some(key) else {
    raise eval_error(pos, "env cannot be used as a map key")
  }
  key
}

///|
/// Unambiguous rendering used inside collections, by `repr`, and by the REPL.
pub fn Value::repr(self : Value) -> String {
  let builder = StringBuilder()
  self.write_repr(builder)
  builder.to_string()
}

///|
/// The same rendering, written into a builder. A collection hands the builder
/// to its elements instead of asking each of them for a string and copying it,
/// so rendering a nested value costs one buffer rather than one string per
/// node. A vector renders as `@{1, 2}` and a map as `#{"a": 1}`, entries in key
/// order straight from the map's iterator; a string element is quoted, so it
/// stays distinct from the text it holds.
fn Value::write_repr(self : Value, builder : StringBuilder) -> Unit {
  match self {
    VNil => builder.write_string("nil")
    VBool(value) =>
      if value {
        builder.write_string("true")
      } else {
        builder.write_string("false")
      }
    VNumber(value) => builder.write_string(value.to_string())
    VString(text) => builder.write_string(text.escape(quote=true))
    VVector(items) => {
      builder.write_string("@{")
      let mut first = true
      for item in items {
        if !first {
          builder.write_string(", ")
        }
        first = false
        item.write_repr(builder)
      }
      builder.write_char('}')
    }
    VMap(entries) => {
      builder.write_string("#{")
      let mut first = true
      for (key, value) in entries {
        if !first {
          builder.write_string(", ")
        }
        first = false
        builder.write_string(key.escape(quote=true))
        builder.write_string(": ")
        value.write_repr(builder)
      }
      builder.write_char('}')
    }
    VEnv(_) => builder.write_string("<env>")
    VRef(Closure(_)) => builder.write_string("<function>")
    VRef(Builtin(name, _, _)) => builder.write_string("<builtin \{name}>")
  }
}

///|
/// Structural equality: numbers and strings by value, vectors and maps by
/// contents. A function and an env are not data, so neither is ever equal to
/// anything — not even to itself, which is why `[f] == [f]` and `[e] == [e]`
/// are both false. `==` on two values runs this implementation.
pub impl Eq for Value with fn equal(self, other) {
  match (self, other) {
    (VNil, VNil) => true
    (VBool(a), VBool(b)) => a == b
    (VNumber(a), VNumber(b)) => a == b
    (VString(a), VString(b)) => a == b
    (VVector(a), VVector(b)) => a == b
    (VMap(a), VMap(b)) => a == b
    _ => false
  }
}

///|
/// Whether this value is `nil`. Useful for hosts that print results only when
/// there is a result to show (the REPL and `-e`).
pub fn Value::is_nil(self : Value) -> Bool {
  self is VNil
}

///|
/// Frost's `str` rendering: a string appears without quotes and everything
/// else uses `repr`. Hosts get the same text from `Show` (interpolation) as
/// from `display`. `Debug` is deliberately absent: `repr` returns Frost syntax,
/// not a `@debug.Repr` tree.
pub impl Show for Value with fn to_string(self) {
  self.display()
}
