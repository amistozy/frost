///|
/// The environment is an immutable persistent map from names to values.
///
/// There are no binding cells and no parent frames: `bind` returns a new
/// environment and leaves the old one intact. `name = value in body` evaluates its
/// body in the extended environment, so leaving a scope is just returning to the
/// previous value. Because no environment is ever mutated, shadowing is local
/// and automatically undone.
///
/// Frost is still dynamically scoped: a function call extends the *caller's*
/// environment with the parameters, and a function stores no definition
/// environment.
priv struct Env {
  bindings : PMap
}

///|
fn Env::empty() -> Env {
  { bindings: PMEmpty, }
}

///|
/// Return a new environment with `name` bound to `value`. The receiver is
/// unchanged; an existing binding with the same name is shadowed.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  { bindings: pmap_put(self.bindings, KString(name), value), }
}

///|
fn Env::lookup(self : Env, name : String) -> Value? {
  pmap_get(self.bindings, KString(name))
}
