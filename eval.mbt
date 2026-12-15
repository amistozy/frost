///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval` calls is what makes the REPL stateful; `new` installs the
/// builtins and starts from the environment they define.
struct Interpreter {
  /// The environment the program runs in: the builtins as its table, the builtins
  /// as its subject, and every top-level binding made since. A program is a dot
  /// block on the builtins that never ends, so its frame grows and its value is
  /// never taken.
  mut global : Env
  /// The builtins and nothing else, in the table the program's frame starts
  /// from. A dot on a value searches it before any scope, which is what keeps a
  /// binding from taking over `length`, `map` or `println` for a value; a subject
  /// that is not an env brings it back as its table.
  initial : EnvTable
  /// The text `print` and `println` produced since the last `take_output`, in
  /// the interpreter rather than on the process's standard output so that
  /// evaluation stays deterministic and the CLI can order it around prompts.
  output : StringBuilder
  /// The call a `CCall` hands to `apply`: one record per interpreter, rewritten
  /// by every call instead of allocated per call — see `CallRecord`.
  call : CallRecord
  /// The index of the entry whose value is being read. `[i] op= v` reads the
  /// element through it, so the index expression is evaluated once for the read
  /// and the `set` that follows; `IndexRef` reads it. A value is saved and restored
  /// around that read, so a nested entry cannot disturb it.
  mut index_ref : Value?
  /// The values the dot form being evaluated wrote beside its receiver: installed
  /// before its block runs and restored after, so a dot inside that block cannot
  /// disturb the values the form is still reading. An empty array installs
  /// nothing, which is what lets a block that wrote no value of its own — the
  /// inner levels of a path write — read the array the form around it installed.
  mut prepared : Array[Value]
  /// The value the last statement of a block produced, where the block that owns
  /// it reads it. `run_statements` answers the environment it built, and the
  /// value travels here instead of in a returned pair, which would be one
  /// allocation per block evaluation.
  mut last_value : Value
  /// How many env renderings are open. An env's `&str` is Frost code, so a
  /// `&str` that renders the env it belongs to would call itself forever; this
  /// counter bounds the nesting.
  mut render_depth : Int32
}

