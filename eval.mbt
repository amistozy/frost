///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval` calls is what makes the REPL stateful; `new` installs the
/// builtins and starts from the environment they define.
pub struct Interpreter {
  /// The environment the program runs in: the builtins as its table, the builtins
  /// as its subject, and every top-level binding made since. A program is a dot
  /// block on the builtins that never ends, so its frame grows and its value is
  /// never taken.
  priv mut global : Env
  /// The builtins and nothing else, in the table the program's frame starts
  /// from. A dot on a value searches it before any scope, which is what keeps a
  /// binding from taking over `length`, `map` or `println` for a value; a subject
  /// that is not an env brings it back as its table.
  priv initial : @sorted_map.SortedMap[String, Value]
  /// The text `print` and `println` produced since the last `take_output`, in
  /// the interpreter rather than on the process's standard output so that
  /// evaluation stays deterministic and the CLI can order it around prompts.
  priv output : StringBuilder
  /// The call a `CCall` hands to `apply`: one record per interpreter, rewritten
  /// by every call instead of allocated per call — see `CallRecord`.
  priv call : CallRecord
  /// The index of the entry whose value is being read. `[i] op= v` reads the
  /// element through it, so the index expression is evaluated once for the read
  /// and the `set` that follows; `IndexRef` reads it. A value is saved and restored
  /// around that read, so a nested entry cannot disturb it.
  priv mut index_ref : Value?
  /// The place at the end of the path a binding writes. `$e.$x op= v` reads it
  /// through `PathRef`, so the sugar forms see exactly what the path holds; a place
  /// is saved and restored around that read, so a path written inside another one's
  /// value cannot disturb it.
  priv mut path_ref : PathTarget?
  /// How many env renderings are open. An env's `&str` is Frost code, so a
  /// `&str` that renders the env it belongs to would call itself forever; this
  /// counter bounds the nesting.
  priv mut render_depth : Int32
}

///|
pub fn Interpreter::new() -> Interpreter {
  let initial = builtin_environment()
  {
    global: Env::new(initial, Value::env(initial)),
    initial,
    output: StringBuilder(),
    call: CallRecord::new(),
    index_ref: None,
    path_ref: None,
    render_depth: 0,
  }
}

///|
/// The argument list of a call that wrote none. Arguments are only read, so every
/// zero-argument call shares this array instead of building one.
let empty_arguments : Array[Value] = []

///|
/// What one evaluation of a call hands to `apply`.
///
/// A call produces six things — the environment the callee runs in, the receiver
/// a dot supplied, the callee, the values of the arguments, the names they were
/// written with when there are any, and the position a diagnostic points at —
/// and it produces them on every step of a tail-recursive loop. Sent through a
/// tuple or an enum payload they are an allocation per step; a record that
/// outlives the call and is rewritten in place costs six stores instead.
///
/// A reader copies the fields it needs before it evaluates anything else,
/// because evaluating a body or a default reenters and rewrites the same record.
priv struct CallRecord {
  mut env : Env
  mut receiver : Value?
  mut callee : Value
  mut arguments : Array[Value]
  mut names : Array[String?]?
  mut position : Position
}

///|
fn CallRecord::new() -> CallRecord {
  {
    env: Env::new(@sorted_map.SortedMap::empty(), Value::nil()),
    receiver: None,
    callee: Value::nil(),
    arguments: [],
    names: None,
    position: Position::new(1, 1),
  }
}

///|
/// Append text produced by `print` / `println`. Keeping output in the
/// interpreter makes evaluation deterministic and lets the CLI flush it at the
/// right moment (and lets tests assert on it).
fn Interpreter::write(self : Interpreter, text : String) -> Unit {
  self.output.write_string(text)
}

