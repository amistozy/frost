///|
/// The environment is an immutable evaluation frame: the names this frame bound,
/// the subject's scope overlay, the names of the code that opened the frame, the
/// subject value itself, and the prepared slots. A normal lookup tries the
/// frame's own names, then the subject's overlay, then the shared initial builtin
/// table; the ambient is reached only through the explicit `^` syntax.
///
/// Every value is a payload plus an optional scope overlay over the shared
/// initial builtin table. A literal uses no overlay (`scope = None`); a value
/// extended by a dot block or a callable wrapper carries only its own names,
/// never a copy of the builtins. Keeping the frame's own names in a table of
/// their own makes a bind cheap, and a frame hands its own names to the frames
/// opened inside it by merging them into their `ambient`, once per frame — or by
/// sharing its own table when there is nothing to lay it over.
///
/// The program's frame is the first dot block and never ends: `bindings` is the
/// empty overlay, `own` starts empty, `ambient` stays empty for the whole
/// program, and `subject` is the builtin scope value.
///
/// A dot form switches the subject. `receiver.{ ... }`, `receiver.name(...)` and
/// `receiver.$name` run in a frame whose `bindings` are the receiver's scope
/// overlay (empty for a literal) and whose `subject` is the receiver value;
/// builtins are still reached through the shared initial table.
///
/// Every switch rebuilds the frame around the receiver's scope: `own` empties
/// into the `ambient` and the previous subject's scope is forgotten, so earlier
/// names stay visible but no longer shadow the receiver's scope or join the
/// value the block answers. A `nil` receiver resolves to the current `self` (the
/// subject with the frame's own names over its scope), so `nil.{ ... }` opens
/// the same frame as `self.{ ... }`.
///
/// `self = value` builds that same frame over the frame it is written in, which is
/// what makes `{ ...; self = $e; ... }` and `$e.{ ... }` one form. A switch to
/// another value rebuilds the frame the same way, so its earlier own names sink
/// into the ambient.
///
/// An expression statement evaluates for its value and effects without changing
/// the frame. The explicit `.e` sugar (or `self = e`) is what threads the value as
/// the subject, so a value it answers updates the environment as a side effect.
///
/// There are no binding cells: `bind` returns a new environment and leaves the
/// old one intact, so a block threads an extended environment through its
/// statements and leaving the block is returning to the previous value.
///
/// A frame also carries the values a binding list prepared in `CPrepare`, which
/// its body reads by negative `CPrepared` index. The values live in the frame
/// rather than beside the interpreter, so a nested prepare builds another frame
/// without disturbing the slots its caller is still reading.
///

///|
/// The ambient table: names bound by the code that opened a frame, with any bare
/// function among them already wrapped into a callable value over that frame's
/// subject and snapshot.
type AmbientTable = EnvTable

///|
/// Frost is dynamically scoped for plain functions: a function carries no
/// environment, and a call extends the *caller's* frame with the parameters in
/// its own table. A callable value instead opens the scope it carries and invokes
/// its `&call` field there. Reading a plain function as a value wraps it in a
/// callable value over the current payload and snapshot (its `own` over
/// `bindings`).
#unsafe_cycle_free
priv struct Env {
  own : EnvTable
  bindings : EnvTable
  ambient : AmbientTable
  /// The subject: the value a dot handed this frame, or the one `self = value`
  /// bound. `self` reads `subject_value`, which keeps the payload and merges the
  /// frame's own names into its scope.
  subject : Value
  /// The values the binding list around this block prepared: negative
  /// `CPrepared` indexes count from the end of this array.
  prepare : Array[Value]
}