///|
/// An interpreter with the builtins installed and an empty global frame.
pub fn Interpreter::new() -> Interpreter {
  let initial = builtin_table
  {
    global: Env::new(initial, Value::env(initial)),
    initial,
    output: StringBuilder(),
    call: CallRecord::new(),
    index_ref: None,
    prepared: [],
    last_value: Value::nil(),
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
#inline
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
const MAX_RENDER_DEPTH : Int32 = 64

///|
/// The `&str` an env answers rendering with: its own, unless that is the builtin
/// which renders it in the first place. A frame built on the builtins carries
/// that one in its table, so taking it would call itself.
fn custom_str(table : EnvTable) -> Value? {
  table
  .get("&str")
  .filter(function => !(function is VRef(Builtin("str", _, _))))
}

///|
/// Write a value the way Frost shows it: a string is its text, a collection its
/// notation with the entries written the same way, and an env the text a `&str`
/// of its own answers — not the builtin that every frame carries. Rendering is
/// therefore ordinary Frost code: it can raise, and an env that renders itself
/// stops at `MAX_RENDER_DEPTH`.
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
        if self.render_depth >= MAX_RENDER_DEPTH {
          raise eval_error(
            pos, "`&str` renders too deeply; does it render `self`?",
          )
        }
        self.render_depth += 1
        defer {
          self.render_depth -= 1
        }
        let text = self.call_env_function(
          caller, value, function, empty_arguments, pos,
        )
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
/// Call a function an env brought, with the env itself as the receiver: the `&str`
/// a rendering asks for, or the `&add` a `+` falls back to. A builtin that reads
/// only its receiver and its arguments (`Pure`) cannot observe the frame a dot
/// would open, so it runs in the caller's; anything else runs in that frame.
fn Interpreter::call_env_function(
  self : Interpreter,
  caller : Env,
  env_value : Value,
  function : Value,
  arguments : Array[Value],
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
  record.arguments = arguments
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
  match value {
    // A collection or an env may contain an env whose `&str` is Frost code, so
    // only those need the interpreter to render them.
    VVector(_) | VMap(_) | VEnv(_) => {
      let builder = StringBuilder()
      self.write_text(caller, value, builder, pos)
      builder.to_string()
    }
    _ => value.display()
  }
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
  let global = run_statements(self, self.global, statements)
  self.global = global
  self.last_value
}

///|
/// The value or values one element of a binding statement evaluates to: one for a
/// name or for the subject, two for an index entry. Kept apart from `Value` so the
/// apply pass knows what it is holding without re-reading the binding.
priv enum PreparedBinding {
  PValue(Value)
  PIndex(Value, Value)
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
  let prepared = bindings.map(binding => eval_binding(interp, env, binding))
  let mut extended = env
  for index, binding in bindings {
    extended = apply_binding(interp, extended, binding, prepared[index])
  }
  extended
}

///|
/// Bind one statement's value.
///
/// A statement that binds one element — which is what `$x = value;` and
/// `self = value;` are — evaluates and applies it directly: the `PreparedBinding`
/// the multi-element pass needs would be one allocation per binding. Only an
/// index entry, which carries two values, goes through that pass.
fn bind_binding(
  interp : Interpreter,
  env : Env,
  binding : CoreBinding,
) -> Env raise FrostError {
  match binding {
    CBNamed(name, value_node) =>
      bind_name(env, name, value_node, eval_core(interp, env, value_node))
    CBSelf(value_node) =>
      with_env(interp, env, eval_core(interp, env, value_node))
    CBIndex(_, _) =>
      apply_binding(interp, env, binding, eval_binding(interp, env, binding))
  }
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
  if name.has_prefix("&") {
    guard value is VRef(_) else {
      raise eval_error(
        value_node.pos,
        "`\{name}` needs a function, got \{value.type_name()}",
      )
    }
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
/// Evaluate statements in order in `env` and return the extended environment.
/// An expression statement evaluates for its value and effects without changing
/// the subject. The value of the last statement is left in `last_value` for the
/// block that owns it, which is what keeps a block evaluation to one environment.
fn run_statements(
  interp : Interpreter,
  env : Env,
  statements : Array[CoreStmt],
) -> Env raise FrostError {
  let mut current = env
  let mut result = Value::nil()
  for statement in statements {
    match statement {
      CBind(binding) => {
        current = bind_binding(interp, current, binding)
        if binding_writes_subject(binding) {
          result = current.subject_value()
        } else {
          result = Value::nil()
        }
      }
      CBindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        if bindings.any(binding => binding_writes_subject(binding)) {
          result = current.subject_value()
        } else {
          result = Value::nil()
        }
      }
      CEval(node) => result = eval_core(interp, current, node)
    }
  }
  interp.last_value = result
  current
}

///|
/// Read a name, or report the position of the expression that needed it.
#inline
fn value_of(env : Env, name : String, pos : Position) -> Value raise FrostError {
  name_or_error(env.lookup(name), name, pos)
}

///|
/// The answer to a lookup already made: the value when there is one, and the
/// `undefined name` message when there is not — the one copy of it that both a
/// frame and the dot fast paths report.
#inline
fn name_or_error(
  found : Value?,
  name : String,
  pos : Position,
) -> Value raise FrostError {
  guard found is Some(value) else {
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
    CPrepared(index) => prepared_value(interp, index)
    CVectorLit(items) =>
      Value::vector(
        @vector.from_array(items.map(item => eval_core(interp, env, item))),
      )
    CMapLit(entries) => {
      // One build from the entries the literal wrote, the way the standard
      // library's `SortedMap` constructor builds a map from an array: a later
      // entry for the same key still wins, exactly like `insert`.
      let pairs = entries.map(entry => {
        let (key_node, value_node) = entry
        let key = map_key_of(
          interp,
          env,
          eval_core(interp, env, key_node),
          key_node.pos,
        )
        let value = eval_core(interp, env, value_node)
        (key, value)
      })
      Value::map(@sorted_map.SortedMap(pairs))
    }
    CFnLit(params, body) => Value::function(Closure(params, body))
    CCall(name, argument_nodes) => {
      eval_call(interp, env, name, argument_nodes, node.pos)
      apply(interp)
    }
    CWith(receiver_node, value_nodes, body) =>
      eval_with(interp, env, receiver_node, value_nodes, body)
    CIf(condition, then_branch, else_branch) =>
      if eval_operand(interp, env, condition).is_truthy() {
        eval_core(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval_core(interp, env, branch)
      } else {
        env.subject_value()
      }
    CBlock(statements) => {
      // A block introduces a scope by threading an extended environment
      // through its statements. Bindings are visible to later statements in
      // the block only; the outer environment is never mutated. What the block
      // answers is `block_value`: the environment it built, or the subject its
      // last statement wrote.
      let block_env = run_statements(interp, env, statements)
      block_value(block_env, statements, interp.last_value)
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
      eval_binary(interp, env, op, left, right, node.pos)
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
#inline
fn eval_operand(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CNumberLit(value) => value
    CVarRef(name) => value_of(env, name, node.pos)
    CSelfRef => env.subject_value()
    CPrepared(index) => prepared_value(interp, index)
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
  // One pass over the arguments: whether one of them is named is answered while
  // the values are collected, so an ordinary call reads its arguments once.
  let mut any_named = false
  for argument in argument_nodes {
    if argument.name is Some(_) {
      any_named = true
    }
    values.push(eval_operand(interp, env, argument.value))
  }
  let record = interp.call
  if any_named {
    record.names = Some(argument_nodes.map(argument => argument.name))
  } else {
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
/// A call that a dot wrote runs in the frame the dot opened, so its callee is read
/// there and its receiver is not a field of the node at all: the frame's subject
/// is the receiver, and a builtin that reads it falls back to `subject_value`.
#inline
fn eval_call(
  interp : Interpreter,
  env : Env,
  name : String,
  argument_nodes : Array[Arg[CoreNode]],
  position : Position,
) -> Unit raise FrostError {
  let value = value_of(env, name, position)
  eval_arguments(interp, env, argument_nodes)
  let record = interp.call
  record.env = env
  record.receiver = None
  record.callee = value
  record.position = position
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
    CCall(name, argument_nodes) => {
      eval_call(interp, env, name, argument_nodes, node.pos)
      None
    }
    CIf(condition, then_branch, else_branch) =>
      if eval_operand(interp, env, condition).is_truthy() {
        eval_core_tail(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval_core_tail(interp, env, branch)
      } else {
        Some(env.subject_value())
      }
    CAnd(left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      if left.is_truthy() {
        eval_core_tail(interp, env, right_node)
      } else {
        Some(left)
      }
    }
    COr(left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      if left.is_truthy() {
        Some(left)
      } else {
        eval_core_tail(interp, env, right_node)
      }
    }
    CWith(receiver_node, value_nodes, body) =>
      eval_with_tail(interp, env, receiver_node, value_nodes, body)
    CVarRef(name) => Some(value_of(env, name, node.pos))
    CSelfRef => Some(env.subject_value())
    CBlock(statements) => eval_core_tail_block(interp, env, statements)
    _ => Some(eval_core(interp, env, node))
  }
}

///|
/// A block in tail position: its statements run as usual and a last expression
/// statement — lowered to `CEval` — is evaluated in tail position, so
/// `{ ...; f(x) }` is a tail call.
fn eval_core_tail_block(
  interp : Interpreter,
  env : Env,
  statements : Array[CoreStmt],
) -> Value? raise FrostError {
  let length = statements.length()
  if length == 0 {
    return Some(block_value(env, statements, Value::nil()))
  }
  let mut current = env
  for index in 0..<(length - 1) {
    match statements[index] {
      CBind(binding) => current = bind_binding(interp, current, binding)
      CBindMany(bindings) => current = bind_all(interp, current, bindings)
      CEval(node) => ignore(eval_core(interp, current, node))
    }
  }
  match statements[length - 1] {
    CBind(binding) =>
      if binding is CBSelf(value_node) {
        return eval_core_tail(interp, current, value_node)
      } else {
        current = bind_binding(interp, current, binding)
      }
    CBindMany(bindings) => current = bind_all(interp, current, bindings)
    CEval(node) => return eval_core_tail(interp, current, node)
  }
  // A block that ends in a binding answers its subject or its environment,
  // never the value of an expression.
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
/// allocates one frame rather than one per name or per change of subject. A
/// default is the only part that needs a frame of its own, because it runs in the
/// frame built so far.
fn bind_positional_arguments(
  interp : Interpreter,
  caller : Env,
  subject : Value?,
  params : Array[CoreParam],
  values : Array[Value],
) -> Env raise FrostError {
  if params.is_empty() {
    // No parameter table to build: a zero-argument call runs in the frame it
    // was written in, with the subject a dot supplied.
    return if subject is Some(value) {
      caller.with_subject(value)
    } else {
      caller
    }
  }
  let mut own = caller.own
  let count = values.length()
  for index, param in params {
    if index < count {
      own = own.insert(param.name, values[index])
    } else if param.default is Some(default_node) {
      // A default runs in the frame built so far, subject included, so that
      // frame exists for as long as the default runs and no longer.
      let frame = if subject is Some(value) {
        caller.with_own_and_subject(own, value)
      } else {
        caller.with_own(own)
      }
      let value = eval_core(interp, frame, default_node)
      own = own.insert(param.name, value)
    } else {
      own = own.insert(param.name, Value::nil())
    }
  }
  // One frame for the call: the parameters' table, with the subject the dot
  // supplied when there is one. A plain call keeps the subject it runs in, so
  // it takes the same frame the caller has, with a new own table.
  if subject is Some(value) {
    caller.with_own_and_subject(own, value)
  } else {
    caller.with_own(own)
  }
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
  let pending = positionals.iter()
  for index, param in params {
    if bound[index] {
      continue
    }
    if pending.next() is Some(value) {
      call_env = call_env.bind(param.name, value)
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
/// short-circuit and may return either operand. The interpreter and the caller's
/// frame are for the arithmetic operators, which can run Frost code: `+`, `-`,
/// `*`, `/` and `%` fall back to an env's own `add`, `sub`, `mul`, `div` or `mod`.
fn eval_binary(
  interp : Interpreter,
  caller : Env,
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
        _ => {
          let fallback = eval_env_operator(
            interp, caller, "&add", left, right, position,
          )
          guard fallback is Some(value) else {
            raise add_error(left, right, position)
          }
          value
        }
      }
    Sub =>
      match (left, right) {
        (VNumber(a), VNumber(b)) => Value::number(a - b)
        _ => {
          let fallback = eval_env_operator(
            interp, caller, "&sub", left, right, position,
          )
          guard fallback is Some(value) else {
            raise number_operand_error("-", left, right, position)
          }
          value
        }
      }
    Mul =>
      match (left, right) {
        (VNumber(a), VNumber(b)) => Value::number(a * b)
        _ => {
          let fallback = eval_env_operator(
            interp, caller, "&mul", left, right, position,
          )
          guard fallback is Some(value) else {
            raise number_operand_error("*", left, right, position)
          }
          value
        }
      }
    Div =>
      match (left, right) {
        (VNumber(a), VNumber(b)) =>
          if b == 0.0 {
            raise eval_error(position, "division by zero")
          } else {
            Value::number(a / b)
          }
        _ => {
          let fallback = eval_env_operator(
            interp, caller, "&div", left, right, position,
          )
          guard fallback is Some(value) else {
            raise number_operand_error("/", left, right, position)
          }
          value
        }
      }
    Mod =>
      match (left, right) {
        (VNumber(a), VNumber(b)) =>
          if b == 0.0 {
            raise eval_error(position, "division by zero in `%`")
          } else {
            Value::number(a % b)
          }
        _ => {
          let fallback = eval_env_operator(
            interp, caller, "&mod", left, right, position,
          )
          guard fallback is Some(value) else {
            raise number_operand_error("%", left, right, position)
          }
          value
        }
      }
    Eq | Ne => {
      // Equality asks an env's `key` first, so the order a type defines and the
      // equality it has cannot disagree; everything else is structural, and an env
      // with no key is never equal to anything.
      let same = values_equal(interp, caller, left, right, position)
      if op is Eq {
        Value::boolean(same)
      } else {
        Value::boolean(!same)
      }
    }
    Lt | Le | Gt | Ge => {
      // An ordering puts every data value in one total order; an env takes part
      // through the `key` it answers, and both sides are read that way.
      let order = compare_values(
        interp,
        caller,
        left,
        right,
        op.symbol(),
        position,
        0,
      )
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
/// The error `+` reports for a pair it cannot add, after the `add` an env on the
/// left brings had its chance.
fn add_error(left : Value, right : Value, position : Position) -> FrostError {
  eval_error(
    position,
    "`+` expects two numbers, two strings, or two vectors, got \{left.type_name()} and \{right.type_name()}",
  )
}

///|
/// An arithmetic operator's fallback: the function the value on the left brings
/// under `name` — an env's own `add`, `sub`, `mul`, `div` or `mod` — called with
/// the right operand, in a frame on that env. `None` when the left side brings no
/// such function, which leaves the operator to report the pair it cannot use.
fn eval_env_operator(
  interp : Interpreter,
  caller : Env,
  name : String,
  left : Value,
  right : Value,
  position : Position,
) -> Value? raise FrostError {
  guard left is VEnv(table) else { return None }
  guard table.get(name) is Some(function) else { return None }
  Some(interp.call_env_function(caller, left, function, [right], position))
}

///|
/// The error a numeric operator reports when an operand is not a number. It is a
/// value rather than the pair of numbers `-`, `*`, `/` and `%` used to ask a
/// helper for, because a pair would be one allocation per arithmetic step; each
/// operator matches its operands where it has them and asks for the message only
/// when the match fails.
fn number_operand_error(
  op : String,
  left : Value,
  right : Value,
  position : Position,
) -> FrostError {
  eval_error(
    position,
    "`\{op}` expects two numbers, got \{left.type_name()} and \{right.type_name()}",
  )
}

///|
/// The value a comparison reads: an env is replaced by what its `key` answers,
/// and a key that is an env is read the same way, so a chain of envs ends at a
/// data value. `None` when the chain reaches an env that answers no `key`: such
/// an env has no order and is never equal to anything. A chain deeper than
/// `MAX_COMPARE_DEPTH` is reported rather than followed, so a `key` that returns
/// itself ends in an error.
fn comparison_key(
  interp : Interpreter,
  caller : Env,
  value : Value,
  position : Position,
) -> Value? raise FrostError {
  let mut current = value
  let mut depth = 0
  while current is VEnv(table) {
    guard table.get("&key") is Some(function) else { return None }
    depth += 1
    if depth > MAX_COMPARE_DEPTH {
      raise eval_error(
        position, "`key` is nested too deeply; does it return itself?",
      )
    }
    current = interp.call_env_function(
      caller, current, function, empty_arguments, position,
    )
  }
  Some(current)
}

///|
/// Whether two values are the same: what `==` answers, and what `contains` and a
/// collection's own equality ask. A value that answers `key` is compared through
/// it, the way an ordering compares it; a key that is an env is read through its
/// own `key`, and a chain that reaches no key is never equal. Everything else is
/// structural — numbers and strings by value, vectors and maps by contents — and
/// a function is never equal to anything. A cyclic key is reported rather than
/// followed forever.
fn values_equal(
  interp : Interpreter,
  caller : Env,
  left : Value,
  right : Value,
  position : Position,
) -> Bool raise FrostError {
  values_equal_at(interp, caller, left, right, position, 0)
}

///|
/// `values_equal` with the depth the nested collections have reached.
fn values_equal_at(
  interp : Interpreter,
  caller : Env,
  left : Value,
  right : Value,
  position : Position,
  depth : Int32,
) -> Bool raise FrostError {
  if depth > MAX_COMPARE_DEPTH {
    raise eval_error(
      position, "comparison is nested too deeply; a `key` may return itself",
    )
  }
  guard comparison_key(interp, caller, left, position) is Some(left_key) else {
    return false
  }
  guard comparison_key(interp, caller, right, position) is Some(right_key) else {
    return false
  }
  match (left_key, right_key) {
    (VNil, VNil) => true
    (VBool(a), VBool(b)) => a == b
    (VNumber(a), VNumber(b)) => a == b
    (VString(a), VString(b)) => a == b
    (VVector(a), VVector(b)) => {
      let count = a.length()
      if count != b.length() {
        return false
      }
      for index in 0..<count {
        let same = values_equal_at(
          interp,
          caller,
          a[index],
          b[index],
          position,
          depth + 1,
        )
        if !same {
          return false
        }
      }
      true
    }
    (VMap(a), VMap(b)) => {
      if a.length() != b.length() {
        return false
      }
      for key, value in a {
        guard b.get(key) is Some(other) else { return false }
        if !values_equal_at(interp, caller, value, other, position, depth + 1) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
/// How deep a comparison follows keys and nested collections before it reports a
/// cycle. A `key` that returns itself, directly or through a vector or map, would
/// otherwise never reach a data value.
const MAX_COMPARE_DEPTH : Int32 = 100

///|
/// The place a data value has in the total order: the order the type table lists
/// the types in. Only data values have one; an env is read through its `key`
/// before it gets here, and a function has no place at all.
fn order_rank(value : Value) -> Int32 {
  match value {
    VNil => 0
    VBool(_) => 1
    VNumber(_) => 2
    VString(_) => 3
    VVector(_) => 4
    VMap(_) => 5
    VEnv(_) | VRef(_) => abort("only a data value has a rank")
  }
}

///|
/// The key an ordering compares: the value's `key` chain, or the error that an
/// env on the way down has no `key` at all. Both sides of an ordering read
/// through it, so the message is written once.
fn ordered_key(
  interp : Interpreter,
  caller : Env,
  value : Value,
  label : StringView,
  position : Position,
) -> Value raise FrostError {
  guard comparison_key(interp, caller, value, position) is Some(key) else {
    raise eval_error(
      position,
      "`\{label}` needs an env with a `key` to compare by, and this env has none",
    )
  }
  key
}

///|
/// The order of two values. Every data value has a place: values of different
/// types compare by the rank their type has, and values of one type compare by
/// contents in the standard library's shortlex order — the shorter value first,
/// then element by element or entry by entry. A string compares as `String`
/// does, by UTF-16 code unit, and a vector or a map compares as its standard
/// container does. An env is read through its `key` chain first, so a key may be
/// any data value. A function, an env whose chain reaches no key, and NaN have no
/// place in the order, and each is reported instead of given one, naming the
/// operation `label` gave as the one that asked.
///
/// `depth` bounds the recursion through keys and collections, so a cycle is an
/// error rather than a stack overflow.
fn compare_values(
  interp : Interpreter,
  caller : Env,
  left : Value,
  right : Value,
  label : StringView,
  position : Position,
  depth : Int32,
) -> Int32 raise FrostError {
  if depth > MAX_COMPARE_DEPTH {
    raise eval_error(
      position, "comparison is nested too deeply; a `key` may return itself",
    )
  }
  let left_key = ordered_key(interp, caller, left, label, position)
  let right_key = ordered_key(interp, caller, right, label, position)
  if left_key is VRef(_) || right_key is VRef(_) {
    raise eval_error(
      position,
      "`\{label}` cannot compare a function; a function is not data",
    )
  }
  let left_rank = order_rank(left_key)
  let right_rank = order_rank(right_key)
  if left_rank != right_rank {
    return if left_rank < right_rank { -1 } else { 1 }
  }
  match (left_key, right_key) {
    (VNil, _) => 0
    (VBool(a), VBool(b)) => if a == b { 0 } else if a { 1 } else { -1 }
    (VNumber(a), VNumber(b)) => compare_numbers(label, a, b, position)
    (VString(a), VString(b)) => a.compare(b)
    (VVector(a), VVector(b)) => {
      // Shortlex, the way `Vector::compare` reads it: the shorter vector is
      // first whatever its elements are, and only equal lengths compare their
      // elements.
      let count = a.length()
      if count != b.length() {
        return if count < b.length() { -1 } else { 1 }
      }
      for index in 0..<count {
        let order = compare_values(
          interp,
          caller,
          a[index],
          b[index],
          label,
          position,
          depth + 1,
        )
        if order != 0 {
          return order
        }
      }
      0
    }
    (VMap(a), VMap(b)) => {
      // Shortlex, the way `SortedMap::compare` reads it: fewer entries first,
      // then entry by entry in key order, comparing the key and then the value.
      let count = a.length()
      if count != b.length() {
        return if count < b.length() { -1 } else { 1 }
      }
      let left_keys = a.keys().collect()
      let right_keys = b.keys().collect()
      for index in 0..<count {
        let key_order = left_keys[index].compare(right_keys[index])
        if key_order != 0 {
          return key_order
        }
        let value_order = compare_values(
          interp,
          caller,
          a.get(left_keys[index]).unwrap(),
          b.get(right_keys[index]).unwrap(),
          label,
          position,
          depth + 1,
        )
        if value_order != 0 {
          return value_order
        }
      }
      0
    }
    _ => abort("every data value has an order")
  }
}

///|
/// The order of two numbers. NaN has no place in an order — it is neither less
/// than, greater than nor equal to anything — so the caller reports it instead of
/// choosing a position it does not have. `-0.0` and `0.0` are one number.
fn compare_numbers(
  label : StringView,
  left : Double,
  right : Double,
  position : Position,
) -> Int32 raise FrostError {
  if left < right {
    -1
  } else if left > right {
    1
  } else if left == right {
    0
  } else {
    raise eval_error(
      position,
      "`\{label}` cannot compare NaN; NaN has no order",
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
#inline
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
/// The environment a dot form or `self = value` runs in. A dot switches the
/// subject: the frame's `bindings` become the receiver's own environment — the
/// builtin table for an ordinary value, its own table for an env — and its
/// `subject` is the receiver. `self = value` builds the same frame over the frame
/// it is written in, which is what makes `{ ...; self = $e; ... }` and
/// `$e.{ ... }` one form.
///
/// A receiver with a table of its own rebuilds the frame around that table, and
/// an env receiver always does. When both subjects are values the table does not
/// change: the frame keeps its names and only `subject` changes, so a value dot
/// nested in a frame on a value keeps the outer names and `self = self` is a
/// no-op. An env receiver empties `own` into the ambient; a value receiver from
/// an env keeps the frame's own names and the env's unclaimed names in `own`,
/// letting only the names the builtin table claims sink into the ambient. A dot
/// whose body is one name read, or one call of a pure builtin, does not build one
/// at all; see `dot_name` and `dot_call`.
fn with_env(interp : Interpreter, env : Env, receiver : Value) -> Env {
  if !(env.subject is VEnv(_)) && !(receiver is VEnv(_)) {
    return env.with_subject(receiver)
  }
  let bindings = subject_environment(interp, receiver)
  if env.subject is VEnv(old) && !(receiver is VEnv(_)) {
    // Switching from an env subject to a value: the new table is the builtin
    // table, so only names it claims have to sink under it; the frame's own
    // names and the env's other names stay in `own`.
    let same_table = physical_equal(old, bindings)
    if same_table {
      // The old env brings the same table as the receiver (the common
      // top-level case): unless an own name shadows a builtin, the frame's
      // tables stay as they are and only the subject changes. Every builtin
      // name starts with `&`, so only those own names can be claimed.
      let mut claimed = false
      for (key, _) in env.own {
        if key.has_prefix("&") && bindings.get(key) is Some(_) {
          claimed = true
          break
        }
      }
      if !claimed {
        return env.with_subject(receiver)
      }
    }
    let mut own = @sorted_map.SortedMap::empty()
    let mut demoted = @sorted_map.SortedMap::empty()
    for (key, value) in env.own {
      if key.has_prefix("&") && bindings.get(key) is Some(_) {
        demoted = demoted.insert(key, value)
      } else {
        own = own.insert(key, value)
      }
    }
    if !same_table {
      for (key, value) in old {
        if !(key.has_prefix("&") && bindings.get(key) is Some(_)) &&
          own.get(key) is None {
          own = own.insert(key, value)
        }
      }
    }
    return {
      own,
      bindings,
      ambient: env.ambient.merge(demoted),
      subject: receiver,
    }
  }
  {
    own: @sorted_map.SortedMap::empty(),
    bindings,
    ambient: env.bound_table(),
    subject: receiver,
  }
}

///|
/// The value a dot body reads, resolved without opening the frame the dot would
/// build. The lookup mirrors `with_env`: a value on both sides leaves the frame
/// unchanged, so `env.lookup` is the answer; an env receiver checks the receiver's
/// table before the names beside it; a value receiver from an env checks the kept
/// own names, then the builtin table, then the old env's unclaimed names, then
/// the ambient.
fn lookup_in_frame(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  name : String,
) -> Value? {
  if !(env.subject is VEnv(_)) && !(receiver is VEnv(_)) {
    return env.lookup(name)
  }
  if !(receiver is VEnv(_)) {
    if env.subject is VEnv(old) {
      // Builtins live under `&` names in the initial table.
      let builtin = if name.has_prefix("&") {
        interp.initial.get(name)
      } else {
        None
      }
      if env.own.get(name) is Some(value) && builtin is None {
        return Some(value)
      }
      if builtin is Some(value) {
        return Some(value)
      }
      if !physical_equal(old, interp.initial) {
        if old.get(name) is Some(value) {
          return Some(value)
        }
      }
      return env.ambient.get(name)
    }
  }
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
#inline
fn subject_environment(interp : Interpreter, receiver : Value) -> EnvTable {
  match receiver {
    VEnv(table) => table
    _ => interp.initial
  }
}

///|
/// Whether one element writes the subject: `self = value` or an index entry. A
/// name element binds a name instead, the way a `$name = value` does.
#inline
fn binding_writes_subject(binding : CoreBinding) -> Bool {
  match binding {
    CBSelf(_) | CBIndex(_, _) => true
    CBNamed(_, _) => false
  }
}

///|
/// The value a block answers once its statements have run. `value` is what its last
/// expression produced, and only a block that ends in one answers it.
#inline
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
  guard interp.index_ref is Some(index) else {
    abort("an index reference was read outside its entry")
  }
  index
}

///|
/// One value the enclosing dot form evaluated before it opened its frame. The
/// parser only writes `Prepared` inside the block of the form that wrote it, so a
/// read that finds nothing is a bug here and not something a program can cause.
fn prepared_value(interp : Interpreter, index : Int32) -> Value {
  guard index >= 0 && index < interp.prepared.length() else {
    abort("a prepared value was read outside its form")
  }
  interp.prepared[index]
}

///|
/// Evaluate the values a dot form wrote beside its receiver, left to right, in the
/// frame the form is written in. The array becomes the slot the block reads them
/// from.
fn eval_values(
  interp : Interpreter,
  env : Env,
  nodes : Array[CoreNode],
) -> Array[Value] raise FrostError {
  if nodes.is_empty() {
    return empty_arguments
  }
  nodes.map(node => eval_operand(interp, env, node))
}

///|
/// Evaluate one dot form: the receiver and the values written beside it, in the
/// frame the form is written in and in source order, then the block in the frame
/// the receiver opens.
fn eval_with(
  interp : Interpreter,
  env : Env,
  receiver_node : CoreNode,
  value_nodes : Array[CoreNode],
  body : CoreNode,
) -> Value raise FrostError {
  let receiver = eval_core(interp, env, receiver_node)
  let values = eval_values(interp, env, value_nodes)
  if dot_name(interp, env, receiver, body) is Some(value) {
    return value
  }
  if dot_call(interp, env, receiver, values, body) {
    return apply(interp)
  }
  let frame = with_env(interp, env, receiver)
  if values.is_empty() {
    return eval_core(interp, frame, body)
  }
  let saved = interp.prepared
  interp.prepared = values
  defer {
    interp.prepared = saved
  }
  eval_core(interp, frame, body)
}

///|
/// The same form in tail position: the body's own tail call becomes the call the
/// trampoline performs, and the values the form installed are restored either way.
fn eval_with_tail(
  interp : Interpreter,
  env : Env,
  receiver_node : CoreNode,
  value_nodes : Array[CoreNode],
  body : CoreNode,
) -> Value? raise FrostError {
  let receiver = eval_core(interp, env, receiver_node)
  let values = eval_values(interp, env, value_nodes)
  if dot_name(interp, env, receiver, body) is Some(value) {
    return Some(value)
  }
  if dot_call(interp, env, receiver, values, body) {
    return None
  }
  let frame = with_env(interp, env, receiver)
  if values.is_empty() {
    return eval_core_tail(interp, frame, body)
  }
  let saved = interp.prepared
  interp.prepared = values
  defer {
    interp.prepared = saved
  }
  eval_core_tail(interp, frame, body)
}

///|
/// The fast path of a dot whose block is one name read: the name resolves in the
/// frame the dot would open, and `lookup_in_frame` answers it without building
/// that frame.
fn dot_name(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  body : CoreNode,
) -> Value? raise FrostError {
  guard body.core is CVarRef(name) else { return None }
  let found = lookup_in_frame(interp, env, receiver, name)
  Some(name_or_error(found, name, body.pos))
}

///|
/// Whether every argument is the form's value at its own position, in order: the
/// array the form evaluated already is the argument list, so nothing is copied.
fn prepared_in_order(arguments : Array[Arg[CoreNode]], count : Int32) -> Bool {
  if count != arguments.length() {
    return false
  }
  for index, argument in arguments {
    guard argument.value.core is CPrepared(at) && at == index else {
      return false
    }
  }
  true
}

///|
/// The fast path of a dot form: when its block is one call of a name the frame
/// resolves, the callee is already known, so the body is not evaluated again to
/// find it. A pure builtin (`Pure`) cannot observe the frame the dot would open,
/// so it runs in the caller's frame with the receiver the dot wrote; anything
/// else with no values of its own runs in the frame the dot would open. A form
/// that wrote values for a non-pure callee keeps the general path, which installs
/// them for `Prepared` reads. The values the form already evaluated are the
/// arguments. Fills the call record and answers `true` when it applies.
fn dot_call(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  values : Array[Value],
  body : CoreNode,
) -> Bool {
  guard body.core is CCall(name, arguments) else { return false }
  guard lookup_in_frame(interp, env, receiver, name) is Some(callee) else {
    return false
  }
  let pure = callee is VRef(Builtin(_, Pure, _))
  // A non-pure callee runs the body, which may install the form's values for a
  // `Prepared` read; leave that form to the general path. A pure builtin never
  // looks at the frame or the block, so its values are already its arguments.
  if !pure && !values.is_empty() {
    return false
  }
  // A form that wrote no value of its own reads the array the form around it
  // installed, so the fast path reads the same slot the block would.
  let store = if values.is_empty() { interp.prepared } else { values }
  let call_arguments : Array[Value] = if arguments.is_empty() {
    empty_arguments
  } else if prepared_in_order(arguments, store.length()) {
    store
  } else {
    let collected : Array[Value] = Array(capacity=arguments.length())
    for argument in arguments {
      guard argument.value.core is CPrepared(index) else { return false }
      guard index >= 0 && index < store.length() else { return false }
      collected.push(store[index])
    }
    collected
  }
  let (call_env, call_receiver) = if pure {
    (env, Some(receiver))
  } else {
    (with_env(interp, env, receiver), None)
  }
  let record = interp.call
  record.env = call_env
  record.receiver = call_receiver
  record.callee = callee
  record.arguments = call_arguments
  if arguments.any(argument => argument.name is Some(_)) {
    record.names = Some(arguments.map(argument => argument.name))
  } else {
    record.names = None
  }
  record.position = body.pos
  true
}
