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
async test "built-in async sleep and pause in continuation style" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "<- sleep(1); > \"slept\"; <- pause; > \"paused\"; $bad <- sleep(-1); > @{$bad, why}; nil",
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
async test "spawn and wait with explicit done" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$inner = spawn { &done -> <- sleep(1); $x = 40; done($x + 2) }; $outer = spawn { &done -> $r <- $inner.wait; done($r + 1) }; $t <- $outer.wait; > $t; $t",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "43\n")
  assert_eq(interpreter.display(value), "43")
}

///|
async test "spawned tasks share the fixed operation pool without deadlock" {
  let interpreter = @frost.Interpreter::new()
  interpreter.set_async_pool_size(1)
  let value = interpreter.eval_async(
    "$t1 = spawn { &done -> <- sleep(0); done(1) }; $t2 = spawn { &done -> <- sleep(0); done(2) }; $t3 = spawn { &done -> <- sleep(0); done(3) }; $t4 = spawn { &done -> <- sleep(0); done(4) }; $t5 = spawn { &done -> <- sleep(0); done(5) }; $t6 = spawn { &done -> <- sleep(0); done(6) }; $a <- $t1.wait; $b <- $t2.wait; $c <- $t3.wait; $d <- $t4.wait; $e <- $t5.wait; $f <- $t6.wait; $a + $b + $c + $d + $e + $f",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "21")
}

///|
async test "task failure transfers to the waiting task" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "$t = spawn { &done -> fail(\"child failed\"); done(nil) }; $r <- $t.wait; > @{$r, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, child failed}\n")
}

///|
test "sync eval rejects callback async operations" {
  let interpreter = @frost.Interpreter::new()
  let message = sync_eval_message(interpreter, "<- sleep(1); nil")
  assert_true(message.contains("eval_async"))
}

///|
async test "spawned task output is shared and tasks finish before eval_async returns" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "spawn { &done -> > \"from task\"; done(nil) }; > \"from main\"; nil",
    ) catch {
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
    "$t = spawn { &done -> done(1) }; $r = @{$t.type, $t.str, $t == $t}; <- $t.wait; $r",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{task, <task>, false}")
}

///|
async test "continuation async values flow through statements and interpolation" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$t1 = spawn { &done -> done(21) }; $t2 = spawn { &done -> <- sleep(1); done(\"FROST\") }; $n <- $t1.wait; $s <- $t2.wait; $out = \"got \"($s) \" \"($n); @{$out, $n, $s}",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{got FROST 21, 21, FROST}")
}

///|
async test "sync evaluator keeps tail calls iterative" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(100000)",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "5000050000")
}
