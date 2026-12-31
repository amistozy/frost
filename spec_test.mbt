///|
/// Run `source` through a fresh interpreter and render output plus value the way
/// the other blackbox tests do. The spec tests are grouped by section number in
/// their test names so a spec change and its conformance cases stay together.
async fn spec_run(source : String) -> String raise @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source)
  let output = interpreter.take_output()
  "\{output}=> \{interpreter.display(value)}"
}

///|
async fn spec_runtime_error(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(_, _, _) as error => return error.message()
    @frost.SyntaxError(_, message) =>
      fail("expected a runtime error, got syntax: \{message}")
    @frost.ModuleError(_) =>
      fail("expected a runtime error, got a module error")
  }
  fail("expected a runtime error, got \{value.display()}")
}

///|
async fn spec_syntax_error(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    @frost.SyntaxError(_, _) as error => return error.message()
    @frost.RuntimeError(_, message, _) =>
      fail("expected a syntax error, got runtime: \{message}")
    @frost.ModuleError(_) => fail("expected a syntax error, got a module error")
  }
  fail("expected a syntax error, got \{value.display()}")
}

///|
async test "spec 2 lexical structure" {
  assert_eq(spec_run("$x = 1; // trailing comment\n $x + 1"), "=> 2")
  assert_eq(spec_run("// comment only\n1"), "=> 1")
  assert_eq(spec_run("\"a\\n\"(\"b\")"), "=> a\nb")
  assert_eq(spec_run("\"a\"\n\"b\""), "=> ab")
  assert_eq(spec_run("\"a\"(1)(2)\"b\""), "=> a12b")
  assert_eq(spec_run("\"a\\r\\n\" \"b\".length"), "=> 4")
  assert_true(
    spec_syntax_error("(\"a\")(1)").contains("cannot call an expression"),
  )
  assert_eq(spec_run("1e3 + 2.5e-1"), "=> 1000.25")
  assert_eq(spec_run("?{ 1 + 2 }"), "=> {1 + 2 = 3}")
  assert_true(
    spec_syntax_error("$x = 1\n$x + 1").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(
    spec_syntax_error("\"abc").contains("unterminated string literal"),
  )
}

///|
async test "spec 3 values truthiness and persistence" {
  assert_eq(
    spec_run(
      "@{nil, true.type, 1.type, \"\".type, @{}.type, #{}.type, {}.type, { -> 1 }.type}",
    ),
    "=> @{nil, bool, number, string, vector, map, env, env}",
  )
  assert_eq(spec_run("if nil then 1 else 2"), "=> 2")
  assert_eq(spec_run("if false then 1 else 2"), "=> 2")
  assert_eq(spec_run("if 0 then 1 else 2"), "=> 1")
  assert_eq(spec_run("if \"\" then 1 else 2"), "=> 1")
  assert_eq(spec_run("if @{} then 1 else 2"), "=> 1")
  assert_eq(spec_run("if #{} then 1 else 2"), "=> 1")
  assert_eq(
    spec_run("$xs = @{1, 2}; $ys = $xs.push(3); @{$xs, $ys}"),
    "=> @{@{1, 2}, @{1, 2, 3}}",
  )
  assert_eq(
    spec_run(
      "$m = #{\"a\": 1}; $n = $m.set(\"b\", 2); @{$m.[\"b\"], $n.[\"b\"]}",
    ),
    "=> @{nil, 2}",
  )
  assert_eq(
    spec_run("#{\"a\": 1, \"1\": \"text\", 1: \"one\"}"),
    "=> #{1: one, a: 1}",
  )
}

///|
async test "spec 3.3 equality and ordering" {
  assert_eq(spec_run("@{\"z\" < \"aa\", @{2} < @{1, 9}}"), "=> @{true, true}")
  assert_eq(
    spec_run("@{nil < true, true < 1, 1 < \"1\"}"),
    "=> @{true, true, true}",
  )
  assert_eq(
    spec_run("$p = { $k = 2; key = $k }; @{$p == 2, $p < 3}"),
    "=> @{true, true}",
  )
  assert_eq(spec_run("$e = { -> 1 }; $e == $e"), "=> false")
  assert_true(
    spec_runtime_error("1 < { $x = 1 }").contains(
      "needs an env with a `&key` hook",
    ),
  )
  assert_true(
    spec_runtime_error("$inf = 1e308 * 10; $nan = $inf - $inf; $nan < 1").contains(
      "cannot compare NaN",
    ),
  )
}

///|
async test "spec 4 lookup and frame rules" {
  assert_eq(spec_run("$x = 1; $e = { $x = 2 }; $e.$x"), "=> 2")
  assert_eq(spec_run("$x = 1; $e = {}; $e.{ ^$x }"), "=> 1")
  assert_eq(spec_run("$x = 1; $e = 1; $e.$x"), "=> nil")
  assert_eq(spec_run("length($xs) = 99; @{1, 2}.length"), "=> 2")
  assert_eq(spec_run("length($xs) = 99; length(@{1, 2})"), "=> 99")
  assert_eq(
    spec_run("$e = { $x = 1 }; $later = 3; $e.{ @{$x, ^$later} }"),
    "=> @{1, 3}",
  )
  assert_eq(
    spec_run("$e = { $x = 1 }; $f = $e.{ $y = 2; self }; @{$f.$x, $f.$y}"),
    "=> @{1, 2}",
  )
  assert_eq(spec_run("1.{ .2; self }"), "=> 2")
}

///|
async test "spec 5 expressions and operators" {
  assert_eq(spec_run("1 + 2 * 3 == 7 && 2 < 3"), "=> true")
  assert_eq(spec_run("@{1 + 2, 2 * 3, 10 / 4, 10 % 4}"), "=> @{3, 6, 2.5, 2}")
  assert_eq(
    spec_run("@{(nil || 5), (0 && 5), !nil, !0}"),
    "=> @{5, 5, true, false}",
  )
  assert_eq(
    spec_run("$t = 0; $v = false && { $t += 1; true }; @{$v, $t}"),
    "=> @{false, 0}",
  )
  assert_eq(
    spec_run("$t = 0; $v = true || { $t += 1; false }; @{$v, $t}"),
    "=> @{true, 0}",
  )
  assert_eq(
    spec_run(
      "$p = { $x = 1; str = \"p(\"($x)\")\"; add($o) = $x + $o; key = $x }; @{$p, $p + 1, $p == 1, $p < 2}",
    ),
    "=> @{p(1), 2, true, true}",
  )
  assert_true(spec_runtime_error("1 / 0").contains("division by zero"))
  assert_true(spec_runtime_error("1 % 0").contains("division by zero"))
  assert_eq(spec_run("-3"), "=> -3")
  assert_eq(spec_run("$p = { $x = 2; neg = -$x }; -$p"), "=> -2")
  assert_eq(
    spec_run("$v = { $x = 1; neg = { $x = -$x } }; $n = -$v; $n.$x"),
    "=> -1",
  )
  assert_eq(spec_run("$n = 1.{ neg = 99 }; -$n"), "=> -1")
  assert_true(
    spec_runtime_error("-\"a\"").contains(
      "`-` expects a number or a `&neg` hook",
    ),
  )
}

///|
async test "spec 6.2 binding lists evaluate values in the starting frame" {
  assert_eq(spec_run("$x = 10; { $x = 1, $y = $x; $y }"), "=> 10")
  assert_eq(spec_run("$x = 0; $x += 1, $x += 10; $x"), "=> 10")
  assert_eq(spec_run("$x = 1, $x = 2; $x"), "=> 2")
  assert_eq(
    spec_run("$e = {}; $e.$x = 1, $e.$y = 2; @{$e.$x, $e.$y}"),
    "=> @{1, 2}",
  )
  assert_eq(spec_run("$e = {}; $e.$a = {}, $e.$a.$x = 1; $e.$a.$x"), "=> 1")
  assert_eq(spec_run("$e = { $x = 1 }; $e.$x += 1, $e.$x += 1; $e.$x"), "=> 2")
  assert_eq(
    spec_run("$e = { $x = @{1} }; $e.$x .= push(2), $e.$x .= push(3); $e.$x"),
    "=> @{1, 3}",
  )
  assert_eq(
    spec_run(
      "swap($xs, $i, $j) = { $xs.[$i] = $xs.[$j], $xs.[$j] = $xs.[$i]; $xs }; swap(@{1, 2, 3}, 0, 2)",
    ),
    "=> @{3, 2, 1}",
  )
  assert_eq(
    spec_run("$e = { $x = 1 }; $f = $e; $e.$x = 2; @{$f.$x, $e.$x}"),
    "=> @{1, 2}",
  )
}

///|
async test "spec 6.2 subject and index writes compose" {
  assert_eq(spec_run("$xs = @{1, 2}; $xs.{[0] = 9, [1] = 8}"), "=> @{9, 8}")
  assert_eq(spec_run("$xs = @{1, 2}; $xs.{[0] = [1], [1] = [0]}"), "=> @{2, 1}")
  assert_eq(
    spec_run(
      "$e = { $x = 1 }; $r = $e.{ self.$x = 2, self.$y = 3 }; @{$r.$x, $r.$y}",
    ),
    "=> @{2, 3}",
  )
  assert_eq(
    spec_run("@{@{1, 2}, @{3}}.{[0].[1] += 10}"),
    "=> @{@{1, 12}, @{3}}",
  )
  assert_eq(spec_run("{ $e = {}; $e.$x = 1 }.$e.$x"), "=> 1")
}

///|
async test "spec 7 functions parameters and dynamic scope" {
  assert_eq(
    spec_run("add($a, $b = 2) = $a + $b; @{add(1), add($b = 5, $a = 1)}"),
    "=> @{3, 6}",
  )
  assert_eq(spec_run("f($a, $b = $a + 1) = $b; f(3)"), "=> 4")
  assert_eq(spec_run("third(_, _, $x) = $x; third(1, 2, 3)"), "=> 3")
  assert_eq(spec_run("f($a) = $a; @{f(1, 2), f}"), "=> @{1, nil}")
  assert_true(
    spec_runtime_error("f($a) = $a; f($a = 1, $a = 2)").contains("given twice"),
  )
  assert_eq(spec_run("$x = 1; f = $x; $x = 2; f"), "=> 2")
  assert_eq(
    spec_run(
      "$x = 1; foo($y) = $x + $y; bar($n) = { $x = 100; foo($n) }; bar(2)",
    ),
    "=> 102",
  )
  assert_eq(
    spec_run(
      "$x = 1; foo($y) = $x + $y; bar(&f) = { $x = 100; f(2) }; bar(&foo)",
    ),
    "=> 3",
  )
  assert_eq(
    spec_run("$e = { $x = 10 }; &g = $e.{ $y -> $x + $y }; g(5)"),
    "=> 15",
  )
  assert_eq(
    spec_run("apply1($x, &f) = f($x); { $y <- apply1(41); $y + 1 }"),
    "=> 42",
  )
  assert_eq(
    spec_run(
      "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(100000)",
    ),
    "=> 5000050000",
  )
}

///|
async test "spec 8.2 and 8.3 dot forms and path wiring" {
  assert_eq(
    spec_run(
      "note($w) = { println($w); 0 }; note(\"recv\").{ ^note(\"body\") }",
    ),
    "recv\nbody\n=> 0",
  )
  assert_eq(spec_run("1.{ add($b) = self + $b; add(2) }"), "=> 3")
  assert_eq(
    spec_run(
      "$point = { $x = 1; $y = 2; shifted($dx, $dy) = { $x = $x + $dx; $y = $y + $dy } }; $moved = $point.shifted(10, 20); @{$moved.$x, $moved.$y}",
    ),
    "=> @{11, 22}",
  )
  assert_eq(
    spec_run("$xs = { get($i) = @{7}, set($i, $v) = @{9} }; $xs.{[0].[0] += 1}"),
    "=> @{9}",
  )
  assert_eq(spec_run("$e = {}; $e.f($x) = $x * 2; $e.f(3)"), "=> 6")
}

///|
async test "spec 5.3 control flow and blocks" {
  assert_eq(spec_run("if false then \"yes\""), "=> nil")
  assert_eq(spec_run("1.{ if? true then self; 2 }"), "=> 1")
  assert_eq(spec_run("1.{ if! false; 2 }"), "=> nil")
  assert_eq(
    spec_run(
      "describe($n) = { if? $n < 0 then { \"negative\" }; if? $n == 0 then { \"zero\" }; \"positive\" }; @{describe(-1), describe(0), describe(1)}",
    ),
    "=> @{negative, zero, positive}",
  )
  assert_eq(
    spec_run(
      "sum_to($n, $acc = 0) = if $n == 0 then $acc else sum_to($n - 1, $acc + $n); sum_to(10)",
    ),
    "=> 55",
  )
  assert_eq(
    spec_run(
      "<= sum_to($n = 10, $acc = 0); $acc += $n; if $n == 0 then $acc else sum_to($n - 1)",
    ),
    "=> 55",
  )
  assert_eq(spec_run("{ $x = 1; $y = 2; $x + $y }"), "=> 3")
  assert_eq(spec_run("{}"), "=> <env>")
  assert_eq(spec_run("{ $x = 1 }"), "=> <env>")
  assert_eq(
    spec_run(
      "f($xs) = $xs.{$y = 1}; @{f(@{1, 2}).type, f(@{1, 2}).length, f(@{1, 2}).$y}",
    ),
    "=> @{vector, 2, 1}",
  )
  assert_eq(
    spec_run("f($xs) = $xs.{$y = 1; self = nil}; f(@{1, 2}).type"),
    "=> vector",
  )
}

///|
async test "spec 9.2 hooks and callable values" {
  assert_eq(
    spec_run(
      "$p = { $x = 1; str = \"p(\"($x)\")\"; add($o) = $x + $o; key = $x }; @{$p, $p + 1, $p == 1, $p < 2}",
    ),
    "=> @{p(1), 2, true, true}",
  )
  assert_eq(
    spec_run("$e = { str = \"custom\" }; \"x = \"($e)"),
    "=> x = custom",
  )
  assert_true(
    spec_runtime_error("$e = { str = 42 }; \"x = \"($e)").contains(
      "`&str` must answer a string",
    ),
  )
  assert_eq(spec_run("&inc = { $x -> $x + 1 }; inc(2)"), "=> 3")
  assert_eq(
    spec_run("$e = { $x = 10; call($y) = $x + $y }; &f = $e; f(5)"),
    "=> 15",
  )
}

///|
async test "spec 10 errors and diagnostics" {
  assert_true(spec_syntax_error("$x = ;").contains("line 1, column 6"))
  assert_true(
    spec_syntax_error("\"abc").contains("unterminated string literal"),
  )
  assert_true(
    spec_runtime_error("\nnope + 1").contains("runtime error: line 2"),
  )
  assert_true(spec_runtime_error("1 / 0").contains("division by zero"))
  assert_true(spec_runtime_error("make(1000001, 0)").contains("limit"))
}

///|
async test "spec 4.2 host evaluation keeps top-level bindings" {
  let interpreter = @frost.Interpreter::new()
  ignore(interpreter.eval_async("$x = 1"))
  assert_eq(interpreter.display(interpreter.eval_async("$x + 1")), "2")
}

///|
async test "spec 9.1 string builtins" {
  assert_eq(spec_run("\"héllo\".length"), "=> 5")
  assert_eq(spec_run("\"héllo\".get(1)"), "=> é")
  assert_eq(spec_run("\"abc\".get(3)"), "=> nil")
  assert_eq(spec_run("\"héllo\".slice(1, 3)"), "=> él")
  assert_eq(spec_run("\"héllo\".take(2)"), "=> hé")
  assert_eq(spec_run("\"héllo\".drop(2)"), "=> llo")
  assert_eq(spec_run("\"ab\".concat(\"cd\")"), "=> abcd")
  assert_eq(spec_run("\"héllo\".rev"), "=> olléh")
  assert_eq(spec_run("\"aB\".to_upper"), "=> AB")
  assert_eq(spec_run("\"abc\".has_prefix(\"ab\")"), "=> true")
  assert_eq(spec_run("\"ab\".repeat(2)"), "=> abab")
  assert_eq(spec_run("\"aba\".replace_all(\"a\", \"x\")"), "=> xbx")
  assert_true(
    spec_runtime_error("\"abc\".slice(0, 4)").contains(
      "`slice` range 0..4 is out of bounds for a string of length 3",
    ),
  )
}

///|
async test "spec 9.1 map and number builtins" {
  assert_eq(spec_run("#{\"a\": 1}.set(\"b\", 2)"), "=> #{a: 1, b: 2}")
  assert_eq(
    spec_run("#{\"a\": 1, \"b\": 2}.map { $key, $value -> $value * 2 }"),
    "=> #{a: 2, b: 4}",
  )
  assert_eq(
    spec_run("#{\"a\": 1, \"b\": 2}.filter { $key, $value -> $value > 1 }"),
    "=> #{b: 2}",
  )
  assert_eq(spec_run("#{\"a\": 1}.merge(#{\"a\": 3})"), "=> #{a: 3}")
  assert_eq(spec_run("2.min(3)"), "=> 2")
  assert_eq(spec_run("2.max(3)"), "=> 3")
  assert_eq(spec_run("3.2.ceil"), "=> 4")
  assert_eq(spec_run("1.is_finite"), "=> true")
}

///|
async test "spec 5.3 UCS conditionals and patterns" {
  assert_eq(
    spec_run("if { 1 < 0 then \"neg\"; 1 == 0 then \"zero\" } else \"pos\""),
    "=> pos",
  )
  assert_eq(
    spec_run("if @{1, 2} is @{ $a, ..$rest } and $a > 0 then $rest else @{}"),
    "=> @{2}",
  )
  assert_eq(spec_run("if? @{1} is @{ $a } then $a + 1; 0"), "=> 2")
  assert_eq(spec_run("if! @{1} is @{ $a, $b } else \"bad\"; $a"), "=> bad")
  assert_eq(
    spec_run(
      "$p = { $x = 2; $y = 3 }; if $p is { $x, $y = $n, $x + $y = 5 } then $n else 0",
    ),
    "=> 3",
  )
  assert_eq(
    spec_run(
      "$b = { $v = 2; times($k) = $v * $k }; if $b is { &times = &mul } then mul(3) else 0",
    ),
    "=> 6",
  )
  assert_eq(
    spec_run("$p = {}; if $p is { $missing = 1 } then 1 else 0"),
    "=> 0",
  )
  assert_eq(spec_run("if { false then 1 }"), "=> nil")
}

///|
async test "spec 9.2 protocol hook contracts" {
  // `str` renders in the language, must answer a string, and its render chain
  // is bounded; a non-callable hook slot reports the hook.
  assert_eq(
    spec_run("$e = { str = \"custom\" }; @{$e, \"x = \"($e), #{ $e: 1 }.keys}"),
    "=> @{custom, x = custom, @{custom}}",
  )
  assert_eq(spec_run("$e = { $x = 1 }; \"\"($e)"), "=> <env>")
  assert_true(
    spec_runtime_error("$e = { str = 42 }; \"\"($e)").contains(
      "`&str` must answer a string, got number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &str = 42 }; \"\"($e)").contains(
      "`&str` must be callable, got number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { str = \"x\"(self) }; \"\"($e)").contains(
      "`&str` renders too deeply",
    ),
  )
  // `key` compares pure envs through its chain; data payloads keep their own
  // equality and order, and a keyless env has neither.
  assert_eq(
    spec_run("$p = { $k = 2; key = $k }; @{$p == 2, $p < 3, $p == $p}"),
    "=> @{true, true, true}",
  )
  assert_eq(spec_run("$e = {}; @{$e == $e, $e != $e}"), "=> @{false, true}")
  assert_eq(
    spec_run("$a = 1.{ key = 2 }; @{$a == 1, $a == 2, $a < 2}"),
    "=> @{true, false, true}",
  )
  assert_eq(
    spec_run("$b = { $k = 2; key = $k }; $a = { key = $b }; @{$a == 2, $a < 3}"),
    "=> @{true, true}",
  )
  assert_true(
    spec_runtime_error("$e = {}; $e < 1").contains(
      "needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { key = self }; $e == 1").contains(
      "`&key` is nested too deeply",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &key = 42 }; $e == 1").contains(
      "`&key` must be callable, got number",
    ),
  )
  // Arithmetic hooks are left-operand fallbacks after built-in shapes; they
  // receive the right operand positionally and their errors propagate.
  assert_eq(
    spec_run(
      "$n = { $v = 6; add($o) = $v + $o; sub($o) = $v - $o; mul($o) = $v * $o; div($o) = $v / $o; mod($o) = $v % $o }; @{$n + 2, $n - 2, $n * 2, $n / 2, $n % 4}",
    ),
    "=> @{8, 4, 12, 3, 2}",
  )
  assert_eq(
    spec_run("$a = 1.{ add($o) = 99 }; @{$a + 1, \"x\" + \"y\"}"),
    "=> @{2, xy}",
  )
  assert_eq(
    spec_run("$d = { add($o, $flag = 7) = @{$o, $flag} }; $d + 1"),
    "=> @{1, 7}",
  )
  assert_true(
    spec_runtime_error("$e = { $x = 1 }; $e + 1").contains(
      "`+` expects two numbers, two strings, or two vectors, got env and number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { $x = 1 }; $e - 1").contains(
      "`-` expects two numbers, got env and number",
    ),
  )
  assert_true(
    spec_runtime_error("$q = { add($o) = 5 }; 1 + $q").contains(
      "got number and env",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &add = 42 }; $e + 1").contains(
      "`&add` must be callable, got number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { add($o) = 1 / 0 }; $e + 1").contains(
      "division by zero",
    ),
  )
  // Unary `-` only falls back on non-numbers, and no-argument hooks follow the
  // ordinary parameter rules.
  assert_eq(spec_run("$e = { neg = 5 }; -$e"), "=> 5")
  assert_eq(spec_run("$n = 1.{ neg = 99 }; -$n"), "=> -1")
  assert_true(
    spec_runtime_error("-\"a\"").contains(
      "`-` expects a number or a `&neg` hook, got string",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &neg = 42 }; -$e").contains(
      "`&neg` must be callable, got number",
    ),
  )
  // `call` opens the value's scope and passes positional arguments; callable
  // `&call` values chain, while a non-callable slot names the hook.
  assert_eq(
    spec_run("$e = { $x = 10; call($y) = $x + $y }; &f = $e; f(5)"),
    "=> 15",
  )
  assert_eq(
    spec_run("$e = { call($x) = $x * 3 }; $g = { &call = $e }; &h = $g; h(4)"),
    "=> 12",
  )
  assert_true(
    spec_runtime_error("$e = { $x = 1 }; &f = $e; f(2)").contains(
      "cannot call a value of type env",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &call = 42 }; &f = $e; f(2)").contains(
      "`&call` must be callable, got number",
    ),
  )
  // `get` and `set` are ordinary lookups in the current frame; `set` answers
  // the new subject.
  assert_eq(
    spec_run("$e = { get($i) = $i * 2 }; @{$e.[3], $e.{ get(4) }}"),
    "=> @{6, 8}",
  )
  assert_eq(spec_run("get($i) = 7; [0]"), "=> 7")
  assert_eq(
    spec_run("$e = { set($i, $v) = @{$i, $v} }; $e.{[3] = 4}"),
    "=> @{3, 4}",
  )
  assert_eq(spec_run("$xs = @{1, 2}; $xs.{[1] = 9}"), "=> @{1, 9}")
  assert_eq(spec_run("#{\"a\": 1}.{[\"b\"] = 2}"), "=> #{a: 1, b: 2}")
  // Shared builtins answer `nil` for negative or out-of-range reads and report
  // out-of-range or negative writes.
  assert_eq(spec_run("@{1, 2}.[5]"), "=> nil")
  assert_eq(spec_run("@{1, 2}.[-1]"), "=> nil")
  assert_eq(spec_run("\"ab\".[-1]"), "=> nil")
  assert_eq(
    spec_run("$m = #{\"a\": 1}; @{$m.[\"a\"], $m.[\"b\"]}"),
    "=> @{1, nil}",
  )
  assert_true(
    spec_runtime_error("@{1}.{[1] = 0}").contains(
      "`set` index 1 is out of range for a vector of length 1",
    ),
  )
  assert_true(
    spec_runtime_error("@{1}.{[-1] = 0}").contains(
      "`set` expects a non-negative index, got -1",
    ),
  )
  assert_true(
    spec_runtime_error("1.[0]").contains(
      "`get` expects a string, vector or map, got number",
    ),
  )
  assert_true(
    spec_runtime_error("\"ab\".get(0, 1)").contains(
      "`get` expects 1 argument(s), got 2",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &get = 42 }; $e.[0]").contains(
      "`&get` must be callable, got number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { &set = 42 }; $e.{[0] = 1}").contains(
      "`&set` must be callable, got number",
    ),
  )
  assert_true(
    spec_runtime_error("$e = { get($i) = 1 / 0 }; $e.[0]").contains(
      "division by zero",
    ),
  )
}

