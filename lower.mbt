///|
/// Lowering from the syntax tree to the core IR.
///
/// The trees differ in one place only: a call. `f(a)`, `f $ x` and `x.f(a)` are
/// three `Expr` variants because a definition has to tell them apart from
/// `f(a) = expr`, and because the three spell their arguments differently. They
/// all mean "call this value with these arguments", so each becomes one `CCall`.
/// Every other node lowers one to one.
fn lower_program(statements : Array[Stmt]) -> Array[CoreStmt] {
  statements.map(lower_stmt)
}

///|
fn lower_stmt(statement : Stmt) -> CoreStmt {
  match statement {
    Bind(name, value) => CBind(name, lower_node(value))
    BindMany(bindings) =>
      CBindMany(
        bindings.map(binding => {
          name: binding.name,
          value: lower_node(binding.value),
        }),
      )
    Eval(node) => CEval(lower_node(node))
  }
}

///|
fn lower_node(node : Node) -> CoreNode {
  { core: lower_expr(node.expr), pos: node.pos, }
}

///|
fn lower_expr(expr : Expr) -> CoreExpr {
  match expr {
    NilLit => CNilLit
    BoolLit(value) => CBoolLit(value)
    NumberLit(value) => CNumberLit(value)
    StringLit(value) => CStringLit(value)
    VarRef(name) => CVarRef(name)
    ListLit(items) => CListLit(items.map(lower_node))
    MapLit(entries) =>
      CMapLit(
        entries.map(entry => {
          let (key, value) = entry
          (lower_node(key), lower_node(value))
        }),
      )
    FnLit(name, params, body) =>
      CFnLit(name, lower_params(params), lower_node(body))
    Call(callee, arguments) =>
      CCall(CalleeValue(lower_node(callee)), lower_arguments(arguments))
    MethodCall(receiver, name, name_pos, arguments) =>
      CCall(
        CalleeMethod(name, name_pos),
        prepend_argument(lower_node(receiver), arguments),
      )
    Apply(function, argument) =>
      CCall(CalleeValue(lower_node(function)), [
        { name: None, value: lower_node(argument), },
      ])
    If(condition, then_branch, else_branch) => {
      let else_node = match else_branch {
        Some(branch) => Some(lower_node(branch))
        None => None
      }
      CIf(lower_node(condition), lower_node(then_branch), else_node)
    }
    Block(statements) => CBlock(statements.map(lower_stmt))
    Unary(op, operand) => CUnary(op, lower_node(operand))
    Binary(op, left, right) => CBin(op, lower_node(left), lower_node(right))
    And(left, right) => CAnd(lower_node(left), lower_node(right))
    Or(left, right) => COr(lower_node(left), lower_node(right))
  }
}

///|
fn lower_params(params : Array[Param]) -> Array[CoreParam] {
  params.map(param => {
    let default = match param.default {
      Some(node) => Some(lower_node(node))
      None => None
    }
    { name: param.name, default, }
  })
}

///|
fn lower_arguments(arguments : Array[Arg[Node]]) -> Array[Arg[CoreNode]] {
  arguments.map(argument => {
    name: argument.name,
    value: lower_node(argument.value),
  })
}

///|
/// A method call's receiver is the callee's first positional argument: `x.f(a)`
/// means `f(x, a)`. It is evaluated before the written arguments, in the order
/// the source reads.
fn prepend_argument(
  receiver : CoreNode,
  arguments : Array[Arg[Node]],
) -> Array[Arg[CoreNode]] {
  let lowered : Array[Arg[CoreNode]] = [{ name: None, value: receiver, }]
  for argument in arguments {
    lowered.push({ name: argument.name, value: lower_node(argument.value), })
  }
  lowered
}
