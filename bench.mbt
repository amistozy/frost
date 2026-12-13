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
    #|&bump = { -> self + 1 };
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $n.bump);
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// A name read on a receiver that is an env: one form, one frame.
test "field reads" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|$e = { $x = 1 };
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $e.$x);
    #|loop(2000, 0)
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// A map read by a string key: the key is the string itself, so a read should
/// not build a second copy of it just to look the entry up.
test "map reads" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source =
    #|$m = #{"a": 1, "b": 2};
    #|loop($n, $acc) = if ($n == 0) $acc else loop($n - 1, $acc + $m.get("a"));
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

///|
/// A block with a name of its own per step: what a callback body that binds a
/// local costs. The block answers its last expression, so the binding is the only
/// thing it adds to the step.
test "blocks" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).fold(0) { $acc, $x -> { $y = $x + 1; $acc + $y } }"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// Sorting a vector. The merge itself is a loop over two buffers, so what this
/// measures is the comparator behind every pair: the same `compare_values` an
/// ordering runs, once per comparison of the two runs being merged. The input is
/// a permutation, so no run starts out in order.
test "sorting" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).map { $x -> $x * 7919 % 2000 }.sort"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}

///|
/// Sorting by a function. Over `sorting` this adds one Frost call per element,
/// because the answers are built once and the merge then compares those; the
/// vector itself is left as it was.
test "sorting by a function" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).sort_by { $x -> $x * 7919 % 2000 }"
  b.bench(fn() { ignore(interpreter.eval(source) catch { _ => Value::nil() }) })
}
