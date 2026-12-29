// Blackbox tests for Frost. The tests intentionally go through the public API
// only: parse and evaluate source, then inspect the rendered value and captured
// output.

///|
async fn run(source : String) -> String raise @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source)
  let output = interpreter.take_output()
  "\{output}=> \{interpreter.display(value)}"
}

///|
async test "arithmetic and precedence" {
  assert_eq(run("1 + 2 * 3"), "=> 7")
  assert_eq(run("(1 + 2) * 3"), "=> 9")
  assert_eq(run("10 / 4"), "=> 2.5")
  assert_eq(run("10 % 4"), "=> 2")
  assert_eq(run("-2 * -3"), "=> 6")
  assert_eq(run("1 + 2 * 3 == 7 && 2 < 3"), "=> true")
}

///|
async test "strings and output" {
  assert_eq(run("\"Hello, \" + \"Frost\""), "=> Hello, Frost")
  assert_eq(run("println(\"hi\"); 40 + 2"), "hi\n=> 42")
  assert_eq(run("print(\"a\"); print(\"b\"); nil"), "ab=> nil")
  assert_eq(run("12.str"), "=> 12")
  assert_eq(run("\"hi\""), "=> hi")
  assert_eq(run("\"hi\".str"), "=> hi")
  assert_eq(run("println; 1"), "\n=> 1")
  assert_eq(
    run("@{nil, 1.type, \"\".type, @{}.type, #{}.type, { -> 1 }.type}"),
    "=> @{nil, number, string, vector, map, env}",
  )
}

///|
async test "vectors are persistent" {
  assert_eq(run("$xs = @{1, 2, 3}; @{0}.concat($xs)"), "=> @{0, 1, 2, 3}")
  assert_eq(
    run("$xs = @{1, 2, 3}; @{$xs.length, $xs.get(0), $xs.drop(1)}"),
    "=> @{3, 1, @{2, 3}}",
  )
  assert_eq(run("@{1, 2}.concat(@{3, 4})"), "=> @{1, 2, 3, 4}")
  assert_eq(run("@{1, 2, 3}.rev"), "=> @{3, 2, 1}")
}

///|
async test "maps are persistent and ordered" {
  assert_eq(
    run(
      "$m = #{\"a\": 1}; $n = $m.set(\"b\", 2); @{$m.get(\"b\"), $n.get(\"b\"), $m.length, $n.length}",
    ),
    "=> @{nil, 2, 1, 2}",
  )
  assert_eq(
    run("#{\"b\": 2, \"a\": 1, 1: \"one\", true: \"yes\"}"),
    "=> #{1: one, a: 1, b: 2, true: yes}",
  )
  assert_eq(run("#{ \"b\": 2, \"a\": 1 }.keys"), "=> @{a, b}")
}

///|
async test "plain functions are dynamically scoped" {
  // A plain function carries no environment; a call extends the caller's frame
  // with its parameters, so free names resolve where it is called.
  assert_eq(run("$x = 1; f = $x; g = { $x = 2; f }; g"), "=> 2")
  assert_eq(run("$x = 1; f = $x; $x = 2; f"), "=> 2")
  assert_eq(run("$x = 2; foo = $x; bar = { $x = 42; foo }; bar"), "=> 42")
  // Reading a function as a value wraps it in a callable value over the current
  // payload and scope, so passing it keeps the caller's snapshot.
  assert_eq(
    run("$x = 1; foo($y) = $x + $y; bar(&f) = { $x = 100; f(2) }; bar(&foo)"),
    "=> 3",
  )
  // Calling foo directly inside bar extends bar's frame and sees bar's $x.
  assert_eq(
    run("$x = 1; foo($y) = $x + $y; bar($n) = { $x = 100; foo($n) }; bar(2)"),
    "=> 102",
  )
  // Escaping &foo captures the current frame's own names too.
  assert_eq(
    run("$x = 1; foo($y) = $x + $y; bar($x) = &foo; &g = bar(100); g(2)"),
    "=> 102",
  )
  // Caller names stay reachable explicitly through `^` in a captured callable.
  assert_eq(
    run("$x = 1; foo($y) = ^$x + $y; bar(&f) = { $x = 100; f(2) }; bar(&foo)"),
    "=> 102",
  )
  assert_eq(
    run(
      "even($n) = if $n == 0 then true else odd($n - 1); odd($n) = if $n == 0 then false else even($n - 1); even(10)",
    ),
    "=> true",
  )
}

///|
async test "blocks scope immutable bindings" {
  assert_eq(run("$x = 1; { $x = 2; $x }"), "=> 2")
  assert_eq(run("$x = 1; { $x = 2; $x }; $x"), "=> 1")
  assert_eq(run("$x = 1; $y = { $x = 2; $x + 1 }; @{$x, $y}"), "=> @{1, 3}")
  assert_eq(run("{ $x = 1; $y = 2; $x + $y }"), "=> 3")
  assert_eq(run("{ $x = 1; { $x = 2; $x }; $x }"), "=> 1")
  // A name that is not bound in the current frame reads as nil.
  assert_eq(run("{ $y = 2; $y + 1 }; $y"), "=> nil")
}

///|
async test "block expressions" {
  // A block that ends in a binding, and the empty block, is the environment it
  // built; every other block is its last expression.
  assert_eq(run("{}"), "=> <env>")
  assert_eq(run("{ $x = 1; }"), "=> <env>")
  assert_eq(run("{ nil }"), "=> nil")
  assert_eq(run("{ $x = 1; $x }"), "=> 1")
  assert_eq(run("{ println(\"a\"); $y = 1 }"), "a\n=> <env>")
  assert_eq(run("{ println(\"a\"); 3 }"), "a\n=> 3")
  assert_eq(run("{ f($x) = $x + 1; f(2) }"), "=> 3")
  assert_eq(run("f = { 1 }; f"), "=> 1")
  assert_eq(run("f($a) = { $x = $a + 1; $x * 2 }; f(3)"), "=> 8")
  assert_eq(run("if true then { 1 } else { 2 }"), "=> 1")
}

///|
async test "block arguments and trailing lambdas" {
  assert_eq(run("apply0(&thunk) = thunk; apply0({ -> 41 + 1 })"), "=> 42")
  assert_eq(run("apply0(&thunk) = thunk; apply0 { 41 + 1 }"), "=> 42")
  assert_eq(run("apply0(&thunk) = thunk; 1 + apply0 { 41 }"), "=> 42")
  assert_eq(run("pick(&thunk, $a) = thunk + $a; pick({ -> 40 }, 2)"), "=> 42")
  assert_eq(run("apply1($a, &thunk) = $a + thunk; apply1(1) { 41 }"), "=> 42")
  // A block in parentheses is an ordinary value, so this passes `42` and then
  // tries to call it.
  assert_true(
    runtime_error_of("apply0(&thunk) = thunk; apply0({ 41 + 1 })").contains(
      "cannot call a value of type number",
    ),
  )
  assert_eq(run("id($x) = $x; id({ 41 + 1 })"), "=> 42")
  assert_eq(run("id($x) = $x; id(@{{ 1 }}).type"), "=> vector")
  assert_eq(run("$x = { 41 + 1 }; $x"), "=> 42")
  assert_eq(run("if true then { 41 + 1 } else 0"), "=> 42")
}

///|
async test "parameterized block lambdas" {
  assert_eq(run("&inc = { $x -> $x + 1 }; inc(2)"), "=> 3")
  assert_eq(run("&add = { $x, $y -> $x + $y }; add(2, 3)"), "=> 5")
  assert_eq(run("&thunk = { -> 41 + 1 }; thunk"), "=> 42")
  assert_eq(run("&f = { $x -> $y = $x + 1; $y * 2 }; f(3)"), "=> 8")
  assert_eq(run("@{1, 2, 3}.map { $x -> $x * 2 }"), "=> @{2, 4, 6}")
  assert_eq(run("@{1, 2, 3, 4}.filter { $x -> $x % 2 == 0 }"), "=> @{2, 4}")
  assert_eq(run("@{1, 2, 3}.fold(0) { $acc, $x -> $acc + $x }"), "=> 6")
  assert_eq(run("@{1, 2}.map({ $x -> $x * 3 })"), "=> @{3, 6}")
}

///|
async test "multiple trailing lambdas" {
  assert_eq(run("pair(&f, &g) = @{f, g}; pair { 1 } { 2 }"), "=> @{1, 2}")
  assert_eq(
    run("both(&f, &g) = @{f(1), g(2)}; both { $x -> $x + 1 } { $y -> $y * 10 }"),
    "=> @{2, 20}",
  )
  assert_eq(
    run("mix(&f, &g) = @{f, g(3)}; mix { 1 } { $x -> $x + 1 }"),
    "=> @{1, 4}",
  )
}

///|
async test "recursion and higher order builtins" {
  assert_eq(
    run("fact($n) = if $n <= 1 then 1 else $n * fact($n - 1); fact(5)"),
    "=> 120",
  )
  assert_eq(run("@{1, 2, 3}.map { $x -> $x * 2 }"), "=> @{2, 4, 6}")
  assert_eq(run("@{1, 2, 3, 4}.filter { $x -> $x % 2 == 0 }"), "=> @{2, 4}")
  assert_eq(run("@{1, 2, 3, 4}.fold(0) { $acc, $x -> $acc + $x }"), "=> 10")
}

///|
async test "truthiness" {
  assert_eq(run("if nil then 1 else 2"), "=> 2")
  assert_eq(run("if false then 1 else 2"), "=> 2")
  assert_eq(run("if 0 then 1 else 2"), "=> 1")
  assert_eq(run("if @{} then 1 else 2"), "=> 1")
  assert_eq(run("nil || 5"), "=> 5")
  assert_eq(run("0 && 5"), "=> 5")
}

///|
async fn runtime_error_with(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  let value = interpreter.eval_async(source) catch {
    @frost.RuntimeError(_, _, _) as error => return error.message()
    @frost.SyntaxError(_, message) =>
      fail("expected a runtime error, got syntax: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected a runtime error, got incomplete: \{message}")
    @frost.ModuleError(_) =>
      fail("expected a runtime error, got a module error")
  }
  fail("expected a runtime error, got \{value.display()}")
}

///|
async fn runtime_error_of(source : String) -> String {
  runtime_error_with(@frost.Interpreter::new(), source)
}

///|
async test "runtime errors carry positions" {
  let message = runtime_error_of("x = 1;\nnope + 1")
  assert_true(message.contains("line 2"))
  assert_true(message.contains("cannot call a value of type nil"))
}

///|
async fn syntax_error_of(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    @frost.SyntaxError(_, _) as error => return error.message()
    @frost.RuntimeError(_, message, _) =>
      fail("expected a syntax error, got runtime: \{message}")
    @frost.IncompleteInput(message) =>
      fail("expected a syntax error, got incomplete: \{message}")
    @frost.ModuleError(_) => fail("expected a syntax error, got a module error")
  }
  fail("expected a syntax error, got \{value.display()}")
}

///|
async fn incomplete_of(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    @frost.IncompleteInput(message) => return message
    @frost.SyntaxError(_, message) =>
      fail("expected incomplete input, got syntax: \{message}")
    @frost.RuntimeError(_, message, _) =>
      fail("expected incomplete input, got runtime: \{message}")
    @frost.ModuleError(_) =>
      fail("expected incomplete input, got a module error")
  }
  fail("expected incomplete input, got \{value.display()}")
}

///|
async test "top level statements are separated by semicolons" {
  assert_eq(run("f = 1; f"), "=> 1")
  assert_eq(run("$x = 1; $y = 2; 3"), "=> 3")
}

