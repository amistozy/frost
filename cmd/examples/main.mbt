///|
/// Write and clear whatever the example program printed so far.
async fn flush_output(interpreter : @frost.Interpreter) -> Unit {
  let output = interpreter.take_output()
  if !output.is_empty() {
    @stdio.stdout.write(@utf8.encode(output))
  }
}

///|
/// Report one failed example script and its output so far.
async fn report_example_failure(
  interpreter : @frost.Interpreter,
  path : String,
  source : String,
  error : @frost.FrostError,
) -> Bool {
  flush_output(interpreter)
  @stdio.stderr.write(
    @utf8.encode("\{path}: \{interpreter.render_error(error, source)}\n"),
  )
  false
}

///|
/// Run every `examples/*.frost` script through the interpreter. The CLI takes
/// one file at a time, so the CI job uses this runner instead of listing them:
/// a new example is picked up as soon as it is added.
async fn run_one(name : String) -> Bool {
  let path = "examples/\{name}"
  if !@fs.exists(path) {
    @stdio.stderr.write(@utf8.encode("examples: cannot read \{path}\n"))
    return false
  }
  let source = @fs.read_text(path)
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    error => return report_example_failure(interpreter, path, source, error)
  }
  ignore(value)
  flush_output(interpreter)
  true
}

///|
fn main {
  let files = @fs.readdir("examples", sort=true)
  let mut failures = 0
  for name in files {
    if name.has_suffix(".frost") && !run_one(name) {
      failures += 1
    }
  }
  if failures > 0 {
    @stdio.stderr.write(@utf8.encode("\{failures} example(s) failed\n"))
    @env.exit(1)
  }
}
