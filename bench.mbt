///|
/// Benchmarks for the interpreter's hot paths. `moon bench --target native
/// --release` runs them; they are not part of the test suite.
test "calls" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "sum($n, $acc) = if ($n == 0) $acc else sum($n - 1, $acc + $n); sum(2000, 0)"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
test "higher order builtins" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).fold(0) { $acc, $x -> $acc + $x }"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
test "method calls" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|$xs = range(0, 2000);
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $xs.length);
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
test "method calls with arguments" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|$xs = range(0, 2000);
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $xs.get($n - 1));
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
test "method calls on a function" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|&bump = { -> $self + 1 };
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $n.bump);
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// A field read is a name read in a frame on the receiver: the frame a dot block
/// would build, with one name read out of it.
test "field reads" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|$e = { $x = 1 };
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $e.$x);
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// Printing is a program's other hot path: `println` turns the value into text
/// and copies it into the interpreter's buffer.
test "printing" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).fold(0) { $acc, $x -> { println($x); $acc } }"
  b.bench(fn() {
    ignore(interpreter.eval(source) catch { _ => Value::nil() })
    ignore(interpreter.take_output())
  })
}