///|
async test "a semicolon is needed between two statements" {
  assert_true(
    syntax_error_of("$xs = @{1, 2}\n$ys = 3").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(
    syntax_error_of("{ $x = 1 }\n$y = 2").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(
    syntax_error_of("{ $x = 1\n$y = 2 }").contains(
      "expected `;` or `}` after statement",
    ),
  )
  assert_eq(run("$xs = @{1, 2}; $ys = 3; $ys"), "=> 3")
  // The last statement of a block or a program still needs none.
  assert_eq(run("{ $x = 1; $x }"), "=> 1")
}

///|
async test "former keywords are ordinary identifiers" {
  assert_eq(
    run("let = 1; fn = 2; in = 3; while = 4; @{let, fn, in, while}"),
    "=> @{1, 2, 3, 4}",
  )
}

///|
async test "lexical details" {
  assert_eq(run("// a comment\n1 + 1"), "=> 2")
  assert_eq(run("1e3 + 2"), "=> 1002")
  assert_eq(run("@{1, 2, 3,}"), "=> @{1, 2, 3}")
  assert_eq(run("#{ \"a\": 1, }"), "=> #{a: 1}")
  assert_eq(run("\"line\\nbreak\""), "=> line\nbreak")
  assert_eq(run("\"tab\\there\""), "=> tab\there")
}

///|
async test "bindings and recursion" {
  assert_eq(run("{ $x = 1; $y = 2; $x + $y }"), "=> 3")
  assert_eq(run("if 1 < 2 then \"yes\" else \"no\""), "=> yes")
  assert_eq(run("if 1 > 2 then \"yes\""), "=> nil")
  assert_eq(
    run("sum($n) = if $n <= 0 then 0 else $n + sum($n - 1); sum(10)"),
    "=> 55",
  )
  assert_eq(
    run("{ fact($n) = if $n <= 1 then 1 else $n * fact($n - 1); fact(5) }"),
    "=> 120",
  )
  assert_eq(run("1 + if true then 10 else 20"), "=> 11")
}

///|
async test "short circuit evaluation" {
  assert_eq(run("false && (1 / 0)"), "=> false")
  assert_eq(run("true || (1 / 0)"), "=> true")
  assert_eq(run("true && 7"), "=> 7")
  assert_eq(run("false || 7"), "=> 7")
}

///|
async test "function values and rebinding" {
  assert_eq(run("&f = { $x -> $x + 1 }; f(4)"), "=> 5")
  assert_eq(run("$x = 1; $x = $x + 1; $x"), "=> 2")
  assert_eq(run("{ &f = { $a, $b -> $a + $b }; f(2, 3) }"), "=> 5")
  // A function is not data: two functions are never equal, not even a value
  // and itself.
  assert_eq(
    run("&f = { $x -> $x }; @{&f == &f, ({ $x -> $x }) == ({ $x -> $x })}"),
    "=> @{false, false}",
  )
  assert_eq(run("$k = 10; @{1, 2}.map { $x -> $x + $k }"), "=> @{11, 12}")
}

///|
async test "plain functions are dynamic and escaping captures the scope" {
  assert_eq(run("make = { $x = 1; { -> $x } }; &f = make; $x = 2; f"), "=> 1")
  // A direct plain call is dynamic: f sees g's $x.
  assert_eq(run("$x = 1; f = $x; g = { $x = 42; f }; g"), "=> 42")
  // Escaping &f captures the frame it was read in, so passing it keeps $x = 1.
  assert_eq(run("$x = 1; f = $x; bar(&g) = { $x = 42; g }; bar(&f)"), "=> 1")
  // A lambda's payload is the value it closed over, not a later dot receiver
  // or a field of that receiver with the same name.
  assert_eq(run("$xs = @{1, 2}; $xs.map { $x -> self.type }"), "=> @{env, env}")
  assert_eq(
    run(
      "$y = \"outer\"; $e = { $y = \"inner\"; $xs = @{1} }; $e.$xs.map { $x -> $y }",
    ),
    "=> @{outer}",
  )
}

///|
async test "an escaping function becomes a callable value over the current scope" {
  assert_eq(
    run("f($x) = $x * 2; &g = &f; @{&f.type, &g.type, g(3)}"),
    "=> @{env, env, 6}",
  )
  assert_eq(run("f($x) = $x * 2; &g = &f; @{&g, g(3)}"), "=> @{<env>, 6}")
  assert_eq(
    run("fact($n) = if $n <= 1 then 1 else $n * fact($n - 1); &g = &fact; g(5)"),
    "=> 120",
  )
  assert_eq(
    run("$x = 1; double($y) = $x + $y; &g = &double; $x = 10; g(2)"),
    "=> 3",
  )
  assert_eq(
    run("mk($x) = { add($y) = $x + $y; &add }; &add5 = mk(5); add5(3)"),
    "=> 8",
  )
  assert_eq(run("foo = { bar = 42 }; &f = foo.&bar; f"), "=> 42")
}

///|
async test "string builtins" {
  assert_eq(run("\"你好\".length"), "=> 2")
  assert_eq(run("\"你好世界\".slice(1, 3)"), "=> 好世")
  // A surrogate pair is one code point, one character for `length`, and one
  // unit for `slice`, so the slice never splits it.
  assert_eq(run("\"a🤣b\".slice(1, 2)"), "=> 🤣")
  assert_eq(run("@{\"\".slice(0, 0), \"ab\".slice(1, 1)}"), "=> @{, }")
  assert_eq(run("\"a,b,c\".split(\",\").join(\"-\")"), "=> a-b-c")
  assert_eq(run("\"  hi  \".trim"), "=> hi")
  assert_eq(run("@{\"aBc\".to_upper, \"aBc\".to_lower}"), "=> @{ABC, abc}")
  assert_eq(run("\"frost\".has_prefix(\"fr\")"), "=> true")
  assert_eq(run("\"frost\".has_suffix(\"st\")"), "=> true")
  assert_eq(
    run("@{\"2.5\".parse_number, \" 7 \".parse_number, \"x\".parse_number}"),
    "=> @{2.5, 7, nil}",
  )
  assert_eq(run("\"frost\".contains(\"os\")"), "=> true")
}

///|
async test "numeric helpers and range" {
  assert_eq(run("@{range(-2, 2), range(3, 1)}"), "=> @{@{-2, -1, 0, 1}, @{}}")
  assert_eq(run("@{(-3).abs, 2.min(5), 2.max(5)}"), "=> @{3, 2, 5}")
}

///|
async test "map operations" {
  assert_eq(
    run(
      "$m = #{\"a\": 1}; $n = $m.set(\"b\", 2).remove(\"a\"); @{$n.contains(\"a\"), $n.contains(\"b\"), $n.keys, $n.values}",
    ),
    "=> @{false, true, @{b}, @{2}}",
  )
  assert_eq(run("#{ 1: \"one\" }.get(1.0)"), "=> one")
  assert_eq(run("#{ 0: \"zero\" }.get(-0.0)"), "=> zero")
  assert_eq(run("#{ \"a\": 1, \"b\": 2 }.remove(\"a\").length"), "=> 1")
  // A key of another type is its `str` form, so `1` and `"1"` are one entry
  // and a boolean key is the string `"true"`.
  assert_eq(
    run("#{\"a\": 1, \"1\": \"text\", 1: \"one\"}"),
    "=> #{1: one, a: 1}",
  )
  assert_eq(run("#{true: 1}.get(\"true\")"), "=> 1")
  // Keys order as strings: shorter first, then by code unit, the same order
  // `<` uses on strings.
  assert_eq(
    run("#{1: \"one\", \"2\": \"two\", true: \"yes\"}.keys"),
    "=> @{1, 2, true}",
  )
  // `keys` and `fold` hand keys over as Frost strings.
  assert_eq(run("#{1: \"one\"}.keys.get(0).type"), "=> string")
  assert_eq(
    run("#{1: \"one\"}.fold(\"\", { $acc, $k, $v -> $acc + $k })"),
    "=> 1",
  )
}

///|
async test "a lambda is a closure over its environment" {
  assert_eq(run("&f = { $x -> { $y -> $x + $y } }; &g = f(2); g(3)"), "=> 5")
  assert_eq(run("&f = { $x -> &g = { $y -> $x + $y }; g(3) }; f(2)"), "=> 5")
  // A lambda stored in an env field closes over that env, and its subject is
  // the captured environment.
  assert_eq(
    run("$e = { $x = 10; &f = { $y -> self.$x + $y } }; $e.f(5)"),
    "=> 15",
  )
}

///|
async test "immutable data structures" {
  assert_eq(
    run("$xs = @{1, 2}; $ys = $xs.concat(@{3}); @{$xs, $ys}"),
    "=> @{@{1, 2}, @{1, 2, 3}}",
  )
  assert_eq(
    run("$m = #{\"a\": @{1}}; $n = $m.set(\"b\", @{2}); @{$m, $n}"),
    "=> @{#{a: @{1}}, #{a: @{1}, b: @{2}}}",
  )
  assert_eq(
    run("$xs = @{1}; $ys = @{0}.concat($xs); @{$xs.get(0), $ys.get(0)}"),
    "=> @{1, 0}",
  )
}

///|
async test "runtime failures" {
  assert_true(runtime_error_of("1 / 0").contains("division by zero"))
  assert_true(runtime_error_of("1 + \"a\"").contains("`+` expects"))
  assert_true(runtime_error_of("@{}.set(0, 1)").contains("out of range"))
  assert_true(runtime_error_of("@{1}.set(3, 1)").contains("out of range"))
  // A key of another type is its `str` form, so neither a collection nor NaN
  // is an error: the lookup simply misses, and NaN becomes the key "NaN".
  assert_eq(run("#{}.get(@{1})"), "=> nil")
  assert_eq(run("$inf = 1e308 * 10; #{}.set($inf - $inf, 1)"), "=> #{NaN: 1}")
  assert_true(runtime_error_of("-\"a\"").contains("`-` expects a number"))
}

///|
async test "syntax and incomplete errors" {
  assert_true(syntax_error_of("$x = ;").contains("line 1"))
  assert_true(syntax_error_of("1 + * 2").contains("expected an expression"))
  assert_true(
    syntax_error_of("f($x, $x) = $x").contains("duplicate parameter `$x`"),
  )
  assert_true(syntax_error_of("f(1) = 2").contains("parameters are names"))
  assert_true(
    syntax_error_of("{ $x, $x -> $x }").contains("duplicate parameter `$x`"),
  )
  assert_true(incomplete_of("$x = ").contains("end of input"))
  assert_true(incomplete_of("(1 + 2").contains("end of input"))
  assert_true(incomplete_of("{ $x = 1;").contains("unclosed block"))
  assert_true(incomplete_of("{ $x ->").contains("unclosed block"))
  assert_true(incomplete_of("f = { 1").contains("unclosed block"))
  assert_true(syntax_error_of("(x = 1)").contains("expected `)`"))
}

///|
async test "interpreter state persists across eval calls" {
  let interpreter = @frost.Interpreter::new()
  ignore(interpreter.eval_async("$x = 1"))
  ignore(interpreter.eval_async("println(\"first\")"))
  assert_eq(interpreter.take_output(), "first\n")
  assert_eq(interpreter.eval_async("$x + 1").display(), "2")
  // An error inside a binding list unwinds past its slot restore; the next
  // evaluation still starts from clean prepared state.
  assert_true(
    runtime_error_with(interpreter, "@{1, 2}.{[0] += \"x\"}").contains(
      "`+` expects",
    ),
  )
  assert_eq(interpreter.eval_async("@{1, 2}.{[0] = 9}").display(), "@{9, 2}")
}

///|
async test "a binding list binds several names in one statement" {
  assert_eq(run("$x = 1, $y = 2; $x + $y"), "=> 3")
  assert_eq(run("$a = 1, $b = 2, $c = 3; $a + $b + $c"), "=> 6")
  assert_eq(run("{ $w = 2, $h = 3; $w * $h }"), "=> 6")
  assert_eq(run("{ $x = 1, $y = 2 }"), "=> <env>")
  // Every value is evaluated before any of the names is bound, so a
  // right-hand side sees the environment the statement started in.
  assert_eq(run("$x = 10; { $x = 1, $y = $x; $y }"), "=> 10")
  assert_eq(run("{ $a = 1, $b = $a; $b }"), "=> nil")
  // The names are local to the block, like a single binding; outside reads nil.
  assert_eq(run("{ $a = 1, $b = 2; $a }; $a"), "=> nil")
  // A top level list binds into the global environment.
  assert_eq(run("$x = 1, $y = 2; { $z = $x * $y; $z }"), "=> 2")
}

///|
async test "a binding list allows a repeated name but no stray commas" {
  // A name may appear twice: the elements are applied in order, so the last
  // binding wins while every value still reads the frame the statement started
  // in.
  assert_eq(run("$x = 1, $x = 2; $x"), "=> 2")
  assert_eq(run("$x = 0; $x += 1, $x += 10; $x"), "=> 10")
  assert_true(
    syntax_error_of("$x = 1, 2; $x").contains("expected a binding after `,`"),
  )
  assert_true(
    syntax_error_of("$x = 1, y 2; $x").contains("expected a binding after `,`"),
  )
  assert_true(
    incomplete_of("$x = 1,").contains("expected another binding after `,`"),
  )
}

///|
async test "function definitions join a binding list" {
  assert_eq(run("f($x) = $x * 2, g = 10; f(g)"), "=> 20")
  assert_eq(run("f($x) = $x + 1, g($x) = $x * 2; g(f(1))"), "=> 4")
  assert_eq(run("{ f($x) = $x + 1, $y = 2; f($y) }"), "=> 3")
  // A definition is a value like any other: the list cannot call the function
  // it is defining.
  assert_true(
    runtime_error_of("f($x) = $x, $y = f(1); $y").contains(
      "cannot call a value of type nil",
    ),
  )
  // A later element wins when two of them bind the same name, here `&f`.
  assert_eq(run("f($x) = $x, f = 1; f(1)"), "=> 1")
  assert_true(
    syntax_error_of("f($x) = $x, g 2; g").contains(
      "expected a binding after `,`",
    ),
  )
}

///|
async test "values print and compare through the standard traits" {
  let interpreter = @frost.Interpreter::new()
  let nested = interpreter.eval_async("@{1, @{2}, #{\"a\": 3}}")
  let same = interpreter.eval_async("@{1, @{2}, #{\"a\": 3}}")
  let other = interpreter.eval_async("@{1, @{2}, #{\"a\": 4}}")
  assert_true(nested == same)
  assert_true(nested != other)
  assert_eq("\{nested}", "@{1, @{2}, #{a: 3}}")
  assert_eq("\{interpreter.eval_async("\"text\"")}", "text")
}

///|
async test "a dot makes the receiver the subject" {
  assert_eq(run("@{1, 2, 3}.map { $x -> $x * 2 }"), "=> @{2, 4, 6}")
  assert_eq(run("\"abc\".to_upper"), "=> ABC")
  assert_eq(run("@{1, 2}.length"), "=> 2")
  assert_eq(run("#{\"a\": 1}.get(\"a\")"), "=> 1")
  assert_eq(run("@{1, 2}.concat(@{3}).rev"), "=> @{3, 2, 1}")
  // A function defined in a dot block is a local method: it reads its receiver
  // as `self`, and the receiver is never an argument.
  assert_eq(run("1.{ add($b) = self + $b; add(2) }"), "=> 3")
  assert_eq(run("2.{ twice = self * 2; 1 + twice }"), "=> 5")
  assert_eq(
    run("\"s\".{ pick($a, $b) = @{self, $a, $b}; pick(1, 2) }"),
    "=> @{s, 1, 2}",
  )
  assert_true(
    runtime_error_of("1.nope").contains("cannot call a value of type nil"),
  )
  // A plain call inherits the caller's subject, and `self = value` sets it, so a
  // method body can call a method without repeating the dot.
  assert_eq(run("self = @{1, 2}; map { $x -> $x * 3 }"), "=> @{3, 6}")
  assert_eq(run("@{1, 2}.{ m = self.length; m }"), "=> 2")
  assert_eq(run("self = 3; add($b) = self + $b; add(1)"), "=> 4")
  // A dot resolves the builtin before any binding of the same name, for every
  // builtin and not only for the ones that take a subject.
  assert_eq(
    run("$r = { &map = { $f -> \"user\" }; @{1, 2}.map { $x -> $x * 2 } }; $r"),
    "=> @{2, 4}",
  )
  assert_eq(run("$r = { &str = { -> \"user\" }; 1.str }; $r"), "=> 1")
  // The program runs in a frame whose subject is the builtins, so `self` is the
  // environment in scope: a scope, which a builtin reached as a value takes as
  // its subject.
  assert_eq(run("@{self.type, self.{ $x = 1 }.$x}"), "=> @{env, 1}")
  assert_true(
    runtime_error_of("&f = &map; f({ $x -> $x })").contains(
      "`map` expects a vector or map, got env",
    ),
  )
}

///|
async test "maps compare equal regardless of insertion order or key spelling" {
  assert_eq(run("#{\"a\": 1, \"b\": 2} == #{\"b\": 2, \"a\": 1}"), "=> true")
  assert_eq(run("#{1: \"x\"} == #{1.0: \"x\"}"), "=> true")
  assert_eq(run("#{1: \"x\"} == #{\"1\": \"x\"}"), "=> true")
  assert_eq(run("#{\"a\": 1} == #{\"a\": 2}"), "=> false")
  assert_eq(run("#{\"a\": 1} == #{\"a\": 1, \"b\": 2}"), "=> false")
}

///|
async test "parameters take defaults and can be named" {
  assert_eq(run("f($a, $b = 10) = $a + $b; f(1)"), "=> 11")
  assert_eq(run("f($a, $b = 10) = $a + $b; f(1, 2)"), "=> 3")
  assert_eq(run("f($a, $b = 10) = $a + $b; f($b = 5, $a = 1)"), "=> 6")
  assert_eq(run("f($a, $b = 10) = $a + $b; f(1, $b = 2)"), "=> 3")
  assert_eq(run("f($a, $b = $a * 2) = $b; f(3)"), "=> 6")
  assert_eq(run("&g = { $a, $b = 2 -> $a + $b }; g(1)"), "=> 3")
  assert_eq(run("&g = { $a, $b = 2 -> $a + $b }; g($b = 5, $a = 1)"), "=> 6")
}

///|
async test "wildcard parameters consume arguments without binding" {
  assert_eq(run("f(_, _, $x) = $x; f(1, 2, 3)"), "=> 3")
  assert_eq(run("f(_, $x = 5) = $x; @{f(1, 2), f(1), f}"), "=> @{2, 5, 5}")
  assert_eq(run("f(_, $x) = $x; f(1)"), "=> nil")
  assert_eq(run("f(_, $x) = $x; f($x = 7)"), "=> 7")
  assert_eq(run("f(_, $x) = $x; f(1, $x = 7)"), "=> 7")
  assert_eq(run("f($x, _) = $x; f(1)"), "=> 1")
  assert_eq(run("&g = { _, _, $x -> $x }; g(1, 2, 3)"), "=> 3")
  assert_eq(run("$e = { f(_, $x) = $x }; $e.f(1, 2)"), "=> 2")
  assert_true(
    syntax_error_of("f(_ = 1) = 1").contains(
      "`_` is a placeholder and cannot take a default",
    ),
  )
  assert_true(
    syntax_error_of("{ _ = 1 -> 1 }").contains(
      "`_` is a placeholder and cannot take a default",
    ),
  )
}

///|
async test "named arguments bind first, then positionals fill the rest" {
  assert_eq(run("foo = $a + $b; foo($a = 1, $b = 2, $c = 3)"), "=> 3")
  assert_eq(run("f($a) = $a; f(1, 2)"), "=> 1")
  assert_eq(run("f($a) = $a; f($b = 1)"), "=> nil")
  assert_eq(run("f($a) = $a; f(1, $a = 2)"), "=> 2")
  assert_eq(run("f($a, $b = 10) = @{$a, $b}; f"), "=> @{nil, 10}")
  assert_eq(run("f($a, $b = 10) = @{$a, $b}; f(1, 2, 3)"), "=> @{1, 2}")
  assert_eq(run("f($a) = $c; f(1, $c = 9)"), "=> 9")
  assert_eq(run("f($a = 1, $b) = @{$a, $b}; f"), "=> @{1, nil}")
  assert_eq(run("f($a = 1, $b) = @{$a, $b}; f(2)"), "=> @{2, nil}")
  assert_eq(run("f($a = 1, $b) = @{$a, $b}; f($b = 5)"), "=> @{1, 5}")
  assert_true(
    runtime_error_of("f($a) = $a; f($a = 1, $a = 2)").contains("given twice"),
  )
  assert_true(
    runtime_error_of("map(@{1}, $f = { $x -> $x })").contains("named argument"),
  )
}

///|
async test "the dollar operator applies to the rest of the expression" {
  assert_eq(run("inc($x) = $x + 1; inc $ 41"), "=> 42")
  assert_eq(run("inc($x) = $x + 1; inc $ inc $ 40"), "=> 42")
  assert_eq(run("f($a) = $a; f $ 1 + 2 * 3"), "=> 7")
  assert_eq(
    run("println $ @{1, 2, 3}.map { $x -> $x + 1 }"),
    "@{2, 3, 4}\n=> nil",
  )
  assert_eq(run("f(&g) = g(2); f $ { $x -> $x * 3 }"), "=> 6")
  assert_eq(run("f(&g) = g; f $ { -> 41 + 1 }"), "=> 42")
  assert_true(syntax_error_of("1 $ 2").contains("applies a name call"))
  assert_eq(run("add($a, $b) = $a + $b; add(1) $ 2"), "=> 3")
  assert_eq(run("f($a, $b) = @{$a, $b}; f(1) $ 2 + 3"), "=> @{1, 5}")
  assert_eq(run("f($x) = $x * 2; $e = {}; $e.{ ^f $ 21 }"), "=> 42")
}

///|
async test "tail calls do not grow the stack" {
  assert_eq(
    run(
      "sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n); sum(100000)",
    ),
    "=> 5000050000",
  )
  assert_eq(
    run(
      "even($n) = if $n == 0 then true else odd($n - 1); odd($n) = if $n == 0 then false else even($n - 1); even(100001)",
    ),
    "=> false",
  )
  assert_eq(
    run("count($n) = $n == 0 || count($n - 1); count(50000)"),
    "=> true",
  )
  assert_eq(
    run(
      "loop($n) = { $m = $n; if $m == 0 then 0 else loop($m - 1) }; loop(50000)",
    ),
    "=> 0",
  )
  assert_eq(
    run("$e = { f($n) = if $n == 0 then 0 else f($n - 1) }; $e.f(50000)"),
    "=> 0",
  )
  assert_eq(run("g($x) = if $x == 0 then 0 else g $ $x - 1; g(50000)"), "=> 0")
  assert_eq(
    run("fib($n) = if $n <= 1 then $n else fib($n - 1) + fib($n - 2); fib(15)"),
    "=> 610",
  )
}

///|
/// Evaluate `source` and render whatever error it raises against it.
async fn rendered_error(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    error => return error.render(source)
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "an error quotes the source line and points at the column" {
  let variable =
    #|runtime error: line 2: cannot call a value of type nil
    #|  2 | nope + 1
    #|    | ^
  assert_eq(rendered_error("$x = 1;\nnope + 1"), variable)
  // A dot call points at the name it reads, not at the receiver.
  let missing_method =
    #|runtime error: line 1: cannot call a value of type nil
    #|  1 | $x = 1; $x.nope
    #|    |            ^
  assert_eq(rendered_error("$x = 1; $x.nope"), missing_method)
  let syntax =
    #|syntax error: line 1, column 6: expected an expression, found `;`
    #|  1 | $x = ;
    #|    |      ^
  assert_eq(rendered_error("$x = ;"), syntax)
}

///|
async test "the one line message stays one line" {
  assert_false(runtime_error_of("nope + 1").contains("\n"))
  // An unfinished input has no line to point at yet.
  let message = rendered_error("(1 + 2")
  assert_true(message.has_prefix("incomplete input: "))
  assert_false(message.contains("\n"))
}

///|
async test "indexing is sugar for get" {
  assert_eq(run("@{10, 20, 30}.[1]"), "=> 20")
  assert_eq(run("$xs = @{1, 2}; $xs.[0] + $xs.[1]"), "=> 3")
  assert_eq(run("@{@{1, 2}, @{3}}.[0].[1]"), "=> 2")
  // Like `get`, a missing index or key is `nil` rather than an error.
  assert_eq(run("@{1, 2}.[2]"), "=> nil")
  assert_eq(run("@{1, 2}.[-1]"), "=> nil")
  // A map can be indexed by key too.
  assert_eq(run("$m = #{\"a\": 1}; $m.[\"a\"]"), "=> 1")
  assert_eq(run("$m = #{\"a\": 1}; $m.[\"b\"]"), "=> nil")
  assert_true(runtime_error_of("1.[0]").contains("`get` expects"))
}

///|
async test "an env is the environment a block built" {
  assert_eq(run("{}.type"), "=> env")
  assert_eq(run("{}"), "=> <env>")
  assert_eq(run("{ $x = 1; $y = 2 }"), "=> <env>")
  assert_eq(run("{ println(\"a\"); $y = 1 }"), "a\n=> <env>")
  // It renders as one opaque value, nested collections included.
  assert_eq(run("@{{}, @{{}}}"), "=> @{<env>, @{<env>}}")
  assert_eq(run("{}.str"), "=> <env>")
  // An env is not data: two envs are never equal, and the comparison answers
  // `false` rather than refusing.
  assert_eq(run("$e = {}; @{$e == $e, $e != $e}"), "=> @{false, true}")
  // A keyless env keys as the builtin `&str` renders it.
  assert_eq(run("$e = {}; #{ $e: 1 }.keys"), "=> @{<env>}")
  // Every value other than `false` and `nil` is truthy, an env included.
  assert_eq(run("if ({}) then 1 else 2"), "=> 1")
}

///|
async test "an env reads its own names before the caller's" {
  assert_eq(run("$e = { $x = 1; $y = 2 }; @{$e.$x, $e.$y}"), "=> @{1, 2}")
  assert_eq(run("$e = { $x = 1; m = $x }; $e.m"), "=> 1")
  // The receiver is not passed: `m` sees `$v` beside its own `$x`.
  assert_eq(run("$e = { $x = 1; m($v) = @{$x, $v} }; $e.m(2)"), "=> @{1, 2}")
  // The arguments of a method call are the caller's, not the receiver's.
  assert_eq(run("$x = 1; $e = { $x = 2; m($v) = $v }; $e.m($x)"), "=> 1")
  // A parameter that gets no argument is `nil`, which shadows the env's field.
  assert_eq(run("$e = { $x = 1; m($x) = $x }; $e.m"), "=> nil")
  // A name the env captured wins over a later caller binding.
  assert_eq(run("$x = 1; $e = {}; $x = 2; $e.$x"), "=> 1")
  // A normal read sees only own names and the receiver's table; caller names are
  // ambient and require `^`.
  assert_eq(run("$e = {}; $later = 3; $e.{ ^$later }"), "=> 3")
  assert_eq(run("$e = {}; $later = 3; $e.$later"), "=> nil")
  assert_eq(run("$e = {}; $later = 3; $e.{ $later }"), "=> nil")
  // Ambient names stay reachable through nested frames with explicit `^`.
  assert_eq(
    run("$e1 = {}; $e2 = {}; $later = 3; $e1.{ ^$e2.{ ^$later } }"),
    "=> 3",
  )
  // A value built inside a dot block keeps the receiver's names, not the call
  // site's: `$q` was that call's local.
  assert_eq(
    run("$e = {}; make = { $q = 5; $e.{} }; $e2 = make; $e2.$q"),
    "=> nil",
  )
  // A method body reaches an outer helper with `^`, and that helper keeps the
  // caller's environment captured when it entered the ambient.
  assert_eq(run("$x = 7; $e = { m = ^helper }; helper = $x; $e.m"), "=> 7")
  assert_eq(
    run(
      "$e = { $n = 3; f($k) = if $k == 0 then $n else f($k - 1) }; $e.f(5000)",
    ),
    "=> 3",
  )
  assert_eq(run("$e = { $x = 1 }; $e.$nope"), "=> nil")
  // A bare name after a dot is still a zero-argument call.
  assert_eq(run("@{1, 2, 3}.rev"), "=> @{3, 2, 1}")
}

///|
async test "a dot block runs a body in an env" {
  assert_eq(run("$e = { $x = 1; $y = 2 }; $e.{ $x + $y }"), "=> 3")
  assert_eq(run("$e = { $x = 1 }; $e.{ println($x); 0 }"), "1\n=> 0")
  assert_eq(run("$e = { $x = 1 }; $e.{ $x = 2; $x }"), "=> 2")
  // A method call and a dot block build the same environment.
  assert_eq(run("$e = { $x = 1; m = $x }; @{$e.m, $e.{ m }}"), "=> @{1, 1}")
  // A block that ends in a binding is the environment, so this derives one.
  assert_eq(
    run("$e = { $x = 1; $y = 2 }; $e2 = $e.{ $x = 10 }; @{$e2.$x, $e2.$y}"),
    "=> @{10, 2}",
  )
  assert_eq(run("$e = { $x = 1 }; @{$e.{}.type, $e.{}.$x}"), "=> @{env, 1}")
  // Every dot block has a subject, an env included; the program is one on the
  // builtins, and that is where its own subject comes from.
  assert_eq(
    run("$e = { $x = 1 }; @{$e.{ self.$x }, $e.{ self }.type}"),
    "=> @{1, env}",
  )
  // A method on the env runs in the same frame, so its body reads `self` too.
  assert_eq(run("$e = { $x = 1; who = self.$x }; $e.who"), "=> 1")
  // A subject builtin called plainly therefore takes the env as its subject.
  assert_true(
    runtime_error_of("$e = { $x = 1 }; $e.{ length }").contains(
      "`length` expects a string, vector or map, got env",
    ),
  )
  // A dot block switches the subject: the previous subject's table is not part
  // of the frame.
  assert_eq(run("$e1 = { $a = 1 }; $e1.{ 0.{ $a } }"), "=> nil")
  // A binding made in the block goes into the ambient; a nested frame reads it
  // explicitly with `^`, while normal lookup stays in its own tables.
  assert_eq(run("$e = {}; $e.{ $y = 1; 0.{ ^$y } }"), "=> 1")
  assert_eq(run("$e = {}; $e.{ $y = 1; 0.{ $y } }"), "=> nil")
}

///|
async test "a dot reads a builtin method before a binding" {
  // The dot resolves `&name` in the builtin table first, so an ordinary
  // binding of the same name cannot take a method away from every value.
  assert_eq(run("abs = \"hello\"; 42.abs"), "=> 42")
  assert_eq(run("$length = 0; @{1, 2}.length"), "=> 2")
  assert_eq(
    run("map(&f) = \"mine\"; @{1, 2}.map { $x -> $x * 2 }"),
    "=> @{2, 4}",
  )
  assert_eq(run("$type = 1; 42.type"), "=> number")
  // The two spellings stay apart: a plain call reads `&name` at the call site.
  assert_eq(run("abs = \"hello\"; abs(-3)"), "=> hello")
  assert_eq(run("$length = 5; $length"), "=> 5")
  assert_eq(run("self = 1; add($b) = self + $b; add(2)"), "=> 3")
  assert_true(
    runtime_error_of("1.nope").contains("cannot call a value of type nil"),
  )
  // An env receiver answers from its own names, and a plain call inside its
  // block still reaches them.
  assert_eq(run("$e = { $length = 5 }; $e.$length"), "=> 5")
  assert_eq(run("$e = { length($xs) = 99 }; $e.length(@{1, 2})"), "=> 99")
  assert_eq(run("$e = { length($xs) = 99 }; $e.{ length(@{1, 2}) }"), "=> 99")
  // On another receiver the builtin wins, even inside the env's block: the env
  // name a builtin claims is a method of the env, not of every value.
  assert_eq(run("$e = { length($xs) = 99 }; $e.{ @{1, 2}.length }"), "=> 2")
}

///|
async test "a dot block on a value has it as its subject" {
  assert_eq(run("2.{ self * 10 + 1 }"), "=> 21")
  assert_eq(run("@{1, 2, 3}.{ map { $x -> $x * 2 } }"), "=> @{2, 4, 6}")
  assert_eq(run("\"abc\".{ to_upper }"), "=> ABC")
  // The body reads caller names explicitly through the ambient prefix.
  assert_eq(run("$n = 3; $n.{ self + ^$n }"), "=> 6")
  // A block that ends in a name binding returns the same value with the bound
  // names in its scope: the payload stays 1, so the value's type stays number.
  assert_eq(run("$e = 1.{ $y = 5 }; @{$e.$y, $e.type}"), "=> @{5, number}")
  assert_eq(run("1.{ $y = 5; self }"), "=> 1")
  // A block that ends in a subject write answers that subject instead.
  assert_eq(run("@{1, 2}.{[0] = 9}"), "=> @{9, 2}")
  // The empty block answers the value itself with no extra names.
  assert_eq(run("@{1, 2}.{}"), "=> @{1, 2}")
  assert_eq(run("@{1, 2}.{}.$x"), "=> nil")
  assert_eq(run("$x = 1; $x = 2; 2.{ ^$x }"), "=> 2")
  // The block form goes through the same tail-call path as any other tail
  // construct.
  assert_eq(run("f($v) = $v.{ self + 1 }; f(41)"), "=> 42")
  // A nested dot block shadows the outer receiver.
  assert_eq(run("1.{ 2.{ self } }"), "=> 2")
}

///|
async test "a function name holds the reference" {
  // `&f = reference` binds a callable: `f` calls it and `&f` is the value. A
  // definition stores a plain function in the env; reading it as a value wraps
  // it into a callable value over the current payload and scope.
  assert_eq(run("&g = { $x -> $x }; @{&g, g(1)}"), "=> @{<env>, 1}")
  assert_eq(run("f($x) = $x; @{&f, f(1)}"), "=> @{<env>, 1}")
  // An `&` name holds any value; calling a non-callable one reports its type.
  assert_eq(run("&g = 5; &g"), "=> 5")
  assert_true(
    runtime_error_of("&g = 5; g(1)").contains(
      "cannot call a value of type number",
    ),
  )
  // A value whose scope carries a `call` field is callable, and that call may
  // itself be another callable value.
  assert_eq(run("$e = { call($x) = $x * 3 }; &f = $e; f(4)"), "=> 12")
  assert_eq(
    run("$e = { call($x) = $x * 3 }; $g = { &call = $e }; &h = $g; h(4)"),
    "=> 12",
  )
  // Aliasing keeps the function, and calls still work; a function has no
  // equality to compare and no label to show.
  assert_eq(
    run("double($x) = $x * 2; &d2 = &double; @{d2(3), &d2 == &double}"),
    "=> @{6, false}",
  )
  assert_eq(
    run("double($x) = $x * 2; &d2 = &double; @{&d2, &double}"),
    "=> @{<env>, <env>}",
  )
  // A bare name is always a call, so a value is handed over as `&f`.
  assert_eq(run("&t = { -> 2 }; t"), "=> 2")
  assert_eq(run("&t = { -> 2 }; &t"), "=> <env>")
  assert_eq(
    run("twice(&thunk) = thunk + thunk; &t = { -> 2 }; twice(&t)"),
    "=> 4",
  )
  assert_eq(run("f($a) = $a; f"), "=> nil")
  assert_eq(run("f($a, $b) = @{$a, $b}; f(1, 2)"), "=> @{1, 2}")
  // A call is a name, so a chosen function has to be given one first.
  assert_true(
    syntax_error_of("g($a) = $a; (if true then &g else &g)(1)").contains(
      "cannot call an expression",
    ),
  )
  // Builtins are function names too; read as a value, a builtin is wrapped
  // over the current subject and scope, so top-level `&map` is env-shaped.
  assert_eq(run("&map"), "=> <env>")
  // A plain call takes its subject from `self`; at the top level that is the
  // root environment, so a builtin that wants a vector reports the argument.
  assert_true(runtime_error_of("map").contains("expects 1 argument(s)"))
  // `&` starts a name and nothing else.
  assert_true(syntax_error_of("&(1 + 2)").contains("must start a name"))
  // A value and a function of the same name do not interfere.
  assert_eq(run("$x = 1; &x = { -> 2 }; @{x, $x}"), "=> @{2, 1}")
  // A function field is read with `&`; a bare name after a dot is a call.
  assert_eq(run("foo = { bar = 42 }; @{foo.bar, foo.&bar}"), "=> @{42, <env>}")
  // A call in tail position is a tail call.
  assert_eq(
    run("go($n) = if $n == 0 then 0 else go($n - 1); go(100000)"),
    "=> 0",
  )
}

///|
async test "augmented assignment rebinds a name" {
  assert_eq(run("$x = 1; $x += 2; $x"), "=> 3")
  assert_eq(run("$x = 10; $x -= 4; $x"), "=> 6")
  assert_eq(run("$x = 3; $x *= 4; $x"), "=> 12")
  assert_eq(run("$x = 12; $x /= 4; $x"), "=> 3")
  assert_eq(run("$x = 13; $x %= 5; $x"), "=> 3")
  // `+` is also the string and vector operator, so the sugar follows it.
  assert_eq(run("$s = \"a\"; $s += \"b\"; $s"), "=> ab")
  assert_eq(run("$xs = @{1}; $xs += @{2}; $xs"), "=> @{1, 2}")
}

///|
async test "augmented assignment is sugar, not mutation" {
  // The value is one expression, so the operator keeps its precedence.
  assert_eq(run("$n = 2; $n *= 1 + 2; $n"), "=> 6")
  assert_eq(run("$n = 1; $n += 2 * 3; $n"), "=> 7")
  // A block rebinds its own `$x` and leaves the outer one alone.
  assert_eq(run("$x = 1; { $x += 1; $x }; $x"), "=> 1")
  assert_eq(run("{ $x = 1; $x += 1; $x }"), "=> 2")
  assert_eq(run("bump($n) = { $n += 1; $n }; bump(1)"), "=> 2")
  // A list element may read a name the statement itself does not bind.
  assert_eq(run("$b = 1; $a = 2, $b += 10; @{$a, $b}"), "=> @{2, 11}")
  // The sugar reads the missing name as nil, and `nil + 1` is a type error.
  assert_true(
    runtime_error_of("$x += 1").contains(
      "`+` expects two numbers, two strings, or two vectors, got nil and number",
    ),
  )
  // A later element wins when the same name is bound twice, augmented or not, and
  // the sugar still reads the name the statement started with.
  assert_eq(run("$x = 5; $x = 0, $x += 1; $x"), "=> 6")
  // A field is written as a path, and every value is immutable.
  assert_eq(run("$point = { $x = 1 }; $point.$x += 1; $point.$x"), "=> 2")
  assert_true(syntax_error_of("1 += 2").contains("takes a name"))
}

///|
async test "a dot block can be a lambda" {
  assert_eq(run("$e = { $x = 10 }; &g = $e.{ $y -> $x + $y }; g(5)"), "=> 15")
  assert_eq(
    run("$e = { $x = 10 }; &g = $e.{ $y -> self.$x + $y }; g(5)"),
    "=> 15",
  )
  assert_eq(
    run("$e = { $x = 10 }; $f = $e.{ $y -> $x + $y }; @{$f.$x, $f.type}"),
    "=> @{10, env}",
  )
  assert_eq(run("&g = 1.{ $x -> $x + 1 }; g(2)"), "=> 3")
}

///|
async test "a dot binding rebinds a name" {
  assert_eq(run("$xs = @{1}; $xs .= push(2); $xs"), "=> @{1, 2}")
  assert_eq(run("$xs = @{1, 2, 3}; $xs .= rev; $xs"), "=> @{3, 2, 1}")
  // The tail is one dot form, and a chain continues from it.
  assert_eq(run("$xs = @{1, 2, 3}; $xs .= take(2).rev; $xs"), "=> @{2, 1}")
  // A trailing block becomes the last argument, as it does after a dot.
  assert_eq(
    run("$xs = @{1, 2}; $xs .= map { $x -> $x * 2 }; $xs"),
    "=> @{2, 4}",
  )
  // A block tail runs in the receiver's scope and the env it builds is rebound.
  assert_eq(
    run("$e = { $x = 1 }; $e .= { $y = 2 }; @{$e.$x, $e.$y}"),
    "=> @{1, 2}",
  )
  // A field tail reads one field.
  assert_eq(run("$e = { $x = 1 }; $e .= $x; $e"), "=> 1")
}

///|
async test "a dot binding is sugar, not mutation" {
  // The name is read before it is bound, so the block's `$x` is its own.
  assert_eq(run("$x = 1; { $x .= str; $x }; $x"), "=> 1")
  assert_eq(run("{ $x = 1; $x .= str; $x }"), "=> 1")
  // A list element may read a name the statement itself does not bind.
  assert_eq(run("$b = 1; $a = 2, $b .= str; @{$a, $b}"), "=> @{2, 1}")
  // A missing receiver reads as nil and resolves to the current `self` (the
  // top-level env), so `rev` rejects it.
  assert_true(
    runtime_error_of("$x .= rev").contains(
      "`rev` expects a vector or string, got env",
    ),
  )
  // A later element wins when the same name is bound twice, dotted or not.
  assert_eq(run("$x = @{1}; $x = 0, $x .= rev; $x"), "=> @{1}")
  // A dot binding starts at a value name, `self` or a path, and `.=` needs a dot
  // tail after it.
  assert_true(syntax_error_of("1 .= rev").contains("takes a name"))
  assert_eq(run("&xs = @{1}; &xs .= push(2); &xs"), "=> @{1, 2}")
  assert_true(syntax_error_of("$x .= 1").contains("expected a name after `.=`"))
}

///|
async test "a zero-parameter definition wraps its body" {
  // `f = expr` binds a zero-parameter function whose body is `expr`. A lambda
  // literal is the current value with a call field, so at top level it has an
  // env payload.
  assert_eq(run("f = { $x -> $x }; f(1).type"), "=> env")
  assert_eq(run("f = { -> 2 }; f.type"), "=> env")
  // Binding the lambda itself names it, and the name calls it.
  assert_eq(run("&f = { $x -> $x }; f(1)"), "=> 1")
  assert_eq(run("f($x) = $x; f(1)"), "=> 1")
  // A block body is not a lambda, so this one is the plain value.
  assert_eq(run("f = { 1 }; f"), "=> 1")
}

///|
async test "the unary operators negate and invert" {
  assert_eq(run("@{-(-3), -3, -2 * -3}"), "=> @{3, -3, 6}")
  // Only `false` and `nil` are false, so inverting them and every other value
  // is the rule of `if` applied to one operand.
  assert_eq(
    run("@{!true, !false, !nil, !0, !\"\"}"),
    "=> @{false, true, true, false, false}",
  )
}

///|
async test "equality covers every pair of data values" {
  assert_eq(
    run(
      "@{nil == nil, nil != nil, true == true, true == 1, 1 == 1.0, \"a\" == \"a\", @{1, @{2}} == @{1, @{2}}, #{\"a\": 1} == #{\"a\": 1}, #{\"a\": 1} == #{\"b\": 1}}",
    ),
    "=> @{true, false, true, false, true, true, true, true, false}",
  )
}

///|
async test "type names every value the language has" {
  // A dot on nil resolves to the current `self`, so `nil.type` reads the type
  // of the current subject rather than a type of its own.
  assert_eq(run("nil.type"), "=> env")
  assert_eq(run("1.{ nil.type }"), "=> number")
  assert_eq(
    run(
      "f($x) = $x; @{true.type, { -> 1 }.type, {}.type, 1.type, &f.type, &map.type}",
    ),
    "=> @{bool, env, env, number, env, env}",
  )
}

///|
async test "comparison orders numbers and strings" {
  assert_eq(
    run(
      "@{1 < 2, 2 <= 2, 3 > 2, 3 >= 3, 1 >= 2, \"a\" < \"b\", \"b\" <= \"b\", \"c\" > \"b\", \"b\" >= \"b\"}",
    ),
    "=> @{true, true, true, true, false, true, true, true, true}",
  )
}

///|
async test "an operator names the types it cannot take" {
  assert_true(
    runtime_error_of("1 + true").contains(
      "`+` expects two numbers, two strings, or two vectors, got number and bool",
    ),
  )
  assert_true(
    runtime_error_of("1 - \"a\"").contains(
      "`-` expects two numbers, got number and string",
    ),
  )
  assert_true(
    runtime_error_of("1 < { $x = 1 }").contains(
      "`<` needs an env with a `&key` hook",
    ),
  )
  // A lambda and any escaped function — a builtin included — are values with a
  // scope and no `key`, so they answer the env rule.
  assert_true(
    runtime_error_of("1 < { $x -> $x }").contains(
      "`<` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("f($x) = $x; 1 < &f").contains(
      "`<` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("1 < &map").contains(
      "`<` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(runtime_error_of("1 % 0").contains("division by zero in `%`"))
}

///|
async test "a field read is one of an env's names" {
  // A field read hands back a name the env recorded; it binds nothing.
  assert_eq(run("$e = { $y = 1 }; $e.$y"), "=> 1")
  // `self` is the scope, so a dot block on an env reads its names through it
  // and the block itself is the environment.
  assert_eq(run("$e = { $y = 1 }; $e.{ self }.$y"), "=> 1")
  // An env records the names in scope when it is built.
  assert_eq(run("$x = 1; $e = {}; $e.$x"), "=> 1")
  // Neither has it: a missing field reads as nil.
  assert_eq(run("$e = {}; $e.$nope"), "=> nil")
  // Any value heads a frame, so a read on a number is legal and finds the name
  // nowhere: `42` brings the builtins and no table of its own, so it reads nil.
  assert_eq(run("42.$x"), "=> nil")
  assert_eq(run("42.{ self }"), "=> 42")
}

///|
async test "a body ends in a tail call whatever it ends in" {
  // A body whose last statement is a binding is the env it built.
  assert_eq(run("f = { $a = 1, $b = 2 }; f"), "=> <env>")
  // The statements before the last one run first.
  assert_eq(run("f = { println(\"a\"); println(\"b\"); 3 }; f"), "a\nb\n=> 3")
  // An `if` without `else` answers nil when it is not taken.
  assert_eq(run("f($x) = if $x then 1; @{f(true), f(false)}"), "=> @{1, nil}")
  // `&&` and `||` hand back an operand, in tail position too.
  assert_eq(run("f($x) = $x && 2; @{f(nil), f(1)}"), "=> @{nil, 2}")
  assert_eq(run("f($x) = $x || 2; @{f(nil), f(1)}"), "=> @{2, 1}")
  assert_eq(run("f = $nope; f"), "=> nil")
}

///|
async test "a function parameter takes the function form" {
  // A `&g` parameter is called by name, a `$x` one is a value.
  assert_eq(run("&f = { &g -> g(2) }; f({ $x -> $x + 1 })"), "=> 3")
}

///|
async test "a named argument takes a lambda, not a definition" {
  assert_eq(run("use(&inc) = inc(3); use(&inc = { $x -> $x + 1 })"), "=> 4")
  assert_eq(run("use(&g) = g(1); use(&g = { -> 2 })"), "=> 2")
  assert_true(
    syntax_error_of("use(&inc) = inc(3); use(inc($x) = $x + 1)").contains(
      "`=` in an argument list takes a `$` or `&` name",
    ),
  )
}

///|
async test "a method call binds the receiver beside named arguments" {
  assert_eq(
    run("$e = { f($a) = @{self.type, $a} }; $e.f($a = 2)"),
    "=> @{env, 2}",
  )
}

///|
async test "a host asks whether a result is nil" {
  let interpreter = @frost.Interpreter::new()
  assert_true(interpreter.eval_async("nil").is_nil())
  assert_false(interpreter.eval_async("0").is_nil())
}

///|
/// Evaluate `source` and return the error it raises.
async fn raised_error(source : String) -> @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  ignore(interpreter.eval_async(source) catch { error => return error })
  fail("expected an error, got a value")
}

///|
async test "an error knows whether more input could finish it" {
  assert_true(raised_error("(1 + 2").is_incomplete())
  assert_false(raised_error("$x = ;").is_incomplete())
  // `Show` prints the one line message the CLI reports.
  assert_true("\{raised_error("(1 + 2")}".has_prefix("incomplete input: "))
  assert_true(
    "\{raised_error("$x = ;")}".has_prefix("syntax error: line 1, column 6:"),
  )
}

///|
async test "an error renders against a source that has no such line" {
  // A host may hold a text other than the one that failed; when the line the
  // error points at is not in it, the message stands alone.
  let error = raised_error("1;\n$x = ;")
  assert_eq(
    error.render("1;"),
    "syntax error: line 2, column 6: expected an expression, found `;`",
  )
  // The source it did fail against still gets the quoted line.
  assert_true(error.render("1;\n$x = ;").contains("  2 | $x = ;"))
}

///|
async test "a tab in the source line is copied into the caret line" {
  let rendered = rendered_error("\t1 / 0")
  let lines = rendered.split("\n").collect()
  assert_eq(lines[0].to_owned(), "runtime error: line 1: division by zero")
  assert_eq(lines[1].to_owned(), "  1 | \t1 / 0")
  // The tab stays a tab so the caret lines up in a terminal, and every other
  // character before the failure becomes a space.
  assert_eq(lines[2].to_owned(), "    | \t  ^")
}

///|
async test "an env receiver reports a missing method as a nil call" {
  assert_eq(run("$e = {}; $e.$nope"), "=> nil")
  assert_true(
    runtime_error_of("$e = {}; $e.nope(1)").contains(
      "cannot call a value of type nil",
    ),
  )
  // An ambient name is reached only with `^`.
  assert_true(
    runtime_error_of("$e = {}; &nope = { -> 7 }; $e.nope").contains(
      "cannot call a value of type nil",
    ),
  )
  assert_eq(run("$e = {}; &nope = { -> 7 }; $e.{ ^nope }"), "=> 7")
}

///|
async test "an `&` name takes the same binding forms as `$`" {
  assert_eq(run("&x = 42; &x += 1; &x"), "=> 43")
  assert_eq(run("&x = @{1}; &x .= push(2); &x"), "=> @{1, 2}")
  assert_eq(run("&x = 1; &x .= str; &x"), "=> 1")
  assert_eq(run("&e = {}; &e.f($x) = $x * 2; &e.f(3)"), "=> 6")
  assert_eq(run("&e = { &f = 1 }; &e.&f += 2; &e.&f"), "=> 3")
  assert_eq(run("&b = 5; $a = 2, &b += 1; @{$a, &b}"), "=> @{2, 6}")
}

///|
async test "a binding list can hold a function name" {
  assert_eq(run("$a = 2, &inc = { $x -> $x + 1 }; @{$a, inc(1)}"), "=> @{2, 2}")
}

///|
async test "a trailing block attaches to a call, not to a name read" {
  // A bare identifier is a call, so `f { ... }` appends the block to it.
  assert_eq(run("&f = { &g -> g(1) }; f { 20 }"), "=> 20")
  // A dot call takes one too: the block is the last value the form evaluates.
  assert_eq(run("$e = { apply(&g) = g(1) }; $e.apply { 20 }"), "=> 20")
  // A name read is not a call, so it cannot head one.
  assert_true(
    syntax_error_of("$e = { apply(&g) = g(1) }; $e.&apply { 20 }").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(
    syntax_error_of("$f = { -> 1 }; $f { 2 }").contains(
      "expected `;` between statements",
    ),
  )
}

///|
async test "a string interpolates the expressions written after it" {
  assert_eq(run("\"n = \"(1 + 1)"), "=> n = 2")
  assert_eq(run("\"n = \"(1 + 1)\"!\""), "=> n = 2!")
  assert_eq(run("\"a\"(1)\"b\"(2)\"c\""), "=> a1b2c")
  // Adjacent literals concatenate, holes may follow each other, and layout
  // whitespace or comments between pieces never enter the string.
  assert_eq(run("\"a\" \"b\""), "=> ab")
  assert_eq(run("\"a\"(1)(2)\"b\""), "=> a12b")
  assert_eq(run("\"a\" \"\"(1) \"b\""), "=> a1b")
  assert_eq(run("\"a\"\n  \"b\""), "=> ab")
  assert_eq(run("\"a\\n\"\n  // joined pieces\n  \"b\"(1) \"c\""), "=> a\nb1c")
  assert_eq(run("\"a\\r\\n\" \"b\".length"), "=> 4")
  // An empty first or last piece of text is allowed, and a literal may end
  // with a hole.
  assert_eq(run("\"\"(1)"), "=> 1")
  assert_eq(run("\"x\"(1)"), "=> x1")
}

///|
async test "an interpolation writes a value the way str does" {
  // A string is its own text and a collection its notation, as `println`
  // writes them.
  assert_eq(run("\"say \"(\"hi\")"), "=> say hi")
  assert_eq(run("\"x = \"(@{1, 2})"), "=> x = @{1, 2}")
  assert_eq(run("\"[\"(nil)\",\"(true)\"]\""), "=> [nil,true]")
  assert_eq(run("\"e = \"({})"), "=> e = <env>")
  assert_eq(run("\"f = \"({ -> 1 })"), "=> f = <env>")
  // Which is the same text `str` gives for the same value.
  assert_eq(run("m($x) = \"<\"($x)\">\"; m(1)"), "=> <1>")
}

///|
async test "a hole is an expression with the call site in scope" {
  // A block can bind names for the hole.
  assert_eq(run("\"total: \"({ $n = 3; $n * 2 })"), "=> total: 6")
  // Dynamic scope: the hole sees the caller's names.
  assert_eq(run("f($x) = \"x = \"($x); f(2)"), "=> x = 2")
  // Holes evaluate left to right, once each.
  assert_eq(
    run("tick = { println(\"tick\"); 1 }; \"a\"(tick)\"b\"(tick)"),
    "tick\ntick\n=> a1b1",
  )
  // The literal is one primary, so a method call applies to all of it.
  assert_eq(run("\"a\"(1).length"), "=> 2")
  // Escapes still belong to the text, not to the hole.
  assert_eq(run("\"a\\n\"(1)"), "=> a\n1")
}

///|
async test "an interpolation reports what it is missing" {
  assert_true(syntax_error_of("\"a\"()").contains("expected an expression"))
  assert_true(
    incomplete_of("\"a\"(1").contains("`)` after an interpolated expression"),
  )
  // A parenthesized expression is not a string literal, so it cannot start a
  // string expression.
  assert_true(
    syntax_error_of("(\"a\")(1)").contains("cannot call an expression"),
  )
}

///|
async test "a builtin is in the program's table" {
  // The program's frame is the table the builtins live in, and a call extends
  // the caller's table, so a builtin is reachable at any depth.
  assert_eq(
    run("f($n) = if $n == 0 then println(\"done\") else f($n - 1); f(5)"),
    "done\n=> nil",
  )
  // An env value is the table its block ran in, builtins included: a builtin
  // rebound after the snapshot is not the one the snapshot holds.
  assert_eq(run("$e = {}; $e.println(\"hi\")"), "hi\n=> nil")
  assert_eq(
    run("$e = {}; &println = { $x -> 0 }; $e.println(\"hi\")"),
    "hi\n=> nil",
  )
}

///|
async test "a bracket reads the subject" {
  assert_eq(run("@{1, 2, 3}.length"), "=> 3")
  assert_eq(run("@{1, 2, 3}.[1]"), "=> 2")
  assert_eq(run("$xs = @{1, 2, 3}; $xs.[5]"), "=> nil")
  assert_eq(run("$m = #{\"a\": 1}; $m.[\"a\"]"), "=> 1")
  // A dot block sets the subject, so a bare bracket reads it.
  assert_eq(run("$xs = @{1, 2, 3}; $xs.{[0] + [2]}"), "=> 4")
  // The bracket is a get call, so a method of the receiver answers it, and a
  // dot call chains from it.
  assert_eq(run("$e = { &get = { $i -> 42 } }; $e.[0]"), "=> 42")
  assert_eq(run("@{1, 2, 3}.[1].str"), "=> 2")
}

///|
async test "a bracket needs a subject and a vector is `@{...}`" {
  // At the top level the subject is the root environment.
  assert_true(runtime_error_of("[0]").contains("`get` expects"))
  // Brackets read one element, so a list of them and an index after a value
  // are plain syntax errors.
  assert_true(syntax_error_of("[1, 2]").contains("expected `]` after an index"))
  assert_true(
    syntax_error_of("[]").contains("expected an expression, found `]`"),
  )
  assert_true(
    syntax_error_of("$xs = @{1}; $xs[0]").contains(
      "expected `;` between statements",
    ),
  )
  assert_true(syntax_error_of("@").contains("expected `@{` to start a vector"))
}

///|
async test "self is the subject a dot set" {
  // A dot hands the receiver to the body as `self`, and the body reads it
  // wherever a value belongs.
  assert_eq(run("2.{ self }"), "=> 2")
  assert_eq(run("@{\"a\"}.{ self }"), "=> @{a}")
  assert_eq(run("1.{ add($b) = self + $b; add(2) }"), "=> 3")
  // `self` is a keyword: no name, parameter or argument can take it.
  assert_true(
    syntax_error_of("$self").contains("`$self` is not a name any more"),
  )
  assert_true(syntax_error_of("&self").contains("not a name any more"))
  assert_true(
    syntax_error_of("f(self) = 1").contains("function parameters are names"),
  )
  assert_true(
    syntax_error_of("{ self -> 1 }").contains("expected a lambda parameter"),
  )
  assert_true(
    syntax_error_of("$e = {}; $e.self").contains("expected a name after `.`"),
  )
  assert_true(
    syntax_error_of("use($n) = $n; use(self = 1)").contains(
      "`=` in an argument list",
    ),
  )
}

///|
async test "self writes the subject and the table it brings" {
  assert_eq(run("self = 3; self"), "=> 3")
  assert_eq(run("self = @{1, 2}; self.length"), "=> 2")
  // The augmented and dotted forms are the same sugar they are for a name.
  assert_eq(run("self = 1; self += 1; self"), "=> 2")
  assert_eq(run("self = @{1, 2}; self .= rev; self"), "=> @{2, 1}")
  // A frame whose subject is an env answers the environment it has built, so
  // the names it can see are readable through `self` — the top level's own
  // bindings included.
  assert_eq(run("$a = 1; $b = 2; @{self.$a, self.$b}"), "=> @{1, 2}")
  assert_eq(run("self.type"), "=> env")
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2; self.$y }"), "=> 2")
  // Every value in a list is evaluated before the subject changes, so a name
  // beside `self` still reads the old subject.
  assert_eq(
    run("$e = { $x = 1 }; $e.{ $a = self.$x, self = { $y = 2 }; ^$a }"),
    "=> 1",
  )
  // A name may appear twice in one statement: the elements are applied in the
  // order they were written, so the last one wins.
  assert_eq(run("$x = 1, $x = 2; $x"), "=> 2")
  assert_eq(run("self = 1, $a = 2; self + $a"), "=> 3")
  assert_eq(run("self = 1, self = 2; self"), "=> 2")
  // A subject a top-level binding set survives into the next input, the way the
  // rest of the program's frame does.
  let interpreter = @frost.Interpreter::new()
  ignore(interpreter.eval_async("self = @{1, 2}"))
  assert_eq(interpreter.eval_async("self.length").display(), "2")
}

///|
async test "an index entry updates the subject" {
  // `[i] = value` is `self = set(i, value)`, applied when it is reached, so a
  // block on a vector answers the vector it built.
  assert_eq(run("@{1, 2, 3}.{[0] = 9}"), "=> @{9, 2, 3}")
  assert_eq(run("#{\"a\": 1}.{[\"a\"] = 2}"), "=> #{a: 2}")
  // The entries of one statement compose, because each one sets the subject the
  // entry before it produced; their values were all read from the old subject, so
  // two of them swap.
  assert_eq(run("@{1, 2}.{[0] = 9, [1] = 8}"), "=> @{9, 8}")
  assert_eq(run("@{1, 2}.{[0] = [1], [1] = [0]}"), "=> @{2, 1}")
  // The last entry for a key wins, the way `set` does.
  assert_eq(run("@{1, 2}.{[0] = 9, [0] = 8}"), "=> @{8, 2}")
  // A block that binds only names is the environment it built, even on a value;
  // one that ends in an entry answers the vector it built.
  assert_eq(run("@{1, 2}.{$y = 1}.$y"), "=> 1")
  assert_eq(run("@{1, 2}.{[0] = 9}.length"), "=> 2")
  // Names and entries share one list and are applied in the order they were
  // written.
  assert_eq(run("@{1, 2}.{[0] = 9, $a = 1; $a}"), "=> 1")
  assert_eq(run("@{1, 2}.{$a = 1, [0] = 9; ^$a}"), "=> 1")
  assert_eq(run("@{1, 2}.{[0] = 9, $a = 1, [1] = 8}"), "=> @{9, 8}")
  // A bracket is still a read where a value belongs.
  assert_eq(run("@{1, 2}.{[0] + [1]}"), "=> 3")
  // Indexing goes through the ordinary names `&get` and `&set`, so an env can
  // answer both itself, and a definition of one is still a definition.
  assert_eq(run("$e = { get($i) = 42 }; $e.{[0]}"), "=> 42")
  assert_eq(run("$e = { set($i, $v) = @{9} }; $e.{[0] = 1}"), "=> @{9}")
  assert_eq(run("get($i) = 7; [0]"), "=> 7")
  // A frame on a value reads the builtin table for its subject's names, so an
  // outer binding does not replace one; a binding inside the frame does.
  assert_eq(run("@{1, 2}.{set($i, $v) = @{9}, [0] = 1}"), "=> @{9}")
  assert_eq(run("@{1, 2}.{[0] = 9, set($i, $v) = @{7}}"), "=> @{9, 2}")
  // The sugar forms reach an element too: `[i] += v` is `[i] = [i] + v` and
  // `[i] .= f` is `[i] = [i].f`, with the read taken from the old subject.
  assert_eq(run("@{1, 2}.{[0] += 10}"), "=> @{11, 2}")
  assert_eq(run("@{1, 2}.{[0] -= 1, [1] *= 3}"), "=> @{0, 6}")
  assert_eq(run("$m = #{\"a\": 1}; $m.{[\"a\"] += 1}"), "=> #{a: 2}")
  assert_eq(run("@{@{1}, @{2}}.{[0] .= push(9)}"), "=> @{@{1, 9}, @{2}}")
  // Every entry reads the old subject, so two `+=` on one key both start from the
  // element the statement began with and the last one wins.
  assert_eq(run("$xs = @{1, 2}; $xs.{[0] += 1, [0] += 1}"), "=> @{2, 2}")
  // The sugar writes the index once, so the expression is evaluated once.
  assert_eq(run("@{1, 2}.{[{ println(\"i\"); 0 }] += 1}"), "i\n=> @{2, 2}")
  // An entry inside the value of another one does not disturb the outer read.
  assert_eq(
    run("@{1, 2}.{[0] += { @{3}.{[0] += 1, [0] += 1}; 1 }}"),
    "=> @{2, 2}",
  )
  // A binding list inside an entry or its `&set` prepares its own slots, so it
  // does not replace the slots the entry list is still reading. The first entry
  // calls the local `set`; after its value subject switch the next entry sees
  // the builtin `set` through the rebuilt frame.
  assert_eq(run("@{1, 2}.{[{ $a = 0, $b = 0; 0 }] += 1}"), "=> @{2, 2}")
  assert_eq(
    run("@{0}.{set($i, $v) = { $a = 1, $b = 2; @{$v, $i} }, [0] = 9, [1] = 8}"),
    "=> @{9, 8}",
  )
  assert_true(runtime_error_of("@{1}.{[0] += \"x\"}").contains("`+` expects"))
  assert_true(runtime_error_of("@{1}.{[0] /= 0}").contains("division by zero"))
}

///|
async test "a block answers the value with its extended scope" {
  // On an env: the scope the block built, so its names come along.
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2 }.$y"), "=> 2")
  assert_eq(run("$e = { $x = 1 }; $e.{}.$x"), "=> 1")
  assert_eq(run("$e = { $x = 1 }; $e.{}.type"), "=> env")
  // On a value: the payload is preserved and only its scope grows, so the
  // value keeps its type and `self` still reads the value.
  assert_eq(run("1.{ $y = 5 }.type"), "=> number")
  assert_eq(run("1.{ $y = 5 }.$y"), "=> 5")
  assert_eq(run("1.{ $y = 5; self }"), "=> 1")
  // The empty block answers the value itself.
  assert_eq(run("1.{}.type"), "=> number")
  // A last statement that writes the subject answers the subject instead.
  assert_eq(run("@{1}.{[0] = 9}"), "=> @{9}")
  assert_eq(run("1.{ self = @{1} }"), "=> @{1}")
  // The tail-call path answers the same value with the subject's payload.
  assert_eq(run("f($xs) = $xs.{[0] = 9}; f(@{1, 2})"), "=> @{9, 2}")
  assert_eq(run("g($xs) = $xs.{$y = 1}; g(@{1, 2}).$y"), "=> 1")
  assert_eq(run("f($xs) = $xs.{}; f(@{1, 2}).type"), "=> vector")
  assert_eq(run("f($xs) = $xs.{$y = 1}; f(@{1, 2}).type"), "=> vector")
  assert_eq(run("f($xs) = $xs.{$y = 1}; f(@{1, 2}).length"), "=> 2")
  // A subject write answers the subject with the own names bound after it.
  assert_eq(
    run("$r = @{1, 2}.{[0] = 9, $a = 1}; @{$r.length, $r.$a}"),
    "=> @{2, 1}",
  )
  assert_eq(
    run("f($xs) = $xs.{$y = 1; self = nil}; @{f(@{1, 2}).type, f(@{1, 2}).$y}"),
    "=> @{vector, 1}",
  )
}

///|
async test "self = value opens the frame a dot would" {
  // The two spellings run the same frame: `{ pre; $e.{ body } }` and
  // `{ pre; self = $e; body }`.
  assert_eq(
    run("$e = { $x = 1 }; @{$e.{ $x = 2; $x }, { self = $e; $x = 2; $x }}"),
    "=> @{2, 2}",
  )
  assert_eq(run("$a = 1; @{3.{ ^$a }, { self = 3; ^$a }}"), "=> @{1, 1}")
  // A name bound before the switch belongs to the ambient: still read, but it no
  // longer shadows the subject's names.
  assert_eq(run("$e = { $x = 1 }; { $x = 2; self = $e; $x }"), "=> 1")
  // The value brings the builtin table, so a binding of a builtin name gives way
  // exactly as it would inside `value.{ ... }`.
  assert_eq(run("map($f) = \"user\"; map { $x -> $x }"), "=> user")
  assert_eq(
    run("map($f) = \"user\"; self = @{1, 2}; map { $x -> $x }"),
    "=> @{1, 2}",
  )
  assert_eq(run("$a = 1; self = 3; @{self, ^$a}"), "=> @{3, 1}")
}

///|
async test "binding an env to self restores the environment it recorded" {
  // A snapshot is a block that ended in a binding, and binding it to `self` puts
  // its names in front again.
  assert_eq(
    run("$value = 42; $s = {}; $value = 10; println($value); self = $s; $value"),
    "10\n=> 42",
  )
  // What the frame had bound is one layer down, so the env can be restored again
  // and a name it does not bring is untouched.
  assert_eq(
    run(
      "$value = 42; $s = {}; $value = 10; self = $s; self = ^$s; @{$value, ^$s.type}",
    ),
    "=> @{42, env}",
  )
  assert_eq(
    run("$xs = @{1}; $s = {}; $a = 3; self = $s; @{^$a, $xs.type}"),
    "=> @{3, vector}",
  )
  // A parameter is a name of the call's own frame, so a function can restore an
  // env it was handed.
  assert_eq(
    run("restore($s) = { self = $s; self.$a }; $a = 1; $s = {}; restore($s)"),
    "=> 1",
  )
  // A binding made after the restore shadows the env again.
  assert_eq(
    run("$value = 42; $s = {}; self = $s; $value = 10; $value"),
    "=> 10",
  )
}

///|
async test "a labelled list writes a record of the text and the value" {
  assert_eq(run("?{1 + 1}"), "=> {1 + 1 = 2}")
  assert_eq(run("$x = 1; $y = \"hi\"; ?{$x, $y}"), "=> {$x = 1, $y = hi}")
  // The label is the source text, so a call keeps its arguments and a block keeps
  // its statements.
  assert_eq(run("f($x, $y) = $x + $y; ?{f(1, 2)}"), "=> {f(1, 2) = 3}")
  assert_eq(run("?{{ $a = 1; $a }}"), "=> {{ $a = 1; $a } = 1}")
  // A run of whitespace, a newline included, reads as one space.
  assert_eq(run("$x = 1; ?{\n  $x + 1\n}"), "=> {$x + 1 = 2}")
  // It is an ordinary string, so it composes, and the empty list is `{}`.
  assert_eq(run("println(?{2 * 3})"), "{2 * 3 = 6}\n=> nil")
  assert_eq(run("?{1} + \"!\""), "=> {1 = 1}!")
  assert_eq(run("?{}"), "=> {}")
  // The brackets take a comma-separated list, so a trailing comma is allowed and
  // two expressions need one.
  assert_eq(run("?{1,}"), "=> {1 = 1}")
  assert_true(
    syntax_error_of("?{1 2}").contains("expected `,` or `}` in a labelled list"),
  )
}

///|
async test "a path writes a field under a value" {
  // `$e.$x = v` is `$e = set_field($e, $x, v)`: the env is copied, so nothing is
  // mutated and the base is rebound.
  assert_eq(run("$e = { $x = 1 }; $e.$x = 2; $e.$x"), "=> 2")
  assert_eq(run("$e = {}; $e.$x = 1; $e.$x"), "=> 1")
  assert_eq(
    run("$e = { $x = 1 }; $f = $e; $e.$x = 2; @{$f.$x, $e.$x}"),
    "=> @{1, 2}",
  )
  // Several steps reach through fields and indexes.
  assert_eq(
    run("$e = { $xs = @{1, 2} }; $e.$xs.[0] = 9; @{$e.$xs, $e.$xs.[1]}"),
    "=> @{@{9, 2}, 2}",
  )
  assert_eq(run("$e = { $a = { $b = 1 } }; $e.$a.$b = 2; $e.$a.$b"), "=> 2")
  // A path starts at a name (`$e` or `&e`), `self` or a leading index; a call
  // is not a base.
  assert_eq(run("&e = {}; &e.$x = 1; &e.$x"), "=> 1")
  assert_eq(run("&e = { $x = 1 }; &e.$x += 1; &e.$x"), "=> 2")
  assert_true(syntax_error_of("f(1).$x = 1").contains("a definition is"))
  // A write under a dot builds the environment the block answers whatever the
  // receiver is; a missing level reads as nil, which resolves to `self`.
  assert_eq(run("$e = 1; $e.$x = 2; $e.$x"), "=> 2")
  assert_eq(run("$e = {}; $e.$a.$b = 1; $e.$a.$b"), "=> 1")
  assert_eq(run("$e = {}; $e.$a.$b = 1; $e.$a.type"), "=> env")
  assert_true(
    runtime_error_of("$e = {}; $e.$x += 1").contains(
      "`+` expects two numbers, two strings, or two vectors, got nil and number",
    ),
  )
  assert_eq(run("$e.$x = 1; $e.$x"), "=> 1")
}

///|
async test "a path takes the sugar forms" {
  assert_eq(run("$e = { $x = 1 }; $e.$x += 10; $e.$x"), "=> 11")
  assert_eq(
    run("$e = { $xs = @{1, 2} }; $e.$xs.[1] *= 3; $e.$xs"),
    "=> @{1, 6}",
  )
  assert_eq(run("$e = { $x = @{1} }; $e.$x .= push(2); $e.$x"), "=> @{1, 2}")
  assert_eq(run("$e = { $x = 1 }; $e.$x .= { $y = 2 }; $e.$x.$y"), "=> 2")
  assert_eq(
    run("$e = { $xs = @{@{1}, @{2}} }; $e.$xs.[0] .= push(9); $e.$xs"),
    "=> @{@{1, 9}, @{2}}",
  )
  // The path is read once while the value is evaluated, so an index expression
  // with a side effect runs once and answers both the read and the write.
  assert_eq(
    run("$xs = @{1, 2}; $xs.[{ println(\"i\"); 0 }] += 1; $xs"),
    "i\n=> @{2, 2}",
  )
  assert_eq(
    run("$xs = @{1, 2}; $xs.[{ println(\"i\"); 1 }] = 9; $xs"),
    "i\n=> @{1, 9}",
  )
  // A path write inside the value of another one leaves the outer read alone.
  assert_eq(
    run("$p = @{1}; $q = @{10}; $p.[{ $q.[0] += 1; 0 }] += 2; @{$p, $q}"),
    "=> @{@{3}, @{10}}",
  )
  // Two sugar writes to one place in one statement both read the value the
  // statement started with, so the last one wins, the index-entry rule.
  assert_eq(run("$e = { $x = 1 }; $e.$x += 1, $e.$x += 1; $e.$x"), "=> 2")
  assert_true(
    runtime_error_of("$e = { $x = 0 }; $e.$x /= 0").contains("division by zero"),
  )
}

///|
async test "a path writes vectors, maps and function fields" {
  assert_eq(run("$xs = @{1, 2}; $xs.[0] = 9; $xs"), "=> @{9, 2}")
  assert_eq(run("$xs = @{@{1}}; $xs.[0].[0] = 5; $xs"), "=> @{@{5}}")
  assert_eq(run("$m = #{\"a\": 1}; $m.[\"a\"] = 2; $m"), "=> #{a: 2}")
  // A new key is an insert, the way `set` works on a map.
  assert_eq(run("$m = #{}; $m.[\"a\"] = 1; $m"), "=> #{a: 1}")
  assert_eq(run("$xs = @{1}; $xs.[0] = @{2}; $xs"), "=> @{@{2}}")
  // A function field holds any value; the dot form of a definition writes a
  // function, while a lambda literal writes an env with a call field.
  assert_eq(run("$e = {}; $e.f = 1; $e.f"), "=> 1")
  assert_eq(run("$e = {}; $e.f($x) = $x * 2; $e.f(3)"), "=> 6")
  assert_eq(run("$e = {}; $e.f = 42; $e.f"), "=> 42")
  assert_eq(run("$e = {}; $e.$f = { -> 2 }; $e.$f.type"), "=> env")
  assert_eq(run("$e = {}; $e.&f = 1; $e.&f"), "=> 1")
  // `&` fields take the same sugar forms as `$` fields.
  assert_eq(run("$e = { &f = 1 }; $e.&f += 1; $e.&f"), "=> 2")
  assert_eq(run("$e = { &f = @{1} }; $e.&f .= push(2); $e.&f"), "=> @{1, 2}")
  assert_true(
    syntax_error_of("$e = {}; $e.f($x) += 1").contains(
      "cannot write a definition",
    ),
  )
  // An index under a path goes through the receiver's own `get` and `set`, the
  // way `$e.get(i)` does.
  assert_eq(
    run("$e = { get($i) = 42, set($i, $v) = 7 }; $e.[0] += 1; $e"),
    "=> 7",
  )
  assert_eq(run("$e = { get($i) = 42 }; $e.[0]"), "=> 42")
}

///|
async test "a path under self writes the subject" {
  // `self.$x = v` is `self = set_field(self, $x, v)`, so the block answers the
  // env it produced, the `self =` rule included.
  assert_eq(run("$e = { $x = 1 }; $e.{ self.$x = 2 }.$x"), "=> 2")
  assert_eq(run("$e = { $x = 1 }; $e.{ self.$x = 2; self.$x }"), "=> 2")
  assert_eq(run("@{1, 2}.{ self.[0] = 9 }"), "=> @{9, 2}")
  assert_eq(run("@{1, 2}.{ self.[0] += 10 }"), "=> @{11, 2}")
  // A leading bare index is one element of the subject, read and written the way
  // `[i]` and `[i] = v` are, so it is not a `self.` receiver.
  assert_eq(run("@{@{1, 2}, @{3}}.{[0].[1] += 10}"), "=> @{@{1, 12}, @{3}}")
  assert_eq(run("@{@{@{1}}}.{[0].[0].[0] = 7}"), "=> @{@{@{7}}}")
  assert_eq(run("@{@{1, 2}}.{[0].[0] .= str}"), "=> @{@{1, 2}}")
  assert_eq(run("$rows = @{{ $x = 1 }}; $rows.{[0].$x = 2}.[0].$x"), "=> 2")
  // The element comes from the name `get`, and the store goes through the name
  // `set`, exactly as a bare `[i]` and an `[i] = v` entry do.
  assert_eq(
    run("$xs = { get($i) = @{7}, set($i, $v) = @{9} }; $xs.{[0].[0] += 1}"),
    "=> @{9}",
  )
  // A path under a value name binds that name, so the block answers its
  // environment, the way a name binding does.
  assert_eq(run("{ $e = {}; $e.$x = 1 }.$e.$x"), "=> 1")
  // A path write and a name share one list and are applied in order.
  assert_eq(
    run("$e = { $x = 1 }; $e.$x = 2, $a = 3; @{$e.$x, $a}"),
    "=> @{2, 3}",
  )
  // Every element reads its path in the frame the statement started in, while
  // the path write itself applies when the element's turn comes, against the
  // base it then reaches: two path writes to one base compose, the way two
  // `[i] = ...` entries do.
  assert_eq(run("$e = {}; $e.$x = 1, $e.$y = 2; @{$e.$x, $e.$y}"), "=> @{1, 2}")
  assert_eq(
    run(
      "$e = { $a = { $x = 1 } }; $e.$a.$x = 2, $e.$a.$y = 3; @{$e.$a.$x, $e.$a.$y}",
    ),
    "=> @{2, 3}",
  )
  assert_eq(run("$e = {}; $e.$a = {}, $e.$a.$x = 1; $e.$a.$x"), "=> 1")
  assert_eq(
    run(
      "swap($xs, $i, $j) = { $xs.[$i] = $xs.[$j], $xs.[$j] = $xs.[$i]; $xs }; swap(@{1, 2, 3}, 0, 2)",
    ),
    "=> @{3, 2, 1}",
  )
  assert_eq(
    run(
      "swap($xs, $i, $j) = $xs.{[^$i] = [^$j], [^$j] = [^$i]}; swap(@{1, 2, 3}, 0, 2)",
    ),
    "=> @{3, 2, 1}",
  )
  // An `op=` or `.=` read is part of the statement's values, so each update
  // reads the starting frame while its write still composes with earlier ones.
  assert_eq(
    run("$e = { $x = 1, $y = 10 }; $e.$x += 1, $e.$y += 10; @{$e.$x, $e.$y}"),
    "=> @{2, 20}",
  )
  assert_eq(
    run(
      "$e = { $x = @{1}, $y = @{2} }; $e.$x .= push(9), $e.$y .= push(8); @{$e.$x, $e.$y}",
    ),
    "=> @{@{1, 9}, @{2, 8}}",
  )
  // Subject and leading-index path writes apply in order too.
  assert_eq(
    run(
      "$e = { $x = 1 }; $r = $e.{ self.$x = 2, self.$y = 3 }; @{$r.$x, $r.$y}",
    ),
    "=> @{2, 3}",
  )
  assert_eq(
    run(
      "$xs = @{{ $x = 1 }}; $r = $xs.{[0].$x = 2, [0].$y = 3}; @{$r.[0].$x, $r.[0].$y}",
    ),
    "=> @{2, 3}",
  )
  assert_eq(
    run("$e = { $x = @{1} }; $e.$x .= push(2), $e.$x .= push(3); $e.$x"),
    "=> @{1, 3}",
  )
  assert_eq(run("$e = { $x = 1 }; $e.$x += 1, $e.$x *= 10; $e.$x"), "=> 10")
  assert_eq(
    run(
      "$e = { $x = { m($tag) = { println($tag); self } } }; $e.$x .= m(\"a\").m(\"b\"), $tag = \"c\"; $e.$x.type",
    ),
    "a\nb\n=> env",
  )
  assert_eq(
    run("$e = {}; $e.f($x) = $x + 1, $e.g($x) = $x * 2; @{$e.f(2), $e.g(3)}"),
    "=> @{3, 6}",
  )
  assert_eq(
    run(
      "$xs = @{@{1}, @{2}}; $r = $xs.{[0].[0] += 10, [1].[0] += 20}; @{$r.[0], $r.[1]}",
    ),
    "=> @{@{11}, @{22}}",
  )
  assert_eq(
    run(
      "$e = { $a = { $x = 1 } }; $e.$a.$x += 1, $e.$a.$y = 3; @{$e.$a.$x, $e.$a.$y}",
    ),
    "=> @{2, 3}",
  )
  assert_eq(
    run(
      "$e = { $a = { $x = @{1} } }; $e.$a.$x .= push(2), $e.$a.$y = 3; @{$e.$a.$x, $e.$a.$y}",
    ),
    "=> @{@{1, 2}, 3}",
  )
  assert_eq(
    run(
      "$e = { $x = 1 }; $r = $e.{ self.$x += 1, self.$y = 3 }; @{$r.$x, $r.$y}",
    ),
    "=> @{2, 3}",
  )
}

///|
async test "an env describes itself with its own str" {
  // A `str` field is called when the env is written: interpolation, `println`
  // and a collection entry all use it, with the env as `self` and its names in
  // scope, the way `$e.str` calls it.
  assert_eq(run("$e = { str = \"custom\" }; \"x = \"($e)"), "=> x = custom")
  assert_eq(run("$e = { str = \"custom\" }; println($e)"), "custom\n=> nil")
  assert_eq(run("$e = { str = \"custom\" }; @{$e}"), "=> @{custom}")
  assert_eq(run("$e = { str = \"custom\" }; ?{$e}"), "=> {$e = custom}")
  assert_eq(
    run("$e = { $x = 1; str = \"x = \"($x) }; \"y = \"($e)"),
    "=> y = x = 1",
  )
  // Without a `str` of its own an env is opaque, and the builtin every frame
  // carries is not mistaken for one.
  assert_eq(run("$e = { $x = 1 }; \"y = \"($e)"), "=> y = <env>")
  assert_eq(run("{}"), "=> <env>")
  // The answer has to be a string, and a `str` that renders the env it belongs
  // to stops at the depth limit instead of recursing forever.
  assert_true(
    runtime_error_of("$e = { str = 42 }; \"y = \"($e)").contains(
      "`&str` must answer a string",
    ),
  )
  assert_true(
    runtime_error_of("$e = { str = \"x = \"(self) }; \"y = \"($e)").contains(
      "renders too deeply",
    ),
  )
  // `fail` writes the env the same way.
  assert_eq(run("$e = { str = \"boom\" }; fail($e); why"), "=> boom")
}

///|
/// Evaluate `source` and answer the message of the error it raises, or an empty
/// text when it succeeds. The caller reads what the program printed from the
/// interpreter it passed in, which is what makes a write's evaluation order
/// observable.
async fn raised_message(
  interpreter : @frost.Interpreter,
  source : String,
) -> String {
  ignore(
    interpreter.eval_async(source) catch {
      error => return error.message()
    },
  )
  ""
}

///|
async test "a dot form evaluates its receiver, then its values, then its block" {
  // The receiver, then the arguments the form wrote, then the body, in the order
  // the source writes them.
  assert_eq(
    run("note($w) = { println($w); $w }; note(\"recv\").{ ^note(\"body\") }"),
    "recv\nbody\n=> body",
  )
  assert_eq(
    run("note($w) = { println($w); @{} }; note(\"recv\").concat(note(\"arg\"))"),
    "recv\narg\n=> @{}",
  )
  // A chain is one form per dot, so the values and the calls interleave.
  assert_eq(
    run(
      "a($v) = { println(\"a\"); $v }; b($v) = { println(\"b\"); $v }; $e = { m($x) = { println(\"m\"); ^$e } }; $e.m(a(1)).m(b(2))",
    ),
    "a\nm\nb\nm\n=> <env>",
  )
}

///|
async test "a dot frame reads only the receiver table; ambient needs ^" {
  // An ordinary value brings the builtins; an outer name is ambient, not a
  // normal lookup.
  assert_eq(run("$x = 1; 42.{ ^$x }"), "=> 1")
  assert_eq(run("$x = 1; 42.$x"), "=> nil")
  assert_eq(run("$x = 1; @{}.{ ^$x }"), "=> 1")
  assert_eq(run("$x = 1; @{}.$x"), "=> nil")
  assert_eq(run("$e = {}; $later = 3; $e.{ ^$later }"), "=> 3")
  assert_eq(run("$e = {}; $later = 3; $e.$later"), "=> nil")
}

///|
async test "a write under a dot evaluates its values before the levels it reads" {
  let interpreter = @frost.Interpreter::new()
  let message = raised_message(
    interpreter, "note($w) = { println($w); $w }; $e = {}; $e.$missing.[note(\"index\")] = note(\"value\")",
  )
  assert_eq(interpreter.take_output(), "index\nvalue\n")
  assert_true(message.contains("`set` expects a vector or map, got env"))
}

///|
async test "a dot tail evaluates its values beside the statement" {
  // `$e.$x .= concat($y)` evaluates `$y` in the statement frame, not in the block
  // the tail runs in, so the caller's `$y` answers.
  assert_eq(
    run("$y = 10; $e = { $x = @{}, $y = 2 }; $e.$x .= concat(@{$y}); $e.$x"),
    "=> @{10}",
  )
  assert_eq(
    run("$e = { $x = @{1} }; $e.$x .= concat(@{2}); $e.$x"),
    "=> @{1, 2}",
  )
  // Every value a chained tail writes is evaluated there too, in source order and
  // before the chain runs: a chain is one statement, not one frame per dot.
  assert_eq(
    run(
      "a($v) = { println(\"a\"); $v }; b($v) = { println(\"b\"); $v }; $e = { $x = { m($y) = { println(\"m\"); self } } }; $e.$x .= m(a(1)).m(b(2)); $e.$x.type",
    ),
    "a\nb\nm\nm\n=> env",
  )
  // A dot form written inside one of those values brings its own, so it neither
  // reads the statement's array nor is read by it.
  assert_eq(
    run("$e = { $x = @{1, 2} }; $e.$x .= concat(@{9}.take(1)); $e.$x"),
    "=> @{1, 2, 9}",
  )
}

///|
async test "a `>` statement prints the expression after it" {
  // `> expr` is `println $ expr`, so everything after the `>` is one expression,
  // and the statement answers what `println` answers: nil.
  assert_eq(run("> 1 + 2"), "3\n=> nil")
  assert_eq(run("$xs = @{1, 2}; > $xs"), "@{1, 2}\n=> nil")
  assert_eq(run("> { println(\"inner\"); 7 }"), "inner\n7\n=> nil")
  assert_eq(run("> 1; > 2"), "1\n2\n=> nil")
  // The rest of the expression, `$` included, is the argument.
  assert_eq(run("f($x) = $x * 2; > f $ 3"), "6\n=> nil")
  // It is a statement, so it runs wherever a statement does — a dot block too,
  // where the subject is the receiver.
  assert_eq(run("1.{ > self + 1 }"), "2\n=> nil")
  // It is a call of `&println` and nothing else, so a binding of that name wins.
  assert_eq(run("&println = { $x -> nil }; > 1"), "=> nil")
  // Outside a statement the token is still the comparison, and it cannot head an
  // argument.
  assert_eq(run("1 > 2"), "=> false")
  assert_true(
    syntax_error_of("f(> 1)").contains("expected an expression, found `>`"),
  )
}

///|
async test "a call takes the rest of the block as its last argument" {
  // `apply1` calls its callback once with its argument, `twice` calls it twice,
  // `never` not at all: the rest runs as often as the call runs it.
  let prelude = "apply1($x, &f) = f($x); twice(&f) = @{f(1), f(2)}; never(&f) = 0; "
  assert_eq(run(prelude + "$y <- apply1(41); $y + 1"), "=> 42")
  assert_eq(run(prelude + "$x <- twice; $x * 10"), "=> @{10, 20}")
  assert_eq(run(prelude + "$x <- never; 5"), "=> 0")
  // The statement answers what the call answers, and the rest is a scope of its
  // own, while free names still resolve in the frame it was written in.
  assert_eq(run(prelude + "$x <- apply1(41); 0"), "=> 0")
  assert_eq(run(prelude + "$n = 7; $y <- apply1(1); $y + $n"), "=> 8")
  // Several nest, each handing the rest to its own call, and a dot call takes the
  // rest the way a trailing block does.
  assert_eq(run(prelude + "$a <- apply1(1); $b <- apply1(2); $a + $b"), "=> 3")
  assert_eq(run("$xs = @{1, 2, 3}; $acc, $x <- $xs.fold(0); $acc + $x"), "=> 6")
  // `>` prints inside the call, once per call of the rest.
  assert_eq(run(prelude + "$x <- twice; > $x; 0"), "1\n2\n=> @{0, 0}")
}

///|
async test "a continuation takes a call, and `<-` is one token" {
  assert_true(
    syntax_error_of("$x <- 1;\n$x").contains("`<-` hands the rest of the block"),
  )
  assert_true(
    syntax_error_of("apply1($x, &f) = f($x);\n$y <- apply1(1) $y").contains(
      "expected `;` after the call",
    ),
  )
  // `$x <-1` reads as the continuation, not as `$x < -1`, which needs the space.
  assert_true(
    syntax_error_of("$x = 1;\n$x <-1").contains(
      "`<-` hands the rest of the block",
    ),
  )
  assert_eq(run("$x = 1; $x < -1"), "=> false")
}

///|
async test "the arrow may stand alone" {
  // `<- f(a); rest` is `f(a) { rest }`: the rest becomes a zero-argument lambda,
  // so it runs when the call runs it and `>` prints once per call.
  let prelude = "apply0(&thunk) = thunk; never(&f) = 0; twice(&f) = @{f(1), f(2)}; "
  assert_eq(run(prelude + "<- apply0; 41 + 1"), "=> 42")
  assert_eq(run(prelude + "<- never; 5"), "=> 0")
  assert_eq(run(prelude + "<- twice; > 0; 7"), "0\n0\n=> @{7, 7}")
  assert_eq(run("<- @{1, 2, 3}.fold(0); 7"), "=> 7")
  assert_true(
    syntax_error_of("<- 1;\n2").contains("`<-` hands the rest of the block"),
  )
}

///|
async test "an env answers the arithmetic operators with its own functions" {
  let points = "$p = { $x = 1; add($other) = @{self.$x + $other.$x} }; $q = { $x = 2 }; "
  // The env a `+` is written on carries `&add`, and `add` runs in a frame on it.
  assert_eq(run(points + "$p + $q"), "=> @{3}")
  // The left side is the receiver: `$q` brings no `add`, so the pair is the
  // mistake `+` reports even though `$p` has one.
  assert_true(
    runtime_error_of(points + "$q + $p").contains("`+` expects two numbers"),
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; $e + 1").contains("`+` expects"),
  )
  assert_true(runtime_error_of("1 + { $x = 1 }").contains("`+` expects"))
  // The callback reads the caller's names, and a `&add` bound in scope still does
  // not take `1 + 2` away from the operator's own pairs.
  assert_eq(run("$k = 10; $m = { add($other) = $k + $other }; $m + 1"), "=> 11")
  assert_eq(run("&add = { $a, $b -> 99 }; 1 + 2"), "=> 3")
  // `-`, `*`, `/` and `%` ask for `sub`, `mul`, `div` and `mod` the same way.
  let numbers = "$n = { $v = 6; add($o) = $v + $o; sub($o) = $v - $o; mul($o) = $v * $o; div($o) = $v / $o; mod($o) = $v % $o }; "
  assert_eq(
    run(numbers + "@{$n + 2, $n - 2, $n * 2, $n / 2, $n % 4}"),
    "=> @{8, 4, 12, 3, 2}",
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; $e - 1").contains(
      "`-` expects two numbers",
    ),
  )
  assert_true(
    runtime_error_of("$e = { $x = 1 }; $e % 2").contains(
      "`%` expects two numbers",
    ),
  )
  assert_eq(run("1 - 2"), "=> -1")

  assert_eq(run("@{1} + @{2}"), "=> @{1, 2}")
}

///|
async test "an env answers the orderings with its key" {
  let points = "$a = { $k = 2; key = $k }; $b = { $k = 3; key = $k }; "
  assert_eq(run(points + "$a < $b"), "=> true")
  assert_eq(run(points + "$b < $a"), "=> false")
  assert_eq(run(points + "$a <= $b"), "=> true")
  assert_eq(run(points + "$b > $a"), "=> true")
  // Both sides are read through their key, so an env and a plain value compare
  // either way round.
  assert_eq(
    run(points + "@{$a < 3, 1 < $a, 3 < $a}"),
    "=> @{true, true, false}",
  )
  // A key may be a string as well.
  assert_eq(run("$s = { $n = \"b\"; key = $n }; $s > \"a\""), "=> true")
  // The key runs in a frame on the env, so it reads the caller's names.
  assert_eq(run("$k = 5; $e = { key = $k }; $e < 6"), "=> true")
  // Two equal keys order both ways and compare equal, because `==` reads the
  // same key an ordering does.
  assert_eq(
    run(points + "$c = { $k = 2; key = $k }; @{$a <= $c && $c <= $a, $a == $c}"),
    "=> @{true, true}",
  )
  // Without a key the ordering says the env has none, and a key that returns
  // itself is reported rather than followed forever.
  assert_true(
    runtime_error_of("$e = { $x = 1 }; $e < 1").contains(
      "needs an env with a `&key` hook",
    ),
  )
  assert_true(
    runtime_error_of("$e = { key = self }; $e < 1").contains(
      "`&key` is nested too deeply",
    ),
  )
}

///|
async test "equality reads the key an env answers" {
  let points = "$a = { $k = 2; key = $k }; $b = { $k = 3; key = $k }; $c = { $k = 2; key = $k }; "
  // `==` and `!=` read both sides through `key`, the way the orderings do, so a
  // type's equality and its order cannot disagree.
  assert_eq(
    run(points + "@{$a == $b, $a == $c, $a != $c}"),
    "=> @{false, true, false}",
  )
  // A key is an ordinary value, so it compares with a plain number either way
  // round.
  assert_eq(
    run(points + "@{$a == 2, $a == 3, 2 == $a, $c == $a}"),
    "=> @{true, false, true, true}",
  )
  // `contains` asks the same equality of the elements, and vectors and maps
  // compare their contents through it.
  assert_eq(
    run(
      points +
      "@{@{$a} == @{$b}, @{$a} == @{$c}, @{$a}.contains($b), @{$a}.contains($c)}",
    ),
    "=> @{false, true, false, true}",
  )
  assert_eq(run(points + "#{\"x\": $a} == #{\"x\": $c}"), "=> true")
  assert_eq(run(points + "#{\"x\": $a} == #{\"x\": $b}"), "=> false")
  // An env with no key is not data, so it is never equal to anything, itself
  // included.
  assert_eq(
    run("$e = { $x = 1 }; @{$e == $e, $e == { $x = 1 }}"),
    "=> @{false, false}",
  )
  // Plain data keeps the structural rule.
  assert_eq(
    run(
      "@{1 == \"1\", @{1, 2} == @{1, 2}, @{1, 2} == @{1, 2, 3}, #{\"a\": 1} == #{\"a\": 1}}",
    ),
    "=> @{false, true, false, true}",
  )
  // A key may be a collection, so an env with one is equal to itself and to
  // another value with the same key.
  assert_eq(
    run("$e = { key = @{1, 2} }; @{$e == @{1, 2}, $e == @{2}, $e == $e}"),
    "=> @{true, false, true}",
  )
  // A key that returns itself is reported rather than followed forever.
  assert_true(
    runtime_error_of("$e = { key = self }; $e == 1").contains(
      "`&key` is nested too deeply",
    ),
  )
}

///|
async test "every data value has a place in the order" {
  // The order follows the type table: nil, booleans, numbers, strings, vectors,
  // maps. Values of different types compare by that rank instead of reporting a
  // pair the operator cannot use.
  assert_eq(
    run("@{nil < false, false < 0, 0 < \"\", \"\" < @{}, @{} < #{}}"),
    "=> @{true, true, true, true, true}",
  )
  // Vectors compare shortlex: the shorter one comes first whatever its
  // elements are, and equal lengths compare element by element.
  assert_eq(
    run(
      "@{@{} < @{1}, @{1, 2} < @{1, 3}, @{1, 2} < @{1, 2, 0}, @{2} < @{1, 9}, @{1, 2, 3} > @{2, 2}}",
    ),
    "=> @{true, true, true, true, true}",
  )
  // Strings compare the same way, by UTF-16 code unit.
  assert_eq(
    run("@{\"z\" < \"aa\", \"ab\" > \"b\", \"a\" < \"b\"}"),
    "=> @{true, true, true}",
  )
  // Maps compare shortlex too: fewer entries first, then entry by entry in key
  // order, key first and then value.
  assert_eq(
    run(
      "@{#{} < #{\"a\": 1}, #{\"a\": 1} < #{\"a\": 2}, #{\"a\": 2} < #{\"b\": 1}, #{\"a\": 1} < #{\"a\": 1, \"b\": 0}, #{\"z\": 9} < #{\"a\": 1, \"b\": 2}}",
    ),
    "=> @{true, true, true, true, true}",
  )
  // A key may be any data value, so a vector places an env in the order and
  // gives it an equality.
  assert_eq(
    run("$e = { key = @{1, 2} }; @{$e < @{1, 3}, $e == @{1, 2}, $e == @{2}}"),
    "=> @{true, true, false}",
  )
  // A key that is an env is read through its own key.
  assert_eq(
    run(
      "$b = { $k = 2; key = $k }; $a = { key = $b }; @{$a < 3, $a == 2, $a < $b}",
    ),
    "=> @{true, true, false}",
  )
  // A chain that reaches an env with no key has no order, a chain that returns
  // itself is reported, and a function has no place in the order at all.
  assert_true(
    runtime_error_of("$b = { $x = 1 }; $a = { key = $b }; $a < 1").contains(
      "needs an env with a `&key` hook",
    ),
  )
  assert_true(
    runtime_error_of("$e = { key = self }; $e < 1").contains(
      "`&key` is nested too deeply",
    ),
  )
  assert_true(
    runtime_error_of("$e = { key = &map }; $e < 1").contains(
      "`&key` is nested too deeply",
    ),
  )
  // NaN is not less than, greater than or equal to anything, so the ordering
  // reports it; `==` keeps IEEE equality, so NaN is still not equal to itself.
  assert_true(
    runtime_error_of("$n = 1e308 * 1e308 - 1e308 * 1e308; $n < 1").contains(
      "cannot compare NaN",
    ),
  )
  assert_eq(run("$n = 1e308 * 1e308 - 1e308 * 1e308; $n == $n"), "=> false")
}

///|
async test "an env answers a map key with its &str" {
  // An env used as a key answers with its own `&str`, so a later entry with
  // that text names the same key.
  assert_eq(
    run(
      "$e = { $x = 1; str = \"point-\"($x) }; $m = #{$e: 1}; @{$m.length, $m.keys, $m.get($e), $m.contains($e)}",
    ),
    "=> @{1, @{point-1}, 1, true}",
  )
  // Two envs whose `&str` agrees name one entry, the later winning.
  assert_eq(
    run(
      "$a = { str = \"same\" }; $b = { str = \"same\" }; $m = #{$a: 1, $b: 2}; @{$m.length, $m.values}",
    ),
    "=> @{1, @{2}}",
  )
  // A collection key is still its display text: a nested env is `<env>`.
  assert_eq(run("$e = { str = \"x\" }; #{@{$e}: 1}.keys"), "=> @{@{<env>}}")
  // A keyless env keys as the builtin `&str` renders it, so two of them name
  // one entry; a `&str` that answers something else is still reported.
  assert_eq(
    run("$a = { $x = 1 }; $b = { $y = 2 }; #{ $a: 1, $b: 2 }.keys"),
    "=> @{<env>}",
  )
  assert_true(
    runtime_error_of("$e = { str = 1 }; #{$e: 1}").contains(
      "`&str` must answer a string",
    ),
  )
}

///|
async test "flat `if?` and `if!` take the rest of the block as one branch" {
  // `if?` keeps then inline; the rest of the block is the else branch.
  assert_eq(run("if? true then { 1 }; 2"), "=> 1")
  assert_eq(run("if? false then { 1 }; 2"), "=> 2")
  // `if!` keeps else inline; the rest of the block is the then branch.
  assert_eq(run("if! true else { 1 }; 2"), "=> 2")
  assert_eq(run("if! false else { 1 }; 2"), "=> 1")
  // Both the inline and rest branches may hold several statements.
  assert_eq(run("if? false then { 0 }; $x = 2; $x + 1"), "=> 3")
  assert_eq(run("if! true else { 0 }; $x = 2; $x + 1"), "=> 3")
  assert_eq(run("if? true then { $x = 2; $x + 1 }; 0"), "=> 3")
  assert_eq(run("if! false else { $x = 2; $x + 1 }; 0"), "=> 3")
  // A branch may be one expression, and flat conditionals work in blocks.
  assert_eq(run("if? true then 1; 2"), "=> 1")
  assert_eq(run("{ $base = 1; if! false else { $base + 1 }; 0 }"), "=> 2")
  // Chaining puts the next flat conditional in the rest branch.
  assert_eq(run("if? false then { 1 }; if? true then { 2 }; 3"), "=> 2")
  assert_eq(run("if? false then { 1 }; if? false then { 2 }; 3"), "=> 3")
  // Ordinary if expressions stay expressions, and the flat form is statement-only.
  assert_eq(run("if false then 1 else 2"), "=> 2")
  assert_true(
    syntax_error_of("$x = 1 + if? true then 1; 2").contains("expected"),
  )
  assert_true(
    syntax_error_of("if? true then { 1 } 2").contains("`;` after `if?` header"),
  )
  // An omitted fallback answers nil, like a missing else branch.
  assert_eq(run("if? true then self; 2"), "=> <env>")
  assert_eq(run("if? false then self; 2"), "=> 2")
  assert_eq(run("if! true; 2"), "=> 2")
  assert_eq(run("if! false; 2"), "=> nil")
  assert_eq(run("1.{ if? true then self; 2 }"), "=> 1")
  assert_eq(run("1.{ if? false then self; 2 }"), "=> 2")
  assert_eq(run("1.{ if! true; 2 }"), "=> 2")
  assert_eq(run("1.{ if! false; 2 }"), "=> nil")
  assert_eq(run("if? true then self; 1 / 0"), "=> <env>")
  assert_eq(run("if! true; $x = 2; $x + 1"), "=> 3")
  assert_eq(run("if? false then self; $x = 2; $x + 1"), "=> 3")
  assert_true(
    syntax_error_of("if? true { 1 }; 2").contains("`then` after a condition"),
  )
}

///|
async test "a `<=` label takes the rest of the block as a loop body" {
  // `<= f(...); rest` is `f(...) => { rest }`.
  assert_eq(run("<= f($x = 1); $x + 1"), "=> 2")
  assert_eq(run("$x = 5; <= f($x); $x * 2"), "=> 10")
  assert_eq(run("<= f; 41 + 1"), "=> 42")
  assert_eq(run("<= f($x = (1 + 2)); $x"), "=> 3")
  assert_eq(
    run(
      "<= f($i = 3, $acc = 0); $acc += $i; if $i == 0 then $acc else f($i - 1)",
    ),
    "=> 6",
  )
  assert_eq(run("<= f($x = 2); $y = $x * 2; $y + 1"), "=> 5")
  // The rest of a block is the loop body, and an empty rest is an empty body.
  assert_eq(run("{ $base = 1; <= f($x = $base); $x + 1 }"), "=> 2")
  assert_eq(run("{ <= f($x = 1); }"), "=> <env>")
  assert_eq(run("<= f($x = 1); <= g($y = 2); $x + $y"), "=> 3")
  // `<=` still compares in expressions, and the label keeps the loop's errors.
  assert_eq(run("1 <= 2"), "=> true")
  assert_true(syntax_error_of("1 + <= f($x = 1); 2").contains("`<=`"))
  assert_true(syntax_error_of("<= f(10); 1").contains("names its parameters"))
  assert_true(
    syntax_error_of("<= 1; 2").contains("expected a loop name after `<=`"),
  )
}

///|
async test "a `=>` loop defines and calls at once" {
  // The parameters start from the values they were written with.
  assert_eq(run("f($x = 1) => $x + 1"), "=> 2")
  assert_eq(run("f($i = 10, $acc = 0) => $acc + $i"), "=> 10")
  // A bare name starts from the value that name has where the form stands, and a
  // form with no parameter list is a call that runs once.
  assert_eq(run("$x = 5; f($x) => $x * 2"), "=> 10")
  assert_eq(run("f => 41 + 1"), "=> 42")
  // Those values are read once, where the form stands.
  assert_eq(run("f($i = { println(\"start\"); 2 }) => $i"), "start\n=> 2")
  // The result is an ordinary value, so the form stands where a value goes,
  // including nil when the call answers nil.
  assert_eq(run("$res = f($x = 1) => $x + 1; $res"), "=> 2")
  assert_eq(run("f($x = 1) => nil"), "=> nil")
  assert_eq(run("@{f($x = 1) => nil}"), "=> @{nil}")
  // The name is bound inside the body only.
  assert_true(
    runtime_error_of("f($x = 1) => $x; f(2)").contains(
      "cannot call a value of type nil",
    ),
  )
  assert_true(syntax_error_of("f(10) => 1").contains("names its parameters"))
}

///|
async test "a `=>` loop carries the values a call leaves out" {
  // `f($i - 1)` sends a new `$i` and leaves `$acc` as it is.
  assert_eq(
    run(
      "f($i = 3, $acc = 0) => if $i == 0 then $acc else { $acc += $i; f($i - 1) }",
    ),
    "=> 6",
  )
  // A parameter may be rebound before a bare call, or named in the call.
  assert_eq(
    run("f($i = 3) => if $i == 0 then \"done\" else { $i -= 1; f }"),
    "=> done",
  )
  assert_eq(
    run("f($i = 3) => if $i == 0 then \"done\" else f($i = $i - 1)"),
    "=> done",
  )
  // A call that writes every argument is an ordinary call.
  assert_eq(
    run("f($i = 3, $acc = 0) => if $i == 0 then $acc else f($i - 1, $acc + 1)"),
    "=> 3",
  )
  // The tail call stays flat, so the loop is iterative.
  assert_eq(
    run("f($i = 100000) => if $i == 0 then \"done\" else f($i - 1)"),
    "=> done",
  )
}

///|
async test "print and a missing else answer nil" {
  // `print` and `println` write their argument and answer nil.
  assert_eq(run("print(\"a\")"), "a=> nil")
  assert_eq(run("@{1, 2}.{ [0] = 9; print(\"x\") }"), "x=> nil")
  assert_eq(run("@{1, 2}.{ [0] = 9; println(\"x\") }"), "x\n=> nil")
  assert_eq(run("1.{ print(\"x\") }"), "x=> nil")
  // An `if` whose condition chose no branch answers nil too.
  assert_eq(run("1.{ if false then 42 }"), "=> nil")
  assert_eq(run("@{1, 2}.{ [0] = 9; if false then 1 }"), "=> nil")
  assert_eq(run("f($x) = if $x then 1; @{f(true), f(false)}"), "=> @{1, nil}")
  // The nil a missing branch answers resolves to the current `self`, so a dot
  // on it reads the frame that wrote the dot.
  assert_eq(run("$y = 2; { if false then 3 }.$y"), "=> 2")
}

///|
async test "a binding can shadow a builtin in its frame" {
  // A frame on a value starts from the builtin table, but an inner binding can
  // still shadow one inside the frame; an outer binding does not change a dot.
  assert_eq(run("@{1, 2}.{ length($z) = 99; length(@{3}) }"), "=> 99")
  assert_eq(run("$e = {}; $e.{ length($z) = 99; length(@{3}) }"), "=> 99")
  assert_eq(run("length($z) = 99; length(@{3})"), "=> 99")
  assert_eq(run("length($z) = 99; @{1, 2}.length"), "=> 2")
  // A value name is in the other table and never collides with a builtin.
  assert_eq(run("@{1, 2}.{ $length = 99; $length }"), "=> 99")
}

///|
async test "self = self keeps readings but rebuilds the frame" {
  // Switching the subject to the same value rebuilds the frame: names bound
  // before it sink into the ambient, `^` still reads them, and they do not join
  // the environment a block answers.
  assert_eq(
    run("@{1, 2}.{ $y = 5; self = self; @{self.length, ^$y} }"),
    "=> @{2, 5}",
  )
  assert_eq(run("$x = 1; self = self; $x"), "=> 1")
  // In a value frame the subject stays the value; in an env frame a shadowing
  // definition survives as well.
  assert_eq(run("@{1, 2}.{ [0] = 9; self = self }"), "=> @{9, 2}")
  assert_eq(run("@{1, 2}.{ [0] = 9; self = self; [1] }"), "=> 2")
  assert_eq(
    run("$e = {}; $e.{ length($z) = 99; self = self; length(@{3}) }"),
    "=> 99",
  )
  assert_eq(run("@{1, 2}.{ $y = 1; self = self; $z = 2 }.$z"), "=> 2")
  // `self` is the value with the frame's names in its scope, so switching the
  // subject to `self` keeps those names on the value.
  assert_eq(run("@{1, 2}.{ $y = 1; self = self; $z = 2 }.$y"), "=> 1")
  assert_eq(run("@{1, 2}.{ $y = 1; self = self; {} }.$y"), "=> 1")
  assert_eq(
    run("$e = @{1, 2}.{ $y = 1; self = self; $z = 2 }; @{$e.$y, $e.$z}"),
    "=> @{1, 2}",
  )
}

///|
async test "a value-to-value subject switch rebuilds the frame" {
  // A switch to another value sinks the names bound so far into the ambient:
  // `^` reads them, normal lookup does not, and they no longer appear in the
  // environment the block answers.
  assert_eq(run("@{1, 2}.{ $y = 1; self = @{3}; ^$y }"), "=> 1")
  assert_eq(run("@{1, 2}.{ $y = 1; self = @{3}; $y }"), "=> nil")
  assert_eq(run("@{1, 2}.{ $y = 1; self = @{3}; $z = 2 }.$z"), "=> 2")
  assert_eq(run("@{1, 2}.{ $y = 1; self = @{3}; $z = 2 }.$y"), "=> nil")
  assert_eq(run("@{1, 2}.{ $y = 1; [0] = 9; ^$y }"), "=> 1")
  assert_eq(run("@{1, 2}.{ $y = 1; [0] = 9; $z = 2 }.$z"), "=> 2")
  assert_eq(run("@{1, 2}.{ $y = 1; [0] = 9; $z = 2 }.$y"), "=> nil")
  // A nested dot on a value is the same switch as `self =`.
  assert_eq(run("@{1, 2}.{ $y = 1; .@{3}.{ ^$y } }"), "=> 1")
  assert_eq(run("@{1, 2}.{ $y = 1; .@{3}.{ $z = 2 } }.$z"), "=> 2")
  assert_eq(run("@{1, 2}.{ $y = 1; .@{3}.{ $z = 2 } }.$y"), "=> nil")
  assert_eq(
    run(
      "$e = @{1, 2}.{ $y = 1; self = @{3}; $z = 2 }; $f = @{1, 2}.{ $y = 1; .@{3}.{ $z = 2 } }; @{$e.$z, $f.$z}",
    ),
    "=> @{2, 2}",
  )
  // The rebuild also restores the builtin table ahead of earlier own names, and
  // a closure made inside the new value frame does not capture names that sank
  // into the ambient.
  assert_eq(
    run("1.{ &map = { $f -> \"user\" }; @{1, 2}.map { $x -> $x * 2 } }"),
    "=> @{2, 4}",
  )
  assert_eq(run("&f = 1.{ $y = 10; 2.{ -> $y } }; f"), "=> nil")
  // A switch that involves an env rebuilds the frame too: the old names sink
  // into the ambient and do not join the environment a binding block answers.
  assert_eq(run("$e = { $x = 1 }; { $y = 2; self = $e; $z = 3 }.$y"), "=> nil")
  assert_eq(
    run("$e = { $x = 1 }; @{1, 2}.{ $y = 2; self = ^$e; $z = 3 }.$y"),
    "=> nil",
  )
}

///|
async test "an env-to-value subject switch rebuilds the frame" {
  // Switching from an env subject to a value brings the builtin table and
  // forgets the env's table; earlier own names sink into the ambient.
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2; self = 0; ^$y }"), "=> 2")
  assert_eq(run("$e = { $x = 1 }; $e.{ $x = 2; self = 0; ^$x }"), "=> 2")
  assert_eq(run("$e = { $x = 1 }; $e.{ self = 0; $x }"), "=> nil")
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2; self = 0; $z = 3 }.$z"), "=> 3")
  assert_eq(
    run("$e = { $x = 1 }; $e.{ $y = 2; self = 0; $z = 3 }.$y"),
    "=> nil",
  )
  // The same switch spelled as a dot on a value inside the env block.
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2; 0.{ ^$y } }"), "=> 2")
  assert_eq(run("$e = { $x = 1 }; $e.{ $y = 2; 0.{ $y } }"), "=> nil")
  assert_eq(run("$e = { $x = 1 }; $e.{ 0.{ $x } }"), "=> nil")
}