///|
/// Append a value the way `print` and `println` do: the text the interpreter
/// shows for it, written into the output buffer instead of into a copy.
fn Interpreter::print_value(
  self : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> Unit raise FrostError {
  self.write_text(caller, value, self.output, pos)
}

///|
/// How many env renderings may nest. An env's `&str` is ordinary Frost code, so
/// a `&str` that renders the env it belongs to would call itself forever; the
/// limit turns that into a runtime error instead of a stack overflow.
let max_render_depth : Int32 = 64

///|
/// The `&str` an env answers rendering with: its own, unless that is the builtin
/// which renders it in the first place. A frame built on the builtins carries
/// that one in its table, so taking it would call itself.
fn custom_str(table : @sorted_map.SortedMap[String, Value]) -> Value? {
  if table.get("&str") is Some(function) {
    if function is VRef(Builtin("str", _, _)) {
      None
    } else {
      Some(function)
    }
  } else {
    None
  }
}

///|
/// Write a value the way Frost shows it: a string is its text, a collection its
/// notation with the entries written the same way, and an env the text a `&str`
/// of its own answers — not the builtin that every frame carries. Rendering is
/// therefore ordinary Frost code: it can raise, and an env that renders itself
/// stops at `max_render_depth`.
fn Interpreter::write_text(
  self : Interpreter,
  caller : Env,
  value : Value,
  builder : StringBuilder,
  pos : Position,
) -> Unit raise FrostError {
  match value {
    VString(text) => builder.write_string(text)
    VVector(items) => {
      builder.write_string("@{")
      let mut first = true
      for item in items {
        if !first {
          builder.write_string(", ")
        }
        first = false
        self.write_text(caller, item, builder, pos)
      }
      builder.write_char('}')
    }
    VMap(entries) => {
      builder.write_string("#{")
      let mut first = true
      for (key, item) in entries {
        if !first {
          builder.write_string(", ")
        }
        first = false
        builder.write_string(key)
        builder.write_string(": ")
        self.write_text(caller, item, builder, pos)
      }
      builder.write_char('}')
    }
    VEnv(table) =>
      if custom_str(table) is Some(function) {
        if self.render_depth >= max_render_depth {
          raise eval_error(
            pos, "`&str` renders too deeply; does it render `self`?",
          )
        }
        self.render_depth += 1
        errdefer {
          self.render_depth -= 1
        }
        let text = self.call_env_str(caller, value, function, pos)
        self.render_depth -= 1
        match text {
          VString(text) => builder.write_string(text)
          _ =>
            raise eval_error(
              pos,
              "`&str` must answer a string, got \{text.type_name()}",
            )
        }
      } else {
        builder.write_string("<env>")
      }
    _ => value.write_text(builder)
  }
}

///|
/// Call an env's own `&str` while rendering it: no arguments, the env as the
/// receiver, and the env's names in the frame, the way `$e.str` calls it.
fn Interpreter::call_env_str(
  self : Interpreter,
  caller : Env,
  env_value : Value,
  function : Value,
  pos : Position,
) -> Value raise FrostError {
  let call_env = if function is VRef(Builtin(_, Pure, _)) {
    caller
  } else {
    with_env(self, caller, env_value)
  }
  let record = self.call
  record.env = call_env
  record.receiver = Some(env_value)
  record.callee = function
  record.arguments = empty_arguments
  record.names = None
  record.position = pos
  apply(self)
}

///|
/// The text this interpreter shows for a value in `caller`'s frame: what `str`
/// and `println` write, and what a collection element is written as. Unlike
/// `Value::display`, an env can answer with its own `&str`, which is Frost code
/// and may raise.
fn Interpreter::display_in(
  self : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> String raise FrostError {
  let builder = StringBuilder()
  self.write_text(caller, value, builder, pos)
  builder.to_string()
}

///|
/// The text the CLI shows for a result: `display_in` in the program's frame,
/// with the errors of a host-side rendering pointing at the program's first
/// line.
pub fn Interpreter::display(
  self : Interpreter,
  value : Value,
) -> String raise FrostError {
  self.display_in(self.global, value, Position::new(1, 1))
}

///|
/// Take everything written since the last call. The CLI drains this after each
/// input in the REPL and at the end of a script.
pub fn Interpreter::take_output(self : Interpreter) -> String {
  let text = self.output.to_string()
  self.output.reset()
  text
}

///|
/// Parse and evaluate a program. Top level bindings and function definitions
/// extend the interpreter's immutable global environment for later items and
/// later `eval` calls, which is what makes the REPL stateful.
pub fn Interpreter::eval(
  self : Interpreter,
  source : String,
) -> Value raise FrostError {
  let statements = lower_program(parse_program(source))
  let (global, result) = run_statements(self, self.global, statements)
  self.global = global
  result
}

///|
/// The value or values one element of a binding statement evaluates to: one for a
/// name or for the subject, two for an index entry. Kept apart from `Value` so the
/// apply pass knows what it is holding without re-reading the binding.
priv enum PreparedBinding {
  PValue(Value)
  PIndex(Value, Value)
  PPath(PreparedPath)
}

///|
/// What one path write read before its value was evaluated: the base and the
/// levels above the last step, the index of each index step, and the value the
/// statement writes. Every level is read once and every index evaluated once, so
/// the write rebuilds the path without reading a name again.
priv struct PreparedPath {
  /// The base and every level above the last step: `levels[0]` is the base,
  /// `levels[k]` the value after `k` steps, so `levels[n - 1]` is the parent of
  /// the step the value goes into.
  levels : Array[Value]
  /// The index of each index step, in the order the steps were written.
  indices : Array[Value]
  /// The value the statement wrote, which goes at the end of the path.
  value : Value
}

///|
/// The place at the end of a path, kept while its value is evaluated so the sugar
/// forms can read it through `PathRef`: the parent value and the last step, whose
/// index was already evaluated. A plain `=` never reads it, which is what lets
/// `$e.$x = v` write a field the env did not have.
priv enum PathTarget {
  TargetField(Value, String, Position)
  TargetIndex(Value, Value, Position)
}

///|
/// Evaluate a binding statement in `env` and return the extended environment.
///
/// Every value is evaluated before any element is applied, so `x = 1, y = x` reads
/// the `x` that was in scope before the statement. The elements are then applied in
/// the order they were written: a name extends the frame, `self = value` opens one
/// on the value, and an index entry is `self = set(i, value)` performed at that
/// point — which is what lets the entries of one statement compose instead of
/// replacing each other.
fn bind_all(
  interp : Interpreter,
  env : Env,
  bindings : Array[CoreBinding],
) -> Env raise FrostError {
  let prepared : Array[PreparedBinding] = Array(capacity=bindings.length())
  for binding in bindings {
    prepared.push(eval_binding(interp, env, binding))
  }
  let mut extended = env
  for index, binding in bindings {
    extended = apply_binding(interp, extended, binding, prepared[index])
  }
  extended
}

///|
/// Bind one statement's value.
fn bind_binding(
  interp : Interpreter,
  env : Env,
  binding : CoreBinding,
) -> Env raise FrostError {
  let prepared = eval_binding(interp, env, binding)
  apply_binding(interp, env, binding, prepared)
}

///|
/// Evaluate the values an element writes, in the frame the statement started in.
fn eval_binding(
  interp : Interpreter,
  env : Env,
  binding : CoreBinding,
) -> PreparedBinding raise FrostError {
  match binding {
    CBNamed(_, value) | CBSelf(value) => PValue(eval_core(interp, env, value))
    CBIndex(index, value) => {
      // The sugar forms read the element through this index, so it is evaluated
      // once and handed to the value expression as `IndexRef`. Restoring the
      // previous value keeps a nested entry from changing what an outer one reads;
      // a value evaluation that raises leaves it set, which is harmless because
      // nothing reads it without setting it first.
      let index_value = eval_core(interp, env, index)
      let saved = interp.index_ref
      interp.index_ref = Some(index_value)
      let element = eval_core(interp, env, value)
      interp.index_ref = saved
      PIndex(index_value, element)
    }
    CBPath(base, steps, value) => {
      // Every level is read once, left to right, and so is every index, so the write
      // that follows reuses them instead of evaluating anything twice. The last step
      // is read only when a sugar form asks for it through `PathRef`, so a plain `=`
      // may write a field the env did not have.
      let levels : Array[Value] = [eval_core(interp, env, base)]
      let indices : Array[Value] = []
      let last = steps.length() - 1
      for index, step in steps {
        match step {
          CPathField(name, pos) =>
            if index < last {
              levels.push(field_of(levels[index], name, pos))
            }
          CPathIndex(index_node) => {
            let index_value = eval_core(interp, env, index_node)
            indices.push(index_value)
            if index < last {
              levels.push(
                get_element(
                  interp,
                  env,
                  levels[index],
                  index_value,
                  index_node.pos,
                ),
              )
            }
          }
          CPathSubject(index_node) => {
            // A leading `[i]` reads the subject through `get`, the way a bare
            // `[i]` does; the steps above it are dot forms and go through it.
            let index_value = eval_core(interp, env, index_node)
            indices.push(index_value)
            if index < last {
              levels.push(get_entry(interp, env, index_value, index_node.pos))
            }
          }
        }
      }
      // The place the sugar forms read: the last step, whose index the loop above
      // already evaluated. Restoring the previous place keeps a path written inside
      // another one's value from disturbing it.
      let target = match steps[last] {
        CPathField(name, pos) => TargetField(levels[last], name, pos)
        CPathIndex(index_node) =>
          TargetIndex(
            levels[last],
            indices[indices.length() - 1],
            index_node.pos,
          )
        CPathSubject(_) => abort("a path ends at a dot step, not at `[i]`")
      }
      let saved = interp.path_ref
      interp.path_ref = Some(target)
      let written = eval_core(interp, env, value)
      interp.path_ref = saved
      PPath({ levels, indices, value: written, })
    }
  }
}

///|
/// Apply one element to the frame the earlier elements built.
fn apply_binding(
  interp : Interpreter,
  env : Env,
  binding : CoreBinding,
  prepared : PreparedBinding,
) -> Env raise FrostError {
  match (binding, prepared) {
    (CBNamed(name, value_node), PValue(value)) =>
      bind_name(env, name, value_node, value)
    (CBSelf(_), PValue(value)) =>
      // The value's table becomes the frame's, and the names the frame had bound
      // become its ambient: still visible, but under the subject's names.
      with_env(interp, env, value)
    (CBIndex(index_node, _), PIndex(index, value)) =>
      apply_index(interp, env, index, value, index_node.pos)
    (CBPath(base, steps, value_node), PPath(prepared)) =>
      apply_path(interp, env, base, steps, value_node, prepared)
    _ => abort("a binding's prepared value does not match its element")
  }
}

///|
/// Bind a value or function name into the frame's own table. A function name must
/// hold a function. A binding does not label the value it holds: a name belongs to a
/// builtin, not to a reference.
fn bind_name(
  env : Env,
  name : String,
  value_node : CoreNode,
  value : Value,
) -> Env raise FrostError {
  if !name.has_prefix("&") {
    return env.bind(name, value)
  }
  guard value is VRef(_) else {
    raise eval_error(
      value_node.pos,
      "`\{name}` needs a function, got \{value.type_name()}",
    )
  }
  env.bind(name, value)
}

///|
/// Apply one index entry: `self = set(i, value)`, read and called now, so the
/// entries of one statement compose. `set` is an ordinary name, resolved in the
/// frame the entry is applied in, and the call takes the subject that frame has at
/// this point; the result becomes the subject of the frame, the way a `self =`
/// binding leaves it.
fn apply_index(
  interp : Interpreter,
  env : Env,
  index : Value,
  value : Value,
  pos : Position,
) -> Env raise FrostError {
  with_env(interp, env, set_entry(interp, env, env.subject, index, value, pos))
}

///|
/// Read one element of the subject the way a bare `[i]` does: `get(i)`, a name
/// read in `env` whose receiver is the frame's subject. A path that starts with a
/// bare index reads its first level through it.
fn get_entry(
  interp : Interpreter,
  env : Env,
  index : Value,
  pos : Position,
) -> Value raise FrostError {
  let get = value_of(env, "&get", pos)
  let record = interp.call
  record.env = env
  record.receiver = None
  record.callee = get
  record.arguments = [index]
  record.names = None
  record.position = pos
  apply(interp)
}

///|
/// Write one element of the subject the way an index entry does: `set(i, value)`,
/// a name read in `env` and called on `receiver`, the value it writes. The call
/// answers a new collection, which the caller binds.
fn set_entry(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  index : Value,
  value : Value,
  pos : Position,
) -> Value raise FrostError {
  let set = value_of(env, "&set", pos)
  let record = interp.call
  record.env = env
  record.receiver = Some(receiver)
  record.callee = set
  record.arguments = [index, value]
  record.names = None
  record.position = pos
  apply(interp)
}

///|
/// Call one name on a value the way a dot call does: the name is read in the frame
/// the receiver opens — the receiver's own table first, then beside the frame — and
/// a callee that can look at that frame gets it, while a pure builtin runs in
/// `env`. A path reads and writes its levels through it, so `$e.[0]` and
/// `$e.[0] = v` answer the env's own `get` and `set` the way `$e.get(0)` does.
fn call_method_value(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  name : String,
  arguments : Array[Value],
  pos : Position,
) -> Value raise FrostError {
  guard lookup_method(interp, env, receiver, name) is Some(callee) else {
    raise eval_error(pos, "undefined method `\{name}`")
  }
  let call_env = if callee is VRef(Builtin(_, Pure, _)) {
    env
  } else {
    with_env(interp, env, receiver)
  }
  let record = interp.call
  record.env = call_env
  record.receiver = Some(receiver)
  record.callee = callee
  record.arguments = arguments
  record.names = None
  record.position = pos
  apply(interp)
}

///|
/// Read one place in a collection: `receiver.get(index)`, the call the bracket
/// sugar stands for. A path reads its levels through it, so an env can answer the
/// read itself and a missing index is whatever the collection's `get` says.
fn get_element(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  index : Value,
  pos : Position,
) -> Value raise FrostError {
  call_method_value(interp, env, receiver, "&get", [index], pos)
}

///|
/// Write one place in a collection: `receiver.set(index, value)`. Collections are
/// immutable, so the call answers a new one and the caller binds it.
fn set_element(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  index : Value,
  value : Value,
  pos : Position,
) -> Value raise FrostError {
  call_method_value(interp, env, receiver, "&set", [index, value], pos)
}

///|
/// One field of an env: a read binds nothing and looks nowhere else, so it hands
/// back one of the names the env recorded.
fn field_of(
  value : Value,
  name : String,
  pos : Position,
) -> Value raise FrostError {
  guard value is VEnv(table) else {
    raise eval_error(pos, "`\{name}` is a field, and only an env has fields")
  }
  if table.get(name) is Some(field) {
    field
  } else {
    raise eval_error(pos, "env has no `\{name}`")
  }
}

///|
/// The env `value` with `name` bound to `new_value`, as a new value: a write
/// copies the table it touches and leaves the old env alone. A function field
/// keeps holding a function, the rule `&f = ...` enforces for a name, and a value
/// that is not one is reported where it was written.
fn field_update(
  value : Value,
  name : String,
  new_value : Value,
  name_pos : Position,
  value_pos : Position,
) -> Value raise FrostError {
  guard value is VEnv(table) else {
    raise eval_error(
      name_pos,
      "`\{name}` is a field, and only an env has fields",
    )
  }
  if name.has_prefix("&") && !(new_value is VRef(_)) {
    raise eval_error(
      value_pos,
      "`\{name}` needs a function, got \{new_value.type_name()}",
    )
  }
  Value::env(table.insert(name, new_value))
}

///|
/// Apply one path write: rebuild the path inside out from the value, then rebind
/// the base. Every level was read while the value was evaluated, so nothing here
/// reads a name again and an index step stores through the index it already
/// evaluated. A field becomes a new env and a vector or map index the new
/// collection `set` returns, so a path write is a new value bound to the base, not
/// a cell that changed; the base is a value name or `self`, the two things a
/// statement can rebind.
fn apply_path(
  interp : Interpreter,
  env : Env,
  base : CoreNode,
  steps : Array[CorePathStep],
  value_node : CoreNode,
  prepared : PreparedPath,
) -> Env raise FrostError {
  let mut current = prepared.value
  let mut step_index = steps.length()
  let mut index_index = prepared.indices.length()
  while step_index > 0 {
    step_index -= 1
    let parent = prepared.levels[step_index]
    current = match steps[step_index] {
      CPathField(name, pos) =>
        field_update(parent, name, current, pos, value_node.pos)
      CPathIndex(index_node) => {
        index_index -= 1
        set_element(
          interp,
          env,
          parent,
          prepared.indices[index_index],
          current,
          index_node.pos,
        )
      }
      CPathSubject(index_node) => {
        index_index -= 1
        set_entry(
          interp,
          env,
          parent,
          prepared.indices[index_index],
          current,
          index_node.pos,
        )
      }
    }
  }
  match base.core {
    CVarRef(name) => env.bind(name, current)
    CSelfRef => with_env(interp, env, current)
    _ => abort("a path write starts at a value name or `self`")
  }
}

///|
/// Evaluate statements in order in `env` and return the extended environment
/// together with the value of the last expression. The top level keeps that
/// environment as its global one; a block drops it when the block ends.
fn run_statements(
  interp : Interpreter,
  env : Env,
  statements : Array[CoreStmt],
) -> (Env, Value) raise FrostError {
  let mut current = env
  let mut result = Value::nil()
  for statement in statements {
    match statement {
      CBind(binding) => {
        current = bind_binding(interp, current, binding)
        result = Value::nil()
      }
      CBindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        result = Value::nil()
      }
      CEval(node) => result = eval_core(interp, current, node)
    }
  }
  (current, result)
}

///|
/// Read a name, or report the position of the expression that needed it.
fn value_of(env : Env, name : String, pos : Position) -> Value raise FrostError {
  guard env.lookup(name) is Some(value) else {
    raise eval_error(pos, "undefined name `\{name}`")
  }
  value
}

///|
/// The tree-walking core. `env` is the current immutable environment: binding
/// constructs return an extended copy for their body instead of mutating it.
/// Every call spelling is already `CCall` here, so this match has one call case
/// and the trampoline in `apply` has one shape to carry.
fn eval_core(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CNilLit => Value::nil()
    CBoolLit(value) => Value::boolean(value)
    CNumberLit(value) => value
    CStringLit(value) => value
    CInterpolated(pieces) => {
      let builder = StringBuilder()
      for piece in pieces {
        match piece {
          CText(text) => builder.write_string(text)
          CHole(node) => {
            let value = eval_core(interp, env, node)
            interp.write_text(env, value, builder, node.pos)
          }
        }
      }
      Value::string(builder.to_string())
    }
    CVarRef(name) => value_of(env, name, node.pos)
    CSelfRef => env.subject_value()
    CIndexRef => index_ref_of(interp)
    CPathRef => path_read(interp, env)
    CVectorLit(items) => {
      let values : Array[Value] = Array(capacity=items.length())
      for item in items {
        values.push(eval_core(interp, env, item))
      }
      Value::vector(@vector.from_array(values))
    }
    CMapLit(entries) => {
      // One build from the entries the literal wrote, the way the standard
      // library's `from_iter` builds a map: a later entry for the same key
      // still wins, exactly like `insert`.
      let pairs : Array[(String, Value)] = Array(capacity=entries.length())
      for (key_node, value_node) in entries {
        let key = map_key_of(eval_core(interp, env, key_node), key_node.pos)
        let value = eval_core(interp, env, value_node)
        pairs.push((key, value))
      }
      Value::map(@sorted_map.from_iter(pairs.iter()))
    }
    CFnLit(params, body) => Value::function_value(Closure(params, body))
    CCall(callee, argument_nodes) => {
      eval_call(interp, env, callee, argument_nodes, node.pos)
      apply(interp)
    }
    CField(receiver_node, name, name_pos) =>
      field_of(eval_core(interp, env, receiver_node), name, name_pos)
    CWith(receiver_node, body) => {
      let receiver = eval_core(interp, env, receiver_node)
      eval_core(interp, with_env(interp, env, receiver), body)
    }
    CIf(condition, then_branch, else_branch) =>
      if eval_operand(interp, env, condition).is_truthy() {
        eval_core(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval_core(interp, env, branch)
      } else {
        Value::nil()
      }
    CBlock(statements) => {
      // A block introduces a scope by threading an extended environment
      // through its statements. Bindings are visible to later statements in
      // the block only; the outer environment is never mutated. What the block
      // answers is `block_value`: the environment it built, or the subject its
      // last statement wrote.
      let (block_env, value) = run_statements(interp, env, statements)
      block_value(block_env, statements, value)
    }
    CUnary(Neg, operand) => {
      let value = eval_operand(interp, env, operand)
      guard value is VNumber(number) else {
        raise eval_error(
          node.pos,
          "`-` expects a number, got \{value.type_name()}",
        )
      }
      Value::number(-number)
    }
    CUnary(Not, operand) =>
      Value::boolean(!eval_operand(interp, env, operand).is_truthy())
    CBin(op, left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      let right = eval_operand(interp, env, right_node)
      eval_binary(op, left, right, node.pos)
    }
    CAnd(left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      if left.is_truthy() {
        eval_core(interp, env, right_node)
      } else {
        left
      }
    }
    COr(left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      if left.is_truthy() {
        left
      } else {
        eval_core(interp, env, right_node)
      }
    }
  }
}

///|
/// Evaluate one operand of an expression: the two forms that need no
/// sub-evaluation are read here, and everything else goes back through
/// `eval_core`.
///
/// An operand — the left and right of an operator, an argument of a call, the
/// condition of an `if` — is usually a name or a literal, and this function is
/// small enough for the compiler to inline, which keeps the call to `eval_core`
/// out of the hot path.
fn eval_operand(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CNumberLit(value) => value
    CVarRef(name) => value_of(env, name, node.pos)
    CSelfRef => env.subject_value()
    _ => eval_core(interp, env, node)
  }
}

