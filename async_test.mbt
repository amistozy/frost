///|
/// Blackbox tests for cooperative async tasks, explicit CPS continuations and
/// task-level failure slots. Programs drive the interpreter through its public
/// API; the scheduler runs to idle at the end of `eval`, so prints made by
/// continuations are collected in output order.
test "async spawn join and explicit continuations" {
  assert_eq(
    run(
      "fetch($url, &k) = { $x <- sleep(1); k(\"got \" + $url) }; fetch(\"x\") { $v -> > $v }",
    ),
    "got x\n=> nil",
  )
  assert_eq(
    run("$t = spawn { &done -> done(42) }; $r <- join($t); > $r; $r"),
    "42\n=> nil",
  )
  assert_eq(
    run(
      "$t = spawn { &done -> $a <- sleep(5); done(42) }; $r <- await($t); > $r; $r",
    ),
    "42\n=> nil",
  )
  // One result value goes to a continuation; `done` with no argument sends nil.
  assert_eq(
    run("run(&k) = { $v <- sleep(0); k($v) }; run { $v -> > @{$v} }"),
    "@{nil}\n=> nil",
  )
  assert_eq(
    run("$t = spawn { &done -> done(7) }; $x <- await($t); > $x; $x"),
    "7\n=> nil",
  )
  // A plain function value continuation still sees the frame it was written in.
  assert_eq(
    run("f($x, &k) = k($x * 2); { $y <- f(21); > $y; $y }"),
    "42\n=> 42",
  )
}

///|
test "async scheduler orders ready work and virtual timers" {
  assert_eq(
    run(
      "$a = spawn { &done -> > \"a1\"; $x <- yield; > \"a2\"; done }; $b = spawn { &done -> > \"b1\"; $y <- yield; > \"b2\"; done }; nil",
    ),
    "a1\nb1\na2\nb2\n=> nil",
  )
  assert_eq(
    run(
      "$t = spawn { &done -> > \"child start\"; $a <- sleep(20); > \"child done\"; done(nil) }; > \"parent start\"; $r <- join($t); > \"joined\"",
    ),
    "parent start\nchild start\nchild done\njoined\n=> nil",
  )
  // Earlier timers run first; equal deadlines keep FIFO order.
  assert_eq(
    run(
      "$a = spawn { &done -> $x <- sleep(20); > \"late\"; done(nil) }; $b = spawn { &done -> $y <- sleep(5); > \"early\"; done(nil) }; $c = spawn { &done -> $z <- sleep(5); > \"early2\"; done(nil) }; nil",
    ),
    "early\nearly2\nlate\n=> nil",
  )
  assert_eq(
    run(
      "$t = spawn { &done -> $x <- sleep(10); > \"slept\"; done(nil) }; > \"before\"; $r <- join($t); > \"after\"",
    ),
    "before\nslept\nafter\n=> nil",
  )
}

///|
test "async task error slots are isolated and transferred on join" {
  // The awaited call continues in the same task context, so its failure is
  // visible to the continuation's `why`.
  assert_eq(
    run(
      "f($x, &k) = k(fail(\"same \" + $x)); g(&k) = { $r <- f(\"task\"); k(@{$r, why}) }; g { $p -> > \"p=\"($p) }",
    ),
    "p=@{nil, same task}\n=> nil",
  )
  // A spawned task has its own slot: a failure there does not disturb the
  // parent's earlier failure until the parent joins it.
  assert_eq(
    run(
      "f($x, &k) = k(fail(\"bad \" + $x)); run(&k) = { $t = spawn { &done -> $v <- f(\"child\"); done($v) }; fail(\"root\"); $r <- join($t); k(@{$r, why}) }; run { $p -> > \"p=\"($p) }",
    ),
    "p=@{nil, bad child}\n=> nil",
  )
  assert_eq(
    run(
      "f($x, &k) = k(fail(\"bad \" + $x)); $t = spawn { &done -> $v <- f(\"child\"); done($v) }; fail(\"root\"); > why; // join later\n$r <- join($t); > why",
    ),
    "root\nbad child\n=> nil",
  )
  // A successful child leaves the parent's failure slot alone.
  assert_eq(
    run(
      "$t = spawn { &done -> done(\"ok\") }; fail(\"parent\"); $r <- join($t); > @{$r, why}",
    ),
    "@{ok, parent}\n=> nil",
  )
}