///|
async test "explicit .e threads values as the subject" {
  // An expression statement only evaluates for its value and effects; it does
  // not change the subject. A leading `.e` is sugar for `self = e` and threads
  // the value, so an env it answers updates the environment for what follows.
  assert_eq(run("{ $x = 1; .if true then { $x = 2 }; $x }"), "=> 2")
  assert_eq(run("{ $x = 1; .if true then { $x = 2 }; $x; $x }"), "=> 2")
  assert_eq(run("{ $x = 1; .if true then { $x = 2 }; $x; $z = 3 }.$x"), "=> 2")
  assert_eq(run("$x = 0; .{ $x = 1 }; $x"), "=> 1")
  assert_eq(run("$x = 1; .{ $x = 2 }; $x"), "=> 2")
  // A block that ends in an expression answers its value, not its environment.
  assert_eq(run("$x = 1; .{ $x = 2; $x }; ^$x"), "=> 1")
  // A block whose last statement answers nil (a missing branch or a print)
  // leaves `self = nil` with nothing to switch to.
  assert_eq(run("$x = 0; .{ $x += 1; if false then { $y += 1 } }; $x"), "=> 0")
  assert_eq(run("$x = 0; .{ $x += 1; println(\"hi\") }; $x"), "hi\n=> 0")
  // Plain expression statements do not change the subject: neither a branch nor
  // a nested block threads its environment unless written with `.e`.
  assert_eq(run("$x = 0; { $x = 1 }; $x"), "=> 0")
  assert_eq(run("$x = 0; if true then { $x = 1 }; $x"), "=> 0")
  assert_eq(run("$x = 1; { $x = 2; $x }; $x"), "=> 1")
  assert_eq(run("$e = { $x = 1 }; $e.{ 5; $x }"), "=> 1")
  assert_eq(run("1.{ 2; self }"), "=> 1")
  assert_eq(run("@{1, 2}.{ @{9, 8}; self }"), "=> @{1, 2}")
  // The explicit dot replaces the subject, scalar values included.
  assert_eq(run("1.{ .2; self }"), "=> 2")
  assert_eq(run("@{1, 2}.{ .@{9, 8}; self }"), "=> @{9, 8}")
  // An env assigned as a value is a value, not a side effect on this frame.
  assert_eq(run("$x = 1; $e = { $x = 2 }; $x"), "=> 1")
  // `if` without `else` answers nil, and `self = nil` changes nothing.
  assert_eq(run("$x = 1; .if false then { $x = 2 }; $x"), "=> 1")
  assert_eq(run("$x = 0; .if true then { $x = 1 }; $x"), "=> 1")
}

