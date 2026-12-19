///|
/// A table of names to values: what a scope binds, what an env value carries,
/// and what a frame's subject or ambient supplies.
type EnvTable = @sorted_map.SortedMap[String, Value]

///|
/// A first-class Frost value.
///
/// The representation is deliberately hidden: user programs can only build
/// values through the language, and library users inspect results through
/// `display` and `type_name`. The variants live in the interpreter so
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
  VMap(EnvTable)
  VEnv(EnvTable)
  /// A function value: a definition or a builtin.
  VRef(FuncKind)
}

///|
/// What a function is. A closure stores only its parameter names and body:
/// because Frost uses dynamic scope for plain functions, it carries no captured
/// definition environment and no name either — binding it into the table that
/// holds it does not stamp one on the value. A builtin is the exception: its
/// name is part of what it is, so it carries it, and only it prints as
/// `<builtin map>`.
///
/// A builtin also says what it reads: `Pure` reads only its receiver and its
/// arguments, so the frame a dot would open is unobservable and is not built;
/// `Callback` calls a Frost function, which runs in that frame, so the builtin
/// carries the caller's environment to make that call.
priv enum FuncKind {
  Closure(Array[CoreParam], CoreNode)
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
let nil_value : Value = VNil

///|
let true_value : Value = VBool(true)

///|
let false_value : Value = VBool(false)

///|
#inline
fn Value::nil() -> Value {
  nil_value
}

///|
#inline
fn Value::boolean(value : Bool) -> Value {
  if value {
    true_value
  } else {
    false_value
  }
}

///|
#inline
fn Value::number(value : Double) -> Value {
  VNumber(value)
}

///|
#inline
fn Value::string(value : String) -> Value {
  VString(value)
}

///|
#inline
fn Value::vector(value : @vector.Vector[Value]) -> Value {
  VVector(value)
}

///|
#inline
fn Value::map(value : EnvTable) -> Value {
  VMap(value)
}

///|
/// An environment is a value, but not data: it holds names to look up, not
/// entries to read. It prints as `<env>`, has an order and an equality only
/// through the `key` it answers, and is a map key only through the `&str` it
/// answers. An env carrying a `call` field is callable: a call opens a frame on
/// the env and invokes that field there, so the env is the closure's captured
/// scope. The value is the names the scope bound; the link a dot block opens to
/// its call site belongs to the frame the body runs in, not to the value.
#inline
fn Value::env(value : EnvTable) -> Value {
  VEnv(value)
}

///|
/// A **function value**: a builtin, or the plain function an environment table
/// stores. Reading a user-defined function as a value wraps it into a callable
/// env over the current frame's snapshot; a builtin has no names to bind and
/// stays a function value. Calling is the job of a call, which only a name
/// spelling can make. A lambda literal is an env whose `call` field holds a
/// plain function.
#inline
fn Value::function(value : FuncKind) -> Value {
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
#inline
pub fn Value::is_truthy(self : Value) -> Bool {
  match self {
    VNil => false
    VBool(value) => value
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
  match self {
    // The scalar cases are the same text `write_text` writes; they are answered
    // here without a builder, so a map key or a host display does not allocate
    // one for them.
    VNil => "nil"
    VBool(true) => "true"
    VBool(false) => "false"
    VNumber(value) => value.to_string()
    // A string is its own text: hand it over instead of copying it.
    VString(text) => text
    _ => {
      let builder = StringBuilder()
      self.write_text(builder)
      builder.to_string()
    }
  }
}

///|
/// The same text `display` returns, written into a builder, so a host that
/// already has a buffer — `print`, `println` — writes the value into it instead
/// of building a string that is copied in afterwards. A collection hands the
/// builder to its entries instead of asking each of them for a string, so
/// rendering a nested value costs one buffer rather than one string per node.
///
/// This rendering cannot run Frost code, so an env is `<env>`; the interpreter's
/// rendering asks the env's own `&str` first.
fn Value::write_text(self : Value, builder : StringBuilder) -> Unit {
  match self {
    VNil => builder.write_string("nil")
    VBool(value) =>
      if value {
        builder.write_string("true")
      } else {
        builder.write_string("false")
      }
    VNumber(value) => builder.write_string(value.to_string())
    VString(text) => builder.write_string(text)
    VVector(items) => {
      builder.write_string("@{")
      let mut first = true
      for item in items {
        if !first {
          builder.write_string(", ")
        }
        first = false
        item.write_text(builder)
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
        builder.write_string(key)
        builder.write_string(": ")
        value.write_text(builder)
      }
      builder.write_char('}')
    }
    VEnv(_) => builder.write_string("<env>")
    VRef(Builtin(name, _, _)) => builder.write_string("<builtin \{name}>")
    VRef(Closure(_)) => abort("a plain function escapes only as a callable env")
  }
}

///|
/// The text a map stores for a value that can be keyed without running Frost
/// code: a string is itself, and every other value writes as its display form.
/// This is the pure fallback a caller uses when it already knows it holds data;
/// `map_key_of` is what the language uses, because an env's text form is Frost
/// code.
fn key_text(value : Value) -> String {
  match value {
    VString(text) => text
    _ => value.display()
  }
}

///|
/// The string a map stores for `value`: a string is itself, an env uses the
/// `&str` it carries — its own, or the builtin that writes `<env>` — and every
/// other value is its display text, a collection included, so a collection used
/// as a key is its display form and two values that render alike share an entry
/// (an env nested in it is still `<env>`). Reading an env key runs that `&str`,
/// so it can raise, the way `str` can.
fn map_key_of(
  interp : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> String raise FrostError {
  match value {
    VString(text) => text
    VEnv(_) => interp.display_in(caller, value, pos)
    _ => key_text(value)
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
/// Whether this value can be called: a function value, or an environment that
/// carries a `&call` field. Calling any other value is a runtime error.
fn is_callable(value : Value) -> Bool {
  match value {
    VRef(_) => true
    VEnv(table) => table.get("&call") is Some(_)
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
/// Frost's text: `Show` returns the same text as `display`, so a host that
/// interpolates a value gets what `println` writes. `Debug` is deliberately
/// absent: the text is meant for a reader, not a `@debug.Repr` tree.
pub impl Show for Value with fn to_string(self) {
  self.display()
}
