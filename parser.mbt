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
/// A statement is a binding, a method binding, a function definition, an
/// expression, or a binding list such as `a = 1, &f = ref, b = 2`. An augmented
/// binding `x += 1` is parsed as `x = x + 1` and reaches the rest of the
/// pipeline as an ordinary binding. The same statement parser is used at the top
/// level and inside blocks; evaluation decides whether a binding goes into the
/// global environment or a block-local environment.
fn Parser::parse_statement(self : Parser) -> Stmt raise FrostError {
  let token = self.current()
  // `name = value` binds a value, `&name = reference` binds a method and
  // `name op= value` is sugar for `name = name op value`; all three start with
  // something that would otherwise parse as an expression.
  if token.kind is Amp &&
    self.kind_at(1) is Ident(_) &&
    self.kind_at(2).is_same(Eq) {
    let first = self.parse_method_binding()
    return self.parse_binding_tail(first)
  }
  if token.kind is Ident(name) && self.kind_at(1).is_same(Eq) {
    self.advance()
    self.advance()
    let first = self.parse_binding_value(name, false)
    return self.parse_binding_tail(first)
  }
  if token.kind is Ident(name) && self.kind_at(1) is AugOp(op) {
    self.advance()
    let op_token = self.advance_token()
    let first = self.parse_augmented_value(token, name, op, op_token)
    return self.parse_binding_tail(first)
  }
  let expression = self.parse_expression()
  if self.current().kind is AugOp(op) {
    // The sugar rebinds a name, so it needs one to rebind: a field, an index
    // or a call result has nothing to bind, and every value is immutable.
    raise self.error(
      "`\{op.symbol()}=` needs a plain name on the left, like `x \{op.symbol()}= 1`",
    )
  }
  if !self.check(Eq) {
    return Stmt::Eval(expression)
  }
  let first = self.parse_function_binding(expression)
  self.parse_binding_tail(first)
}

///|
/// Parse `&name = reference`: a method binding. The `&` belongs to the name, not
/// to the value, so the right-hand side is an ordinary expression that has to
/// produce a reference.
fn Parser::parse_method_binding(self : Parser) -> Binding raise FrostError {
  let amp = self.advance_token()
  let token = self.current()
  guard token.kind is Ident(name) else {
    raise syntax_at(
      amp.position(),
      "expected a name after `&` in a method binding",
    )
  }
  self.advance()
  guard self.check(Eq) else {
    raise self.error(
      "a method is `&name = reference`; a definition is `name(params) = expr`",
    )
  }
  self.advance()
  self.parse_binding_value(name, true)
}

///|
/// Parse the value of one binding. `method` says whether the name becomes a
/// method, which a name read calls, or an ordinary value.
fn Parser::parse_binding_value(
  self : Parser,
  name : String,
  is_method : Bool,
) -> Binding raise FrostError {
  let value = self.parse_expression()
  { name, is_method, value, }
}

///|
/// Parse the right-hand side of `name op= value` and rebuild the statement as
/// `name = name op value`. The value is one expression, so the sugar keeps
/// `op`'s precedence: `n *= 1 + 2` is `n = n * (1 + 2)`, not `n = (n * 1) + 2`.
/// The binary node carries the `op=` position, so a failing operation points at
/// the operator just as it would in the spelled-out form.
fn Parser::parse_augmented_value(
  self : Parser,
  name_token : Token,
  name : String,
  op : BinOp,
  op_token : Token,
) -> Binding raise FrostError {
  let value = self.parse_expression()
  let target = { expr: VarRef(name), pos: name_token.position(), }
  {
    name,
    is_method: false,
    value: { expr: Binary(op, target, value), pos: op_token.position(), },
  }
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
  if token.kind is Amp &&
    self.kind_at(1) is Ident(_) &&
    self.kind_at(2).is_same(Eq) {
    return self.parse_method_binding()
  }
  match token.kind {
    Eof => raise self.incomplete("expected another binding after `,`")
    Ident(name) =>
      if self.kind_at(1).is_same(Eq) {
        self.advance()
        self.advance()
        self.parse_binding_value(name, false)
      } else {
        match self.kind_at(1) {
          AugOp(op) => {
            self.advance()
            let op_token = self.advance_token()
            self.parse_augmented_value(token, name, op, op_token)
          }
          _ => self.parse_list_function_binding(token)
        }
      }
    _ => self.parse_list_function_binding(token)
  }
}

