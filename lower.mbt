///|
/// Lowering from the syntax tree to the core IR.
///
/// The trees differ in one place only: a call. `f(a)`, `f $ x`, `x.f(a)` and
/// `[i]` are four `Expr` variants because a definition has to tell them apart
/// from `f(a) = expr`, and because the four spell their arguments differently.
/// They all mean "call this value with these arguments", so each becomes one
/// `CCall`. Every other node lowers one to one.
fn lower_program(statements : Array[Stmt]) -> Array[CoreStmt] {
  statements.map(lower_stmt)
}

///|
fn lower_stmt(statement : Stmt) -> CoreStmt {
  match statement {
    Bind(binding) => CBind(lower_binding(binding))
    BindMany(bindings) => CBindMany(bindings.map(lower_binding))
    Eval(node) => CEval(lower_node(node))
  }
}

///|
/// One element of a binding statement, with its value lowered. The three targets
/// stay apart: a name is bound into the frame, the subject opens a frame on a
/// value, and an index entry is `self = set(i, value)` applied when its turn comes.
fn lower_binding(binding : Binding) -> CoreBinding {
  match binding {
    BindName(name, value) => CBNamed(name, lower_node(value))
    BindSelf(value) => CBSelf(lower_node(value))
    BindIndex(index, value) => CBIndex(lower_node(index), lower_node(value))
    BindPath(base, steps, value) =>
      CBPath(lower_node(base), steps.map(lower_step), lower_node(value))
  }
}

///|
/// One step of a path binding: a field name stays a name, and an index is lowered
/// like any other expression.
fn lower_step(step : PathStep) -> CorePathStep {
  match step {
    PathField(name, pos) => CPathField(name, pos)
    PathIndex(index) => CPathIndex(lower_node(index))
    PathSubject(index) => CPathSubject(lower_node(index))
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
    NumberLit(value) => CNumberLit(Value::number(value))
    StringLit(value) => CStringLit(Value::string(value))
    Interpolated(pieces) => CInterpolated(pieces.map(lower_piece))
    VarRef(name) => CVarRef(name)
    SelfRef => CSelfRef
    IndexRef => CIndexRef
    PathRef => CPathRef
    Index(index) =>
      CCall(CalleeName("&get"), [{ name: None, value: lower_node(index), }])
    VectorLit(items) => CVectorLit(items.map(lower_node))
    MapLit(entries) =>
      CMapLit(
        entries.map(entry => {
          let (key, value) = entry
          (lower_node(key), lower_node(value))
        }),
      )
    FnLit(params, body) => CFnLit(lower_params(params), lower_node(body))
    Call(name, arguments) => CCall(CalleeName(name), lower_arguments(arguments))
    MethodCall(receiver, name, name_pos, arguments) =>
      CCall(
        CalleeMethod(name, name_pos, lower_node(receiver)),
        lower_arguments(arguments),
      )
    FieldAccess(receiver, name, name_pos) =>
      CField(lower_node(receiver), name, name_pos)
    With(receiver, body) => CWith(lower_node(receiver), lower_node(body))
    If(condition, then_branch, else_branch) =>
      CIf(
        lower_node(condition),
        lower_node(then_branch),
        else_branch.map(lower_node),
      )
    Block(statements) => CBlock(statements.map(lower_stmt))
    Unary(op, operand) => CUnary(op, lower_node(operand))
    Binary(op, left, right) => CBin(op, lower_node(left), lower_node(right))
    And(left, right) => CAnd(lower_node(left), lower_node(right))
    Or(left, right) => COr(lower_node(left), lower_node(right))
  }
}

///|
fn lower_piece(piece : StrPiece) -> CorePiece {
  match piece {
    StrText(text) => CText(text)
    StrHole(node) => CHole(lower_node(node))
  }
}

///|
fn lower_params(params : Array[Param]) -> Array[CoreParam] {
  params.map(param => {
    let default = param.default.map(lower_node)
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
