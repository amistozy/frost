///|
/// Every failure Frost can report. A single error type keeps the public API
/// small: the interpreter is used from tests, a CLI and an interactive REPL,
/// and all three need to tell "the program is wrong" from "the program is
/// merely unfinished" (the latter only matters in the REPL).
pub suberror FrostError {
  SyntaxError(String)
  RuntimeError(String)
  IncompleteInput(String)
}

///|
/// `true` when more input could turn this error into a complete program. The
/// REPL uses it to keep reading instead of reporting a failure.
pub fn FrostError::is_incomplete(self : FrostError) -> Bool {
  self is IncompleteInput(_)
}

///|
/// A user facing, one line summary. Messages already contain positions where
/// they are known.
pub fn FrostError::message(self : FrostError) -> String {
  match self {
    SyntaxError(message) => "syntax error: \{message}"
    RuntimeError(message) => "runtime error: \{message}"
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
/// Build a syntax error anchored at a token position.
fn syntax_at(line : Int32, col : Int32, message : String) -> FrostError {
  SyntaxError("line \{line}, column \{col}: \{message}")
}

///|
/// Build a runtime error anchored at the expression that failed.
fn eval_error(line : Int32, message : String) -> FrostError {
  RuntimeError("line \{line}: \{message}")
}
