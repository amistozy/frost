///|
/// The environment is an immutable persistent map from names to values, plus a
/// link to the environment a dot block or a method call opened it over.
///
/// There are no binding cells: `bind` returns a new environment and leaves the
/// old one intact, so a block threads an extended environment through its
/// statements and leaving the block is returning to the previous value.
///
/// Frost is dynamically scoped: a function stores no definition environment, and
/// a call extends the *caller's* environment with the parameters. An ordinary
/// call therefore binds straight into the caller's table, which makes `bindings`
/// the whole visible set at any call depth — a lookup is one map search, however
/// deep the recursion goes.
///
/// Only dotted forms open a frame, and each binds the receiver as `$self`:
/// `e.{ ... }` and `e.m(...)` over an env also bring its names in front of the
/// caller's, and `value.{ ... }` on any other value, which has no names to
/// bring, starts from `$self` alone. Such a frame keeps the call site as
/// `ambient`, and a lookup that misses it follows the link, so a name still
/// costs one or two searches: the link's depth is the nesting of dot blocks,
/// not the depth of the call stack.
priv struct Env {
  bindings : @sorted_map.SortedMap[String, Value]
  ambient : Env?
}

///|
/// A frame with nothing outside it: the program's frame is the root, and so is
/// the table the builtins are installed in before `$self` is bound into it.
/// The standard map turns an iterator into a tree in one pass, so a frame built
/// from a whole table costs one build rather than one insertion per name.
fn Env::root(bindings : @sorted_map.SortedMap[String, Value]) -> Env {
  { bindings, ambient: None, }
}

///|
/// Return a new environment with `name` bound to `value`. The receiver is
/// unchanged, an existing binding with the same name is shadowed, and the
/// ambient link is carried along.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  { bindings: self.bindings.insert(name, value), ambient: self.ambient, }
}

///|
/// A name bound here wins; a name this frame does not bind is read from the
/// environment the block or method call was opened over, if there is one.
fn Env::lookup(self : Env, name : String) -> Value? {
  let found = self.bindings.get(name)
  if found is Some(_) {
    found
  } else if self.ambient is Some(outer) {
    outer.lookup(name)
  } else {
    None
  }
}

///|
/// The environment a body runs in for `scope.{ ... }` and for
/// `receiver.method(...)`: the receiver's names, with the whole call site hanging
/// underneath as `ambient`. Nothing is copied and no table is merged; one node
/// records where the body was opened from.
fn Env::layered(
  scope : @sorted_map.SortedMap[String, Value],
  caller : Env,
) -> Env {
  { bindings: scope, ambient: Some(caller), }
}

///|
/// The frame a dot block on an ordinary value runs in: `$self` alone, with the
/// caller's environment underneath. Keeping the caller's names out of the table
/// is what lets a block that ends in a binding yield an env of its own names —
/// `$self` plus what it bound — instead of snapshotting the whole call site.
fn Env::with_self(self : Env, value : Value) -> Env {
  // One entry: the standard library's `singleton` builds the node directly,
  // where an iterator would build an array and then a tree from it.
  { bindings: @sorted_map.singleton("$self", value), ambient: Some(self), }
}

///|
/// What `receiver.name` reads or calls: the receiver's names first, then the
/// names of the code that reads it.
fn Env::lookup_through(
  scope : @sorted_map.SortedMap[String, Value],
  reader : Env,
  name : String,
) -> Value? {
  let found = scope.get(name)
  if found is Some(_) {
    found
  } else {
    reader.lookup(name)
  }
}
