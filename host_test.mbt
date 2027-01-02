///|
/// Run `source` and return the runtime error message it raises.
async fn host_runtime_error(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(_, message, _) => return message
    error => fail("expected a runtime error, got \{error.message()}")
  }
  fail("expected a runtime error, got \{value.display()}")
}

///|
fn host_remove_file(path : String) -> Unit {
  @fs.remove_file(path) catch {
    _ => ()
  }
}

///|
test "host value constructors and accessors" {
  let values = @frost.Value::from_array([
    @frost.Value::number(1.0),
    @frost.Value::string("x"),
    @frost.Value::boolean(true),
  ])
  assert_eq(values.type_name(), "vector")
  assert_eq(values.display(), "@{1, x, true}")
  guard values.as_vector() is Some(items) else { fail("expected a vector") }
  assert_eq(items.length(), 3)
  assert_true(items[0].as_number() is Some(one) && one == 1.0)
  assert_true(values.as_map() is None)
  assert_true(values.as_env() is None)
  assert_true(@frost.Value::string("x").as_vector() is None)
  let map = @frost.Value::from_map([
    ("b", @frost.Value::number(2.0)),
    ("a", @frost.Value::number(1.0)),
  ])
  assert_eq(map.type_name(), "map")
  assert_eq(map.display(), "#{a: 1, b: 2}")
  guard map.as_map() is Some(entries) else { fail("expected a map") }
  assert_eq(entries.map(entry => entry.0), ["a", "b"])
  assert_true(map.as_string() is None)
  let env = @frost.Value::from_env([("$x", @frost.Value::number(42.0))])
  assert_eq(env.type_name(), "env")
  assert_eq(env.display(), "<env>")
  assert_true(env.get_field("$x") is Some(field) && field.display() == "42")
  assert_true(env.get_field("$missing") is None)
  guard env.as_env() is Some(fields) else { fail("expected an env") }
  assert_eq(fields.length(), 1)
  assert_false(@frost.Value::number(3.0).is_callable())
}

///|
async test "host synchronous functions are callable and report errors" {
  let interpreter = @frost.Interpreter::builder()
    .add_function("double", args => {
      guard args.length() == 1 else {
        return Err("`double` expects 1 argument")
      }
      guard args[0].as_number() is Some(number) else {
        return Err("`double` expects a number")
      }
      Ok(@frost.Value::number(number * 2.0))
    })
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
    .add_function("make_pair", args => {
      ignore(args)
      Ok(
        @frost.Value::from_array([
          @frost.Value::number(1.0),
          @frost.Value::string("two"),
        ]),
      )
    })
    .build()
  let value = interpreter.eval_async("double(21)") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "42")
  let sum = interpreter.eval_async("sum(@{1, 2, 3})") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(sum), "6")
  let pair = interpreter.eval_async("make_pair") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(pair), "@{1, two}")
  assert_eq(
    host_runtime_error(interpreter, "double(\"x\")"),
    "`double` expects a number",
  )
  let overriding = @frost.Interpreter::builder()
    .add_function("length", args => {
      ignore(args)
      Ok(@frost.Value::string("host"))
    })
    .build()
  let replaced = overriding.eval_async("@{1, 2}.length") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(overriding.display(replaced), "host")
}

///|
async test "host asynchronous functions resume continuations" {
  let interpreter = @frost.Interpreter::builder()
    .add_async_function("later", async fn(args) {
      @async.pause()
      guard args.length() == 1 else { return Err("`later` expects 1 argument") }
      guard args[0].as_number() is Some(number) else {
        return Err("`later` expects a number")
      }
      Ok(@frost.Value::number(number + 1.0))
    })
    .build()
  let value = interpreter.eval_async("$x <- later(41); $x") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "42")
  let value = interpreter.eval_async("$x <- later(\"bad\"); > @{$x, why}; nil") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  ignore(value)
  assert_eq(interpreter.take_output(), "@{nil, `later` expects a number}\n")
}

///|
async test "builder loader and base directory resolve modules" {
  let seen : Array[String] = []
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    seen.push("\{base_dir}|\{spec}")
    if spec == "./num" && base_dir == "/entry" {
      @frost.ModuleLoaded(@frost.ModuleSource::new("num", "/entry", "42"))
    } else {
      @frost.ModuleFailed("cannot find module `\{spec}`")
    }
  }
  let interpreter = @frost.Interpreter::builder()
    .with_loader(loader)
    .with_base_dir("/entry")
    .build()
  let value = interpreter.eval_async("./num") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "42")
  assert_eq(seen, ["/entry|./num"])
}

