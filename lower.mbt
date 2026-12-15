///|
/// Lowering from the syntax tree to the core IR.
///
/// The trees differ in three places. A call — `f(a)`, `f $ x` and `x.f(a)` are three
/// `Expr` spellings, because the parser has to tell a definition from a call and
/// place the receiver, and because they spell their arguments differently — always
/// means "call this value with these arguments", so each becomes one `CCall`.
/// A write under a dot is one `Binding`, kept as it is written, and becomes the
/// forms the language gives it: see `lower_path`. Statements become expression
/// forms: a name binding becomes `CLet`, a binding list `CPrepare` plus sequential
/// applications, and a sequence `CSeq`, and a block answers its last expression,
/// an environment (`CEnvValue`), or the subject after a write (`CSelfRef`).
fn lower_program(statements : Array[Stmt]) -> Array[CoreItem] {
  statements.map(statement => {
    match statement {
      Bind(binding) => ItemBind(lower_binding(binding))
      BindMany(bindings) => ItemBindMany(bindings.map(lower_binding))
      Eval(node) => ItemExpr(lower_node(node))
      Continuation(params, call, body) =>
        ItemExpr(continuation_call(params, call, body))
      Print(position, node) => ItemExpr(println_call(position, node))
    }
  })
}

///|
/// The expression a `> expr` statement becomes.
fn println_call(position : Position, node : Node) -> CoreNode {
  {
    core: CCall("&println", [{ name: None, value: lower_node(node), }]),
    pos: position,
  }
}

///|
/// The empty prefix of a block, or a block that ends with a name binding: the
/// current frame as an environment value.
fn env_value_node(pos : Position) -> CoreNode {
  { core: CEnvValue, pos, }
}

///|
/// The value a `self = value` or `[i] = value` tail answers: the frame's subject.
fn self_ref_node(pos : Position) -> CoreNode {
  { core: CSelfRef, pos, }
}

///|
/// Replace every `CIndexRef` still belonging to this binding's value with the
/// prepared slot `-1`, which is the index value just appended by `CPrepare`.
fn rewrite_index_ref(node : CoreNode) -> CoreNode {
  match node.core {
    CIndexRef => { core: CPrepared(-1), pos: node.pos, }
    CInterpolated(pieces) => {
      let rewritten : Array[CorePiece] = pieces.map(piece => {
        match piece {
          CText(_) => piece
          CHole(hole) => CHole(rewrite_index_ref(hole))
        }
      })
      { core: CInterpolated(rewritten), pos: node.pos, }
    }
    CVectorLit(items) =>
      { core: CVectorLit(items.map(rewrite_index_ref)), pos: node.pos, }
    CMapLit(entries) => {
      let rewritten = entries.map(entry => {
        let (key, value) = entry
        (rewrite_index_ref(key), rewrite_index_ref(value))
      })
      { core: CMapLit(rewritten), pos: node.pos, }
    }
    CFnLit(params, body) => {
      let rewritten : Array[CoreParam] = params.map(param => {
        name: param.name,
        default: param.default.map(rewrite_index_ref),
      })
      { core: CFnLit(rewritten, rewrite_index_ref(body)), pos: node.pos, }
    }
    CCall(name, arguments) => {
      let rewritten = arguments.map(argument => {
        name: argument.name,
        value: rewrite_index_ref(argument.value),
      })
      { core: CCall(name, rewritten), pos: node.pos, }
    }
    CWith(receiver, values, body) =>
      {
        core: CWith(
          rewrite_index_ref(receiver),
          values.map(rewrite_index_ref),
          rewrite_index_ref(body),
        ),
        pos: node.pos,
      }
    CIf(condition, then_branch, else_branch) =>
      {
        core: CIf(
          rewrite_index_ref(condition),
          rewrite_index_ref(then_branch),
          else_branch.map(rewrite_index_ref),
        ),
        pos: node.pos,
      }
    CLet(name, value, body) =>
      {
        core: CLet(name, rewrite_index_ref(value), rewrite_index_ref(body)),
        pos: node.pos,
      }
    CPrepare(inputs, body) =>
      {
        core: CPrepare(inputs.map(rewrite_index_ref), rewrite_index_ref(body)),
        pos: node.pos,
      }
    CPrepareBody(body) =>
      { core: CPrepareBody(rewrite_index_ref(body)), pos: node.pos, }
    CSeq(first, second) =>
      {
        core: CSeq(rewrite_index_ref(first), rewrite_index_ref(second)),
        pos: node.pos,
      }
    CUnary(op, operand) =>
      { core: CUnary(op, rewrite_index_ref(operand)), pos: node.pos, }
    CBin(op, left, right) =>
      {
        core: CBin(op, rewrite_index_ref(left), rewrite_index_ref(right)),
        pos: node.pos,
      }
    CAnd(left, right) =>
      {
        core: CAnd(rewrite_index_ref(left), rewrite_index_ref(right)),
        pos: node.pos,
      }
    COr(left, right) =>
      {
        core: COr(rewrite_index_ref(left), rewrite_index_ref(right)),
        pos: node.pos,
      }
    _ => node
  }
}

