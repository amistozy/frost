///|
async fn host_double(args : Array[@frost.Value]) -> @frost.AsyncResult {
  @async.pause()
  if args[0].as_number() is Some(n) {
    @frost.AsyncOk(@frost.Value::number(n * 2.0))
  } else {
    @frost.AsyncFailed("expected a number")
  }
}

///|
async fn host_add(args : Array[@frost.Value]) -> @frost.AsyncResult {
  @async.pause()
  match (args[0].as_number(), args[1].as_number()) {
    (Some(a), Some(b)) => @frost.AsyncOk(@frost.Value::number(a + b))
    _ => @frost.AsyncFailed("expected two numbers")
  }
}

///|
async fn host_upper(args : Array[@frost.Value]) -> @frost.AsyncResult {
  @async.pause()
  if args[0].as_string() is Some(text) {
    @frost.AsyncOk(@frost.Value::string(text.to_upper()))
  } else {
    @frost.AsyncFailed("expected a string")
  }
}

///|
suberror HostBoom {
  HostBoom
}

///|
async fn host_raises(_args : Array[@frost.Value]) -> @frost.AsyncResult {
  @async.pause()
  raise HostBoom
}

///|
fn sync_eval_message(
  interpreter : @frost.Interpreter,
  source : String,
) -> String raise {
  let value = interpreter.eval(source) catch {
    @frost.RuntimeError(_, message) => return message
    @frost.SyntaxError(_, message) =>
      fail("expected runtime error, got syntax: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected runtime error, got incomplete: \{message}")
  }
  fail("expected runtime error, got \{value.display()}")
}

///|
async test "host async functions are awaited by eval_async" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  let value = interpreter.eval_async("$n <- host_double(21); > $n; $n") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_true(value.is_nil())
  assert_eq(interpreter.take_output(), "42\n")

  let explicit = @frost.Interpreter::new()
  explicit.register_async_fn("host_double", host_double)
  ignore(
    explicit.eval_async("host_double(5) { $n -> > $n }") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(explicit.take_output(), "10\n")
}

///|
async test "host async continuations can queue further host calls" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_add", host_add)
  ignore(
    interpreter.eval_async(
      "add3($a, $b, $c, &k) = { $x <- host_add($a, $b); $y <- host_add($x, $c); k($y) }; add3(1, 2, 3) { $r -> > $r }",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "6\n")
}

///|
async test "host async failures and Value conversions" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_add", host_add)
  interpreter.register_async_fn("host_upper", host_upper)
  ignore(
    interpreter.eval_async(
      "$s <- host_upper(\"frost\"); $n <- host_add(2, 3); > @{$s, $n}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{FROST, 5}\n")
  ignore(
    interpreter.eval_async("$v <- host_add(\"x\", 1); > @{$v, why}; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, expected two numbers}\n")
  assert_eq(@frost.Value::string("abc").as_string(), Some("abc"))
  assert_eq(@frost.Value::number(42).as_number(), Some(42.0))
  assert_eq(@frost.Value::boolean(true).as_bool(), Some(true))
  assert_eq(@frost.Value::nil().as_bool(), None)
}

///|
async test "host async MoonBit errors become AsyncFailed" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_raises", host_raises)
  ignore(
    interpreter.eval_async("$v <- host_raises; > @{$v, why}; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  let output = interpreter.take_output()
  assert_true(output.has_prefix("@{nil, "))
  assert_true(output.contains("HostBoom"))
}

///|
async test "built-in async sleep and pause" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "$a <- sleep(1); > \"slept\"; $b <- pause; > \"paused\"; $bad <- sleep(-1); > @{$bad, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "slept\npaused\n@{nil, `sleep` expects a non-negative integer number of milliseconds}\n",
  )
}

///|
test "sync eval rejects host async functions" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  let message = sync_eval_message(interpreter, "$n <- host_double(21); nil")
  assert_true(message.contains("eval_async"))
}