///|
async test "builder allow_all exposes standard host builtins" {
  let interpreter = @frost.Interpreter::builder().allow_all().build()
  assert_true(
    host_runtime_error(interpreter, "read_text(42)").contains(
      "`read_text` expects a string, got number",
    ),
  )
  ignore(
    interpreter.eval_async(
      "$bad <- run_process(42, @{}); > why; $bad2 <- http_get(42); > why; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "`run_process` expects a string command\n`http_get` expects a string URL\n",
  )
}

///|
async test "async host failure stays task-local" {
  let interpreter = @frost.Interpreter::builder()
    .add_async_function("failer", async fn(args) {
      ignore(args)
      @async.pause()
      Err("async boom")
    })
    .build()
  let value = interpreter.eval_async(
    "$t = spawn { &k -> $x <- failer; k(why) }; $r <- $t.wait; $r",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "async boom")
  let failed = interpreter.eval_async("$bad <- failer; why") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(failed), "async boom")
}

///|
async test "timeout interrupts pending async host operations" {
  let interpreter = @frost.Interpreter::builder().timeout_ms(10).build()
  let message = host_runtime_error(interpreter, "<- sleep(1000); 42")
  assert_true(message.contains("timed out"))
}

///|
async test "builder capabilities enable only requested host builtins" {
  let pure = @frost.Interpreter::builder().build()
  assert_true(
    host_runtime_error(pure, "read_text(\"x\")").contains(
      "cannot call a value of type nil",
    ),
  )
  assert_true(
    host_runtime_error(pure, "run_process(42, @{})").contains(
      "cannot call a value of type nil",
    ),
  )
  assert_true(
    host_runtime_error(pure, "http_get(42)").contains(
      "cannot call a value of type nil",
    ),
  )
  let with_process = @frost.Interpreter::builder().allow_process().build()
  ignore(
    with_process.eval_async("$bad <- run_process(42, @{}); > why; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    with_process.take_output(),
    "`run_process` expects a string command\n",
  )
  let with_http = @frost.Interpreter::builder().allow_http().build()
  ignore(
    with_http.eval_async("$bad <- http_get(42); > why; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(with_http.take_output(), "`http_get` expects a string URL\n")
}

///|
async test "builder filesystem capability and root restriction" {
  let path = ".frost_host_capability_test.txt"
  host_remove_file(path)
  let prohibited = @frost.Interpreter::builder().build()
  assert_true(
    host_runtime_error(prohibited, "write_text(\"\{path}\", \"x\")").contains(
      "cannot call a value of type nil",
    ),
  )
  let enabled = @frost.Interpreter::builder().allow_filesystem().build()
  let value = enabled.eval_async(
    "write_text(\"\{path}\", \"hello\"); read_text(\"\{path}\")",
  ) catch {
    error => {
      host_remove_file(path)
      fail("unexpected error: \{error.message()}")
    }
  }
  assert_eq(enabled.display(value), "hello")
  host_remove_file(path)
  let rooted = @frost.Interpreter::builder().allow_filesystem_in(".").build()
  let value = rooted.eval_async(
    "write_text(\"\{path}\", \"ok\"); read_text(\"\{path}\")",
  ) catch {
    error => {
      host_remove_file(path)
      fail("unexpected error: \{error.message()}")
    }
  }
  assert_eq(rooted.display(value), "ok")
  host_remove_file(path)
  assert_true(
    host_runtime_error(rooted, "read_text(\"../frost_outside\")").contains(
      "outside the allowed filesystem root",
    ),
  )
  assert_true(
    host_runtime_error(rooted, "write_text(\"sub/../../frost_outside\", \"x\")").contains(
      "outside the allowed filesystem root",
    ),
  )
  let exists = rooted.eval_async("exists(\".\")") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(rooted.display(exists), "true")
}

///|
async test "host budgets bound steps, time and cancellation" {
  let bounded = @frost.Interpreter::builder().step_limit(100).build()
  assert_true(
    host_runtime_error(bounded, "spin($n) = spin($n + 1); spin(0)").contains(
      "step budget exceeded",
    ),
  )
  let enough = @frost.Interpreter::builder().step_limit(100000).build()
  let value = enough.eval_async("1 + 2") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(enough.display(value), "3")
  let timed = @frost.Interpreter::builder().timeout_ms(0).build()
  assert_true(
    host_runtime_error(timed, "spin($n) = spin($n + 1); spin(0)").contains(
      "timed out",
    ),
  )
  let holder : Array[@frost.Interpreter?] = [None]
  let cancellable = @frost.Interpreter::builder()
    .add_function("stop", args => {
      ignore(args)
      match holder[0] {
        Some(interpreter) => interpreter.cancel()
        None => ()
      }
      Ok(@frost.Value::nil())
    })
    .build()
  holder[0] = Some(cancellable)
  assert_true(
    host_runtime_error(cancellable, "stop; 42").contains("evaluation cancelled"),
  )
}

///|
/// Run `source` and return the runtime error's position and message.
async fn host_runtime_error_at(
  interpreter : @frost.Interpreter,
  source : String,
) -> (@frost.Position, String) {
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(position, message, _) => return (position, message)
    error => fail("expected a runtime error, got \{error.message()}")
  }
  fail("expected a runtime error, got \{interpreter.display(value)}")
}

///|
async test "host context functions receive receiver and arguments" {
  let interpreter = @frost.Interpreter::builder()
    .add_context_function("self_type", call => {
      Ok(@frost.Value::string(call.receiver.type_name()))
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
    .add_async_context_function("later_type", async fn(call) {
      @async.pause()
      Ok(@frost.Value::string(call.receiver.type_name()))
    })
    .build()
  let value = interpreter.eval_async("$v = @{1, 2}; $v.self_type") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "vector")
  let value = interpreter.eval_async("$n = 21; $n.scale(2)") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "42")
  let value = interpreter.eval_async("$v = @{1, 2}; $v.{ self_type }") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "vector")
  let value = interpreter.eval_async("$v = @{3}; $x <- $v.later_type; $x") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "vector")
}

