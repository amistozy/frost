///|
/// The lexical categories of Frost.
///
/// Frost is expression oriented: blocks, bindings, lambdas and function
/// definitions all evaluate to values. The token set is deliberately small so
/// the whole language fits in a few readable files.
priv enum TokenKind {
  Number(Double)
  Str(String)
  /// A relative module path expression: `./math` or `../shared/util`.
  Path(String)
  Ident(String)
  /// A value name: `$x`.
  DollarName(String)
  /// An `&` name: `&f`.
  AmpName(String)
  If
  Else
  Is
  And
  Then
  As
  With
  True
  False
  Nil
  /// The subject: `self`. A keyword, so it can never be a name.
  Self
  LParen
  RParen
  LBrace
  RBrace
  LBracket
  RBracket
  HashBrace
  /// `@{`: one token, so `@ {` stays an error.
  AtBrace
  Comma
  Semicolon
  Colon
  Dot
  /// `.=`: one token, so `. =` stays an error.
  DotEq
  Plus
  Minus
  Star
  Slash
  Percent
  /// `+=`, `-=`, `*=`, `/=`, `%=`: one token each, so `x + = 1` stays an error.
  AugOp(BinOp)
  Eq
  EqEq
  NotEq
  Lt
  Le
  Gt
  Ge
  AndAnd
  OrOr
  /// `|`: one alternative of an or-pattern.
  Pipe
  Bang
  Arrow
  /// `=>`: a definition whose body runs at once, `f($i = 10) => { ... }`.
  FatArrow
  /// `<-`: the rest of the block is the last argument of the call after it.
  LeftArrow
  Dollar
  /// `^`: the ambient-access prefix, as in `^$x` or `^f(...)`.
  Caret
  /// `?`: starts `?(expr, ...)`, the labelled interpolation.
  Question
  Eof
}

///|
/// A token together with where it starts and ends. Positions are one based and
/// are used for both syntax and runtime diagnostics; the offsets are the source
/// range the token covers, which is how `?(x + 1)` labels itself with the text of
/// its expression.
priv struct Token {
  kind : TokenKind
  line : Int32
  col : Int32
  /// Which registered source the token came from; 0 is the top-level source.
  source : Int32
  /// The offset of the token's first character, and of the one past its last.
  start : Int32
  end : Int32
}

///|
/// Where this token starts, for diagnostics.
fn Token::position(self : Token) -> Position {
  Position::with_source(self.line, self.col, self.source)
}

///|
/// Human readable description used in parser errors.
fn TokenKind::describe(self : TokenKind) -> String {
  match self {
    Number(_) => "a number"
    Str(_) => "a string"
    Path(path) => "a module path `\{path}`"
    Ident(name) => "identifier `\{name}`"
    DollarName(name) => "value name `$\{name}`"
    AmpName(name) => "`&` name `&\{name}`"
    If => "`if`"
    Else => "`else`"
    Is => "`is`"
    And => "`and`"
    Then => "`then`"
    As => "`as`"
    With => "`with`"
    True => "`true`"
    False => "`false`"
    Nil => "`nil`"
    Self => "`self`"
    LParen => "`(`"
    RParen => "`)`"
    LBrace => "`{`"
    RBrace => "`}`"
    LBracket => "`[`"
    RBracket => "`]`"
    HashBrace => "`#{`"
    AtBrace => "`@{`"
    Comma => "`,`"
    Semicolon => "`;`"
    Colon => "`:`"
    Dot => "`.`"
    DotEq => "`.=`"
    Plus => "`+`"
    Minus => "`-`"
    Star => "`*`"
    Slash => "`/`"
    Percent => "`%`"
    AugOp(op) => "`\{op.symbol()}=`"
    Eq => "`=`"
    EqEq => "`==`"
    NotEq => "`!=`"
    Lt => "`<`"
    Le => "`<=`"
    Gt => "`>`"
    Ge => "`>=`"
    AndAnd => "`&&`"
    OrOr => "`||`"
    Pipe => "`|`"
    Bang => "`!`"
    Arrow => "`->`"
    FatArrow => "`=>`"
    LeftArrow => "`<-`"
    Dollar => "`$`"
    Caret => "`^`"
    Question => "`?`"
    Eof => "end of input"
  }
}