///|
/// Evaluate a call's arguments, left to right, into the call record. The names
/// a call wrote are collected beside the values only when it wrote one, so an
/// ordinary call allocates the values and nothing else.
fn eval_arguments(
  interp : Interpreter,
  env : Env,
  argument_nodes : ArrayView[Arg[CoreNode]],
) -> Unit raise FrostError {
  let values : Array[Value] = if argument_nodes.is_empty() {
    empty_arguments
  } else {
    Array(capacity=argument_nodes.length())
  }
  let any_named = argument_nodes.any(argument => argument.name is Some(_))
  let record = interp.call
  if any_named {
    let names : Array[String?] = Array(capacity=argument_nodes.length())
    for argument in argument_nodes {
      values.push(eval_operand(interp, env, argument.value))
      names.push(argument.name)
    }
    record.names = Some(names)
  } else {
    for argument in argument_nodes {
      values.push(eval_operand(interp, env, argument.value))
    }
    record.names = None
  }
  record.arguments = values
}

///|
/// Find a call's callee and evaluate its arguments, left to right, leaving the
/// call in the record.
///
/// A name is read at the call site before its arguments, so `f(g())` reports a
/// missing `f` without running `g`.
///
/// A dot call reads its receiver before the arguments it wrote — the receiver is
/// the callee's node, so `x.f(a)` reports a missing receiver before a missing
/// method — and evaluates those arguments in the caller's environment, so
/// `e.m(x)` passes the caller's `x` and never one of the env's names. The
/// receiver is not an argument: it goes into the record's `receiver` half.
///
/// The callee of a dot call is read in the frame the receiver opens, which is the
/// frame the block form would build. That frame binds nothing of its own, so the
/// name is read from the subject's table and then from beside the frame — the
/// same answer without building it. Only a callee that can look at the frame
/// needs one: a builtin that calls back into Frost, or a closure. A pure builtin
/// reads its receiver and arguments alone, so it runs in the caller's frame.
fn eval_call(
  interp : Interpreter,
  env : Env,
  callee : Callee,
  argument_nodes : Array[Arg[CoreNode]],
  position : Position,
) -> Unit raise FrostError {
  match callee {
    CalleeName(name) => {
      let value = value_of(env, name, position)
      eval_arguments(interp, env, argument_nodes)
      let record = interp.call
      record.env = env
      record.receiver = None
      record.callee = value
      record.position = position
    }
    CalleeMethod(name, name_pos, receiver_node) => {
      let receiver_value = eval_core(interp, env, receiver_node)
      guard lookup_method(interp, env, receiver_value, name)
        is Some(callee_value) else {
        raise eval_error(name_pos, "undefined method `\{name}`")
      }
      // A pure builtin cannot tell whether a frame was opened, so it runs in
      // the caller's; anything else may read `self` or the caller's names and
      // gets the frame the dot builds.
      let call_env = if callee_value is VRef(Builtin(_, Pure, _)) {
        env
      } else {
        with_env(interp, env, receiver_value)
      }
      eval_arguments(interp, env, argument_nodes)
      let record = interp.call
      record.env = call_env
      record.receiver = Some(receiver_value)
      record.callee = callee_value
      record.position = position
    }
  }
}