///|
async test "host error mode chooses raising or recoverable failures" {
  let recoverable = @frost.Interpreter::builder()
    .host_error_mode(@frost.HostErrorMode::Recoverable)
    .add_function("boom", args => {
      ignore(args)
      Err("host boom")
    })
    .add_context_function("context_boom", call => {
      ignore(call)
      Err("context boom")
    })
    .build()
  let value = recoverable.eval_async("$a = boom; @{$a, why}") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(recoverable.display(value), "@{nil, host boom}")
  let value = recoverable.eval_async("$b = context_boom; @{$b, why}") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(recoverable.display(value), "@{nil, context boom}")
  let raising = @frost.Interpreter::builder()
    .add_function("boom", args => {
      ignore(args)
      Err("host boom")
    })
    .build()
  assert_eq(host_runtime_error(raising, "boom"), "host boom")
}

///|
async test "evaluation timeout reports the last evaluated position" {
  let interpreter = @frost.Interpreter::builder().timeout_ms(100).build()
  let (position, message) = host_runtime_error_at(
    interpreter, "1 + 1;\n<- sleep(1000);\n42",
  )
  assert_true(message.contains("timed out after 100 ms"))
  assert_eq(position.line(), 2)
}

///|
async test "value json conversion round trips structured data" {
  let value = @frost.Value::from_map([
    (
      "items",
      @frost.Value::from_array([
        @frost.Value::number(1.0),
        @frost.Value::boolean(true),
        @frost.Value::nil(),
        @frost.Value::string("x"),
      ]),
    ),
    ("name", @frost.Value::string("frost")),
  ])
  let text = match value.to_json_string() {
    Some(text) => text
    None => fail("expected JSON text")
  }
  assert_eq(text, "{\"name\":\"frost\",\"items\":[1,true,null,\"x\"]}")
  let parsed = @json.parse(text) catch { _ => fail("expected valid JSON") }
  let round = @frost.Value::from_json(parsed)
  assert_eq(round.display(), "#{name: frost, items: @{1, true, nil, x}}")
  let json = match round.to_json() {
    Some(json) => json
    None => fail("expected JSON")
  }
  assert_eq(json.stringify(), text)
  let from_string = match @frost.Value::from_json_string(text) {
    Some(value) => value
    None => fail("expected a value")
  }
  assert_eq(from_string.display(), round.display())
  guard @frost.Value::from_json_string("{invalid") is None else {
    fail("expected invalid JSON to answer None")
  }
  let env = @frost.Value::from_env([("$x", @frost.Value::number(1.0))])
  guard env.to_json() is None else { fail("expected an env not to be JSON") }
  guard env.to_json_string() is None else {
    fail("expected an env not to be JSON text")
  }
  let nested = @frost.Value::from_array([env])
  guard nested.to_json_string() is None else {
    fail("expected nested non-data to answer None")
  }
  let keyed = @frost.Value::from_map([("env", env)])
  guard keyed.to_json() is None else {
    fail("expected mapped non-data to answer None")
  }
}

