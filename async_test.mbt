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
async test "direct-style host async calls resume transparently" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  let value = interpreter.eval_async("$n = host_double(21); > $n; $n") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "42\n")
  assert_eq(interpreter.display(value), "42")

  let nested = @frost.Interpreter::new()
  nested.register_async_fn("host_add", host_add)
  let value = nested.eval_async(
    "add3($a, $b, $c) = { $x = host_add($a, $b); $y = host_add($x, $c); $y }; add3(1, 2, 3)",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(nested.display(value), "6")
}

///|
async test "host async failures use the error slot and Value conversions" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_add", host_add)
  interpreter.register_async_fn("host_upper", host_upper)
  ignore(
    interpreter.eval_async(
      "$s = host_upper(\"frost\"); $n = host_add(2, 3); > @{$s, $n}; $v = host_add(\"x\", 1); > @{$v, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{FROST, 5}\n@{nil, expected two numbers}\n",
  )
  assert_eq(@frost.Value::string("abc").as_string(), Some("abc"))
  assert_eq(@frost.Value::number(42).as_number(), Some(42.0))
  assert_eq(@frost.Value::boolean(true).as_bool(), Some(true))
  assert_eq(@frost.Value::nil().as_bool(), None)
}

///|
async test "host async MoonBit errors become failures" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_raises", host_raises)
  ignore(
    interpreter.eval_async("$v = host_raises; > @{$v, why}; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  let output = interpreter.take_output()
  assert_true(output.has_prefix("@{nil, "))
  assert_true(output.contains("HostBoom"))
}

///|
async test "built-in async sleep and pause in direct style" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "sleep(1); > \"slept\"; pause; > \"paused\"; $bad = sleep(-1); > @{$bad, why}; nil",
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
async test "spawn and wait direct style with a fixed coroutine pool" {
  let interpreter = @frost.Interpreter::new()
  interpreter.set_async_pool_size(1)
  interpreter.register_async_fn("host_double", host_double)
  let value = interpreter.eval_async(
    "$inner = spawn { $x = host_double(20); $x + 2 }; $outer = spawn { wait($inner) + 1 }; $t = wait($outer); > $t; $t",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "43\n")
  assert_eq(interpreter.display(value), "43")

  // Six tasks share a two-slot pool; tracked operations never exceed it.
  let tracked_interp = @frost.Interpreter::new()
  tracked_interp.set_async_pool_size(2)
  let counters : Array[Int32] = [0, 0]
  tracked_interp.register_async_fn("tracked", async fn(args) {
    counters[0] += 1
    if counters[0] > counters[1] {
      counters[1] = counters[0]
    }
    @async.sleep(5)
    counters[0] -= 1
    @frost.AsyncOk(args[0])
  })
  ignore(
    tracked_interp.eval_async(
      "$t1 = spawn { tracked(1) }; $t2 = spawn { tracked(2) }; $t3 = spawn { tracked(3) }; $t4 = spawn { tracked(4) }; $t5 = spawn { tracked(5) }; $t6 = spawn { tracked(6) }; wait($t1) + wait($t2) + wait($t3) + wait($t4) + wait($t5) + wait($t6)",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(counters[1], 2)
  assert_eq(counters[0], 0)
}

///|
async test "task failure transfers to the waiting task" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "$t = spawn { fail(\"child failed\"); nil }; $r = wait($t); > @{$r, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, child failed}\n")
}

///|
test "sync eval rejects direct host async calls" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  let message = sync_eval_message(interpreter, "$n = host_double(21); $n")
  assert_true(message.contains("eval_async"))
}

///|
async test "direct async calls work inside callback builtins" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  let value = interpreter.eval_async(
    "$ys = @{1, 2, 3}.map { $x -> $y = host_double($x); $y + 1 }; $zs = $ys.filter { $x -> host_double($x) > 8 }; @{$ys, $zs}",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{@{3, 5, 7}, @{5, 7}}")
}

///|
async test "spawned task output is shared and tasks finish before eval_async returns" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async("spawn { > \"from task\" }; > \"from main\"; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  let output = interpreter.take_output()
  assert_true(output.contains("from main"))
  assert_true(output.contains("from task"))
}

///|
async test "task handles are opaque" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$t = spawn { 1 }; $r = @{$t.type, $t.str, $t == $t}; wait($t); $r",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{task, <task>, false}")
}

///|
async test "direct async flows through control flow and interpolation" {
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_fn("host_double", host_double)
  interpreter.register_async_fn("host_upper", host_upper)
  let value = interpreter.eval_async(
    "$ok = if host_double(21) == 42 then \"yes\" else \"no\"; $out = \"got \"(host_upper(\"frost\")) \" \"($ok); @{$out, host_double(2), host_double(3)}",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{got FROST yes, 4, 6}")
  // A second eval_async on the same interpreter starts a fresh task group.
  let again = interpreter.eval_async("host_double(5)") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(again), "10")
}

///|
async test "async evaluator keeps tail calls iterative" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(100000)",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "5000050000")
}
