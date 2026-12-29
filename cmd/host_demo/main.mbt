///|
/// The Frost source run by the host demo: host functions, call context, a
/// recoverable host failure, async host operations and JSON conversion.
fn demo_source() -> String {
  let source =
    #|$n = 21;
    #|$v = @{1, 2, 3};
    #|$scaled = $n.scale(2);
    #|$kind = $v.kind;
    #|$total = sum($v);
    #|$bad = boom;
    #|$parsed = parse_json("{\"name\":\"frost\",\"items\":[1,true,null]}");
    #|$encoded = encode_json($parsed);
    #|$t = spawn { &k -> $s <- $v.slow_kind; k($s) };
    #|$task_kind <- $t.wait;
    #|@{$total, $scaled, $kind, $bad, why, $encoded, $task_kind}
  source
}

///|
/// Build the demo interpreter with host functions, a capability, recoverable
/// host errors and resource budgets.
fn demo_interpreter() -> @frost.Interpreter {
  @frost.Interpreter::builder()
  .allow_filesystem_in(".")
  .add_function("sum", args => {
    guard args.length() == 1 && args[0].as_vector() is Some(items) else {
      return Err("`sum` expects a vector")
    }
    let mut total = 0.0
    for item in items {
      guard item.as_number() is Some(number) else {
        return Err("`sum` expects a vector of numbers")
      }
      total += number
    }
    Ok(@frost.Value::number(total))
  })
  .add_context_function("scale", call => {
    guard call.arguments.length() == 1 else {
      return Err("`scale` expects 1 argument")
    }
    guard call.receiver.as_number() is Some(base) &&
      call.arguments[0].as_number() is Some(factor) else {
      return Err("`scale` expects numbers")
    }
    Ok(@frost.Value::number(base * factor))
  })
  .add_context_function("kind", call => {
    Ok(@frost.Value::string(call.receiver.type_name()))
  })
  .add_async_context_function("slow_kind", async fn(call) {
    @async.pause()
    Ok(@frost.Value::string(call.receiver.type_name()))
  })
  .add_function("boom", args => {
    ignore(args)
    Err("host reported a recoverable failure")
  })
  .add_function("parse_json", args => {
    guard args.length() == 1 && args[0].as_string() is Some(text) else {
      return Err("`parse_json` expects a string")
    }
    match @frost.Value::from_json_string(text) {
      Some(value) => Ok(value)
      None => Err("invalid JSON")
    }
  })
  .add_function("encode_json", args => {
    guard args.length() == 1 else {
      return Err("`encode_json` expects 1 argument")
    }
    match args[0].to_json_string() {
      Some(text) => Ok(@frost.Value::string(text))
      None => Err("that value is not JSON data")
    }
  })
  .host_error_mode(@frost.HostErrorMode::Recoverable)
  .step_limit(100_000)
  .output_limit(10_000)
  .build()
}

///|
/// Report a demo failure and exit with a non-zero status.
fn fail_demo(message : String) -> Unit {
  println("host_demo: \{message}")
  @env.exit(1)
}

///|
/// Evaluate `source`; print its rendered runtime error and answer true when it
/// failed, or report the unexpected value and answer false.
async fn report_failure(
  interpreter : @frost.Interpreter,
  source : String,
  label : String,
) -> Bool {
  let value = interpreter.eval_async(source) catch {
    error => {
      println("[\{label}]")
      println(interpreter.render_error(error, source))
      return true
    }
  }
  println(
    "host_demo: \{label}: expected an error, got \{interpreter.display(value)}",
  )
  false
}

///|
fn main {
  let interpreter = demo_interpreter()
  let source = demo_source()
  let value = interpreter.eval_async(source) catch {
    error => {
      fail_demo(
        "demo program failed:\n\{interpreter.render_error(error, source)}",
      )
      return
    }
  }
  let shown = interpreter.display(value) catch {
    error => {
      fail_demo("display failed: \{error.message()}")
      return
    }
  }
  let expected = "@{6, 42, vector, nil, host reported a recoverable failure, {\"name\":\"frost\",\"items\":[1,true,null]}, vector}"
  if shown != expected {
    fail_demo("unexpected demo value: \{shown}")
  }
  println("[hosted program]")
  println(shown)
  let pure = @frost.Interpreter::builder().build()
  guard report_failure(pure, "read_text(\".\")", "capability denied") else {
    @env.exit(1)
  }
  let bounded = @frost.Interpreter::builder().step_limit(50).build()
  guard report_failure(
    bounded, "spin($n) = spin($n + 1);\nspin(0)", "step budget",
  ) else {
    @env.exit(1)
  }
  let nested = @frost.Interpreter::builder().build()
  guard report_failure(
    nested, "inner($x) = 1 / $x;\nouter($x) = inner($x) + 1;\nouter(0)", "call trace",
  ) else {
    @env.exit(1)
  }
}
