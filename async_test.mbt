///|
async test "built-in async sleep and yield in continuation style" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "<- sleep(1); > \"slept\"; <- yield; > \"yielded\"; $bad_yield <- yield(1); > @{$bad_yield, why}; $bad <- sleep(-1); > @{$bad, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "slept\nyielded\n@{nil, `yield` takes no arguments}\n@{nil, `sleep` expects a non-negative integer number of milliseconds}\n",
  )
}

///|
async test "spawn and wait with explicit callback" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$inner = spawn { &k -> <- sleep(1); $x = 40; k($x + 2) }; $outer = spawn { &k -> $r <- $inner.wait; k($r + 1) }; $t <- $outer.wait; > $t; $t",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "43\n")
  assert_eq(interpreter.display(value), "43")
}

///|
async test "many spawned tasks complete while waits run sequentially" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$t1 = spawn { &k -> <- sleep(0); k(1) }; $t2 = spawn { &k -> <- sleep(0); k(2) }; $t3 = spawn { &k -> <- sleep(0); k(3) }; $t4 = spawn { &k -> <- sleep(0); k(4) }; $t5 = spawn { &k -> <- sleep(0); k(5) }; $t6 = spawn { &k -> <- sleep(0); k(6) }; $a <- $t1.wait; $b <- $t2.wait; $c <- $t3.wait; $d <- $t4.wait; $e <- $t5.wait; $f <- $t6.wait; $a + $b + $c + $d + $e + $f",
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
      "$t = spawn { &k -> fail(\"child failed\"); k(nil) }; $r <- $t.wait; > @{$r, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, child failed}\n")
}

///|
async test "spawned task output is shared and tasks finish before eval_async returns" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "spawn { &k -> > \"from task\"; k(nil) }; > \"from main\"; nil",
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
    "$t = spawn { &k -> k(1) }; $r = @{$t.type, $t.str, $t == $t}; <- $t.wait; $r",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{task, <task>, false}")
}

///|
async test "continuation async values flow through statements and interpolation" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$t1 = spawn { &k -> k(21) }; $t2 = spawn { &k -> <- sleep(1); k(\"FROST\") }; $n <- $t1.wait; $s <- $t2.wait; $out = \"got \"($s) \" \"($n); @{$out, $n, $s}",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{got FROST 21, 21, FROST}")
}

///|
async test "evaluator keeps tail calls iterative" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(100000)",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "5000050000")
}

///|
async test "task callbacks handle zero, extra arguments and repeated completion" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$zero = spawn { &k -> k };
    #|$twice = spawn { &k -> k(1); k(2) };
    #|$extra = spawn { &k -> k(1, 2) };
    #|$a <- $zero.wait;
    #|$b <- $twice.wait;
    #|$c <- $extra.wait;
    #|> @{$a, $b, $c, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{nil, 1, nil, runtime error: line 3: `k` expects 0 or 1 argument(s), got 2}\n",
  )
}

///|
async test "task-local why and continuation errors" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$inner = spawn { &k -> $x = fail("inside"); $w = why; k($w) };
    #|$reason <- $inner.wait;
    #|$bomb = spawn { &k -> <- yield; 1 / 0; k(1) };
    #|$bad <- $bomb.wait;
    #|> @{$reason, $bad};
    #|> why.contains("division by zero");
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{inside, nil}\ntrue\n")
}

///|
async test "async builtin argument errors resume with why" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$a <- sleep(1, 2);
    #|> @{$a, why};
    #|$b <- sleep("x");
    #|> @{$b, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{nil, `sleep` expects 1 argument, got 2}\n@{nil, `sleep` expects a non-negative integer number of milliseconds}\n",
  )
}

///|
async test "an async operation called without a continuation is a runtime error" {
  assert_true(
    runtime_error_of("sleep").contains(
      "`sleep` expects a continuation argument",
    ),
  )
}

///|
async test "task handles cannot be ordered" {
  assert_true(
    runtime_error_of("$t = spawn { &k -> k(1) }; $t < $t").contains(
      "cannot compare a task",
    ),
  )
}

///|
async test "a runtime error in the root continuation propagates" {
  let message = runtime_error_of("$x <- sleep(0); 1 / 0")
  assert_true(message.contains("division by zero"))
}

///|
async test "task failures keep a call trace with the task id" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|boom($x) = 1 / $x;
    #|run($x) = boom($x) + 1;
    #|$t = spawn { &k -> $r = run(0); k($r) };
    #|$x <- $t.wait;
    #|> why;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "runtime error: line 1: division by zero\n",
  )
  let trace = interpreter.last_trace()
  assert_eq(trace.task, 1)
  assert_eq(trace.omitted, 0)
  assert_eq(trace.frames.map(frame => frame.name), ["boom", "run", "spawn body"])
  assert_eq(trace.frames.map(frame => frame.position.line()), [2, 3, 3])
}

///|
async test "render_error appends the last failure trace from a task" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|boom($x) = 1 / $x;
    #|run($x) = boom($x) + 1;
    #|$t = spawn { &k -> $r = run(0); k($r) };
    #|$x <- $t.wait;
    #|1 / 0
  let value = interpreter.eval_async(source) catch {
    error => {
      let rendered = interpreter.render_error(error, source)
      assert_true(rendered.contains("runtime error: line 5: division by zero"))
      assert_true(rendered.contains("  in continuation (line 4)"))
      assert_true(
        rendered.contains(
          "last failure: runtime error: line 1: division by zero",
        ),
      )
      assert_true(rendered.contains("last failure trace (task 1):"))
      assert_true(rendered.contains("  in boom (line 2)"))
      assert_true(rendered.contains("  in run (line 3)"))
      assert_true(rendered.contains("  in spawn body (line 3)"))
      return
    }
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "async operation failures record the operation call frame" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|bad_wait($ms) = { <- sleep($ms); why };
    #|bad_wait(-1)
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(value),
    "`sleep` expects a non-negative integer number of milliseconds",
  )
  let trace = interpreter.last_trace()
  assert_eq(trace.frames.map(frame => frame.name), ["sleep", "bad_wait"])
  assert_eq(trace.frames.map(frame => frame.position.line()), [1, 2])
}
