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
///
/// An environment holds two tables. `bindings` are the names bound here;
/// `fallback` is the table of the scope that named this one. Holding the outer
/// scope as a table instead of a link to another `Env` is what keeps an
/// environment flat: binding never copies the outer names, a lookup is at most
/// two table searches, and no chain of environments can grow with recursion.
priv struct Env {
  bindings : @sorted_map.SortedMap[String, Value]
  fallback : @sorted_map.SortedMap[String, Value]
}

///|
fn Env::empty() -> Env {
  let empty = @sorted_map.SortedMap::empty()
  { bindings: empty, fallback: empty, }
}

///|
/// Build an environment from entries that are already computed. The standard
/// map turns the iterator into a tree in one pass, so installing a whole table
/// of bindings costs one build rather than one insertion per name.
fn Env::from_bindings(bindings : Array[(String, Value)]) -> Env {
  {
    bindings: @sorted_map.from_iter(bindings.iter()),
    fallback: @sorted_map.SortedMap::empty(),
  }
}

///|
/// Return a new environment with `name` bound to `value`. The receiver is
/// unchanged; an existing binding with the same name is shadowed.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  { bindings: self.bindings.insert(name, value), fallback: self.fallback, }
}

///|
/// A name bound here wins; a name this environment does not bind is read from
/// the table of the scope that named it.
fn Env::lookup(self : Env, name : String) -> Value? {
  let found = self.bindings.get(name)
  if found is Some(_) {
    found
  } else {
    self.fallback.get(name)
  }
}

///|
/// The environment a body runs in for `receiver.{ ... }` and for
/// `receiver.method(...)`: the receiver's own bindings, with the caller's
/// bindings underneath. Nothing is copied, both tables are shared, and the
/// receiver's own `fallback` is not carried over: a receiver is normally a block,
/// whose bindings already hold the scope it was captured in, so the one table
/// left to add is the caller's.
fn Env::layered(receiver : Env, caller : Env) -> Env {
  { bindings: receiver.bindings, fallback: caller.bindings, }
}

///|
/// The lookup of `layered(receiver, caller).lookup(name)` without building the
/// environment: what `receiver.name` reads.
fn Env::lookup_through(self : Env, caller : Env, name : String) -> Value? {
  let found = self.bindings.get(name)
  if found is Some(_) {
    found
  } else {
    caller.bindings.get(name)
  }
}