///|
async test "ambient names are read with the caret prefix" {
  // `^$x` and `^&f` read only the caller's tables; the receiver's table and the
  // frame's own names stay out of the way.
  assert_eq(run("$x = 1; $e = {}; $e.{ ^$x }"), "=> 1")
  assert_eq(run("$x = 1; $e = { $x = 2 }; $e.{ @{$x, ^$x} }"), "=> @{2, 1}")
  assert_eq(run("$x = 1; $e = {}; $e.{ $x = 2; @{$x, ^$x} }"), "=> @{2, 1}")
  assert_eq(run("$e = {}; &v = \"data\"; $e.{ ^&v }"), "=> data")
  // Ambient lookup does not fall back to own names or the receiver's table;
  // a missing ambient name reads as nil.
  assert_eq(run("$e = { $x = 1 }; $e.{ ^$x }"), "=> nil")
  assert_eq(run("$x = 1; ^$x"), "=> nil")
  assert_eq(run("^&map"), "=> nil")
  assert_eq(run("$e = {}; $e.{ ^&nope }"), "=> nil")
  // `^f(...)` and `^f` call an ambient name; named arguments and `$` apply.
  assert_eq(run("double($x) = $x * 2; $e = {}; $e.{ ^double(21) }"), "=> 42")
  assert_eq(
    run("pair($a, $b) = @{$a, $b}; $e = {}; $e.{ ^pair($b = 2, $a = 1) }"),
    "=> @{1, 2}",
  )
  assert_eq(run("seven = 7; $e = {}; $e.{ ^seven }"), "=> 7")
  assert_eq(run("double($x) = $x * 2; $e = {}; $e.{ ^double $ 21 }"), "=> 42")
  assert_eq(
    run("apply0(&thunk) = thunk; $e = {}; $e.{ ^apply0 { 8 } }"),
    "=> 8",
  )
  // Nested frames keep the caller's ambient reachable through `^`.
  assert_eq(run("$x = 1; $e = {}; $e.{ 0.{ ^$x } }"), "=> 1")
  assert_true(
    runtime_error_of("$e = {}; $e.{ ^nope(1) }").contains(
      "cannot call a value of type nil",
    ),
  )
}

