///|
async test "json_parse reads JSON text into Frost data" {
  assert_eq(run("json_parse(\"null\")"), "=> nil")
  assert_eq(run("json_parse(\"true\")"), "=> true")
  assert_eq(run("json_parse(\"false\")"), "=> false")
  assert_eq(run("json_parse(\"42\")"), "=> 42")
  assert_eq(run("json_parse(\"-2.5\")"), "=> -2.5")
  assert_eq(run("json_parse(\"\\\"hi\\\"\")"), "=> hi")
  assert_eq(run("json_parse(\"  \\\"hi\\\"  \")"), "=> hi")
  assert_eq(run("json_parse(\"[1, 2, 3]\")"), "=> @{1, 2, 3}")
  assert_eq(
    run("json_parse(\"{\\\"a\\\": 1, \\\"b\\\": [true, null]}\")"),
    "=> #{a: 1, b: @{true, nil}}",
  )
}

///|
async test "json_stringify renders Frost data as JSON text" {
  assert_eq(run("json_stringify(nil)"), "=> null")
  assert_eq(run("json_stringify(true)"), "=> true")
  assert_eq(run("json_stringify(1)"), "=> 1")
  assert_eq(run("json_stringify(-2.5)"), "=> -2.5")
  assert_eq(run("json_stringify(\"hi\")"), "=> \"hi\"")
  assert_eq(run("json_stringify(@{1, \"a\", nil})"), "=> [1,\"a\",null]")
  assert_eq(
    run("json_stringify(#{ \"a\": 1, \"b\": true })"),
    "=> {\"a\":1,\"b\":true}",
  )
  assert_eq(
    run("json_stringify(#{ 1: \"one\", true: \"yes\" })"),
    "=> {\"1\":\"one\",\"true\":\"yes\"}",
  )
  assert_eq(
    run("json_stringify(json_parse(\"{\\\"a\\\": [1, true, null]}\"))"),
    "=> {\"a\":[1,true,null]}",
  )
}

///|
async test "json builtins reject bad input and non-JSON data" {
  assert_true(
    runtime_error_of("json_parse").contains(
      "`json_parse` expects 1 argument(s), got 0",
    ),
  )
  assert_true(
    runtime_error_of("json_parse(\"null\", \"extra\")").contains(
      "`json_parse` expects 1 argument(s), got 2",
    ),
  )
  assert_true(
    runtime_error_of("json_parse(42)").contains(
      "`json_parse` expects a string, got number",
    ),
  )
  assert_true(
    runtime_error_of("json_parse(\"{\")").contains("`json_parse` failed:"),
  )
  assert_true(
    runtime_error_of("json_parse(\"[1,]\")").contains("`json_parse` failed:"),
  )
  assert_true(
    runtime_error_of("json_parse(\"\")").contains("`json_parse` failed:"),
  )
  assert_true(
    runtime_error_of("json_stringify").contains(
      "`json_stringify` expects 1 argument(s), got 0",
    ),
  )
  assert_true(
    runtime_error_of("json_stringify(1, 2)").contains(
      "`json_stringify` expects 1 argument(s), got 2",
    ),
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; json_stringify($e)").contains(
      "`json_stringify` expects JSON data, got env",
    ),
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; json_stringify(@{1, $e})").contains(
      "`json_stringify` expects JSON data",
    ),
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; json_stringify(#{ \"a\": $e })").contains(
      "`json_stringify` expects JSON data",
    ),
  )
  assert_true(
    runtime_error_of("json_stringify(\"nan\".parse_number)").contains(
      "`json_stringify` expects JSON data",
    ),
  )
}

///|
async test "JSON builtins need no host capability" {
  let interpreter = @frost.Interpreter::builder().build()
  let value = interpreter.eval_async("json_stringify(json_parse(\"[1, 2]\"))") catch {
    error => fail("unexpected error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "[1,2]")
}
