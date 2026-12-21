///|
fn version() -> String {
  "0.1.0"
}

///|
fn usage() -> String {
  let text =
    $|Frost \{version()} — a small environment-based language
    $|
    $|Usage:
    $|  frost                Start the interactive REPL
    $|  frost FILE           Run a Frost source file
    $|  frost -              Read a program from standard input
    $|  frost -e SOURCE      Evaluate SOURCE and print its value
    $|  frost --help         Show this help
    $|  frost --version      Show the version
    $|
    $|Language:
    $|  $x = expr;                immutable value binding (global at top level)
    $|  &x = value;               bind an `&` name: `x` calls it, `&x` reads it
    $|  f($x) = expr;             bind a function under &f
    $|  f = expr;                 zero-parameter function: f calls expr
    $|  $a = 1, &b = 2;           bind several names at once
    $|  $x += 1; &x += 1;         sugar for name = name + 1, either sigil
    $|  $x .= rev; &x .= rev;     sugar for name = name.rev; any dot tail works
    $|  > expr;                   print it: println $ expr, the whole expression
    $|  { stmt; stmt; expr }      block: new scope, value is last expression
    $|  { stmt; $x = v }          current value with $x added to its scope
    $|  f($a, $b = 1) = expr;     parameters with defaults
    $|  f($b = 1)                 call with a named argument
    $|  f $ x                     apply to the rest: f(x); f(a) $ b is f(a, b)
    $|  { -> body }               lambda: current value with &call = function
    $|  { $x, $y -> body }        lambda: sugar for { call($x, $y) = body }
    $|  f(args) {..} {..}         trailing blocks become lambdas
    $|  $x, $y <- f(args); rest   the rest of the block is f's last argument
    $|  <- f(args); rest          the same, with no parameters to hand it
    $|  value.f, value.f(args)    dot call: f runs in the frame on value
    $|  e.$x, e.f(..), e.{ .. }   one form: a frame on the receiver, e or any value
    $|  v.[i]                     read one element of v: get(i) in that frame
    $|  v.{ stmt; expr }          run a block with self = v
    $|  self, self = v            the subject: read it, or open a frame on v
    $|  if cond then a else b        conditional expression
    $|  p | q, (p with $x = v)       or-pattern: first match wins; with adds bindings
    $|  @{1, 2, 3}, @{..$xs}     immutable vector; .. spreads a vector (nil: empty)
    $|  $xs.[0]                   sugar for $xs.get(0)
    $|  [0]                       sugar for get(0): reads the current subject
    $|  [0] = v                   sugar for self = set(0, v)
    $|  [0] += v, [0] .= f        the binding sugar on one element
    $|  $e.$x = v, $e.$x += v     write a field, rebinding $e
    $|  $e.[0] = v, $e.[0] .= f   write one index under the path
    $|  [0].$x = v, [0].[0] += v  write inside the subject's element
    $|  $e.f($x) = body           define a function field; $e.f = body takes none
    $|  #{"a": 1}                 immutable map
    $|  "n = "(1 + 1)             string interpolation: "n = 2"
    $|  ?{expr, ...}              labelled: "{expr = value, ...}", text taken from source
    $|
    $|Values are dynamically typed and immutable; each value is a payload plus an
    $|optional scope. Every env captures every name, and a name no table holds
    $|reads as nil; calling a nil value is a runtime error. A bare name is a call,
    $|`$x` is a value and `&f` a callable name, and the two sigils never share a
    $|slot. A call is always a name, so a function is given one before it is
    $|called, and a zero-argument call is written without parentheses. A lambda desugars to the current value with `&call` in
    $|its scope; calling a name whose value has `&call` opens that value's scope
    $|and calls `call` there, so a lambda closes over the value it was written on.
    $|A plain function carries no environment: a direct call extends the caller's
    $|frame with the parameters (dynamic scope), and reading it as a value wraps it
    $|in a callable value over the current payload and scope. Reading a builtin
    $|through a dot binds its receiver: `$xs.&map` is `$xs.{ &call = &map }`. A dot
    $|reaches a builtin before any binding of that name. A dot frame sees only the
    $|receiver's scope; `^$x`, `^&f` and `^f(...)` read a caller name explicitly.
    $|There is no assignment and no mutable variable: `$e.$x = v` is
    $|`$e = $e.{ $x = v }`, a block that writes the name in the frame the receiver
    $|opens and answers the receiver value with its scope extended. Bindings use
    $|`$x = value;`, or `$a = 1, $b = 2;` to bind several names at once; a block
    $|introduces a local scope, and a block that ends in a name binding answers the
    $|current value with those names in its scope: on top-level that is an `env`
    $|value (`e.$x` reads from it, `e.f(args)` calls in it, `e.{ ... }` runs a block
    $|there); on any other value `v.{ ... }` keeps that value's payload. `nil`
    $|carries no scope: a dot on nil is transparent and keeps the current subject.
  text
}

///|
fn repl_help() -> String {
  let text =
    $|Commands:
    $|  :help    show this help
    $|  :clear   clear the screen (also :cls)
    $|  :quit    leave the REPL (also :q)
    $|
    $|Enter an expression to evaluate it. Multi-line input continues until the
    $|program is complete. Top level `name = value;` bindings persist between
    $|inputs.
  "\{text}\n"
}

///|
async fn write_stdout(text : String) -> Unit {
  @stdio.stdout.write(@utf8.encode(text))
}

///|
async fn write_stderr(text : String) -> Unit {
  @stdio.stderr.write(@utf8.encode(text))
}

///|
/// Report a Frost error on standard error, prefixed with the command name.
async fn report_error(message : String) -> Unit {
  write_stderr("frost: \{message}\n")
}

