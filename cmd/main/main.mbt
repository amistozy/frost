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
    $|  ./math                      module value: ./math.frost or ./math/math.frost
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
    $|there); on any other value `v.{ ... }` keeps that value's payload. A `nil`
    $|receiver resolves to the current `self`, so `nil.{ ... }` is `self.{ ... }`
    $|and `self = nil` is `self = self`.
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
    // Render against the source the error came from: the program, or a module
    // source it points into. An incomplete input has no line to point at yet.
    error => return (None, interpreter.render_error(error, source), false)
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
      report_error(interpreter.render_error(error, ""))
      return None
    }
    // Rendering only runs Frost code, whose errors are runtime ones; report any
    // other kind the same way rather than losing it.
    error => {
      report_error(interpreter.render_error(error, ""))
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
/// The preloaded module answers, keyed by `module_key`.
type ModuleTable = Array[(String, @frost.ModuleLoad)]

///|
/// The directory part of a path, in either separator style; `.` when the path
/// has no directory.
fn path_dir(path : String) -> String {
  let found = match (path.rev_find("/"), path.rev_find("\\")) {
    (Some(slash), Some(backslash)) =>
      Some(if slash > backslash { slash } else { backslash })
    (Some(at), None) | (None, Some(at)) => Some(at)
    (None, None) => None
  }
  guard found is Some(at) else { return "." }
  if at == 0 {
    return path[:1].to_owned()
  }
  if at == 2 && path.get_char(1) is Some(':') {
    return path[:3].to_owned()
  }
  path[:at].to_owned()
}

///|
/// The last segment of a relative module path: `./lib/math` gives `math`.
fn path_last_segment(spec : String) -> String {
  if spec.rev_find("/") is Some(at) {
    spec[at + 1:].to_owned()
  } else {
    spec
  }
}

///|
/// The key one loader request is preloaded under.
fn module_key(base_dir : String, spec : String) -> String {
  "\{base_dir}\u{0}\{spec}"
}

///|
/// What probing one filesystem candidate found.
priv enum Candidate {
  Missing
  RegularFile
  NotRegular
}

///|
/// Classify a candidate module path.
async fn module_candidate_kind(path : String) -> Candidate {
  guard @fs.exists(path) else { return Missing }
  let kind = @fs.kind(path) catch {
    @os_error.OsError(NotFound, ..) => return Missing
    @os_error.OsError(_, ..) => return NotRegular
    error => raise error
  }
  if kind is Regular {
    RegularFile
  } else {
    NotRegular
  }
}

///|
/// One resolved module file.
priv struct ResolvedModule {
  id : String
  base_dir : String
  source : String
}

///|
/// What filesystem resolution found for one module request.
priv enum Probe {
  ProbeFound(ResolvedModule)
  ProbeFailed(String)
}

///|
/// Read the chosen module file and answer its canonical id, base directory and
/// source.
async fn probe_module_file(spec : String, chosen : String) -> Probe {
  let id = @fs.realpath(chosen) catch {
    @os_error.OsError(_, ..) as error =>
      return ProbeFailed("module `\{spec}`: \{error}")
    error => raise error
  }
  let source = @fs.read_text(chosen) catch {
    @os_error.OsError(_, ..) as error =>
      return ProbeFailed("module `\{spec}`: \{error}")
    error => raise error
  }
  ProbeFound({ id, base_dir: path_dir(id), source, })
}

///|
/// Resolve `spec` relative to `base_dir`: try `<spec>.frost` first, then the
/// directory entry `<spec>/<name>.frost` where `name` is the last segment.
async fn resolve_module(base_dir : String, spec : String) -> Probe {
  let file_path = "\{base_dir}/\{spec}.frost"
  match module_candidate_kind(file_path) {
    RegularFile => return probe_module_file(spec, file_path)
    NotRegular =>
      return ProbeFailed(
        "module `\{spec}`: `\{file_path}` is not a regular file",
      )
    Missing => ()
  }
  let name = path_last_segment(spec)
  let dir_path = "\{base_dir}/\{spec}"
  let dir_file = "\{dir_path}/\{name}.frost"
  match module_candidate_kind(dir_file) {
    RegularFile => probe_module_file(spec, dir_file)
    NotRegular =>
      ProbeFailed("module `\{spec}`: `\{dir_file}` is not a regular file")
    Missing =>
      if @fs.exists(dir_path) {
        ProbeFailed(
          "module `\{spec}`: directory `\{dir_path}` has no `\{name}.frost` entry (tried `\{file_path}` and `\{dir_file}`)",
        )
      } else {
        ProbeFailed(
          "cannot find module `\{spec}`: tried `\{file_path}` and `\{dir_file}`",
        )
      }
  }
}

///|
/// The preloaded answer for one loader request, if any.
fn module_table_get(table : ModuleTable, key : String) -> @frost.ModuleLoad? {
  for (entry_key, result) in table {
    if entry_key == key {
      return Some(result)
    }
  }
  None
}

///|
/// Preload every module path expression reachable from `source`, recording the
/// loader's answer for each `(base_dir, spec)` request. Modules are only read,
/// not evaluated; evaluation order and side effects stay with the interpreter.
async fn preload_source(
  base_dir : String,
  source : String,
  table : ModuleTable,
  visited : Array[String],
) -> Unit {
  let specs = @frost.module_paths(source) catch {
    @frost.IncompleteInput(_)
    | @frost.SyntaxError(_, _)
    | @frost.RuntimeError(_, _) => return
  }
  for spec in specs {
    let key = module_key(base_dir, spec)
    if module_table_get(table, key) is Some(_) || visited.contains(key) {
      continue
    }
    visited.push(key)
    match resolve_module(base_dir, spec) {
      ProbeFailed(message) => table.push((key, @frost.ModuleFailed(message)))
      ProbeFound(resolved) => {
        table.push(
          (
            key,
            @frost.ModuleLoaded(
              @frost.ModuleSource::new(
                resolved.id,
                resolved.base_dir,
                resolved.source,
              ),
            ),
          ),
        )
        preload_source(resolved.base_dir, resolved.source, table, visited)
      }
    }
  }
}

///|
/// A loader answering from the preloaded table.
fn make_module_loader(table : ModuleTable) -> @frost.ModuleLoader {
  (base_dir, spec) => {
    let key = module_key(base_dir, spec)
    if module_table_get(table, key) is Some(result) {
      result
    } else {
      @frost.ModuleFailed(
        "cannot load module `\{spec}`: the module was not preloaded",
      )
    }
  }
}

///|
/// An interpreter over a preloaded module table, with `base_dir` as the entry
/// directory.
fn interpreter_for(
  base_dir : String,
  table : ModuleTable,
) -> @frost.Interpreter {
  let interpreter = @frost.Interpreter::with_loader(make_module_loader(table))
  interpreter.set_base_dir(base_dir)
  interpreter
}

///|
/// Evaluate a program whose module paths resolve from `base_dir`.
async fn run_source_at(
  base_dir : String,
  source : String,
  show_result : Bool,
) -> Unit {
  let table : ModuleTable = []
  let visited : Array[String] = []
  preload_source(base_dir, source, table, visited)
  let interpreter = interpreter_for(base_dir, table)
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
/// Evaluate a program whose module paths resolve from the current directory.
async fn run_source(source : String, show_result : Bool) -> Unit {
  run_source_at(@env.current_dir().unwrap_or("."), source, show_result)
}

///|
/// Run a script file; its module paths resolve from the file's directory.
async fn run_file(path : String) -> Unit {
  let source = @fs.read_text(path) catch {
    @os_error.OsError(_, ..) as error => {
      report_error("\{error}")
      @env.exit(1)
    }
    error => {
      report_error("\{error}")
      @env.exit(1)
    }
  }
  let base_dir = @fs.realpath(path) catch {
    @os_error.OsError(_, ..) => "."
    error => raise error
  }
  run_source_at(path_dir(base_dir), source, false)
}

///|
async fn run_repl() -> Unit {
  let base_dir = @env.current_dir().unwrap_or(".")
  let table : ModuleTable = []
  let visited : Array[String] = []
  let interpreter = interpreter_for(base_dir, table)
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
      let input = buffer.to_string()
      preload_source(base_dir, input, table, visited)
      let (value, error_message, incomplete) = eval_capture(interpreter, input)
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
