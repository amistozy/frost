// Blackbox tests for the builtin methods and functions. `frost_test.mbt`
// covers the language; this file walks the standard library a Frost program
// sees — every builtin at least once, and every message a wrong argument
// makes — through the same `run` and `runtime_error_of` helpers.

///|
async test "push, pop and peek extend a vector" {
  assert_eq(run("@{1, 2}.push(3)"), "=> @{1, 2, 3}")
  assert_eq(run("@{}.push(1)"), "=> @{1}")
  assert_eq(run("$xs = @{1}; $xs.push(2); $xs"), "=> @{1}")
  assert_eq(run("@{1, 2, 3}.pop"), "=> @{1, 2}")
  assert_eq(run("@{}.pop"), "=> nil")
  assert_eq(run("@{1, 2, 3}.peek"), "=> 3")
  assert_eq(run("@{}.peek"), "=> nil")
}

///|
async test "slice, take and drop cut a vector" {
  assert_eq(run("@{1, 2, 3, 4}.slice(1, 3)"), "=> @{2, 3}")
  assert_eq(run("@{1, 2, 3}.slice(0, 0)"), "=> @{}")
  assert_eq(run("@{1, 2, 3}.slice(3, 3)"), "=> @{}")
  assert_eq(run("@{1, 2, 3}.take(2)"), "=> @{1, 2}")
  assert_eq(run("@{1, 2, 3}.take(0)"), "=> @{}")
  assert_eq(run("@{1, 2, 3}.take(9)"), "=> @{1, 2, 3}")
  assert_eq(run("@{1, 2, 3}.drop(1)"), "=> @{2, 3}")
  assert_eq(run("@{1, 2, 3}.drop(9)"), "=> @{}")
}

///|
async test "set patches a vector or a map" {
  assert_eq(run("@{1, 2}.set(0, 9)"), "=> @{9, 2}")
  assert_eq(
    run("$xs = @{1, 2}; $ys = $xs.set(0, 9); @{$xs, $ys}"),
    "=> @{@{1, 2}, @{9, 2}}",
  )
  assert_eq(run("#{\"a\": 1}.set(\"b\", 2)"), "=> #{a: 1, b: 2}")
  assert_eq(run("#{\"a\": 1}.set(\"a\", 2)"), "=> #{a: 2}")
}

///|
async test "contains asks a collection or a string" {
  assert_eq(run("@{1, 2}.contains(2)"), "=> true")
  assert_eq(run("@{1, 2}.contains(3)"), "=> false")
  assert_eq(run("#{\"a\": 1}.contains(\"a\")"), "=> true")
  assert_eq(run("#{\"a\": 1}.contains(\"b\")"), "=> false")
  assert_eq(run("\"abc\".contains(\"bc\")"), "=> true")
  assert_eq(run("\"abc\".contains(\"z\")"), "=> false")
}

///|
async test "is_empty and length ask every sized value" {
  assert_eq(run("\"\".is_empty"), "=> true")
  assert_eq(run("@{}.is_empty"), "=> true")
  assert_eq(run("#{}.is_empty"), "=> true")
  assert_eq(run("\"a\".is_empty"), "=> false")
  assert_eq(run("@{1}.is_empty"), "=> false")
  assert_eq(run("#{\"a\": 1}.is_empty"), "=> false")
  assert_eq(run("\"abc\".length"), "=> 3")
  assert_eq(run("@{1, 2}.length"), "=> 2")
  assert_eq(run("#{\"a\": 1, \"b\": 2}.length"), "=> 2")
}