///|
/// Evaluate `node` in tail position: a value when the expression produced one,
/// or `None` when it produced a call, which the record now holds and which the
/// loop in `apply` performs next instead of recursing.
///
/// Only the constructs that can deliver a call as their result look inside: a
/// call, the chosen branch of an `if`, a block's last expression, and the
/// operand of `&&`/`||` that is actually returned. Everything else evaluates
/// normally. Because lowering merged every spelling of a call into `CCall`, this
/// is the only place that fills the record for a tail call.
fn eval_core_tail(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value? raise FrostError {
  match node.core {
    CCall(callee, argument_nodes) => {
      eval_call(interp, env, callee, argument_nodes, node.pos)
      None
    }
    CIf(condition, then_branch, else_branch) =>
      if eval_core(interp, env, condition).is_truthy() {
        eval_core_tail(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval_core_tail(interp, env, branch)
      } else {
        Some(Value::nil())
      }
    CAnd(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        eval_core_tail(interp, env, right_node)
      } else {
        Some(left)
      }
    }
    COr(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        Some(left)
      } else {
        eval_core_tail(interp, env, right_node)
      }
    }
    CWith(receiver_node, body) => {
      let receiver = eval_core(interp, env, receiver_node)
      eval_core_tail(interp, with_env(interp, env, receiver), body)
    }
    CVarRef(name) => Some(value_of(env, name, node.pos))
    CSelfRef => Some(env.subject_value())
    CBlock(statements) => eval_core_tail_block(interp, env, statements)
    _ => Some(eval_core(interp, env, node))
  }
}

