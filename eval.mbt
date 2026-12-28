///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval_async` calls keeps its definitions between them; `new` installs
/// the builtins and starts from the environment they define.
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
  /// The last name the shared builtin table resolved, and what it found. The
  /// table never changes, and a hot loop keeps resolving the same builtin name,
  /// so one remembered answer spares a tree walk; a remembered miss is kept the
  /// same way.
  mut initial_cache_name : String?
  mut initial_cache_value : Value?
  /// The text `print` and `println` produced since the last `take_output`, in
  /// the interpreter rather than on the process's standard output so that
  /// evaluation stays deterministic and the CLI can flush it when it chooses.
  output : StringBuilder
  /// The text of the most recent recoverable failure recorded by `fail`, read
  /// by `why` and appended to rendered runtime errors as a diagnostic. Success
  /// does not clear it; only a later `fail` overwrites it.
  mut last_error : String?
  /// The trace captured for the most recent raised runtime error, paired with
  /// the error signature so `render_error` can attach it to that error.
  mut error_trace : ErrorTraceSlot?
  /// The call trace of the most recent runtime failure of this evaluation,
  /// returned by `last_trace`.
  mut last_trace_snapshot : CallTrace?
  /// The trace paired with `last_error` in the root task's failure slot.
  mut last_error_trace : CallTrace?
  /// The root task's active call frames; a spawned task owns its own stack.
  frames : FrameStack
  /// The call a `CCall` hands to `apply`: one record per interpreter, rewritten
  /// by every call instead of allocated per call — see `CallRecord`.
  call : CallRecord
  /// The values the dot form being evaluated wrote beside its receiver: installed
  /// before its block runs and restored after, so a dot inside that block cannot
  /// disturb the values the form is still reading. An empty array installs
  /// nothing, which is what lets a block that wrote no value of its own — the
  /// inner levels of a path write — read the array the form around it installed.
  mut prepared : Array[Value]
  /// The frame the last `CEnvValue` recorded. A top-level program ends in a
  /// one-slot `CPrepare` around `CEnvValue`, so its final `CEnvValue` runs last
  /// and leaves the program's frame with its answer in the prepare slot.
  mut captured_env : Env?
  /// How many env renderings are open. An env's `&str` is Frost code, so a
  /// `&str` that renders the env it belongs to would call itself forever; this
  /// counter bounds the nesting.
  mut render_depth : Int32
  /// One-element buffers for active single-value dot forms, indexed by nesting
  /// depth so a nested form cannot overwrite an outer form's values.
  single_buffers : Array[Array[Value]]
  /// How many single-value dot forms are currently active.
  mut single_depth : Int32
  /// Two-element buffers for active two-value dot forms, indexed the same way.
  pair_buffers : Array[Array[Value]]
  /// How many two-value dot forms are currently active.
  mut pair_depth : Int32
  /// The host callback that resolves module path expressions for this
  /// interpreter; `new` installs one that reports modules are unavailable.
  loader : ModuleLoader
  /// The directory relative module paths in the current evaluation resolve
  /// against: the entry program's directory, or the base directory of the
  /// module being evaluated.
  mut module_base : String
  /// Modules already evaluated, keyed by their canonical id.
  mut modules : EnvTable
  /// Canonical ids currently being evaluated, outermost first, for cycles.
  module_stack : Array[String]
  /// Module sources registered for position resolution, keyed by source number;
  /// source 0 is the top-level source passed to `eval_async`.
  mut sources : SourceTable
  /// The next module source number to hand out.
  mut next_source : Int32
  /// Shared async task group and root-task state.
  runtime : AsyncRuntime
  /// The filesystem root paths are restricted to, or `None` when unrestricted.
  fs_root : String?
  /// Per-evaluation step budget, or `None` for unlimited.
  step_limit : Int64?
  /// Per-evaluation wall-clock timeout in milliseconds, or `None`.
  timeout_ms : Int32?
  /// Buffered output limit in characters, or `None`.
  output_limit : Int32?
  /// Remaining evaluation steps for the current evaluation; -1 means unlimited.
  mut steps_left : Int64
  /// Epoch-millisecond deadline for the current evaluation; 0 means none.
  mut deadline : UInt64
  /// Steps until the next wall-clock check.
  mut clock_countdown : Int32
  /// Whether the current evaluation was asked to stop cooperatively.
  mut cancelled : Bool
  /// Whether any budget guard is active for the current evaluation.
  mut guarded : Bool
  /// The position of the last evaluated node, used to anchor failures that
  /// fire outside an evaluation step, such as a pending async timeout.
  mut last_pos : Position
}

///|
/// Build an interpreter with a loader and an entry directory.
fn Interpreter::make(
  loader : ModuleLoader,
  module_base : String,
) -> Interpreter {
  Interpreter::make_with(
    loader,
    module_base,
    builtin_table,
    None,
    None,
    None,
    None,
  )
}

///|
/// Build an interpreter from an explicit builtin table, filesystem root and
/// resource limits.
fn Interpreter::make_with(
  loader : ModuleLoader,
  module_base : String,
  initial : EnvTable,
  fs_root : String?,
  step_limit : Int64?,
  timeout_ms : Int32?,
  output_limit : Int32?,
) -> Interpreter {
  {
    global: Env::new(empty_env_table, Value::env(empty_env_table)),
    initial,
    initial_cache_name: None,
    initial_cache_value: None,
    output: StringBuilder(),
    last_error: None,
    error_trace: None,
    last_trace_snapshot: None,
    last_error_trace: None,
    frames: FrameStack::new(),
    call: CallRecord::new(),
    prepared: [],
    captured_env: None,
    render_depth: 0,
    single_buffers: [],
    single_depth: 0,
    pair_buffers: [],
    pair_depth: 0,
    loader,
    module_base,
    modules: empty_env_table,
    module_stack: [],
    sources: @sorted_map.SortedMap::empty(),
    next_source: 1,
    runtime: AsyncRuntime::new(),
    fs_root,
    step_limit,
    timeout_ms,
    output_limit,
    steps_left: -1,
    deadline: 0,
    clock_countdown: 0,
    cancelled: false,
    guarded: false,
    last_pos: Position::new(1, 1),
  }
}

///|
/// An interpreter with the builtins installed and an empty global frame.
pub fn Interpreter::new() -> Interpreter {
  Interpreter::make(no_module_loader, ".")
}

///|
/// An interpreter whose module path expressions are resolved by `loader`.
/// Relative paths start from `.` until `set_base_dir` names the entry directory.
pub fn Interpreter::with_loader(loader : ModuleLoader) -> Interpreter {
  Interpreter::make(loader, ".")
}

///|
/// The directory a relative module path in the next `eval_async` resolves against.
///
/// The interpreter switches the base directory to a module's own directory
/// while that module is evaluated and restores it afterwards.
pub fn Interpreter::set_base_dir(self : Interpreter, base_dir : String) -> Unit {
  self.module_base = base_dir
}

///|
/// The argument list of a call that wrote none. Arguments are only read, so every
/// zero-argument call shares this array instead of building one.
let empty_arguments : Array[Value] = []

///|
/// The names written beside a call's arguments, one slot per argument when the
/// call wrote at least one named argument.
type ArgumentNames = Array[String?]

///|
/// What one evaluation of a call hands to `apply`.
///
/// A call produces six things — the environment the callee runs in, the receiver
/// a dot supplied, the callee, the values of the arguments, the names they were
/// written with when there are any, and the position a diagnostic points at —
/// and it produces them on every step of a tail-recursive loop. Sent through a
/// tuple or an enum payload they are an allocation per step; a record that
/// outlives the call and is rewritten in place avoids that allocation. The
/// record also has a result slot for the direct dot-call fast path, so a direct
/// builtin does not have to wrap its answer in a result enum. A plain call
/// of one or two positional arguments keeps its values in the record itself
/// instead of building an argument array.
///
/// A reader copies the fields it needs before it evaluates anything else,
/// because evaluating a body or a default reenters and rewrites the same record.
priv struct CallRecord {
  /// The display name of the callee at the call site, used in call traces.
  mut name : String
  mut env : Env
  mut receiver : Value?
  mut callee : Value
  mut arguments : Array[Value]
  mut names : ArgumentNames?
  /// The number of inline arguments (one or two), or `-1` when `arguments`
  /// holds them.
  mut inline_count : Int32
  mut arg0 : Value
  mut arg1 : Value
  mut position : Position
  /// The value a direct dot call leaves for `eval_with`.
  mut dot_result : Value
}

///|
fn CallRecord::new() -> CallRecord {
  {
    name: "call",
    env: Env::new(empty_env_table, Value::nil()),
    receiver: None,
    callee: Value::nil(),
    arguments: [],
    names: None,
    inline_count: -1,
    arg0: Value::nil(),
    arg1: Value::nil(),
    position: Position::new(1, 1),
    dot_result: Value::nil(),
  }
}

///|
/// Append one character, the newline `println` ends a line with.
#inline
fn Interpreter::write_char(self : Interpreter, c : Char) -> Unit {
  self.output.write_char(c)
}

