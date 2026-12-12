///|
/// Recursive-descent parser for Frost.
///
/// Expressions are parsed with the usual precedence ladder:
/// `||` < `&&` < equality < comparison < additive < multiplicative < unary <
/// call < primary. A block parses statements until `}`; the same statement
/// parser is used at the top level and inside blocks.
priv struct Parser {
  tokens : Array[Token]
  /// The source the tokens came from, so a label like `?(x + 1)` can quote the
  /// expression it holds.
  src : String
  mut pos : Int32
  /// Where the values written beside a dot go while a `.=` tail is parsed: the
  /// statement's own form evaluates them, because the tail runs in the block the
  /// statement opens and must not read its level before the values are ready.
  /// `None` outside such a tail, where each dot form owns its values.
  mut hoist : Array[Node]?
}

///|
fn Parser::current(self : Parser) -> Token {
  self.tokens[self.pos]
}

///|
/// The kind of the token after the current one. Nothing advances past the
/// trailing `Eof`, so a look-ahead from a token that is not that `Eof` always
/// has one to read — which is every caller.
fn Parser::next_kind(self : Parser) -> TokenKind {
  self.tokens[self.pos + 1].kind
}

///|
fn Parser::check(self : Parser, expected : TokenKind) -> Bool {
  self.current().kind.is_same(expected)
}

///|
/// Whether the token just consumed was `}`. A statement that ends with a
/// braced block may be followed directly by the next statement without a
/// semicolon.
fn Parser::ended_with_block(self : Parser) -> Bool {
  // A statement consumes at least one token, so the token before the current
  // one is always there.
  self.tokens[self.pos - 1].kind.is_same(RBrace)
}

///|
fn Parser::advance_token(self : Parser) -> Token {
  let token = self.current()
  if !token.kind.is_same(Eof) {
    self.pos += 1
  }
  token
}

///|
/// Consume one token, ignoring it.
fn Parser::advance(self : Parser) -> Unit {
  ignore(self.advance_token())
}

///|
fn Parser::error(self : Parser, message : String) -> FrostError {
  let token = self.current()
  syntax_at(token.position(), message)
}

///|
fn Parser::incomplete(self : Parser, message : String) -> FrostError {
  let token = self.current()
  IncompleteInput("line \{token.line}, column \{token.col}: \{message}")
}

///|
fn Parser::expect_token(
  self : Parser,
  expected : TokenKind,
  what : String,
) -> Token raise FrostError {
  if self.check(expected) {
    self.advance_token()
  } else if self.check(Eof) {
    raise self.incomplete("expected \{what}, found end of input")
  } else {
    raise self.error(
      "expected \{what}, found \{self.current().kind.describe()}",
    )
  }
}

///|
/// Consume an expected token, ignoring it.
fn Parser::expect(
  self : Parser,
  expected : TokenKind,
  what : String,
) -> Unit raise FrostError {
  ignore(self.expect_token(expected, what))
}

///|
/// Parse a whole program into top level statements. Top level bindings and
/// function definitions extend the interpreter's global environment for later
/// items and later `eval` calls.
fn parse_program(source : String) -> Array[Stmt] raise FrostError {
  let tokens = tokenize(source)
  let parser = { tokens, src: source, pos: 0, hoist: None, }
  let statements = []
  while !parser.check(Eof) {
    statements.push(parser.parse_statement())
    if parser.check(Semicolon) {
      parser.advance()
    } else if !parser.check(Eof) && !parser.ended_with_block() {
      raise parser.error("expected `;` between statements")
    }
  }
  statements
}

///|
/// A statement is a binding, a definition, an expression, or a binding list such
/// as `$a = 1, &f = ref, g($x) = $x`. A name says what it binds: `$a` holds a
/// value, `&f` holds a function, and the bare `g($x) = $x` form is sugar for
/// `&g = { $x -> $x }`. `self = value` binds no name and switches the subject,
/// and `[i] = value` is that same statement with `set(i, value)` as its value.
/// `$a += 1` is parsed as `$a = $a + 1`, and `$a .= rev` as `$a = $a.rev`. A path
/// under a value name, `self`, or a leading `[i]` takes the same forms —
/// `$e.$x = v`, `$e.[i] += v`, `$e.$x .= f` — and the definition sugar too:
/// `$e.f($x) = body` binds a lambda under `&f`. The same statement parser is
/// used at the top level and inside blocks; evaluation decides whether a binding
/// goes into the global environment or a block-local environment.
fn Parser::parse_statement(self : Parser) -> Stmt raise FrostError {
  let token = self.current()
  if token.kind is DollarName(name) {
    if binding_operator(self.next_kind()) is Some(op) {
      self.advance()
      let target = { expr: VarRef("$" + name), pos: token.position(), }
      let value = self.parse_binding_value(target, op)
      return self.parse_binding_tail(BindName("$" + name, value))
    }
  } else if token.kind is Self {
    if binding_operator(self.next_kind()) is Some(op) {
      self.advance()
      let target = { expr: SelfRef, pos: token.position(), }
      let value = self.parse_binding_value(target, op)
      return self.parse_binding_tail(BindSelf(value))
    }
  } else if token.kind is AmpName(name) && self.next_kind().is_same(Eq) {
    self.advance()
    let first = self.parse_function_name_binding("&" + name)
    return self.parse_binding_tail(first)
  }
  // A write under a dot starts like the expression it writes into, so it is read
  // as a path first. Anything else rewinds and takes the ordinary route.
  if self.starts_path_lhs() {
    let saved = self.pos
    if self.parse_path_statement() is Some(statement) {
      return statement
    }
    self.pos = saved
  }
  let expression = self.parse_expression()
  if expression.expr is Index(index) {
    if binding_operator(self.current().kind) is Some(op) {
      return self.parse_binding_tail(self.parse_index_binding(index, op))
    }
  }
  if self.current().kind is AugOp(op) {
    // Only a value name, `self`, an index or a path holds something to add to,
    // and every value is immutable, so a call result has nowhere to go.
    raise self.error(
      "`\{op.symbol()}=` takes a value name, a field or an index on the left, like `$x \{op.symbol()}= 1`",
    )
  }
  if self.current().kind is DotEq {
    raise self.error(
      "`.=` takes a value name, a field or an index on the left, like `$x .= rev`",
    )
  }
  if !self.check(Eq) {
    return Stmt::Eval(expression)
  }
  let first = self.parse_function_binding(expression)
  self.parse_binding_tail(first)
}

