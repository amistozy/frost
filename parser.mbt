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
  src : StringView
  mut pos : Int32
}

///|
/// The diagnostic for a `_` placeholder that tries to take a default value.
let wildcard_default_message : String = "`_` is a placeholder and cannot take a default"

///|
/// The diagnostic for `.=` applied to something that is not a binding target.
let dot_eq_message : String = "`.=` takes a name, a field or an index on the left, like `$x .= rev`"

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
/// The syntax error for input that ends before the current construct is
/// complete.
fn Parser::incomplete(self : Parser, message : String) -> FrostError {
  self.error(message)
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
/// The rest of the current program as a block expression, positioned at the
/// token where the rest begins.
fn Parser::parse_program_rest(self : Parser) -> Node raise FrostError {
  let at = self.current()
  { expr: Block(self.parse_program_body()), pos: at.position(), }
}

///|
/// The statements from the current token to the end of the program. A `<-`
/// statement, a `<=` loop label, or an `if?`/`if!` statement takes the rest of
/// what it is written in, so the program ends where one appears.
fn Parser::parse_program_body(self : Parser) -> Array[Stmt] raise FrostError {
  let statements = []
  while !self.check(Eof) {
    if self.looks_like_continuation() {
      let (params, call) = self.parse_continuation()
      statements.push(
        Stmt::Continuation(params, call, self.parse_program_rest()),
      )
      return statements
    }
    if self.check(Le) {
      let (callee, params, values, pos) = self.parse_loop_label_head()
      let body = self.parse_program_rest()
      statements.push(
        Stmt::Eval({ expr: Loop(callee, params, values, body), pos, }),
      )
      return statements
    }
    if self.looks_like_flat_if() {
      let head = self.parse_flat_if_head()
      let rest = self.parse_program_rest()
      statements.push(Stmt::Eval(finish_flat_if(head, rest)))
      return statements
    }
    statements.push(self.parse_statement())
    if self.check(Semicolon) {
      self.advance()
    } else if !self.check(Eof) {
      raise self.error("expected `;` between statements")
    }
  }
  statements
}

///|
/// Parse a whole program into top level statements. Top level bindings and
/// function definitions extend the interpreter's global environment for later
/// items and later `eval_async` calls.
fn parse_program(source : StringView) -> Array[Stmt] raise FrostError {
  parse_program_at(source, -1)
}

///|
/// Check that `source` is lexically and syntactically valid Frost without
/// evaluating it, raising `SyntaxError` at the first problem.
pub fn check_source(source : String) -> Unit raise FrostError {
  ignore(parse_program(source[:]))
}

///|
/// Parse a program whose positions carry the registered source number
/// `source`: -1 for the top-level source, or a module's source number.
fn parse_program_at(
  source : StringView,
  source_id : Int32,
) -> Array[Stmt] raise FrostError {
  let tokens = tokenize_at(source, source_id)
  let parser = { tokens, src: source, pos: 0, }
  parser.parse_program_body()
}

///|
/// Whether the tokens here write a `<-` statement: the arrow alone, or names
/// separated by commas and then the arrow. Nothing advances past the trailing
/// `Eof`, so a look-ahead from a name or a comma always has a token to read.
fn Parser::looks_like_continuation(self : Parser) -> Bool {
  let mut at = self.pos
  if self.tokens[at].kind is LeftArrow {
    return true
  }
  while self.tokens[at].kind.is_name() {
    at += 1
    if self.tokens[at].kind is LeftArrow {
      return true
    }
    if !self.tokens[at].kind.is_same(Comma) {
      return false
    }
    at += 1
  }
  false
}

///|
/// The head of a `<-` statement: the parameters written before the arrow, the call
/// they are handed to, and the `;` the rest of the block starts after. The rest is
/// not read here — it belongs to the block the statement is written in, which only
/// its caller can read.
fn Parser::parse_continuation(
  self : Parser,
) -> (Array[Param], Node) raise FrostError {
  let params : Array[Param] = []
  while !self.check(LeftArrow) {
    let token = self.advance_token()
    let name = match token.kind {
      DollarName(name) => "$\{name}"
      AmpName(name) => "&\{name}"
      _ =>
        raise syntax_at(
          token.position(),
          "expected a parameter like `$x` or `&g`",
        )
    }
    params.push({ name, default: None, })
    if self.check(Comma) {
      self.advance()
    } else {
      break
    }
  }
  let arrow = self.expect_token(LeftArrow, "`<-`")
  let call = self.parse_expression()
  if !takes_argument(call) {
    raise syntax_at(
      arrow.position(),
      "`<-` hands the rest of the block to a call, like `$x <- f(1)`",
    )
  }
  self.expect(Semicolon, "`;` after the call")
  (params, call)
}

///|
/// A statement is a binding, a definition, an expression, a binding list such as
/// `$a = 1, &f = ref, g($x) = $x`, or `> expr`, which prints the expression the
/// way `println $ expr` does and answers what `println` answers. Both sigils name
/// slots that hold values — `$a` is read as `$a`, while `&f` is read as `&f` and
/// called as the bare `f` — and both take the same binding forms. The bare
/// `g($x) = $x` form binds a function to `&g`, and a lambda literal
/// `{ $x -> $x }` is sugar for the env block `{ call($x) = $x }`.
/// `self = value` binds no name and switches the subject, and
/// a leading `.` is sugar for it: `.e` means `self = e`. `[i] = value` is that same
/// statement with `set(i, value)` as its value.
/// `$a += 1` is parsed as `$a = $a + 1`, and `$a .= rev` as `$a = $a.rev`;
/// `&a` takes the same forms. A path under a name, `self`, or a leading `[i]`
/// takes the same forms —
/// `$e.$x = v`, `$e.[i] += v`, `$e.$x .= f` — and the definition sugar too:
/// `$e.f($x) = body` binds a lambda under `&f`. The same statement parser is
/// used at the top level and inside blocks; evaluation decides whether a binding
/// goes into the global environment or a block-local environment.
fn Parser::parse_statement(self : Parser) -> Stmt raise FrostError {
  let token = self.current()
  // `.e` is the explicit way to thread an expression as the subject: it is
  // sugar for `self = e`, and the whole expression after the dot is the value.
  if token.kind is Dot {
    self.advance()
    return Stmt::Bind(BindSelf(self.parse_expression()))
  }
  // `> expr` prints: everything after the `>` is one expression, and the
  // statement answers what printing it answers. It heads a statement only, which
  // is the one place a `>` cannot be a comparison; lowering builds the call.
  if token.kind is Gt {
    self.advance()
    return Stmt::Print(token.position(), self.parse_expression())
  }
  if self.parse_direct_binding() is Some(binding) {
    return self.parse_binding_tail(binding)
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
    // Only a name, `self`, an index or a path holds something to add to, and
    // every value is immutable, so a call result has nowhere to go.
    raise self.error(
      "`\{op.symbol()}=` takes a name, a field or an index on the left, like `$x \{op.symbol()}= 1`",
    )
  }
  if self.current().kind is DotEq {
    raise self.error(dot_eq_message)
  }
  if !self.check(Eq) {
    return Stmt::Eval(expression)
  }
  let first = self.parse_function_binding(expression)
  self.parse_binding_tail(first)
}

///|
/// Parse a binding whose target is the current name or `self` and whose
/// operator follows it, or answer `None` when the tokens are not one. Nothing
/// is consumed when the answer is `None`.
fn Parser::parse_direct_binding(self : Parser) -> Binding? raise FrostError {
  let token = self.current()
  let (target, name) = match token.kind {
    DollarName(name) =>
      ({ expr: VarRef("$\{name}"), pos: token.position(), }, Some("$\{name}"))
    AmpName(name) =>
      ({ expr: VarRef("&\{name}"), pos: token.position(), }, Some("&\{name}"))
    Self => ({ expr: SelfRef, pos: token.position(), }, None)
    _ => return None
  }
  guard binding_operator(self.next_kind()) is Some(op) else { return None }
  self.advance()
  let value = self.parse_binding_value(target, op)
  Some(if name is Some(name) { BindName(name, value) } else { BindSelf(value) })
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
/// Parse the value of a binding whose target the caller has already matched:
/// `= value`, `op= value` or `.= dot form`, with the operator it read from the
/// look-ahead. The target is the node the binding reads back — `$x` or `&x` for a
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
/// Continue a binding statement after its first element. Each `,` starts another
/// `$name` or `&name` element (`= value`, `op= value` or `.= dot`), an
/// `f(a) = expr` definition, a `self = value` or an `[i] = value` element, and a
/// statement with more than one becomes `BindMany`.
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
/// Parse one element of a binding list, after its `,` has been consumed. A name
/// (`$x` or `&x`) or `self` followed by a dot is a path write, which starts like
/// an expression, so it is handed to the expression form below.
fn Parser::parse_binding_element(self : Parser) -> Binding raise FrostError {
  let token = self.current()
  match token.kind {
    Eof => raise self.incomplete("expected another binding after `,`")
    Self | DollarName(_) | AmpName(_) => {
      if self.parse_direct_binding() is Some(binding) {
        return binding
      }
      if self.next_kind().is_same(Dot) {
        return self.parse_list_element(token)
      }
      raise self.error(
        match token.kind {
          Self => "`self` is bound with `self = expr`"
          DollarName(_) => "a value name is bound with `$x = expr`"
          _ => "an `&` name is bound with `&x = expr`"
        },
      )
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
    raise self.error(dot_eq_message)
  }
  raise syntax_at(start.position(), "expected a binding after `,`")
}

///|
/// A left-hand side that writes under a dot, read before its operator: the base
/// the statement rebinds — a name (`$e` or `&e`), the subject, or one element of
/// the subject — and the steps written under it, in the order they are written.
/// The base is the node as written, so `$e.$x` has base `$e` and one step, and
/// `[0].$x` has base `[0]`; lowering reads that as one element of the subject.
priv struct PathLhs {
  base : Node
  steps : Array[PathStep]
  /// The arguments the call step wrote, when the last step is one: they become the
  /// definition's parameters, which only the `=` after it can confirm.
  arguments : Array[Arg[Node]]?
}

///|
/// Parse a write under a dot whose left-hand side the caller has already matched:
/// the steps, then `= value`, `op= value` or `.= tail`.
///
/// The shape stays as it is written — the base, the steps, and what goes at the
/// end of the path — because that is what the statement says. Lowering is where
/// the values move beside the statement and the levels are read inside the blocks
/// the receiver opens. A call step is the definition form: `$e.f($x) = body` names
/// a function field and its parameters, and its body is a lambda, never a value
/// the statement evaluates.
fn Parser::parse_path_binding(
  self : Parser,
  lhs : PathLhs,
  op : BindingOperator,
) -> Binding raise FrostError {
  let op_pos = self.current().position()
  let steps = lhs.steps
  let value = match steps.last().unwrap() {
    PathCall(_, name_pos) => {
      guard op is Assign else {
        let spelling = match op {
          Augmented(operator) => "\{operator.symbol()}="
          _ => ".="
        }
        raise syntax_at(
          op_pos,
          "`\{spelling}` cannot write a definition; a function field is defined with `=`",
        )
      }
      guard lhs.arguments is Some(arguments) else {
        abort("a call step carries the arguments it wrote")
      }
      PathDefine(self.parse_definition_value(arguments, name_pos))
    }
    PathField(_, _) | PathIndex(_) => self.parse_path_value(op)
  }
  BindPath(lhs.base, steps, value)
}

///|
/// What a write whose last step is a name or an index writes after its operator:
/// the value, the operand of `op=`, or the `.=` tail, which starts at the place
/// the write targets.
fn Parser::parse_path_value(
  self : Parser,
  op : BindingOperator,
) -> PathValue raise FrostError {
  let op_pos = self.current().position()
  match op {
    Assign => {
      self.advance()
      PathWrite(self.parse_expression())
    }
    Augmented(operator) => {
      self.advance()
      PathUpdate(operator, op_pos, self.parse_expression())
    }
    Dotted => {
      self.advance()
      let target = { expr: PathRef, pos: op_pos, }
      PathDotted(self.parse_postfix(self.parse_dot_tail(target, "`.=`")))
    }
  }
}

///|
/// Whether a statement starts like a write under a dot: a name (`$x` or `&x`) or
/// `self` followed by a dot, a leading `[i]`, or a parenthesized base.
fn Parser::starts_path_lhs(self : Parser) -> Bool {
  match self.current().kind {
    DollarName(_) | AmpName(_) | Self => self.next_kind().is_same(Dot)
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
/// it. A leading `[i]` is one element of the subject, so it is the base itself; the
/// base of every other path is a name (`$x` or `&x`) or `self`. A shape that is
/// not a path — a block after the dot, a call with steps above it, a base that is
/// none of those — answers `None` and leaves the caller to read an expression.
fn Parser::parse_path_lhs(self : Parser) -> PathLhs? raise FrostError {
  let base = match self.current().kind {
    DollarName(_) | AmpName(_) | Self | LBracket | LParen =>
      self.parse_primary()
    _ => return None
  }
  match base.expr {
    VarRef(found) if found.has_prefix("$") || found.has_prefix("&") => ()
    SelfRef | Index(_) => ()
    _ => return None
  }
  let steps : Array[PathStep] = []
  let mut arguments : Array[Arg[Node]]? = None
  while self.check(Dot) {
    match self.tokens[self.pos + 1].kind {
      DollarName(_) | AmpName(_) | LBracket | Ident(_) => ()
      _ => return None
    }
    self.advance()
    let step = self.current()
    match step.kind {
      DollarName(found) => {
        self.advance()
        steps.push(PathField("$\{found}", step.position()))
      }
      AmpName(found) => {
        self.advance()
        steps.push(PathField("&\{found}", step.position()))
      }
      LBracket => {
        let (_, index) = self.parse_bracket_index()
        steps.push(PathIndex(index))
      }
      Ident(found) => {
        self.advance()
        let written = self.parse_optional_arguments()
        arguments = Some(written)
        steps.push(PathCall("&\{found}", step.position()))
        break
      }
      _ => return None
    }
  }
  guard !steps.is_empty() else { return None }
  Some({ base, steps, arguments, })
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
/// Turn the arguments of a parsed `f(...)` into parameters. `$x` is a `$`
/// parameter and `&g` an `&` parameter; a named argument gives that parameter
/// a default. A bare `_` is a placeholder parameter that consumes an argument
/// without binding it.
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
        Call(name, arguments) if name == "&_" && arguments.is_empty() =>
          (wildcard_param, None)
        _ =>
          raise self.error(
            "function parameters are names: `$x`, `&g`, or `_` to ignore an argument",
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
/// Multiple `_` placeholders are allowed.
fn Parser::add_parameter(
  self : Parser,
  params : Array[Param],
  name : String,
  default : Node?,
) -> Unit raise FrostError {
  if name != wildcard_param && params.any(param => param.name == name) {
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
/// `$` name `$x`, an `&` name `&g`, or `_` to ignore the argument; a default
/// follows an `=` and is not allowed for `_`.
fn Parser::parse_lambda_params(self : Parser) -> Array[Param] raise FrostError {
  let params : Array[Param] = []
  if self.check(Arrow) {
    self.advance()
    return params
  }
  for ;; {
    let token = self.current()
    let name = match token.kind {
      DollarName(name) => "$\{name}"
      AmpName(name) => "&\{name}"
      Ident(name) if name == wildcard_param => wildcard_param
      _ =>
        raise self.error(
          "expected a lambda parameter like `$x` or `&g`, found \{token.kind.describe()}",
        )
    }
    self.advance()
    if name == wildcard_param && self.check(Eq) {
      raise self.error(wildcard_default_message)
    }
    let default = if self.check(Eq) {
      self.advance()
      Some(self.parse_expression())
    } else {
      None
    }
    self.add_parameter(params, name, default)
    if !self.check(Comma) {
      break
    }
    self.advance()
  }
  self.expect(Arrow, "`->` after lambda parameters")
  params
}

///|
/// The rest of the current block from its current token.
fn Parser::parse_block_rest(self : Parser) -> Node raise FrostError {
  self.parse_block_body(self.current())
}

///|
fn Parser::parse_block_body(
  self : Parser,
  start : Token,
) -> Node raise FrostError {
  let statements = []
  let unclosed = "unclosed block; expected `}`"
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete(unclosed)
    }
    if self.looks_like_continuation() {
      // The rest of the block is the call's last argument, so it is read here,
      // while the statements that follow it are still ahead.
      let (params, call) = self.parse_continuation()
      let rest = self.parse_block_rest()
      statements.push(Stmt::Continuation(params, call, rest))
      return { expr: Block(statements), pos: start.position(), }
    }
    if self.check(Le) {
      // The rest of the block is the body of the loop the label names.
      let (callee, params, values, pos) = self.parse_loop_label_head()
      let body = self.parse_block_rest()
      statements.push(
        Stmt::Eval({ expr: Loop(callee, params, values, body), pos, }),
      )
      return { expr: Block(statements), pos: start.position(), }
    }
    if self.looks_like_flat_if() {
      let head = self.parse_flat_if_head()
      let rest = self.parse_block_rest()
      statements.push(Stmt::Eval(finish_flat_if(head, rest)))
      return { expr: Block(statements), pos: start.position(), }
    }
    statements.push(self.parse_statement())
    if self.check(Semicolon) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete(unclosed)
      }
      raise self.error("expected `;` or `}` after statement")
    }
  }
  self.expect(RBrace, "`}`")
  { expr: Block(statements), pos: start.position(), }
}

///|
/// A block is either an ordinary block expression or, when it starts with a
/// lambda parameter list followed by `->`, a lambda literal. A lambda literal
/// desugars to the block `{ call(params) = body }`, the current value with its
/// scope extended by a `&call` field holding the function.
fn Parser::parse_block(self : Parser) -> Node raise FrostError {
  let (node, _) = self.parse_block_form()
  node
}

///|
/// Parse a block and say whether it was written as a lambda literal, which the
/// callers that treat the two spellings differently need to know.
fn Parser::parse_block_form(self : Parser) -> (Node, Bool) raise FrostError {
  let start = self.expect_token(LBrace, "`{`")
  if self.looks_like_lambda() {
    let params = self.parse_lambda_params()
    let body = self.parse_block_body(start)
    return (lambda_env(params, body, start.position()), true)
  }
  (self.parse_block_body(start), false)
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
    let message = "`$` applies a name call, like `f $ x`; give the function a name first"
    match left.expr {
      Call(name, arguments) => {
        arguments.push(argument)
        return { expr: Call(name, arguments), pos: left.pos, }
      }
      AmbientCall(name, arguments) => {
        arguments.push(argument)
        return { expr: AmbientCall(name, arguments), pos: left.pos, }
      }
      With(receiver, values, body) =>
        match body.expr {
          Call(name, arguments) => {
            let value = take_value(values, argument.value)
            arguments.push({ name: argument.name, value, })
            return {
              expr: With(receiver, values, {
                expr: Call(name, arguments),
                pos: body.pos,
              }),
              pos: left.pos,
            }
          }
          _ => raise syntax_at(token.position(), message)
        }
      _ => raise syntax_at(token.position(), message)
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
/// Parse the postfix operations of an expression in one loop: dot forms and
/// trailing lambdas. A call itself is only ever built from a name, so an
/// argument list here means an expression is being called and is an error.
fn Parser::parse_postfix(
  self : Parser,
  expression : Node,
) -> Node raise FrostError {
  let mut expression = expression
  for ;; {
    if self.check(LParen) {
      raise self.error(
        "cannot call an expression; give it a name, like `&h = ...`, and call `h`",
      )
    } else if self.check(Dot) {
      expression = self.parse_method_call(expression)
    } else if self.check(LBrace) &&
      self.parse_trailing_lambda(expression) is Some(next) {
      expression = next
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
  guard takes_argument(expression) else { return None }
  let block = self.parse_trailing_block()
  Some(append_argument(expression, { name: None, value: block, }))
}

///|
/// The lambda a trailing block becomes: a plain block is a zero-argument one.
fn Parser::parse_trailing_block(self : Parser) -> Node raise FrostError {
  let (node, is_lambda) = self.parse_block_form()
  if is_lambda {
    node
  } else {
    lambda_env([], node, node.pos)
  }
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
/// * `receiver.$x` reads the `$` name `$x` in that frame and `receiver.&f` the
///   `&` name `&f`; a name the receiver does not bring reads as `nil`.
/// * `receiver.[expr]` reads one element: `receiver.{ [value] }`, the plain `get`
///   of the frame's subject.
/// * `receiver.{ statements }` is the body itself, and `receiver.{ params -> body }`
///   is a lambda literal evaluated in the frame the receiver opens.
fn Parser::parse_dot_tail(
  self : Parser,
  receiver : Node,
  what : String,
) -> Node raise FrostError {
  let token = self.current()
  let values : Array[Node] = []
  let body = match token.kind {
    LBracket => {
      let (bracket, index) = self.parse_bracket_index()
      let value = take_value(values, index)
      { expr: Index(value), pos: bracket, }
    }
    LBrace => self.parse_block()
    DollarName(name) => {
      self.advance()
      { expr: VarRef("$\{name}"), pos: token.position(), }
    }
    AmpName(name) => {
      self.advance()
      { expr: VarRef("&\{name}"), pos: token.position(), }
    }
    Ident(name) => {
      self.advance()
      let arguments = self.parse_optional_arguments()
      let prepared = arguments.map(argument => {
        let value = take_value(values, argument.value)
        { name: argument.name, value, }
      })
      { expr: Call("&\{name}", prepared), pos: token.position(), }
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
/// named `$` argument and `&f = expr` a named `&` argument. A block argument is
/// an ordinary value — `f({ 41 + 1 })` passes `42` — because only a trailing
/// block becomes a zero-argument lambda.
fn Parser::parse_argument(self : Parser) -> Arg[Node] raise FrostError {
  let token = self.current()
  if token.kind is Ident("_") && self.next_kind().is_same(Eq) {
    raise self.error(wildcard_default_message)
  }
  if self.next_kind().is_same(Eq) {
    // A name followed by `=` is a named argument; the sigil says which kind.
    if token.kind is DollarName(name) {
      self.advance()
      return self.parse_named_argument("$\{name}")
    }
    if token.kind is AmpName(name) {
      self.advance()
      return self.parse_named_argument("&\{name}")
    }
  }
  let value = self.parse_expression()
  if self.check(Eq) {
    raise self.error("`=` in an argument list takes a `$` or `&` name")
  }
  { name: None, value, }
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
/// Parse what follows the `=` of a definition: the parameters already parsed as
/// call arguments, then the body. `f = expr` wraps the body in a zero-parameter
/// function, so `f = { $x -> ... }` is a function that returns a lambda
/// environment; the lambda itself is bound with `&f = { ... }`.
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
      // reports the missing `)` at the end of input.
      raise self.error("expected `,` or `)` in argument list")
    }
  }
  self.expect(RParen, "`)`")
  arguments
}

///|
/// The argument list after a name. A zero-argument call writes nothing, so the
/// parentheses are optional.
fn Parser::parse_optional_arguments(
  self : Parser,
) -> Array[Arg[Node]] raise FrostError {
  if self.check(LParen) {
    self.parse_arguments()
  } else {
    []
  }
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
    Path(path) => {
      self.advance()
      { expr: ModulePath(path), pos: token.position(), }
    }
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
    Ident(name) => {
      let call = self.parse_identifier_call("&\{name}", token.position())
      guard call.expr is Call(callee, arguments) else {
        abort("a call the parser built is a call")
      }
      if self.check(FatArrow) {
        self.parse_loop(callee, arguments, token.position())
      } else {
        call
      }
    }
    DollarName(name) => {
      self.advance()
      { expr: VarRef("$\{name}"), pos: token.position(), }
    }
    AmpName(name) => {
      self.advance()
      { expr: VarRef("&\{name}"), pos: token.position(), }
    }
    Caret => {
      self.advance()
      let name_token = self.current()
      match name_token.kind {
        DollarName(name) => {
          self.advance()
          { expr: AmbientRef("$\{name}"), pos: token.position(), }
        }
        AmpName(name) => {
          self.advance()
          { expr: AmbientRef("&\{name}"), pos: token.position(), }
        }
        Ident(name) => {
          self.advance()
          let arguments = self.parse_optional_arguments()
          { expr: AmbientCall("&\{name}", arguments), pos: token.position(), }
        }
        Eof => raise self.incomplete("expected a name after `^`")
        _ =>
          raise self.error(
            "expected a name after `^`, found \{name_token.kind.describe()}",
          )
      }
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
/// A string expression: one string literal followed by any number of adjacent
/// string literals or `(expr)` holes.
///
/// Adjacent text pieces concatenate, and holes may follow one another, so the
/// pieces are read left to right in any order:
///
/// ```text
/// "n = "(1 + 1)              "n = 2"
/// "n = "(1 + 1)"!"           "n = 2!"
/// "a" "b"                    "ab"
/// "a"(1)(2)"b"               "a12b"
/// ```
///
/// Whitespace, newlines and comments between the pieces are ignored and never
/// enter the string, so a long literal can be laid out over several source
/// lines; content newlines are written with `\n` or `\r\n`. A literal with no
/// hole stays a plain `StringLit` built from its concatenated text.
fn Parser::parse_string(
  self : Parser,
  token : Token,
  text : String,
) -> Node raise FrostError {
  self.advance()
  let builder = StringBuilder()
  builder.write_string(text)
  let pieces : Array[StrPiece] = []
  let mut has_hole = false
  for ;; {
    let kind = self.current().kind
    if kind is Str(next) {
      self.advance()
      builder.write_string(next)
    } else if kind is LParen {
      self.advance()
      let hole = self.parse_expression()
      self.expect(RParen, "`)` after an interpolated expression")
      let pending = builder.to_string()
      if !pending.is_empty() {
        pieces.push(StrText(pending))
      }
      builder.reset()
      pieces.push(StrHole(hole))
      has_hole = true
    } else {
      break
    }
  }
  if !has_hole {
    return { expr: StringLit(builder.to_string()), pos: token.position(), }
  }
  let trailing = builder.to_string()
  if !trailing.is_empty() {
    pieces.push(StrText(trailing))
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
  let (bracket, index) = self.parse_bracket_index()
  { expr: Index(index), pos: bracket, }
}

///|
/// The expression of one `[expr]`, with both brackets consumed, beside the
/// bracket's position: an index expression and a dot form both point at it. A
/// dot form and a statement read the same brackets, so the brackets are parsed
/// here rather than twice.
fn Parser::parse_bracket_index(
  self : Parser,
) -> (Position, Node) raise FrostError {
  let bracket = self.expect_token(LBracket, "`[`")
  let index = self.parse_expression()
  self.expect(RBracket, "`]` after an index")
  (bracket.position(), index)
}

///|
/// A vector literal: `@{1, 2, 3}`, `@{}` for the empty vector, and `..expr` to
/// spread a vector (or `nil`, which contributes nothing).
fn Parser::parse_vector_literal(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(AtBrace, "`@{`")
  let items : Array[VectorItem] = []
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed vector literal; expected `}`")
    }
    if self.at_dot_dot() {
      self.advance()
      self.advance()
      let spread = self.parse_expression()
      items.push(VectorSpread(spread))
    } else {
      items.push(VectorValue(self.parse_expression()))
    }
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
  let pos = start.position()
  let split = self.parse_if_head(pos)
  let fallback : Node? = if self.check(Else) {
    self.advance()
    Some(self.parse_expression())
  } else {
    None
  }
  { expr: Ucs({ split, fallback, }), pos, }
}

///|
/// The split after `if` or `if?`: a branch block, an `is` split, or a single
/// term branch. A trailing `else` belongs to the whole UCS expression.
fn Parser::parse_if_head(
  self : Parser,
  pos : Position,
) -> UcsExpr raise FrostError {
  if self.check(LBrace) {
    return UcsTermSplit(self.parse_term_branch_block())
  }
  let first = self.parse_expression()
  if self.check_word("is") {
    self.advance()
    if self.check(LBrace) && !self.looks_like_env_pattern() {
      let split = self.parse_pattern_branch_block()
      return UcsPatternSplit(first, split)
    }
    let pattern = self.parse_pattern()
    let atoms : Array[Node] = []
    let tail = self.parse_condition_tail(atoms)
    return UcsPatternSplit(
      first,
      single_branch_split(UcsPatternBranch(pattern, atoms, tail), pos),
    )
  }
  let atoms : Array[Node] = [first]
  let tail = self.parse_condition_tail(atoms)
  UcsTermSplit(single_branch_split(UcsTermBranch(atoms, tail), pos))
}

///|
/// Whether this statement is a flat `if?` or `if!` branch form: an `if`
/// keyword followed by one of those markers.
fn Parser::looks_like_flat_if(self : Parser) -> Bool {
  guard self.pos + 1 < self.tokens.length() && self.tokens[self.pos].kind is If else {
    return false
  }
  self.tokens[self.pos + 1].kind is Question ||
  self.tokens[self.pos + 1].kind is Bang
}

///|
/// The head of a flat `if?`/`if!` statement. It reads the branch clauses and
/// consumes the `;`; the caller supplies the rest of the block as the other
/// branch.
fn Parser::parse_flat_if_head(self : Parser) -> FlatIfHead raise FrostError {
  let token = self.current()
  self.advance()
  let is_question = if self.check(Question) {
    self.advance()
    true
  } else if self.check(Bang) {
    self.advance()
    false
  } else {
    abort("a flat `if` starts with `if?` or `if!`")
  }
  if is_question {
    let ucs = self.parse_question_head(token.position())
    if self.check(Else) {
      raise self.error(
        "`if?` uses the rest of the block as its fallback; use `if` with `else`",
      )
    }
    self.expect(Semicolon, "`;` after `if?` header")
    FlatQuestion(ucs, token.position())
  } else {
    let steps = self.parse_bang_condition()
    let fallback : Node = if self.check(Else) {
      self.advance()
      self.parse_required_branch_body("`else`")
    } else if self.check(Semicolon) {
      { expr: NilLit, pos: token.position(), }
    } else if self.check(Eof) {
      raise self.incomplete("expected `else` or `;` after `if!` condition")
    } else {
      raise self.error("expected `else` or `;` after `if!` condition")
    }
    self.expect(Semicolon, "`;` after `if!` condition or fallback")
    FlatBang(steps, fallback, token.position())
  }
}

///|
/// `f($i = 10, $acc = 0) => body`: the definition form written with `=>` instead
/// of `=`, which calls what it defines at once. The parameters are read here — a
/// bare name starts the loop from the value that name has — and lowering is where
/// the block that binds the function and calls it appears; see `lower_loop`.
/// Its flattened statement form `<= f($i = 10); rest` is parsed by the block and
/// program loops as the same node with the rest of the block as its body.
fn Parser::parse_loop(
  self : Parser,
  callee : String,
  arguments : Array[Arg[Node]],
  position : Position,
) -> Node raise FrostError {
  let (params, values) = self.parse_loop_parameters(arguments, position)
  self.advance()
  let body = self.parse_expression()
  { expr: Loop(callee, params, values, body), pos: position, }
}

///|
/// The parameters of a `=>` loop: each parameter reads the name it shadows when
/// the loop starts or carries the named starting value written beside it.
fn Parser::parse_loop_parameters(
  self : Parser,
  arguments : Array[Arg[Node]],
  position : Position,
) -> (Array[Param], Array[Node]) raise FrostError {
  let params : Array[Param] = []
  let values : Array[Node] = []
  for argument in arguments {
    let name = if argument.name is Some(name) {
      name
    } else {
      guard argument.value.expr is VarRef(name) else {
        raise self.error(
          "a named let names its parameters: `f($i = 10) => { ... }` or `<= f($i); ...`",
        )
      }
      name
    }
    // The parameter reads the name it shadows, so a call that leaves it out
    // carries the caller's current value rather than falling back to the first
    // one; the value that was written is what the loop starts with.
    let read = { expr: VarRef(name), pos: position, }
    self.add_parameter(params, name, Some(read))
    values.push(argument.value)
  }
  (params, values)
}

///|
/// The head of a flattened named let: `<= f($i = 0); rest`. The label names the
/// loop, its optional arguments supply the parameters and starting values, and
/// the rest of the block becomes the body.
fn Parser::parse_loop_label_head(
  self : Parser,
) -> (String, Array[Param], Array[Node], Position) raise FrostError {
  self.expect(Le, "`<=`")
  let token = self.current()
  let name = match token.kind {
    Ident(name) => name
    _ =>
      raise syntax_at(
        token.position(),
        "expected a loop name after `<=`, like `<= loop($i = 0);`",
      )
  }
  let call = self.parse_identifier_call("&\{name}", token.position())
  guard call.expr is Call(callee, arguments) else {
    abort("a call the parser built is a call")
  }
  let (params, values) = self.parse_loop_parameters(arguments, token.position())
  self.expect(Semicolon, "`;` after a `<=` loop header")
  (callee, params, values, token.position())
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
  let arguments = self.parse_optional_arguments()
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
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed labelled list; expected `}`")
    }
    let opening = self.current()
    let expression = self.parse_expression()
    let closing = self.tokens[self.pos - 1]
    let label = label_text(self.src, opening.start, closing.end)
    let text = if pieces.length() == 1 {
      "\{label} = "
    } else {
      ", \{label} = "
    }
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
fn label_text(src : StringView, start : Int32, end : Int32) -> String {
  let builder = StringBuilder()
  let mut wrote = false
  let mut pending = false
  for c in src[start:end] {
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      if wrote {
        pending = true
      }
    } else {
      if pending {
        builder.write_char(' ')
        pending = false
      }
      builder.write_char(c)
      wrote = true
    }
  }
  builder.to_string()
}

///|
/// The parsed head of a flat `if?`/`if!` statement. The caller supplies the rest
/// of the enclosing block and turns it into the other branch.
priv enum FlatIfHead {
  FlatQuestion(UcsExpr, Position)
  FlatBang(Array[BangStep], Node, Position)
}

///|
/// One step of a flat `if!` condition: an ordinary expression or an
/// `expr is pattern` test. `if!` is shorthand for an ordinary `if`, so the
/// steps become branch atoms and nested pattern splits once the rest of the
/// block (the successful body) is known.
priv enum BangStep {
  BangAtom(Node)
  BangIs(Node, Pattern)
}

///|
/// A split of one branch with no `else`.
fn single_branch_split(kind : UcsBranchKind, pos : Position) -> UcsSplit {
  { branches: [{ kind, pos, }], else_branch: None, pos, }
}

///|
fn finish_flat_if(head : FlatIfHead, rest : Node) -> Node {
  match head {
    FlatQuestion(split, pos) =>
      { expr: Ucs({ split, fallback: Some(rest), }), pos, }
    FlatBang(steps, fallback, pos) => {
      let split = bang_split(steps, rest, pos)
      { expr: Ucs({ split, fallback: Some(fallback), }), pos, }
    }
  }
}

///|
/// Build the root split of an `if!` condition: leading expressions form a term
/// branch, while a leading `expr is pattern` is the outermost pattern split.
fn bang_split(steps : Array[BangStep], body : Node, pos : Position) -> UcsExpr {
  let atoms : Array[Node] = []
  for index in 0..<steps.length() {
    match steps[index] {
      BangAtom(node) => atoms.push(node)
      BangIs(scrutinee, pattern) => {
        let (inner_atoms, inner_tail) = bang_chain_at(
          steps,
          index + 1,
          body,
          pos,
        )
        let pattern_split = UcsPatternSplit(
          scrutinee,
          single_branch_split(
            UcsPatternBranch(pattern, inner_atoms, inner_tail),
            pos,
          ),
        )
        if atoms.is_empty() {
          return pattern_split
        }
        let split = single_branch_split(
          UcsTermBranch(atoms, UcsNested(pattern_split)),
          pos,
        )
        return UcsTermSplit(split)
      }
    }
  }
  UcsTermSplit(single_branch_split(UcsTermBranch(atoms, UcsResult(body)), pos))
}

///|
/// Fold the flat condition steps of `if!` into the split chain of an ordinary
/// `if`: leading expressions become branch atoms and each `expr is pattern`
/// wraps the remaining steps in a single-branch pattern split.
fn bang_chain_at(
  steps : Array[BangStep],
  start : Int32,
  body : Node,
  pos : Position,
) -> (Array[Node], UcsTail) {
  let atoms : Array[Node] = []
  for index in start..<steps.length() {
    match steps[index] {
      BangAtom(node) => atoms.push(node)
      BangIs(scrutinee, pattern) => {
        let (inner_atoms, inner_tail) = bang_chain_at(
          steps,
          index + 1,
          body,
          pos,
        )
        let split = single_branch_split(
          UcsPatternBranch(pattern, inner_atoms, inner_tail),
          pos,
        )
        return (atoms, UcsNested(UcsPatternSplit(scrutinee, split)))
      }
    }
  }
  (atoms, UcsResult(body))
}

///|
fn Parser::check_word(self : Parser, word : String) -> Bool {
  match self.current().kind {
    Ident(found) => found == word
    _ => false
  }
}

///|
fn Parser::expect_word(
  self : Parser,
  word : String,
  what : String,
) -> Token raise FrostError {
  let token = self.current()
  match token.kind {
    Ident(found) if found == word => self.advance_token()
    Eof => raise self.incomplete("expected \{what}, found end of input")
    _ => raise self.error("expected \{what}, found \{token.kind.describe()}")
  }
}

///|
fn Parser::at_dot_dot(self : Parser) -> Bool {
  self.check(Dot) && self.next_kind() is Dot
}

///|
fn Parser::parse_required_branch_body(
  self : Parser,
  what : String,
) -> Node raise FrostError {
  if self.check(Eof) {
    raise self.incomplete("expected an expression after \{what}")
  }
  if self.check(Semicolon) || self.check(RBrace) || self.check(Else) {
    raise self.error("expected an expression after \{what}")
  }
  self.parse_expression()
}

///|
/// One condition unit: an ordinary expression, or a nested pattern split for
/// `expr is ...`.
priv enum ConditionPart {
  ConditionAtom(Node)
  ConditionNested(UcsExpr)
}

///|
/// Parse one condition unit from an already parsed expression. After `is`, a
/// `{ ... }` that is not an env pattern opens a pattern branch block whose
/// optional `else` is inside its braces; otherwise the pattern branch is the
/// single-branch shorthand of that split and takes no `else` of its own.
fn Parser::parse_condition_unit(
  self : Parser,
  expression : Node,
) -> ConditionPart raise FrostError {
  if self.check_word("is") {
    self.advance()
    if self.check(LBrace) && !self.looks_like_env_pattern() {
      let split = self.parse_pattern_branch_block()
      return ConditionNested(UcsPatternSplit(expression, split))
    }
    let pattern = self.parse_pattern()
    let atoms : Array[Node] = []
    let tail = self.parse_condition_tail(atoms)
    let split = single_branch_split(
      UcsPatternBranch(pattern, atoms, tail),
      expression.pos,
    )
    return ConditionNested(UcsPatternSplit(expression, split))
  }
  ConditionAtom(expression)
}

///|
/// Parse the `and ...` continuation of a branch, then its `then` result or a
/// nested split: `and { ... }` is a term split with an optional `else` inside
/// its braces, and `... is { ... }` is a pattern split.
fn Parser::parse_condition_tail(
  self : Parser,
  atoms : Array[Node],
) -> UcsTail raise FrostError {
  for ;; {
    if !self.check_word("and") {
      break
    }
    if self.next_kind() is LBrace {
      self.advance()
      let split = self.parse_term_branch_block()
      return UcsNested(UcsTermSplit(split))
    }
    self.advance()
    let expression = self.parse_expression()
    match self.parse_condition_unit(expression) {
      ConditionAtom(atom) => atoms.push(atom)
      ConditionNested(nested) => return UcsNested(nested)
    }
  }
  ignore(self.expect_word("then", "`then` after a condition"))
  UcsResult(self.parse_required_branch_body("`then`"))
}

///|
fn Parser::parse_bang_condition(
  self : Parser,
) -> Array[BangStep] raise FrostError {
  let steps : Array[BangStep] = []
  let first = self.parse_expression()
  steps.push(self.parse_bang_step(first))
  for ;; {
    if !self.check_word("and") {
      break
    }
    self.advance()
    if self.check(LBrace) {
      raise self.error(
        "`if!` takes one condition chain; write nested branches with `if`",
      )
    }
    let expression = self.parse_expression()
    steps.push(self.parse_bang_step(expression))
  }
  steps
}

///|
fn Parser::parse_bang_step(
  self : Parser,
  expression : Node,
) -> BangStep raise FrostError {
  if self.check_word("is") {
    self.advance()
    if self.check(LBrace) && !self.looks_like_env_pattern() {
      raise self.error(
        "`if!` takes one condition chain; write nested branches with `if`",
      )
    }
    return BangIs(expression, self.parse_pattern())
  }
  BangAtom(expression)
}

///|
/// Parse a term branch block. An optional `else expr` clause is written as the
/// last item inside the braces and must follow a `;`.
fn Parser::parse_term_branch_block(self : Parser) -> UcsSplit raise FrostError {
  let start = self.expect_token(LBrace, "`{`")
  let branches : Array[UcsBranch] = []
  let mut else_branch : Node? = None
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed branch block; expected `}`")
    }
    if self.check(Else) {
      if branches.is_empty() {
        raise self.error("expected a branch before `else`")
      }
      self.advance()
      else_branch = Some(self.parse_required_branch_body("`else`"))
      if self.check(Semicolon) {
        self.advance()
      }
      if !self.check(RBrace) {
        if self.check(Eof) {
          raise self.incomplete("unclosed branch block; expected `}`")
        }
        raise self.error("`else` must be the last clause in a branch block")
      }
      break
    }
    let pos = self.current().position()
    let expression = self.parse_expression()
    let atoms : Array[Node] = []
    let tail = match self.parse_condition_unit(expression) {
      ConditionAtom(atom) => {
        atoms.push(atom)
        self.parse_condition_tail(atoms)
      }
      ConditionNested(nested) => UcsNested(nested)
    }
    let branch : UcsBranch = { kind: UcsTermBranch(atoms, tail), pos, }
    branches.push(branch)
    if self.check(Semicolon) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete("unclosed branch block; expected `}`")
      }
      if self.check(Else) {
        raise self.error("expected `;` before `else`")
      }
      raise self.error("expected `;` or `}` in branch block")
    }
  }
  self.expect(RBrace, "`}`")
  { branches, else_branch, pos: start.position(), }
}

///|
fn Parser::parse_pattern_branch_block(
  self : Parser,
) -> UcsSplit raise FrostError {
  let start = self.expect_token(LBrace, "`{`")
  let branches : Array[UcsBranch] = []
  let mut else_branch : Node? = None
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed pattern branch block; expected `}`")
    }
    if self.check(Else) {
      if branches.is_empty() {
        raise self.error("expected a pattern branch before `else`")
      }
      self.advance()
      else_branch = Some(self.parse_required_branch_body("`else`"))
      if self.check(Semicolon) {
        self.advance()
      }
      if !self.check(RBrace) {
        if self.check(Eof) {
          raise self.incomplete("unclosed pattern branch block; expected `}`")
        }
        raise self.error(
          "`else` must be the last clause in a pattern branch block",
        )
      }
      break
    }
    let pos = self.current().position()
    let pattern = self.parse_pattern()
    let atoms : Array[Node] = []
    let tail = self.parse_condition_tail(atoms)
    let branch : UcsBranch = {
      kind: UcsPatternBranch(pattern, atoms, tail),
      pos,
    }
    branches.push(branch)
    if self.check(Semicolon) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete("unclosed pattern branch block; expected `}`")
      }
      if self.check(Else) {
        raise self.error("expected `;` before `else`")
      }
      raise self.error("expected `;` or `}` in pattern branch block")
    }
  }
  self.expect(RBrace, "`}`")
  { branches, else_branch, pos: start.position(), }
}

///|
fn Parser::parse_question_head(
  self : Parser,
  pos : Position,
) -> UcsExpr raise FrostError {
  self.parse_if_head(pos)
}

///|
/// Whether the `{` at the current token starts an env pattern rather than a
/// pattern branch block. Env fields are comma-separated `expr = pattern` entries
/// or `$x` / `$x?` / `&f` / `&f?` shorthands; branch blocks use `then` and
/// semicolons. Scanning skips nested brackets so `=` inside a call or literal
/// does not count.
fn Parser::looks_like_env_pattern(self : Parser) -> Bool {
  let mut parens = 0
  let mut brackets = 0
  let mut braces = 0
  let mut top_count = 0
  let mut first_is_name = false
  let mut second_is_question = false
  for index in (self.pos + 1)..<self.tokens.length() {
    let kind = self.tokens[index].kind
    if kind is Eof {
      break
    }
    if parens == 0 && brackets == 0 && braces == 0 {
      match kind {
        RBrace => break
        Eq | Comma => return true
        _ => {
          top_count += 1
          if top_count == 1 {
            first_is_name = kind.is_name()
          } else if top_count == 2 {
            second_is_question = kind is Question
          }
        }
      }
    }
    match kind {
      LParen => parens += 1
      RParen => if parens > 0 { parens -= 1 }
      LBracket => brackets += 1
      RBracket => if brackets > 0 { brackets -= 1 }
      LBrace | AtBrace | HashBrace => braces += 1
      RBrace => if braces > 0 { braces -= 1 }
      _ => ()
    }
  }
  (top_count == 1 && first_is_name) ||
  (top_count == 2 && first_is_name && second_is_question)
}

///|
/// An env pattern: comma-separated fields `expr = pattern`, or the shorthands
/// `$x` / `$x?` and `&f` / `&f?` for `$x = $x` / `$x = $x?` and
/// `&f = &f` / `&f = &f?`. Fields are checked left to right, each expression
/// evaluated in a frame on the matched value; extra env bindings are ignored.
fn Parser::parse_env_pattern(self : Parser) -> Pattern raise FrostError {
  self.expect(LBrace, "`{`")
  let fields : Array[(Node, Pattern)] = []
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed env pattern; expected `}`")
    }
    if self.check(Comma) {
      raise self.error("expected a field in an env pattern")
    }
    let token = self.current()
    let shorthand = match token.kind {
      DollarName(_) | AmpName(_) => {
        let next = self.next_kind()
        next is Comma ||
        next is RBrace ||
        (
          next is Question &&
          (
            self.tokens[self.pos + 2].kind is Comma ||
            self.tokens[self.pos + 2].kind is RBrace
          )
        )
      }
      _ => false
    }
    let field = if shorthand {
      let name_token = self.current()
      let name = match name_token.kind {
        DollarName(name) => "$\{name}"
        AmpName(name) => "&\{name}"
        _ => abort("a shorthand env field is a name")
      }
      self.advance()
      let node = { expr: VarRef(name), pos: name_token.position(), }
      (node, self.finish_capture(name))
    } else {
      let expr = self.parse_expression()
      self.expect(Eq, "`=` after an env field expression")
      let pattern = self.parse_pattern()
      (expr, pattern)
    }
    fields.push(field)
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete("unclosed env pattern; expected `}`")
      }
      raise self.error("expected `,` or `}` in an env pattern")
    }
  }
  if fields.is_empty() {
    raise self.error("an env pattern needs at least one field")
  }
  self.expect(RBrace, "`}`")
  PEnv(fields)
}