///|
async fn read_stdin() -> String {
  let bytes = @stdio.stdin.read_all()
  @utf8.decode_lossy(bytes)
}

///|
/// Print a prompt and read one line without its newline. `None` means end of
/// input.
async fn read_line(prompt : String) -> String? {
  @stdio.stdout.write(@utf8.encode(prompt))
  let bytes = @stdio.stdin.read_until(@utf8.encode("\n"))
  bytes.map(data => {
    let text = @utf8.decode_lossy(data)
    text.strip_suffix("\r").map(line => line.to_owned()).unwrap_or(text)
  })
}

///|
/// Evaluate one input and classify its outcome: the value, the message of the
/// error the input raised, and whether more input could still complete it. The
/// REPL uses the last field to keep reading; a file run reports the message.
fn eval_capture(
  interpreter : @frost.Interpreter,
  source : String,
) -> (@frost.Value?, String, Bool) {
  let value = interpreter.eval(source) catch {
    @frost.IncompleteInput(_) as error => return (None, error.message(), true)
    // `render` adds the source line and a caret under the column the error
    // points at; an incomplete input has no such line yet.
    error => return (None, error.render(source), false)
  }
  (Some(value), "", false)
}

///|
/// The text a result prints as, or `None` when writing the value raised: an
/// env's `&str` is Frost code and may. The message goes to standard error, and
/// the caller decides whether to stop.
async fn display_result(
  interpreter : @frost.Interpreter,
  value : @frost.Value,
) -> String? {
  let text = interpreter.display(value) catch {
    @frost.RuntimeError(_, _) as error => {
      report_error(error.message())
      return None
    }
    // Rendering only runs Frost code, whose errors are runtime ones; report any
    // other kind the same way rather than losing it.
    error => {
      report_error(error.message())
      return None
    }
  }
  Some(text)
}

///|
/// Write and clear whatever the program printed so far.
async fn flush_output(interpreter : @frost.Interpreter) -> Unit {
  let output = interpreter.take_output()
  if !output.is_empty() {
    write_stdout(output)
  }
}

///|
/// Print a result unless it is `nil`; `false` means displaying it failed and the
/// error is already on standard error.
async fn show_value(
  interpreter : @frost.Interpreter,
  value : @frost.Value,
) -> Bool {
  guard !value.is_nil() else { return true }
  if display_result(interpreter, value) is Some(text) {
    write_stdout("\{text}\n")
    true
  } else {
    false
  }
}

///|
async fn run_source(source : String, show_result : Bool) -> Unit {
  let interpreter = @frost.Interpreter::new()
  let (value, error_message, _) = eval_capture(interpreter, source)
  flush_output(interpreter)
  if !error_message.is_empty() {
    report_error(error_message)
    @env.exit(1)
  }
  if show_result && value is Some(result) && !show_value(interpreter, result) {
    @env.exit(1)
  }
}

///|
async fn run_file(path : String) -> Unit {
  run_source(@fs.read_text(path), false)
}

///|
async fn run_repl() -> Unit {
  let interpreter = @frost.Interpreter::new()
  write_stdout(
    "Frost \{version()} — environments, immutable data. Type :quit to exit.\n",
  )
  let buffer = StringBuilder()
  let mut pending = false
  while true {
    let prompt = if pending { "   ... " } else { "frost> " }
    let line = read_line(prompt)
    if line is Some(text) {
      let trimmed = text.trim()
      if !pending {
        match trimmed {
          ":quit" | ":q" => break
          ":help" => {
            write_stdout(repl_help())
            continue
          }
          ":clear" | ":cls" => {
            // ANSI: erase the screen, then park the cursor in its top left
            // corner so the next prompt starts there.
            write_stdout("\u{1b}[2J\u{1b}[H")
            continue
          }
          "" => continue
          _ => ()
        }
      }
      if pending {
        buffer.write_char('\n')
      }
      buffer.write_string(text)
      pending = true
      let (value, error_message, incomplete) = eval_capture(
        interpreter,
        buffer.to_string(),
      )
      if incomplete {
        continue
      }
      pending = false
      buffer.reset()
      flush_output(interpreter)
      if !error_message.is_empty() {
        report_error(error_message)
      } else if value is Some(result) {
        ignore(show_value(interpreter, result))
      }
    } else {
      write_stdout("\n")
      break
    }
  }
}

///|
/// The command line: `frost [-e SOURCE] [FILE|-]`, plus `--help` and
/// `--version`. `@argparse` parses the arguments; the two informational flags
/// are answered before parsing so the text stays Frost's own.
fn main {
  let args = @env.args()[1:]
  if args is ["--help" | "-h", ..] {
    write_stdout(usage())
    return
  }
  if args is ["--version" | "-V", ..] {
    write_stdout("frost \{version()}\n")
    return
  }
  let command = @argparse.Command(
    "frost",
    about="A small environment-based language",
    options=[
      @argparse.OptionArg(
        "eval",
        short='e',
        about="Evaluate SOURCE and print its value",
      ),
    ],
    positionals=[
      @argparse.PositionArg(
        "input",
        about="Script file, or `-` to read standard input",
      ),
    ],
    disable_help_flag=true,
    disable_version_flag=true,
  )
  let matches = command.parse(argv=args) catch {
    error => {
      report_error("\{error}")
      @env.exit(1)
    }
  }
  let source = matches.values.get("eval")
  let input = matches.values.get("input")
  if source is Some([text, ..]) {
    if input is Some(_) {
      report_error("-e does not take a file argument")
      @env.exit(1)
    }
    run_source(text, true)
  } else if input is Some(["-", ..]) {
    let text = read_stdin()
    run_source(text, false)
  } else if input is Some([path, ..]) {
    run_file(path)
  } else {
    run_repl()
  }
}