///|
/// What a binding writes after its name: `=` binds the value, `op=` binds the
/// name to `name op value`, and `.=` binds it to the value with the dot form
/// that follows applied to it. The statement reads it from the look-ahead, so the
/// binding parsers receive it instead of checking the token again.
priv enum BindingOperator {
  Assign
  Augmented(BinOp)
  Dotted
}

///|
fn binding_operator(kind : TokenKind) -> BindingOperator? {
  if kind.is_same(Eq) {
    Some(Assign)
  } else if kind is AugOp(operator) {
    Some(Augmented(operator))
  } else if kind.is_same(DotEq) {
    Some(Dotted)
  } else {
    None
  }
}

///|
/// The operator as a program writes it, for a diagnostic.
fn BindingOperator::spelling(self : BindingOperator) -> String {
  match self {
    Assign => "="
    Augmented(operator) => operator.symbol() + "="
    Dotted => ".="
  }
}

///|
/// Parse the value of a binding whose target the caller has already matched:
/// `= value`, `op= value` or `.= dot form`, with the operator it read from the
/// look-ahead. The target is the node the binding reads back — `$x` for a value
/// name, `self` for the subject — so the augmented form rebuilds as
/// `target = target op value` with one expression on the right, which keeps the
/// operator's precedence and points the binary node at the `op=`; the dotted form
/// applies the dot tail that was written to the same target, so `$x .= rev` is
/// `$x = $x.rev` for a name and `self .= rev` is `self = self.rev`.
fn Parser::parse_binding_value(
  self : Parser,
  target : Node,
  op : BindingOperator,
) -> Node raise FrostError {
  // The caller matched the `=`, `op=` or `.=` that is current now; an augmented
  // binding points its binary node at it.
  let op_pos = self.current().position()
  self.advance()
  match op {
    Assign => self.parse_expression()
    Augmented(operator) => {
      let value = self.parse_expression()
      { expr: Binary(operator, target, value), pos: op_pos, }
    }
    Dotted => {
      let tail = self.parse_dot_tail(target, "`.=`")
      self.parse_postfix(tail)
    }
  }
}

///|
/// Parse the value of `&f = value`, whose name the caller has already matched,
/// starting at the `=`. The value is checked to be a function when the binding
/// runs, so a `&` name never holds anything else.
fn Parser::parse_function_name_binding(
  self : Parser,
  name : String,
) -> Binding raise FrostError {
  self.advance()
  BindName(name, self.parse_expression())
}

///|
/// Continue a binding statement after its first element. Each `,` starts another
/// `$name = value`, `&name = reference`, `$name op= value`, `$name .= dot`,
/// `f(a) = expr`, `self = value` or `[i] = value` element, and a statement with
/// more than one becomes `BindMany`.
///
/// The elements mix freely and a name may appear more than once: every value is
/// evaluated in the frame the statement started in, and the elements are then
/// applied in the order they were written, so a later name shadows an earlier one
/// and a `self =` halfway through the list opens its frame from that point on.
fn Parser::parse_binding_tail(
  self : Parser,
  first : Binding,
) -> Stmt raise FrostError {
  let bindings = [first]
  while self.check(Comma) {
    self.advance()
    bindings.push(self.parse_binding_element())
  }
  if bindings.length() == 1 {
    Stmt::Bind(first)
  } else {
    Stmt::BindMany(bindings)
  }
}

///|
/// Parse one element of a binding list, after its `,` has been consumed. A `$name`
/// or `self` followed by a dot is a path write, which starts like an expression,
/// so it is handed to the expression form below.
fn Parser::parse_binding_element(self : Parser) -> Binding raise FrostError {
  let token = self.current()
  match token.kind {
    Eof => raise self.incomplete("expected another binding after `,`")
    Self =>
      if binding_operator(self.next_kind()) is Some(op) {
        self.advance()
        let target = { expr: SelfRef, pos: token.position(), }
        BindSelf(self.parse_binding_value(target, op))
      } else if self.next_kind().is_same(Dot) {
        self.parse_list_element(token)
      } else {
        raise self.error("`self` is bound with `self = expr`")
      }
    DollarName(name) =>
      if binding_operator(self.next_kind()) is Some(op) {
        self.advance()
        let target = { expr: VarRef("$" + name), pos: token.position(), }
        BindName("$" + name, self.parse_binding_value(target, op))
      } else if self.next_kind().is_same(Dot) {
        self.parse_list_element(token)
      } else {
        raise self.error("a value name is bound with `$x = expr`")
      }
    AmpName(name) =>
      if self.next_kind().is_same(Eq) {
        self.advance()
        self.parse_function_name_binding("&" + name)
      } else {
        raise self.error("a function name is bound with `&f = expr`")
      }
    _ => self.parse_list_element(token)
  }
}

///|
/// Parse a binding-list element that starts with an expression: an index entry
/// `[i] = value`, a path write such as `$e.$x = v`, or a definition that shares
/// its statement with other bindings, such as the `f($x) = $x` in
/// `f($x) = $x, $a = 1`.
fn Parser::parse_list_element(
  self : Parser,
  start : Token,
) -> Binding raise FrostError {
  if self.starts_path_lhs() {
    let saved = self.pos
    if self.parse_path_element() is Some(binding) {
      return binding
    }
    self.pos = saved
  }
  let expression = self.parse_expression()
  if expression.expr is Index(index) {
    if binding_operator(self.current().kind) is Some(op) {
      return self.parse_index_binding(index, op)
    }
  }
  if self.check(Eq) {
    return self.parse_function_binding(expression)
  }
  if self.check(DotEq) {
    raise self.error(
      "`.=` takes a value name, a field or an index on the left, like `$x .= rev`",
    )
  }
  raise syntax_at(start.position(), "expected a binding after `,`")
}