///|
async test "spec 9.3 recoverable failure slot" {
  assert_eq(spec_run("why"), "=> nil")
  assert_eq(spec_run("fail(\"nope\")"), "=> nil")
  assert_eq(spec_run("fail(\"nope\"); why"), "=> nope")
  assert_eq(spec_run("fail(\"nope\"); 42; why"), "=> nope")
  assert_eq(spec_run("fail(\"nope\"); why; 1"), "=> 1")
}

///|
async test "spec 8.4 module paths" {
  let loader : @frost.ModuleLoader = (base_dir, spec) => {
    ignore(base_dir)
    match spec {
      "./math" =>
        @frost.ModuleLoaded(
          @frost.ModuleSource::new(
            "math", ".", "$pi = 3; add($a, $b) = $a + $b",
          ),
        )
      _ => @frost.ModuleFailed("missing module")
    }
  }
  let interpreter = @frost.Interpreter::with_loader(loader)
  let value = interpreter.eval_async("$m = ./math; @{$m.$pi, $m.add(2, 3)}") catch {
    error => fail("unexpected module error: \{error.message()}")
  }
  assert_eq(interpreter.display(value), "@{3, 5}")
  let plain = @frost.Interpreter::new()
  let mut message = ""
  ignore(
    plain.eval_async("$m = ./math") catch {
      @frost.RuntimeError(_, text, _) => {
        message = text
        @frost.Value::nil()
      }
      error => fail("expected a runtime error, got \{error.message()}")
    },
  )
  assert_true(message.contains("has no module loader"))
}