///|
/// Complete a capture pattern after its name, consuming a `?` when present
/// (`$x?` / `&f?` match only non-`nil` values).
fn Parser::finish_capture(self : Parser, name : String) -> Pattern {
  if self.check(Question) {
    self.advance()
    PNonNilCapture(name)
  } else {
    PCapture(name)
  }
}

///|
fn Parser::parse_pattern_primary(self : Parser) -> Pattern raise FrostError {
  let token = self.current()
  match token.kind {
    Ident(name) if name == wildcard_param => {
      self.advance()
      PWild
    }
    DollarName(name) => {
      self.advance()
      self.finish_capture("$\{name}")
    }
    AmpName(name) => {
      self.advance()
      self.finish_capture("&\{name}")
    }
    True => {
      self.advance()
      PBool(true)
    }
    False => {
      self.advance()
      PBool(false)
    }
    Nil => {
      self.advance()
      PNil
    }
    Str(text) => {
      self.advance()
      PString(text)
    }
    Number(value) => {
      self.advance()
      PNumber(value)
    }
    Minus => {
      self.advance()
      match self.current().kind {
        Number(value) => {
          self.advance()
          PNumber(-value)
        }
        _ => raise self.error("expected a number after `-` in a pattern")
      }
    }
    LParen => self.parse_parenthesized_pattern()
    AtBrace => self.parse_vector_pattern()
    HashBrace => self.parse_map_pattern()
    LBrace => self.parse_env_pattern()
    Eof => raise self.incomplete("expected a pattern, found end of input")
    _ => raise self.error("expected a pattern, found \{token.kind.describe()}")
  }
}

