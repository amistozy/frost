///|
/// Every failure Frost can report. A single error type keeps the public API
/// small: the interpreter is used from tests, a CLI and a host, and all of them
/// need to tell "the program is wrong" from "the program is merely unfinished".
///
/// A syntax or runtime error carries the `Position` where it happened, so a
/// host that holds the source can point at the line; `message` is the summary,
/// `render` adds the source line, and a runtime error also carries the
/// `CallTrace` of active calls captured when it was raised. A module failure's
/// message embeds the failing module's rendered diagnostic, including its
/// source line and caret.
pub suberror FrostError {
  SyntaxError(Position, String)
  RuntimeError(Position, String, CallTrace)
  IncompleteInput(String)
}

///|
/// `true` when more input could turn this error into a complete program. A
/// host can use it to keep reading instead of reporting a failure.
pub fn FrostError::is_incomplete(self : FrostError) -> Bool {
  self is IncompleteInput(_)
}

///|
/// A user facing summary: the kind, the position when the error has one, and
/// the message. Module failures embed the nested diagnostic and may span lines.
pub fn FrostError::message(self : FrostError) -> String {
  match self {
    SyntaxError(position, message) =>
      "syntax error: line \{position.line}, column \{position.column}: \{message}"
    RuntimeError(position, message, _) =>
      "runtime error: line \{position.line}: \{message}"
    IncompleteInput(message) => "incomplete input: \{message}"
  }
}

///|
/// `Show` prints the message the CLI reports, so a host can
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
  RuntimeError(position, message, CallTrace::empty())
}

///|
/// One active call in a runtime error's call trace. Frames are recorded
/// innermost first; the position is where the call was written.
pub struct CallFrame {
  /// The called name without Frost's leading `&` sigil, or a host frame label
  /// such as `callback` or `spawn body`.
  name : String
  /// The position of the call in the source it belongs to.
  position : Position
  /// The canonical id of the module source `position` belongs to, or `None`
  /// for the top-level source.
  module_id : String?
}

///|
/// The call context captured for a runtime failure: call frames with the
/// innermost first, the number of outermost frames dropped by the trace limit,
/// and the spawned task id (`0` for the root task).
pub struct CallTrace {
  frames : Array[CallFrame]
  omitted : Int32
  task : Int32
}

///|
/// An empty trace: no active calls and the root task id.
pub fn CallTrace::empty() -> CallTrace {
  { frames: [], omitted: 0, task: 0, }
}

///|
/// A source position as a trace line names it, with the module id when the
/// position belongs to a module source.
fn CallFrame::location(self : CallFrame) -> String {
  match self.module_id {
    Some(id) => "line \{self.position.line} in module `\{id}`"
    None => "line \{self.position.line}"
  }
}

///|
/// Render one call trace under a heading, with a task label when the failure
/// happened in a spawned task.
fn CallTrace::render(self : CallTrace, heading : String) -> String {
  let builder = StringBuilder()
  builder.write_string(heading)
  if self.task != 0 {
    builder.write_string(" (task \{self.task})")
  }
  builder.write_string(":")
  for frame in self.frames {
    let location = frame.location()
    builder.write_string("\n  in \{frame.name} (\{location})")
  }
  if self.omitted > 0 {
    builder.write_string("\n  ... \{self.omitted} more call(s)")
  }
  builder.to_string()
}

///|
/// A recoverable failure reason together with the call trace captured when it
/// was recorded; the trace follows the reason when it transfers between tasks.
priv struct FailureRecord {
  reason : String
  trace : CallTrace
}

///|
/// How many innermost frames one trace keeps. Deeper call chains report the
/// omitted outer frames as a count instead of growing the trace without bound.
const MAX_TRACE_FRAMES : Int32 = 32

///|
/// The active call frames of one task.
priv struct FrameStack {
  frames : Array[CallFrame]
}

///|
/// Build an empty call stack.
fn FrameStack::new() -> FrameStack {
  { frames: [], }
}

///|
/// Push one active call frame.
fn FrameStack::push(self : FrameStack, frame : CallFrame) -> Unit {
  self.frames.push(frame)
}