///|
async test "spec 9.1 json builtins" {
  assert_eq(spec_run("json_parse(\"[1, true, null]\")"), "=> @{1, true, nil}")
  assert_eq(
    spec_run("json_parse(\"{\\\"a\\\": 1, \\\"b\\\": \\\"x\\\"}\").keys"),
    "=> @{a, b}",
  )
  assert_eq(
    spec_run("json_stringify(#{ \"b\": 2, \"a\": 1 })"),
    "=> {\"a\":1,\"b\":2}",
  )
  assert_true(
    spec_runtime_error("json_parse(\"{\")").contains("`json_parse` failed"),
  )
  assert_true(
    spec_runtime_error("json_stringify({ $x = 1 })").contains(
      "`json_stringify` expects JSON data",
    ),
  )
}

///|
async test "spec 11 async operations and tasks" {
  assert_eq(
    spec_run("$t = spawn { &k -> <- yield; k(21 * 2) }; $v <- $t.wait; $v"),
    "=> 42",
  )
  assert_eq(
    spec_run(
      "$a = spawn { &k -> k(1) }; $b = spawn { &k -> k(2) }; $vs <- wait_all(@{$a, $b}); $vs",
    ),
    "=> @{1, 2}",
  )
  assert_eq(spec_run("$vs <- wait_all(@{}); $vs"), "=> @{}")
  assert_eq(
    spec_run("$a = spawn { &k -> k(\"first\") }; $v <- wait_any(@{$a}); $v"),
    "=> first",
  )
  assert_eq(
    spec_run(
      "$t = spawn { &k -> fail(\"bad\"); k(nil) }; $v <- $t.wait; $v || why",
    ),
    "=> bad",
  )
}

///|
async test "spec 12.1 module_paths" {
  assert_eq(
    @frost.module_paths("$a = ./math; $b = ../shared/util; 1").join(","),
    "./math,../shared/util",
  )
  let locations = @frost.module_path_locations(
    "$a = ./math; $b = ../shared/util; 1",
  )
  assert_eq(locations.length(), 2)
  assert_eq(locations[0].0, "./math")
  assert_eq(locations[0].1.line(), 1)
  assert_eq(locations[0].1.column(), 6)
  assert_eq(locations[1].0, "../shared/util")
  assert_eq(locations[1].1.column(), 19)
}

///|
async test "spec 12.4 check_source" {
  @frost.check_source("")
  @frost.check_source("$x = 1; if $x is 1 then 2 else 3")
  // Checking parses only; evaluation errors such as division by zero are not
  // raised.
  @frost.check_source("1 / 0")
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
  assert_eq(column, 6)
  assert_true(!message.is_empty())
  let mut later_line = 0
  @frost.check_source("$x = 1;\n$x +\n") catch {
    @frost.SyntaxError(position, _) => later_line = position.line()
    error => fail("expected a syntax error, got \{error.message()}")
  }
  assert_true(later_line >= 2)
}