///|
async test "budget timeouts report pending operation positions" {
  let immediate = @frost.Interpreter::builder().timeout_ms(0).build()
  let (position, message) = host_runtime_error_at(immediate, "1 + 1")
  assert_eq(message, "evaluation timed out after 0 ms")
  assert_eq(position.line(), 1)
  assert_true(position.column() > 0)
  let interpreter = @frost.Interpreter::builder()
    .timeout_ms(100)
    .add_async_function("slow", async fn(args) {
      ignore(args)
      @async.sleep(5000)
      Ok(@frost.Value::string("done"))
    })
    .build()
  let async_source = "1 + 1;\n$x <- slow;\n$x"
  let (position, message) = host_runtime_error_at(interpreter, async_source)
  assert_true(message.contains("timed out after 100 ms"))
  assert_eq(position.line(), 2)
  let wait_source =
    #|$t = spawn { &k -> <- sleep(5000); k(1) };
    #|$v <- $t.wait;
    #|$v
  let (position, message) = host_runtime_error_at(interpreter, wait_source)
  assert_true(message.contains("timed out after 100 ms"))
  assert_eq(position.line(), 2)
  let wait_timeout_source =
    #|$t = spawn { &k -> <- sleep(5000); k(1) };
    #|$v <- $t.wait_timeout(4000);
    #|$v
  let (position, message) = host_runtime_error_at(
    interpreter, wait_timeout_source,
  )
  assert_true(message.contains("timed out after 100 ms"))
  assert_eq(position.line(), 2)
  let wait_any_source =
    #|$t = spawn { &k -> <- sleep(5000); k(1) };
    #|$v <- wait_any(@{$t});
    #|$v
  let (position, message) = host_runtime_error_at(interpreter, wait_any_source)
  assert_true(message.contains("timed out after 100 ms"))
  assert_eq(position.line(), 2)
}

