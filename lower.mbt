///|
/// Lowering from the syntax tree to the core IR.
///
/// The trees differ in two places. A call — `f(a)`, `f $ x` and `x.f(a)` are three
/// `Expr` spellings, because the parser has to tell a definition from a call and
/// place the receiver, and because they spell their arguments differently — always
/// means "call this value with these arguments", so each becomes one `CCall`.
/// A write under a dot is one `Binding`, kept as it is written, and becomes the
/// forms the language gives it: see `lower_path`. A block expression statement
/// becomes `self = expr`, so its value threads as the subject; a program's
/// top-level expression statements stay values that only thread an env answer.
/// Every other node lowers one to one.
fn lower_program(statements : Array[Stmt]) -> Array[CoreStmt] {
  statements.map(lower_top_stmt)
}

///|
/// One top-level statement of a program, where an expression statement keeps its
/// value for the host instead of opening a subject binding.
fn lower_top_stmt(statement : Stmt) -> CoreStmt {
  match statement {
    Eval(node) => CEval(lower_node(node))
    Continuation(params, call, body) =>
      CEval(continuation_call(params, call, body))
    Bind(_) | BindMany(_) | Print(_, _) => lower_stmt(statement)
  }
}

///|
/// One statement of a block, where an expression statement threads its value as
/// the subject the way `self = expr` does.
fn lower_stmt(statement : Stmt) -> CoreStmt {
  match statement {
    Bind(binding) => CBind(lower_binding(binding))
    BindMany(bindings) => CBindMany(bindings.map(lower_binding))
    Eval(node) => CBind(CBSelf(lower_node(node)))
    Continuation(params, call, body) =>
      CBind(CBSelf(continuation_call(params, call, body)))
    Print(position, node) =>
      CEval({
        core: CCall("&println", [{ name: None, value: lower_node(node), }]),
        pos: position,
      })
  }
}

///|
/// One element of a binding statement, with its value lowered. The three targets
/// stay apart: a name is bound into the frame, the subject opens a frame on a
/// value, and an index entry is `self = set(i, value)` applied when its turn comes.
/// A write under a dot is the fourth: one element, lowered into the forms the
/// language gives a dot.
fn lower_binding(binding : Binding) -> CoreBinding {
  match binding {
    BindName(name, value) => CBNamed(name, lower_node(value))
    BindSelf(value) => CBSelf(lower_node(value))
    BindIndex(index, value) => CBIndex(lower_node(index), lower_node(value))
    BindPath(base, steps, value) => lower_path(base, steps, value)
  }
}

///|
fn lower_node(node : Node) -> CoreNode {
  match node.expr {
    // A loop becomes a block whose first statement defines the function, so it is
    // lowered here, where the position of the form is known.
    Loop(name, params, values, body) =>
      lower_loop(node.pos, name, params, values, body)
    expr => { core: lower_expr(expr), pos: node.pos, }
  }
}

