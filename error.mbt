///|
/// Every failure Frost can report. A single error type keeps the public API
/// small: the interpreter is used from tests, a CLI and an interactive REPL,
/// and all three need to tell "the program is wrong" from "the program is
/// merely unfinished" (the latter only matters in the REPL).
///
/// A syntax or runtime error carries the `Position` where it happened, so a
/// host that holds the source can point at the line; `message` stays the one
/// line summary that fits anywhere, and `render` adds the source line.
pub suberror FrostError {
  SyntaxError(Position, String)
  RuntimeError(Position, String)
  IncompleteInput(String)
}

///|
/// `true` when more input could turn this error into a complete program. The
/// REPL uses it to keep reading instead of reporting a failure.
pub fn FrostError::is_incomplete(self : FrostError) -> Bool {
  self is IncompleteInput(_)
}

///|
/// A user facing, one line summary: the kind, the position when the error has
/// one, and the message.
pub fn FrostError::message(self : FrostError) -> String {
  match self {
    SyntaxError(position, message) =>
      "syntax error: line \{position.line}, column \{position.column}: \{message}"
    RuntimeError(position, message) =>
      "runtime error: line \{position.line}: \{message}"
    IncompleteInput(message) => "incomplete input: \{message}"
  }
}

///|
/// `Show` prints the message the CLI and the REPL report, so a host can
/// interpolate an error without calling `message` by name.
pub impl Show for FrostError with fn to_string(self) {
  self.message()
}

///|
/// Build a syntax error anchored at the token that failed.
fn syntax_at(position : Position, message : String) -> FrostError {
  SyntaxError(position, message)
}

///|
/// Build a runtime error anchored at the expression that failed.
fn eval_error(position : Position, message : String) -> FrostError {
  RuntimeError(position, message)
}

///|
/// The message, followed by the source line it points at with a caret under
/// the column:
///
/// ```text
/// runtime error: line 2: undefined variable `nope`
///   2 | nope + 1
///     | ^
/// ```
///
/// A source that does not reach the position, and every `IncompleteInput` (the
/// input has no line to point at yet), yields the message alone.
pub fn FrostError::render(self : FrostError, source : String) -> String {
  let text = self.message()
  let position = match self {
    SyntaxError(position, _) => position
    RuntimeError(position, _) => position
    IncompleteInput(_) => return text
  }
  if snippet(source, position) is Some(rendered) {
    "\{text}\n\{rendered}"
  } else {
    text
  }
}

///|
/// One source line and a caret line under it. Tabs are copied into the caret
/// line so that both lines advance alike in a terminal; every other character
/// before the column becomes a space.
fn snippet(source : String, position : Position) -> String? {
  // A position is one based and only the lexer makes one, so its line is an
  // index once one is subtracted; a source that does not reach that line has
  // nothing to quote.
  let index = position.line - 1
  guard source.split("\n").nth(index) is Some(line) else { return None }
  let line = line.strip_suffix("\r").unwrap_or(line)
  let digits = position.line.to_string().length()
  let caret = StringBuilder()
  caret.write_string("  ")
  caret.write_string(" ".repeat(digits))
  caret.write_string(" | ")
  let prefix_length = if position.column > 1 { position.column - 1 } else { 0 }
  for character in line[:prefix_length] {
    if character == '\t' {
      caret.write_char(character)
    } else {
      caret.write_char(' ')
    }
  }
  caret.write_char('^')
  Some("  \{position.line} | \{line}\n\{caret}")
}