///|
/// Parse a parenthesized pattern, optionally carrying `with` defaults.
fn Parser::parse_parenthesized_pattern(
  self : Parser,
) -> Pattern raise FrostError {
  self.advance()
  let mut inner = self.parse_pattern()
  if self.check_word("with") {
    self.advance()
    inner = PWith(inner, self.parse_pattern_defaults(inner))
  }
  self.expect(RParen, "`)` after a pattern")
  inner
}

///|
/// Parse the comma-separated `with` defaults after `with`. A default may not
/// rebind a capture of the pattern or another default.
fn Parser::parse_pattern_defaults(
  self : Parser,
  inner : Pattern,
) -> PatternDefaults raise FrostError {
  let captures : Array[String] = []
  collect_pattern_bindings(inner, captures)
  let defaults : PatternDefaults = []
  let seen : Array[String] = []
  for ;; {
    let token = self.current()
    let name = match token.kind {
      DollarName(name) => {
        self.advance()
        "$\{name}"
      }
      AmpName(name) => {
        self.advance()
        "&\{name}"
      }
      Eof => raise self.incomplete("expected a binding after `with`")
      _ =>
        raise self.error(
          "expected a `$` or `&` name after `with`, found \{token.kind.describe()}",
        )
    }
    guard !seen.contains(name) else {
      raise syntax_at(token.position(), "duplicate binding `\{name}` in `with`")
    }
    guard !captures.contains(name) else {
      raise syntax_at(
        token.position(),
        "`with` cannot bind `\{name}`; the pattern already captures it",
      )
    }
    seen.push(name)
    self.expect(Eq, "`=` after a `with` binding")
    let value = self.parse_expression()
    defaults.push((name, value))
    if self.check(Comma) {
      self.advance()
    } else {
      break
    }
  }
  defaults
}