///|
/// Replace the innermost frame, which a tail call does instead of pushing:
/// tail recursion runs in constant stack space and its trace stays bounded.
fn FrameStack::replace_top(self : FrameStack, frame : CallFrame) -> Unit {
  let count = self.frames.length()
  if count > 0 {
    self.frames[count - 1] = frame
  }
}

///|
/// Pop the innermost frame.
fn FrameStack::pop(self : FrameStack) -> Unit {
  ignore(self.frames.pop())
}

///|
/// Forget every frame, used when a new evaluation starts.
fn FrameStack::clear(self : FrameStack) -> Unit {
  self.frames.clear()
}

///|
/// Copy the innermost frames for the given task id.
fn FrameStack::snapshot(self : FrameStack, task : Int32) -> CallTrace {
  let depth = self.frames.length()
  let kept = if depth < MAX_TRACE_FRAMES { depth } else { MAX_TRACE_FRAMES }
  let frames : Array[CallFrame] = Array(capacity=kept)
  for offset in 0..<kept {
    frames.push(self.frames[depth - 1 - offset])
  }
  { frames, omitted: depth - kept, task, }
}

///|
/// The task id trace frames belong to: the spawned task, or `0` in the root.
fn Interpreter::current_trace_task(self : Interpreter) -> Int32 {
  match self.runtime.current_task {
    Some(task) if task.id != 0 => task.id
    _ => 0
  }
}

///|
/// The active call stack: a spawned task's own stack, or the root's.
fn Interpreter::current_frame_stack(self : Interpreter) -> FrameStack {
  match self.runtime.current_task {
    Some(task) if task.id != 0 => task.frames
    _ => self.frames
  }
}

///|
/// The canonical module id containing `position`, when it belongs to a module.
fn Interpreter::module_id_at(
  self : Interpreter,
  position : Position,
) -> String? {
  if position.source == 0 {
    None
  } else {
    match self.sources.get(position.source) {
      Some(entry) => Some(entry.id)
      None => None
    }
  }
}

///|
/// Snapshot the current task's active calls, resolving each frame's module id.
fn Interpreter::snapshot_call_trace(self : Interpreter) -> CallTrace {
  let raw = self.current_frame_stack().snapshot(self.current_trace_task())
  let frames = raw.frames.map(frame => {
    name: frame.name,
    position: frame.position,
    module_id: self.module_id_at(frame.position),
  })
  { frames, omitted: raw.omitted, task: raw.task, }
}

///|
/// Whether two positions name the same source location.
fn same_position(left : Position, right : Position) -> Bool {
  left.line == right.line &&
  left.column == right.column &&
  left.source == right.source
}

///|
/// Attach the current task's call trace to a runtime error that does not carry
/// one yet. An inner call already attached a deeper trace, so it is preserved.
/// The innermost frame is dropped when it is the failing call itself, since the
/// error position already names that location.
fn Interpreter::attach_call_trace(
  self : Interpreter,
  error : FrostError,
) -> FrostError {
  match error {
    RuntimeError(position, message, trace) =>
      if trace.frames.is_empty() {
        let trace = self.snapshot_call_trace()
        let frames = if trace.frames.length() > 0 &&
          same_position(trace.frames[0].position, position) {
          let rest : Array[CallFrame] = Array(
            capacity=trace.frames.length() - 1,
          )
          for index in 1..<trace.frames.length() {
            rest.push(trace.frames[index])
          }
          rest
        } else {
          trace.frames
        }
        let trace : CallTrace = {
          frames,
          omitted: trace.omitted,
          task: trace.task,
        }
        self.last_trace_snapshot = Some(trace)
        RuntimeError(position, message, trace)
      } else {
        error
      }
    _ => error
  }
}

///|
/// The call trace attached to a runtime error, or an empty trace for errors
/// that have no call context.
pub fn FrostError::call_trace(self : FrostError) -> CallTrace {
  match self {
    RuntimeError(_, _, trace) =>
      { frames: trace.frames.copy(), omitted: trace.omitted, task: trace.task, }
    _ => CallTrace::empty()
  }
}

///|
/// Append the error's call trace, when it has non-empty frames.
fn FrostError::append_trace(self : FrostError, text : String) -> String {
  match self {
    RuntimeError(_, _, trace) =>
      if trace.frames.is_empty() {
        text
      } else {
        let rendered_trace = trace.render("call trace")
        "\{text}\n\{rendered_trace}"
      }
    _ => text
  }
}