///|
/// Whether this token is a name: a value name `$x` or an `&` name `&f`. The two
/// sigils are the only names the language has, so this is what a parameter list
/// is made of.
fn TokenKind::is_name(self : TokenKind) -> Bool {
  match self {
    DollarName(_) | AmpName(_) => true
    _ => false
  }
}

///|
/// Compare a token with an expected punctuation/keyword token. The payload
/// carrying tokens (numbers, strings, identifiers) never match here; callers
/// inspect those with pattern matching instead.
fn TokenKind::is_same(self : TokenKind, other : TokenKind) -> Bool {
  match (self, other) {
    (If, If)
    | (Else, Else)
    | (Is, Is)
    | (And, And)
    | (Then, Then)
    | (As, As)
    | (With, With)
    | (True, True)
    | (False, False)
    | (Nil, Nil)
    | (Self, Self)
    | (LParen, LParen)
    | (RParen, RParen)
    | (LBrace, LBrace)
    | (RBrace, RBrace)
    | (LBracket, LBracket)
    | (RBracket, RBracket)
    | (HashBrace, HashBrace)
    | (AtBrace, AtBrace)
    | (Comma, Comma)
    | (Semicolon, Semicolon)
    | (Colon, Colon)
    | (Dot, Dot)
    | (DotEq, DotEq)
    | (Plus, Plus)
    | (Minus, Minus)
    | (Star, Star)
    | (Slash, Slash)
    | (Percent, Percent)
    | (Eq, Eq)
    | (EqEq, EqEq)
    | (NotEq, NotEq)
    | (Lt, Lt)
    | (Le, Le)
    | (Gt, Gt)
    | (Ge, Ge)
    | (AndAnd, AndAnd)
    | (OrOr, OrOr)
    | (Pipe, Pipe)
    | (Bang, Bang)
    | (Arrow, Arrow)
    | (FatArrow, FatArrow)
    | (LeftArrow, LeftArrow)
    | (Dollar, Dollar)
    | (Caret, Caret)
    | (Question, Question)
    | (Eof, Eof) => true
    _ => false
  }
}

///|
priv struct Lexer {
  src : StringView
  source : Int32
  mut pos : Int32
  mut line : Int32
  mut col : Int32
}

///|
/// Build a lexer at the start of `src`, whose tokens belong to `source`.
fn Lexer::new(src : StringView, source : Int32) -> Lexer {
  { src, source, pos: 0, line: 1, col: 1, }
}

///|
/// Current code unit, or `0` at end of input. Frost's syntax is ASCII, so
/// code-unit level scanning is enough outside string literals.
fn Lexer::peek(self : Lexer) -> UInt16 {
  self.src.get(self.pos).unwrap_or(0)
}

///|
/// Code unit `offset` ahead of the current position, or `0` past the end.
fn Lexer::peek_at(self : Lexer, offset : Int32) -> UInt16 {
  self.src.get(self.pos + offset).unwrap_or(0)
}

///|
/// Consume one code unit and maintain line and column counters.
fn Lexer::advance(self : Lexer) -> Unit {
  guard self.src.get(self.pos) is Some(c) else { return }
  if c == '\n' {
    self.line += 1
    self.col = 1
  } else {
    self.col += 1
  }
  self.pos += 1
}

///|
/// Whether `c` is an ASCII decimal digit.
fn is_digit(c : UInt16) -> Bool {
  match c {
    '0'..<='9' => true
    _ => false
  }
}