///|
/// One alternative of an or-pattern: a primary pattern and any `as` aliases.
fn Parser::parse_pattern_alternative(self : Parser) -> Pattern raise FrostError {
  let mut pattern = self.parse_pattern_primary()
  while self.check_word("as") {
    self.advance()
    let token = self.current()
    match token.kind {
      DollarName(name) => {
        self.advance()
        pattern = PAlias(pattern, "$\{name}")
      }
      _ =>
        raise self.error(
          "expected a `$` name after `as`, found \{token.kind.describe()}",
        )
    }
  }
  pattern
}

///|
/// Parse a pattern: alternatives joined by `|`, with `as` binding one
/// alternative and parentheses grouping a whole choice.
fn Parser::parse_pattern(self : Parser) -> Pattern raise FrostError {
  let mut pattern = self.parse_pattern_alternative()
  if self.check(Pipe) {
    let alternatives = [pattern]
    while self.check(Pipe) {
      self.advance()
      alternatives.push(self.parse_pattern_alternative())
    }
    pattern = POr(alternatives)
  }
  guard pattern_with_placement_ok(pattern, allow_with=false) else {
    raise self.error("`with` is only allowed on an alternative of `|`")
  }
  pattern
}

///|
/// Collect every name a pattern binds, including `with` defaults.
fn collect_pattern_bindings(pattern : Pattern, out : Array[String]) -> Unit {
  match pattern {
    PWild | PNil | PBool(_) | PNumber(_) | PString(_) => ()
    PCapture(name) | PNonNilCapture(name) => out.push(name)
    PAlias(inner, name) => {
      collect_pattern_bindings(inner, out)
      out.push(name)
    }
    POr(alternatives) =>
      for alternative in alternatives {
        collect_pattern_bindings(alternative, out)
      }
    PWith(inner, defaults) => {
      collect_pattern_bindings(inner, out)
      for (name, _) in defaults {
        out.push(name)
      }
    }
    PVector(prefix, rest, suffix) => {
      for item in prefix {
        collect_pattern_bindings(item, out)
      }
      if rest is VectorRestCapture(name) {
        out.push(name)
      }
      for item in suffix {
        collect_pattern_bindings(item, out)
      }
    }
    PMap(entries, _) =>
      for (_, subpattern) in entries {
        collect_pattern_bindings(subpattern, out)
      }
    PEnv(fields) =>
      for (_, subpattern) in fields {
        collect_pattern_bindings(subpattern, out)
      }
  }
}