///|
/// One step of a left-hand side that writes under a dot: a name of the frame the
/// step reads, or one index of a vector or map. A call is the definition form and
/// is only ever the last step, where it names the function field.
priv enum WriteStep {
  WriteField(String, Position)
  WriteIndex(Node)
  WriteCall(String, Array[Arg[Node]], Position)
}

///|
/// A left-hand side that writes under a dot, read before its operator: the base
/// the statement rebinds — a value name or the subject — and the steps written
/// under it. `values` holds what those steps carry, the index of each index step,
/// in source order, which is the order the statement evaluates them in. `leading`
/// says the first step came from a bare `[i]`, which is one element of the subject
/// rather than a dot on it.
priv struct PathLhs {
  name : String?
  base_pos : Position
  leading : Bool
  steps : Array[WriteStep]
  values : Array[Node]
}

///|
/// A read of the value the enclosing dot form wrote at `index`.
fn prepared_node(index : Int32, pos : Position) -> Node {
  { expr: Prepared(index), pos, }
}

///|
/// Append one value the statement writes and answer the read of it.
fn PathLhs::prepare(self : PathLhs, node : Node) -> Node {
  self.values.push(node)
  prepared_node(self.values.length() - 1, node.pos)
}

///|
/// Place one value a dot form writes beside its receiver. Outside a `.=` tail the
/// form being built owns it; inside one, the statement's form owns it, because the
/// tail runs in the block the statement opens.
fn Parser::take_value(self : Parser, values : Array[Node], node : Node) -> Node {
  let owner = if self.hoist is Some(shared) { shared } else { values }
  owner.push(node)
  prepared_node(owner.length() - 1, node.pos)
}

///|
/// What a write under a dot rebinds: the block that writes the innermost step,
/// then one block per step above it, each reading the level it writes in the frame
/// the one below it opened. Only the outermost block carries the values the
/// statement evaluated; the ones below it wrote none and read that array.
fn path_value(
  base : Node,
  values : Array[Node],
  steps : ArrayView[WriteStep],
  leaf : Binding,
) -> Node {
  let mut binding = leaf
  let mut index = steps.length() - 1
  while index >= 0 {
    let receiver = if index == 0 { base } else { read_step(steps[index - 1]) }
    let step_values = if index == 0 { values } else { [] }
    let block = { expr: Block([Bind(binding)]), pos: receiver.pos, }
    let form = { expr: With(receiver, step_values, block), pos: receiver.pos, }
    if index == 0 {
      return form
    }
    binding = write_binding(steps[index - 1], form)
    index -= 1
  }
  // A definition whose only step is the call still needs its block.
  let block = { expr: Block([Bind(binding)]), pos: base.pos, }
  { expr: With(base, values, block), pos: base.pos, }
}

///|
/// The value a step reads in the frame below it: a name for a field, and `[i]`,
/// the plain `get` of the frame's subject, for an index.
fn read_step(step : WriteStep) -> Node {
  match step {
    WriteField(name, pos) => { expr: VarRef(name), pos, }
    WriteIndex(index) => { expr: Index(index), pos: index.pos, }
    WriteCall(_, _, _) => abort("a definition step has no value to read")
  }
}

///|
/// The element that writes one step with the value built for it.
fn write_binding(step : WriteStep, value : Node) -> Binding {
  match step {
    WriteField(name, _) => BindName(name, value)
    WriteIndex(index) => BindIndex(index, value)
    WriteCall(_, _, _) => abort("a definition step is a binding of its own")
  }
}

///|
/// Parse a write under a dot whose left-hand side the caller has already matched:
/// the steps, then `= value`, `op= value` or `.= tail`.
///
/// Every value the statement writes is evaluated in the frame the statement
/// started in, in source order: the index of each step first, then the value or
/// the values of the `.=` tail. They travel in the statement's own array, which
/// the block reads through `Prepared`, and the block reads the levels of the path
/// inside itself, so `$e.$missing.[f()] = g()` runs `f` and `g` before it fails.
///
/// The statement is `base = base.{ ... }`: a block that writes the outermost step
/// in the frame the base opens, and one nested block per step below it. So
/// `$e.$x = v` is `$e = $e.{ $x = v }`, and `$e.$x += v` reads `$x` inside that
/// block. A call step is the definition form: `$e.f($x) = body` is
/// `$e = $e.{ &f = { $x -> body } }`, and the body is a lambda, never a value the
/// statement evaluates.
fn Parser::parse_path_binding(
  self : Parser,
  lhs : PathLhs,
  op : BindingOperator,
) -> Binding raise FrostError {
  let op_pos = self.current().position()
  let steps = lhs.steps
  let last = steps[steps.length() - 1]
  let leaf = match last {
    WriteCall(name, arguments, name_pos) => {
      if !(op is Assign) {
        raise syntax_at(
          op_pos,
          "`\{op.spelling()}` cannot write a definition; a function field is defined with `=`",
        )
      }
      let params = self.parse_parameters(arguments)
      self.advance()
      let body = self.parse_expression()
      BindName(name, { expr: FnLit(params, body), pos: name_pos, })
    }
    WriteField(name, name_pos) => {
      if name.has_prefix("&") && !(op is Assign) {
        raise syntax_at(
          name_pos,
          "`\{op.spelling()}` cannot combine a function field; `\{name}` is defined with `=`",
        )
      }
      write_binding(last, self.parse_dot_write_value(lhs, op, last))
    }
    WriteIndex(_) =>
      write_binding(last, self.parse_dot_write_value(lhs, op, last))
  }
  let body_steps : ArrayView[WriteStep] = match last {
    WriteCall(_, _, _) => steps[:steps.length() - 1]
    _ => steps[:]
  }
  if lhs.leading {
    // A bare `[i]` is one element of the subject, not a dot on it: writing it is
    // the index entry `[i] = ...`, applied in the frame the statement started in,
    // so the frame's own `get` and `set` answer — exactly as they do for `[i]`
    // alone. The level below it reuses the index the entry already evaluated.
    let index = lhs.values[0]
    let entry = { expr: IndexRef, pos: index.pos, }
    let values : Array[Node] = [entry]
    for position in 1..<lhs.values.length() {
      values.push(lhs.values[position])
    }
    let receiver = { expr: Index(entry), pos: index.pos, }
    let form = path_value(receiver, values, body_steps[1:], leaf)
    return BindIndex(index, form)
  }
  let base = if lhs.name is Some(name) {
    { expr: VarRef(name), pos: lhs.base_pos, }
  } else {
    { expr: SelfRef, pos: lhs.base_pos, }
  }
  let form = path_value(base, lhs.values, body_steps, leaf)
  if lhs.name is Some(name) {
    BindName(name, form)
  } else {
    BindSelf(form)
  }
}