///|
/// Whether `c` can start an identifier.
fn is_ident_start(c : UInt16) -> Bool {
  match c {
    'a'..<='z' | 'A'..<='Z' | '_' => true
    _ => false
  }
}

///|
/// Whether `c` can continue an identifier.
fn is_ident_continue(c : UInt16) -> Bool {
  is_ident_start(c) || is_digit(c)
}

///|
/// Scan an identifier word, answering it as a view of the source.
fn Lexer::scan_word(self : Lexer) -> StringView {
  let start = self.pos
  while is_ident_continue(self.peek()) {
    self.advance()
  }
  self.src[start:self.pos]
}

///|
/// Scan a keyword or identifier, matching keywords without allocating.
fn Lexer::scan_ident(self : Lexer) -> TokenKind {
  // Matching the view keeps keywords allocation free; only a real identifier
  // needs a string of its own.
  let text = self.scan_word()
  match text {
    "if" => If
    "else" => Else
    "is" => Is
    "and" => And
    "then" => Then
    "as" => As
    "with" => With
    "true" => True
    "false" => False
    "nil" => Nil
    "self" => Self
    _ => Ident(text.to_owned())
  }
}

///|
/// Whether a character can appear in a relative module path. The path ends at
/// whitespace or punctuation outside this set, so `./math;` and
/// `if! ./math is { ... }` both end at `math`.
fn is_path_char(c : UInt16) -> Bool {
  is_ident_continue(c) || c == '.' || c == '/' || c == '-'
}

///|
/// A relative module path expression: `./math` or `../shared/util`. The
/// `.frost` suffix and a trailing `/` are not part of the syntax; the loader
/// resolves the name to a file or a directory entry.
fn Lexer::scan_module_path(self : Lexer) -> TokenKind raise FrostError {
  let position = Position::with_source(self.line, self.col, self.source)
  let start = self.pos
  while is_path_char(self.peek()) {
    self.advance()
  }
  let path = self.src[start:self.pos].to_owned()
  if path.has_suffix("/") {
    raise syntax_at(
      position,
      "module paths do not end with `/`; write `\{path[:path.length() - 1]}`",
    )
  }
  if path.has_suffix(".frost") {
    raise syntax_at(
      position,
      "module paths omit the `.frost` extension; write `\{path[:path.length() - 6]}`",
    )
  }
  // `scan_module_path` only starts on `./` or `../`, so a `/` is present.
  let name = path[path.rev_find("/").unwrap() + 1:]
  if name.is_empty() || name == "." || name == ".." {
    raise syntax_at(position, "module path needs a name, like `./math`")
  }
  Path(path)
}

///|
/// Scan a decimal or exponent number and parse its value.
fn Lexer::scan_number(self : Lexer) -> TokenKind raise FrostError {
  let start_line = self.line
  let start_col = self.col
  let start = self.pos
  while is_digit(self.peek()) {
    self.advance()
  }
  if self.peek() == '.' && is_digit(self.peek_at(1)) {
    self.advance()
    while is_digit(self.peek()) {
      self.advance()
    }
  }
  if self.peek() == 'e' || self.peek() == 'E' {
    let mut next = self.pos + 1
    if self.src.get(next) is Some(c) && (c == '+' || c == '-') {
      next += 1
    }
    if self.src.get(next) is Some(c) && is_digit(c) {
      self.advance()
      if self.peek() == '+' || self.peek() == '-' {
        self.advance()
      }
      while is_digit(self.peek()) {
        self.advance()
      }
    }
  }
  let text = self.src[start:self.pos]
  let value : Double = @string.parse_double(text) catch {
    _ =>
      raise syntax_at(
        Position::with_source(start_line, start_col, self.source),
        "malformed number `\{text}`",
      )
  }
  Number(value)
}

///|
/// The syntax error for a string literal that ends before its closing quote.
fn unterminated_string_error(
  source : Int32,
  line : Int32,
  column : Int32,
) -> FrostError {
  syntax_at(
    Position::with_source(line, column, source),
    "unterminated string literal",
  )
}

