///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval` calls is what makes the REPL stateful; `new` installs the
/// builtins and opens the program's frame over them.
pub struct Interpreter {
  /// The environment the program runs in: an empty table over the environment
  /// the builtins live in, extended by every top-level binding since — see
  /// `Env::program`. A program is a dot block on the builtins that never ends,
  /// so its frame grows and its value is never taken. A name bound here stands
  /// in front of the builtins for the rest of the program, and no binding made
  /// here ever reaches the builtins' own table.
  priv mut global : Env
  /// The builtins and nothing else, in the table the program's frame is opened
  /// over; `$self` is that same table as a value. A dot on a value searches it
  /// before any scope, which is what keeps a binding from taking over `length`,
  /// `map` or `println` for a value.
  priv initial : @sorted_map.SortedMap[String, Value]
  /// The text `print` and `println` produced since the last `take_output`, in
  /// the interpreter rather than on the process's standard output so that
  /// evaluation stays deterministic and the CLI can order it around prompts.
  priv output : StringBuilder
  /// The call a `CCall` hands to `apply`: one record per interpreter, rewritten
  /// by every call instead of allocated per call — see `CallRecord`.
  priv call : CallRecord
}

///|
pub fn Interpreter::new() -> Interpreter {
  let initial = builtin_environment()
  {
    global: Env::program(
      Env::root(initial.insert("$self", Value::env(initial))),
    ),
    initial,
    output: StringBuilder(),
    call: CallRecord::new(),
  }
}

