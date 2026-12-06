///|
/// A first-class Frost value.
///
/// The representation is deliberately hidden: user programs can only build
/// values through the language, and library users inspect results through
/// `display`, `repr` and `type_name`. The variants live in the interpreter so
/// future additions do not break the public API.
pub struct Value {
  priv repr : ValueRepr
}

///|
priv enum ValueRepr {
  VNil
  VBool(Bool)
  VNumber(Double)
  VString(String)
  VVector(@vector.Vector[Value])
  VMap(@sorted_map.SortedMap[String, Value])
  VEnv(@sorted_map.SortedMap[String, Value])
  /// A method: a definition or a builtin. Reading it calls it.
  VFunction(Func)
  /// A function value: a lambda literal or `&name`. Reading it yields the
  /// function itself, so it passes through parameters and bindings unchanged.
  VRef(Func)
}

///|
/// A builtin implementation. Builtins receive the caller's environment through
/// `BuiltinCall` because the higher-order ones (`map`, `filter`, `reduce`) call
/// back into Frost functions, and dynamic scope means such a call extends the
/// caller's environment.
priv enum FuncKind {
  Closure(Array[CoreParam], CoreNode)
  Builtin((BuiltinCall) -> Value raise FrostError)
}

///|
/// A closure stores only its parameter names and body: because Frost uses
/// dynamic scope, there is no captured definition environment. A reference is
/// anonymous, except that `&method` labels the copy it produces with the method
/// name for `repr`. The id is what `==` compares, so a labelled copy is the same
/// function as the reference it came from.
priv struct Func {
  id : Int32
  name : String
  kind : FuncKind
}

///|
/// `Value` is immutable, so the constants can be shared: every `nil`, `true`
/// and `false` the interpreter produces is one of these three values.
let nil_value : Value = { repr: VNil, }

///|
let true_value : Value = { repr: VBool(true), }

///|
let false_value : Value = { repr: VBool(false), }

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
  { repr: VNumber(value), }
}

///|
fn Value::string(value : String) -> Value {
  { repr: VString(value), }
}

///|
fn Value::vector(value : @vector.Vector[Value]) -> Value {
  { repr: VVector(value), }
}

///|
fn Value::map(value : @sorted_map.SortedMap[String, Value]) -> Value {
  { repr: VMap(value), }
}

///|
/// An environment is a value, but not data: it holds names to look up, not
/// entries to read, so it cannot be printed, compared, or used as a map key. The
/// value is the names the scope bound; the link a dot block opens to its call
/// site belongs to the frame the body runs in, not to the value.
fn Value::env(value : @sorted_map.SortedMap[String, Value]) -> Value {
  { repr: VEnv(value), }
}

///|
/// A **method**: the function a definition (`f(x) = ...`) or a builtin binds.
/// Reading a name or a field that holds one calls it, which is what makes `f` a
/// call and `&f` the function.
fn Value::function(value : Func) -> Value {
  { repr: VFunction(value), }
}

///|
/// A **function value**: what a lambda literal and `&name` produce. Reading a
/// name that holds one yields the function itself, so a function can be passed,
/// returned and stored without being called.
fn Value::function_value(value : Func) -> Value {
  { repr: VRef(value), }
}

///|
/// The name Frost uses for a value's type in diagnostics and via `type`.
pub fn Value::type_name(self : Value) -> String {
  match self.repr {
    VNil => "nil"
    VBool(_) => "bool"
    VNumber(_) => "number"
    VString(_) => "string"
    VVector(_) => "vector"
    VMap(_) => "map"
    VEnv(_) => "env"
    VFunction(_) | VRef(_) => "function"
  }
}

///|
/// Frost's truth rule: only `false` and `nil` are false. Empty collections and
/// zero are truthy, which keeps conditions explicit.
pub fn Value::is_truthy(self : Value) -> Bool {
  match self.repr {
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
  "\{self}"
}

///|
/// The string a map stores for `value`: its display form, which is also what
/// the environment gives a name. A key of another type is therefore rendered
/// the way `str` renders it, so `1` and `"1"` name the same entry and `m[true]`
/// is `m["true"]`; a collection used as a key is its text form, so two values
/// that print alike share an entry. An env has no text form at all, so it is not
/// a key: `None` asks the caller to report that.
fn map_key(value : Value) -> String? {
  match value.repr {
    VEnv(_) => None
    _ => Some(value.display())
  }
}

///|
/// Unambiguous rendering used inside collections, by `repr`, and by the REPL.
pub fn Value::repr(self : Value) -> String {
  match self.repr {
    VNil => "nil"
    VBool(value) => if value { "true" } else { "false" }
    VNumber(value) => value.to_string()
    VString(text) => text.escape(quote=true)
    VVector(items) => vector_repr(items)
    VMap(entries) => map_repr(entries)
    VEnv(_) => "<env>"
    VFunction(function) | VRef(function) => function.repr()
  }
}

///|
/// A function prints as `<function>`, or `<function name>` when it carries a
/// name: a method's label (`&double`) or a builtin's own name. The arity is part
/// of the function, not of how it reads.
fn Func::repr(self : Func) -> String {
  if self.name == "" {
    "<function>"
  } else {
    "<function \{self.name}>"
  }
}

///|
/// Frost syntax for a vector: `[1, 2]`. The elements render with `repr`, so a
/// string element stays distinct from the text it holds.
fn vector_repr(items : @vector.Vector[Value]) -> String {
  let builder = StringBuilder()
  builder.write_char('[')
  let mut first = true
  for item in items {
    if !first {
      builder.write_string(", ")
    }
    first = false
    builder.write_string(item.repr())
  }
  builder.write_char(']')
  builder.to_string()
}

///|
/// Frost syntax for a map: `#{"a": 1}`. Entries render in key order, straight
/// from the map's own iterator. Keys are strings, so they render quoted the way
/// string values do.
fn map_repr(entries : @sorted_map.SortedMap[String, Value]) -> String {
  let builder = StringBuilder()
  builder.write_string("#{")
  let mut first = true
  for entry in entries {
    if !first {
      builder.write_string(", ")
    }
    first = false
    let (key, value) = entry
    builder.write_string(key.escape(quote=true))
    builder.write_string(": ")
    builder.write_string(value.repr())
  }
  builder.write_char('}')
  builder.to_string()
}

///|
/// Structural equality: vectors and maps compare by value, functions by
/// identity. An env is never equal to anything — the language's `==` rejects it
/// before reaching here, so `[e] == [e]` is false. `==` on two values runs this
/// implementation.
pub impl Eq for Value with fn equal(self, other) {
  match (self.repr, other.repr) {
    (VNil, VNil) => true
    (VBool(a), VBool(b)) => a == b
    (VNumber(a), VNumber(b)) => a == b
    (VString(a), VString(b)) => a == b
    (VVector(a), VVector(b)) => a == b
    (VMap(a), VMap(b)) => a == b
    (VFunction(a), VFunction(b)) => a.id == b.id
    (VRef(a), VRef(b)) => a.id == b.id
    _ => false
  }
}

///|
/// Whether this value is `nil`. Useful for hosts that print results only when
/// there is a result to show (the REPL and `-e`).
pub fn Value::is_nil(self : Value) -> Bool {
  self.repr is VNil
}

///|
/// Frost's `str` rendering: a string appears without quotes and everything
/// else uses `repr`. Hosts get the same text from `Show` (interpolation) as
/// from `display`. `Debug` is deliberately absent: `repr` returns Frost syntax,
/// not a `@debug.Repr` tree.
pub impl Show for Value with fn to_string(self) {
  match self.repr {
    VString(text) => text
    _ => self.repr()
  }
}