///|
async test "the caret prefix needs a name and cannot be written" {
  assert_true(incomplete_of("^").contains("expected a name after `^`"))
  assert_true(syntax_error_of("$e.^").contains("expected a name after `.`"))
  assert_true(syntax_error_of("$e.^$x").contains("expected a name after `.`"))
  assert_true(syntax_error_of("^1").contains("expected a name after `^`"))
  assert_true(syntax_error_of("^^x").contains("expected a name after `^`"))
  ignore(syntax_error_of("^$x = 1"))
  ignore(syntax_error_of("^f = 1"))
  ignore(syntax_error_of("^$x += 1"))
  ignore(syntax_error_of("^$x .= @{}"))
  ignore(syntax_error_of("$e.^$x = 1"))
}

///|
async test "an ambient function keeps the caller's environment" {
  assert_eq(run("$e = { $x = 7 }; $e.{ f($y) = $x + $y; 0.{ ^f(2) } }"), "=> 9")
  assert_eq(
    run("$e = { $x = 7 }; $e.{ f($y) = $x + $y; &g = 0.{ ^&f }; g(2) }"),
    "=> 9",
  )
  assert_eq(run("$x = 1; foo($y) = $x + $y; $e = {}; $e.{ ^foo(2) }"), "=> 3")
}