///|
/// A frame over the scope overlay `bindings` with `subject` as its subject. The
/// program starts with an empty overlay and the builtin scope value as its
/// subject, so the outermost frame is a dot block on them like any other.
/// Nothing is bound beside it and the ambient is empty.
fn Env::new(bindings : EnvTable, subject : Value) -> Env {
  {
    own: empty_env_table,
    bindings,
    ambient: empty_env_table,
    subject,
    prepare: [],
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
fn Env::with_own(self : Env, own : EnvTable) -> Env {
  {
    own,
    bindings: self.bindings,
    ambient: self.ambient,
    subject: self.subject,
    prepare: self.prepare,
  }
}

///|
/// The frame with another subject and its tables untouched: what a call whose
/// receiver supplies a subject the frame already carries uses. A switch that
/// rebuilds the frame goes through `with_env` instead; a `nil` subject switches
/// nothing and leaves the frame as it is.
#inline
fn Env::with_subject(self : Env, subject : Value) -> Env {
  if subject.payload is PNil {
    return self
  }
  {
    own: self.own,
    bindings: self.bindings,
    ambient: self.ambient,
    subject,
    prepare: self.prepare,
  }
}

///|
/// The frame with the subject a call supplied when it came through a dot or a
/// callable value, or the frame unchanged when it did not.
#inline
fn Env::with_optional_subject(self : Env, subject : Value?) -> Env {
  if subject is Some(value) {
    self.with_subject(value)
  } else {
    self
  }
}

///|
/// The frame with the values a `CPrepare` just evaluated attached to it, so the
/// bindings that follow read their slots from this frame and a nested prepare
/// builds another frame instead of replacing this one's slots.
#inline
fn Env::with_prepare(self : Env, prepare : Array[Value]) -> Env {
  {
    own: self.own,
    bindings: self.bindings,
    ambient: self.ambient,
    subject: self.subject,
    prepare,
  }
}

///|
/// A normal name read tries the names this frame bound, then the subject's scope
/// overlay. The evaluator adds the shared initial builtin table as the final
/// fallback and answers `nil` when nothing holds the name; the ambient is only
/// reached with `^`.
#inline
fn Env::lookup(self : Env, name : String) -> Value? {
  if self.own.get(name) is Some(value) {
    Some(value)
  } else {
    self.bindings.get(name)
  }
}

///|
/// A read of an ambient name: only the names the code that opened this frame
/// bound, as written with `^` in the source. A bare function among them is
/// already wrapped into a callable value when it entered the ambient table; an
/// absent ambient name reads as `nil` like any other.
#inline
fn Env::lookup_ambient(self : Env, name : String) -> Value? {
  self.ambient.get(name)
}

///|
/// The frame's own names over its subject's scope: the scope snapshot a block
/// hands over when its last statement binds a name. The ambient is not part of
/// it, because those are the caller's names and not this subject's.
///
/// A key both sides hold resolves to the frame's own, the way `SortedMap::merge`
/// resolves a key two maps hold to the right operand.
fn Env::snapshot(self : Env) -> EnvTable {
  if self.own.is_empty() {
    self.bindings
  } else if self.bindings.is_empty() {
    self.own
  } else {
    self.bindings.merge(self.own)
  }
}

///|
/// What `self` reads in this frame: the frame's subject payload with the
/// current scope — its own names over the subject's table. A value stays the
/// same value when names are bound in its frame; only its scope grows.
#inline
fn Env::subject_value(self : Env) -> Value {
  if self.own.is_empty() {
    self.subject
  } else {
    self.subject.with_scope(self.snapshot())
  }
}

///|
/// What this frame hands to a frame opened inside it as its `ambient`: the names
/// bound here, over the ambient this frame was opened over. A bare function in
/// `own` enters the ambient as a callable value over this frame's subject and
/// snapshot, so `^&f` and `^f(...)` keep this frame's scope.
#inline
fn Env::bound_table(self : Env) -> AmbientTable {
  // Nothing of this frame's own is in the way, so the ambient it was opened
  // over is handed on as it is.
  guard !self.own.is_empty() else { return self.ambient }
  if !self.own.values().any(value => value.is_function()) {
    // No name needs wrapping, so the frame's own table can be laid over the
    // ambient directly instead of copying every entry first.
    return if self.ambient.is_empty() {
      self.own
    } else {
      self.ambient.merge(self.own)
    }
  }
  let captured = self.snapshot()
  let pairs : ValueEntries = Array(capacity=self.own.length())
  self.own.each((name, value) => {
    pairs.push(
      (
        name,
        if value.is_function() {
          self.subject.with_call(captured, value)
        } else {
          value
        },
      ),
    )
  })
  let entries : AmbientTable = @sorted_map.SortedMap(pairs)
  if self.ambient.is_empty() {
    // Nothing to lay the frame's names over: they are the whole table, and an
    // immutable map can be shared instead of copied.
    entries
  } else {
    self.ambient.merge(entries)
  }
}
