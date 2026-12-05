///|
/// The environment is an immutable persistent map from names to values.
///
/// There are no binding cells and no parent frames: `bind` returns a new
/// environment and leaves the old one intact. A block threads an extended
/// environment through its statements, so leaving the block is just returning to
/// the previous value. Because no environment is ever mutated, shadowing is local
/// and automatically undone.
///
/// Frost is still dynamically scoped: a function call extends the *caller's*
/// environment with the parameters, and a function stores no definition
/// environment.
priv struct Env {
  bindings : @sorted_map.SortedMap[String, Value]
}

///|
fn Env::empty() -> Env {
  { bindings: @sorted_map.SortedMap::empty(), }
}

///|
/// Build an environment from entries that are already computed. The standard
/// map turns the iterator into a tree in one pass, so installing a whole table
/// of bindings costs one build rather than one insertion per name.
fn Env::from_bindings(bindings : Array[(String, Value)]) -> Env {
  { bindings: @sorted_map.from_iter(bindings.iter()), }
}

///|
/// Return a new environment with `name` bound to `value`. The receiver is
/// unchanged; an existing binding with the same name is shadowed.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  { bindings: self.bindings.insert(name, value), }
}

///|
fn Env::lookup(self : Env, name : String) -> Value? {
  self.bindings.get(name)
}
