///|
/// Run the task completion callback and return the error message it raises.
fn task_done_failure(call : BuiltinCall) -> String raise {
  let value = builtin_task_done(call) catch { error => return error.message() }
  fail("expected a task callback error, got \{value.display()}")
}

///|
test "task completion callback rejects a non-task receiver" {
  let interp = Interpreter::new()
  let call : BuiltinCall = {
    interp,
    caller: interp.global,
    receiver: Some(Value::number(1.0)),
    arguments: BuiltinArguments::from_array([]),
    pos: Position::new(1, 1),
  }
  assert_true(
    task_done_failure(call).contains(
      "`k` must be called through its task callback",
    ),
  )
}

///|
/// Run `wait_timeout` and return the error message it raises.
fn wait_timeout_failure(call : BuiltinCall) -> String raise {
  let value = builtin_wait_timeout(call) catch {
    error => return error.message()
  }
  fail("expected wait_timeout to fail, got \{value.display()}")
}

///|
test "wait_timeout requires an eval_async runtime group" {
  let interp = Interpreter::new()
  let task = interp.new_task()
  let continuation = Value::function(Builtin("noop", Pure, _ => Value::nil()))
  let call : BuiltinCall = {
    interp,
    caller: interp.global,
    receiver: Some(Value::task(task)),
    arguments: BuiltinArguments::from_array([Value::number(10.0), continuation]),
    pos: Position::new(1, 1),
  }
  assert_true(
    wait_timeout_failure(call).contains(
      "`wait_timeout` requires Interpreter::eval_async",
    ),
  )
}
