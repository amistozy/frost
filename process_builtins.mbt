///|
/// Run a child process and collect its output as a Frost env.
async fn builtin_async_run_process(
  args : Array[Value],
) -> Result[Value, String] {
  if args.length() != 2 {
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