///|
test "async cancel stops queued work and wakes waiters" {
  assert_eq(
    run(
      "$t = spawn { &done -> > \"should not run\"; done(1) }; cancel($t); $r <- join($t); > @{$r, why}",
    ),
    "@{nil, cancelled}\n=> nil",
  )
  assert_eq(
    run(
      "$t = spawn { &done -> $x <- sleep(50); > \"late\"; done(1) }; $w <- sleep(10); cancel($t); $r <- join($t); > @{$r, why}",
    ),
    "@{nil, cancelled}\n=> nil",
  )
  // Cancelling a completed task is a no-op.
  assert_eq(
    run(
      "$t = spawn { &done -> done(\"done\") }; $a <- join($t); cancel($t); $b <- join($t); > @{$a, $b}",
    ),
    "@{done, done}\n=> nil",
  )
}

///|
test "async task handles are opaque" {
  assert_eq(
    run(
      "$t = spawn { &done -> done(1) }; @{$t.type, \"x\"($t), $t == $t, $t.str}",
    ),
    "=> @{task, x<task>, false, <task>}",
  )
  assert_true(
    runtime_error_of("$t = spawn { &done -> done(1) }; $t < $t").contains(
      "cannot compare a task",
    ),
  )
  assert_true(
    runtime_error_of("spawn(1)").contains("`spawn` expects a function"),
  )
  assert_true(runtime_error_of("cancel(1)").contains("`cancel` expects a task"))
  assert_true(runtime_error_of("join(1, 2)").contains("`join` expects a task"))
  assert_true(runtime_error_of("sleep(-1, 2)").contains("non-negative finite"))
  // The string method named `join` still works.
  assert_eq(run("@{\"a\", \"b\"}.join(\"-\")"), "=> a-b")
  assert_eq(run("\"a,b\".split(\",\").join(\"+\")"), "=> a+b")
}

///|
test "async host operations register and complete through the scheduler" {
  // A synchronous host completion is delivered as a queued continuation.
  let interpreter = @frost.Interpreter::new()
  interpreter.register_async_op("echo", (args, complete) => {
    complete(@frost.AsyncOk(args[0]))
  })
  let value = interpreter.eval("$x <- echo(\"host\"); > $x; nil") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_true(value.is_nil())
  assert_eq(interpreter.take_output(), "host\n")

  // A host failure records the reason in the calling task's slot and answers
  // nil to the continuation.
  let failing = @frost.Interpreter::new()
  failing.register_async_op("host_fail", (args, complete) => {
    ignore(args)
    complete(@frost.AsyncFailed("host down"))
  })
  ignore(
    failing.eval("$x <- host_fail(1); > @{$x, why}; nil") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(failing.take_output(), "@{nil, host down}\n")

  // A deferred completion enqueues work only when the host reports it; `step`
  // runs exactly one callback.
  let deferred = @frost.Interpreter::new()
  let saved_args : Array[@frost.Value] = []
  let saved_completions : Array[(@frost.AsyncResult) -> Unit] = []
  deferred.register_async_op("later", (args, complete) => {
    saved_args.push(args[0])
    saved_completions.push(complete)
  })
  let pending = deferred.eval("later(42) { $x -> > $x }") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_true(pending.is_nil())
  assert_eq(deferred.take_output(), "")
  saved_completions[0](@frost.AsyncOk(saved_args[0]))
  assert_true(deferred.step())
  assert_eq(deferred.take_output(), "42\n")
  assert_true(!deferred.step())

  // A host failure delivered later also resumes in the captured task context.
  let later_fail = @frost.Interpreter::new()
  let fail_completions : Array[(@frost.AsyncResult) -> Unit] = []
  later_fail.register_async_op("later_fail", (args, complete) => {
    ignore(args)
    fail_completions.push(complete)
  })
  ignore(
    later_fail.eval("later_fail { $x -> > @{$x, why} }") catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(later_fail.take_output(), "")
  fail_completions[0](@frost.AsyncFailed("later boom"))
  later_fail.run_until_idle() catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(later_fail.take_output(), "@{nil, later boom}\n")
}