///|
/// The message, followed by the source line it points at with a caret under
/// the column, and the call trace attached to a runtime error:
///
/// ```text
/// runtime error: line 1: division by zero
///   1 | 1 / 0
///     |   ^
/// call trace:
///   in f (line 2)
/// ```
///
/// Only a position in the top-level source is quoted here; a module position
/// renders as its message and trace without a source snippet, since `source` is
/// not that module's text. Use `Interpreter::render_error` to render an error
/// against the source it came from. A source that does not reach the position,
/// and every `IncompleteInput` (the input has no line to point at yet), yields
/// the message and any trace alone.
pub fn FrostError::render(self : FrostError, source : String) -> String {
  match self {
    SyntaxError(position, _) | RuntimeError(position, _, _) =>
      if position.source_id() != 0 {
        self.append_trace(self.message())
      } else {
        self.render_at(source, position, None)
      }
    IncompleteInput(_) => self.message()
  }
}

///|
/// Render the error against `source`: its message, then the quoted line and
/// caret, then any call trace. A module `label`, when given, names the source
/// above the quoted line.
fn FrostError::render_at(
  self : FrostError,
  source : String,
  position : Position,
  label : String?,
) -> String {
  let text = self.message()
  guard snippet(source, position) is Some(rendered) else {
    return self.append_trace(text)
  }
  let with_snippet = if label is Some(label) {
    "\{text}\nin module `\{label}`:\n\{rendered}"
  } else {
    "\{text}\n\{rendered}"
  }
  self.append_trace(with_snippet)
}

///|
/// Render an error against the source it came from: the top-level `source` for a
/// top-level position, or the registered module source and canonical id for a
/// position inside a module. The runtime error's own call trace follows the
/// diagnostic, and the interpreter's last recoverable failure is appended as a
/// `last failure:` line with its trace.
pub fn Interpreter::render_error(
  self : Interpreter,
  error : FrostError,
  source : String,
) -> String {
  let rendered = match error {
    SyntaxError(position, _) | RuntimeError(position, _, _) =>
      if position.source_id() != 0 {
        if self.sources.get(position.source_id()) is Some(entry) {
          error.render_at(entry.source, position, Some(entry.id))
        } else {
          error.append_trace(error.message())
        }
      } else {
        error.render_at(source, position, None)
      }
    IncompleteInput(_) => error.message()
  }
  match error {
    RuntimeError(_, _, _) =>
      match self.last_failure {
        Some(failure) => {
          let mut text = "\{rendered}\nlast failure: \{failure.reason}"
          if !failure.trace.frames.is_empty() {
            let rendered_trace = failure.trace.render("last failure trace")
            text = "\{text}\n\{rendered_trace}"
          }
          text
        }
        None => rendered
      }
    _ => rendered
  }
}

///|
/// The call trace captured for the most recent runtime failure of the current
/// evaluation, innermost frame first. An empty trace reports no active calls.
pub fn Interpreter::last_trace(self : Interpreter) -> CallTrace {
  match self.last_trace_snapshot {
    Some(trace) =>
      { frames: trace.frames.copy(), omitted: trace.omitted, task: trace.task, }
    None => CallTrace::empty()
  }
}

///|
/// One source line and a caret line under it. Tabs are copied into the caret
/// line so that both lines advance alike in a terminal; every other character
/// before the column becomes a space.
fn snippet(source : StringView, position : Position) -> String? {
  // A position is one based and only the lexer makes one, so its line is an
  // index once one is subtracted; a source that does not reach that line has
  // nothing to quote.
  let index = position.line - 1
  guard source.split("\n").nth(index) is Some(line) else { return None }
  let line = line.strip_suffix("\r").unwrap_or(line)
  let digits = position.line.to_string().length()
  let caret = StringBuilder()
  caret.write_string("  \{" ".repeat(digits)} | ")
  for character in line[:position.column - 1] {
    caret.write_char(if character == '\t' { character } else { ' ' })
  }
  caret.write_char('^')
  Some("  \{position.line} | \{line}\n\{caret}")
}