///|
/// What one evaluation of a call hands to `apply`.
///
/// A call produces six things — the environment the callee runs in, the receiver
/// a dot supplied, the callee, the values of the arguments, the names they were
/// written with when there are any, and the position a diagnostic points at —
/// and it produces them on every step of a tail-recursive loop. Sent through a
/// tuple or an enum payload they are an allocation per step; a record that
/// outlives the call and is rewritten in place costs six stores instead, which
/// `moon bench` measures at 31 ns a step.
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
    env: Env::root(@sorted_map.SortedMap::empty()),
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
/// Append a value the way `print` and `println` do: its display text, written
/// into the output buffer instead of into a string that is copied in.
fn Interpreter::write_value(self : Interpreter, value : Value) -> Unit {
  value.write_display(self.output)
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
/// Evaluate a binding statement in `env` and return the extended environment.
/// Every initializer is evaluated before any name is bound, so `x = 1, y = x`
/// reads the `x` that was in scope before the statement.
fn bind_all(
  interp : Interpreter,
  env : Env,
  bindings : Array[CoreBinding],
) -> Env raise FrostError {
  let values : Array[Value] = Array(capacity=bindings.length())
  for binding in bindings {
    values.push(eval_core(interp, env, binding.value))
  }
  let mut extended = env
  for index, binding in bindings {
    extended = bind_name(extended, binding, values[index])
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
  let value = eval_core(interp, env, binding.value)
  bind_name(env, binding, value)
}

///|
/// A function name must hold a function. A binding does not label the value it
/// holds: a name belongs to a builtin, not to a reference.
fn bind_name(
  env : Env,
  binding : CoreBinding,
  value : Value,
) -> Env raise FrostError {
  if binding.name.has_prefix("&") {
    if value is VRef(_) {
      env.bind(binding.name, value)
    } else {
      raise eval_error(
        binding.value.pos,
        "`\{binding.name}` needs a function, got \{value.type_name()}",
      )
    }
  } else {
    env.bind(binding.name, value)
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
          CHole(node) => eval_core(interp, env, node).write_display(builder)
        }
      }
      Value::string(builder.to_string())
    }
    CVarRef(name) => value_of(env, name, node.pos)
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
      for entry in entries {
        let (key_node, value_node) = entry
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
    CField(receiver_node, name, name_pos) => {
      let receiver = eval_core(interp, env, receiver_node)
      guard receiver is VEnv(receiver_table) else {
        raise eval_error(
          name_pos,
          "`\{name}` is a field, and only an env has fields",
        )
      }
      guard Env::lookup_through(receiver_table, env, name) is Some(value) else {
        raise eval_error(name_pos, "env has no `\{name}`")
      }
      value
    }
    CWith(receiver_node, body) => {
      let receiver = eval_core(interp, env, receiver_node)
      eval_core(interp, with_env(env, receiver), body)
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
      // the block only; the outer environment is never mutated. A block that
      // ends in a binding — and the empty block — is that environment, which is
      // how an env value is written.
      let (block_env, value) = run_statements(interp, env, statements)
      if block_returns_env(statements) {
        Value::env(block_env.bindings)
      } else {
        value
      }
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
  let values : Array[Value] = Array(capacity=argument_nodes.length())
  let mut any_named = false
  for argument in argument_nodes {
    if argument.name is Some(_) {
      any_named = true
      break
    }
  }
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
/// The callee a dot on a value names. The initial environment comes first, so an
/// ordinary binding cannot take over `length`, `map`, `println` or `type`; a
/// name no builtin claims is then read at the call site like any other
/// variable, which is what keeps a user method and its dynamic scope working.
///
/// An env receiver is resolved elsewhere: it is a scope, so its own names answer
/// first and the builtins are not consulted ahead of them.
fn resolve_method(
  interp : Interpreter,
  env : Env,
  name : String,
  pos : Position,
) -> Value raise FrostError {
  if interp.initial.get(name) is Some(value) {
    value
  } else if env.lookup(name) is Some(value) {
    value
  } else {
    raise eval_error(pos, "undefined method `\{name}`")
  }
}

///|
/// Find a call's callee and evaluate its arguments, left to right, leaving the
/// call in the record.
///
/// A name is read at the call site before its arguments, so `f(g())` reports a
/// missing `f` without running `g`.
///
/// A dot call carries its receiver as the first node, so `x.f(a)` reads `x`
/// before looking `f` up and reports a missing receiver before a missing method.
/// The receiver is not an argument: it goes into the record's `receiver` half,
/// and the written arguments follow it in source order.
///
/// A receiver that is an env changes two things, and the record's `env` says so.
/// The written arguments are still evaluated here, in the caller's environment,
/// so `e.m(x)` passes the caller's `x`; and the callee runs in the receiver's
/// names, with the call site as its ambient.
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
    CalleeMethod(name, name_pos) => {
      // `lower` puts the receiver first, so this list is never empty.
      guard argument_nodes is [receiver, .. rest] else {
        abort("a method call carries its receiver as its first argument")
      }
      let receiver_value = eval_core(interp, env, receiver.value)
      let (call_env, callee_value) = match receiver_value {
        VEnv(receiver_table) =>
          if Env::lookup_through(receiver_table, env, name) is Some(value) {
            (Env::layered(receiver_table, env), value)
          } else {
            raise eval_error(name_pos, "undefined method `\{name}`")
          }
        _ => (env, resolve_method(interp, env, name, name_pos))
      }
      eval_arguments(interp, env, rest)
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
      eval_core_tail(interp, with_env(env, receiver), body)
    }
    CVarRef(name) => Some(value_of(env, name, node.pos))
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
          return Some(Value::env(current.bindings))
        }
      }
      CBindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        if last {
          return Some(Value::env(current.bindings))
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
  Some(Value::env(current.bindings))
}

///|
/// Apply the call the record holds, and every call that follows it in tail
/// position.
///
/// For a closure this extends the caller's environment with the parameters and
/// evaluates the body there. No definition environment is stored, so free names
/// are resolved where the function is called: dynamic scope.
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
            // environment, not from the function's definition environment, and
            // a receiver a dot supplied is bound as `$self` in the same frame.
            // The named path is the exception, so it is the only branch here.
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
          Builtin(builtin_name, builtin) => {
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
/// One frame per call: the receiver and the parameters go into one map, and
/// the environment is built from it once. A default is the only part that
/// needs an environment of its own, because it runs in the frame built so far.
fn bind_positional_arguments(
  interp : Interpreter,
  caller : Env,
  self_value : Value?,
  params : Array[CoreParam],
  values : Array[Value],
) -> Env raise FrostError {
  let mut bindings = caller.bindings
  if self_value is Some(value) {
    bindings = bindings.insert("$self", value)
  }
  let count = values.length()
  let mut next = 0
  for param in params {
    if next < count {
      bindings = bindings.insert(param.name, values[next])
      next += 1
    } else if param.default is Some(default_node) {
      let value = eval_core(
        interp,
        { bindings, ambient: caller.ambient, },
        default_node,
      )
      bindings = bindings.insert(param.name, value)
    } else {
      bindings = bindings.insert(param.name, Value::nil())
    }
  }
  { bindings, ambient: caller.ambient, }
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
  self_value : Value?,
  params : Array[CoreParam],
  values : Array[Value],
  names : Array[String?],
  position : Position,
) -> Env raise FrostError {
  let mut call_env = caller
  if self_value is Some(value) {
    call_env = call_env.bind("$self", value)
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
/// Whether a block's value is the environment it built rather than its last
/// expression. A block that ends in a binding, and the empty block, is that
/// environment; every other block is its last expression.
fn block_returns_env(statements : Array[CoreStmt]) -> Bool {
  if statements.is_empty() {
    return true
  }
  match statements[statements.length() - 1] {
    CBind(_) | CBindMany(_) => true
    CEval(_) => false
  }
}

///|
/// The environment a `receiver.{ ... }` body runs in. An env hands over its
/// names, with the caller's underneath; any other value has no scope to hand
/// over, so it heads a frame of its own as `self`, over the caller's environment
/// — the frame a method call on that value would build.
fn with_env(env : Env, receiver : Value) -> Env {
  match receiver {
    VEnv(receiver_table) => Env::layered(receiver_table, env)
    _ => env.with_self(receiver)
  }
}