///|
/// A block in tail position: its statements run as usual and only the last one
/// is evaluated in tail position, so `{ ...; f(x) }` is a tail call.
fn eval_core_tail_block(
  interp : Interpreter,
  env : Env,
  statements : Array[CoreStmt],
) -> Value? raise FrostError {
  let mut current = env
  for index, statement in statements {
    let last = index == statements.length() - 1
    match statement {
      CBind(binding) => {
        current = bind_binding(interp, current, binding)
        if last {
          // A block that ends in a binding answers its subject or its
          // environment, never the value of an expression.
          return Some(block_value(current, statements, Value::nil()))
        }
      }
      CBindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        if last {
          return Some(block_value(current, statements, Value::nil()))
        }
      }
      CEval(node) =>
        if last {
          return eval_core_tail(interp, current, node)
        } else {
          ignore(eval_core(interp, current, node))
        }
    }
  }
  Some(block_value(current, statements, Value::nil()))
}

///|
/// Apply the call the record holds, and every call that follows it in tail
/// position.
///
/// For a closure this opens a frame on the caller's environment: the parameters
/// go into the frame's own table and the caller's table is not copied, then the
/// body runs there. No definition environment is stored, so free names are
/// resolved where the function is called: dynamic scope.
///
/// A call in tail position does not recurse: `eval_core_tail` fills the record
/// and answers `None`, and this loop performs that call, so tail recursion runs
/// in constant stack space whatever spelling the call had.
fn apply(interp : Interpreter) -> Value raise FrostError {
  let record = interp.call
  let mut current_caller = record.env
  let mut current_self = record.receiver
  let mut current_callee = record.callee
  let mut current_arguments = record.arguments
  let mut current_names = record.names
  let mut current_position = record.position
  while true {
    match current_callee {
      VRef(kind) =>
        match kind {
          Closure(params, body) => {
            // Dynamic scoping: the call environment starts from the caller's
            // environment, not from the function's definition environment, and a
            // receiver a dot supplied becomes that frame's subject. The named
            // path is the exception, so it is the only branch here.
            let call_env = if current_names is Some(names) {
              bind_named_arguments(
                interp, current_caller, current_self, params, current_arguments,
                names, current_position,
              )
            } else {
              bind_positional_arguments(
                interp, current_caller, current_self, params, current_arguments,
              )
            }
            if eval_core_tail(interp, call_env, body) is Some(value) {
              return value
            } else {
              current_caller = record.env
              current_self = record.receiver
              current_callee = record.callee
              current_arguments = record.arguments
              current_names = record.names
              current_position = record.position
            }
          }
          Builtin(builtin_name, _, builtin) => {
            // A builtin reads positional arguments only, so a call that named
            // one is rejected before it runs; the values a call evaluated are
            // already in the shape a builtin takes, so nothing is copied.
            if current_names is Some(names) {
              for name in names {
                if name is Some(name) {
                  raise eval_error(
                    current_position,
                    "builtin `\{builtin_name}` does not take the named argument `\{name}`",
                  )
                }
              }
            }
            return builtin({
              interp,
              caller: current_caller,
              receiver: current_self,
              arguments: current_arguments,
              pos: current_position,
            })
          }
        }
      _ =>
        raise eval_error(
          current_position,
          "cannot call a value of type \{current_callee.type_name()}",
        )
    }
  } nobreak {
    abort("`apply` returns from every arm: the loop never breaks")
  }
}