///|
async test "a value keeps its payload when a dot block extends it" {
  // Extending a value only grows its scope; the payload stays 42.
  assert_eq(
    run("$x = 42; $y = $x.{ $z = 1 }; @{$y, $y.$z, $y.type, $y + 1, $y == 42}"),
    "=> @{42, 1, number, 43, true}",
  )
  assert_eq(run("$x = 42; $y = $x.{ $z = 1 }; $x.$z"), "=> nil")
  assert_eq(run("$y = 42.{ $z = 1 }; $y.$z"), "=> 1")
  assert_eq(run("$y = 42.{ $z = 1 }; $y.{ $w = 2 }.$w"), "=> 2")
  assert_eq(
    run("$y = @{1, 2}.{ $z = 1 }; @{$y, $y.type, $y.length}"),
    "=> @{@{1, 2}, vector, 2}",
  )
  // Scope hooks still apply when the payload cannot run the operation, and
  // `str` may override the display form of any value.
  assert_eq(run("$p = { $x = 1; add($o) = $x + $o }; $p + 2"), "=> 3")
  assert_eq(run("$y = 42.{ str = \"answer\" }; \"v = \"($y)"), "=> v = answer")
}

///|
async test "a builtin read through a dot is a bound method value" {
  assert_eq(
    run("$xs = @{1, 2, 3}; foo(&f) = f { $x -> $x + 1 }; foo($xs.&map)"),
    "=> @{2, 3, 4}",
  )
  assert_eq(run("$xs = @{1, 2, 3}; foo(&f) = f; foo($xs.&length)"), "=> 3")
  assert_eq(
    run("$xs = @{1, 2, 3}; @{$xs.&map.type, $xs.&map}"),
    "=> @{vector, @{1, 2, 3}}",
  )
  assert_eq(
    run("$xs = @{1, 2, 3}; &m = $xs.&map; $xs = @{10}; m { $x -> $x + 1 }"),
    "=> @{2, 3, 4}",
  )
  // A dot lambda keeps the receiver as its payload too.
  assert_eq(
    run("$xs = @{1, 2}; $f = $xs.{ $x -> self }; &g = $f; g(3)"),
    "=> @{1, 2}",
  )
}

