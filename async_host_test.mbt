///|
/// Nested child processes can be blocked by sandboxed wasm test runners, so the
/// successful spawn is exercised on native; argument validation runs everywhere.
#cfg(target="native")
async test "built-in async run_process" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$r <- run_process("moon", @{"version"});
    #|> @{$r.$code, $r.$stdout.contains("moon"), $r.$stderr == ""};
    #|$bad <- run_process(42, @{});
    #|> @{$bad, why};
    #|$bad_args <- run_process("moon", @{1});
    #|> @{$bad_args, why};
    #|$missing <- run_process("moon");
    #|> @{$missing, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{0, true, true}\n@{nil, `run_process` expects a string command}\n@{nil, `run_process` expects a vector of string arguments}\n@{nil, `run_process` expects 2 arguments, got 1}\n",
  )
}

///|
async test "run_process records spawn failures" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "$bad <- run_process(\"frost_missing_command_for_test\", @{\"arg\"}); $reason = why; > @{$bad, $reason == nil}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(interpreter.take_output(), "@{nil, false}\n")
}

///|
async test "built-in async http_get validates arguments" {
  let interpreter = @frost.Interpreter::new()
  ignore(
    interpreter.eval_async(
      "$bad <- http_get(42); > @{$bad, why}; $missing <- http_get; > @{$missing, why}; nil",
    ) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{nil, `http_get` expects a string URL}\n@{nil, `http_get` expects 1 argument, got 0}\n",
  )
}

///|
async test "run_process validates arguments without starting a process" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|$bad_cmd <- run_process(42, @{});
    #|> @{$bad_cmd, why};
    #|$bad_elem <- run_process("moon", @{1});
    #|> @{$bad_elem, why};
    #|$bad_args <- run_process("moon", 42);
    #|> @{$bad_args, why};
    #|$missing <- run_process("moon");
    #|> @{$missing, why};
    #|nil
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "@{nil, `run_process` expects a string command}\n@{nil, `run_process` expects a vector of string arguments}\n@{nil, `run_process` expects a vector of string arguments}\n@{nil, `run_process` expects 2 arguments, got 1}\n",
  )
}

///|
#cfg(target="native")
async test "run_process reports a nonzero exit code and stderr" {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "$r <- run_process(\"moon\", @{\"__frost_unknown_subcommand__\"}); $r.$code != 0 && $r.$stderr != \"\"",
  ) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "true")
}