///|
/// Append a value the way `print` and `println` do: the text the interpreter
/// shows for it, written into the output buffer instead of into a copy.
#inline
fn Interpreter::print_value(
  self : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> Unit raise FrostError {
  self.write_text(caller, value, self.output, pos)
  self.check_output_limit(pos)
}

///|
/// Refuse output past the configured buffer limit.
fn Interpreter::check_output_limit(
  self : Interpreter,
  pos : Position,
) -> Unit raise FrostError {
  guard self.output_limit is Some(limit) else { return }
  if self.output.to_string().char_length() > limit {
    raise eval_error(pos, "output limit of \{limit} character(s) exceeded")
  }
}

///|
/// Enforce step, timeout and cancellation budgets on one evaluation step. The
/// no-budget path only checks one flag and is inlined into the evaluator; the
/// checking path stays out of line.
#inline
fn Interpreter::tick(
  self : Interpreter,
  pos : Position,
) -> Unit raise FrostError {
  if self.guarded {
    self.tick_slow(pos)
  }
}

///|
fn Interpreter::tick_slow(
  self : Interpreter,
  pos : Position,
) -> Unit raise FrostError {
  self.note_position(pos)
  if self.steps_left >= 0 {
    if self.steps_left == 0 {
      raise eval_error(pos, "evaluation step budget exceeded")
    }
    self.steps_left -= 1
  }
  if self.cancelled {
    raise eval_error(pos, "evaluation cancelled")
  }
  if self.deadline != 0 {
    if self.clock_countdown <= 0 {
      self.clock_countdown = 1024
      if @env.now() >= self.deadline {
        raise eval_error(pos, timeout_message(self.timeout_ms.unwrap_or(0)))
      }
    } else {
      self.clock_countdown -= 1
    }
  }
}

///|
/// The message for an evaluation that runs past its wall-clock budget.
fn timeout_message(ms : Int32) -> String {
  "evaluation timed out after \{ms} ms"
}

///|
/// Request cooperative cancellation of the current evaluation. The next
/// evaluation step observes the flag and ends with a runtime error.
pub fn Interpreter::cancel(self : Interpreter) -> Unit {
  self.cancelled = true
  self.guarded = true
}

///|
/// How many env renderings may nest. An env's `&str` is ordinary Frost code, so
/// a `&str` that renders the env it belongs to would call itself forever; the
/// limit turns that into a runtime error instead of a stack overflow.
const MAX_RENDER_DEPTH : Int32 = 64

///|
/// The `&str` hook a scope table carries, unless it is the builtin which renders
/// a value in the first place. A scope table may carry that one, and taking it
/// would call itself.
#inline
fn custom_str(table : EnvTable) -> Value? {
  table
  .get("&str")
  .filter(function => !(function.payload is PFunction(Builtin("str", _, _))))
}

///|
/// Write a value the way Frost shows it: a string is its text, a collection its
/// notation with the entries written the same way, and a value with a custom
/// `&str` hook the text that hook answers — not the builtin hook every scope
/// inherits. Rendering is therefore ordinary Frost code: it can raise, and a
/// value that renders itself stops at `MAX_RENDER_DEPTH`.
fn Interpreter::write_text(
  self : Interpreter,
  caller : Env,
  value : Value,
  builder : StringBuilder,
  pos : Position,
) -> Unit raise FrostError {
  if value.scope is Some(table) && custom_str(table) is Some(function) {
    guard is_callable(function) else {
      raise hook_callable_error("&str", function, pos)
    }
    if self.render_depth >= MAX_RENDER_DEPTH {
      raise eval_error(pos, "`&str` renders too deeply; does it render `self`?")
    }
    self.render_depth += 1
    defer {
      self.render_depth -= 1
    }
    let rendered = self.call_env_function(
      caller,
      value,
      function,
      empty_arguments,
      pos,
      name="&str",
    )
    guard rendered.payload is PString(text) else {
      raise eval_error(
        pos,
        "`&str` must answer a string, got \{rendered.type_name()}",
      )
    }
    builder.write_string(text)
    return
  }
  match value.payload {
    PNil => builder.write_string("nil")
    PBool(value) => builder.write_string(if value { "true" } else { "false" })
    PNumber(number) => write_number(builder, number)
    PString(text) => builder.write_string(text)
    PVector(VectorValue(items)) => {
      builder.write_string("@{")
      items.eachi((index, item) => {
        if index > 0 {
          builder.write_string(", ")
        }
        self.write_text(caller, item, builder, pos)
      })
      builder.write_char('}')
    }
    PMap(MapValue(entries)) => {
      builder.write_string("#{")
      entries.eachi((index, key, item) => {
        if index > 0 {
          builder.write_string(", ")
        }
        builder.write_string(key)
        builder.write_string(": ")
        self.write_text(caller, item, builder, pos)
      })
      builder.write_char('}')
    }
    PScope => builder.write_string("<env>")
    _ => value.write_text(builder)
  }
}

///|
/// Call a hook a value brought, with the value itself as the receiver: the `&str`
/// a rendering asks for, or the `&add` a `+` falls back to. A builtin that reads
/// only its receiver and its arguments (`Pure`) cannot observe the frame a dot
/// would open, so it runs in the caller's; anything else runs in that frame.
/// Callers check that the hook value is callable and report `&name` must be
/// callable otherwise.
fn Interpreter::call_env_function(
  self : Interpreter,
  caller : Env,
  env_value : Value,
  function : Value,
  arguments : Array[Value],
  pos : Position,
  name~ : String,
) -> Value raise FrostError {
  let call_env = if function.payload is PFunction(Builtin(_, Pure, _)) {
    caller
  } else {
    with_env(caller, env_value)
  }
  let record = self.call
  record.name = name
  record.env = call_env
  record.receiver = Some(env_value)
  record.callee = function
  record.arguments = arguments
  record.names = None
  record.inline_count = -1
  record.position = pos
  apply(self)
}

///|
/// The text this interpreter shows for a value in `caller`'s frame: what `str`
/// and `println` write, and what a collection element is written as. Unlike
/// `Value::display`, a value's scope `&str` hook is Frost code and may raise.
fn Interpreter::display_in(
  self : Interpreter,
  caller : Env,
  value : Value,
  pos : Position,
) -> String raise FrostError {
  let rendered = match value.payload {
    PVector(_) | PMap(_) | PScope => true
    _ => value.scope is Some(_)
  }
  if rendered {
    let builder = StringBuilder()
    self.write_text(caller, value, builder, pos)
    builder.to_string()
  } else {
    value.display()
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
/// Take everything written since the last call. The CLI drains this at the end
/// of a run.
pub fn Interpreter::take_output(self : Interpreter) -> String {
  let text = self.output.to_string()
  self.output.reset()
  text
}

///|
/// Bind a `$` or `&` name into the frame's own table. A binding does not label
/// the value it holds: a name belongs to a builtin, not to a reference. An `&`
/// name may hold any value an environment can carry; calling one that is not a
/// function dispatches to its `call` field.
#inline
fn bind_name(env : Env, name : String, value : Value) -> Env {
  env.bind(name, value)
}

///|
/// Look `name` up in the shared builtin table, remembering the last name and
/// answer. The table never changes, and a loop that calls one builtin again and
/// again resolves the same name every step, so the cache turns the repeated
/// tree walk into one string comparison. A miss is remembered too: a dot on a
/// literal naming no builtin asks the same question every step.
fn Interpreter::initial_lookup(self : Interpreter, name : String) -> Value? {
  if self.initial_cache_name is Some(cached) && cached == name {
    return self.initial_cache_value
  }
  let value = self.initial.get(name)
  self.initial_cache_name = Some(name)
  self.initial_cache_value = value
  value
}

///|
/// Look up a normal name in the frame's own names, its subject scope overlay,
/// or the shared builtin table. Every frame logically captures every name, so
/// a name that none of them holds reads as `nil`.
#inline
fn lookup_name(interp : Interpreter, env : Env, name : String) -> Value {
  if env.lookup(name) is Some(value) {
    value
  } else if interp.initial_lookup(name) is Some(value) {
    value
  } else {
    Value::nil()
  }
}

///|
/// Read a normal name from the frame. A raw function read as a value becomes a
/// callable value: the current subject's payload with the frame's snapshot plus
/// `&call = function`.
#inline
fn value_of(interp : Interpreter, env : Env, name : String) -> Value {
  let value = lookup_name(interp, env, name)
  if value.is_function() {
    env.subject.with_call(env.snapshot(), value)
  } else {
    value
  }
}

///|
/// Read an ambient name (`^$x` / `^&f`); an absent name reads as `nil`.
#inline
fn ambient_value_of(env : Env, name : String) -> Value {
  env.lookup_ambient(name).unwrap_or(Value::nil())
}

///|
/// The tree-walking core. `env` is the current immutable environment: binding
/// constructs return an extended copy for their body instead of mutating it.
/// Every call spelling is already `CCall` here, so this match has one call case
/// and the trampoline in `apply` has one shape to carry. Let/sequence chains
/// recurse through the direct self-tail arms below, which MoonBit's
/// self-tail-recursion optimization keeps at constant host stack.
fn eval_core(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  interp.tick(node.pos)
  match node.core {
    CLet(name, value_node, body) => {
      let next_env = if name is Some(name) {
        let value = eval_operand(interp, env, value_node)
        bind_name(env, name, value)
      } else {
        match value_node.core {
          CCall(name, arguments) => {
            let result = eval_call(interp, env, name, arguments, value_node.pos)
            if result is None {
              ignore(apply(interp))
            }
          }
          _ => ignore(eval_operand(interp, env, value_node))
        }
        env
      }
      eval_core(interp, next_env, body)
    }
    CPrepare(inputs, body) => {
      let slots : Array[Value] = Array(capacity=inputs.length())
      let prepared_env = env.with_prepare(slots)
      for node in inputs {
        slots.push(eval_core(interp, prepared_env, node))
      }
      eval_core(interp, prepared_env, body)
    }
    CNilLit => Value::nil()
    CBoolLit(value) => Value::boolean(value)
    CNumberLit(value) | CStringLit(value) => value
    CModulePath(path) => interp.load_module(path, node.pos)
    CInterpolated(pieces) => {
      let builder = StringBuilder()
      for piece in pieces {
        match piece {
          CText(text) => builder.write_string(text)
          CHole(hole) => {
            let value = eval_core(interp, env, hole)
            interp.write_text(env, value, builder, hole.pos)
          }
        }
      }
      Value::string(builder.to_string())
    }
    CVarRef(name) => value_of(interp, env, name)
    CSelfRef => env.subject_value()
    CPrepared(index) => prepared_value(interp, env, index)
    CEnvValue => {
      interp.captured_env = Some(env)
      env.subject_value()
    }
    CVectorLit(items) => {
      let values : Array[Value] = Array(capacity=items.length())
      for item in items {
        match item {
          CVectorValue(node) => values.push(eval_core(interp, env, node))
          CVectorSpread(node) => {
            let spread = eval_core(interp, env, node)
            match spread.payload {
              PVector(VectorValue(elements)) =>
                values.push_iter(elements.iter())
              PNil => ()
              _ =>
                raise eval_error(
                  node.pos,
                  "`..` expects a vector or nil, got \{spread.type_name()}",
                )
            }
          }
        }
      }
      Value::vector(@vector.from_array(values))
    }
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
    CFnLit(params, body) => Value::function(Plain(params, body))
    CAmbientRef(name) => ambient_value_of(env, name)
    CCall(name, argument_nodes) =>
      if eval_call(interp, env, name, argument_nodes, node.pos) is Some(value) {
        value
      } else {
        apply(interp)
      }
    CAmbientCall(name, argument_nodes) => {
      eval_ambient_call(interp, env, name, argument_nodes, node.pos)
      apply(interp)
    }
    CWith(receiver_node, value_nodes, body) =>
      eval_with(interp, env, receiver_node, value_nodes, body)
    CIf(condition, then_node, else_node) =>
      if eval_condition(interp, env, condition) {
        eval_core(interp, env, then_node)
      } else {
        eval_core(interp, env, else_node)
      }
    CUcs(ucs) =>
      match eval_ucs(interp, env, ucs, false) {
        UcsDone(value) => value
        UcsDeferred => abort("a non-tail conditional deferred a call")
        UcsMiss => Value::nil()
      }
    CUnary(Neg, operand) => {
      let value = eval_operand(interp, env, operand)
      match value.payload {
        PNumber(number) => Value::number(-number)
        _ => {
          guard eval_env_hook(
              interp,
              env,
              "&neg",
              value,
              empty_arguments,
              node.pos,
            )
            is Some(result) else {
            raise eval_error(
              node.pos,
              "`-` expects a number or a `&neg` hook, got \{value.type_name()}",
            )
          }
          result
        }
      }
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
/// Evaluate one operand of an expression. Literals, names, `self`, prepared
/// slots, ambient reads, binary operators and dot forms are answered here;
/// anything else goes back through `eval_core`.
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
    CNilLit => Value::nil()
    CBoolLit(value) => Value::boolean(value)
    CNumberLit(value) | CStringLit(value) => value
    CModulePath(path) => interp.load_module(path, node.pos)
    CVarRef(name) => value_of(interp, env, name)
    CSelfRef => env.subject_value()
    CPrepared(index) => prepared_value(interp, env, index)
    CAmbientRef(name) => ambient_value_of(env, name)
    CBin(op, left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      let right = eval_operand(interp, env, right_node)
      eval_binary(interp, env, op, left, right, node.pos)
    }
    CWith(receiver_node, value_nodes, body) =>
      eval_with(interp, env, receiver_node, value_nodes, body)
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
  let count = argument_nodes.length()
  let mut names : ArgumentNames? = None
  let values : Array[Value] = if count == 0 {
    empty_arguments
  } else if count == 1 && argument_nodes[0].name is None {
    [eval_operand(interp, env, argument_nodes[0].value)]
  } else if count == 2 &&
    argument_nodes[0].name is None &&
    argument_nodes[1].name is None {
    let first = eval_operand(interp, env, argument_nodes[0].value)
    let second = eval_operand(interp, env, argument_nodes[1].value)
    [first, second]
  } else {
    let values : Array[Value] = Array(capacity=count)
    // One pass over the arguments: whether one of them is named is answered
    // while the values are collected, so an ordinary call reads them once.
    let mut any_named = false
    for argument in argument_nodes {
      if argument.name is Some(_) {
        any_named = true
      }
      values.push(eval_operand(interp, env, argument.value))
    }
    if any_named {
      names = Some(argument_nodes.map(argument => argument.name))
    }
    values
  }
  let record = interp.call
  record.names = names
  record.arguments = values
  record.inline_count = -1
}

///|
/// The display name of a call for a trace: Frost's leading `&` sigil is not
/// part of the name a reader writes in a diagnostic.
fn display_call_name(name : String) -> String {
  if name.length() > 0 && name[0] == '&' {
    name[1:].to_owned()
  } else {
    name
  }
}

///|
/// Find a call's callee and evaluate its arguments, left to right, leaving the
/// call in the record for the trampoline.
///
/// A name is read at the call site before its arguments, so `f(g())` reports a
/// missing `f` without running `g`. A pure builtin with no named arguments runs
/// directly and answers `Some(value)`; every other call puts the callee and
/// receiver in the record and answers `None` for the trampoline.
///
/// A call that a dot wrote runs in the frame the dot opened, so its callee is read
/// there and its receiver is not a field of the node at all: the frame's subject
/// is the receiver, and a builtin that reads it falls back to `subject_value`.
#inline
fn eval_call(
  interp : Interpreter,
  env : Env,
  name : String,
  argument_nodes : CoreArguments,
  position : Position,
) -> Value? raise FrostError {
  let value = lookup_name(interp, env, name)
  let count = argument_nodes.length()
  let small = (count == 1 && argument_nodes[0].name is None) ||
    (
      count == 2 &&
      argument_nodes[0].name is None &&
      argument_nodes[1].name is None
    )
  if small && value.payload is PFunction(_) {
    let arg0 = eval_operand(interp, env, argument_nodes[0].value)
    let arg1 = if count == 2 {
      eval_operand(interp, env, argument_nodes[1].value)
    } else {
      Value::nil()
    }
    match value.payload {
      PFunction(Builtin(_, Pure, builtin)) =>
        Some(
          call_builtin(
            builtin,
            interp,
            env,
            None,
            BuiltinArguments::small(count, arg0, arg1),
            position,
          ),
        )
      _ => {
        let record = interp.call
        record.name = display_call_name(name)
        record.env = env
        record.receiver = None
        record.callee = value
        record.arguments = empty_arguments
        record.names = None
        record.position = position
        record.inline_count = count
        record.arg0 = arg0
        record.arg1 = arg1
        None
      }
    }
  } else {
    eval_arguments(interp, env, argument_nodes)
    // A protocol hook slot that holds a non-callable value reports the hook,
    // not just the value's type. Other names keep the ordinary call error.
    if !is_callable(value) && hook_slot_name(name) {
      raise hook_callable_error(name, value, position)
    }
    let record = interp.call
    match value.payload {
      PFunction(Builtin(_, Pure, builtin)) if record.names is None =>
        Some(
          call_builtin(
            builtin,
            interp,
            env,
            None,
            BuiltinArguments::from_array(record.arguments),
            position,
          ),
        )
      _ => {
        record.name = display_call_name(name)
        record.env = env
        record.receiver = None
        record.callee = value
        record.position = position
        None
      }
    }
  }
}

///|
/// Find an ambient call's callee (`^f(...)`) in the ambient table and evaluate its
/// arguments left to right, leaving the call in the record.
#inline
fn eval_ambient_call(
  interp : Interpreter,
  env : Env,
  name : String,
  argument_nodes : CoreArguments,
  position : Position,
) -> Unit raise FrostError {
  let value = env.lookup_ambient(name).unwrap_or(Value::nil())
  eval_arguments(interp, env, argument_nodes)
  let record = interp.call
  record.name = display_call_name(name)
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
/// A let/sequence chain recurses through the direct self-tail arms below, which
/// MoonBit's self-tail-recursion optimization keeps at constant host stack.
/// Because lowering merged every spelling of a call into `CCall`, this is the
/// only place that fills the record for a tail call.
fn eval_core_tail(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value? raise FrostError {
  interp.tick(node.pos)
  match node.core {
    CLet(name, value_node, body) => {
      let next_env = if name is Some(name) {
        let value = eval_operand(interp, env, value_node)
        bind_name(env, name, value)
      } else {
        match value_node.core {
          CCall(name, arguments) => {
            let result = eval_call(interp, env, name, arguments, value_node.pos)
            if result is None {
              ignore(apply(interp))
            }
          }
          _ => ignore(eval_operand(interp, env, value_node))
        }
        env
      }
      eval_core_tail(interp, next_env, body)
    }
    CPrepare(inputs, body) => {
      let slots : Array[Value] = Array(capacity=inputs.length())
      let prepared_env = env.with_prepare(slots)
      for node in inputs {
        slots.push(eval_core(interp, prepared_env, node))
      }
      eval_core_tail(interp, prepared_env, body)
    }
    CBin(op, left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      let right = eval_operand(interp, env, right_node)
      Some(eval_binary(interp, env, op, left, right, node.pos))
    }
    CCall(name, argument_nodes) =>
      eval_call(interp, env, name, argument_nodes, node.pos)
    CAmbientCall(name, argument_nodes) => {
      eval_ambient_call(interp, env, name, argument_nodes, node.pos)
      None
    }
    CUcs(ucs) =>
      match eval_ucs(interp, env, ucs, true) {
        UcsDone(value) => Some(value)
        UcsDeferred => None
        UcsMiss => Some(Value::nil())
      }
    CIf(condition, then_node, else_node) =>
      if eval_condition(interp, env, condition) {
        eval_core_tail(interp, env, then_node)
      } else {
        eval_core_tail(interp, env, else_node)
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
    CModulePath(path) => Some(interp.load_module(path, node.pos))
    CVarRef(name) => Some(value_of(interp, env, name))
    CSelfRef => Some(env.subject_value())
    CEnvValue => {
      interp.captured_env = Some(env)
      Some(env.subject_value())
    }
    _ => Some(eval_core(interp, env, node))
  }
}

///|
/// The diagnostic for a call whose callee is neither a function nor a callable
/// env.
fn cannot_call_error(value : Value, pos : Position) -> FrostError {
  eval_error(pos, "cannot call a value of type \{value.type_name()}")
}

///|
/// The diagnostic for a protocol hook slot that does not hold a callable value.
/// `hook` is the stored name, such as `&add`.
fn hook_callable_error(
  hook : String,
  value : Value,
  pos : Position,
) -> FrostError {
  eval_error(pos, "`\{hook}` must be callable, got \{value.type_name()}")
}

///|
/// Whether `name` is one of the protocol hook names. A call that resolves one
/// of them to a non-callable value reports the hook instead of the value.
fn hook_slot_name(name : String) -> Bool {
  match name {
    "&str"
    | "&key"
    | "&add"
    | "&sub"
    | "&mul"
    | "&div"
    | "&mod"
    | "&neg"
    | "&call"
    | "&get"
    | "&set" => true
    _ => false
  }
}

///|
/// Apply the call the record holds, and every call that follows it in tail
/// position.
///
/// For a plain function the call extends the caller's frame with the parameters
/// in its `own` table: no definition environment is stored, so free names are
/// resolved where the function is called (dynamic scope). Reading a plain
/// function as a value wraps it into a callable value over the current payload
/// and scope; calling a callable value opens its scope as a frame and runs its
/// `&call` field there, with the value's payload as `self`.
///
/// A call whose callee is a callable value opens the scope it carries and
/// continues with its `&call` field. A lambda literal is such a value:
/// `{ params -> body }` is sugar for `{ call(params) = body }`, so a callback
/// passed to a dot call closes over the value it was written on rather than
/// inheriting the dot receiver.
///
/// A call in tail position does not recurse: `eval_core_tail` fills the record
/// and answers `None`, and this loop performs that call, so tail recursion runs
/// in constant stack space whatever spelling the call had.
fn apply(interp : Interpreter) -> Value raise FrostError {
  let record = interp.call
  let frames = interp.current_frame_stack()
  frames.push({ name: record.name, position: record.position, })
  errdefer frames.pop()
  let value = apply_loop(interp) catch {
    error => raise_with_trace(interp, error)
  }
  frames.pop()
  value
}

///|
/// Record `error`'s trace while its call frame is still active, then re-raise.
fn raise_with_trace(
  interp : Interpreter,
  error : FrostError,
) -> Value raise FrostError {
  interp.capture_error_trace(error)
  raise error
}

///|
/// The loop `apply` wraps with the call frame the trace needs. A tail call
/// replaces the frame in place, matching the constant host stack the
/// trampoline keeps.
fn apply_loop(interp : Interpreter) -> Value raise FrostError {
  let record = interp.call
  let frames = interp.current_frame_stack()
  let mut current_caller = record.env
  let mut current_self = record.receiver
  let mut current_callee = record.callee
  let mut current_arguments = record.arguments
  let mut current_names = record.names
  let mut current_position = record.position
  let mut current_inline = record.inline_count
  let mut current_arg0 = record.arg0
  let mut current_arg1 = record.arg1
  for ;; {
    match current_callee.payload {
      PFunction(Plain(params, body)) => {
        // Dynamic scope: a plain function call extends the caller's frame
        // with the parameters in its own table; a receiver a dot supplied
        // becomes the frame's subject. The named path keeps named arguments
        // under their own names.
        let call_env = if current_inline >= 0 {
          bind_small_arguments(
            interp, current_caller, current_self, params, current_arg0, current_arg1,
            current_inline,
          )
        } else if current_names is Some(names) {
          bind_named_arguments(
            interp, current_caller, current_self, params, current_arguments, names,
            current_position,
          )
        } else {
          bind_positional_arguments(
            interp, current_caller, current_self, params, current_arguments,
          )
        }
        if eval_core_tail(interp, call_env, body) is Some(value) {
          return value
        } else {
          frames.replace_top({ name: record.name, position: record.position, })
          current_caller = record.env
          current_self = record.receiver
          current_callee = record.callee
          current_arguments = record.arguments
          current_names = record.names
          current_position = record.position
          current_inline = record.inline_count
          current_arg0 = record.arg0
          current_arg1 = record.arg1
        }
      }
      PFunction(Builtin(builtin_name, _, builtin)) => {
        // A builtin reads positional arguments only, so a call that named one is
        // rejected before it runs; the values a call evaluated are already in
        // the shape a builtin takes, so nothing is copied.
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
        let arguments = if current_inline >= 0 {
          BuiltinArguments::small(current_inline, current_arg0, current_arg1)
        } else {
          BuiltinArguments::from_array(current_arguments)
        }
        return call_builtin(
          builtin, interp, current_caller, current_self, arguments, current_position,
        )
      }
      _ => {
        let table = subject_environment(current_callee)
        guard table.get("&call") is Some(call_value) else {
          raise cannot_call_error(current_callee, current_position)
        }
        guard is_callable(call_value) else {
          raise hook_callable_error("&call", call_value, current_position)
        }
        // A callable value whose `call` is a plain function with positional
        // parameters opens its frame and binds the parameters in one step,
        // instead of opening an empty frame and then replacing it.
        match call_value.payload {
          PFunction(Plain(params, body)) if current_names is None => {
            let call_env = bind_positional_in_frame(
              interp,
              current_caller,
              empty_env_table,
              table,
              current_caller.bound_table(),
              current_callee,
              params,
              current_arguments,
            )
            if eval_core_tail(interp, call_env, body) is Some(value) {
              return value
            }
            frames.replace_top({ name: record.name, position: record.position, })
            current_caller = record.env
            current_self = record.receiver
            current_callee = record.callee
            current_arguments = record.arguments
            current_names = record.names
            current_position = record.position
            current_inline = record.inline_count
            current_arg0 = record.arg0
            current_arg1 = record.arg1
            continue
          }
          _ => ()
        }
        let callable = current_callee
        current_caller = with_env(current_caller, callable)
        current_self = None
        current_callee = call_value
        continue
      }
    }
  }
}

///|
/// Call a Frost function from inside a builtin — the callback `map`, `filter`,
/// `fold` and `makei` run — which has no receiver. It fills the record and runs
/// `apply`, so a callback costs what a call the program wrote costs.
#inline
fn call_function(
  interp : Interpreter,
  caller : Env,
  function : Value,
  arguments : Array[Value],
  pos : Position,
  name~ : String,
) -> Value raise FrostError {
  let record = interp.call
  let count = arguments.length()
  record.name = name
  record.env = caller
  record.receiver = None
  record.callee = function
  record.arguments = arguments
  record.names = None
  if count == 1 || count == 2 {
    record.inline_count = count
    record.arg0 = arguments[0]
    if count == 2 {
      record.arg1 = arguments[1]
    }
  } else {
    record.inline_count = -1
  }
  record.position = pos
  apply(interp)
}

///|
/// Bind positional arguments into a frame over the given tables. `own_start` is
/// the own table the frame already carries, and a default runs in the frame built
/// so far, subject included.
#inline
fn bind_positional_in_frame(
  interp : Interpreter,
  caller : Env,
  own_start : EnvTable,
  bindings : EnvTable,
  ambient : AmbientTable,
  subject : Value,
  params : Array[CoreParam],
  values : Array[Value],
) -> Env raise FrostError {
  let count = values.length()
  if params.length() == count {
    if count == 1 && params[0].name != wildcard_param {
      let own = own_start.insert(params[0].name, values[0])
      return { own, bindings, ambient, subject, prepare: caller.prepare, }
    }
    if count == 2 &&
      params[0].name != wildcard_param &&
      params[1].name != wildcard_param {
      let own = own_start
        .insert(params[0].name, values[0])
        .insert(params[1].name, values[1])
      return { own, bindings, ambient, subject, prepare: caller.prepare, }
    }
  }
  let mut own = own_start
  for index, param in params {
    if param.name == wildcard_param {
      continue
    }
    if index < count {
      own = own.insert(param.name, values[index])
    } else if param.default is Some(default_node) {
      let frame = { own, bindings, ambient, subject, prepare: caller.prepare, }
      let value = eval_core(interp, frame, default_node)
      own = own.insert(param.name, value)
    } else {
      own = own.insert(param.name, Value::nil())
    }
  }
  { own, bindings, ambient, subject, prepare: caller.prepare, }
}

///|
/// Bind one or two positional arguments kept inline in the call record. This is
/// the same frame-binding rule as `bind_positional_arguments`, without building
/// an argument array for the common small call.
#inline
fn bind_small_arguments(
  interp : Interpreter,
  caller : Env,
  subject : Value?,
  params : Array[CoreParam],
  arg0 : Value,
  arg1 : Value,
  count : Int32,
) -> Env raise FrostError {
  if params.is_empty() {
    return caller.with_optional_subject(subject)
  }
  let target_subject = subject.unwrap_or(caller.subject)
  if params.length() == count {
    if count == 1 && params[0].name != wildcard_param {
      let own = caller.own.insert(params[0].name, arg0)
      return {
        own,
        bindings: caller.bindings,
        ambient: caller.ambient,
        subject: target_subject,
        prepare: caller.prepare,
      }
    }
    if count == 2 &&
      params[0].name != wildcard_param &&
      params[1].name != wildcard_param {
      let own = caller.own
        .insert(params[0].name, arg0)
        .insert(params[1].name, arg1)
      return {
        own,
        bindings: caller.bindings,
        ambient: caller.ambient,
        subject: target_subject,
        prepare: caller.prepare,
      }
    }
  }
  let mut own = caller.own
  for index, param in params {
    if param.name == wildcard_param {
      continue
    }
    if index < count {
      own = own.insert(param.name, if index == 0 { arg0 } else { arg1 })
    } else if param.default is Some(default_node) {
      let frame = {
        own,
        bindings: caller.bindings,
        ambient: caller.ambient,
        subject: target_subject,
        prepare: caller.prepare,
      }
      let value = eval_core(interp, frame, default_node)
      own = own.insert(param.name, value)
    } else {
      own = own.insert(param.name, Value::nil())
    }
  }
  {
    own,
    bindings: caller.bindings,
    ambient: caller.ambient,
    subject: target_subject,
    prepare: caller.prepare,
  }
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
#inline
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
    return caller.with_optional_subject(subject)
  }
  let target_subject = subject.unwrap_or(caller.subject)
  bind_positional_in_frame(
    interp,
    caller,
    caller.own,
    caller.bindings,
    caller.ambient,
    target_subject,
    params,
    values,
  )
}

///|
/// Bind a call that named at least one argument. Each named argument extends
/// the call frame's own names under its own name, whether or not a parameter
/// has that name (the body can still read it). The remaining parameters then
/// take the positional arguments in order, fall back to their default, or become
/// `nil`.
fn bind_named_arguments(
  interp : Interpreter,
  caller : Env,
  subject : Value?,
  params : Array[CoreParam],
  values : Array[Value],
  names : ArgumentNames,
  position : Position,
) -> Env raise FrostError {
  let mut call_env = caller.with_optional_subject(subject)
  let bound : Array[Bool] = Array::make(params.length(), false)
  let positionals : Array[Value] = []
  let named : Array[String] = []
  for (value, name) in values.iter().zip(names.iter()) {
    if name is Some(parameter) {
      if named.contains(parameter) {
        raise eval_error(position, "argument `\{parameter}` is given twice")
      }
      named.push(parameter)
      call_env = call_env.bind(parameter, value)
      if params.search_by(param => {
          param.name != wildcard_param && param.name == parameter
        })
        is Some(at) {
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
    let supplied = pending.next()
    if param.name == wildcard_param {
      continue
    }
    if supplied is Some(value) {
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
/// `*`, `/` and `%` fall back to the left value's scope hooks `add`, `sub`, `mul`,
/// `div` or `mod` when the payload cannot perform the operation.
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
      match (left.payload, right.payload) {
        (PNumber(a), PNumber(b)) => Value::number(a + b)
        (PString(a), PString(b)) => Value::string(a + b)
        (PVector(VectorValue(a)), PVector(VectorValue(b))) =>
          Value::vector(a.concat(b))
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
      match (left.payload, right.payload) {
        (PNumber(a), PNumber(b)) => Value::number(a - b)
        _ => number_fallback(interp, caller, "&sub", "-", left, right, position)
      }
    Mul =>
      match (left.payload, right.payload) {
        (PNumber(a), PNumber(b)) => Value::number(a * b)
        _ => number_fallback(interp, caller, "&mul", "*", left, right, position)
      }
    Div =>
      match (left.payload, right.payload) {
        (PNumber(a), PNumber(b)) =>
          if b == 0.0 {
            raise eval_error(position, "division by zero")
          } else {
            Value::number(a / b)
          }
        _ => number_fallback(interp, caller, "&div", "/", left, right, position)
      }
    Mod =>
      match (left.payload, right.payload) {
        (PNumber(a), PNumber(b)) =>
          if b == 0.0 {
            raise eval_error(position, "division by zero in `%`")
          } else {
            Value::number(a % b)
          }
        _ => number_fallback(interp, caller, "&mod", "%", left, right, position)
      }
    Eq | Ne => {
      let same = eval_equality(interp, caller, left, right, position)
      Value::boolean(if op is Eq { same } else { !same })
    }
    Lt | Le | Gt | Ge => {
      let label = op.symbol()
      let order = eval_order(interp, caller, left, right, label, position)
      let result = match op {
        Lt => order < 0
        Le => order <= 0
        Gt => order > 0
        Ge => order >= 0
        // The arm above chose a comparison, so nothing else arrives here; a
        // silent `false` would hide the mistake instead of reporting it.
        _ => abort("`\{label}` is not a comparison")
      }
      Value::boolean(result)
    }
  }
}

///|
/// Equality asks an env's `key` first, so the order a type defines and the
/// equality it has cannot disagree; everything else is structural, and an env
/// with no key is never equal to anything.
#inline
fn eval_equality(
  interp : Interpreter,
  caller : Env,
  left : Value,
  right : Value,
  position : Position,
) -> Bool raise FrostError {
  match (left.payload, right.payload) {
    (PNil, PNil) => true
    (PBool(a), PBool(b)) => a == b
    (PNumber(a), PNumber(b)) => a == b
    (PString(a), PString(b)) => a == b
    _ => values_equal(interp, caller, left, right, position)
  }
}

///|
/// An ordering puts every data value in one total order; an env takes part
/// through the `key` it answers, and both sides are read that way.
#inline
fn eval_order(
  interp : Interpreter,
  caller : Env,
  left : Value,
  right : Value,
  label : StringView,
  position : Position,
) -> Int32 raise FrostError {
  match (left.payload, right.payload) {
    (PNil, PNil) => 0
    (PBool(a), PBool(b)) => if a == b { 0 } else if a { 1 } else { -1 }
    (PNumber(a), PNumber(b)) => compare_numbers(label, a, b, position)
    (PString(a), PString(b)) => a.compare(b)
    _ => compare_values(interp, caller, left, right, label, position, 0)
  }
}

///|
/// Evaluate a condition for its truth value. Comparisons answer directly rather
/// than building a boolean value only for the caller to unwrap it again.
#inline
fn eval_condition(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Bool raise FrostError {
  match node.core {
    CBoolLit(value) => value
    CBin(op, left_node, right_node) => {
      let left = eval_operand(interp, env, left_node)
      let right = eval_operand(interp, env, right_node)
      match op {
        Eq => eval_equality(interp, env, left, right, node.pos)
        Ne => !eval_equality(interp, env, left, right, node.pos)
        Lt => eval_order(interp, env, left, right, "<", node.pos) < 0
        Le => eval_order(interp, env, left, right, "<=", node.pos) <= 0
        Gt => eval_order(interp, env, left, right, ">", node.pos) > 0
        Ge => eval_order(interp, env, left, right, ">=", node.pos) >= 0
        _ => eval_binary(interp, env, op, left, right, node.pos).is_truthy()
      }
    }
    _ => eval_operand(interp, env, node).is_truthy()
  }
}

///|
/// The error `+` reports for a pair it cannot add, after the `add` hook the
/// left value's scope brings had its chance.
fn add_error(left : Value, right : Value, position : Position) -> FrostError {
  eval_error(
    position,
    "`+` expects two numbers, two strings, or two vectors, got \{left.type_name()} and \{right.type_name()}",
  )
}

///|
/// Call the hook `name` a value brings in its scope, if any, with the value as
/// receiver and `arguments` in a frame on it. `None` means the value has no
/// such hook.
fn eval_env_hook(
  interp : Interpreter,
  caller : Env,
  name : String,
  value : Value,
  arguments : Array[Value],
  position : Position,
) -> Value? raise FrostError {
  guard value.hook(name) is Some(function) else { return None }
  guard is_callable(function) else {
    raise hook_callable_error(name, function, position)
  }
  Some(
    interp.call_env_function(
      caller,
      value,
      function,
      arguments,
      position,
      name~,
    ),
  )
}

///|
/// An arithmetic operator's fallback: the hook the value on the left brings under
/// `name` — its scope's `add`, `sub`, `mul`, `div` or `mod` — called with the
/// right operand, in a frame on that value. `None` when the left side brings no
/// such hook, which leaves the operator to report the pair it cannot use.
fn eval_env_operator(
  interp : Interpreter,
  caller : Env,
  name : String,
  left : Value,
  right : Value,
  position : Position,
) -> Value? raise FrostError {
  eval_env_hook(interp, caller, name, left, [right], position)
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
/// A numeric operator's fallback on the left value's hook, or the error for a
/// pair that is not numeric.
fn number_fallback(
  interp : Interpreter,
  caller : Env,
  hook : String,
  op : String,
  left : Value,
  right : Value,
  position : Position,
) -> Value raise FrostError {
  guard eval_env_operator(interp, caller, hook, left, right, position)
    is Some(value) else {
    raise number_operand_error(op, left, right, position)
  }
  value
}

///|
/// The value a comparison reads. Only a pure scope payload (`PScope`) uses its
/// `&key` hook: a data payload keeps its intrinsic equality and ordering even
/// when its scope carries a `key` field. A `PScope` without a `key` answers
/// `None` — such an env has no order and is never equal to anything. A chain
/// deeper than `MAX_COMPARE_DEPTH` is reported rather than followed, so a `key`
/// that returns itself ends in an error.
fn comparison_key(
  interp : Interpreter,
  caller : Env,
  value : Value,
  position : Position,
) -> Value? raise FrostError {
  let mut current = value
  let mut depth = 0
  while current.payload is PScope {
    guard current.hook("&key") is Some(function) else { return None }
    guard is_callable(function) else {
      raise hook_callable_error("&key", function, position)
    }
    depth += 1
    if depth > MAX_COMPARE_DEPTH {
      raise eval_error(
        position, "`&key` is nested too deeply; does it return itself?",
      )
    }
    current = interp.call_env_function(
      caller,
      current,
      function,
      empty_arguments,
      position,
      name="&key",
    )
  }
  Some(current)
}

///|
/// Whether two values are the same: what `==` answers, and what `contains` and a
/// collection's own equality ask. A pure scope value that answers `key` is
/// compared through it, the way an ordering compares it; a key that is an env is
/// read through its own `key`, and a chain that reaches no key is never equal.
/// Data payloads are structural — numbers and strings by value, vectors and maps
/// by contents — even when their scope carries a `key` field, and a function is
/// never equal to anything. A cyclic key is reported rather than followed.
#inline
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
/// The diagnostic for a comparison that recurses past `MAX_COMPARE_DEPTH`,
/// which a cyclic `key` or collection would otherwise make endless.
fn comparison_depth_error(pos : Position) -> FrostError {
  eval_error(pos, "comparison is nested too deeply; a `&key` may return itself")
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
    raise comparison_depth_error(position)
  }
  match (left.payload, right.payload) {
    (PNil, PNil) => return true
    (PBool(a), PBool(b)) => return a == b
    (PNumber(a), PNumber(b)) => return a == b
    (PString(a), PString(b)) => return a == b
    _ => ()
  }
  guard comparison_key(interp, caller, left, position) is Some(left_key) else {
    return false
  }
  guard comparison_key(interp, caller, right, position) is Some(right_key) else {
    return false
  }
  match (left_key.payload, right_key.payload) {
    (PNil, PNil) => true
    (PBool(a), PBool(b)) => a == b
    (PNumber(a), PNumber(b)) => a == b
    (PString(a), PString(b)) => a == b
    (PVector(VectorValue(a)), PVector(VectorValue(b))) => {
      if a.length() != b.length() {
        return false
      }
      for (left_item, right_item) in a.iter().zip(b.iter()) {
        guard values_equal_at(
          interp,
          caller,
          left_item,
          right_item,
          position,
          depth + 1,
        ) else {
          return false
        }
      }
      true
    }
    (PMap(MapValue(a)), PMap(MapValue(b))) => {
      if a.length() != b.length() {
        return false
      }
      let pairs = a.iter().zip(b.iter())
      for ((left_key, left_value), (right_key, right_value)) in pairs {
        if left_key != right_key ||
          !values_equal_at(
            interp,
            caller,
            left_value,
            right_value,
            position,
            depth + 1,
          ) {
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
  match value.payload {
    PNil => 0
    PBool(_) => 1
    PNumber(_) => 2
    PString(_) => 3
    PVector(_) => 4
    PMap(_) => 5
    PScope | PTask(_) | PFunction(_) => abort("only a data value has a rank")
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
      "`\{label}` needs an env with a `&key` hook to compare by, and this env has none",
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
/// container does. A pure env is read through its `key` chain first, so a key may
/// be any data value; data payloads keep their payload order even with a scope
/// `key` field. A function, an env whose chain reaches no key, and NaN have no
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
    raise comparison_depth_error(position)
  }
  match (left.payload, right.payload) {
    (PNil, PNil) => return 0
    (PBool(a), PBool(b)) => return if a == b { 0 } else if a { 1 } else { -1 }
    (PNumber(a), PNumber(b)) => return compare_numbers(label, a, b, position)
    (PString(a), PString(b)) => return a.compare(b)
    _ => ()
  }
  let left_key = ordered_key(interp, caller, left, label, position)
  let right_key = ordered_key(interp, caller, right, label, position)
  if left_key.payload is PFunction(_) || right_key.payload is PFunction(_) {
    raise eval_error(
      position,
      "`\{label}` cannot compare a function; a function is not data",
    )
  }
  if left_key.payload is PTask(_) || right_key.payload is PTask(_) {
    raise eval_error(
      position,
      "`\{label}` cannot compare a task; a task is not data",
    )
  }
  let left_rank = order_rank(left_key)
  let right_rank = order_rank(right_key)
  if left_rank != right_rank {
    return if left_rank < right_rank { -1 } else { 1 }
  }
  match (left_key.payload, right_key.payload) {
    (PNil, _) => 0
    (PBool(a), PBool(b)) => if a == b { 0 } else if a { 1 } else { -1 }
    (PNumber(a), PNumber(b)) => compare_numbers(label, a, b, position)
    (PString(a), PString(b)) => a.compare(b)
    (PVector(VectorValue(a)), PVector(VectorValue(b))) => {
      // Shortlex, the way `Vector::compare` reads it: the shorter vector is
      // first whatever its elements are, and only equal lengths compare their
      // elements.
      let count = a.length()
      if count != b.length() {
        return if count < b.length() { -1 } else { 1 }
      }
      for (left_item, right_item) in a.iter().zip(b.iter()) {
        let order = compare_values(
          interp,
          caller,
          left_item,
          right_item,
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
    (PMap(MapValue(a)), PMap(MapValue(b))) => {
      // Shortlex, the way `SortedMap::compare` reads it: fewer entries first,
      // then entry by entry in key order, comparing the key and then the value.
      let count = a.length()
      if count != b.length() {
        return if count < b.length() { -1 } else { 1 }
      }
      let pairs = a.iter().zip(b.iter())
      for ((left_key, left_value), (right_key, right_value)) in pairs {
        let key_order = left_key.compare(right_key)
        if key_order != 0 {
          return key_order
        }
        let value_order = compare_values(
          interp,
          caller,
          left_value,
          right_value,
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
#inline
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
/// The frame a dot form or `self = value` runs in. A dot switches the subject:
/// the frame's `bindings` become the receiver's scope overlay (empty for a
/// literal) and its `subject` is the receiver value; the shared initial builtin
/// table remains the final lookup fallback. `self = value` builds the same frame
/// over the frame it is written in, which is what makes
/// `{ ...; self = $e; ... }` and `$e.{ ... }` one form.
///
/// Every switch rebuilds the frame around the receiver's scope: `own` sinks into
/// the ambient and the previous subject's scope is forgotten, so earlier names
/// stay readable in the block but no longer shadow the receiver's scope or join
/// the value the block answers. A `nil` receiver resolves to the current `self`
/// (the subject with the frame's own names), so `nil.{ ... }` is `self.{ ... }`.
/// A dot whose body is one name read, or one call of a pure builtin, does not
/// build one at all; see `dot_name` and `dot_call`.
fn with_env(env : Env, receiver : Value) -> Env {
  let receiver = if receiver.payload is PNil {
    env.subject_value()
  } else {
    receiver
  }
  {
    own: empty_env_table,
    bindings: subject_environment(receiver),
    ambient: env.bound_table(),
    subject: receiver,
    prepare: env.prepare,
  }
}

///|
/// The value a dot body reads, resolved without opening the frame the dot would
/// build: the receiver's scope overlay first, then the shared initial builtin
/// table. Ambient names use the explicit `^` forms through the general path.
#inline
fn lookup_in_frame(
  interp : Interpreter,
  receiver : Value,
  name : String,
) -> Value? {
  if receiver.scope is Some(table) && table.get(name) is Some(value) {
    Some(value)
  } else {
    interp.initial_lookup(name)
  }
}

///|
/// The scope overlay a receiver brings to a dot form: its own scope table when
/// it has one, sharing the initial builtin table through fallback lookup.
#inline
fn subject_environment(receiver : Value) -> EnvTable {
  receiver.scope.unwrap_or(empty_env_table)
}

///|
/// One prepared value. Non-negative indexes read the enclosing dot form's slots;
/// negative indexes count from the end of the frame's `CPrepare` slots, which is
/// how a binding list body reads the values just prepared. A read outside either
/// range is a bug in the lowering.
fn prepared_value(interp : Interpreter, env : Env, index : Int32) -> Value {
  let values = if index < 0 { env.prepare } else { interp.prepared }
  let length = values.length()
  let at = if index < 0 { length + index } else { index }
  guard at >= 0 && at < length else {
    abort("a prepared value was read outside its form")
  }
  values[at]
}

///|
/// The reusable one-element buffer for an active single-value dot form, indexed
/// by nesting depth. The pool grows only when a form nests deeper than before.
#inline
fn single_buffer(interp : Interpreter, at : Int32) -> Array[Value] {
  while interp.single_buffers.length() <= at {
    interp.single_buffers.push([Value::nil()])
  }
  interp.single_buffers[at]
}

///|
/// The reusable two-element buffer for an active two-value dot form, indexed by
/// nesting depth.
#inline
fn pair_buffer(interp : Interpreter, at : Int32) -> Array[Value] {
  while interp.pair_buffers.length() <= at {
    interp.pair_buffers.push([Value::nil(), Value::nil()])
  }
  interp.pair_buffers[at]
}

///|
/// Acquire the reusable buffer for a one- or two-value dot form at the current
/// nesting depth.
#inline
fn acquire_dot_buffer(interp : Interpreter, count : Int32) -> Array[Value] {
  if count == 1 {
    let at = interp.single_depth
    interp.single_depth += 1
    single_buffer(interp, at)
  } else {
    let at = interp.pair_depth
    interp.pair_depth += 1
    pair_buffer(interp, at)
  }
}

///|
/// Release the depth taken by a one- or two-value dot form.
#inline
fn release_dot_buffer(interp : Interpreter, count : Int32) -> Unit {
  if count == 1 {
    interp.single_depth -= 1
  } else {
    interp.pair_depth -= 1
  }
}

///|
/// Evaluate one dot form: the receiver and the values written beside it, in the
/// frame the form is written in and in source order, then the block in the frame
/// the receiver opens. A `nil` receiver resolves to the current `self`.
fn eval_with(
  interp : Interpreter,
  env : Env,
  receiver_node : CoreNode,
  value_nodes : Array[CoreNode],
  body : CoreNode,
) -> Value raise FrostError {
  let receiver = eval_operand(interp, env, receiver_node)
  let receiver = if receiver.payload is PNil {
    env.subject_value()
  } else {
    receiver
  }
  if value_nodes.is_empty() {
    if body.core is CVarRef(name) {
      return dot_name(interp, receiver, name)
    }
    match dot_call(interp, env, receiver, empty_arguments, body) {
      DotDone => return interp.call.dot_result
      DotApply => return apply(interp)
      DotNotCall => ()
    }
    return eval_core(interp, with_env(env, receiver), body)
  }
  let count = value_nodes.length()
  let reusable = count <= 2
  defer (if reusable { release_dot_buffer(interp, count) })
  let values = if reusable {
    let slot = acquire_dot_buffer(interp, count)
    slot[0] = eval_operand(interp, env, value_nodes[0])
    if count == 2 {
      slot[1] = eval_operand(interp, env, value_nodes[1])
    }
    slot
  } else {
    value_nodes.map(node => eval_operand(interp, env, node))
  }
  match dot_call(interp, env, receiver, values, body) {
    DotDone => return interp.call.dot_result
    DotApply => return apply(interp)
    DotNotCall => ()
  }
  let frame = with_env(env, receiver)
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
  let receiver = eval_operand(interp, env, receiver_node)
  let receiver = if receiver.payload is PNil {
    env.subject_value()
  } else {
    receiver
  }
  if value_nodes.is_empty() {
    if body.core is CVarRef(name) {
      return Some(dot_name(interp, receiver, name))
    }
    match dot_call(interp, env, receiver, empty_arguments, body) {
      DotDone => return Some(interp.call.dot_result)
      DotApply => return None
      DotNotCall => ()
    }
    return eval_core_tail(interp, with_env(env, receiver), body)
  }
  let count = value_nodes.length()
  let reusable = count <= 2
  defer (if reusable { release_dot_buffer(interp, count) })
  let values = if reusable {
    let slot = acquire_dot_buffer(interp, count)
    slot[0] = eval_operand(interp, env, value_nodes[0])
    if count == 2 {
      slot[1] = eval_operand(interp, env, value_nodes[1])
    }
    slot
  } else {
    value_nodes.map(node => eval_operand(interp, env, node))
  }
  match dot_call(interp, env, receiver, values, body) {
    DotDone => return Some(interp.call.dot_result)
    DotApply => {
      // The call record may alias a reusable slot; detach it before the
      // deferred cleanup lets another form reuse the slot.
      if reusable {
        let record = interp.call
        record.arguments = record.arguments.copy()
      }
      return None
    }
    DotNotCall => ()
  }
  let frame = with_env(env, receiver)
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
/// that frame. A name the receiver does not bring reads as `nil`.
#inline
fn dot_name(interp : Interpreter, receiver : Value, name : String) -> Value {
  let value = lookup_in_frame(interp, receiver, name).unwrap_or(Value::nil())
  if value.is_function() {
    receiver.with_call(subject_environment(receiver), value)
  } else {
    value
  }
}

///|
/// Whether every argument is the form's value at its own position, in order: the
/// array the form evaluated already is the argument list, so nothing is copied.
#inline
fn prepared_in_order(arguments : CoreArguments, count : Int32) -> Bool {
  if count != arguments.length() {
    return false
  }
  if count == 1 {
    return arguments[0].value.core is CPrepared(0)
  }
  if count == 2 {
    return arguments[0].value.core is CPrepared(0) &&
      arguments[1].value.core is CPrepared(1)
  }
  for index, argument in arguments {
    guard argument.value.core is CPrepared(at) && at == index else {
      return false
    }
  }
  true
}

///|
/// How the dot-call fast path completed.
priv enum DotCallResult {
  /// The body is not a one-call dot form, so the general path handles it.
  DotNotCall
  /// A pure builtin ran directly and left its value in the call record.
  DotDone
  /// The call record is filled; the trampoline must perform the call.
  DotApply
}

///|
/// The fast path of a dot form: when its block is one call of a name the frame
/// resolves, the callee is already known, so the body is not evaluated again to
/// find it. A pure builtin (`Pure`) cannot observe the frame the dot would open,
/// so it runs directly in the caller's frame with the receiver the dot wrote;
/// anything else with no values of its own runs in the frame the dot would open.
/// A form that wrote values for a non-pure callee keeps the general path, which
/// installs them for `Prepared` reads. The values the form already evaluated are
/// the arguments.
#inline
fn dot_call(
  interp : Interpreter,
  env : Env,
  receiver : Value,
  values : Array[Value],
  body : CoreNode,
) -> DotCallResult raise FrostError {
  guard body.core is CCall(name, arguments) else { return DotNotCall }
  guard lookup_in_frame(interp, receiver, name) is Some(callee) else {
    return DotNotCall
  }
  let pure_builtin = match callee.payload {
    PFunction(Builtin(_, Pure, builtin)) => Some(builtin)
    _ => None
  }
  // A non-pure callee runs the body, which may install the form's values for a
  // `Prepared` read; leave that form to the general path. A pure builtin never
  // looks at the frame or the block, so its values are already its arguments.
  if pure_builtin is None && !values.is_empty() {
    return DotNotCall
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
      guard argument.value.core is CPrepared(index) else { return DotNotCall }
      guard index >= 0 && index < store.length() else { return DotNotCall }
      collected.push(store[index])
    }
    collected
  }
  let any_named = if arguments.is_empty() {
    false
  } else if arguments.length() == 1 {
    arguments[0].name is Some(_)
  } else if arguments.length() == 2 {
    arguments[0].name is Some(_) || arguments[1].name is Some(_)
  } else {
    arguments.any(argument => argument.name is Some(_))
  }
  let names : ArgumentNames? = if any_named {
    Some(arguments.map(argument => argument.name))
  } else {
    None
  }
  if pure_builtin is Some(builtin) && names is None {
    let value = call_builtin(
      builtin,
      interp,
      env,
      Some(receiver),
      BuiltinArguments::from_array(call_arguments),
      body.pos,
    )
    let record = interp.call
    record.dot_result = value
    return DotDone
  }
  let (call_env, call_receiver) = if pure_builtin is Some(_) {
    (env, Some(receiver))
  } else {
    (with_env(env, receiver), None)
  }
  let record = interp.call
  record.name = display_call_name(name)
  record.env = call_env
  record.receiver = call_receiver
  record.callee = callee
  record.arguments = call_arguments
  record.names = names
  record.inline_count = -1
  record.position = body.pos
  DotApply
}

///|
/// The result of trying a UCS split: a value, a deferred tail call, or a
/// fallthrough with no matching branch and no default branch. The outermost
/// `CUcs` converts `UcsMiss` into `nil`.
priv enum UcsOutcome {
  UcsDone(Value)
  UcsDeferred
  UcsMiss
}

///|
/// The map key text a literal pattern key stands for. Literal, vector and map
/// patterns are pure, so this uses the same text form as display for scalar
/// literals, without hooks.
fn pattern_key_text(key : PatternKey) -> String {
  match key {
    PatternKeyNil => "nil"
    PatternKeyBool(value) => if value { "true" } else { "false" }
    PatternKeyNumber(value) => value.to_string()
    PatternKeyString(value) => value
  }
}

///|
/// The captures collected while matching one pattern.
type PatternBindings = ValueEntries

///|
/// Match `value` against `pattern`, appending captures to `bindings` only on the
/// success path that the caller keeps. Static patterns inspect payloads without
/// running code; an env pattern evaluates its field expressions in a frame on the
/// matched value, which may call methods or hooks and raise a runtime error. A
/// failed match is discarded by its caller together with any captures it already
/// collected; an or-pattern truncates the captures of each failed alternative,
/// and a `with` alternative evaluates its defaults in the surrounding frame after
/// its pattern matches.
fn match_pattern(
  interp : Interpreter,
  env : Env,
  pattern : CorePattern,
  value : Value,
  bindings : PatternBindings,
) -> Bool raise FrostError {
  match pattern {
    CPWild => true
    CPCapture(name) => {
      bindings.push((name, value))
      true
    }
    CPNonNilCapture(name) =>
      if value.payload is PNil {
        false
      } else {
        bindings.push((name, value))
        true
      }
    CPAlias(inner, name) =>
      if match_pattern(interp, env, inner, value, bindings) {
        bindings.push((name, value))
        true
      } else {
        false
      }
    CPOr(alternatives) => {
      let start = bindings.length()
      for alternative in alternatives {
        if match_pattern(interp, env, alternative, value, bindings) {
          return true
        }
        bindings.truncate(start)
      }
      false
    }
    CPWith(inner, defaults) =>
      if !match_pattern(interp, env, inner, value, bindings) {
        false
      } else {
        for (name, node) in defaults {
          let default_value = eval_core(interp, env, node)
          bindings.push((name, default_value))
        }
        true
      }
    CPNil => value.payload is PNil
    CPBool(expected) =>
      match value.payload {
        PBool(actual) => actual == expected
        _ => false
      }
    CPNumber(expected) =>
      match value.payload {
        PNumber(actual) => actual == expected
        _ => false
      }
    CPString(expected) =>
      match value.payload {
        PString(actual) => actual == expected
        _ => false
      }
    CPVector(prefix, rest, suffix) =>
      match value.payload {
        PVector(VectorValue(items)) => {
          let prefix_count = prefix.length()
          let suffix_count = suffix.length()
          let item_count = items.length()
          let fixed_count = prefix_count + suffix_count
          let long_enough = if rest is VectorRestNone {
            item_count == fixed_count
          } else {
            item_count >= fixed_count
          }
          if long_enough &&
            match_pattern_slice(interp, env, prefix, items, 0, bindings) {
            let suffix_start = item_count - suffix_count
            if rest is VectorRestCapture(name) {
              bindings.push(
                (name, Value::vector(items.slice(prefix_count, suffix_start))),
              )
            }
            match_pattern_slice(
              interp, env, suffix, items, suffix_start, bindings,
            )
          } else {
            false
          }
        }
        _ => false
      }
    CPMap(entries, open) =>
      match value.payload {
        PMap(MapValue(table)) => {
          if !open && table.length() != entries.length() {
            return false
          }
          for (key, subpattern) in entries {
            guard table.get(pattern_key_text(key)) is Some(found) else {
              return false
            }
            guard match_pattern(interp, env, subpattern, found, bindings) else {
              return false
            }
          }
          true
        }
        _ => false
      }
    CPEnv(fields) => {
      if value.payload is PNil {
        return false
      }
      let frame = with_env(env, value)
      for (expr, subpattern) in fields {
        let field_value = eval_operand(interp, frame, expr)
        guard match_pattern(interp, env, subpattern, field_value, bindings) else {
          return false
        }
      }
      true
    }
  }
}

///|
/// Match every pattern in `patterns` against `items` starting at `start`,
/// appending captures to `bindings`. Vector patterns use it for both their fixed
/// prefix and their fixed suffix.
fn match_pattern_slice(
  interp : Interpreter,
  env : Env,
  patterns : Array[CorePattern],
  items : @vector.Vector[Value],
  start : Int32,
  bindings : PatternBindings,
) -> Bool raise FrostError {
  for index, pattern in patterns {
    guard items.get(start + index) is Some(item) else { return false }
    guard match_pattern(interp, env, pattern, item, bindings) else {
      return false
    }
  }
  true
}

///|
/// Extend `env` with captures in order; a later duplicate name shadows an earlier
/// one just like a binding.
fn bind_pattern_bindings(env : Env, bindings : PatternBindings) -> Env {
  let mut result = env
  for (name, value) in bindings {
    result = result.bind(name, value)
  }
  result
}

///|
/// Evaluate the condition atoms of one branch left to right. Pattern captures
/// extend the environment for later atoms and the branch body; `None` means the
/// chain failed and its bindings are discarded.
fn eval_ucs_atoms(
  interp : Interpreter,
  env : Env,
  atoms : Array[CoreCond],
) -> Env? raise FrostError {
  let mut current = env
  for atom in atoms {
    match atom {
      CCondTerm(node) => {
        guard eval_condition(interp, current, node) else { return None }
      }
      CCondIs(expression, pattern) => {
        let value = eval_operand(interp, current, expression)
        let bindings : PatternBindings = []
        guard match_pattern(interp, current, pattern, value, bindings) else {
          return None
        }
        current = bind_pattern_bindings(current, bindings)
      }
    }
  }
  Some(current)
}

///|
/// Evaluate a branch result or default node. In tail position a call is left in
/// the interpreter record for the trampoline; otherwise it is applied here.
fn eval_ucs_node(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
  tail_position : Bool,
) -> UcsOutcome raise FrostError {
  if tail_position {
    if eval_core_tail(interp, env, node) is Some(value) {
      UcsDone(value)
    } else {
      UcsDeferred
    }
  } else {
    UcsDone(eval_core(interp, env, node))
  }
}

///|
/// Try one branch: bind its pattern capture (if any), then its condition atoms,
/// then either return the branch expression or evaluate its nested split. A miss
/// returns `UcsMiss` so the caller can try the next branch with the original env.
fn eval_ucs_branch(
  interp : Interpreter,
  env : Env,
  matched : (CorePattern, Value)?,
  atoms : Array[CoreCond],
  tail : CoreTail,
  tail_position : Bool,
) -> UcsOutcome raise FrostError {
  let mut current = env
  if matched is Some((pattern, value)) {
    let bindings : PatternBindings = []
    guard match_pattern(interp, current, pattern, value, bindings) else {
      return UcsMiss
    }
    current = bind_pattern_bindings(current, bindings)
  }
  guard eval_ucs_atoms(interp, current, atoms) is Some(branch_env) else {
    return UcsMiss
  }
  match tail {
    CTailResult(node) => eval_ucs_node(interp, branch_env, node, tail_position)
    CTailNested(inner) => eval_ucs(interp, branch_env, inner, tail_position)
  }
}

///|
/// Evaluate branches in order; when none matches, evaluate the default branch in
/// the original environment, or answer `UcsMiss` when there is no default.
fn eval_ucs_split(
  interp : Interpreter,
  env : Env,
  split : CoreSplit,
  scrutinee : Value?,
  tail_position : Bool,
) -> UcsOutcome raise FrostError {
  for branch in split.branches {
    let outcome = match branch.kind {
      CTermBranch(atoms, tail) =>
        eval_ucs_branch(interp, env, None, atoms, tail, tail_position)
      CPatternBranch(pattern, atoms, tail) => {
        guard scrutinee is Some(value) else {
          abort("a pattern branch belongs to a pattern split")
        }
        eval_ucs_branch(
          interp,
          env,
          Some((pattern, value)),
          atoms,
          tail,
          tail_position,
        )
      }
    }
    guard outcome is UcsMiss else { return outcome }
  }
  if split.else_branch is Some(node) {
    eval_ucs_node(interp, env, node, tail_position)
  } else {
    UcsMiss
  }
}

///|
/// Evaluate a top-level UCS conditional. A pattern split evaluates its scrutinee
/// once; its branches share that value.
fn eval_ucs(
  interp : Interpreter,
  env : Env,
  ucs : CoreUcs,
  tail_position : Bool,
) -> UcsOutcome raise FrostError {
  match ucs {
    CTermSplit(split) => eval_ucs_split(interp, env, split, None, tail_position)
    CPatternSplit(scrutinee, split) => {
      let value = eval_operand(interp, env, scrutinee)
      eval_ucs_split(interp, env, split, Some(value), tail_position)
    }
  }
}