///|
/// Parse a function definition that shares its statement with other bindings,
/// such as the `f(a) = expr` in `f(a) = expr, g = 1`.
fn Parser::parse_list_function_binding(
  self : Parser,
  start : Token,
) -> Binding raise FrostError {
  let expression = self.parse_expression()
  if self.check(Eq) {
    return self.parse_function_binding(expression)
  }
  match expression.expr {
    VarRef(name) =>
      raise syntax_at(
        start.position(),
        "expected `=` after `\{name}` in a binding list",
      )
    _ => raise syntax_at(start.position(), "expected a binding after `,`")
  }
}

///|
/// Parse `f(a, b) = expr`, whose `f(a, b)` part is already parsed and whose `=`
/// has not been consumed. A zero-parameter definition `f() = expr` is a call
/// with no arguments, so it takes this path too.
fn Parser::parse_function_binding(
  self : Parser,
  expression : Node,
) -> Binding raise FrostError {
  match expression.expr {
    Call(callee, arguments) =>
      match callee.expr {
        VarRef(name) => {
          let params = self.parse_parameters(arguments)
          self.advance()
          let body = self.parse_expression()
          {
            name,
            is_method: true,
            value: { expr: FnLit(params, body), pos: expression.pos, },
          }
        }
        _ =>
          raise self.error(
            "function definition needs a simple name; write `f(a) = expr`",
          )
      }
    _ =>
      raise self.error("unexpected `=`; function definitions use `f(a) = expr`")
  }
}