///|
async test "a map hands out its keys and values" {
  assert_eq(run("#{\"a\": 1, \"b\": 2}.keys"), "=> @{a, b}")
  assert_eq(run("#{\"a\": 1, \"b\": 2}.values"), "=> @{1, 2}")
  assert_eq(run("#{}.keys"), "=> @{}")
  assert_eq(run("#{\"a\": 1, \"b\": 2}.remove(\"a\")"), "=> #{b: 2}")
  assert_eq(run("#{\"a\": 1}.remove(\"z\")"), "=> #{a: 1}")
  // Folding a map visits three arguments: the accumulator, the key, the value.
  assert_eq(
    run(
      "#{\"a\": 1, \"b\": 2}.fold(0, { $sum, $key, $value -> $sum + $value })",
    ),
    "=> 3",
  )
  assert_eq(
    run("#{\"a\": 1}.fold(\"\", { $text, $key, $_ -> $text + $key })"),
    "=> a",
  )
  assert_eq(
    run("#{\"a\": 1, \"b\": 2}.map { $key, $value -> $value * 2 }"),
    "=> #{a: 2, b: 4}",
  )
  assert_eq(
    run("#{\"a\": 1, \"b\": 2}.filter { $key, $value -> $value > 1 }"),
    "=> #{b: 2}",
  )
  assert_eq(run("#{\"a\": 1}.merge(#{\"a\": 3, \"b\": 2})"), "=> #{a: 3, b: 2}")
}