///|
/// Parse what a path write that is not a definition writes after its operator:
/// the value, the operand of `op=`, or the `.=` tail applied to the level it
/// writes.
fn Parser::parse_dot_write_value(
  self : Parser,
  lhs : PathLhs,
  op : BindingOperator,
  last : WriteStep,
) -> Node raise FrostError {
  let op_pos = self.current().position()
  match op {
    Assign => {
      self.advance()
      let written = self.parse_expression()
      lhs.prepare(written)
    }
    Augmented(operator) => {
      self.advance()
      let written = self.parse_expression()
      let value = lhs.prepare(written)
      { expr: Binary(operator, read_step(last), value), pos: op_pos, }
    }
    Dotted => {
      self.advance()
      let saved = self.hoist
      self.hoist = Some(lhs.values)
      let tail = self.parse_dot_tail(read_step(last), "`.=`")
      self.hoist = saved
      self.parse_postfix(tail)
    }
  }
}

///|
/// Whether a statement starts like a write under a dot: a value name or `self`
/// followed by a dot, a leading `[i]`, or a parenthesized base.
fn Parser::starts_path_lhs(self : Parser) -> Bool {
  match self.current().kind {
    DollarName(_) | Self => self.next_kind().is_same(Dot)
    LBracket | LParen => true
    _ => false
  }
}

///|
/// Continue a statement as a write under a dot, or answer `None` so the caller can
/// rewind and read it as an expression.
fn Parser::parse_path_statement(self : Parser) -> Stmt? raise FrostError {
  guard self.parse_path_lhs() is Some(lhs) else { return None }
  guard binding_operator(self.current().kind) is Some(op) else { return None }
  Some(self.parse_binding_tail(self.parse_path_binding(lhs, op)))
}

///|
/// One element of a binding list that writes under a dot.
fn Parser::parse_path_element(self : Parser) -> Binding? raise FrostError {
  guard self.parse_path_lhs() is Some(lhs) else { return None }
  guard binding_operator(self.current().kind) is Some(op) else { return None }
  Some(self.parse_path_binding(lhs, op))
}

///|
/// Read the left-hand side of a write under a dot: the base, then the steps after
/// it. A leading `[i]` is one element of the subject, so it becomes the first step
/// and the base is `self`; the base of every other path is the value name itself.
/// A shape that is not a path, a block after the dot or a call with steps above
/// it, answers `None` and leaves the caller to read an expression.
fn Parser::parse_path_lhs(self : Parser) -> PathLhs? raise FrostError {
  let base_pos = self.current().position()
  let base = match self.current().kind {
    DollarName(_) | Self | LBracket | LParen => self.parse_primary()
    _ => return None
  }
  let mut name : String? = None
  let mut leading = false
  let steps : Array[WriteStep] = []
  let values : Array[Node] = []
  match base.expr {
    VarRef(found) =>
      if found.has_prefix("$") {
        name = Some(found)
      } else {
        return None
      }
    SelfRef => ()
    Index(index) => {
      values.push(index)
      steps.push(WriteIndex(prepared_node(0, index.pos)))
      leading = true
    }
    _ => return None
  }
  let mut saw_dot = false
  let mut done = false
  while !done && self.check(Dot) {
    match self.tokens[self.pos + 1].kind {
      DollarName(_) | AmpName(_) | LBracket | Ident(_) => ()
      _ => return None
    }
    self.advance()
    saw_dot = true
    let step = self.current()
    match step.kind {
      DollarName(found) => {
        self.advance()
        steps.push(WriteField("$" + found, step.position()))
      }
      AmpName(found) => {
        self.advance()
        steps.push(WriteField("&" + found, step.position()))
      }
      LBracket => {
        let index = self.parse_bracket_index()
        values.push(index)
        steps.push(WriteIndex(prepared_node(values.length() - 1, index.pos)))
      }
      Ident(found) => {
        self.advance()
        let arguments = if self.check(LParen) {
          self.parse_arguments()
        } else {
          []
        }
        steps.push(WriteCall("&" + found, arguments, step.position()))
        done = true
      }
      _ => return None
    }
  }
  if !saw_dot {
    return None
  }
  Some({ name, base_pos, leading, steps, values, })
}

///|
/// The element an index entry's sugar reads: `get` of the entry's own index. The
/// index itself is written once — `IndexRef` supplies the value the entry already
/// evaluated — so `[i] += v` evaluates `i` once for both the read and the `set`.
fn index_element(index : Node) -> Node {
  {
    expr: Call("&get", [
      { name: None, value: { expr: IndexRef, pos: index.pos, }, },
    ]),
    pos: index.pos,
  }
}

///|
/// Parse the value of an index entry whose `[i]` the caller has already parsed,
/// starting at its `=`, `op=` or `.=`.
///
/// The entry is `self = set(i, value)`, applied when its turn comes rather than
/// while the values are read, which is what lets the entries of one statement
/// compose. The sugar forms rewrite the value: `[i] += v` is `[i] = [i] + v` and
/// `[i] .= f` is `[i] = [i].f`, where the `[i]` on the right is `get` of the entry's
/// own index — so the read is part of the value, sees the subject the statement
/// started with, and costs no second evaluation of the index.
fn Parser::parse_index_binding(
  self : Parser,
  index : Node,
  op : BindingOperator,
) -> Binding raise FrostError {
  let op_pos = self.current().position()
  self.advance()
  let value = match op {
    Assign => self.parse_expression()
    Augmented(operator) => {
      let operand = self.parse_expression()
      { expr: Binary(operator, index_element(index), operand), pos: op_pos, }
    }
    Dotted => {
      let tail = self.parse_dot_tail(index_element(index), "`.=`")
      self.parse_postfix(tail)
    }
  }
  BindIndex(index, value)
}

