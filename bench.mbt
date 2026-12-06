///|
/// Benchmarks for the interpreter's hot paths. `moon bench --target native
/// --release` runs them; they are not part of the test suite.
test "calls" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "sum(n, acc) = if (n == 0) acc else sum(n - 1, acc + n); sum(2000, 0)"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
test "higher order builtins" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).fold(0) { acc, x -> acc + x }"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}