///|
/// The block a `=>` loop becomes: the definition of the function, and the call
/// that runs it with the values the parameters were written with. The name and the
/// call share the position of the form, so a diagnostic about either points at it.
fn lower_loop(
  pos : Position,
  name : String,
  params : Array[Param],
  values : Array[Node],
  body : Node,
) -> CoreNode {
  let function = { core: CFnLit(lower_params(params), lower_node(body)), pos, }
  let arguments : Array[Arg[CoreNode]] = values.map(value => {
    name: None,
    value: lower_node(value),
  })
  let call = { core: CCall(name, arguments), pos, }
  { core: CBlock([CBind(CBNamed(name, function)), CBind(CBSelf(call))]), pos, }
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
    Index(index) => CCall("&get", [{ name: None, value: lower_node(index), }])
    VectorLit(items) => CVectorLit(items.map(lower_node))
    MapLit(entries) =>
      CMapLit(
        entries.map(entry => {
          let (key, value) = entry
          (lower_node(key), lower_node(value))
        }),
      )
    FnLit(params, body) => CFnLit(lower_params(params), lower_node(body))
    Call(name, arguments) => CCall(name, lower_arguments(arguments))
    Loop(_, _, _, _) => abort("a loop is lowered by lower_node")
    With(receiver, values, body) =>
      CWith(lower_node(receiver), values.map(lower_node), lower_node(body))
    Prepared(index) => CPrepared(index)
    PathRef => abort("a path read is lowered by the write it belongs to")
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

///|
/// One write under a dot, lowered to the forms the language gives it: the values
/// the statement writes are evaluated first — the index of each step, then the
/// value, or the values of the `.=` tail — and the levels are read inside the
/// blocks, each in the frame the one above it opened.
///
/// The outermost form carries those values; the forms below it wrote none of their
/// own, so they read the array it installed. A base that is one element of the
/// subject is written the way an index entry is, so the frame's own `get` and `set`
/// answer and the index that entry already evaluated is reused for the read.
fn lower_path(
  base : Node,
  steps : ArrayView[PathStep],
  value : PathValue,
) -> CoreBinding {
  // The values the statement writes, in source order. The index of a leading
  // `[i]` is not one of them: the entry that writes it evaluates it itself.
  let values : Array[CoreNode] = []
  let leading = match base.expr {
    Index(index) => Some(lower_node(index))
    _ => None
  }
  // Where each step's index sits in that array, so the read of a level and the
  // write that follows it share one evaluation.
  let prepared : Array[Int32] = Array(capacity=steps.length())
  for step in steps {
    match step {
      PathIndex(index) => {
        values.push(lower_node(index))
        prepared.push(values.length() - 1)
      }
      PathField(_, _) | PathCall(_, _) => prepared.push(-1)
    }
  }
  let last = steps.length() - 1
  let leaf = match value {
    PathWrite(written) => {
      let written = lower_node(written)
      values.push(written)
      step_binding(steps[last], prepared[last], {
        core: CPrepared(values.length() - 1),
        pos: written.pos,
      })
    }
    PathUpdate(operator, position, operand) => {
      let operand = lower_node(operand)
      values.push(operand)
      let combined = {
        core: CBin(operator, step_read(steps, prepared, last), {
          core: CPrepared(values.length() - 1),
          pos: operand.pos,
        }),
        pos: position,
      }
      step_binding(steps[last], prepared[last], combined)
    }
    PathDotted(tail) =>
      step_binding(
        steps[last],
        prepared[last],
        lower_tail(step_read(steps, prepared, last), tail, values),
      )
    PathDefine(function) =>
      match steps[last] {
        PathCall(name, _) => CBNamed(name, lower_node(function))
        _ => abort("only a call step defines a function field")
      }
  }
  let receiver = if leading is Some(index) {
    { core: get_core({ core: CIndexRef, pos: index.pos, }), pos: index.pos, }
  } else {
    lower_node(base)
  }
  // One block per step below the outermost: each writes the step it reached with
  // the form the next level opened as the value.
  let mut binding = leaf
  let mut level = last
  while level > 0 {
    let at = step_read(steps, prepared, level - 1)
    let block = { core: CBlock([CBind(binding)]), pos: at.pos, }
    let form = { core: CWith(at, [], block), pos: at.pos, }
    binding = step_binding(steps[level - 1], prepared[level - 1], form)
    level -= 1
  }
  let block = { core: CBlock([CBind(binding)]), pos: receiver.pos, }
  let form = { core: CWith(receiver, values, block), pos: receiver.pos, }
  if leading is Some(index) {
    CBIndex(index, form)
  } else if base.expr is VarRef(name) {
    CBNamed(name, form)
  } else {
    CBSelf(form)
  }
}

///|
/// The value a step reads in the frame below it: a name for a field, and `[i]`,
/// the plain `get` of the frame's subject, for an index — the index the statement
/// already evaluated, so nothing is evaluated twice.
fn step_read(
  steps : ArrayView[PathStep],
  prepared : Array[Int32],
  at : Int32,
) -> CoreNode {
  match steps[at] {
    PathField(name, pos) => { core: CVarRef(name), pos, }
    PathIndex(index) =>
      {
        core: get_core({ core: CPrepared(prepared[at]), pos: index.pos, }),
        pos: index.pos,
      }
    PathCall(_, _) => abort("a definition step has no value to read")
  }
}

///|
/// The element that writes one step with the value built for it.
fn step_binding(
  step : PathStep,
  prepared : Int32,
  value : CoreNode,
) -> CoreBinding {
  match step {
    PathField(name, _) => CBNamed(name, value)
    PathIndex(index) =>
      CBIndex({ core: CPrepared(prepared), pos: index.pos, }, value)
    PathCall(_, _) => abort("a definition step is a binding of its own")
  }
}

///|
/// Lower the tail of a `.=`: the dot forms it applies to the place the write
/// targets. Their own values are hoisted beside the statement, innermost form
/// first, which is the order the tail writes them in, so a form here keeps an
/// empty array and its block reads the statement's.
fn lower_tail(
  read : CoreNode,
  tail : Node,
  values : Array[CoreNode],
) -> CoreNode {
  match tail.expr {
    With(receiver, tail_values, body) => {
      let root = lower_tail(read, receiver, values)
      let first = values.length()
      for value in tail_values {
        values.push(lower_node(value))
      }
      let body = lower_tail_body(body, first)
      let block = { core: CBlock([CEval(body)]), pos: body.pos, }
      { core: CWith(root, [], block), pos: root.pos, }
    }
    PathRef => read
    _ => abort("a `.=` tail is a chain of dot forms")
  }
}

///|
/// The body of one form of a `.=` tail, with the values that form wrote moved
/// `offset` places along: the array it reads is the statement's, and its own
/// values were hoisted behind everything the tail wrote before it.
fn lower_tail_body(body : Node, offset : Int32) -> CoreNode {
  match body.expr {
    Call(name, arguments) =>
      {
        core: CCall(
          name,
          arguments.map(argument => {
            name: argument.name,
            value: lower_prepared(argument.value, offset),
          }),
        ),
        pos: body.pos,
      }
    Index(index) =>
      { core: get_core(lower_prepared(index, offset)), pos: body.pos, }
    _ => lower_node(body)
  }
}

///|
/// One element of a frame's subject: the plain `get` a bracket stands for, read in
/// the frame that wrote it.
fn get_core(index : CoreNode) -> CoreExpr {
  CCall("&get", [{ name: None, value: index, }])
}

///|
/// A read of one of the values a form wrote, in the array the statement installed.
fn lower_prepared(node : Node, offset : Int32) -> CoreNode {
  match node.expr {
    Prepared(index) => { core: CPrepared(index + offset), pos: node.pos, }
    _ => lower_node(node)
  }
}

///|
/// The `<-` statement's call: the rest of the block is its last argument, so
/// `$x, $y <- f(a); rest` is `f(a) { $x, $y -> rest }` — the call as written,
/// with one more argument. The statement keeps its three parts in the tree and the
/// sugar happens here, the way a write under a dot keeps its base and steps and
/// lowering builds the forms they stand for.
fn continuation_call(
  params : Array[Param],
  call : Node,
  body : Node,
) -> CoreNode {
  let lambda = { expr: FnLit(params, body), pos: body.pos, }
  lower_node(append_argument(call, { name: None, value: lambda, }))
}