///|
/// Parse `f($x, $y) = expr`, whose `f(...)` part is already parsed and whose `=`
/// has not been consumed. The definition binds the function name `&f`; a
/// definition with no parameters is written `f = expr`.
fn Parser::parse_function_binding(
  self : Parser,
  expression : Node,
) -> Binding raise FrostError {
  guard expression.expr is Call(name, arguments) else {
    raise self.error("a definition is `f(params) = expr` with a simple name")
  }
  let value = self.parse_definition_value(arguments, expression.pos)
  BindName(name, value)
}

///|
/// Turn the arguments of a parsed `f(...)` into parameters. `$x` is a value
/// parameter and `&g` a function parameter; a named argument gives that parameter
/// a default, and the definition form `f($x) = ...` gives `&f` one too.
fn Parser::parse_parameters(
  self : Parser,
  arguments : Array[Arg[Node]],
) -> Array[Param] raise FrostError {
  let params : Array[Param] = []
  for argument in arguments {
    let (name, default) = if argument.name is Some(name) {
      (name, Some(argument.value))
    } else {
      match argument.value.expr {
        VarRef(name) => (name, None)
        _ =>
          raise self.error(
            "function parameters are names: `$x`, or `&g` for a function",
          )
      }
    }
    self.add_parameter(params, name, default)
  }
  params
}

///|
/// Append one parameter, rejecting a name that already appears. Defaults may
/// appear anywhere in the list; a positional argument still fills parameters
/// from the left, and a default only applies to a parameter nobody supplied.
fn Parser::add_parameter(
  self : Parser,
  params : Array[Param],
  name : String,
  default : Node?,
) -> Unit raise FrostError {
  if params.any(param => param.name == name) {
    raise self.error("duplicate parameter `\{name}`")
  }
  params.push({ name, default, })
}

///|
/// Whether the tokens after `{` form a lambda parameter list: an `->` at depth
/// zero before any `;` or the closing `}`. Defaults may hold nested blocks, so
/// parentheses, brackets and braces are counted.
fn Parser::looks_like_lambda(self : Parser) -> Bool {
  let mut depth = 0
  for token in self.tokens[self.pos:] {
    match token.kind {
      Arrow => if depth == 0 { return true }
      LParen | LBracket | LBrace | HashBrace | AtBrace => depth += 1
      RParen | RBracket | RBrace =>
        if depth == 0 {
          return false
        } else {
          depth -= 1
        }
      Semicolon => if depth == 0 { return false }
      Eof => return false
      _ => ()
    }
  }
  false
}

///|
/// Parse a lambda parameter list: `$x (= default)? (, ...)* ->`. A parameter is a
/// value name `$x` or a function name `&g`; a default follows an `=`.
fn Parser::parse_lambda_params(self : Parser) -> Array[Param] raise FrostError {
  let params : Array[Param] = []
  if self.check(Arrow) {
    self.advance()
    return params
  }
  while true {
    let token = self.current()
    let name = match token.kind {
      DollarName(name) => "$" + name
      AmpName(name) => "&" + name
      _ =>
        raise self.error(
          "expected a lambda parameter like `$x` or `&g`, found \{token.kind.describe()}",
        )
    }
    self.advance()
    let default = if self.check(Eq) {
      self.advance()
      Some(self.parse_expression())
    } else {
      None
    }
    self.add_parameter(params, name, default)
    if self.check(Comma) {
      self.advance()
    } else {
      break
    }
  }
  self.expect(Arrow, "`->` after lambda parameters")
  params
}

///|
fn Parser::parse_block_body(
  self : Parser,
  start : Token,
) -> Node raise FrostError {
  let statements = []
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed block; expected `}`")
    }
    statements.push(self.parse_statement())
    if self.check(Semicolon) {
      self.advance()
    } else if !self.check(RBrace) && !self.ended_with_block() {
      if self.check(Eof) {
        raise self.incomplete("unclosed block; expected `}`")
      }
      raise self.error("expected `;` or `}` after statement")
    }
  }
  self.expect(RBrace, "`}`")
  { expr: Block(statements), pos: start.position(), }
}

///|
/// A block is either an ordinary block expression or, when it starts with a
/// lambda parameter list followed by `->`, a function value.
fn Parser::parse_block(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(LBrace, "`{`")
  if self.looks_like_lambda() {
    let params = self.parse_lambda_params()
    let body = self.parse_block_body(start)
    return { expr: FnLit(params, body), pos: start.position(), }
  }
  self.parse_block_body(start)
}

///|
fn Parser::parse_expression(self : Parser) -> Node raise FrostError {
  self.parse_dollar()
}

///|
/// `f $ x` applies a name call to everything on its right: `$` binds loosest and
/// is right associative, so `f $ g $ x` is `f(g(x))`. When the left side is
/// already a name call, the argument is appended instead, so `f(a) $ b` means
/// `f(a, b)`. Only a name call can be applied: `(expr) $ x` has no name to call.
fn Parser::parse_dollar(self : Parser) -> Node raise FrostError {
  let left = self.parse_or()
  if self.check(Dollar) {
    let token = self.advance_token()
    let right = self.parse_dollar()
    let argument : Arg[Node] = { name: None, value: right, }
    match left.expr {
      Call(name, arguments) => {
        arguments.push(argument)
        return { expr: Call(name, arguments), pos: left.pos, }
      }
      With(receiver, values, body) =>
        match body.expr {
          Call(name, arguments) => {
            let value = self.take_value(values, argument.value)
            arguments.push({ name: argument.name, value, })
            return {
              expr: With(receiver, values, {
                expr: Call(name, arguments),
                pos: body.pos,
              }),
              pos: left.pos,
            }
          }
          _ =>
            raise syntax_at(
              token.position(),
              "`$` applies a name call, like `f $ x`; give the function a name first",
            )
        }
      _ =>
        raise syntax_at(
          token.position(),
          "`$` applies a name call, like `f $ x`; give the function a name first",
        )
    }
  }
  left
}

