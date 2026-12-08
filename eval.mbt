///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval` calls is what makes the REPL stateful; `new` installs the
/// builtins and starts from the environment they define.
pub struct Interpreter {
  /// The environment the program runs in: the builtins, `$self` bound to that
  /// same environment, and every top-level binding made since. A program is a
  /// dot block on the builtins that never ends, so its frame grows and its
  /// value is never taken.
  priv mut global : Env
  /// The builtins and nothing else: written once by `new` and only read
  /// afterwards. A dot on a value searches it before any scope, which is what
  /// keeps a binding from taking over `length`, `map` or `println` for a value.
  /// The builtins live here, and in the table `global` started from, and nowhere
  /// else.
  priv mut initial : Env
  priv mut next_func_id : Int32
  priv output : StringBuilder
}

///|
pub fn Interpreter::new() -> Interpreter {
  let interpreter = {
    global: Env::empty(),
    initial: Env::empty(),
    next_func_id: 0,
    output: StringBuilder(),
  }
  install_builtins(interpreter)
  interpreter
}

///|
/// Function identity, used by `==`. Builtins and closures share the counter.
fn Interpreter::fresh_id(self : Interpreter) -> Int32 {
  let id = self.next_func_id
  self.next_func_id += 1
  id
}

///|
/// Append text produced by `print` / `println`. Keeping output in the
/// interpreter makes evaluation deterministic and lets the CLI flush it at the
/// right moment (and lets tests assert on it).
fn Interpreter::write(self : Interpreter, text : String) -> Unit {
  self.output.write_string(text)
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
/// A function name must hold a function: `&f = value` binds a reference and
/// labels it with the name, while a `$` name keeps whatever it was given.
fn bind_name(
  env : Env,
  binding : CoreBinding,
  value : Value,
) -> Env raise FrostError {
  if binding.name.has_prefix("&") {
    match value {
      VRef(function) => {
        let label = binding.name[1:].to_owned()
        env.bind(
          binding.name,
          Value::function_value(named_function(function, label)),
        )
      }
      _ =>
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
/// A copy of a function under a display name. Identity is the id, so the copy
/// still compares equal to the reference it came from.
fn named_function(function : Func, name : String) -> Func {
  if name == "" {
    function
  } else {
    { id: function.id, name, kind: function.kind, }
  }
}

///|
/// A name or a field denotes its value: a call is a spelling of its own, so
/// reading a name never runs the function it holds.
fn read_head(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> Value raise FrostError {
  match node.core {
    CVarRef(name) =>
      if env.lookup(name) is Some(value) {
        value
      } else {
        raise eval_error(node.pos, "undefined name `\{name}`")
      }
    CField(receiver_node, name, name_pos) => {
      let receiver = eval_core(interp, env, receiver_node)
      match receiver {
        VEnv(receiver_table) =>
          if Env::lookup_through(receiver_table, env, name) is Some(value) {
            value
          } else {
            raise eval_error(name_pos, "env has no `\{name}`")
          }
        _ => resolve_method(interp, env, name, name_pos)
      }
    }
    _ => raise eval_error(node.pos, "`&` expects a method name")
  }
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
    CVarRef(name) =>
      if env.lookup(name) is Some(value) {
        value
      } else {
        raise eval_error(node.pos, "undefined name `\{name}`")
      }
    CVectorLit(items) => {
      let values : Array[Value] = Array(capacity=items.length())
      for item in items {
        values.push(eval_core(interp, env, item))
      }
      Value::vector(@vector.from_array(values[:]))
    }
    CMapLit(entries) => {
      // One build from the entries the literal wrote, the way the standard
      // library's `from_iter` builds a map: a later entry for the same key
      // still wins, exactly like `insert`.
      let pairs : Array[(String, Value)] = Array(capacity=entries.length())
      for entry in entries {
        let (key_node, value_node) = entry
        guard map_key(eval_core(interp, env, key_node)) is Some(key) else {
          raise eval_error(key_node.pos, "env cannot be used as a map key")
        }
        let value = eval_core(interp, env, value_node)
        pairs.push((key, value))
      }
      Value::map(@sorted_map.from_iter(pairs.iter()))
    }
    CFnLit(params, body) =>
      Value::function_value({
        id: interp.fresh_id(),
        name: "",
        kind: Closure(params, body),
      })
    CCall(callee, argument_nodes) => {
      let (call_env, self_value, callee_value, arguments, names) = eval_call(
        interp, env, callee, argument_nodes,
      )
      apply(
        interp,
        call_env,
        callee_value,
        arguments,
        names,
        node.pos,
        self=self_value,
      )
    }
    CField(receiver_node, name, name_pos) => {
      let receiver = eval_core(interp, env, receiver_node)
      match receiver {
        VEnv(receiver_table) =>
          if Env::lookup_through(receiver_table, env, name) is Some(value) {
            value
          } else {
            raise eval_error(name_pos, "env has no `\{name}`")
          }
        _ =>
          raise eval_error(
            name_pos,
            "`\{name}` is a field, and only an env has fields",
          )
      }
    }
    CWith(receiver_node, body) => {
      let receiver = eval_core(interp, env, receiver_node)
      eval_core(interp, with_env(env, receiver), body)
    }
    CIf(condition, then_branch, else_branch) =>
      if eval_core(interp, env, condition).is_truthy() {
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
      let value = eval_core(interp, env, operand)
      match value {
        VNumber(number) => Value::number(-number)
        _ =>
          raise eval_error(
            node.pos,
            "`-` expects a number, got \{value.type_name()}",
          )
      }
    }
    CUnary(Not, operand) =>
      Value::boolean(!eval_core(interp, env, operand).is_truthy())
    CBin(op, left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      let right = eval_core(interp, env, right_node)
      eval_binary(op, left, right, node.pos)
    }
    CAnd(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        eval_core(interp, env, right_node)
      } else {
        left
      }
    }
    COr(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        left
      } else {
        eval_core(interp, env, right_node)
      }
    }
  }
}

///|
/// Evaluate a call's arguments, left to right. The values come back on their
/// own: a name is returned beside them only when the call wrote one, so an
/// ordinary call allocates the values and nothing else.
fn eval_arguments(
  interp : Interpreter,
  env : Env,
  argument_nodes : ArrayView[Arg[CoreNode]],
) -> (Array[Value], Array[String?]?) raise FrostError {
  let values : Array[Value] = Array(capacity=argument_nodes.length())
  let mut any_named = false
  for argument in argument_nodes {
    if argument.name is Some(_) {
      any_named = true
      break
    }
  }
  if !any_named {
    for argument in argument_nodes {
      values.push(eval_core(interp, env, argument.value))
    }
    return (values, None)
  }
  let names : Array[String?] = Array(capacity=argument_nodes.length())
  for argument in argument_nodes {
    values.push(eval_core(interp, env, argument.value))
    names.push(argument.name)
  }
  (values, Some(names))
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
  if interp.initial.lookup(name) is Some(value) {
    value
  } else if env.lookup(name) is Some(value) {
    value
  } else {
    raise eval_error(pos, "undefined method `\{name}`")
  }
}

///|
/// Find a call's callee and evaluate its arguments, left to right.
///
/// A dot call carries its receiver as the first node, so `x.f(a)` reads `x`
/// before looking `f` up and reports a missing receiver before a missing method.
/// The receiver is not an argument: it comes back as the `self` half of the
/// result, and the written arguments follow it in source order.
///
/// A receiver that is an env changes two things, and the returned environment
/// says so. The written arguments are still evaluated here, in the caller's
/// environment, so `e.m(x)` passes the caller's `x`; and the callee runs in the
/// receiver's names, with the call site as its ambient.
fn eval_call(
  interp : Interpreter,
  env : Env,
  callee : Callee,
  argument_nodes : Array[Arg[CoreNode]],
) -> (Env, Value?, Value, Array[Value], Array[String?]?) raise FrostError {
  match callee {
    CalleeValue(node) => {
      // A name or a field is read as the function it holds; any other callee is
      // evaluated normally, so a chosen reference has to be written as one:
      // `(if (c) &f else &g)(1)`.
      let value = match node.core {
        CVarRef(_) | CField(_, _, _) => read_head(interp, env, node)
        _ => eval_core(interp, env, node)
      }
      let (arguments, names) = eval_arguments(interp, env, argument_nodes)
      (env, None, value, arguments, names)
    }
    CalleeMethod(name, name_pos) => {
      guard argument_nodes is [receiver, .. rest] else {
        raise eval_error(name_pos, "method `\{name}` called without a receiver")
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
      let (arguments, names) = eval_arguments(interp, env, rest)
      (call_env, Some(receiver_value), callee_value, arguments, names)
    }
  }
}

///|
/// The outcome of evaluating an expression in tail position: either a value, or
/// a call that the loop in `apply` should perform next instead of recursing.
/// `Tail` carries the environment at the call site, because a tail call's
/// dynamic parent is the frame it runs in, block bindings included.
priv enum EvalResult {
  Done(Value)
  Tail(Env, Value?, Value, Array[Value], Array[String?]?, Position)
}

///|
/// Evaluate `node` in tail position. Only the constructs that can deliver a
/// call as their result look inside: a call, the chosen branch of an `if`, a
/// block's last expression, and the operand of `&&`/`||` that is actually
/// returned. Everything else evaluates normally and is `Done`. Because lowering
/// merged every spelling of a call into `CCall`, this is the only place that
/// builds a `Tail`.
fn eval_core_tail(
  interp : Interpreter,
  env : Env,
  node : CoreNode,
) -> EvalResult raise FrostError {
  match node.core {
    CCall(callee, argument_nodes) => {
      let (call_env, self_value, callee_value, arguments, names) = eval_call(
        interp, env, callee, argument_nodes,
      )
      Tail(call_env, self_value, callee_value, arguments, names, node.pos)
    }
    CIf(condition, then_branch, else_branch) =>
      if eval_core(interp, env, condition).is_truthy() {
        eval_core_tail(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval_core_tail(interp, env, branch)
      } else {
        Done(Value::nil())
      }
    CAnd(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        eval_core_tail(interp, env, right_node)
      } else {
        Done(left)
      }
    }
    COr(left_node, right_node) => {
      let left = eval_core(interp, env, left_node)
      if left.is_truthy() {
        Done(left)
      } else {
        eval_core_tail(interp, env, right_node)
      }
    }
    CWith(receiver_node, body) => {
      let receiver = eval_core(interp, env, receiver_node)
      eval_core_tail(interp, with_env(env, receiver), body)
    }
    CVarRef(name) =>
      if env.lookup(name) is Some(value) {
        Done(value)
      } else {
        raise eval_error(node.pos, "undefined name `\{name}`")
      }
    CBlock(statements) => eval_core_tail_block(interp, env, statements)
    _ => Done(eval_core(interp, env, node))
  }
}

///|
/// A block in tail position: its statements run as usual and only the last one
/// is evaluated in tail position, so `{ ...; f(x) }` is a tail call.
fn eval_core_tail_block(
  interp : Interpreter,
  env : Env,
  statements : Array[CoreStmt],
) -> EvalResult raise FrostError {
  let mut current = env
  for index, statement in statements {
    let last = index == statements.length() - 1
    match statement {
      CBind(binding) => {
        current = bind_binding(interp, current, binding)
        if last {
          return Done(Value::env(current.bindings))
        }
      }
      CBindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        if last {
          return Done(Value::env(current.bindings))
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
  Done(Value::env(current.bindings))
}

///|
/// Apply a function value.
///
/// For a closure this extends the caller's environment with the parameters and
/// evaluates the body there. No definition environment is stored, so free names
/// are resolved where the function is called: dynamic scope.
///
/// A call in tail position does not recurse: `eval_core_tail` hands it back as
/// `Tail`, and this loop performs it, so tail recursion runs in constant stack
/// space whatever spelling the call had.
fn apply(
  interp : Interpreter,
  caller : Env,
  callee : Value,
  arguments : Array[Value],
  names : Array[String?]?,
  position : Position,
  self~ : Value? = None,
) -> Value raise FrostError {
  let mut current_callee = callee
  let mut current_caller = caller
  let mut current_self = self
  let mut current_arguments = arguments
  let mut current_names = names
  let mut current_position = position
  while true {
    match current_callee {
      VRef(function) =>
        match function.kind {
          Closure(params, body) => {
            // Dynamic scoping: the call environment starts from the caller's
            // environment, not from the function's definition environment, and
            // a receiver a dot supplied is bound as `$self` in the same frame.
            let call_env = bind_arguments(
              interp, current_caller, current_self, params, current_arguments, current_names,
              current_position,
            )
            match eval_core_tail(interp, call_env, body) {
              Done(value) => return value
              Tail(
                next_env,
                next_self,
                next_callee,
                next_arguments,
                next_names,
                next_position,
              ) => {
                current_callee = next_callee
                current_caller = next_env
                current_self = next_self
                current_arguments = next_arguments
                current_names = next_names
                current_position = next_position
              }
            }
          }
          Builtin(builtin) => {
            // A builtin reads positional arguments only, so a call that named
            // one is rejected before it runs; the values a call evaluated are
            // already in the shape a builtin takes, so nothing is copied.
            if current_names is Some(names) {
              for name in names {
                if name is Some(name) {
                  raise eval_error(
                    current_position,
                    "builtin `\{function.name}` does not take the named argument `\{name}`",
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
    // Unreachable: every arm above returns or raises.
    Value::nil()
  }
}

///|
/// Bind a call's arguments to a closure's parameters.
///
/// A call without named arguments — almost every call — binds its positionals
/// straight away, skipping the bookkeeping the named path needs, because this
/// runs once per call and its allocations are paid by every program.
fn bind_arguments(
  interp : Interpreter,
  caller : Env,
  self_value : Value?,
  params : Array[CoreParam],
  values : Array[Value],
  names : Array[String?]?,
  position : Position,
) -> Env raise FrostError {
  if names is Some(names) {
    bind_named_arguments(
      interp, caller, self_value, params, values, names, position,
    )
  } else {
    bind_positional_arguments(interp, caller, self_value, params, values)
  }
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
    Eq | Ne => {
      // An env is a scope, not data: two envs are never equal, and the language
      // says so rather than answering `false`.
      if left is VEnv(_) || right is VEnv(_) {
        raise eval_error(position, "`\{op.symbol()}` cannot compare env values")
      }
      if op is Eq {
        Value::boolean(left == right)
      } else {
        Value::boolean(left != right)
      }
    }
    Lt | Le | Gt | Ge => {
      let order = compare_operands(op, left, right, position)
      let result = match op {
        Lt => order < 0
        Le => order <= 0
        Gt => order > 0
        Ge => order >= 0
        _ => false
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
