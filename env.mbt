///|
/// The environment is three immutable tables: the names this frame bound, the
/// names the current subject brings, and the names of the code that opened the
/// frame. A lookup tries them in that order and stops, so it costs at most three
/// searches whatever the depth of the recursion.
///
/// Keeping the frame's own names in a table of their own is what makes a bind
/// cheap: it never touches the subject's table, which is the whole visible set
/// for an ordinary value and an env's own for an env. A frame hands its own
/// names to the frames opened inside it by merging them into their `ambient`,
/// once per frame — or by sharing its own table when there is nothing to lay it
/// over.
///
/// The program's frame is the first dot block and never ends: `bindings` holds
/// the builtins with `$self` in them, `own` starts empty, and `ambient` stays
/// empty for the whole program.
///
/// A dot form switches the subject. `receiver.{ ... }`, `receiver.name(...)` and
/// `receiver.$name` run in a frame whose `bindings` are the receiver's own
/// environment — the builtin table for an ordinary value, its own table for an
/// env — with `$self` bound alone in `own`, and whose `ambient` is what the code
/// that wrote the dot had bound. The previous subject's table is not part of
/// that frame, so two nested dot blocks switch subjects twice rather than
/// stacking two tables. Because a dot frame's own table holds `$self` and
/// nothing else, a call name resolves without looking in it.
///
/// There are no binding cells: `bind` returns a new environment and leaves the
/// old one intact, so a block threads an extended environment through its
/// statements and leaving the block is returning to the previous value.
///
/// Frost is dynamically scoped: a function stores no definition environment, so
/// a call extends the *caller's* frame with the parameters, in its own table.
priv struct Env {
  own : @sorted_map.SortedMap[String, Value]
  bindings : @sorted_map.SortedMap[String, Value]
  ambient : @sorted_map.SortedMap[String, Value]
}

///|
/// The frame the program starts in: the builtins, with `$self` bound into them,
/// in the table the subject brings. Nothing is bound beside it and the ambient
/// is empty, so the outermost frame is a dot block on the builtins like any
/// other.
fn Env::new(bindings : @sorted_map.SortedMap[String, Value]) -> Env {
  {
    own: @sorted_map.SortedMap::empty(),
    bindings,
    ambient: @sorted_map.SortedMap::empty(),
  }
}

///|
/// Return a new environment with `name` bound to `value` in the frame's own
/// table. The receiver is unchanged, an existing binding with the same name is
/// shadowed, and the subject's table and the ambient are carried along.
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  self.with_own(self.own.insert(name, value))
}

///|
/// The frame with its own table replaced: what a caller that bound several names
/// itself hands back, so a call builds one environment rather than one per name.
/// The subject's table and the ambient are carried along untouched.
fn Env::with_own(self : Env, own : @sorted_map.SortedMap[String, Value]) -> Env {
  { own, bindings: self.bindings, ambient: self.ambient, }
}

///|
/// A name this frame bound wins; then one the subject brings; then one the code
/// that opened the frame bound.
fn Env::lookup(self : Env, name : String) -> Value? {
  let found = self.own.get(name)
  if found is Some(_) {
    found
  } else {
    let subject = self.bindings.get(name)
    if subject is Some(_) {
      subject
    } else {
      self.ambient.get(name)
    }
  }
}

///|
/// The frame's own names over its subject's table: what a block that ends in a
/// binding hands over as an env value. The ambient is not part of it, because
/// those are the caller's names and not this subject's.
///
/// A key both sides hold resolves to the frame's own, the way `SortedMap::merge`
/// resolves a key two maps hold to the right operand.
fn Env::snapshot(self : Env) -> @sorted_map.SortedMap[String, Value] {
  self.bindings.merge(self.own)
}

///|
/// What this frame hands to a frame opened inside it as its `ambient`: the names
/// bound here, over the ambient this frame was opened over.
fn Env::bound_table(self : Env) -> @sorted_map.SortedMap[String, Value] {
  if self.own.is_empty() {
    // Nothing of this frame's own is in the way, so the ambient it was opened
    // over is handed on as it is.
    self.ambient
  } else if self.ambient.is_empty() {
    // Nothing to lay the frame's names over: they are the whole table, and an
    // immutable map can be shared instead of copied.
    self.own
  } else {
    self.ambient.merge(self.own)
  }
}

///|
/// What a frame answers beside a dot frame, without building one: the names this
/// frame bound, then the ones it was opened over. A dot frame's own table holds
/// `$self` alone, so a call name is read from the subject's table first and from
/// here second.
fn Env::lookup_beside(self : Env, name : String) -> Value? {
  if self.own.get(name) is Some(value) {
    Some(value)
  } else {
    self.ambient.get(name)
  }
}