///|
/// Call a Frost function from inside a builtin — the callback `map`, `filter`,
/// `fold` and `makei` run — which has no receiver. It fills the record and runs
/// `apply`, so a callback costs what a call the program wrote costs.
fn call_function(
  interp : Interpreter,
  caller : Env,
  function : Value,
  arguments : Array[Value],
  pos : Position,
) -> Value raise FrostError {
  let record = interp.call
  record.env = caller
  record.receiver = None
  record.callee = function
  record.arguments = arguments
  record.names = None
  record.position = pos
  apply(interp)
}

///|
/// Bind a call that wrote no argument names: each parameter takes the next
/// positional value, falls back to its default, or becomes `nil`, and extra
/// positional arguments are ignored.
///
/// One frame per call: the caller's tables are carried along, a receiver a dot
/// supplied switches the frame's subject, and the parameters go into one own
/// table, built name by name and handed back as a single environment, so a call
/// allocates one frame rather than one per name. A default is the only part that
/// needs a frame of its own, because it runs in the frame built so far.
fn bind_positional_arguments(
  interp : Interpreter,
  caller : Env,
  subject : Value?,
  params : Array[CoreParam],
  values : Array[Value],
) -> Env raise FrostError {
  let frame = if subject is Some(value) {
    caller.with_subject(value)
  } else {
    caller
  }
  let mut own = frame.own
  let count = values.length()
  let mut next = 0
  for param in params {
    if next < count {
      own = own.insert(param.name, values[next])
      next += 1
    } else if param.default is Some(default_node) {
      let value = eval_core(interp, frame.with_own(own), default_node)
      own = own.insert(param.name, value)
    } else {
      own = own.insert(param.name, Value::nil())
    }
  }
  frame.with_own(own)
}