///|
/// Whether every `with` in the pattern sits directly on an alternative of `|`.
fn pattern_with_placement_ok(pattern : Pattern, allow_with~ : Bool) -> Bool {
  match pattern {
    PWith(inner, _) =>
      allow_with && pattern_with_placement_ok(inner, allow_with=false)
    POr(alternatives) => {
      for alternative in alternatives {
        guard pattern_with_placement_ok(alternative, allow_with=true) else {
          return false
        }
      }
      true
    }
    PAlias(inner, _) => pattern_with_placement_ok(inner, allow_with=false)
    PVector(prefix, _, suffix) => {
      for item in prefix {
        guard pattern_with_placement_ok(item, allow_with=false) else {
          return false
        }
      }
      for item in suffix {
        guard pattern_with_placement_ok(item, allow_with=false) else {
          return false
        }
      }
      true
    }
    PMap(entries, _) => {
      for (_, subpattern) in entries {
        guard pattern_with_placement_ok(subpattern, allow_with=false) else {
          return false
        }
      }
      true
    }
    PEnv(fields) => {
      for (_, subpattern) in fields {
        guard pattern_with_placement_ok(subpattern, allow_with=false) else {
          return false
        }
      }
      true
    }
    _ => true
  }
}

///|
fn Parser::parse_vector_pattern(self : Parser) -> Pattern raise FrostError {
  self.expect(AtBrace, "`@{`")
  let prefix : Array[Pattern] = []
  let suffix : Array[Pattern] = []
  let mut rest = VectorRestNone
  let mut has_rest = false
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed vector pattern; expected `}`")
    }
    if self.at_dot_dot() {
      if has_rest {
        raise self.error("at most one `..` is allowed in a vector pattern")
      }
      self.advance()
      self.advance()
      let token = self.current()
      match token.kind {
        DollarName(name) => {
          self.advance()
          rest = VectorRestCapture("$\{name}")
        }
        Ident(name) if name == wildcard_param => {
          self.advance()
          rest = VectorRestIgnore
        }
        _ => rest = VectorRestIgnore
      }
      has_rest = true
    } else {
      let pattern = self.parse_pattern()
      if has_rest {
        suffix.push(pattern)
      } else {
        prefix.push(pattern)
      }
    }
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete("unclosed vector pattern; expected `}`")
      }
      raise self.error("expected `,` or `}` in vector pattern")
    }
  }
  self.expect(RBrace, "`}`")
  PVector(prefix, rest, suffix)
}

