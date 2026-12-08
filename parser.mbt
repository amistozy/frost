///|
/// Recursive-descent parser for Frost.
///
/// Expressions are parsed with the usual precedence ladder:
/// `||` < `&&` < equality < comparison < additive < multiplicative < unary <
/// call < primary. A block parses statements until `}`; the same statement
/// parser is used at the top level and inside blocks.
priv struct Parser {
  tokens : Array[Token]
  mut pos : Int32
}

///|
fn Parser::current(self : Parser) -> Token {
  self.tokens[self.pos]
}

///|
fn Parser::kind_at(self : Parser, offset : Int32) -> TokenKind {
  let index = self.pos + offset
  if index < self.tokens.length() {
    self.tokens[index].kind
  } else {
    Eof
  }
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
  let index = self.pos - 1
  if index >= 0 && index < self.tokens.length() {
    self.tokens[index].kind.is_same(RBrace)
  } else {
    false
  }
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
  let parser = { tokens, pos: 0, }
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
/// `&g = { $x -> $x }`. `$a += 1` is parsed as `$a = $a + 1`. The same statement
/// parser is used at the top level and inside blocks; evaluation decides whether a
/// binding goes into the global environment or a block-local environment.
fn Parser::parse_statement(self : Parser) -> Stmt raise FrostError {
  let token = self.current()
  if token.kind is DollarName(_) &&
    (self.kind_at(1).is_same(Eq) || self.kind_at(1) is AugOp(_)) {
    let first = self.parse_value_binding()
    return self.parse_binding_tail(first)
  }
  if token.kind is AmpName(_) && self.kind_at(1).is_same(Eq) {
    let first = self.parse_function_name_binding()
    return self.parse_binding_tail(first)
  }
  let expression = self.parse_expression()
  if self.current().kind is AugOp(op) {
    // Only a value name holds something to add to, and every value is
    // immutable, so a call result has nowhere to go.
    raise self.error(
      "`\{op.symbol()}=` takes a value name on the left, like `$x \{op.symbol()}= 1`",
    )
  }
  if !self.check(Eq) {
    return Stmt::Eval(expression)
  }
  let first = self.parse_function_binding(expression)
  self.parse_binding_tail(first)
}

///|
/// Parse `$x = value` or `$x op= value`: the only place a value name is bound.
/// The augmented form is rebuilt as `$x = $x op value` with one expression on the
/// right, so the operator keeps its precedence and the binary node carries the
/// `op=` position.
fn Parser::parse_value_binding(self : Parser) -> Binding raise FrostError {
  let name_token = self.advance_token()
  guard name_token.kind is DollarName(name) else {
    raise syntax_at(name_token.position(), "expected a value name like `$x`")
  }
  let name = "$" + name
  if self.check(Eq) {
    self.advance()
    return { name, value: self.parse_expression(), }
  }
  let op_token = self.advance_token()
  guard op_token.kind is AugOp(op) else {
    raise syntax_at(
      op_token.position(),
      "expected `=` or an augmented operator after `\{name}`",
    )
  }
  let value = self.parse_expression()
  let target = { expr: VarRef(name), pos: name_token.position(), }
  {
    name,
    value: { expr: Binary(op, target, value), pos: op_token.position(), },
  }
}

///|
/// Parse `&f = value`: a function name. The value is checked to be a function
/// when the binding runs, so a `&` name never holds anything else.
fn Parser::parse_function_name_binding(
  self : Parser,
) -> Binding raise FrostError {
  let name_token = self.advance_token()
  guard name_token.kind is AmpName(name) else {
    raise syntax_at(name_token.position(), "expected a function name like `&f`")
  }
  guard self.check(Eq) else {
    raise self.error("a function name is bound with `&f = expr`")
  }
  self.advance()
  { name: "&" + name, value: self.parse_expression(), }
}

///|
/// Continue a binding statement after its first binding. Each `,` starts
/// another `name = value`, `&name = reference` or `f(a) = expr` element, and a
/// statement with more than one element becomes `BindMany`.
fn Parser::parse_binding_tail(
  self : Parser,
  first : Binding,
) -> Stmt raise FrostError {
  let bindings = [first]
  while self.check(Comma) {
    self.advance()
    let start = self.current()
    let element = self.parse_binding_element()
    if bindings.any(binding => binding.name == element.name) {
      raise syntax_at(
        start.position(),
        "duplicate binding `\{element.name}` in one statement",
      )
    }
    bindings.push(element)
  }
  if bindings.length() == 1 {
    Stmt::Bind(first)
  } else {
    Stmt::BindMany(bindings)
  }
}

///|
/// Parse one element of a binding list, after its `,` has been consumed.
fn Parser::parse_binding_element(self : Parser) -> Binding raise FrostError {
  let token = self.current()
  match token.kind {
    Eof => raise self.incomplete("expected another binding after `,`")
    DollarName(_) =>
      if self.kind_at(1).is_same(Eq) || self.kind_at(1) is AugOp(_) {
        self.parse_value_binding()
      } else {
        raise self.error("a value name is bound with `$x = expr`")
      }
    AmpName(_) =>
      if self.kind_at(1).is_same(Eq) {
        self.parse_function_name_binding()
      } else {
        raise self.error("a function name is bound with `&f = expr`")
      }
    _ => self.parse_list_function_binding(token)
  }
}

///|
/// Parse a definition that shares its statement with other bindings, such as the
/// `f($x) = $x` in `f($x) = $x, $a = 1`.
fn Parser::parse_list_function_binding(
  self : Parser,
  start : Token,
) -> Binding raise FrostError {
  let expression = self.parse_expression()
  if self.check(Eq) {
    return self.parse_function_binding(expression)
  }
  raise syntax_at(start.position(), "expected a binding after `,`")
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
  { name, value, }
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
  let mut index = self.pos
  while index < self.tokens.length() {
    match self.tokens[index].kind {
      Arrow => if depth == 0 { return true }
      LParen | LBracket | LBrace | HashBrace => depth += 1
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
    index += 1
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
      MethodCall(receiver, name, name_pos, arguments) => {
        arguments.push(argument)
        return {
          expr: MethodCall(receiver, name, name_pos, arguments),
          pos: left.pos,
        }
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
    let op = if token.kind.is_same(Lt) {
      BinOp::Lt
    } else if token.kind.is_same(Le) {
      BinOp::Le
    } else if token.kind.is_same(Gt) {
      BinOp::Gt
    } else {
      BinOp::Ge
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
    let op = if token.kind.is_same(Star) {
      Mul
    } else if token.kind.is_same(Slash) {
      Div
    } else {
      Mod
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
/// Only a name call, a method call or a field access can take a trailing lambda.
/// This keeps `f { ... }` and `f(a) { ... }` unambiguous without turning
/// arbitrary expressions followed by a block into calls.
fn can_take_trailing_lambda(expression : Node) -> Bool {
  match expression.expr {
    Call(_, _) | MethodCall(_, _, _, _) | FieldAccess(_, _, _) => true
    _ => false
  }
}

///|
/// Parse the postfix operations of a call in one loop: method calls, indexing and
/// trailing lambdas. A call itself is only ever built from a name, so an
/// argument list here means an expression is being called and is an error.
fn Parser::parse_call(self : Parser) -> Node raise FrostError {
  let mut expression = self.parse_primary()
  while true {
    if self.check(LParen) {
      raise self.error(
        "cannot call an expression; give it a name, like `&h = ...`, and call `h`",
      )
    } else if self.check(Dot) {
      expression = self.parse_method_call(expression)
    } else if self.check(LBracket) {
      // `xs[i]` is sugar for `xs.get(i)`, so it follows the same rules: a
      // missing index or key is `nil`, and the name `get` resolves like any
      // other method name at the call site.
      let bracket = self.advance_token()
      let index = self.parse_expression()
      self.expect(RBracket, "`]`")
      expression = {
        expr: MethodCall(expression, "&get", bracket.position(), [
          { name: None, value: index, },
        ]),
        pos: expression.pos,
      }
    } else if self.check(LBrace) && can_take_trailing_lambda(expression) {
      expression = self.parse_trailing_lambda(expression)
    } else {
      break
    }
  }
  expression
}

///|
/// Append the block that follows a call as its last argument: a block with
/// `->` parameters stays a parameterized lambda, a plain block becomes a
/// zero-argument lambda. `can_take_trailing_lambda` already admitted the
/// expression, so only the three call shapes arrive here.
fn Parser::parse_trailing_lambda(
  self : Parser,
  expression : Node,
) -> Node raise FrostError {
  let block = self.parse_block()
  let lambda = lambda_from_block(block)
  match expression.expr {
    Call(name, arguments) => {
      arguments.push({ name: None, value: lambda, })
      { expr: Call(name, arguments), pos: expression.pos, }
    }
    MethodCall(receiver, name, name_pos, arguments) => {
      arguments.push({ name: None, value: lambda, })
      {
        expr: MethodCall(receiver, name, name_pos, arguments),
        pos: expression.pos,
      }
    }
    FieldAccess(receiver, name, name_pos) =>
      {
        expr: MethodCall(receiver, name, name_pos, [
          { name: None, value: lambda, },
        ]),
        pos: expression.pos,
      }
    _ => abort("a trailing block attaches to a call, a method call or a field")
  }
}

///|
/// What a `.` introduces: a name call, a field read, or a block to run in the
/// receiver's scope.
///
/// * `receiver.name(arguments)` calls the function `&name` with the receiver
///   bound to `$self`, reading `&name` from the builtin table before the call
///   site. A block that follows becomes the last argument, which is what makes
///   `xs.map { $x -> $x * 2 }` work.
/// * `receiver.name` without parentheses is the same call with no arguments,
///   which is how `xs.rev` and `"a".upper` are written.
/// * `receiver.$x` reads a value field and `receiver.&f` a function field.
/// * `receiver.{ statements }` is `With`: an env hands its bindings to the body,
///   and any other value heads a frame that binds it as `$self`.
fn Parser::parse_method_call(
  self : Parser,
  receiver : Node,
) -> Node raise FrostError {
  self.advance()
  let token = self.current()
  match token.kind {
    LBrace => {
      let body = self.parse_block()
      if body.expr is FnLit(_, _) {
        raise syntax_at(
          token.position(),
          "a `.{ }` body is a block, not a lambda; drop the `->`",
        )
      }
      { expr: With(receiver, body), pos: receiver.pos, }
    }
    DollarName(name) => {
      self.advance()
      {
        expr: FieldAccess(receiver, "$" + name, token.position()),
        pos: receiver.pos,
      }
    }
    AmpName(name) => {
      self.advance()
      {
        expr: FieldAccess(receiver, "&" + name, token.position()),
        pos: receiver.pos,
      }
    }
    Ident(name) => {
      self.advance()
      let arguments = if self.check(LParen) {
        self.parse_arguments()
      } else {
        []
      }
      {
        expr: MethodCall(receiver, "&" + name, token.position(), arguments),
        pos: receiver.pos,
      }
    }
    Eof => raise self.incomplete("expected a name after `.`")
    _ =>
      raise self.error(
        "expected a name after `.`, found \{token.kind.describe()}",
      )
  }
}

///|
/// One call argument. A binding stands where an argument goes: `$x = 1` is a
/// named value argument, `&f = expr` a named function one, and the definition
/// form `f($x) = $x` passes `&f` with the meaning it has as a statement. A block
/// argument is an ordinary value — `f({ 41 + 1 })` passes `42` — because only a
/// trailing block becomes a zero-argument lambda.
fn Parser::parse_argument(self : Parser) -> Arg[Node] raise FrostError {
  let token = self.current()
  if token.kind is DollarName(_) && self.kind_at(1).is_same(Eq) {
    return self.parse_named_argument("$")
  }
  if token.kind is AmpName(_) && self.kind_at(1).is_same(Eq) {
    return self.parse_named_argument("&")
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
/// Parse a named argument whose name carries a sigil: `$x = value` or
/// `&f = value`. The `=` has not been consumed yet.
fn Parser::parse_named_argument(
  self : Parser,
  sigil : String,
) -> Arg[Node] raise FrostError {
  let token = self.advance_token()
  let name = match token.kind {
    DollarName(name) => name
    AmpName(name) => name
    _ => raise syntax_at(token.position(), "expected a name before `=`")
  }
  self.advance()
  { name: Some(sigil + name), value: self.parse_expression(), }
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
    Str(value) => {
      self.advance()
      { expr: StringLit(value), pos: token.position(), }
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
    Ident(_) => self.parse_identifier_call()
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
    LBracket => self.parse_list_literal()
    HashBrace => self.parse_map_literal()
    LBrace => self.parse_block()
    If => self.parse_if()
    Eof => raise self.incomplete("expected an expression, found end of input")
    _ =>
      raise self.error("expected an expression, found \{token.kind.describe()}")
  }
}

///|
fn Parser::parse_list_literal(self : Parser) -> Node raise FrostError {
  let start = self.expect_token(LBracket, "`[`")
  let items = []
  while !self.check(RBracket) {
    if self.check(Eof) {
      raise self.incomplete("unclosed vector literal; expected `]`")
    }
    items.push(self.parse_expression())
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RBracket) && !self.check(Eof) {
      // End of input is an unfinished literal, not a wrong one.
      raise self.error("expected `,` or `]` in vector literal")
    }
  }
  self.expect(RBracket, "`]`")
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
/// Parse a bare name: a call of `&name`. The argument list is optional, and a
/// call is the only thing a bare name can mean.
fn Parser::parse_identifier_call(self : Parser) -> Node raise FrostError {
  let token = self.advance_token()
  guard token.kind is Ident(name) else {
    raise syntax_at(token.position(), "expected a name")
  }
  let arguments : Array[Arg[Node]] = if self.check(LParen) {
    self.parse_arguments()
  } else {
    []
  }
  { expr: Call("&" + name, arguments), pos: token.position(), }
}