///|
/// Scan a quoted string with escapes; an unclosed string is a syntax error.
fn Lexer::scan_string(self : Lexer) -> TokenKind raise FrostError {
  let start_line = self.line
  let start_col = self.col
  self.advance()
  let buffer = StringBuilder()
  let mut chunk_start = self.pos
  while self.pos < self.src.length() {
    let c = self.peek()
    if c == '"' {
      buffer.write_stringview(self.src[chunk_start:self.pos])
      self.advance()
      return Str(buffer.to_string())
    } else if c == '\\' {
      buffer.write_stringview(self.src[chunk_start:self.pos])
      let escape_line = self.line
      let escape_col = self.col
      self.advance()
      let escaped = self.peek()
      match escaped {
        '\n' | 0 =>
          raise unterminated_string_error(self.source, start_line, start_col)
        'n' => buffer.write_char('\n')
        't' => buffer.write_char('\t')
        'r' => buffer.write_char('\r')
        '\\' => buffer.write_char('\\')
        '"' => buffer.write_char('"')
        '\'' => buffer.write_char('\'')
        _ => {
          let found : Char = escaped.to_char().unwrap_or('?')
          raise syntax_at(
            Position::with_source(escape_line, escape_col, self.source),
            "unknown escape sequence `\\\{found}`",
          )
        }
      }
      self.advance()
      chunk_start = self.pos
    } else if c == '\n' {
      raise syntax_at(
        Position::with_source(start_line, start_col, self.source),
        "unterminated string literal (use `\\n` for a newline)",
      )
    } else {
      self.advance()
    }
  }
  raise unterminated_string_error(self.source, start_line, start_col)
}

///|
/// Consume the current code unit when it equals `expected`.
fn Lexer::advance_if(self : Lexer, expected : UInt16) -> Bool {
  guard self.peek() == expected else { return false }
  self.advance()
  true
}

///|
/// One character of punctuation: consume it and answer the token it spells.
fn Lexer::consume(self : Lexer, kind : TokenKind) -> TokenKind {
  self.advance()
  kind
}

///|
/// A token that grows into another one when `=` follows it: `.` is `Dot` and
/// `.=` is `DotEq`, `+` is `Plus` and `+=` is `AugOp(Add)`, `=` is `Eq` and `==`
/// is `EqEq`. The plain token is answered when the next character is not `=`.
fn Lexer::consume_with_eq(
  self : Lexer,
  plain : TokenKind,
  equal : TokenKind,
) -> TokenKind {
  self.advance()
  if self.advance_if('=') {
    equal
  } else {
    plain
  }
}