///|
async test "each walks a collection for what the callback does" {
  // A vector hands the callback its element, in order; callback results are
  // ignored and the walk answers nil.
  assert_eq(run("@{1, 2}.each { $x -> > $x }"), "1\n2\n=> nil")
  assert_eq(run("@{}.each { $x -> > $x }"), "=> nil")
  assert_eq(run("#{}.each { $key, $_ -> nil }"), "=> nil")
  // A map hands it the key and the value, in key order.
  assert_eq(
    run("#{\"b\": 2, \"a\": 1}.each { $key, $_ -> > $key }"),
    "a\nb\n=> nil",
  )
  assert_eq(run("#{\"a\": 1}.each { $_, $value -> > $value }"), "1\n=> nil")
  // The continuation form reads like a loop: the rest is the callback.
  assert_eq(run("$x <- @{1, 2}.each; > $x * 10"), "10\n20\n=> nil")
  // Callback results are ignored: the walk answers nil for every call, whether
  // the callback answers a value, nil or something else.
  assert_eq(run("@{1, 2, 3}.each { $x -> $x }"), "=> nil")
  assert_eq(run("$sum = 0; @{1, 2, 3}.each { $x -> $sum += $x }; $sum"), "=> 0")
  assert_eq(run("@{1, 2}.each { $x -> if $x == 2 then nil else 1 }"), "=> nil")
  assert_eq(
    run("@{1, 2}.each { $x -> if $x == 1 then nil else self }"),
    "=> nil",
  )
  // The walk answers nil, so even a leading `.` resolves to the current self.
  assert_eq(
    run("$numbers = @{1, 2}; $numbers.each { $x -> > $x }; self.type"),
    "1\n2\n=> env",
  )
  assert_eq(
    run("$numbers = @{1, 2}; .$numbers.each { $x -> > $x }; self.type"),
    "1\n2\n=> env",
  )
  assert_true(
    runtime_error_of("1.each { $x -> $x }").contains(
      "`each` expects a vector or map, got number",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.each(1)").contains("`each` expects a function"),
  )
  assert_true(runtime_error_of("@{1}.each").contains("expects 1 argument(s)"))
}

///|
async test "strings split, join, trim and change case" {
  assert_eq(run("\"a,b\".split(\",\")"), "=> @{a, b}")
  assert_eq(run("\"abc\".split(\"b\")"), "=> @{a, c}")
  assert_eq(run("\"abc\".split(\"z\")"), "=> @{abc}")
  assert_eq(run("\"a😀b\".split(\"\")"), "=> @{a, 😀, b}")
  assert_eq(run("\"a\".split(\"\")"), "=> @{a}")
  assert_eq(run("@{\"a\", \"b\"}.join(\"-\")"), "=> a-b")
  assert_eq(run("@{}.join(\"-\")"), "=> ")
  assert_eq(run("\"  x  \".trim"), "=> x")
  assert_eq(run("\"  x\".trim_start"), "=> x")
  assert_eq(run("\"x  \".trim_end"), "=> x")
  assert_eq(run("\"aB\".to_upper"), "=> AB")
  assert_eq(run("\"Ab\".to_lower"), "=> ab")
}

///|
async test "string slice counts characters, not code units" {
  assert_eq(run("\"abcdef\".slice(1, 4)"), "=> bcd")
  assert_eq(run("\"abc\".slice(0, 0)"), "=> ")
  assert_eq(run("\"abc\".slice(3, 3)"), "=> ")
  assert_eq(run("\"héllo\".slice(1, 2)"), "=> é")
}

///|
async test "has_prefix, has_suffix and parse_number" {
  assert_eq(run("\"hello\".has_prefix(\"he\")"), "=> true")
  assert_eq(run("\"hello\".has_prefix(\"lo\")"), "=> false")
  assert_eq(run("\"hello\".has_suffix(\"lo\")"), "=> true")
  assert_eq(run("\"hello\".has_suffix(\"he\")"), "=> false")
  assert_eq(run("\"42\".parse_number"), "=> 42")
  assert_eq(run("\" 2.5 \".parse_number"), "=> 2.5")
  assert_eq(run("\"x\".parse_number"), "=> nil")
}

///|
async test "make, makei, singleton and range build vectors" {
  assert_eq(run("make(2, 7)"), "=> @{7, 7}")
  assert_eq(run("make(0, 7)"), "=> @{}")
  assert_eq(run("makei(3, { $i -> $i * 2 })"), "=> @{0, 2, 4}")
  assert_eq(run("makei(0, { $i -> $i })"), "=> @{}")
  assert_eq(run("singleton(1)"), "=> @{1}")
  assert_eq(run("range(1, 4)"), "=> @{1, 2, 3}")
  assert_eq(run("range(4, 1)"), "=> @{}")
  assert_eq(run("range(-1, 2)"), "=> @{-1, 0, 1}")
}

///|
async test "number methods wrap Double" {
  assert_eq(run("2.min(3)"), "=> 2")
  assert_eq(run("2.max(3)"), "=> 3")
  assert_eq(run("5.clamp(1, 3)"), "=> 3")
  assert_eq(run("(-5).clamp(1, 3)"), "=> 1")
  assert_eq(run("(-3).abs"), "=> 3")
  assert_eq(run("3.abs"), "=> 3")
  assert_eq(run("3.2.ceil"), "=> 4")
  assert_eq(run("3.8.floor"), "=> 3")
  assert_eq(run("2.6.round"), "=> 3")
  assert_eq(run("2.9.trunc"), "=> 2")
  assert_eq(run("9.sqrt"), "=> 3")
  assert_eq(run("(-2).signum"), "=> -1")
  assert_eq(
    run("@{1.is_nan, \"nan\".parse_number.is_nan, 1.is_finite}"),
    "=> @{false, true, true}",
  )
  assert_eq(run("(1e308 * 10).is_inf"), "=> true")
}

///|
async test "assert and panic are not builtins" {
  assert_true(
    runtime_error_of("assert(true, \"ok\")").contains(
      "cannot call a value of type nil",
    ),
  )
  assert_true(
    runtime_error_of("panic(\"boom\")").contains(
      "cannot call a value of type nil",
    ),
  )
}

///|
async test "a builtin rejects the wrong number of arguments" {
  assert_true(
    runtime_error_of("make(1)").contains("`make` expects 2 argument(s), got 1"),
  )
  assert_true(
    runtime_error_of("1.min").contains("`min` expects 1 argument(s), got 0"),
  )
  assert_true(
    runtime_error_of("singleton(1, 2)").contains("expects 1 argument(s), got 2"),
  )
  assert_true(
    runtime_error_of("println(1, 2)").contains(
      "`println` expects 0 or 1 argument(s), got 2",
    ),
  )
  assert_true(
    runtime_error_of("\"a\".str(1)").contains(
      "`str` expects 0 argument(s), got 1",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.map(1, 2)").contains(
      "`map` expects 1 argument(s), got 2",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.sort(2)").contains(
      "`sort` expects 0 argument(s), got 1",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.sort_by").contains(
      "`sort_by` expects 1 argument(s), got 0",
    ),
  )
}

///|
async test "a builtin rejects the wrong type" {
  assert_true(
    runtime_error_of("\"a\".abs").contains("`abs` expects a number, got string"),
  )
  assert_true(
    runtime_error_of("@{1}.map(1)").contains(
      "`map` expects a function, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.split(\",\")").contains(
      "`split` expects a string, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.remove(\"a\")").contains(
      "`remove` expects a map, got number",
    ),
  )
  assert_true(
    runtime_error_of("true.length").contains(
      "`length` expects a string, vector or map, got bool",
    ),
  )
  assert_true(
    runtime_error_of("true.is_empty").contains(
      "`is_empty` expects a string, vector or map, got bool",
    ),
  )
  assert_true(
    runtime_error_of("1.set(0, 1)").contains(
      "`set` expects a vector or map, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.push(2)").contains(
      "`push` expects a vector, got number",
    ),
  )
  assert_true(
    runtime_error_of("\"abc\".sort").contains(
      "`sort` expects a vector, got string",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.sort_by(1)").contains(
      "`sort_by` expects a function, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.sort_by({ $x -> $x })").contains(
      "`sort_by` expects a vector, got number",
    ),
  )
}

///|
async test "a builtin rejects an index it cannot use" {
  assert_true(
    runtime_error_of("@{1}.get(1.5)").contains(
      "`get` expects an integer, got 1.5",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.set(-1, 0)").contains(
      "`set` expects a non-negative index, got -1",
    ),
  )
  assert_true(
    runtime_error_of("make(-1, 0)").contains(
      "`make` expects a non-negative index, got -1",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.slice(0, 2)").contains(
      "`slice` range 0..2 is out of",
    ),
  )
  assert_true(
    runtime_error_of("\"abc\".slice(0, 5)").contains(
      "`slice` range 0..5 is out of bounds for a string of length 3",
    ),
  )
}

///|
async test "a builtin refuses a size it would have to allocate" {
  assert_true(
    runtime_error_of("make(1000001, 0)").contains("the limit is 1000000"),
  )
  assert_true(
    runtime_error_of("makei(1000001, { $i -> $i })").contains(
      "`makei` would create 1000001 items",
    ),
  )
  assert_true(
    runtime_error_of("range(0, 1000001)").contains(
      "`range` would create 1000001 items",
    ),
  )
}

///|
async test "a keyless env keys as <env>, wherever a key is taken" {
  // A keyless env renders as `<env>`, and that text is its key in every
  // operation.
  assert_eq(run("#{}.get({})"), "=> nil")
  assert_eq(run("$e = {}; #{ $e: 1 }.get({})"), "=> 1")
  assert_eq(run("$e = {}; #{ $e: 1 }.contains({})"), "=> true")
  assert_eq(run("$e = {}; #{}.set($e, 1).get({})"), "=> 1")
  assert_eq(run("$e = {}; #{ $e: 1 }.remove({})"), "=> #{}")
}

///|
async test "fold and contains reject wrong receivers" {
  assert_true(
    runtime_error_of("1.fold(0, { $a -> $a })").contains(
      "`fold` expects a vector or map, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.contains(1)").contains(
      "`contains` expects a vector, map or string",
    ),
  )
}

///|
async test "sort puts a vector in the language's own order" {
  assert_eq(run("@{3, 1, 2}.sort"), "=> @{1, 2, 3}")
  assert_eq(run("@{1, 2, 1}.sort"), "=> @{1, 1, 2}")
  assert_eq(run("@{\"b\", \"a\", \"C\"}.sort"), "=> @{C, a, b}")
  assert_eq(
    run("@{nil, true, 2, \"x\", @{1}, #{}}.sort"),
    "=> @{nil, true, 2, x, @{1}, #{}}",
  )
  // A vector is ordered by length first, then element by element.
  assert_eq(run("@{@{1, 2}, @{2}}.sort"), "=> @{@{2}, @{1, 2}}")
  assert_eq(run("@{}.sort"), "=> @{}")
  assert_eq(run("@{2}.sort"), "=> @{2}")
  // The receiver keeps its own order; reversing gives the descending one.
  assert_eq(run("$xs = @{2, 1}; @{$xs.sort, $xs}"), "=> @{@{1, 2}, @{2, 1}}")
  assert_eq(run("@{3, 1, 2}.sort.rev"), "=> @{3, 2, 1}")
}

///|
async test "sort_by compares what the function answers" {
  assert_eq(
    run(
      "$people = @{{ $name = \"b\"; $age = 30 }, { $name = \"a\"; $age = 20 }}; $people.sort_by { $p -> $p.$age }.map { $p -> $p.$name }",
    ),
    "=> @{a, b}",
  )
  // Equal answers leave the elements in the order the vector had them.
  assert_eq(
    run(
      "@{{ $n = \"a\" }, { $n = \"b\" }, { $n = \"c\" }}.sort_by { $p -> 0 }.map { $p -> $p.$n }",
    ),
    "=> @{a, b, c}",
  )
  // The answer may be a vector, so several fields sort at once.
  assert_eq(
    run("@{@{\"b\", 2}, @{\"a\", 3}, @{\"a\", 1}}.sort_by { $p -> $p }"),
    "=> @{@{a, 1}, @{a, 3}, @{b, 2}}",
  )
  // No element, no call.
  assert_eq(run("@{}.sort_by { $x -> 1 / 0 }"), "=> @{}")
}

///|
async test "sort reports a value with no place in the order" {
  // Every function value — lambda, escaped definition or builtin — is a value
  // with a scope and answers the env rule.
  assert_true(
    runtime_error_of("@{1, { -> 1 }}.sort").contains(
      "`sort` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("f($x) = $x; @{1, &f}.sort").contains(
      "`sort` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("@{1, &map}.sort").contains(
      "`sort` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("@{{ $x = 1 }, { $x = 2 }}.sort").contains(
      "`sort` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("@{\"nan\".parse_number, 1}.sort").contains(
      "`sort` cannot compare NaN; NaN has no order",
    ),
  )
  assert_true(
    runtime_error_of("@{1, { -> 1 }}.sort_by { $x -> $x }").contains(
      "`sort_by` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("f($x) = $x; @{1, &f}.sort_by { $x -> $x }").contains(
      "`sort_by` needs an env with a `&key` hook to compare by",
    ),
  )
  assert_true(
    runtime_error_of("@{1, &map}.sort_by { $x -> $x }").contains(
      "`sort_by` needs an env with a `&key` hook to compare by",
    ),
  )
}

///|
async test "sort_by reports the first comparison failure" {
  assert_true(
    runtime_error_of("@{3, 2, 1}.sort_by { $x -> 1 / 0 }").contains(
      "division by zero",
    ),
  )
  assert_true(
    runtime_error_of("@{1, 2, {}, 4, 5}.sort").contains(
      "needs an env with a `&key` hook",
    ),
  )
}

///|
async test "strings index, slice, take, drop and concat in code points" {
  assert_eq(run("\"abc\".get(0)"), "=> a")
  assert_eq(run("\"héllo\".get(1)"), "=> é")
  assert_eq(run("\"a😀b\".get(1)"), "=> 😀")
  assert_eq(run("\"abc\".get(3)"), "=> nil")
  assert_eq(run("\"abc\".get(-1)"), "=> nil")
  assert_eq(run("\"abcdef\".slice(1, 4)"), "=> bcd")
  assert_eq(run("\"héllo\".slice(1, 3)"), "=> él")
  assert_eq(run("\"a😀b\".slice(1, 2)"), "=> 😀")
  assert_eq(run("\"abc\".slice(3, 3)"), "=> ")
  assert_eq(run("\"abcdef\".take(2)"), "=> ab")
  assert_eq(run("\"héllo\".take(2)"), "=> hé")
  assert_eq(run("\"abc\".take(9)"), "=> abc")
  assert_eq(run("\"abc\".take(-1)"), "=> ")
  assert_eq(run("\"abcdef\".drop(2)"), "=> cdef")
  assert_eq(run("\"héllo\".drop(2)"), "=> llo")
  assert_eq(run("\"abc\".drop(9)"), "=> ")
  assert_eq(run("\"abc\".drop(-1)"), "=> abc")
  assert_eq(run("\"ab\".concat(\"cd\")"), "=> abcd")
  assert_eq(run("\"\".concat(\"x\")"), "=> x")
  assert_eq(
    run("$s = \"ab\"; $t = $s.concat(\"c\"); @{$s, $t}"),
    "=> @{ab, abc}",
  )
  assert_true(
    runtime_error_of("\"abc\".slice(0, 4)").contains(
      "`slice` range 0..4 is out of bounds for a string of length 3",
    ),
  )
  assert_true(
    runtime_error_of("1.get(0)").contains(
      "`get` expects a string, vector or map, got number",
    ),
  )
  assert_true(
    runtime_error_of("\"a\".concat(@{1})").contains(
      "`concat` expects a string, got vector",
    ),
  )
  assert_true(
    runtime_error_of("@{1}.concat(\"a\")").contains(
      "`concat` expects a vector, got string",
    ),
  )
  assert_true(
    runtime_error_of("1.slice(0, 1)").contains(
      "`slice` expects a vector or string, got number",
    ),
  )
}

///|
async test "string reverse, replace and repeat" {
  assert_eq(run("\"a😀b\".rev"), "=> b😀a")
  assert_eq(run("\"abab\".replace(\"a\", \"x\")"), "=> xbab")
  assert_eq(run("\"abab\".replace_all(\"a\", \"x\")"), "=> xbxb")
  assert_eq(run("\"ab\".repeat(3)"), "=> ababab")
  assert_eq(run("\"ab\".repeat(0)"), "=> ")
  assert_true(
    runtime_error_of("\"ab\".repeat(-1)").contains(
      "`repeat` expects a non-negative index, got -1",
    ),
  )
  assert_true(
    runtime_error_of("1.repeat(2)").contains(
      "`repeat` expects a string, got number",
    ),
  )
}

///|
async test "fail records a reason and why reads it" {
  assert_eq(run("why"), "=> nil")
  assert_eq(run("fail(\"boom\")"), "=> nil")
  assert_eq(run("fail(\"boom\"); why"), "=> boom")
  assert_eq(run("fail(\"old\"); 42; why"), "=> old")
  assert_eq(run("fail(\"a\"); fail(\"b\"); why"), "=> b")
  assert_eq(run("$e = { str = \"boom\" }; fail($e); why"), "=> boom")
  assert_true(
    runtime_error_of("why(1)").contains("`why` expects 0 argument(s), got 1"),
  )
  assert_true(
    runtime_error_of("fail").contains("`fail` expects 1 argument(s), got 0"),
  )
}

///|
async test "a builtin rejects wrong receivers for concat, take, drop and filter" {
  assert_true(
    runtime_error_of("1.concat(2)").contains(
      "`concat` expects a vector or string, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.take(1)").contains(
      "`take` expects a vector or string, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.drop(1)").contains(
      "`drop` expects a vector or string, got number",
    ),
  )
  assert_true(
    runtime_error_of("1.filter({ $x -> true })").contains(
      "`filter` expects a vector or map, got number",
    ),
  )
  assert_true(
    runtime_error_of("\"abc\".slice(0, 1, $extra = 2)").contains("`slice`"),
  )
}