///|
async test "data payload semantics win over scope protocol hooks" {
  // A data payload keeps its intrinsic equality and order even when its scope
  // carries a `key` field.
  assert_eq(
    run("$a = 1.{ key = 2 }; @{$a == 2, $a == 1, $a < 2}"),
    "=> @{false, true, true}",
  )
  assert_eq(
    run("$v = @{1, 2}.{ key = 9 }; @{$v == @{1, 2}, $v == @{9}, $v < @{1, 3}}"),
    "=> @{true, false, true}",
  )
  // Arithmetic payload operations win too; `&add` is a fallback for payloads
  // that cannot perform the operation.
  assert_eq(run("$a = 1.{ add($b) = 99 }; $a + 1"), "=> 2")
  // Display follows method lookup, so a custom `str` shadows the default for any
  // value.
  assert_eq(run("$a = 1.{ str = \"one\" }; \"v = \"($a)"), "=> v = one")
}

///|
async test "expression statements evaluate for effects" {
  assert_eq(run("bump = { println(\"bump\"); 1 }; bump; 2"), "bump\n=> 2")
  assert_eq(
    run("note = { println(\"note\"); 2 }; f = { note; 1 }; f"),
    "note\n=> 1",
  )
  assert_eq(run("f = { 1; 2 }; f"), "=> 2")
  assert_eq(run("1; 2"), "=> 2")
  assert_eq(run(""), "=> nil")
}

