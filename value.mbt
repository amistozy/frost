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
  VVector(FVector)
  VMap(PMap)
  VFunction(Func)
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
/// Functions are values. A closure stores only its parameter names and body:
/// because Frost uses dynamic scope, there is no captured definition
/// environment. The id gives functions identity for `==`.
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
fn Value::vector(value : FVector) -> Value {
  { repr: VVector(value), }
}

///|
fn Value::map(value : PMap) -> Value {
  { repr: VMap(value), }
}

///|
fn Value::function(value : Func) -> Value {
  { repr: VFunction(value), }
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
    VFunction(_) => "function"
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
/// Unambiguous rendering used inside collections, by `repr`, and by the REPL.
pub fn Value::repr(self : Value) -> String {
  match self.repr {
    VNil => "nil"
    VBool(value) => if value { "true" } else { "false" }
    VNumber(value) => value.to_string()
    VString(text) => text.escape(quote=true)
    VVector(items) => fvector_repr(items)
    VMap(entries) => map_repr(entries)
    VFunction(function) => function.repr()
  }
}

///|
fn Func::repr(self : Func) -> String {
  match self.kind {
    Closure(params, _) =>
      if self.name == "" {
        "<function(\{params.length()})>"
      } else {
        "<function \{self.name}(\{params.length()})>"
      }
    Builtin(_) => "<builtin \{self.name}>"
  }
}

///|
/// Structural equality: vectors and maps compare by value, functions by
/// identity. `==` on two values runs this implementation.
pub impl Eq for Value with fn equal(self, other) {
  match (self.repr, other.repr) {
    (VNil, VNil) => true
    (VBool(a), VBool(b)) => a == b
    (VNumber(a), VNumber(b)) => a == b
    (VString(a), VString(b)) => a == b
    (VVector(a), VVector(b)) => a == b
    (VMap(a), VMap(b)) => pmap_equal(a, b)
    (VFunction(a), VFunction(b)) => a.id == b.id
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
