///|
/// Lowering from the syntax tree to the core IR.
///
/// The trees differ in three places. A call — `f(a)`, `f $ x` and `x.f(a)` are three
/// `Expr` spellings, because the parser has to tell a definition from a call and
/// place the receiver, and because they spell their arguments differently — always
/// means "call this value with these arguments", so each becomes one `CCall`.
/// A write under a dot is one `Binding`, kept as it is written, and becomes the
/// forms the language gives it: see `lower_path_form`. Statements become
/// expression forms: a name binding becomes `CLet`, a binding list `CPrepare` plus
/// sequential applications, and a discarded expression a nameless `CLet`, and a
/// block answers its last expression, an environment (`CEnvValue`), or the
/// subject after a write (`CSelfRef`). A whole top-level program lowers to the
/// same chain; its final answer is wrapped in a one-slot `CPrepare` around
/// `CEnvValue`, so the answer rides in the prepare slot and the frame the program
/// built is recorded.
fn lower_program(statements : Array[Stmt]) -> CoreNode {
  let pos = Position::new(1, 1)
  let count = statements.length()
  if count == 0 {
    return program_answer(nil_node(pos), pos)
  }
  let mut body = lower_program_tail(statements[count - 1], pos)
  let mut at = count - 1
  while at > 0 {
    at -= 1
    body = lower_statement_before(statements[at], body, pos)
  }
  body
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
/// The answer of a top-level binding that writes no subject: nil, unlike a
/// block's environment value.
fn nil_node(pos : Position) -> CoreNode {
  { core: CNilLit, pos, }
}

///|
/// Wrap a top-level program's final answer in a one-slot `CPrepare` whose body is
/// `CEnvValue`: the prepare slot carries the value `eval` answers with, and the
/// `CEnvValue` records the frame the program ended in.
fn program_answer(node : CoreNode, pos : Position) -> CoreNode {
  { core: CPrepare([node], { core: CEnvValue, pos, }), pos, }
}

///|
/// Whether one binding element writes the subject: `self = value`, an index
/// entry, or a write path whose base is not a plain value name. A name element
/// binds a name instead, the way a `$name = value` does.
fn binding_writes_subject(binding : Binding) -> Bool {
  match binding {
    BindName(_, _) => false
    BindSelf(_) | BindIndex(_, _) => true
    BindPath(base, _, _) =>
      match base.expr {
        VarRef(_) => false
        _ => true
      }
  }
}

///|
/// How many prepared slots one element of a binding list contributes: two for
/// an index entry (its index and its value), one for every other element.
fn binding_slots(binding : Binding) -> Int32 {
  match binding {
    BindName(_, _) | BindSelf(_) => 1
    BindIndex(_, _) => 2
    BindPath(base, _, _) =>
      match base.expr {
        Index(_) => 2
        _ => 1
      }
  }
}

///|
/// Lower one index entry around `body`: evaluate the index then the value into
/// a `CPrepare`, apply `&set` as a dot form, and restore an enclosing prepare's
/// slots before `body` runs. The value's `IndexRef` was lowered to the index
/// slot `-1`, which is the last slot while the value is evaluated.
fn wrap_index_binding(
  index : CoreNode,
  value : CoreNode,
  body : CoreNode,
  pos : Position,
) -> CoreNode {
  let index_slot = { core: CPrepared(-2), pos: index.pos, }
  let value_slot = { core: CPrepared(-1), pos: value.pos, }
  let set = {
    core: CCall("&set", [
      { name: None, value: index_slot, },
      { name: None, value: value_slot, },
    ]),
    pos: index.pos,
  }
  let applied = { core: CWith(set, [], body), pos: index.pos, }
  { core: CPrepare([index, value], applied), pos, }
}

///|
/// Lower a binding list followed by `body`: evaluate every right-hand side in
/// the current frame through `CPrepare`, then apply the bindings in order with
/// `CPrepared` slots. The slots live in the frame the body runs in, so a nested
/// binding list prepares its own frame without disturbing its caller. A single
/// name or subject binding needs no preparation list.
fn wrap_bindings(
  bindings : Array[Binding],
  body : CoreNode,
  pos : Position,
) -> CoreNode {
  let count = bindings.length()
  if count == 1 {
    return wrap_binding(bindings[0], body, pos)
  }
  let reversed : Array[CoreNode] = []
  let mut result = body
  let mut after = 0
  let mut at = count - 1
  while at >= 0 {
    let binding = bindings[at]
    match binding {
      BindName(name, value_node) => {
        let value = lower_node(value_node)
        reversed.push(value)
        if name != wildcard_param {
          let slot = { core: CPrepared(-(after + 1)), pos: value.pos, }
          result = { core: CLet(Some(name), slot, result), pos, }
        }
      }
      BindSelf(value_node) => {
        let value = lower_node(value_node)
        reversed.push(value)
        let slot = { core: CPrepared(-(after + 1)), pos: value.pos, }
        result = { core: CWith(slot, [], result), pos, }
      }
      BindIndex(index_node, value_node) => {
        let index = lower_node(index_node)
        let value = lower_node(value_node)
        reversed.push(value)
        reversed.push(index)
        let index_slot = { core: CPrepared(-(after + 2)), pos: index.pos, }
        let value_slot = { core: CPrepared(-(after + 1)), pos: value.pos, }
        let set = {
          core: CCall("&set", [
            { name: None, value: index_slot, },
            { name: None, value: value_slot, },
          ]),
          pos: index.pos,
        }
        result = { core: CWith(set, [], result), pos: index.pos, }
      }
      BindPath(base, steps, path_value) =>
        match base.expr {
          Index(index_node) => {
            let index = lower_node(index_node)
            let form = lower_path_form(base, steps, path_value, Some(index))
            reversed.push(form)
            reversed.push(index)
            let index_slot = { core: CPrepared(-(after + 2)), pos: index.pos, }
            let value_slot = { core: CPrepared(-(after + 1)), pos: form.pos, }
            let set = {
              core: CCall("&set", [
                { name: None, value: index_slot, },
                { name: None, value: value_slot, },
              ]),
              pos: index.pos,
            }
            result = { core: CWith(set, [], result), pos: index.pos, }
          }
          VarRef(name) => {
            let form = lower_path_form(base, steps, path_value, None)
            reversed.push(form)
            let slot = { core: CPrepared(-(after + 1)), pos: form.pos, }
            result = { core: CLet(Some(name), slot, result), pos, }
          }
          _ => {
            let form = lower_path_form(base, steps, path_value, None)
            reversed.push(form)
            let slot = { core: CPrepared(-(after + 1)), pos: form.pos, }
            result = { core: CWith(slot, [], result), pos, }
          }
        }
    }
    after += binding_slots(binding)
    at -= 1
  }
  { core: CPrepare(reversed.rev(), result), pos, }
}

///|
/// Lower a binding followed by `body`.
fn wrap_binding(binding : Binding, body : CoreNode, pos : Position) -> CoreNode {
  match binding {
    BindName(name, value_node) => {
      let value = lower_node(value_node)
      if name == wildcard_param {
        { core: CLet(None, value, body), pos, }
      } else {
        { core: CLet(Some(name), value, body), pos, }
      }
    }
    BindSelf(value_node) => {
      let value = lower_node(value_node)
      { core: CWith(value, [], body), pos, }
    }
    BindIndex(index_node, value_node) => {
      let index = lower_node(index_node)
      let value = lower_node(value_node)
      wrap_index_binding(index, value, body, pos)
    }
    BindPath(base, steps, path_value) =>
      match base.expr {
        Index(index_node) => {
          let index = lower_node(index_node)
          let form = lower_path_form(base, steps, path_value, Some(index))
          wrap_index_binding(index, form, body, pos)
        }
        VarRef(name) => {
          let form = lower_path_form(base, steps, path_value, None)
          { core: CLet(Some(name), form, body), pos, }
        }
        _ => {
          let form = lower_path_form(base, steps, path_value, None)
          { core: CWith(form, [], body), pos, }
        }
      }
  }
}

///|
/// Lower a binding that ends a block: its answer is the subject when the binding
/// writes the subject, and the environment it built otherwise.
fn lower_binding_tail(binding : Binding, pos : Position) -> CoreNode {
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
    Bind(binding) => lower_binding_tail(binding, pos)
    BindMany(bindings) => {
      let tail = if bindings.any(binding => binding_writes_subject(binding)) {
        self_ref_node(pos)
      } else {
        env_value_node(pos)
      }
      wrap_bindings(bindings, tail, pos)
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
    Bind(binding) => wrap_binding(binding, body, pos)
    BindMany(bindings) => wrap_bindings(bindings, body, pos)
    Eval(node) => { core: CLet(None, lower_node(node), body), pos: node.pos, }
    Print(position, node) =>
      { core: CLet(None, println_call(position, node), body), pos: position, }
    Continuation(params, call, rest) => {
      let call = continuation_call(params, call, rest)
      { core: CLet(None, call, body), pos: call.pos, }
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
/// The tail of a top-level program: its answer is recorded with the frame it
/// ran in, and a binding that writes no subject answers nil rather than its
/// environment.
fn lower_program_tail(statement : Stmt, pos : Position) -> CoreNode {
  match statement {
    Eval(node) => {
      let node = lower_node(node)
      program_answer(node, node.pos)
    }
    Print(position, node) => {
      let call = println_call(position, node)
      program_answer(call, call.pos)
    }
    Continuation(params, call, body) => {
      let node = continuation_call(params, call, body)
      program_answer(node, node.pos)
    }
    Bind(binding) => {
      let tail = if binding_writes_subject(binding) {
        self_ref_node(pos)
      } else {
        nil_node(pos)
      }
      wrap_binding(binding, program_answer(tail, pos), pos)
    }
    BindMany(bindings) => {
      let tail = if bindings.any(binding => binding_writes_subject(binding)) {
        self_ref_node(pos)
      } else {
        nil_node(pos)
      }
      wrap_bindings(bindings, program_answer(tail, pos), pos)
    }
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
  { core: CLet(Some(name), function, answer), pos, }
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
    // The parser writes `IndexRef` only inside an index entry's value, whose
    // index is the prepared slot just before the value.
    IndexRef => CPrepared(-1)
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
/// One write under a dot, lowered to the form the language gives it: the values
/// the statement writes are evaluated first — the index of each step, then the
/// value, or the values of the `.=` tail — and the levels are read inside the
/// blocks, each in the frame the one above it opened.
///
/// The outermost form carries those values; the forms below it wrote none of their
/// own, so they read the array it installed. A base that is one element of the
/// subject is written the way an index entry is, so the frame's own `get` and `set`
/// answer and the index that entry already evaluated is reused for the read.
fn lower_path_form(
  base : Node,
  steps : ArrayView[PathStep],
  value : PathValue,
  leading : CoreNode?,
) -> CoreNode {
  // The values the statement writes, in source order. The index of a leading
  // `[i]` is not one of them: the entry that writes it evaluates it itself.
  let values : Array[CoreNode] = []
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
  let receiver = if leading is Some(index) {
    {
      core: get_core({ core: CPrepared(-1), pos: index.pos, }),
      pos: index.pos,
    }
  } else {
    lower_node(base)
  }
  let last = steps.length() - 1
  let tail_pos = path_tail_pos(steps, last, receiver.pos)
  let mut tail = match value {
    PathWrite(written) => {
      let written = lower_node(written)
      values.push(written)
      let slot = { core: CPrepared(values.length() - 1), pos: written.pos, }
      path_step_tail(steps[last], prepared[last], slot, tail_pos)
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
      path_step_tail(steps[last], prepared[last], combined, tail_pos)
    }
    PathDotted(tail_node) => {
      let read = lower_tail(step_read(steps, prepared, last), tail_node, values)
      path_step_tail(steps[last], prepared[last], read, tail_pos)
    }
    PathDefine(function) =>
      match steps[last] {
        PathCall(name, _) => {
          let definition = lower_node(function)
          {
            core: CLet(Some(name), definition, env_value_node(tail_pos)),
            pos: tail_pos,
          }
        }
        _ => abort("only a call step defines a function field")
      }
  }
  // One block per step below the outermost: each writes the step it reached with
  // the form the next level opened as the value.
  let mut level = last
  while level > 0 {
    let at = step_read(steps, prepared, level - 1)
    let form = { core: CWith(at, [], tail), pos: at.pos, }
    let parent = level - 1
    tail = path_step_tail(
      steps[parent],
      prepared[parent],
      form,
      path_tail_pos(steps, parent, receiver.pos),
    )
    level -= 1
  }
  { core: CWith(receiver, values, tail), pos: receiver.pos, }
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
/// The position a path level's tail wrapper takes: the read that opens its
/// parent frame, or the receiver for the outermost level.
fn path_tail_pos(
  steps : ArrayView[PathStep],
  level : Int32,
  receiver_pos : Position,
) -> Position {
  if level == 0 {
    receiver_pos
  } else {
    match steps[level - 1] {
      PathField(_, pos) | PathCall(_, pos) => pos
      PathIndex(index) => index.pos
    }
  }
}

///|
/// Lower one path step's binding as the tail of the frame it runs in: a field
/// binds a name and answers the environment, an index entry writes the subject
/// and answers it.
fn path_step_tail(
  step : PathStep,
  prepared : Int32,
  value : CoreNode,
  pos : Position,
) -> CoreNode {
  match step {
    PathField(name, _) =>
      { core: CLet(Some(name), value, env_value_node(pos)), pos, }
    PathIndex(index) => {
      let index_node = { core: CPrepared(prepared), pos: index.pos, }
      wrap_index_binding(index_node, value, self_ref_node(pos), pos)
    }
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
