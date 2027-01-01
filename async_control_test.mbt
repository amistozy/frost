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
    #|  $child = spawn { &k ->
    #|    > "child started";
    #|    <- sleep(1000);
    #|    k("child done")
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
    #|> $winner;
    #|$slow.cancel;
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "fast\n")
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
    #|$winner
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
    #|$d = spawn { &k -> k("d"); $x <- wait_all(@{$done}); > "bad-d" };
    #|$va <- $a.wait;
    #|$vb <- $b.wait;
    #|$vc <- $c.wait;
    #|$vd <- $d.wait;
    #|@{$va, $vb, $vc, $vd}
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{a, b, c, d}")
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

///|
async test "wait_all collects values in input order" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$fast = spawn { &k -> k("fast") };
    #|$waiting = spawn { &k -> $v <- $fast.wait; k("slow "($v)) };
    #|$values <- wait_all(@{$waiting, $fast});
    #|> $values;
    #|$values
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "@{slow fast, fast}\n")
  assert_eq(interpreter.display(value), "@{slow fast, fast}")
}

///|
async test "wait_all waits for all tasks before reporting a failure" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$failed = spawn { &k -> fail("boom"); k(nil) };
    #|$sibling = spawn { &k -> <- yield; > "sibling done"; k("ok") };
    #|$value <- wait_all(@{$failed, $sibling});
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "sibling done\n@{nil, boom}\n")
}

///|
async test "wait_all reports the earliest failed input slot" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$a = spawn { &k -> fail("A"); k(nil) };
    #|$b = spawn { &k -> fail("B"); k(nil) };
    #|$va <- $a.wait;
    #|$vb <- $b.wait;
    #|$value <- wait_all(@{$a, $b});
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, A}\n")
}

///|
async test "wait_all handles empty, completed and repeated tasks" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$a = spawn { &k -> k(1) };
    #|$b = spawn { &k -> k(2) };
    #|$va <- $a.wait;
    #|$vb <- $b.wait;
    #|$values <- wait_all(@{$a, $b});
    #|$empty <- wait_all(@{});
    #|$repeated <- wait_all(@{$a, $a});
    #|@{$values, $empty, $repeated}
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{@{1, 2}, @{}, @{1, 1}}")
  assert_eq(interpreter.take_output(), "")
}

///|
async test "cancelling a task waiting on wait_all stops its continuation" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$a = spawn { &k -> <- sleep(1000); k(1) };
    #|$b = spawn { &k -> <- sleep(1000); k(2) };
    #|$waiter = spawn { &k -> $values <- wait_all(@{$a, $b}); > "bad"; k($values) };
    #|<- yield;
    #|$waiter.cancel;
    #|$a.cancel;
    #|$b.cancel;
    #|$value <- $waiter.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, task cancelled}\n")
}

///|
async test "wait_all validates its vector and task elements" {
  assert_true(
    runtime_error_of("$v <- wait_all(42); nil").contains(
      "`wait_all` expects a vector of tasks, got number",
    ),
  )
  assert_true(
    runtime_error_of("$v <- wait_all(@{1}); nil").contains(
      "`wait_all` expects a task, got number",
    ),
  )
}

///|
async test "a task waits for its children before completing" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k -> <- yield; > "child done"; k("child") };
    #|  > "parent body";
    #|  k("parent")
    #|};
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|$value
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.take_output(),
    "parent body\nchild done\n@{parent, nil}\n",
  )
  assert_eq(interpreter.display(value), "parent")
}

///|
async test "a failing child cancels siblings and fails the parent" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $bad = spawn { &k -> <- yield; fail("boom"); k(nil) };
    #|  $slow = spawn { &k -> <- sleep(1000); > "slow done"; k("slow") };
    #|  k("parent")
    #|};
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, boom}\n")
}

///|
async test "a failing child fails a parent that never finished its body" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $bad = spawn { &k -> fail("boom"); k(nil) };
    #|  > "parent returned"
    #|};
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "parent returned\n@{nil, boom}\n")
}

///|
async test "a parent waits for child and grandchild tasks" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k ->
    #|    $grandchild = spawn { &k -> <- yield; > "grandchild"; k("g") };
    #|    k("child")
    #|  };
    #|  k("parent")
    #|};
    #|$value <- $parent.wait;
    #|> $value;
    #|$value
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "grandchild\nparent\n")
  assert_eq(interpreter.display(value), "parent")
}

///|
async test "cancelling a parent waiting for children cancels descendants" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k -> <- sleep(1000); k("child") };
    #|  k("parent")
    #|};
    #|<- yield;
    #|$parent.cancel;
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, task cancelled}\n")
}

///|
async test "a cancelled child counts as completed for its parent" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k -> <- sleep(1000); > "child done"; k("child") };
    #|  k("parent");
    #|  $child.cancel
    #|};
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|$value
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.take_output(), "@{parent, nil}\n")
  assert_eq(interpreter.display(value), "parent")
}

///|
async test "a failing descendant fails every ancestor task" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$top = spawn { &k ->
    #|  $middle = spawn { &k ->
    #|    $leaf = spawn { &k -> <- yield; fail("leaf boom"); k(nil) };
    #|    k("middle")
    #|  };
    #|  k("top")
    #|};
    #|$value <- $top.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, leaf boom}\n")
}

///|
async test "spawn after the parent stopped accepting children fails it" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$parent = spawn { &k ->
    #|  $child = spawn { &k -> <- yield; k("child") };
    #|  k("parent");
    #|  $late = spawn { &k -> k("late") }
    #|};
    #|$value <- $parent.wait;
    #|> $value == nil && why.contains("`spawn` cannot add a child after its task stopped accepting them");
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "true\n")
}

///|
async test "a waiter that completes before the awaited task ignores the late result" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$slow = spawn { &k -> <- yield; k("slow") };
    #|$parent = spawn { &k ->
    #|  $child = spawn { &ck -> k("parent done"); ck("child") };
    #|  $x <- $slow.wait;
    #|  > "parent resumed";
    #|  k($x)
    #|};
    #|$value <- $parent.wait;
    #|> @{$value, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{parent done, nil}\n")
}
