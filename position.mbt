///|
/// A place in a source text, one based: the line and the column of the
/// character a diagnostic points at.
///
/// Columns count the same units the lexer advances by, so a position can be
/// turned into a caret under the line it names. A tab in that line is copied
/// into the caret line, which keeps the caret aligned in a terminal.
///
/// The type is declared without `pub`, the way the standard library declares its
/// containers: another package sees the name and the methods, not the fields.
#valtype
struct Position {
  line : Int32
  column : Int32
  /// -1 for the top-level source; a module source's registered number otherwise.
  source : Int32
}

///|
/// A position at `line` and `column`, both counted from 1, in the top-level
/// source.
pub fn Position::new(line : Int32, column : Int32) -> Position {
  { line, column, source: -1, }
}

///|
/// A position in the module source registered under `source`.
fn Position::with_source(
  line : Int32,
  column : Int32,
  source : Int32,
) -> Position {
  { line, column, source, }
}

///|
/// The source this position belongs to: -1 for the top-level source, or the
/// number of a module source registered by the interpreter.
fn Position::source_id(self : Position) -> Int32 {
  self.source
}

///|
/// The line, counted from 1.
pub fn Position::line(self : Position) -> Int32 {
  self.line
}

///|
/// The column, counted from 1.
pub fn Position::column(self : Position) -> Int32 {
  self.column
}
