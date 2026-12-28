///|
async test "cancel fails task and wakes its waiter" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$task = spawn { &k ->
    #|  > "task started";
    #|  <- sleep(1000);
    #|  > "task resumed";
    #|  k("late")
    #|};
    #|<- yield;
    #|$task.cancel;
    #|$value <- $task.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "task started\n@{nil, task cancelled}\n")
}

///|
async test "cancel propagates to child tasks" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k2 ->
    #|    > "child started";
    #|    <- sleep(1000);
    #|    k2("child done")
    #|  };
    #|  $result <- $child.wait;
    #|  k($result)
    #|};
    #|<- yield;
    #|$parent.cancel;
    #|$value <- $parent.wait;
    #|> $value || why;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "child started\ntask cancelled\n")
}

///|
async test "cancel is a no-op after completion" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$task = spawn { &k -> k(1) };
    #|$first <- $task.wait;
    #|$task.cancel;
    #|$second <- $task.wait;
    #|> @{$first, $second, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{1, 1, nil}\n")
}

///|
async test "wait_timeout handles completion and timeout" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$fast = spawn { &k -> <- yield; k("ok") };
    #|$value <- $fast.wait_timeout(100);
    #|> "fast: "($value);
    #|$slow = spawn { &k -> <- sleep(1000); k("late") };
    #|$late <- $slow.wait_timeout(5);
    #|> "slow: "($late || why);
    #|$slow.cancel;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "fast: ok\nslow: wait timed out\n")
}

///|
async test "wait_any returns the first completed task" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$slow = spawn { &k -> <- sleep(1000); k("slow") };
    #|$fast = spawn { &k -> <- yield; k("fast") };
    #|$winner <- wait_any(@{$slow, $fast});
    #|> @{$winner.$task.type, $winner.$value};
    #|$slow.cancel;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{task, fast}\n")
}

///|
async test "wait_any transfers the first failure" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$slow = spawn { &k -> <- sleep(1000); k("slow") };
    #|$broken = spawn { &k -> <- yield; k(fail("boom")) };
    #|$value <- wait_any(@{$slow, $broken});
    #|> $value || why;
    #|$slow.cancel;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "boom\n")
}

///|
async test "async control validates arguments" {
  let empty = runtime_error_of("$v <- wait_any(@{}); nil")
  assert_true(empty.contains("`wait_any` expects at least one task"))
  let timeout = runtime_error_of(
    "$t = spawn { &k -> k(1) }; $v <- $t.wait_timeout(-1); nil",
  )
  assert_true(
    timeout.contains(
      "`wait_timeout` expects a non-negative integer number of milliseconds",
    ),
  )
}

///|
async test "wait_any on a completed task resumes immediately" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$task = spawn { &k -> <- yield; k(7) };
    #|$value <- $task.wait;
    #|$winner <- wait_any(@{$task});
    #|$winner.$value
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "7")
}

///|
async test "async control validates task receivers and wait_any vectors" {
  assert_true(
    runtime_error_of("$v <- wait_any(42); nil").contains(
      "`wait_any` expects a vector of tasks, got number",
    ),
  )
  assert_true(
    runtime_error_of("42.wait").contains("`wait` expects a task, got number"),
  )
}

///|
async test "wait_timeout on a completed task resumes immediately" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$task = spawn { &k -> k(7) };
    #|$first <- $task.wait;
    #|$second <- $task.wait_timeout(100);
    #|@{$first, $second}
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{7, 7}")
}

///|
async test "a finished task does not register further waits" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$done = spawn { &k -> k(1) };
    #|$a = spawn { &k -> k("a"); $x <- $done.wait; > "bad-a" };
    #|$b = spawn { &k -> k("b"); $x <- $done.wait_timeout(10); > "bad-b" };
    #|$c = spawn { &k -> k("c"); $x <- wait_any(@{$done}); > "bad-c" };
    #|$va <- $a.wait;
    #|$vb <- $b.wait;
    #|$vc <- $c.wait;
    #|@{$va, $vb, $vc}
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{a, b, c}")
  assert_eq(interpreter.take_output(), "")
}

///|
async test "why is nil inside a task before any failure" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$t = spawn { &k -> k(why) }; $v <- $t.wait; $v",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "nil")
  assert_eq(interpreter.take_output(), "")
}
