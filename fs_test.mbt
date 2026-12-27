///|
fn remove_test_file(path : String) -> Unit {
  @fs.remove_file(path) catch {
    _ => ()
  }
}

///|
async test "built-in file functions are synchronous" {
  let path = ".frost_fs_test.txt"
  remove_test_file(path)
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "write_text(\".frost_fs_test.txt\", \"hello frost\"); $t = read_text(\".frost_fs_test.txt\"); $e = exists(\".frost_fs_test.txt\"); $d = read_dir(\".\"); @{$t, $e, $d.contains(\".frost_fs_test.txt\")}",
  ) catch {
    error => {
      remove_test_file(path)
      fail("unexpected error: \{error.message()}")
    }
  }
  remove_test_file(path)
  assert_eq(interpreter.display(value), "@{hello frost, true, true}")
}

///|
async fn file_error_message(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(_, message) => return message
    @frost.SyntaxError(_, message) =>
      fail("expected runtime error, got syntax: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected runtime error, got incomplete: \{message}")
  }
  fail("expected runtime error, got \{value.display()}")
}

///|
async test "file builtin failures are runtime errors" {
  let interpreter = @frost.Interpreter::new()
  let message = file_error_message(interpreter, "read_text(42)")
  assert_true(message.contains("`read_text` expects a string, got number"))
  let missing = ".frost_missing_file_for_test.txt"
  remove_test_file(missing)
  let message = file_error_message(interpreter, "read_text(\"{missing}\")")
  assert_true(message.contains("`read_text` failed:"))
}

///|
async test "file functions work inside eval_async" {
  let path = ".frost_async_file_test.txt"
  remove_test_file(path)
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(
    "write_text(\".frost_async_file_test.txt\", \"async\"); <- sleep(0); read_text(\".frost_async_file_test.txt\")",
  ) catch {
    error => {
      remove_test_file(path)
      fail("unexpected error: \{error.message()}")
    }
  }
  remove_test_file(path)
  assert_eq(interpreter.display(value), "async")
}
