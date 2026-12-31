// Blackbox tests for the public source checker.

///|
async test "check_source accepts valid source without evaluating it" {
  @frost.check_source("")
  @frost.check_source("$x = 1; if $x is 1 then 2 else 3")
  // Evaluating this would raise division by zero; checking only parses it.
  @frost.check_source("1 / 0")
}

///|
async test "check_source raises SyntaxError with a position and message" {
  let mut line = 0
  let mut column = 0
  let mut message = ""
  @frost.check_source("$x = ") catch {
    @frost.SyntaxError(position, text) => {
      line = position.line()
      column = position.column()
      message = text
    }
    error => fail("expected a syntax error, got \{error.message()}")
  }
  assert_eq(line, 1)
  assert_true(column >= 1)
  assert_true(!message.is_empty())
}

///|
async test "check_source reports errors in later lines" {
  let mut line = 0
  @frost.check_source("$x = 1;\n$x +\n") catch {
    @frost.SyntaxError(position, _) => line = position.line()
    error => fail("expected a syntax error, got \{error.message()}")
  }
  assert_true(line >= 2)
}
