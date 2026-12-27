///|
async test "built-in async file functions" {
  let path = ".frost_async_fs_test.txt"
  @fs.remove(path, allow_missing=true)
  let interpreter = @frost.Interpreter::new()
  let source = "$w <- fs_write_text(\".frost_async_fs_test.txt\", \"hello frost\"); $t <- fs_read_text(\".frost_async_fs_test.txt\"); > $t; $e <- fs_exists(\".frost_async_fs_test.txt\"); > $e; $d <- fs_readdir(\".\"); > $d.contains(\".frost_async_fs_test.txt\"); $m <- fs_read_text(42); > @{$m, why}; nil"
  ignore(
    interpreter.eval_async(source) catch {
      error => fail("unexpected error: \{error.message()}")
    },
  )
  assert_eq(
    interpreter.take_output(),
    "hello frost\ntrue\ntrue\n@{nil, `fs_read_text` expects a string path}\n",
  )
  @fs.remove(path, allow_missing=true)
}