///|
/// Turn the arguments of a parsed `f(...)` into parameters. `f(a, b = 1)`
/// reaches here as one positional argument and one named one; a named argument
/// becomes a parameter with a default.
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
            "function parameters must be names, like `f(a, b = expr) = ...`",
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
/// Parse a lambda parameter list: `name (= default)? (, ...)* ->`.
fn Parser::parse_lambda_params(self : Parser) -> Array[Param] raise FrostError {
  let params : Array[Param] = []
  if self.check(Arrow) {
    self.advance()
    return params
  }
  while true {
    let token = self.current()
    match token.kind {
      Ident(name) => {
        self.advance()
        let default = if self.check(Eq) {
          self.advance()
          Some(self.parse_expression())
        } else {
          None
        }
        self.add_parameter(params, name, default)
      }
      _ =>
        raise self.error(
          "expected a lambda parameter name, found \{token.kind.describe()}",
        )
    }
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
/// `f $ x` applies `f` to everything to its right: `$` binds loosest and is
/// right associative, so `f $ g $ x` is `f(g(x))`. When the left side is
/// already a call, the argument is appended to it instead, so `f(a) $ b` means
/// `f(a, b)`. A block on the right is an ordinary value, like any other
/// argument; only a trailing block becomes a zero-argument lambda.
fn Parser::parse_dollar(self : Parser) -> Node raise FrostError {
  let left = self.parse_or()
  if self.check(Dollar) {
    let token = self.advance_token()
    let right = self.parse_dollar()
    let argument : Arg[Node] = { name: None, value: right, }
    match left.expr {
      Call(callee, arguments) => {
        arguments.push(argument)
        return { expr: Call(callee, arguments), pos: left.pos, }
      }
      MethodCall(receiver, name, name_pos, arguments) => {
        arguments.push(argument)
        return {
          expr: MethodCall(receiver, name, name_pos, arguments),
          pos: left.pos,
        }
      }
      FieldAccess(receiver, name, name_pos) =>
        return {
          expr: MethodCall(receiver, name, name_pos, [argument]),
          pos: left.pos,
        }
      _ => ()
    }
    return { expr: Apply(left, right), pos: token.position(), }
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
  } else if self.check(Amp) {
    // `&` names a method, and a dotted one is written `receiver.&name`, so the
    // prefix form takes a plain name: `&f`. A computed expression is evaluated
    // normally, so `&{ f }`, `&(1 + 2)` and `&xs.map` are errors.
    self.advance()
    let operand = self.parse_call()
    match operand.expr {
      VarRef(_) => { expr: Quote(operand), pos: token.position(), }
      FieldAccess(_, _, _) =>
        raise syntax_at(
          token.position(),
          "`&` takes a name; write `receiver.&name` for a field",
        )
      _ =>
        raise syntax_at(
          token.position(),
          "`&` expects a method name, like `&f`",
        )
    }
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
/// Only a name, an existing call or a field access can take a trailing lambda.
/// This keeps `f { ... }` and `f(a) { ... }` unambiguous without turning
/// arbitrary expressions followed by a block into calls.
fn can_take_trailing_lambda(expression : Node) -> Bool {
  match expression.expr {
    VarRef(_) | Call(_, _) | MethodCall(_, _, _, _) | FieldAccess(_, _, _) =>
      true
    _ => false
  }
}

///|
/// Parse the postfix operations of a call in one loop: argument lists, UFCS
/// method calls and trailing lambdas. Keeping them in one loop is what lets a
/// trailing lambda be followed by another method call:
/// `[1].map { x -> x }.rev()`.
fn Parser::parse_call(self : Parser) -> Node raise FrostError {
  let mut expression = self.parse_primary()
  while true {
    if self.check(LParen) {
      let pos = expression.pos
      let arguments = self.parse_arguments()
      expression = { expr: Call(expression, arguments), pos, }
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
        expr: MethodCall(expression, "get", bracket.position(), [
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
/// zero-argument lambda.
fn Parser::parse_trailing_lambda(
  self : Parser,
  expression : Node,
) -> Node raise FrostError {
  let block = self.parse_block()
  let lambda = lambda_from_block(block)
  match expression.expr {
    VarRef(_) =>
      {
        expr: Call(expression, [{ name: None, value: lambda, }]),
        pos: expression.pos,
      }
    Call(callee, arguments) => {
      arguments.push({ name: None, value: lambda, })
      { expr: Call(callee, arguments), pos: expression.pos, }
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
    _ => expression
  }
}

///|
/// What a `.` introduces: a call, a field access, or a block to run in the
/// receiver's scope.
///
/// * `receiver.name(arguments)` is the UFCS form of a call: it means
///   `name(receiver, arguments)`, with `name` read from the builtin method table
///   before the environment at the call site. A block that follows becomes the
///   last argument, which is what makes `xs.map { x -> x * 2 }` work.
/// * `receiver.name` without parentheses parses as `FieldAccess`. On a value
///   other than an env it still means the zero-argument call `name(receiver)`;
///   on an env it reads the field, or calls it when the field holds a function.
/// * `&name` is `Quote`: the reference of a plain method name.
/// * `receiver.&name` is `Quote` of a field access: the same reference, written
///   where the method name is.
/// * `receiver.{ statements }` is `With`: an env hands its bindings to the body,
///   and any other value heads a frame that binds it as `self`.
fn Parser::parse_method_call(
  self : Parser,
  receiver : Node,
) -> Node raise FrostError {
  self.advance()
  if self.check(Amp) {
    let amp = self.advance_token()
    let name_token = self.current()
    guard name_token.kind is Ident(name) else {
      raise syntax_at(amp.position(), "expected a method name after `.&`")
    }
    self.advance()
    let field : Node = {
      expr: FieldAccess(receiver, name, name_token.position()),
      pos: receiver.pos,
    }
    return { expr: Quote(field), pos: amp.position(), }
  }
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
    Ident(name) => {
      self.advance()
      if self.check(LParen) {
        let arguments = self.parse_arguments()
        {
          expr: MethodCall(receiver, name, token.position(), arguments),
          pos: receiver.pos,
        }
      } else {
        {
          expr: FieldAccess(receiver, name, token.position()),
          pos: receiver.pos,
        }
      }
    }
    Eof => raise self.incomplete("expected a method name after `.`")
    _ =>
      raise self.error(
        "expected a method name after `.`, found \{token.kind.describe()}",
      )
  }
}

///|
/// One call argument. `name = value` is a named argument. A block argument is
/// an ordinary value — `f({ 41 + 1 })` passes `42` — because only a trailing
/// block becomes a zero-argument lambda.
fn Parser::parse_argument(self : Parser) -> Arg[Node] raise FrostError {
  let token = self.current()
  if token.kind is Ident(name) && self.kind_at(1).is_same(Eq) {
    self.advance()
    self.advance()
    let value = self.parse_expression()
    { name: Some(name), value, }
  } else {
    { name: None, value: self.parse_expression(), }
  }
}

///|
fn Parser::parse_arguments(self : Parser) -> Array[Arg[Node]] raise FrostError {
  self.expect(LParen, "`(`")
  let arguments : Array[Arg[Node]] = []
  while !self.check(RParen) {
    if self.check(Eof) {
      raise self.incomplete("unclosed argument list; expected `)`")
    }
    arguments.push(self.parse_argument())
    if self.check(Comma) {
      self.advance()
    } else if !self.check(RParen) {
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
    Ident(name) =>
      if self.kind_at(1).is_same(Eq) {
        raise self.error(
          "bindings are statements; put `name = value;` inside a block",
        )
      } else {
        self.advance()
        { expr: VarRef(name), pos: token.position(), }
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
    } else if !self.check(RBracket) {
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
    } else if !self.check(RBrace) {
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