///|
async test "recoverable host failures stay task-local" {
  let interpreter = @frost.Interpreter::builder()
    .host_error_mode(@frost.HostErrorMode::Recoverable)
    .add_function("root_boom", args => {
      ignore(args)
      Err("root boom")
    })
    .add_function("task_boom", args => {
      ignore(args)
      Err("task boom")
    })
    .add_async_function("async_boom", async fn(args) {
      ignore(args)
      @async.pause()
      Err("async boom")
    })
    .add_async_function("raised_boom", async fn(args) {
      ignore(args)
      @async.pause()
      raise Failure("async raised")
    })
    .add_async_context_function("context_raised", async fn(call) {
      ignore(call)
      @async.pause()
      raise Failure("context raised")
    })
    .add_async_function("custom_raised", async fn(args) {
      ignore(args)
      @async.pause()
      raise HostRaised("custom raised")
    })
    .build()
  let source =
    #|$r = root_boom;
    #|$t = spawn { &k -> $x = task_boom; k(why) };
    #|$v <- $t.wait;
    #|@{$r, $v, why}
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{nil, task boom, root boom}")
  let transfer =
    #|$t = spawn { &k -> $x = task_boom; k(nil) };
    #|$v <- $t.wait;
    #|@{$v, why}
  let value = interpreter.eval_async(transfer) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{nil, task boom}")
  let async_source =
    #|$x <- async_boom;
    #|@{$x, why}
  let value = interpreter.eval_async(async_source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{nil, async boom}")
  let raised_source =
    #|$x <- raised_boom;
    #|$first = why;
    #|$y <- context_raised;
    #|@{$x, $first, $y, why}
  let value = interpreter.eval_async(raised_source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(value),
    "@{nil, async raised, nil, context raised}",
  )
  let custom_source =
    #|$x <- custom_raised;
    #|@{$x, why}
  let value = interpreter.eval_async(custom_source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_true(interpreter.display(value).contains("HostRaised"))
}

///|
/// A host error that is not `Failure` still becomes a recoverable async reason.
#derive(Debug)
suberror HostRaised {
  HostRaised(String)
}

///|
async test "value json conversion handles edge cases" {
  guard @frost.Value::number(@double.not_a_number).to_json() is None else {
    fail("expected NaN not to be JSON")
  }
  guard @frost.Value::number(@double.infinity).to_json_string() is None else {
    fail("expected infinity not to be JSON text")
  }
  guard @frost.Value::number(@double.neg_infinity).to_json() is None else {
    fail("expected negative infinity not to be JSON")
  }
  let fraction = match @frost.Value::number(1.5).to_json_string() {
    Some(text) => text
    None => fail("expected JSON text for 1.5")
  }
  assert_eq(fraction, "1.5")
  let quoted = match @frost.Value::string("line\n\"quote\"").to_json_string() {
    Some(text) => text
    None => fail("expected JSON text for a string")
  }
  assert_eq(quoted, "\"line\\n\\\"quote\\\"\"")
  let round = match @frost.Value::from_json_string(quoted) {
    Some(value) => value
    None => fail("expected a decoded string")
  }
  assert_eq(round.display(), "line\n\"quote\"")
  let empty_object = match @frost.Value::from_json_string(" { } ") {
    Some(value) => value
    None => fail("expected an empty object")
  }
  assert_eq(empty_object.display(), "#{}")
  let empty_array = match @frost.Value::from_json_string("[ ]") {
    Some(value) => value
    None => fail("expected an empty array")
  }
  assert_eq(empty_array.display(), "@{}")
  let large = match @frost.Value::from_json_string("123456789") {
    Some(value) => value
    None => fail("expected a large number")
  }
  assert_eq(large.display(), "123456789")
  let exponent = match @frost.Value::from_json_string("1.5e2") {
    Some(value) => value
    None => fail("expected a number")
  }
  assert_eq(exponent.display(), "150")
  let null = match @frost.Value::from_json_string("null") {
    Some(value) => value
    None => fail("expected null")
  }
  assert_true(null.is_nil())
  let false_value = match @frost.Value::from_json_string("false") {
    Some(value) => value
    None => fail("expected false")
  }
  assert_eq(false_value.display(), "false")
  let constructed = @frost.Value::from_json(
    @json.Json::object(
      Map([
        ("flag", @json.Json::boolean(true)),
        ("items", @json.Json::array([@json.Json::null()])),
      ]),
    ),
  )
  assert_eq(constructed.display(), "#{flag: true, items: @{nil}}")
  let interpreter = @frost.Interpreter::new()
  let task = interpreter.eval_async("$t = spawn { &k -> k(1) }; $t") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(task.type_name(), "task")
  guard task.to_json() is None else { fail("expected a task not to be JSON") }
}

///|
async test "host errors point at the host call with the caller trace" {
  let interpreter = @frost.Interpreter::builder()
    .add_function("host_fail", args => {
      ignore(args)
      Err("host exploded")
    })
    .build()
  let source =
    #|use_host($v) = host_fail($v);
    #|outer($v) = use_host($v) + 1;
    #|outer(1)
  let value = interpreter.eval_async(source) catch {
    error => {
      let error : @frost.FrostError = error
      let rendered = interpreter.render_error(error, source)
      assert_true(rendered.contains("runtime error: line 1: host exploded"))
      assert_true(rendered.contains("  1 | use_host($v) = host_fail($v);"))
      assert_true(rendered.contains("call trace:"))
      assert_true(rendered.contains("  in use_host (line 2)"))
      assert_true(rendered.contains("  in outer (line 3)"))
      let trace = interpreter.last_trace()
      assert_eq(trace.frames.map(frame => frame.name), ["use_host", "outer"])
      assert_eq(trace.frames.map(frame => frame.position.line()), [2, 3])
      return
    }
  }
  fail("expected a host error, got \{value.display()}")
}

///|
async test "recoverable host failures record their caller trace" {
  let interpreter = @frost.Interpreter::builder()
    .add_function("host_soft", args => {
      ignore(args)
      Err("soft host error")
    })
    .host_error_mode(@frost.HostErrorMode::Recoverable)
    .build()
  let source =
    #|soft($v) = host_soft($v);
    #|soft(1);
    #|1 / 0
  let value = interpreter.eval_async(source) catch {
    error => {
      let rendered = interpreter.render_error(error, source)
      assert_true(rendered.contains("runtime error: line 3: division by zero"))
      assert_true(rendered.contains("last failure: soft host error"))
      assert_true(rendered.contains("last failure trace:"))
      assert_true(rendered.contains("  in soft (line 2)"))
      return
    }
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "host output sink streams print and println chunks" {
  let chunks : Array[String] = []
  let interpreter = @frost.Interpreter::new()
  interpreter.set_output_sink(Some(fn(text : String) { chunks.push(text) }))
  ignore(
    interpreter.eval_async(
      "print(\"a\"); println(\"b\"); > \"c\"; println; print(\"d\")",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(chunks, ["a", "b", "\n", "c", "\n", "\n", "d"])
  assert_eq(interpreter.take_output(), "")
  interpreter.set_output_sink(None)
  ignore(
    interpreter.eval_async("print(\"e\")") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "e")
}
