///|
/// Run a child process and collect its output as a Frost env.
async fn builtin_async_run_process(
  args : Array[Value],
) -> Result[Value, String] {
  guard args.length() == 2 else {
    return Err("`run_process` expects 2 arguments, got \{args.length()}")
  }
  guard args[0].as_string() is Some(command) else {
    return Err("`run_process` expects a string command")
  }
  guard args[1].payload is PVector(VectorValue(items)) else {
    return Err("`run_process` expects a vector of string arguments")
  }
  let child_arguments : Array[String] = Array(capacity=items.length())
  for item in items {
    guard item.as_string() is Some(argument) else {
      return Err("`run_process` expects a vector of string arguments")
    }
    child_arguments.push(argument)
  }
  let result = @process.run(
    command,
    child_arguments,
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
  )
  let stdout = result.stdout_text()
  let stderr = result.stderr_text()
  Ok(
    Value::env(
      @sorted_map.SortedMap([
        ("$code", Value::number(result.exit_code.to_double())),
        ("$stdout", Value::string(stdout)),
        ("$stderr", Value::string(stderr)),
      ]),
    ),
  )
}

///|
/// Wrap the process builtin with an exact-match command allowlist. Malformed
/// arguments still reach the underlying builtin for their usual diagnostics.
fn restricted_run_process_builtin(commands : Array[String]) -> BuiltinFn {
  async_host_builtin_fn("run_process", async fn(args) {
    guard args.length() == 2 else { return builtin_async_run_process(args) }
    guard args[0].as_string() is Some(command) else {
      return builtin_async_run_process(args)
    }
    guard commands.contains(command) else {
      return Err(
        "`run_process` command `\{command}` is not allowed by this interpreter",
      )
    }
    builtin_async_run_process(args)
  })
}