///|
/// Bind a call that named at least one argument. Each named argument extends
/// the call environment under its own name, whether or not a parameter has that
/// name (Frost is dynamically scoped, so the body can still read it). The
/// remaining parameters then take the positional arguments in order, fall back
/// to their default, or become `nil`.
fn bind_named_arguments(
  interp : Interpreter,
  caller : Env,
  subject : Value?,
  params : Array[CoreParam],
  values : Array[Value],
  names : Array[String?],
  position : Position,
) -> Env raise FrostError {
  let mut call_env = if subject is Some(value) {
    caller.with_subject(value)
  } else {
    caller
  }
  let bound : Array[Bool] = Array::make(params.length(), false)
  let positionals : Array[Value] = []
  let named : Array[String] = []
  for index, value in values {
    if names[index] is Some(parameter) {
      if named.contains(parameter) {
        raise eval_error(position, "argument `\{parameter}` is given twice")
      }
      named.push(parameter)
      call_env = call_env.bind(parameter, value)
      if params.search_by(param => param.name == parameter) is Some(at) {
        bound[at] = true
      }
    } else {
      positionals.push(value)
    }
  }
  let mut next = 0
  for index, param in params {
    if bound[index] {
      continue
    }
    if next < positionals.length() {
      call_env = call_env.bind(param.name, positionals[next])
      next += 1
    } else if param.default is Some(default_node) {
      let value = eval_core(interp, call_env, default_node)
      call_env = call_env.bind(param.name, value)
    } else {
      call_env = call_env.bind(param.name, Value::nil())
    }
  }
  call_env
}

///|
/// Evaluate a binary operator. `&&` and `||` never reach here because they
/// short-circuit and may return either operand.
fn eval_binary(
  op : BinOp,
  left : Value,
  right : Value,
  position : Position,
) -> Value raise FrostError {
  match op {
    Add =>
      match (left, right) {
        (VNumber(a), VNumber(b)) => Value::number(a + b)
        (VString(a), VString(b)) => Value::string(a + b)
        (VVector(a), VVector(b)) => Value::vector(a.concat(b))
        _ =>
          raise eval_error(
            position,
            "`+` expects two numbers, two strings, or two vectors, got \{left.type_name()} and \{right.type_name()}",
          )
      }
    Sub => {
      let (a, b) = number_operands("-", left, right, position)
      Value::number(a - b)
    }
    Mul => {
      let (a, b) = number_operands("*", left, right, position)
      Value::number(a * b)
    }
    Div => {
      let (a, b) = number_operands("/", left, right, position)
      if b == 0.0 {
        raise eval_error(position, "division by zero")
      }
      Value::number(a / b)
    }
    Mod => {
      let (a, b) = number_operands("%", left, right, position)
      if b == 0.0 {
        raise eval_error(position, "division by zero in `%`")
      }
      Value::number(a % b)
    }
    Eq | Ne =>
      // Equality never finds two envs or two functions equal — see `Value`'s
      // `Eq` — so the comparison answers `false` instead of refusing to run.
      if op is Eq {
        Value::boolean(left == right)
      } else {
        Value::boolean(left != right)
      }
    Lt | Le | Gt | Ge => {
      let order = compare_operands(op, left, right, position)
      let result = match op {
        Lt => order < 0
        Le => order <= 0
        Gt => order > 0
        Ge => order >= 0
        // The arm above chose a comparison, so nothing else arrives here; a
        // silent `false` would hide the mistake instead of reporting it.
        _ => abort("`\{op.symbol()}` is not a comparison")
      }
      Value::boolean(result)
    }
  }
}

