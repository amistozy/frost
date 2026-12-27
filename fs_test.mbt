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
async test "file builtin failures are runtime errors" {
  let message = runtime_error_of("read_text(42)")
  assert_true(message.contains("`read_text` expects a string, got number"))
  let missing = ".frost_missing_file_for_test.txt"
  remove_test_file(missing)
  let message = runtime_error_of("read_text(\"{missing}\")")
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

///|
async test "file builtins validate arguments and report write and read_dir failures" {
  assert_true(
    runtime_error_of("write_text(1, \"x\")").contains(
      "`write_text` expects a string, got number",
    ),
  )
  assert_true(
    runtime_error_of("write_text(\"a\", 1)").contains(
      "`write_text` expects a string, got number",
    ),
  )
  assert_true(
    runtime_error_of("exists(1)").contains(
      "`exists` expects a string, got number",
    ),
  )
  assert_true(
    runtime_error_of("read_dir(1)").contains(
      "`read_dir` expects a string, got number",
    ),
  )
  let missing = ".frost_missing_dir_for_test"
  assert_true(
    runtime_error_of("write_text(\"\{missing}/out.txt\", \"x\")").contains(
      "`write_text` failed:",
    ),
  )
  assert_true(
    runtime_error_of("read_dir(\"\{missing}\")").contains("`read_dir` failed:"),
  )
}