///|
fn Parser::parse_pattern_key(self : Parser) -> PatternKey raise FrostError {
  let token = self.current()
  match token.kind {
    Nil => {
      self.advance()
      PatternKeyNil
    }
    True => {
      self.advance()
      PatternKeyBool(true)
    }
    False => {
      self.advance()
      PatternKeyBool(false)
    }
    Number(value) => {
      self.advance()
      PatternKeyNumber(value)
    }
    Str(text) => {
      self.advance()
      PatternKeyString(text)
    }
    Minus => {
      self.advance()
      match self.current().kind {
        Number(value) => {
          self.advance()
          PatternKeyNumber(-value)
        }
        _ =>
          raise self.error("expected a number after `-` in a map pattern key")
      }
    }
    _ =>
      raise self.error(
        "expected a literal map key, found \{token.kind.describe()}",
      )
  }
}

///|
fn Parser::parse_map_pattern(self : Parser) -> Pattern raise FrostError {
  self.expect(HashBrace, "`#{`")
  let entries : Array[(PatternKey, Pattern)] = []
  let mut open = false
  while !self.check(RBrace) {
    if self.check(Eof) {
      raise self.incomplete("unclosed map pattern; expected `}`")
    }
    if self.at_dot_dot() {
      self.advance()
      self.advance()
      open = true
      if self.check(Comma) {
        self.advance()
      }
      if !self.check(RBrace) {
        if self.check(Eof) {
          raise self.incomplete("unclosed map pattern; expected `}`")
        }
        raise self.error("`..` must be the last item in a map pattern")
      }
      break
    }
    let key = self.parse_pattern_key()
    self.expect(Colon, "`:` between a map pattern key and pattern")
    let subpattern = self.parse_pattern()
    entries.push((key, subpattern))
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBrace) {
      if self.check(Eof) {
        raise self.incomplete("unclosed map pattern; expected `}`")
      }
      raise self.error("expected `,` or `}` in map pattern")
    }
  }
  self.expect(RBrace, "`}`")
  PMap(entries, open)
}