///|
fn number_operands(
  op : String,
  left : Value,
  right : Value,
  position : Position,
) -> (Double, Double) raise FrostError {
  match (left, right) {
    (VNumber(a), VNumber(b)) => (a, b)
    _ =>
      raise eval_error(
        position,
        "`\{op}` expects two numbers, got \{left.type_name()} and \{right.type_name()}",
      )
  }
}

///|
fn compare_operands(
  op : BinOp,
  left : Value,
  right : Value,
  position : Position,
) -> Int32 raise FrostError {
  match (left, right) {
    (VNumber(a), VNumber(b)) => a.compare(b)
    (VString(a), VString(b)) => a.lexical_compare(b)
    _ =>
      raise eval_error(
        position,
        "`\{op.symbol()}` compares numbers or strings, got \{left.type_name()} and \{right.type_name()}",
      )
  }
}

///|
/// What a block answers: the value of its last expression, the subject its last
/// statement wrote, or the environment it built.
priv enum BlockValue {
  BlockExpression
  BlockSubject
  BlockEnvironment
}

///|
/// What a block answers, read from its last statement.
///
/// A block is a scope, so a block that ends in a name binding — the empty block
/// included — answers the environment it built. The subject can always be read back
/// with `self`, while an environment can only be built by a block, which is why the
/// environment is the default. The one exception is a last statement that writes the
/// subject: `[i] = value` and `self = value` answer that subject, because that is
/// what they produced. Every other block is its last expression.
fn block_value_kind(statements : Array[CoreStmt]) -> BlockValue {
  if statements.is_empty() {
    return BlockEnvironment
  }
  match statements[statements.length() - 1] {
    CEval(_) => BlockExpression
    CBind(binding) =>
      if binding_writes_subject(binding) {
        BlockSubject
      } else {
        BlockEnvironment
      }
    CBindMany(bindings) =>
      if bindings.any(binding => binding_writes_subject(binding)) {
        BlockSubject
      } else {
        BlockEnvironment
      }
  }
}

///|
/// The environment a dot form runs in. A dot switches the subject: the frame's
/// `bindings` are the receiver's own environment — the builtin table for an
/// ordinary value, its own table for an env — its `subject` is the receiver, its
/// `own` is empty, and the `ambient` of the code that wrote the dot is carried
/// over untouched. A method call builds the same frame, so `receiver.name` and
/// `receiver.{ name }` resolve the name the same way. `self = value` builds the
/// same frame over the frame it is written in, which is what makes
/// `{ ...; self = $e; ... }` and `$e.{ ... }` one form. Only a callee that can look
/// at the frame gets one: `eval_call` skips it for a pure builtin.
fn with_env(interp : Interpreter, env : Env, receiver : Value) -> Env {
  {
    own: @sorted_map.SortedMap::empty(),
    bindings: subject_environment(interp, receiver),
    ambient: env.bound_table(),
    subject: receiver,
  }
}

///|
/// The function a dot call names: the subject's own table first, then the names
/// beside the frame the dot would open. A dot frame binds nothing of its own, so
/// this is what looking the name up in that frame answers — without building the
/// frame.
fn lookup_method(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  name : String,
) -> Value? {
  if subject_environment(interp, receiver).get(name) is Some(value) {
    Some(value)
  } else {
    env.lookup_beside(name)
  }
}

///|
/// The names a receiver brings to a dot form: an env hands over its own table,
/// and every other value brings the builtin table, which is the environment it
/// was made in.
fn subject_environment(
  interp : Interpreter,
  receiver : Value,
) -> @sorted_map.SortedMap[String, Value] {
  match receiver {
    VEnv(table) => table
    _ => interp.initial
  }
}

///|
/// Whether one element writes the subject: `self = value`, an index entry, or a
/// path that starts at `self`. A path under a value name binds a name instead, the
/// way a `$name = value` element does.
fn binding_writes_subject(binding : CoreBinding) -> Bool {
  match binding {
    CBSelf(_) | CBIndex(_, _) => true
    CBPath(base, _, _) => base.core is CSelfRef
    CBNamed(_, _) => false
  }
}

///|
/// The value a block answers once its statements have run. `value` is what its last
/// expression produced, and only a block that ends in one answers it.
fn block_value(env : Env, statements : Array[CoreStmt], value : Value) -> Value {
  match block_value_kind(statements) {
    BlockExpression => value
    BlockSubject => env.subject_value()
    BlockEnvironment => Value::env(env.snapshot())
  }
}

///|
/// The index of the entry whose value is being read. The parser only writes
/// `IndexRef` inside such a value, so a read outside one is a bug here and not
/// something a program can cause.
fn index_ref_of(interp : Interpreter) -> Value {
  if interp.index_ref is Some(index) {
    index
  } else {
    abort("an index reference was read outside its entry")
  }
}

///|
/// Read the place at the end of the path a binding is writing. The parser only
/// writes `PathRef` inside such a value, so a read outside one is a bug here and
/// not something a program can cause. A field is read straight out of its env; an
/// index goes through `get` like a bracket does, in the frame the value is
/// evaluated in.
fn path_read(interp : Interpreter, env : Env) -> Value raise FrostError {
  match interp.path_ref {
    Some(TargetField(parent, name, pos)) => field_of(parent, name, pos)
    Some(TargetIndex(parent, index, pos)) =>
      get_element(interp, env, parent, index, pos)
    None => abort("a path reference was read outside its binding")
  }
}
