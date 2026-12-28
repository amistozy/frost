///|
/// The demo program itself evaluates to the shape `cmd/host_demo` prints.
async test "host demo program evaluates" {
  let interpreter = demo_interpreter()
  let source = demo_source()
  let value = interpreter.eval_async(source) catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(
    interpreter.display(value),
    "@{6, 42, vector, nil, host reported a recoverable failure, {\"name\":\"frost\",\"items\":[1,true,null]}, vector}",
  )
}
