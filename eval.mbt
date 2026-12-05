///|
/// A Frost interpreter with its own global environment. Reusing one interpreter
/// across `eval` calls is what makes the REPL stateful; `new` installs the
/// builtins and starts with an empty immutable environment.
pub struct Interpreter {
  priv mut global : Env
  priv mut next_func_id : Int32
  priv output : StringBuilder
}

///|
pub fn Interpreter::new() -> Interpreter {
  let interpreter = {
    global: Env::empty(),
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
  let statements = parse_program(source)
  let (global, result) = run_statements(self, self.global, statements)
  self.global = global
  result
}

///|
/// Evaluate a binding statement in `env` and return the extended environment.
/// Every initializer is evaluated before any name is bound, so `x = 1, y = x`
/// reads the `x` that was in scope before the statement, and `f(a) = a, g = f`
/// does not find the `f` being defined. That is the `let ... and ...` meaning
/// of a binding list, not two separate statements.
fn bind_all(
  interp : Interpreter,
  env : Env,
  bindings : Array[Binding],
) -> Env raise FrostError {
  let values = []
  for binding in bindings {
    values.push(eval(interp, env, binding.value))
  }
  let mut extended = env
  for index, binding in bindings {
    extended = extended.bind(binding.name, values[index])
  }
  extended
}

///|
/// Evaluate statements in order in `env` and return the extended environment
/// together with the value of the last expression. The top level keeps that
/// environment as its global one; a block drops it when the block ends.
fn run_statements(
  interp : Interpreter,
  env : Env,
  statements : Array[Stmt],
) -> (Env, Value) raise FrostError {
  let mut current = env
  let mut result = Value::nil()
  for statement in statements {
    match statement {
      Bind(name, value_node) => {
        current = current.bind(name, eval(interp, current, value_node))
        result = Value::nil()
      }
      BindMany(bindings) => {
        current = bind_all(interp, current, bindings)
        result = Value::nil()
      }
      Eval(node) => result = eval(interp, current, node)
    }
  }
  (current, result)
}

///|
/// The tree-walking core. `env` is the current immutable environment: binding
/// constructs return an extended copy for their body instead of mutating it.
fn eval(interp : Interpreter, env : Env, node : Node) -> Value raise FrostError {
  match node.expr {
    NilLit => Value::nil()
    BoolLit(value) => Value::boolean(value)
    NumberLit(value) => Value::number(value)
    StringLit(value) => Value::string(value)
    VarRef(name) =>
      if env.lookup(name) is Some(value) {
        value
      } else {
        raise eval_error(node.line, "undefined variable `\{name}`")
      }
    ListLit(items) => {
      let values = []
      for item in items {
        values.push(eval(interp, env, item))
      }
      Value::list(flist_from_array(values))
    }
    MapLit(entries) => {
      let mut map = PMEmpty
      for entry in entries {
        let (key_node, value_node) = entry
        let key = key_of(eval(interp, env, key_node), key_node.line)
        let value = eval(interp, env, value_node)
        map = pmap_put(map, key, value)
      }
      Value::map(map)
    }
    FnLit(name, params, body) =>
      Value::function({
        id: interp.fresh_id(),
        name,
        kind: Closure(params, body),
      })
    Call(callee_node, argument_nodes) => {
      let callee = eval(interp, env, callee_node)
      let arguments : Array[Arg[Value]] = argument_nodes.map(argument => {
        name: argument.name,
        value: eval(interp, env, argument.value),
      })
      apply(interp, env, callee, arguments, node.line)
    }
    MethodCall(receiver_node, name, argument_nodes) => {
      let receiver = eval(interp, env, receiver_node)
      let callee = if env.lookup(name) is Some(value) {
        value
      } else {
        raise eval_error(node.line, "undefined method `\{name}`")
      }
      let arguments : Array[Arg[Value]] = [{ name: None, value: receiver, }]
      for argument in argument_nodes {
        let value = eval(interp, env, argument.value)
        arguments.push({ name: argument.name, value, })
      }
      apply(interp, env, callee, arguments, node.line)
    }
    If(condition, then_branch, else_branch) =>
      if eval(interp, env, condition).is_truthy() {
        eval(interp, env, then_branch)
      } else if else_branch is Some(branch) {
        eval(interp, env, branch)
      } else {
        Value::nil()
      }
    Block(statements) =>
      // A block introduces a scope by threading an extended environment
      // through its statements. Bindings are visible to later statements in
      // the block only; the outer environment is never mutated.
      run_statements(interp, env, statements).1
    Unary(Neg, operand) => {
      let value = eval(interp, env, operand)
      match value.repr {
        VNumber(number) => Value::number(-number)
        _ =>
          raise eval_error(
            node.line,
            "`-` expects a number, got \{value.type_name()}",
          )
      }
    }
    Unary(Not, operand) =>
      Value::boolean(!eval(interp, env, operand).is_truthy())
    Binary(op, left_node, right_node) => {
      let left = eval(interp, env, left_node)
      let right = eval(interp, env, right_node)
      eval_binary(op, left, right, node.line)
    }
    And(left_node, right_node) => {
      let left = eval(interp, env, left_node)
      if left.is_truthy() {
        eval(interp, env, right_node)
      } else {
        left
      }
    }
    Or(left_node, right_node) => {
      let left = eval(interp, env, left_node)
      if left.is_truthy() {
        left
      } else {
        eval(interp, env, right_node)
      }
    }
    Apply(function_node, argument_node) => {
      let callee = eval(interp, env, function_node)
      let argument = eval(interp, env, argument_node)
      apply(interp, env, callee, [{ name: None, value: argument, }], node.line)
    }
  }
}

///|
/// Apply a function value.
///
/// For a closure this extends the caller's environment with the parameters and
/// evaluates the body there. No definition environment is stored, so free names
/// are resolved where the function is called: dynamic scope.
fn apply(
  interp : Interpreter,
  caller : Env,
  callee : Value,
  arguments : Array[Arg[Value]],
  line : Int32,
) -> Value raise FrostError {
  match callee.repr {
    VFunction(function) =>
      match function.kind {
        Closure(params, body) => {
          // Dynamic scoping: the call environment starts from the caller's
          // environment, not from the function's definition environment.
          let call_env = bind_arguments(interp, caller, params, arguments, line)
          eval(interp, call_env, body)
        }
        Builtin(builtin) => {
          let values = arguments.map(argument => {
            if argument.name is Some(name) {
              raise eval_error(
                line,
                "builtin `\{function.name}` does not take the named argument `\{name}`",
              )
            } else {
              argument.value
            }
          })
          builtin({ interp, caller, arguments: values, line, })
        }
      }
    _ =>
      raise eval_error(
        line,
        "cannot call a value of type \{callee.type_name()}",
      )
  }
}

///|
/// Bind a call's arguments to a closure's parameters.
///
/// Named arguments bind first: each one extends the call environment under its
/// own name, whether or not a parameter has that name (Frost is dynamically
/// scoped, so the body can still read it). The remaining parameters then take
/// the positional arguments in order, fall back to their default, or become
/// `nil`; extra positional arguments are ignored.
fn bind_arguments(
  interp : Interpreter,
  caller : Env,
  params : Array[Param],
  arguments : Array[Arg[Value]],
  line : Int32,
) -> Env raise FrostError {
  let mut call_env = caller
  let bound : Array[Bool] = []
  for _ in params {
    bound.push(false)
  }
  let positionals : Array[Value] = []
  let named : Array[String] = []
  for argument in arguments {
    if argument.name is Some(parameter) {
      if named.contains(parameter) {
        raise eval_error(line, "argument `\{parameter}` is given twice")
      }
      named.push(parameter)
      call_env = call_env.bind(parameter, argument.value)
      for index, param in params {
        if param.name == parameter {
          bound[index] = true
        }
      }
    } else {
      positionals.push(argument.value)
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
      let value = eval(interp, call_env, default_node)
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
  line : Int32,
) -> Value raise FrostError {
  match op {
    Add =>
      match (left.repr, right.repr) {
        (VNumber(a), VNumber(b)) => Value::number(a + b)
        (VString(a), VString(b)) => Value::string(a + b)
        (VList(a), VList(b)) => Value::list(flist_append(a, b))
        _ =>
          raise eval_error(
            line,
            "`+` expects two numbers, two strings, or two lists, got \{left.type_name()} and \{right.type_name()}",
          )
      }
    Sub => {
      let (a, b) = number_operands("-", left, right, line)
      Value::number(a - b)
    }
    Mul => {
      let (a, b) = number_operands("*", left, right, line)
      Value::number(a * b)
    }
    Div => {
      let (a, b) = number_operands("/", left, right, line)
      if b == 0.0 {
        raise eval_error(line, "division by zero")
      }
      Value::number(a / b)
    }
    Mod => {
      let (a, b) = number_operands("%", left, right, line)
      if b == 0.0 {
        raise eval_error(line, "division by zero in `%`")
      }
      Value::number(a % b)
    }
    Eq => Value::boolean(left == right)
    Ne => Value::boolean(left != right)
    Lt | Le | Gt | Ge => {
      let order = compare_operands(op, left, right, line)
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
  line : Int32,
) -> (Double, Double) raise FrostError {
  match (left.repr, right.repr) {
    (VNumber(a), VNumber(b)) => (a, b)
    _ =>
      raise eval_error(
        line,
        "`\{op}` expects two numbers, got \{left.type_name()} and \{right.type_name()}",
      )
  }
}

///|
fn compare_operands(
  op : BinOp,
  left : Value,
  right : Value,
  line : Int32,
) -> Int32 raise FrostError {
  match (left.repr, right.repr) {
    (VNumber(a), VNumber(b)) => a.compare(b)
    (VString(a), VString(b)) => a.lexical_compare(b)
    _ =>
      raise eval_error(
        line,
        "`\{op.symbol()}` compares numbers or strings, got \{left.type_name()} and \{right.type_name()}",
      )
  }
}