///|
/// Lower a binding list followed by `body`: evaluate every right-hand side in
/// the current frame through `CPrepare`, then apply the bindings in order with
/// `CPrepared` slots, and restore the enclosing slots with `CPrepareBody` before
/// `body` runs. A single name or subject binding needs no preparation list.
fn wrap_bindings(
  bindings : Array[CoreBinding],
  body : CoreNode,
  pos : Position,
) -> CoreNode {
  let count = bindings.length()
  if count == 1 {
    match bindings[0] {
      CBNamed(name, value) => return { core: CLet(name, value, body), pos, }
      CBSelf(value) => return { core: CWith(value, [], body), pos, }
      CBIndex(_, _) => ()
    }
  }
  let starts : Array[Int32] = Array(capacity=count)
  let inputs : Array[CoreNode] = []
  let mut total = 0
  for binding in bindings {
    starts.push(total)
    match binding {
      CBNamed(_, value) | CBSelf(value) => {
        inputs.push(value)
        total += 1
      }
      CBIndex(index, value) => {
        inputs.push(index)
        inputs.push(rewrite_index_ref(value))
        total += 2
      }
    }
  }
  let mut result = { core: CPrepareBody(body), pos: body.pos, }
  let mut at = count - 1
  while at >= 0 {
    let binding = bindings[at]
    let start = starts[at]
    match binding {
      CBNamed(name, value) => {
        let slot = { core: CPrepared(start - total), pos: value.pos, }
        result = { core: CLet(name, slot, result), pos, }
      }
      CBSelf(value) => {
        let slot = { core: CPrepared(start - total), pos: value.pos, }
        result = { core: CWith(slot, [], result), pos, }
      }
      CBIndex(index, value) => {
        let index_slot = { core: CPrepared(start - total), pos: index.pos, }
        let value_slot = { core: CPrepared(start + 1 - total), pos: value.pos, }
        let set = {
          core: CCall("&set", [
            { name: None, value: index_slot, },
            { name: None, value: value_slot, },
          ]),
          pos: index.pos,
        }
        result = { core: CWith(set, [], result), pos: index.pos, }
      }
    }
    at -= 1
  }
  { core: CPrepare(inputs, result), pos, }
}

///|
/// Lower a binding followed by `body`.
fn wrap_binding(
  binding : CoreBinding,
  body : CoreNode,
  pos : Position,
) -> CoreNode {
  match binding {
    CBNamed(name, value) => { core: CLet(name, value, body), pos, }
    CBSelf(value) => { core: CWith(value, [], body), pos, }
    CBIndex(_, _) => wrap_bindings([binding], body, pos)
  }
}

///|
/// Lower a binding that ends a block: its answer is the subject when the binding
/// writes the subject, and the environment it built otherwise.
fn lower_binding_tail(binding : CoreBinding, pos : Position) -> CoreNode {
  let tail = if binding_writes_subject(binding) {
    self_ref_node(pos)
  } else {
    env_value_node(pos)
  }
  wrap_binding(binding, tail, pos)
}

///|
/// Lower a block's last statement to the expression that produces its answer.
fn lower_block_tail(statement : Stmt, pos : Position) -> CoreNode {
  match statement {
    Eval(node) => lower_node(node)
    Print(position, node) => println_call(position, node)
    Continuation(params, call, body) => continuation_call(params, call, body)
    Bind(binding) => lower_binding_tail(lower_binding(binding), pos)
    BindMany(bindings) => {
      let lowered = bindings.map(lower_binding)
      let tail = if lowered.any(binding => binding_writes_subject(binding)) {
        self_ref_node(pos)
      } else {
        env_value_node(pos)
      }
      wrap_bindings(lowered, tail, pos)
    }
  }
}

///|
/// Lower a statement that is followed by `body`.
fn lower_statement_before(
  statement : Stmt,
  body : CoreNode,
  pos : Position,
) -> CoreNode {
  match statement {
    Bind(binding) => wrap_binding(lower_binding(binding), body, pos)
    BindMany(bindings) => wrap_bindings(bindings.map(lower_binding), body, pos)
    Eval(node) => { core: CSeq(lower_node(node), body), pos: node.pos, }
    Print(position, node) =>
      { core: CSeq(println_call(position, node), body), pos: position, }
    Continuation(params, call, rest) => {
      let call = continuation_call(params, call, rest)
      { core: CSeq(call, body), pos: call.pos, }
    }
  }
}

///|
/// Lower a block as an expression: statements before the last wrap the
/// expression its last statement produces.
fn lower_block(statements : Array[Stmt], pos : Position) -> CoreNode {
  let count = statements.length()
  if count == 0 {
    return env_value_node(pos)
  }
  let mut body = lower_block_tail(statements[count - 1], pos)
  let mut index = count - 1
  while index > 0 {
    index -= 1
    body = lower_statement_before(statements[index], body, pos)
  }
  body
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
    // A loop and a block become expression chains, so they are lowered here,
    // where the position of the form is known.
    Loop(name, params, values, body) =>
      lower_loop(node.pos, name, params, values, body)
    Block(statements) => lower_block(statements, node.pos)
    expr => { core: lower_expr(expr), pos: node.pos, }
  }
}

///|
/// The expression a `=>` loop becomes: the definition of the function, and the
/// call that runs it with the values the parameters were written with. The name
/// and the call share the position of the form, so a diagnostic about either
/// points at it.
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
  let answer = { core: CWith(call, [], self_ref_node(pos)), pos, }
  { core: CLet(name, function, answer), pos, }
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
    Block(_) => abort("a block is lowered by lower_node")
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
    let body = lower_binding_tail(binding, at.pos)
    let form = { core: CWith(at, [], body), pos: at.pos, }
    binding = step_binding(steps[level - 1], prepared[level - 1], form)
    level -= 1
  }
  let body = lower_binding_tail(binding, receiver.pos)
  let form = { core: CWith(receiver, values, body), pos: receiver.pos, }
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
      { core: CWith(root, [], body), pos: root.pos, }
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