///|
fn Parser::parse_or(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_and()
  while self.check(OrOr) {
    let token = self.advance_token()
    let right = self.parse_and()
    left = { expr: Or(left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_and(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_equality()
  while self.check(AndAnd) {
    let token = self.advance_token()
    let right = self.parse_equality()
    left = { expr: And(left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_equality(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_comparison()
  while self.check(EqEq) || self.check(NotEq) {
    let token = self.advance_token()
    let op = if token.kind.is_same(EqEq) { BinOp::Eq } else { Ne }
    let right = self.parse_comparison()
    left = { expr: Binary(op, left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_comparison(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_sum()
  while self.check(Lt) || self.check(Le) || self.check(Gt) || self.check(Ge) {
    let token = self.advance_token()
    // The loop condition has already chosen a comparison, so `Ge` is the only
    // operator left.
    let op = match token.kind {
      Lt => BinOp::Lt
      Le => BinOp::Le
      Gt => BinOp::Gt
      _ => BinOp::Ge
    }
    let right = self.parse_sum()
    left = { expr: Binary(op, left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_sum(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_product()
  while self.check(Plus) || self.check(Minus) {
    let token = self.advance_token()
    let op = if token.kind.is_same(Plus) { Add } else { Sub }
    let right = self.parse_product()
    left = { expr: Binary(op, left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_product(self : Parser) -> Node raise FrostError {
  let mut left = self.parse_unary()
  while self.check(Star) || self.check(Slash) || self.check(Percent) {
    let token = self.advance_token()
    let op = match token.kind {
      Star => BinOp::Mul
      Slash => BinOp::Div
      _ => BinOp::Mod
    }
    let right = self.parse_unary()
    left = { expr: Binary(op, left, right), pos: token.position(), }
  }
  left
}

///|
fn Parser::parse_unary(self : Parser) -> Node raise FrostError {
  let token = self.current()
  if self.check(Minus) {
    self.advance()
    let operand = self.parse_unary()
    { expr: Unary(Neg, operand), pos: token.position(), }
  } else if self.check(Bang) {
    self.advance()
    let operand = self.parse_unary()
    { expr: Unary(Not, operand), pos: token.position(), }
  } else {
    self.parse_call()
  }
}

///|
/// Turn a block into a lambda. A plain block gets zero parameters; a block
/// already parsed as a parameterized lambda is returned as-is.
fn lambda_from_block(node : Node) -> Node {
  match node.expr {
    Block(_) => { expr: FnLit([], node), pos: node.pos, }
    _ => node
  }
}

///|
/// Parse the postfix operations of an expression in one loop: dot forms and
/// trailing lambdas. A call itself is only ever built from a name, so an
/// argument list here means an expression is being called and is an error.
fn Parser::parse_postfix(
  self : Parser,
  expression : Node,
) -> Node raise FrostError {
  let mut expression = expression
  while true {
    if self.check(LParen) {
      raise self.error(
        "cannot call an expression; give it a name, like `&h = ...`, and call `h`",
      )
    } else if self.check(Dot) {
      expression = self.parse_method_call(expression)
    } else if self.check(LBrace) {
      if self.parse_trailing_lambda(expression) is Some(next) {
        expression = next
      } else {
        break
      }
    } else {
      break
    }
  }
  expression
}

///|
fn Parser::parse_call(self : Parser) -> Node raise FrostError {
  self.parse_postfix(self.parse_primary())
}

///|
/// Append the block that follows a call as its last argument, or `None` when the
/// expression cannot take one. A block with `->` parameters stays a
/// parameterized lambda, a plain block becomes a zero-argument lambda.
///
/// Only a name call and a dot call take one, and the decision comes from the
/// expression alone, before the block is parsed: that is what keeps `f { ... }`
/// and `f(a) { ... }` unambiguous without turning an arbitrary expression followed
/// by a block into a call. A dot call hoists the block beside the arguments it
/// already wrote, so it stays one of the values the form evaluates first.
fn Parser::parse_trailing_lambda(
  self : Parser,
  expression : Node,
) -> Node? raise FrostError {
  match expression.expr {
    Call(name, arguments) => {
      arguments.push({ name: None, value: self.parse_trailing_block(), })
      Some({ expr: Call(name, arguments), pos: expression.pos, })
    }
    With(receiver, values, body) =>
      match body.expr {
        Call(name, arguments) => {
          let block = self.parse_trailing_block()
          let value = self.take_value(values, block)
          arguments.push({ name: None, value, })
          Some({
            expr: With(receiver, values, {
              expr: Call(name, arguments),
              pos: body.pos,
            }),
            pos: expression.pos,
          })
        }
        _ => None
      }
    _ => None
  }
}

///|
/// The lambda a trailing block becomes: a plain block is a zero-argument one.
fn Parser::parse_trailing_block(self : Parser) -> Node raise FrostError {
  lambda_from_block(self.parse_block())
}

///|
/// What a `.` introduces, with the receiver it applies to and the dot itself
/// already consumed. Every spelling is the same form: a receiver, the values
/// written beside it, and the block to run in the frame the receiver opens. `.=`
/// reads the same tail from the same place, which is what makes `$x .= rev`
/// exactly `$x = $x.rev`.
///
/// * `receiver.name(arguments)` is `receiver.{ name(values) }`: the arguments are
///   evaluated in the frame the dot is written in, then the body calls `&name` in
///   the frame the receiver opens. A block that follows becomes the last argument,
///   which is what makes `xs.map { $x -> $x * 2 }` work.
/// * `receiver.name` without parentheses is the same call with no arguments,
///   which is how `xs.rev` and `"a".upper` are written.
/// * `receiver.$x` reads the value name `$x` in that frame and `receiver.&f` the
///   function name `&f`; a name the receiver does not bring falls back to the
///   names beside the frame, and a name nowhere is `undefined name`.
/// * `receiver.[expr]` reads one element: `receiver.{ [value] }`, the plain `get`
///   of the frame's subject.
/// * `receiver.{ statements }` is the body itself.
fn Parser::parse_dot_tail(
  self : Parser,
  receiver : Node,
  what : String,
) -> Node raise FrostError {
  let token = self.current()
  let values : Array[Node] = []
  let body = match token.kind {
    LBracket => {
      let bracket = self.expect_token(LBracket, "`[`")
      let index = self.parse_expression()
      self.expect(RBracket, "`]` after an index")
      let value = self.take_value(values, index)
      { expr: Index(value), pos: bracket.position(), }
    }
    LBrace => {
      let body = self.parse_block()
      if body.expr is FnLit(_, _) {
        raise syntax_at(
          token.position(),
          "a `.{ }` body is a block, not a lambda; drop the `->`",
        )
      }
      body
    }
    DollarName(name) => {
      self.advance()
      { expr: VarRef("$" + name), pos: token.position(), }
    }
    AmpName(name) => {
      self.advance()
      { expr: VarRef("&" + name), pos: token.position(), }
    }
    Ident(name) => {
      self.advance()
      let arguments = if self.check(LParen) {
        self.parse_arguments()
      } else {
        []
      }
      let prepared = arguments.map(argument => {
        let value = self.take_value(values, argument.value)
        { name: argument.name, value, }
      })
      { expr: Call("&" + name, prepared), pos: token.position(), }
    }
    Eof => raise self.incomplete("expected a name after \{what}")
    _ =>
      raise self.error(
        "expected a name after \{what}, found \{token.kind.describe()}",
      )
  }
  { expr: With(receiver, values, body), pos: receiver.pos, }
}

///|
/// A dot after an expression: consume it and parse what it introduces.
fn Parser::parse_method_call(
  self : Parser,
  receiver : Node,
) -> Node raise FrostError {
  self.advance()
  self.parse_dot_tail(receiver, "`.`")
}

///|
/// One call argument. A binding stands where an argument goes: `$x = 1` is a
/// named value argument, `&f = expr` a named function one, and the definition
/// form `f($x) = $x` passes `&f` with the meaning it has as a statement. A block
/// argument is an ordinary value — `f({ 41 + 1 })` passes `42` — because only a
/// trailing block becomes a zero-argument lambda.
fn Parser::parse_argument(self : Parser) -> Arg[Node] raise FrostError {
  let token = self.current()
  if self.next_kind().is_same(Eq) {
    // A name followed by `=` is a named argument; the sigil says which kind.
    if token.kind is DollarName(name) {
      self.advance()
      return self.parse_named_argument("$" + name)
    }
    if token.kind is AmpName(name) {
      self.advance()
      return self.parse_named_argument("&" + name)
    }
  }
  let value = self.parse_expression()
  if !self.check(Eq) {
    return { name: None, value, }
  }
  guard definition_callee(value) is Some((name, arguments)) else {
    raise self.error(
      "`=` in an argument list takes a name or `f(x)` on the left",
    )
  }
  let function = self.parse_definition_value(arguments, value.pos)
  { name: Some(name), value: function, }
}

///|
/// Parse the value of a named argument whose name the caller has already
/// matched: `$x = value` or `&f = value`, starting at the `=`.
fn Parser::parse_named_argument(
  self : Parser,
  name : String,
) -> Arg[Node] raise FrostError {
  self.advance()
  { name: Some(name), value: self.parse_expression(), }
}

///|
/// The `f($x)` a definition is written with, when the parsed left-hand side has
/// that shape.
fn definition_callee(expression : Node) -> (String, Array[Arg[Node]])? {
  match expression.expr {
    Call(name, arguments) => Some((name, arguments))
    _ => None
  }
}

///|
/// Parse what follows the `=` of a definition: the parameters already parsed as
/// call arguments, then the body. `f = expr` wraps the body in a zero-parameter
/// function, so `f = { $x -> ... }` is a function that returns a lambda; the
/// lambda itself is bound with `&f = { ... }`.
fn Parser::parse_definition_value(
  self : Parser,
  arguments : Array[Arg[Node]],
  position : Position,
) -> Node raise FrostError {
  let params = self.parse_parameters(arguments)
  self.advance()
  let body = self.parse_expression()
  { expr: FnLit(params, body), pos: position, }
}

///|
fn Parser::parse_arguments(self : Parser) -> Array[Arg[Node]] raise FrostError {
  self.expect(LParen, "`(`")
  if self.check(RParen) {
    raise self.error(
      "`()` is not allowed: write `f` to call with no arguments, or `f = expr` to define one",
    )
  }
  let arguments : Array[Arg[Node]] = []
  while !self.check(RParen) {
    if self.check(Eof) {
      raise self.incomplete("unclosed argument list; expected `)`")
    }
    arguments.push(self.parse_argument())
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RParen) && !self.check(Eof) {
      // At end of input the loop above reports the unfinished call, so `f(1`
      // stays incomplete instead of becoming a syntax error.
      raise self.error("expected `,` or `)` in argument list")
    }
  }
  self.expect(RParen, "`)`")
  arguments
}

///|
fn Parser::parse_primary(self : Parser) -> Node raise FrostError {
  let token = self.current()
  match token.kind {
    Number(value) => {
      self.advance()
      { expr: NumberLit(value), pos: token.position(), }
    }
    Str(text) => self.parse_string(token, text)
    True => {
      self.advance()
      { expr: BoolLit(true), pos: token.position(), }
    }
    False => {
      self.advance()
      { expr: BoolLit(false), pos: token.position(), }
    }
    Nil => {
      self.advance()
      { expr: NilLit, pos: token.position(), }
    }
    Self => {
      self.advance()
      { expr: SelfRef, pos: token.position(), }
    }
    Ident(name) => self.parse_identifier_call("&" + name, token.position())
    DollarName(name) => {
      self.advance()
      { expr: VarRef("$" + name), pos: token.position(), }
    }
    AmpName(name) => {
      self.advance()
      { expr: VarRef("&" + name), pos: token.position(), }
    }
    LParen => {
      self.advance()
      let inner = self.parse_expression()
      self.expect(RParen, "`)`")
      inner
    }
    LBracket => self.parse_index()
    Question => self.parse_labelled()
    HashBrace => self.parse_map_literal()
    AtBrace => self.parse_vector_literal()
    LBrace => self.parse_block()
    If => self.parse_if()
    Eof => raise self.incomplete("expected an expression, found end of input")
    _ =>
      raise self.error("expected an expression, found \{token.kind.describe()}")
  }
}

///|
/// A string literal, and the expressions it interpolates.
///
/// A `(` straight after the closing quotes starts a hole, and the literal ends
/// with the last piece of text or with a hole. The hole holds one ordinary
/// expression, so a call, a block or a nested literal all work there without a
/// grammar of their own; the text that follows it continues the same literal:
///
/// ```text
/// "n = "(1 + 1)              "n = 2"
/// "n = "(1 + 1)"!"           "n = 2!"
/// "a"(1)"b"(2)               "a1b2"
/// ```
fn Parser::parse_string(
  self : Parser,
  token : Token,
  text : String,
) -> Node raise FrostError {
  self.advance()
  if !self.check(LParen) {
    return { expr: StringLit(text), pos: token.position(), }
  }
  let pieces : Array[StrPiece] = [StrText(text)]
  while self.check(LParen) {
    self.advance()
    let hole = self.parse_expression()
    self.expect(RParen, "`)` after an interpolated expression")
    pieces.push(StrHole(hole))
    if self.current().kind is Str(text) {
      self.advance()
      pieces.push(StrText(text))
    } else {
      break
    }
  }
  { expr: Interpolated(pieces), pos: token.position(), }
}

///|
/// `[expr]` is one element of the subject: sugar for `get(expr)`, a plain call in
/// the frame where the bracket is written, so `$xs.{ [0] }` reads `$xs` and an env
/// that brings its own `get` answers the bracket itself. A statement reads the same
/// node as an index entry — `[i] = value` assigns a new subject — which is why this
/// is a node of its own rather than the call it lowers to.
fn Parser::parse_index(self : Parser) -> Node raise FrostError {
  let start = self.current()
  let index = self.parse_bracket_index()
  { expr: Index(index), pos: start.position(), }
}

///|
/// The expression of one `[expr]`, with both brackets consumed. A dot form and a
/// statement read the same brackets, so the brackets are parsed here rather than
/// twice.
fn Parser::parse_bracket_index(self : Parser) -> Node raise FrostError {
  self.expect(LBracket, "`[`")
  let index = self.parse_expression()
  self.expect(RBracket, "`]` after an index")
  index
}

///|
/// A vector literal: `@{1, 2, 3}`, and `@{}` for the empty vector.
fn Parser::parse_vector_literal(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(AtBrace, "`@{`")
  let items = []
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed vector literal; expected `}`")
    }
    items.push(self.parse_expression())
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) && !self.check(Eof) {
      // End of input is an unfinished literal, not a wrong one.
      raise self.error("expected `,` or `}` in vector literal")
    }
  }
  self.expect(RBrace, "`}`")
  { expr: VectorLit(items), pos: start.position(), }
}

///|
fn Parser::parse_map_literal(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(HashBrace, "`#{`")
  let entries = []
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed map literal; expected `}`")
    }
    let key = self.parse_expression()
    self.expect(Colon, "`:` between map key and value")
    let value = self.parse_expression()
    entries.push((key, value))
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) && !self.check(Eof) {
      // End of input is an unfinished literal, not a wrong one.
      raise self.error("expected `,` or `}` in map literal")
    }
  }
  self.expect(RBrace, "`}`")
  { expr: MapLit(entries), pos: start.position(), }
}

///|
fn Parser::parse_if(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(If, "`if`")
  self.expect(LParen, "`(` after `if`")
  let condition = self.parse_expression()
  self.expect(RParen, "`)` after `if` condition")
  let then_branch = self.parse_expression()
  let else_branch = if self.check(Else) {
    self.advance()
    Some(self.parse_expression())
  } else {
    None
  }
  { expr: If(condition, then_branch, else_branch), pos: start.position(), }
}

///|
/// Parse a bare name: a call of `&name`, whose name the caller has already
/// matched. The argument list is optional, and a call is the only thing a bare
/// name can mean.
fn Parser::parse_identifier_call(
  self : Parser,
  name : String,
  pos : Position,
) -> Node raise FrostError {
  self.advance()
  let arguments : Array[Arg[Node]] = if self.check(LParen) {
    self.parse_arguments()
  } else {
    []
  }
  { expr: Call(name, arguments), pos, }
}

///|
/// `?{expr1, expr2}` is one interpolated literal: `"{expr1 = "(expr1)", expr2 =
/// "(expr2)}"`. The braces are part of the text, so it reads as a record of the
/// names it listed, which is what an env cannot write for itself. The label of a
/// pair is the source text of the expression it names, so nothing is written
/// twice, and the value is an ordinary string — print it, join it, or
/// interpolate it again. The brackets take a comma-separated list like the vector
/// and map literals, so `?{}` is `{}` and a trailing comma is allowed.
fn Parser::parse_labelled(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(Question, "`?`")
  self.expect(LBrace, "`{` after `?`")
  let pieces : Array[StrPiece] = [StrText("{")]
  let mut first = true
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed labelled list; expected `}`")
    }
    let opening = self.current()
    let expression = self.parse_expression()
    let closing = self.tokens[self.pos - 1]
    let label = label_text(self.src, opening.start, closing.end)
    let text = if first { "\{label} = " } else { ", \{label} = " }
    first = false
    pieces.push(StrText(text))
    pieces.push(StrHole(expression))
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) && !self.check(Eof) {
      // End of input is an unfinished literal, not a wrong one.
      raise self.error("expected `,` or `}` in a labelled list")
    }
  }
  self.expect(RBrace, "`}`")
  pieces.push(StrText("}"))
  { expr: Interpolated(pieces), pos: start.position(), }
}

///|
/// The text a source span holds, with its surrounding whitespace dropped and every
/// run of whitespace inside it written as one space, so an expression spread over
/// several lines still reads as one label.
fn label_text(src : String, start : Int32, end : Int32) -> String {
  let builder = StringBuilder()
  let mut wrote = false
  let mut pending = false
  let mut index = start
  while index < end {
    let c = src[index]
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      if wrote {
        pending = true
      }
    } else {
      if pending {
        builder.write_char(' ')
        pending = false
      }
      builder.write_char(c.to_char().unwrap_or('?'))
      wrote = true
    }
    index += 1
  }
  builder.to_string()
}
