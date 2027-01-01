///|
/// Evaluate one source in a benchmark without the async runtime wrapper.
fn bench_eval(interpreter : Interpreter, source : String) -> Unit {
  let program = lower_program(parse_program(source)) catch { _ => return }
  interpreter.captured_env = None
  ignore(
    eval_core(interpreter, interpreter.global, program) catch {
      _ => Value::nil()
    },
  )
}

///|
/// Benchmark one source in a fresh interpreter, discarding the value.
fn bench_source(b : @bench.T, source : String) -> Unit {
  let interpreter = Interpreter::new()
  b.bench(() => bench_eval(interpreter, source))
}

///|
/// Benchmarks for the interpreter's hot paths. `moon bench --target native
/// --release` runs them; they are not part of the test suite.
test "calls" (b : @bench.T) {
  bench_source(
    b, "sum($n, $acc) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(2000, 0)",
  )
}

///|
test "higher order builtins" (b : @bench.T) {
  bench_source(b, "range(0, 2000).fold(0) { $acc, $x -> $acc + $x }")
}

///|
test "method calls" (b : @bench.T) {
  let source =
    #|$xs = range(0, 2000);
    #|loop($n, $acc) = if $n == 0 then $acc else loop($n - 1, $acc + $xs.length);
    #|loop(2000, 0)
  bench_source(b, source)
}

///|
test "method calls with arguments" (b : @bench.T) {
  let source =
    #|$xs = range(0, 2000);
    #|loop($n, $acc) = if $n == 0 then $acc else loop($n - 1, $acc + $xs.get($n - 1));
    #|loop(2000, 0)
  bench_source(b, source)
}

///|
/// A name read on a receiver that is an env: one form, one frame.
test "field reads" (b : @bench.T) {
  let source =
    #|$e = { $x = 1 };
    #|loop($n, $acc) = if $n == 0 then $acc else loop($n - 1, $acc + $e.$x);
    #|loop(2000, 0)
  bench_source(b, source)
}

///|
/// A map read by a string key: the key is the string itself, so a read should
/// not build a second copy of it just to look the entry up.
test "map reads" (b : @bench.T) {
  let source =
    #|$m = #{"a": 1, "b": 2};
    #|loop($n, $acc) = if $n == 0 then $acc else loop($n - 1, $acc + $m.get("a"));
    #|loop(2000, 0)
  bench_source(b, source)
}

///|
/// Printing is a program's other hot path: `println` turns the value into text
/// and copies it into the interpreter's buffer.
test "printing" (b : @bench.T) {
  let interpreter = Interpreter::new()
  let source = "range(0, 2000).fold(0) { $acc, $x -> { println($x); $acc } }"
  b.bench(() => {
    bench_eval(interpreter, source)
    ignore(interpreter.take_output())
  })
}

///|
/// A block with a name of its own per step: what a callback body that binds a
/// local costs. The block answers its last expression, so the binding is the only
/// thing it adds to the step.
test "blocks" (b : @bench.T) {
  bench_source(
    b, "range(0, 2000).fold(0) { $acc, $x -> { $y = $x + 1; $acc + $y } }",
  )
}

///|
/// Sorting a vector. The merge itself is a loop over two buffers, so what this
/// measures is the comparator behind every pair: the same `compare_values` an
/// ordering runs, once per comparison of the two runs being merged. The input is
/// a permutation, so no run starts out in order.
test "sorting" (b : @bench.T) {
  bench_source(b, "range(0, 2000).map { $x -> $x * 7919 % 2000 }.sort")
}

///|
/// Sorting by a function. Over `sorting` this adds one Frost call per element,
/// because the answers are built once and the merge then compares those; the
/// vector itself is left as it was.
test "sorting by a function" (b : @bench.T) {
  bench_source(b, "range(0, 2000).sort_by { $x -> $x * 7919 % 2000 }")
}

///|
/// A single-branch pattern split in place of the plain `if` condition in
/// `calls`: the split lowers to the general UCS path, so this measures what
/// matching a literal pattern adds over `if $n == 0`.
test "ucs pattern split" (b : @bench.T) {
  bench_source(
    b, "loop($n, $acc) = if $n is 0 then $acc else loop($n - 1, $acc + $n); loop(2000, 0)",
  )
}

///|
/// A pattern block with a literal branch and a capture branch: every step
/// runs a pattern split, binds `$x`, and recurses through the bound value.
test "ucs pattern block" (b : @bench.T) {
  let source =
    #|loop($n, $acc) = if $n is {
    #|  0 then $acc;
    #|  $x then loop($x - 1, $acc + $x)
    #|};
    #|loop(2000, 0)
  bench_source(b, source)
}

///|
/// Two conditions joined by the UCS `and` split point. Unlike a
/// single-condition `if`, which lowers to `CIf`, this stays on the general
/// split path with two condition atoms.
test "ucs condition chain" (b : @bench.T) {
  bench_source(
    b, "loop($n, $acc) = if $n > 0 and $n != 0 then loop($n - 1, $acc + $n) else $acc; loop(2000, 0)",
  )
}

///|
/// The same two conditions as `ucs condition chain`, written with the
/// short-circuit `&&` operator so the `if` keeps its `CIf` fast path.
test "boolean condition chain" (b : @bench.T) {
  bench_source(
    b, "loop($n, $acc) = if $n > 0 && $n != 0 then loop($n - 1, $acc + $n) else $acc; loop(2000, 0)",
  )
}

///|
/// A nested `and { ... }` split inside an outer branch condition: each step
/// passes the outer condition and then evaluates the inner split.
test "ucs nested and split" (b : @bench.T) {
  bench_source(
    b, "loop($n, $acc) = if $n > 0 and { $n % 2 == 0 then loop($n - 1, $acc + $n); else loop($n - 1, $acc + 1) } else $acc; loop(2000, 0)",
  )
}
