///|
/// The environment is three immutable tables — the names this frame bound, the
/// names the current subject brings, and the names of the code that opened the
/// frame — beside the subject itself. A lookup tries the tables in that order and
/// stops, so it costs at most three searches whatever the depth of the
/// recursion.
///
/// Keeping the frame's own names in a table of their own is what makes a bind
/// cheap: it never touches the subject's table, which is the whole visible set
/// for an ordinary value and an env's own for an env. A frame hands its own
/// names to the frames opened inside it by merging them into their `ambient`,
/// once per frame — or by sharing its own table when there is nothing to lay it
/// over.
///
/// The program's frame is the first dot block and never ends: `bindings` holds
/// the builtins, `own` starts empty, `ambient` stays empty for the whole program,
/// and `subject` is the builtin environment as a value.
///
/// A dot form switches the subject. `receiver.{ ... }`, `receiver.name(...)` and
/// `receiver.$name` run in a frame whose `bindings` are the receiver's own
/// environment — the builtin table for an ordinary value, its own table for an
/// env — and whose `subject` is the receiver. When the receiver brings a
/// different table (an env, or a value from an env frame), `own` becomes empty
/// and the `ambient` of the code that wrote the dot is carried over, so the
/// previous subject's table is not part of that frame and two nested dot blocks
/// switch subjects twice rather than stacking two tables. When both the frame's
/// subject and the receiver are ordinary values the table is the same builtin
/// table: the frame keeps its `own` and `ambient` and only `subject` changes, so a
/// value dot nested inside a value frame keeps the names bound so far.
///
/// `self = value` builds that same frame over the frame it is written in, which is
/// what makes `{ ...; self = $e; ... }` and `$e.{ ... }` one form. The value's
/// table becomes `bindings`, and the names the frame had bound move into its
/// `ambient`, where they are still visible but no longer shadow the subject's:
/// restoring an env this way reads through the env's own names while the binding
/// that holds it, and the parameters of the call, stay in reach. A value assigned
/// to a value keeps the frame's own names: the table did not change, so
/// `self = self` leaves the frame alone.
///
/// An expression statement that answers an env applies it to its frame before the
/// next statement runs, so an environment modified inside a branch or nested
/// block stays in scope as a side effect.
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
  /// The subject: the value a dot handed this frame, or the one `self = value`
  /// bound. `self` reads `subject_value`, which answers this value for anything
  /// but an env.
  subject : Value
}

///|
/// A frame over `bindings` with `subject` as its subject. The program starts in
/// one on the builtins, with the builtins themselves as the subject, so the
/// outermost frame is a dot block on them like any other. Nothing is bound
/// beside it and the ambient is empty.
fn Env::new(
  bindings : @sorted_map.SortedMap[String, Value],
  subject : Value,
) -> Env {
  {
    own: @sorted_map.SortedMap::empty(),
    bindings,
    ambient: @sorted_map.SortedMap::empty(),
    subject,
  }
}

///|
/// Return a new environment with `name` bound to `value` in the frame's own
/// table. The receiver is unchanged, an existing binding with the same name is
/// shadowed, and the subject's table and the ambient are carried along.
#inline
fn Env::bind(self : Env, name : String, value : Value) -> Env {
  self.with_own(self.own.insert(name, value))
}

///|
/// The frame with its own table replaced: what a caller that bound several names
/// itself hands back, so a call builds one environment rather than one per name.
/// The subject's table and the ambient are carried along untouched.
#inline
fn Env::with_own(self : Env, own : @sorted_map.SortedMap[String, Value]) -> Env {
  {
    own,
    bindings: self.bindings,
    ambient: self.ambient,
    subject: self.subject,
  }
}

///|
/// The frame with another subject and its tables untouched: what a value-to-value
/// switch uses, because both subjects bring the same builtin table and nothing
/// has to sink under it. A switch that involves an env goes through `with_env`
/// instead, which rebuilds the frame over the receiver's table.
#inline
fn Env::with_subject(self : Env, subject : Value) -> Env {
  { own: self.own, bindings: self.bindings, ambient: self.ambient, subject, }
}

///|
/// The frame with another own table and another subject at once: what a call
/// builds, so a call a dot supplied a receiver to answers one environment rather
/// than one per change. A plain call takes `with_own` instead, which is the same
/// frame with the subject it already has.
#inline
fn Env::with_own_and_subject(
  self : Env,
  own : @sorted_map.SortedMap[String, Value],
  subject : Value,
) -> Env {
  { own, bindings: self.bindings, ambient: self.ambient, subject, }
}

///|
/// A name this frame bound wins; then one the subject brings; then one the code
/// that opened the frame bound. The three tables are tried in that order and the
/// search stops at the first that answers, so a lookup costs at most three
/// searches whatever the depth of the recursion.
fn Env::lookup(self : Env, name : String) -> Value? {
  if self.own.get(name) is Some(value) {
    Some(value)
  } else if self.bindings.get(name) is Some(value) {
    Some(value)
  } else {
    self.ambient.get(name)
  }
}

///|
/// The frame's own names over its subject's table: the environment a block hands
/// over as a value when its last statement binds a name. The ambient is not part of
/// it, because those are the caller's names and not this subject's.
///
/// A key both sides hold resolves to the frame's own, the way `SortedMap::merge`
/// resolves a key two maps hold to the right operand.
fn Env::snapshot(self : Env) -> @sorted_map.SortedMap[String, Value] {
  self.bindings.merge(self.own)
}

///|
/// What `self` reads in this frame: the subject itself, or — when the subject is
/// an env — the environment the frame has now, its own names over the subject's
/// table. An env subject is a scope rather than a piece of data, so reading it
/// answers the names in scope; every other subject is a value, and reading it
/// answers that value. A block whose last statement writes the subject answers this
/// too, which is why such a block on an env answers the same environment the block
/// would have built.
fn Env::subject_value(self : Env) -> Value {
  if self.subject is VEnv(_) {
    Value::env(self.snapshot())
  } else {
    self.subject
  }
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
/// frame bound, then the ones it was opened over. A dot frame binds nothing of
/// its own, so a call name is read from the subject's table first and from here
/// second.
#inline
fn Env::lookup_beside(self : Env, name : String) -> Value? {
  if self.own.get(name) is Some(value) {
    Some(value)
  } else {
    self.ambient.get(name)
  }
}