///|
/// Scan one punctuation token or string literal.
fn Lexer::scan_punct(self : Lexer) -> TokenKind raise FrostError {
  let line = self.line
  let col = self.col
  let c = self.peek()
  match c {
    '"' => self.scan_string()
    '(' => self.consume(LParen)
    ')' => self.consume(RParen)
    '{' => self.consume(LBrace)
    '}' => self.consume(RBrace)
    '[' => self.consume(LBracket)
    ']' => self.consume(RBracket)
    ',' => self.consume(Comma)
    ';' => self.consume(Semicolon)
    ':' => self.consume(Colon)
    '.' =>
      if self.peek_at(1) == '/' ||
        (self.peek_at(1) == '.' && self.peek_at(2) == '/') {
        self.scan_module_path()
      } else {
        self.consume_with_eq(Dot, DotEq)
      }
    '+' => self.consume_with_eq(Plus, AugOp(Add))
    '-' => {
      self.advance()
      if self.advance_if('>') {
        Arrow
      } else if self.advance_if('=') {
        AugOp(Sub)
      } else {
        Minus
      }
    }
    '*' => self.consume_with_eq(Star, AugOp(Mul))
    '/' => self.consume_with_eq(Slash, AugOp(Div))
    '%' => self.consume_with_eq(Percent, AugOp(Mod))
    '$' => {
      self.advance()
      // A `$` glued to a name starts a value name; a lone `$` applies a
      // function to everything on its right.
      if is_ident_start(self.peek()) {
        let text = self.scan_word()
        if text == "self" {
          raise syntax_at(
            Position::with_source(line, col, self.source),
            "`$self` is not a name any more; write `self`",
          )
        }
        DollarName(text.to_owned())
      } else {
        Dollar
      }
    }
    '#' => {
      self.advance()
      if self.advance_if('{') {
        HashBrace
      } else {
        raise syntax_at(
          Position::with_source(line, col, self.source),
          "expected `#{` to start a map literal",
        )
      }
    }
    '@' => {
      self.advance()
      if self.advance_if('{') {
        AtBrace
      } else {
        raise syntax_at(
          Position::with_source(line, col, self.source),
          "expected `@{` to start a vector literal",
        )
      }
    }
    '=' => {
      self.advance()
      if self.advance_if('>') {
        FatArrow
      } else if self.advance_if('=') {
        EqEq
      } else {
        Eq
      }
    }
    '!' => self.consume_with_eq(Bang, NotEq)
    '<' => {
      self.advance()
      if self.advance_if('-') {
        LeftArrow
      } else if self.advance_if('=') {
        Le
      } else {
        Lt
      }
    }
    '>' => self.consume_with_eq(Gt, Ge)
    '&' => {
      self.advance()
      if self.advance_if('&') {
        AndAnd
      } else if is_ident_start(self.peek()) {
        let text = self.scan_word()
        if text == "self" {
          raise syntax_at(
            Position::with_source(line, col, self.source),
            "`&self` is not a name any more; write `self`",
          )
        }
        AmpName(text.to_owned())
      } else {
        raise syntax_at(
          Position::with_source(line, col, self.source),
          "`&` must start a name, like `&x`",
        )
      }
    }
    '|' => {
      self.advance()
      if self.advance_if('|') {
        OrOr
      } else {
        Pipe
      }
    }
    '^' => self.consume(Caret)
    '?' => self.consume(Question)
    _ => {
      let found : Char = c.to_char().unwrap_or('?')
      raise syntax_at(
        Position::with_source(line, col, self.source),
        "unexpected character `\{found}`",
      )
    }
  }
}

///|
/// Turn Frost source into tokens. The returned array always ends with `Eof`.
fn tokenize_at(
  src : StringView,
  source : Int32,
) -> Array[Token] raise FrostError {
  let lexer = Lexer::new(src, source)
  let tokens : Array[Token] = Array(capacity=src.length() / 2 + 4)
  for ;; {
    lexer.skip_trivia()
    let line = lexer.line
    let col = lexer.col
    let start = lexer.pos
    let c = lexer.peek()
    if c == 0 {
      tokens.push({ kind: Eof, line, col, source, start, end: start, })
      break
    }
    let kind = if is_digit(c) {
      lexer.scan_number()
    } else if is_ident_start(c) {
      lexer.scan_ident()
    } else {
      lexer.scan_punct()
    }
    tokens.push({ kind, line, col, source, start, end: lexer.pos, })
  }
  tokens
}

///|
/// Turn Frost source into tokens for the top-level source.
fn tokenize(src : StringView) -> Array[Token] raise FrostError {
  tokenize_at(src, -1)
}

///|
/// Skip whitespace and `//` comments before the next token.
fn Lexer::skip_trivia(self : Lexer) -> Unit {
  for ;; {
    let c = self.peek()
    if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
      self.advance()
    } else if c == '/' && self.peek_at(1) == '/' {
      while self.peek() != '\n' && self.peek() != 0 {
        self.advance()
      }
    } else {
      break
    }
  }
}
