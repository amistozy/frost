///|
fn version() -> String {
  "0.4.0"
}

///|
fn usage() -> String {
  let text =
    $|Frost \{version()} — first-class environments, immutable data
    $|
    $|Usage:
    $|  frost FILE             Run a source file
    $|  frost -                Run a program read from standard input
    $|  frost -e SOURCE        Evaluate SOURCE and print its value
    $|  frost check FILE       Check a program's syntax without running it
    $|  frost check -          Check a program read from standard input
    $|  frost -h, --help       Show this help
    $|  frost -V, --version    Show the version
    $|
    $|Syntax at a glance:
    $|  $x = expr              bind a value name; $x reads it
    $|  &f = value             bind a callable name; f calls it, &f reads it
    $|  f($x, $y = 1) = expr   define a function under &f, with defaults
    $|  f = expr               define a zero-parameter function
    $|  $a = 1, &b = 2;        bind several names in one statement
    $|  $x += 1; $x .= rev;    update sugar for = name op value / = name.tail
    $|  > expr                 print like println and answer nil
    $|  { stmt; expr }         block: local scope, answers its last statement
    $|  if cond then a else b  conditional expression; and chains conditions
    $|  expr is pattern        test and capture names for later conditions
    $|  if? cond then a; rest  use rest as the fallback branch
    $|  if! cond else b; rest  run rest on success, b on failure
    $|  #{ "a": 1 }            persistent map
    $|  @{ 1, 2, ..$xs }       persistent vector; .. spreads a vector or nil
    $|  "n = "(expr)           interpolation; adjacent string literals concatenate
    $|  ?{ expr, ... }         labelled interpolation: "{expr = value, ...}"
    $|  ./math                 module value: ./math.frost or ./math/math.frost
    $|
    $|Frames and values:
    $|  Every value is an immutable payload with an optional scope. An environment
    $|  is a value whose payload is a scope, so fields, methods and namespaces are
    $|  just names attached to values. $x and &f are distinct name slots; a bare f
    $|  calls &f with no arguments. Calls always go through a name, and a
    $|  zero-argument call is written without parentheses.
    $|
    $|  Code runs in a frame around self. A dot opens a frame on the receiver:
    $|  value.f(args) is value.{ f(args) }, value.$x reads a field, value.[i]
    $|  calls get(i), and value.{ ... } runs a block with value as self.
    $|  self = value switches the subject; a nil receiver resolves to the current
    $|  self. Lookup checks the frame, the subject's scope, the builtins, then
    $|  nil; ^name reads a caller name from the ambient frame.
    $|
    $|  A function called directly is dynamic: its parameters extend the caller's
    $|  frame. Reading &f as a value wraps it in a callable value over the current
    $|  payload and scope with &call bound. Lambdas { $x -> body } are sugar for
    $|  a value with call($x) = body; trailing blocks become lambda arguments,
    $|  $x, $y <- f(a); rest passes the rest of the block as a lambda, and tail
    $|  calls use constant stack space.
    $|
    $|  Bindings are immutable. $e.$x = v rebuilds the value along a path in a new
    $|  frame; $e.[i] = v, $e.$x += v and $e.$x .= f follow the same rule. A
    $|  binding list evaluates every right-hand side before applying writes.
    $|  $xs.[0] reads one element; [0] reads get(0) on the current subject.
    $|
    $|  Patterns include literals, $x/&f captures, non-nil captures $x?/&f?,
    $|  vector and map patterns, env patterns { $x, $y = pattern }, or-patterns
    $|  p | q, as, and (p with $x = value). Recoverable failures return nil;
    $|  fail($msg) records a reason and why reads the latest one.
    $|
    $|See SPEC.md for the full language.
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
/// Evaluate one input and classify its outcome: the value, or the message of
/// the error the input raised.
async fn eval_capture(
  interpreter : @frost.Interpreter,
  source : String,
) -> (@frost.Value?, String) {
  let value = interpreter.eval_async(source) catch {
    // Render against the source the error came from: the program, or a module
    // source it points into.
    error => return (None, interpreter.render_error(error, source))
  }
  (Some(value), "")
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
  guard display_result(interpreter, value) is Some(text) else { return false }
  write_stdout("\{text}\n")
  true
}

///|
/// The preloaded module answers, keyed by `module_key`.
type ModuleTable = Array[(String, @frost.ModuleLoad)]

///|
/// The directory part of a path, in either separator style; `.` when the path
/// has no directory.
fn path_dir(path : String) -> String {
  let found = match (path.rev_find("/"), path.rev_find("\\")) {
    (Some(slash), Some(backslash)) => Some(Int32::max(slash, backslash))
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
    error => return ProbeFailed("cannot load module `\{spec}`: \{error}")
  }
  let source = @fs.read_text(chosen) catch {
    error => return ProbeFailed("cannot load module `\{spec}`: \{error}")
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
        "cannot load module `\{spec}`: `\{file_path}` is not a regular file",
      )
    Missing => ()
  }
  let name = path_last_segment(spec)
  let dir_path = "\{base_dir}/\{spec}"
  let dir_file = "\{dir_path}/\{name}.frost"
  match module_candidate_kind(dir_file) {
    RegularFile => probe_module_file(spec, dir_file)
    NotRegular =>
      ProbeFailed(
        "cannot load module `\{spec}`: `\{dir_file}` is not a regular file",
      )
    Missing =>
      if @fs.exists(dir_path) {
        ProbeFailed(
          "cannot load module `\{spec}`: directory `\{dir_path}` has no `\{name}.frost` entry (tried `\{file_path}` and `\{dir_file}`)",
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
  table.iter().find_first(entry => entry.0 == key).map(entry => entry.1)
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
  let specs = @frost.module_paths(source) catch { _ => return }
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
  show_result~ : Bool,
) -> Unit {
  let table : ModuleTable = []
  let visited : Array[String] = []
  preload_source(base_dir, source, table, visited)
  let interpreter = interpreter_for(base_dir, table)
  let (value, error_message) = eval_capture(interpreter, source)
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
async fn run_source(source : String, show_result~ : Bool) -> Unit {
  run_source_at(@env.current_dir().unwrap_or("."), source, show_result~)
}

///|
/// Run a script file; its module paths resolve from the file's directory.
async fn run_file(path : String) -> Unit {
  let source = @fs.read_text(path) catch {
    error => {
      report_error("\{error}")
      @env.exit(1)
    }
  }
  let base_dir = @fs.realpath(path) catch {
    @os_error.OsError(_, ..) => "."
    error => raise error
  }
  run_source_at(path_dir(base_dir), source, show_result=false)
}

///|
/// Parse the arguments of `frost check`: an optional `--json` and one input,
/// a file path or `-` for standard input.
fn parse_check_args(args : ArrayView[String]) -> (String, Bool)? {
  let mut json = false
  let mut input : String? = None
  for arg in args {
    if arg == "--json" {
      json = true
    } else if input is None && (arg == "-" || !arg.has_prefix("-")) {
      input = Some(arg)
    } else {
      return None
    }
  }
  input.map(path => (path, json))
}

///|
/// The JSON object `frost check --json` prints when the source is valid.
fn check_ok_json() -> String {
  let object : Map[String, Json] = Map([])
  object.set("ok", Json::boolean(true))
  Json::object(object).stringify()
}

///|
/// The JSON object `frost check --json` prints for a syntax error.
fn check_error_json(error : @frost.FrostError) -> String {
  let object : Map[String, Json] = Map([])
  object.set("ok", Json::boolean(false))
  match error {
    @frost.SyntaxError(position, message) => {
      object.set("kind", Json::string("syntax"))
      object.set("line", Json::number(position.line().to_double()))
      object.set("column", Json::number(position.column().to_double()))
      object.set("message", Json::string(message))
    }
    other => {
      object.set("kind", Json::string("error"))
      object.set("line", Json::number(1.0))
      object.set("column", Json::number(1.0))
      object.set("message", Json::string(other.message()))
    }
  }
  Json::object(object).stringify()
}

///|
/// Check one source and answer its report and whether it was valid. The JSON
/// report is one object for editors; the human report is the rendered error,
/// empty on success.
fn check_outcome(source : String, json~ : Bool) -> (String, Bool) {
  @frost.check_source(source) catch {
    error =>
      return (
        if json {
          check_error_json(error)
        } else {
          error.render(source)
        },
        false,
      )
  }
  (if json { check_ok_json() } else { "" }, true)
}

///|
/// Run `frost check [--json] FILE|-`: parse only, never evaluate or rewrite.
async fn run_check(path : String, json~ : Bool) -> Unit {
  let source = if path == "-" {
    read_stdin()
  } else {
    @fs.read_text(path) catch {
      error => {
        report_error("\{error}")
        @env.exit(1)
      }
    }
  }
  let (report, ok) = check_outcome(source, json~)
  if json {
    write_stdout("\{report}\n")
  } else if !ok {
    report_error(report)
  }
  if !ok {
    @env.exit(1)
  }
}

///|
/// The command line: `frost [-e SOURCE] [FILE|-]`, `frost check [--json]
/// FILE|-`, plus `--help` and `--version`. `@argparse` parses the program
/// arguments; the informational flags and `check` are answered before parsing
/// so their text stays Frost's own.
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
  if args is ["check", .. rest] {
    match parse_check_args(rest) {
      Some((path, json)) => run_check(path, json~)
      None => {
        report_error("usage: frost check [--json] FILE|-")
        @env.exit(1)
      }
    }
    return
  }
  let command = @argparse.Command(
    "frost",
    about="A small language with first-class environments and immutable data",
    options=[
      @argparse.OptionArg(
        "eval",
        short='e',
        about="Evaluate SOURCE and print its result",
      ),
    ],
    positionals=[
      @argparse.PositionArg(
        "input",
        about="Source file, or `-` for standard input",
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
      report_error("cannot combine `-e` with a file argument")
      @env.exit(1)
    }
    run_source(text, show_result=true)
  } else if input is Some(["-", ..]) {
    let text = read_stdin()
    run_source(text, show_result=false)
  } else if input is Some([path, ..]) {
    run_file(path)
  } else {
    report_error("missing input; pass FILE, `-`, or `-e SOURCE`")
    @env.exit(1)
  }
}
