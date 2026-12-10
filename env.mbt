///|
/// The environment is two immutable tables: the names the current subject
/// brings, and the names of the code that opened the frame. A lookup is one
/// search of `bindings` and, only when that misses, one of `ambient`; there is
/// no chain, so the cost of a name does not grow with the depth of a recursion.
///
/// The program's frame is the first dot block and never ends: `bindings` holds
/// the builtins with `$self` bound into them, and `ambient` starts empty.
///
/// A dot form switches the subject. `receiver.{ ... }`, `receiver.name(...)`
/// and `receiver.$name` run in a frame whose `bindings` are the receiver's own
/// environment — the builtin table for an ordinary value, its own table for an
/// env — with `$self` bound to the receiver, and whose `ambient` is the ambient
/// of the code that wrote the dot. The previous subject's table is not part of
/// that frame, so two nested dot blocks switch subjects twice rather than
/// stacking two tables.
///
/// There are no binding cells: `bind` returns a new environment and leaves the
/// old one intact, so a block threads an extended environment through its
/// statements and leaving the block is returning to the previous value.
///
/// Frost is dynamically scoped: a function stores no definition environment, so
/// a call extends the *caller's* frame with the parameters. Both tables take
/// them, which is what lets a dot block opened inside the body still see them.
priv struct Env {
  bindings : @sorted_map.SortedMap[String, Value]
  ambient : @sorted_map.SortedMap[String, Value]
}

///|
/// The frame the program starts in: the builtins, with `$self` bound into them,
/// and nothing outside. `new` builds the table once and the ambient is empty, so
/// the outermost frame is a dot block on the builtins like any other.
fn Env::new(bindings : @sorted_map.SortedMap[String, Value]) -> Env {
  { bindings, ambient: @sorted_map.SortedMap::empty(), }
}

///|
/// Return a new environment with `name` bound to `value`, in both tables: the
/// frame's own names and its ambient, so a dot block opened further in still
/// sees a binding made here. The receiver is unchanged, an existing binding
/// with the same name is shadowed.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  {
    bindings: self.bindings.insert(name, value),
    ambient: self.ambient.insert(name, value),
  }
}

///|
/// A name the subject brings wins; a name it does not bring is read from the
/// code that opened the frame.
fn Env::lookup(self : Env, name : String) -> Value? {
  let found = self.bindings.get(name)
  if found is Some(_) {
    found
  } else {
    self.ambient.get(name)
  }
}
