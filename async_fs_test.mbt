///|
async test "built-in async file functions" {
  let path = ".frost_async_fs_test.txt"
  @fs.remove(path, allow_missing=true)
  let interpreter = @frost.Interpreter::new()
  let source = "<- write_text(\".frost_async_fs_test.txt\", \"hello frost\"); $t <- read_text(\".frost_async_fs_test.txt\"); > $t; $e <- exists(\".frost_async_fs_test.txt\"); > $e; $d <- read_dir(\".\"); > $d.contains(\".frost_async_fs_test.txt\"); $m <- read_text(42); > @{$m, why}; nil"
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "hello frost\ntrue\ntrue\n@{nil, `read_text` expects a string path}\n",
  )
  @fs.remove(path, allow_missing=true)
}
