///|
/// Run `source` through a fresh interpreter and render output plus value the way
/// the other blackbox tests do. The spec tests are grouped by section number in
/// their test names so a spec change and its conformance cases stay together.
fn spec_run(source : String) -> String raise @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval(source)
  let output = interpreter.take_output()
  "\{output}=> \{interpreter.display(value)}"
}

///|
fn spec_runtime_error(source : String) -> String raise {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval(source) catch {
    @frost.RuntimeError(_, _) as error => return error.message()
    @frost.SyntaxError(_, message) =>
      fail("expected a runtime error, got syntax: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected a runtime error, got incomplete: \{message}")
  }
  fail("expected a runtime error, got \{value.display()}")
}

///|
fn spec_syntax_error(source : String) -> String raise {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval(source) catch {
    @frost.SyntaxError(_, _) as error => return error.message()
    @frost.RuntimeError(_, message) =>
      fail("expected a syntax error, got runtime: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected a syntax error, got incomplete: \{message}")
  }
  fail("expected a syntax error, got \{value.display()}")
}

///|
fn spec_incomplete(source : String) -> String raise {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval(source) catch {
    @frost.IncompleteInput(message) => return message
    @frost.SyntaxError(_, message) =>
      fail("expected incomplete input, got syntax: \{message}")
    @frost.RuntimeError(_, message) =>
      fail("expected incomplete input, got runtime: \{message}")
  }
  fail("expected incomplete input, got \{value.display()}")
}

///|
test "spec 2 lexical structure" {
  assert_eq(spec_run("$x = 1; // trailing comment\n $x + 1"), "=> 2")
  assert_eq(spec_run("// comment only\n1"), "=> 1")
  assert_eq(spec_run("\"a\\n\"(\"b\")"), "=> a\nb")
  assert_eq(spec_run("1e3 + 2.5e-1"), "=> 1000.25")
  assert_eq(spec_run("?{ 1 + 2 }"), "=> {1 + 2 = 3}")
  assert_true(
    spec_syntax_error("$x = 1\n$x + 1").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(spec_incomplete("\"abc").contains("unterminated string literal"))
}

///|
test "spec 3 values truthiness and persistence" {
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
test "spec 3.3 equality and ordering" {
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
    spec_runtime_error("1 < { $x = 1 }").contains("needs an env with a `key`"),
  )
  assert_true(
    spec_runtime_error("$inf = 1e308 * 10; $nan = $inf - $inf; $nan < 1").contains(
      "cannot compare NaN",
    ),
  )
}

///|
test "spec 4 lookup and frame rules" {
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
test "spec 5 expressions and operators" {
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
      "`-` expects a number or a `neg` hook",
    ),
  )
}

///|
test "spec 6 binding lists evaluate values in the starting frame" {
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
test "spec 6 subject and index writes compose" {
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
test "spec 7 functions parameters and dynamic scope" {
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
test "spec 8 dot forms and path wiring" {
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
test "spec 9 control flow and blocks" {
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
test "spec 9 hooks and callable values" {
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
test "spec 10 errors and diagnostics" {
  assert_true(spec_syntax_error("$x = ;").contains("line 1, column 6"))
  assert_true(spec_incomplete("\"abc").contains("unterminated string literal"))
  assert_true(
    spec_runtime_error("\nnope + 1").contains("runtime error: line 2"),
  )
  assert_true(spec_runtime_error("error(\"boom\")").contains("boom"))
  assert_true(spec_runtime_error("make(1000001, 0)").contains("limit"))
}

///|
test "spec host evaluation keeps top-level bindings" {
  let interpreter = @frost.Interpreter::new()
  ignore(interpreter.eval("$x = 1"))
  assert_eq(interpreter.display(interpreter.eval("$x + 1")), "2")
}

///|
test "spec 9 string builtins" {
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
test "spec 9 map and number builtins" {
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
test "spec 5.3 UCS conditionals and patterns" {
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
