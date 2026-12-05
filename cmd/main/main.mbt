///|
fn version() -> String {
  "0.1.0"
}

///|
fn usage() -> String {
  let text =
    $|Frost \{version()} — a small dynamically scoped language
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
    $|  name = expr;               immutable binding (global at top level)
    $|  name = v, f(x) = e;        bind several names at once
    $|  { stmt; stmt; expr }       block: new scope, value is last expression
    $|  f(a, b) = expr;            function binding
    $|  { -> body }                lambda with no parameters
    $|  { x, y -> body }           lambda with parameters
    $|  f(args) {..} {..}          trailing lambdas, appended in order
    $|  f({ body })                block argument becomes a lambda
    $|  if (cond) a else b         conditional expression
    $|  [1, 2, 3]                  immutable list
    $|  #{"a": 1}                  immutable map
    $|
    $|Values are dynamically typed and immutable; functions are dynamically
    $|scoped, so free names resolve in the caller's environment. There is no
    $|assignment and no mutable variable. Bindings use `name = value;`, or
    $|`a = 1, f(x) = expr;` to bind several names at once; a block can introduce a
    $|local scope.
  text
}

///|
fn repl_help() -> String {
  let text =
    $|Commands:
    $|  :help   show this help
    $|  :quit   leave the REPL (also :q)
    $|
    $|Enter an expression to evaluate it. Multi-line input continues until the
    $|program is complete. Top level `name = value;` bindings persist between
    $|inputs.
  text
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
async fn read_stdin() -> String {
  let bytes = @stdio.stdin.read_all()
  @utf8.decode_lossy(bytes[:])
}

///|
/// Print a prompt and read one line without its newline. `None` means end of
/// input.
async fn read_line(prompt : String) -> String? {
  @stdio.stdout.write(@utf8.encode(prompt))
  let bytes = @stdio.stdin.read_until(@utf8.encode("\n")[:])
  match bytes {
    None => None
    Some(data) => {
      let text = @utf8.decode_lossy(data[:])
      if text.has_suffix("\r") {
        Some(text[:text.length() - 1].to_owned())
      } else {
        Some(text)
      }
    }
  }
}

///|
/// Evaluate one input and classify its outcome for the REPL: a value, a printed
/// error, or "needs more input".
fn eval_capture(
  interpreter : @frost.Interpreter,
  source : String,
) -> (@frost.Value?, String, Bool) {
  let value = interpreter.eval(source) catch {
    @frost.IncompleteInput(_) => return (None, "", true)
    error => return (None, error.message(), false)
  }
  (Some(value), "", false)
}

///|
async fn run_source(source : String, show_result : Bool) -> Unit {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval(source) catch {
    error => {
      let output = interpreter.take_output()
      if output != "" {
        write_stdout(output)
      }
      write_stderr("frost: \{error.message()}\n")
      @env.exit(1)
    }
  }
  let output = interpreter.take_output()
  if output != "" {
    write_stdout(output)
  }
  if show_result && !value.is_nil() {
    write_stdout("\{value.repr()}\n")
  }
}

///|
async fn run_file(path : String) -> Unit {
  let source = @fs.read_text(path) catch {
    _ => {
      write_stderr("frost: cannot read `\{path}`\n")
      @env.exit(1)
    }
  }
  run_source(source, false)
}

///|
async fn run_repl() -> Unit {
  let interpreter = @frost.Interpreter::new()
  write_stdout(
    "Frost \{version()} — dynamic scope, immutable data. Type :quit to exit.\n",
  )
  let mut buffer = ""
  while true {
    let prompt = if buffer == "" { "frost> " } else { "   ... " }
    let line = read_line(prompt) catch { _ => None }
    match line {
      None => {
        write_stdout("\n")
        break
      }
      Some(text) => {
        let trimmed = text.trim().to_owned()
        if buffer == "" && (trimmed == ":quit" || trimmed == ":q") {
          break
        }
        if buffer == "" && trimmed == ":help" {
          write_stdout(repl_help())
          continue
        }
        if buffer == "" && trimmed == "" {
          continue
        }
        buffer = if buffer == "" { text } else { buffer + "\n" + text }
        let (value, error_message, incomplete) = eval_capture(
          interpreter, buffer,
        )
        if incomplete {
          continue
        }
        buffer = ""
        let output = interpreter.take_output()
        if output != "" {
          write_stdout(output)
        }
        if error_message != "" {
          write_stderr("frost: \{error_message}\n")
        } else {
          match value {
            Some(result) =>
              if !result.is_nil() {
                write_stdout("\{result.repr()}\n")
              }
            None => ()
          }
        }
      }
    }
  }
}

///|
fn main {
  let args = @env.args()[1:]
  if args.length() == 0 {
    run_repl()
  } else if args[0] == "--help" || args[0] == "-h" {
    write_stdout(usage())
  } else if args[0] == "--version" || args[0] == "-V" {
    write_stdout("frost \{version()}\n")
  } else if args[0] == "-e" {
    if args.length() != 2 {
      write_stderr("frost: -e needs exactly one source string\n")
      @env.exit(1)
    }
    run_source(args[1], true)
  } else if args[0] == "-" {
    if args.length() != 1 {
      write_stderr("frost: `-` does not take additional arguments\n")
      @env.exit(1)
    }
    let source = read_stdin()
    run_source(source, false)
  } else if args.length() == 1 {
    run_file(args[0])
  } else {
    write_stderr("frost: too many arguments\n\n")
    write_stderr(usage())
    @env.exit(1)
  }
}