///|
async test "comparisons cover nil and env keys" {
  assert_eq(
    run("@{nil < nil, nil <= nil, nil > nil, nil >= nil}"),
    "=> @{false, true, false, true}",
  )
  assert_eq(run("if 1 != 2 then 1 else 2"), "=> 1")
  assert_eq(run("if 2 >= 2 then 1 else 2"), "=> 1")
  assert_eq(run("@{nil} == @{nil}"), "=> true")
  assert_eq(run("@{nil} < @{nil}"), "=> false")
  assert_eq(
    run("@{true > false, false < true, true <= true}"),
    "=> @{true, true, true}",
  )
  assert_eq(run("if 1 + 1 then 2 else 3"), "=> 2")
  assert_eq(run("@{true} == @{true}"), "=> true")
  assert_eq(run("@{false} == @{true}"), "=> false")
  assert_eq(run("@{false} < @{true}"), "=> true")
  assert_eq(
    run(
      "$p = { key = true }; $q = { key = false }; @{$p == $q, $p > $q, $p <= $q}",
    ),
    "=> @{false, true, false}",
  )
  assert_eq(
    run("$p = { key = true }; $q = { key = true }; @{$p == $q, $p <= $q}"),
    "=> @{true, true}",
  )
  assert_eq(run("$p = { key = 1 }; $p == {}"), "=> false")
  assert_eq(
    run(
      "$p = { key = nil }; $q = { key = nil }; @{$p == $q, $p <= $q, $p < $q}",
    ),
    "=> @{true, true, false}",
  )
  assert_eq(
    run("$p = { key = \"a\" }; @{$p == \"a\", $p == \"b\"}"),
    "=> @{true, false}",
  )
}

///|
async test "comparison depth bounds nested collections" {
  let prelude = "wrap($n) = if $n == 0 then 0 else @{wrap($n - 1)}; $a = wrap(101); $b = wrap(101); "
  assert_true(
    runtime_error_of(prelude + "$a == $b").contains(
      "comparison is nested too deeply",
    ),
  )
  assert_true(
    runtime_error_of(prelude + "$a < $b").contains(
      "comparison is nested too deeply",
    ),
  )
}

///|
async test "path and dot forms cover nested shapes" {
  assert_eq(
    run(
      "$xs = @{{ $x = 1 }}; $r = $xs.{ [0].$x = 2, $y = 3 }; @{$r.length, $r.[0].$x}",
    ),
    "=> @{1, 2}",
  )
  assert_eq(
    run("$e = { $x = 1 }; $r = $e.{ self.$x = 2, $y = 3 }; @{$r.$x, $r.$y}"),
    "=> @{2, 3}",
  )
  assert_eq(run("&e = {}; $a = 1, &e.$x = 2; &e.$x"), "=> 2")
  assert_eq(run("self = 2, $a = 1"), "=> 2")
  assert_eq(run("$e = { $x = @{7, 8} }; $e.$x .= [1]; $e.$x"), "=> 8")
  assert_eq(run("$e = { $x = { $y = 5 } }; $e.$x .= $y; $e.$x"), "=> 5")
  assert_eq(
    run("$xs = @{{ $x = @{1} }}; $xs.[0].$x .= concat(@{2}); $xs.[0].$x"),
    "=> @{1, 2}",
  )
  assert_eq(run("$e = { m($x) = $x + 1 }; $e.m $ 2"), "=> 3")
  assert_true(
    syntax_error_of("$e = {}; $e.$x $ 2").contains("applies a name call"),
  )
  assert_eq(run("$e = { m = 7 }; f($e) = $e.m; f($e)"), "=> 7")
  assert_eq(
    run("inc($xs) = $xs.map { $x -> $x + 1 }; inc(@{1, 2})"),
    "=> @{2, 3}",
  )
  assert_eq(run("first($xs) = $xs.get(0); first(@{7})"), "=> 7")
  assert_eq(
    run("apply1($x, &f) = f($x); { $y <- apply1(41); $y + 1 }"),
    "=> 42",
  )
  assert_eq(
    run(
      "call_both($v, &f) = f($v, { $x -> $x * 2 }); $y, &g <- call_both(3); $y + g(4)",
    ),
    "=> 11",
  )
}

///|
async test "a dot method rejects a named argument for a builtin" {
  assert_true(
    runtime_error_of("@{1}.get($i = 0)").contains(
      "builtin `get` does not take the named argument `$i`",
    ),
  )
}

///|
async test "nil carries no scope and keeps the subject" {
  // A receiver of nil resolves to the current `self`: the same values and
  // frame as a dot on `self`, whose frame sees the caller's own names as
  // ambient.
  assert_eq(run("$x = 1; nil.{ $x }"), "=> 1")
  assert_eq(run("$x = 1; nil.{ ^$x }"), "=> 1")
  assert_eq(run("$x = 1; @{nil.{ $x }, self.{ $x }}"), "=> @{1, 1}")
  assert_eq(run("1.{ nil.{ self } }"), "=> 1")
  assert_eq(run("@{1, 2}.{ nil.[0] }"), "=> 1")
  assert_eq(run("f($y) = $y + 1; nil.f(2)"), "=> 3")
  assert_eq(run("1.{ nil.type }"), "=> number")
  // Attaching names to nil answers an env instead of a scoped nil.
  assert_eq(run("nil.{ $x = 1 }"), "=> <env>")
  assert_eq(run("nil.{ $x = 1 }.$x"), "=> 1")
  assert_eq(run("$n = nil; $n.$x = 1; $n"), "=> <env>")
  assert_eq(run("$n = nil; $n.$x = 1; $n.$x"), "=> 1")
  assert_eq(run("$n = nil; $n.$x = 1; $n.type"), "=> env")
  assert_eq(run("$n = nil; $n.$x = 1; if $n is { $x } then $x else 0"), "=> 1")
  assert_eq(run("$n = nil; $n.$x = 1; $n.$x += 1; $n.$x"), "=> 2")
  assert_eq(run("$n = nil; $n.f($x) = $x * 2; $n.f(3)"), "=> 6")
  // The binding stays in the env held by `$n`; the top-level `$x` is absent
  // and reads as nil.
  assert_eq(run("$n = nil; $n.$x = 1; $x"), "=> nil")
  // `self = nil` is `self = self`, so the `.if` statement threads a taken
  // branch and resolves to the current subject on a missing one.
  assert_eq(run("$x = 1; self = nil; $x"), "=> 1")
  assert_eq(run("1.{ self = nil; self }"), "=> 1")
  assert_eq(run("$x = 1; .if false then { $x += 1 }; $x"), "=> 1")
  assert_eq(run("$x = 1; .if true then { $x += 1 }; $x"), "=> 2")
  assert_eq(run("$x = 1; .if false then { $x += 1 }; > $x"), "1\n=> nil")
  assert_eq(run("$x = 1; .if true then { $x += 1 }; > $x"), "2\n=> nil")
}

///|
async test "missing names read as nil" {
  assert_eq(run("$missing"), "=> nil")
  assert_eq(run("&missing"), "=> nil")
  assert_eq(run("^$missing"), "=> nil")
  assert_eq(run("^&missing"), "=> nil")
  assert_eq(run("$e = {}; $e.$missing"), "=> nil")
  assert_eq(run("$e = {}; $e.$missing.$next"), "=> nil")
  assert_eq(run("$e = {}; $e.{ $missing }"), "=> nil")
  assert_eq(run("$e = {}; if $e is { $missing } then 1 else 2"), "=> 1")
  assert_eq(run("$e = {}; if $e is { $missing? } then 1 else 2"), "=> 2")
  assert_true(
    runtime_error_of("missing(1)").contains("cannot call a value of type nil"),
  )
}

///|
async test "vector literals spread vectors and nil" {
  assert_eq(run("@{1, ..@{2, 3}, 4}"), "=> @{1, 2, 3, 4}")
  assert_eq(run("@{..nil}"), "=> @{}")
  assert_eq(run("@{..$missing, 9}"), "=> @{9}")
  assert_eq(run("$xs = @{1, 2}; @{0, ..$xs, 3}"), "=> @{0, 1, 2, 3}")
  assert_eq(run("@{1, ..if false then @{2, 3}, 4}"), "=> @{1, 4}")
  assert_eq(run("@{1, ..if true then @{2, 3}, 4}"), "=> @{1, 2, 3, 4}")
  assert_eq(run("$xs = @{1, 2}; @{..$xs.concat(@{3})}"), "=> @{1, 2, 3}")
  assert_eq(run("@{1, ..@{2}, }"), "=> @{1, 2}")
  // Spreads evaluate left to right, once per entry.
  assert_eq(
    run("note($w) = { println($w); @{$w} }; @{..note(\"a\"), ..note(\"b\")}"),
    "a\nb\n=> @{a, b}",
  )
  assert_true(
    runtime_error_of("@{..1}").contains(
      "`..` expects a vector or nil, got number",
    ),
  )
  assert_true(
    runtime_error_of("@{..#{\"a\": 1}}").contains(
      "`..` expects a vector or nil, got map",
    ),
  )
  assert_true(syntax_error_of("@{..}").contains("expected an expression"))
}

///|
async fn rendered_interpreter_error(source : String) -> String {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval_async(source) catch {
    error => return interpreter.render_error(error, source)
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "render_error appends the last failure text" {
  let text = rendered_interpreter_error("fail(\"cannot read\"); 1 + nil")
  assert_true(text.contains("runtime error: line 1"))
  assert_true(text.contains("last failure: cannot read"))
  let plain = rendered_interpreter_error("1 + nil")
  assert_false(plain.contains("last failure"))
  let syntax = rendered_interpreter_error("fail(\"old\"); $x = ;")
  assert_false(syntax.contains("last failure"))
}

///|
async test "host value accessors narrow payloads" {
  let number = @frost.Value::number(1.5)
  assert_true(number.as_number() is Some(value) && value == 1.5)
  assert_true(number.as_bool() is None)
  assert_true(number.as_string() is None)
  let yes = @frost.Value::boolean(true)
  assert_true(yes.as_bool() is Some(true))
  assert_true(yes.as_number() is None)
  let no = @frost.Value::boolean(false)
  assert_true(no.as_bool() is Some(false))
  let text = @frost.Value::string("x")
  assert_true(text.as_string() is Some(value) && value == "x")
  assert_true(text.as_bool() is None)
  assert_true(@frost.Value::nil().as_number() is None)
  assert_true(@frost.Value::nil().as_bool() is None)
  assert_true(@frost.Value::nil().as_string() is None)
}

///|
async test "render_error keeps incomplete input as a message" {
  let text = rendered_interpreter_error("\"abc")
  assert_true(text.has_prefix("incomplete input: "))
  assert_true(text.contains("unterminated string literal"))
  assert_false(text.contains("\n"))
}

///|
async test "parser diagnostics describe module paths and pipe tokens" {
  assert_true(
    syntax_error_of("f($x, 1) = 2").contains(
      "function parameters are names: `$x`, `&g`, or `_`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is ./math then 1 else 0").contains(
      "a module path `./math`",
    ),
  )
  assert_true(syntax_error_of("if | then 1").contains("found `|`"))
}

///|
async test "dot calls with named arguments reach the trampoline" {
  let message = runtime_error_of("@{1, 2, 3}.get($at = 1)")
  assert_true(
    message.contains("builtin `get` does not take the named argument `$at`"),
  )
  let message = runtime_error_of("f($xs) = $xs.get($at = 1); f(@{1, 2, 3})")
  assert_true(
    message.contains("builtin `get` does not take the named argument `$at`"),
  )
}

///|
async test "a dot call evaluates more than two values" {
  assert_eq(
    run("$e = { sum3($a, $b, $c) = $a + $b + $c }; $e.sum3(1, 2, 3)"),
    "=> 6",
  )
  assert_eq(
    run(
      "sum3($e) = $e.sum3(1, 2, 3); $e = { sum3($a, $b, $c) = $a + $b + $c }; sum3($e)",
    ),
    "=> 6",
  )
}

///|
async test "render_error appends the call trace of nested calls" {
  let interpreter = @frost.Interpreter::new()
  let source =
    #|inner($x) = 1 / $x;
    #|middle($x) = inner($x) + 1;
    #|outer($x) = middle($x) + 1;
    #|outer(0)
  let value = interpreter.eval_async(source) catch {
    error => {
      let rendered = interpreter.render_error(error, source)
      // The one-line message stays trace-free; the error value carries its
      // own trace, which both render functions include.
      assert_false(error.message().contains("call trace"))
      let direct = error.render(source)
      assert_true(direct.contains("call trace:"))
      assert_true(direct.contains("  in inner (line 2)"))
      assert_true(rendered.contains("runtime error: line 1: division by zero"))
      assert_true(rendered.contains("call trace:"))
      assert_true(rendered.contains("  in inner (line 2)"))
      assert_true(rendered.contains("  in middle (line 3)"))
      assert_true(rendered.contains("  in outer (line 4)"))
      let attached = error.call_trace()
      assert_eq(attached.task, 0)
      assert_eq(attached.omitted, 0)
      assert_eq(attached.frames.map(frame => frame.name), [
        "inner", "middle", "outer",
      ])
      let trace = interpreter.last_trace()
      assert_eq(trace.frames.map(frame => frame.name), [
        "inner", "middle", "outer",
      ])
      assert_eq(trace.frames.map(frame => frame.position.line()), [2, 3, 4])
      return
    }
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "call traces cap deep recursion and tail calls replace frames" {
  let deep = @frost.Interpreter::new()
  let deep_source =
    #|down($n) = if $n == 0 then 1 / 0 else down($n - 1) + 1;
    #|down(40)
  let deep_value = deep.eval_async(deep_source) catch {
    error => {
      let deep_rendered = deep.render_error(error, deep_source)
      let deep_trace = deep.last_trace()
      assert_eq(deep_trace.frames.length(), 32)
      assert_eq(deep_trace.omitted, 9)
      assert_true(deep_trace.frames.all(frame => frame.name == "down"))
      assert_true(deep_rendered.contains("  ... 9 more call(s)"))
      return
    }
  }
  fail("expected a deep error, got \{deep_value.display()}")
  let tail = @frost.Interpreter::new()
  let tail_source = "loop($n) = if $n == 0 then 1 / 0 else loop($n - 1);\nloop(100000)"
  let tail_value = tail.eval_async(tail_source) catch {
    error => {
      let tail_rendered = tail.render_error(error, tail_source)
      assert_true(tail_rendered.contains("  in loop (line 1)"))
      assert_false(tail_rendered.contains("more call(s)"))
      let tail_trace = tail.last_trace()
      assert_eq(tail_trace.frames.length(), 1)
      assert_eq(tail_trace.omitted, 0)
      assert_eq(tail_trace.frames[0].name, "loop")
      return
    }
  }
  fail("expected a tail error, got \{tail_value.display()}")
}

///|
async test "top-level runtime errors keep an empty call trace" {
  let interpreter = @frost.Interpreter::new()
  assert_true(interpreter.last_trace().frames.is_empty())
  let source = "1 / 0"
  let value = interpreter.eval_async(source) catch {
    error => {
      let rendered = interpreter.render_error(error, source)
      assert_false(rendered.contains("call trace"))
      assert_true(interpreter.last_trace().frames.is_empty())
      return
    }
  }
  fail("expected an error, got \{value.display()}")
}

///|
async test "a lambda can recurse through call" {
  assert_eq(
    run(
      "$xs = range(1, 7); $xs.map { $n -> if $n <= 1 then 1 else $n * call($n - 1) }",
    ),
    "=> @{1, 2, 6, 24, 120, 720}",
  )
}
