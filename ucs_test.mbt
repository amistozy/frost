// Blackbox tests for the UCS-style conditional syntax: `if`/`if?`/`if!`
// sections, condition chains and structural patterns.

///|
async test "UCS term and pattern if expressions" {
  assert_eq(run("if 1 < 2 then \"yes\" else \"no\""), "=> yes")
  assert_eq(run("if 1 > 2 then \"yes\" else \"no\""), "=> no")
  assert_eq(run("if false then 1"), "=> nil")
  assert_eq(run("if true then 4"), "=> 4")
  assert_eq(run("if { false then 1; true then 2 } else 3"), "=> 2")
  assert_eq(run("if { false then 1; false then 2 } else 3"), "=> 3")
  assert_eq(run("if @{1, 2} is @{ $a, $b } then $a + $b else 0"), "=> 3")
  assert_eq(
    run("if @{1, 2} is { @{} then 0; @{ $a, $b } then $a + $b } else 9"),
    "=> 3",
  )
  assert_eq(run("if @{1} is @{ $a, $b } then $a else 0"), "=> 0")
  assert_eq(run("if { false then 1 }"), "=> nil")
  assert_eq(run("1.{ if { false then 1 } }"), "=> nil")
  assert_eq(run("if @{1} is @{} then 1"), "=> nil")
  assert_eq(
    run("1.{ if @{0} is { @{ $a } and { $a > 0 then \"big\" } } }"),
    "=> nil",
  )
  assert_eq(run("if 2 is 2 then \"two\" else \"no\""), "=> two")
  assert_eq(run("if -3 is -3 then \"neg\" else \"no\""), "=> neg")
  assert_eq(run("if true is true then 1 else 0"), "=> 1")
  assert_eq(run("if nil is nil then 1 else 0"), "=> 1")
  assert_eq(run("if \"a\" is \"a\" then 1 else 0"), "=> 1")
  assert_eq(run("if 1 is \"1\" then 1 else 0"), "=> 0")
  assert_eq(run("1.{ if { true then self } else 5 }"), "=> 1")
}

///|
async test "UCS vector, map and alias patterns" {
  assert_eq(run("if @{} is @{} then \"empty\" else \"no\""), "=> empty")
  assert_eq(
    run("if @{1, 2} is @{ $a, ..$rest } then @{$a, $rest} else 0"),
    "=> @{1, @{2}}",
  )
  assert_eq(
    run("if @{1} is @{ $a, ..$rest } then @{$a, $rest} else 0"),
    "=> @{1, @{}}",
  )
  assert_eq(run("if @{1, 2} is @{ $a, .. } then $a else 0"), "=> 1")
  assert_eq(run("if @{} is @{ .. } then \"any\" else 0"), "=> any")
  assert_eq(
    run("if @{1, 2, 3, 4} is @{ $a, ..$mid, $d } then @{$a, $mid, $d} else 0"),
    "=> @{1, @{2, 3}, 4}",
  )
  assert_eq(
    run("if @{1, 2} is @{ $a, ..$mid, $b } then @{$a, $mid, $b} else 0"),
    "=> @{1, @{}, 2}",
  )
  assert_eq(
    run("if @{1} is @{ $a, ..$mid, $b } then @{$a, $mid, $b} else 0"),
    "=> 0",
  )
  assert_eq(
    run("if @{1, 2, 3} is @{ ..$pre, $last } then @{$pre, $last} else 0"),
    "=> @{@{1, 2}, 3}",
  )
  assert_eq(
    run("if @{1, 2, 3} is @{ $a, .., $b } then @{$a, $b} else 0"),
    "=> @{1, 3}",
  )
  assert_eq(
    run("if @{1, 2, 3} is @{ $a, ..$mid, 3 } then @{$a, $mid} else 0"),
    "=> @{1, @{2}}",
  )
  assert_eq(run("$x = 9; if @{1, 2} is @{ $x, .., 3 } then $x else $x"), "=> 9")
  assert_eq(
    run("if @{1, 2} is @{ $a, $b } as $whole then @{$whole, $a, $b} else 0"),
    "=> @{@{1, 2}, 1, 2}",
  )
  assert_eq(run("if @{1} is @{ 1 as $x } then $x else 0"), "=> 1")
  assert_eq(run("if #{\"a\": 1} is #{ \"a\": $x } then $x else 0"), "=> 1")
  assert_eq(
    run("if #{\"a\": 1, \"b\": 2} is #{ \"a\": $x, .. } then $x else 0"),
    "=> 1",
  )
  assert_eq(
    run("if #{\"a\": 1, \"b\": 2} is #{ \"a\": $x } then $x else 0"),
    "=> 0",
  )
  assert_eq(
    run("if #{\"a\": 1, \"1\": 9} is #{ \"a\": $x, 1: 9 } then $x else 0"),
    "=> 1",
  )
  assert_eq(run("if #{} is #{} then 1 else 0"), "=> 1")
}

///|
async test "UCS env patterns" {
  assert_eq(
    run("$p = { $x = 1; $y = 2 }; if $p is { $x, $y } then $x + $y else 0"),
    "=> 3",
  )
  assert_eq(
    run(
      "$p = { $x = 1; $y = 2 }; if $p is { $x = $a, $y = @{ $n } } then $a else 0",
    ),
    "=> 0",
  )
  assert_eq(
    run(
      "$p = { $x = 2; $y = 3 }; if $p is { $x + $y = 5 } then \"yes\" else \"no\"",
    ),
    "=> yes",
  )
  assert_eq(
    run(
      "$p = { $x = 2; $y = 3 }; if $p is { $x + $y = $s, $x * $y = 6 } then $s else 0",
    ),
    "=> 5",
  )
  assert_eq(
    run(
      "$box = { $value = 10; scale($k) = $value * $k }; if $box is { $value, &scale } then scale(2) else 0",
    ),
    "=> 20",
  )
  assert_eq(
    run(
      "$box = { $value = 10; scale($k) = $value * $k }; if $box is { &scale = &compute } then compute(3) else 0",
    ),
    "=> 30",
  )
  assert_eq(
    run("$p = { $x = 1; $y = 2; &f = 3 }; if $p is { $y } then $y else 0"),
    "=> 2",
  )
  assert_eq(
    run("$p = { $a = 1; $b = 2 }; if $p is { $a = $b, $b = 2 } then $b else 0"),
    "=> 1",
  )
  assert_eq(
    run(
      "$k = 10; $p = { $x = 2 }; if $p is { $x = $v, ^$k + $x = 12 } then $v else 0",
    ),
    "=> 2",
  )
  assert_eq(run("$n = 1.{ $x = 2 }; if $n is { $x } then $x else 0"), "=> 2")
  assert_eq(
    run(
      "$p = { $x = 1 }; if $p is { $x = $v } as $whole then @{$v, $whole.$x} else 0",
    ),
    "=> @{1, 1}",
  )
  assert_eq(
    run(
      "$p = { $x = 1; $y = 2 }; if @{ $p } is @{ { $x, $y } } then $x + $y else 0",
    ),
    "=> 3",
  )
  assert_eq(
    run("$p = { $x = 1 }; if $p is { { $x = 1 } then \"one\" } else \"no\""),
    "=> one",
  )
  assert_eq(
    run("$p = { $x = 1 }; if? $p is { $x = 1 } then \"one\"; \"no\""),
    "=> one",
  )
  assert_eq(
    run("$p = { $x = 1 }; if! $p is { $x = $v } else \"bad\"; $v + 1"),
    "=> 2",
  )
  assert_eq(
    run("$p = { $x = 1 }; $x = 9; if $p is { $x = $a, $x = 2 } then $a else $x"),
    "=> 9",
  )
  assert_eq(
    run(
      "$p = { $x = 1; str = { 1 / 0 }; key = { 1 / 0 }; get = { 1 / 0 } }; if $p is { $x } then $x else 0",
    ),
    "=> 1",
  )
  assert_eq(
    run(
      "$p = { $x = 1 }; if $p is { println(\"a\") = _, $x = 2, println(\"b\") = _ } then 1 else 2",
    ),
    "a\n=> 2",
  )
  assert_eq(run("if nil is { $x } then 1 else 2"), "=> 2")
  assert_eq(run("if nil is { self = nil } then 1 else 2"), "=> 2")
  assert_eq(
    run("$m = #{\"a\": nil}; if $m.[\"a\"] is { $x } then 1 else 2"),
    "=> 2",
  )
  assert_eq(run("$m = #{}; if $m.[\"a\"] is { $x } then 1 else 2"), "=> 2")
  assert_eq(run("$e = {}; if $e is { $missing = 1 } then 1 else 0"), "=> 0")
  assert_eq(
    run("$e = {}; if $e is { $missing } then $missing else 1"),
    "=> nil",
  )
  assert_eq(run("$e = {}; if $e is { $missing? } then 1 else 2"), "=> 2")
  assert_eq(run("$e = {}; if $e is { $missing = nil } then 1 else 2"), "=> 1")
}

///|
async test "UCS condition chains and nested and splits" {
  assert_eq(
    run(
      "if @{1, 2} is @{ $a, ..$rest } and $a > 0 and $a + 1 is $n then $n else 0",
    ),
    "=> 2",
  )
  assert_eq(
    run("if @{1, 2} is @{ $a, ..$rest } and $a > 5 then 1 else 2"),
    "=> 2",
  )
  assert_eq(run("if 3 is $x as $y then @{$x, $y} else 0"), "=> @{3, 3}")
  assert_eq(run("if { 1 < 2 and 2 < 3 then \"ok\" } else \"no\""), "=> ok")
  assert_eq(run("if { 1 < 2 and 2 > 3 then \"ok\" } else \"no\""), "=> no")
  assert_eq(
    run(
      "if @{1} is { @{ $a } and $a > 0 then \"pos\"; @{ $a } and $a < 0 then \"neg\" } else \"other\"",
    ),
    "=> pos",
  )
  assert_eq(
    run(
      "if @{1} is { @{ $a } and { $a > 0 then \"pos\"; else \"zero\" }; @{} then \"empty\" } else \"other\"",
    ),
    "=> pos",
  )
  assert_eq(
    run(
      "if @{0} is { @{ $a } and { $a > 0 then \"pos\"; else \"zero\" }; @{ .. } then \"fallback\" } else \"other\"",
    ),
    "=> zero",
  )
  assert_eq(
    run(
      "if @{0} is { @{ $a } and { $a > 0 then \"pos\" }; @{ .. } then \"fallback\" } else \"other\"",
    ),
    "=> fallback",
  )
  assert_eq(
    run(
      "if @{1} is { @{ $a } and { $a > 1 then \"big\"; $a == 1 then \"one\"; else \"zero\" } } else \"other\"",
    ),
    "=> one",
  )
  assert_eq(
    run(
      "$x = 9; if @{1} is { @{ $x } and $x > 5 then \"inner\"; @{ .. } then $x } else 0",
    ),
    "=> 9",
  )
}

///|
async test "UCS nested pattern splits" {
  assert_eq(
    run("if { false then 1; 42 is 43 then 2; 67 is { 1 then 3; 67 then 4; }; }"),
    "=> 4",
  )
  assert_eq(run("if true and 67 is { 1 then 3; 67 then 4 }"), "=> 4")
  assert_eq(run("if { 67 is { 1 then 3; 2 then 4 }; true then 9 }"), "=> 9")
  assert_eq(run("if { 67 is { 1 then 3; 2 then 4; else 5 } }"), "=> 5")
  assert_eq(
    run(
      "if @{1, 2} is { @{ $a, $b } and $a + $b is { 3 then \"yes\"; 4 then \"no\" } }",
    ),
    "=> yes",
  )
  assert_eq(run("if? true and 67 is { 67 then \"hit\" }; \"miss\""), "=> hit")
  assert_eq(
    run("if { true and { false then 1; 67 is { 67 then 4 } } }"),
    "=> 4",
  )
  assert_eq(
    run(
      "$p = { $x = 1; $y = 2 }; if $p is { $x, $y } and $x + $y is { 3 then \"three\"; 4 then \"four\" }",
    ),
    "=> three",
  )
  assert_eq(
    run(
      "$p = { $x = 1; $y = 2 }; if @{0} is @{ $z } and $p is { $x, $y } then $x + $y else 0",
    ),
    "=> 3",
  )
  assert_eq(
    run(
      "$p = { $x = 1; $y = 2 }; if @{0} is @{ $z } and $p is { $x } then $x else 0",
    ),
    "=> 1",
  )
}

///|
async test "UCS non-nil capture patterns" {
  assert_eq(run("if 1 is $x? then $x else 0"), "=> 1")
  assert_eq(run("if false is $x? then $x else 0"), "=> false")
  assert_eq(run("if nil is $x? then $x else 0"), "=> 0")
  assert_eq(run("if nil is $x? then 1 else 2"), "=> 2")
  assert_eq(
    run("$m = #{\"a\": 1}; if $m.[\"a\"] is $value? then $value else 0"),
    "=> 1",
  )
  assert_eq(
    run("$m = #{\"a\": nil}; if $m.[\"a\"] is $value? then $value else 0"),
    "=> 0",
  )
  assert_eq(
    run("$m = #{}; if $m.[\"a\"] is $value? then $value else 0"),
    "=> 0",
  )
  assert_eq(run("if @{1, nil} is @{ $a, $b? } then 1 else 0"), "=> 0")
  assert_eq(run("if @{1, 2} is @{ $a?, $b } then $a + $b else 0"), "=> 3")
  assert_eq(
    run("if 1 is $x? as $whole then @{$x, $whole} else 0"),
    "=> @{1, 1}",
  )
  assert_eq(run("if nil is $x? as $whole then 1 else 2"), "=> 2")
  assert_eq(run("$p = { $x = 1 }; if $p is { $x? } then $x else 0"), "=> 1")
  assert_eq(run("$p = { $x = nil }; if $p is { $x? } then 1 else 2"), "=> 2")
  assert_eq(run("$p = { $x = nil }; if $p is { $x } then 1 else 2"), "=> 1")
  assert_eq(
    run("$p = { $x = nil }; if $p is { $x = $v? } then 1 else 2"),
    "=> 2",
  )
  assert_eq(
    run("$p = { $x = 1 }; if $p is { $x = $v? } then $v else 0"),
    "=> 1",
  )
  assert_eq(run("$p = { &f = 3 }; if $p is { &f? } then &f else 0"), "=> 3")
  assert_eq(run("$p = { &f = nil }; if $p is { &f? } then 1 else 2"), "=> 2")
  assert_eq(run("if 1 is { $x? then $x } else 0"), "=> 1")
  assert_eq(run("if nil is { $x? then $x } else 0"), "=> 0")
}

///|
async test "flat if? and if! with UCS conditions" {
  assert_eq(run("if? true then \"a\"; \"b\""), "=> a")
  assert_eq(run("if? false then \"a\"; \"b\""), "=> b")
  assert_eq(run("if? { false then 1; false then 2 }; 3"), "=> 3")
  assert_eq(run("if? { false then 1; true then 2 }; 3"), "=> 2")
  assert_eq(run("if? @{1} is { @{} then 0; @{ $a } then $a + 1 }; 9"), "=> 2")
  assert_eq(run("if? @{1} is @{ $a, $b } then $a; 7"), "=> 7")
  assert_eq(run("1.{ if? true then self; 2 }"), "=> 1")
  assert_eq(run("1.{ if? false then self; 2 }"), "=> 2")
  assert_eq(run("if? true then { $x = 2; $x + 1 }; 0"), "=> 3")
  assert_eq(run("if? false then { $x = 2; $x + 1 }; 0"), "=> 0")
  assert_eq(run("if? true then 1; if? true then 2; 3"), "=> 1")
  assert_eq(run("if? false then 1; if? true then 2; 3"), "=> 2")
  assert_eq(run("$x = 5; if? @{1} is @{ $x, $y } then $x; $x"), "=> 5")
  assert_eq(run("if! true else \"bad\"; 7"), "=> 7")
  assert_eq(run("if! false else \"bad\"; 7"), "=> bad")
  assert_eq(run("if! @{1} is @{ $a } else \"bad\"; $a + 1"), "=> 2")
  assert_eq(run("if! @{1} is @{ $a, $b } else \"bad\"; $a"), "=> bad")
  assert_eq(run("1.{ if! true; 2 }"), "=> 2")
  assert_eq(run("1.{ if! false; 2 }"), "=> nil")
  assert_eq(run("if! false; 7"), "=> nil")
  assert_eq(run("if! 1 > 0 and 2 > 1 else \"bad\"; 8"), "=> 8")
  assert_eq(run("if! 1 > 0 and 2 < 1 else \"bad\"; 8"), "=> bad")
  assert_eq(run("if! true and 1 is 1 else \"bad\"; 7"), "=> 7")
  assert_eq(run("if! true and 1 is 2 else \"bad\"; 7"), "=> bad")
  assert_eq(run("if! 1 is 1 and 2 is 2 else \"bad\"; 7"), "=> 7")
  assert_eq(run("if! 1 is 2 and 2 is 2 else \"bad\"; 7"), "=> bad")
  assert_eq(
    run(
      "if? @{0} is { @{ $a } and { $a > 0 then \"pos\"; else \"zero\" } }; \"fallback\"",
    ),
    "=> zero",
  )
  assert_eq(
    run(
      "if? @{} is { @{ $a } and { $a > 0 then \"pos\"; else \"zero\" } }; \"fallback\"",
    ),
    "=> fallback",
  )
  assert_eq(run("if !true then 1 else 2"), "=> 2")
  assert_eq(run("if !false then 1 else 2"), "=> 1")
  assert_eq(run("$cond = false; if !$cond then 1 else 2"), "=> 1")
  assert_eq(run("1.{ if !true then 2 else 3 }"), "=> 3")
}

///|
async test "UCS pattern matching does not call hooks" {
  assert_eq(
    run(
      "$p = { $x = 1; str = { 1 / 0 }; key = { 1 / 0 }; get = { 1 / 0 } }; if $p is $x then 1 else 0",
    ),
    "=> 1",
  )
  assert_eq(
    run(
      "$n = 1.{ str = { 1 / 0 }; key = { 1 / 0 } }; if $n is 1 then \"num\" else \"no\"",
    ),
    "=> num",
  )
}

///|
async test "UCS syntax errors" {
  assert_true(
    syntax_error_of("if (false) 1 else 2").contains("`then` after a condition"),
  )
  assert_true(
    syntax_error_of("if? (false) { 1 }; 2").contains("`then` after a condition"),
  )
  assert_true(
    syntax_error_of("if! (true) { 1 }; 2").contains(
      "expected `else` or `;` after `if!` condition",
    ),
  )
  assert_true(
    syntax_error_of("if? true { 1 }; 2").contains("`then` after a condition"),
  )
  assert_true(
    syntax_error_of("if? true; 2").contains("`then` after a condition"),
  )
  assert_true(
    syntax_error_of("if? true then; 2").contains(
      "expected an expression after `then`",
    ),
  )
  assert_true(
    syntax_error_of("if! false else; 2").contains(
      "expected an expression after `else`",
    ),
  )
  assert_true(
    syntax_error_of("if { true then } else 2").contains(
      "expected an expression after `then`",
    ),
  )
  assert_true(
    syntax_error_of("if { true then 1 else 2 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if $x is env { $x = 1 } then 1 else 0").contains(
      "expected a pattern",
    ),
  )
  assert_true(
    syntax_error_of("if? true then 1 else 2; 3").contains(
      "`if?` uses the rest of the block as its fallback",
    ),
  )
  assert_true(
    syntax_error_of("if #{} is #{ $x: 1 } then 1 else 0").contains(
      "expected a literal map key",
    ),
  )
  assert_true(
    syntax_error_of("if @{} is @{ .., .. } then 1 else 0").contains(
      "at most one `..` is allowed in a vector pattern",
    ),
  )
  assert_true(
    syntax_error_of("if @{} is @{ ..$a, $b, ..$c } then 1 else 0").contains(
      "at most one `..` is allowed in a vector pattern",
    ),
  )
  assert_true(
    syntax_error_of("$p = { $x = 1 }; if $p is { $x = } then 1 else 0").contains(
      "expected a pattern",
    ),
  )
  assert_true(
    syntax_error_of("$p = { $x = 1 }; if $p is { $x = 1 $y = 2 } then 1 else 0").contains(
      "expected `,` or `}` in an env pattern",
    ),
  )
  assert_true(
    syntax_error_of("if @{ { } } is @{ { } } then 1 else 0").contains(
      "an env pattern needs at least one field",
    ),
  )
  assert_true(
    syntax_error_of("if! false and 1 is { 1 then 2 } else 3; 4").contains(
      "`if!` takes one condition chain; write nested branches with `if`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is !_ then 1 else 0").contains(
      "expected a pattern, found `!`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is !$x then 1 else 0").contains(
      "expected a pattern, found `!`",
    ),
  )
}

///|
async test "UCS branches keep tail calls flat" {
  assert_eq(
    run(
      "down($n, $acc = 0) = if $n == 0 then $acc else down($n - 1, $acc + $n); down(10000)",
    ),
    "=> 50005000",
  )
}

///|
async test "or patterns and with defaults" {
  assert_eq(run("if 2 is 1 | 2 then \"a\" else \"b\""), "=> a")
  assert_eq(run("if 3 is 1 | 2 then \"a\" else \"b\""), "=> b")
  // Alternatives are ordered and failed captures are rolled back.
  assert_eq(
    run("if @{1, 3} is @{ $a, 2 } | @{ $b, .. } then @{$a, $b} else 0"),
    "=> @{nil, 1}",
  )
  // Alternatives may bind different names; unbound names read the frame.
  assert_eq(run("$x = 5; if 1 is 1 | $x then $x else 0"), "=> 5")
  assert_eq(run("if 1 is $x | (nil with $x = 0) then $x else 99"), "=> 1")
  assert_eq(run("if nil is $x? | (nil with $x = 0) then $x else 99"), "=> 0")
  assert_eq(
    run("if nil is true | (nil with $x = 1, &f = 2) then @{$x, &f} else 0"),
    "=> @{1, 2}",
  )
  assert_eq(
    run("if nil is 1 | (nil as $v with $x = 0) then @{$v, $x} else 0"),
    "=> @{nil, 0}",
  )
  // Defaults are evaluated in the surrounding frame, left to right.
  assert_eq(
    run("$base = 40; if nil is true | (nil with $x = $base + 2) then $x else 0"),
    "=> 42",
  )
  assert_eq(
    run(
      "$y = 9; if nil is true | (nil with $x = $y, $y = 1) then @{$x, $y} else 0",
    ),
    "=> @{9, 1}",
  )
  assert_eq(
    run(
      "$e = { $k = 1 }; if $e is true | ({ $k = $v } with $x = $a) then @{$x, $v} else 0",
    ),
    "=> @{nil, 1}",
  )
  assert_eq(
    run("$x = 7; if nil is true | (nil with $x = 0) then $x else 9"),
    "=> 0",
  )
  // Defaults run only when their alternative is selected.
  assert_eq(
    run(
      "note($w) = { println($w); $w }; if 1 is 1 | (2 with $x = note(\"default\")) then 0 else 1",
    ),
    "=> 0",
  )
  assert_eq(
    run(
      "note($w) = { println($w); $w }; if nil is 1 | (nil with $x = note(\"default\")) then $x else 1",
    ),
    "default\n=> default",
  )
  assert_eq(
    run("if nil is true | (nil with $x = 1) | (nil with $x = 2) then $x else 0"),
    "=> 1",
  )
  // `as` binds one alternative; parentheses bind the whole choice.
  assert_eq(run("if 2 is (1 | 2) as $x then $x else 0"), "=> 2")
  assert_eq(run("if 1 is 1 | 2 as $x then $x else 0"), "=> nil")
  // A failed `and` condition does not retry another alternative.
  assert_eq(run("$x = 5; if 1 is 1 | $x and $x == 1 then 1 else 2"), "=> 2")
  // Or patterns nest in every pattern position.
  assert_eq(run("if @{1, 5} is @{ 1 | 2, $x } then $x else 0"), "=> 5")
  assert_eq(
    run("if #{\"a\": 2} is #{ \"a\": 1 | 2 } then \"yes\" else \"no\""),
    "=> yes",
  )
  assert_eq(
    run("$e = { $x = 2 }; if $e is { $x = 1 | 2 } then 1 else 0"),
    "=> 1",
  )
  assert_eq(
    run(
      "$e = { $kind = \"b\" }; if $e is { $kind = \"a\" } | { $kind = \"b\" } then \"yes\" else \"no\"",
    ),
    "=> yes",
  )
  assert_eq(run("if 2 is { 1 | 2 then \"yes\" } else \"no\""), "=> yes")
  assert_eq(run("if nil is { $x } | nil then 1 else 2"), "=> 1")
  assert_eq(run("if? 2 is 1 | 2 then \"hit\"; \"miss\""), "=> hit")
  assert_eq(run("if! 3 is 1 | 2 else \"miss\"; \"hit\""), "=> miss")
  // Syntax errors around alternatives and `with`.
  assert_true(
    syntax_error_of("if nil is true | (nil with $x = 1, $x = 2) then 1 else 0").contains(
      "duplicate binding `$x` in `with`",
    ),
  )
  assert_true(
    syntax_error_of("if @{1} is true | (@{ $x } with $x = 0) then 1 else 0").contains(
      "`with` cannot bind `$x`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is (1 with $y = 2) then 1").contains(
      "`with` is only allowed on an alternative of `|`",
    ),
  )
  assert_true(
    syntax_error_of("if 2 is 1 | then 2").contains("expected a pattern"),
  )
  assert_true(
    syntax_error_of("if 2 is 1 | (2 with) then 2").contains(
      "expected a `$` or `&` name after `with`",
    ),
  )
  assert_true(
    syntax_error_of("if 2 is 1 | (2 with $x = 1,) then 2").contains(
      "expected a `$` or `&` name after `with`",
    ),
  )
  assert_true(
    syntax_error_of("1 | 2").contains("expected `;` between statements"),
  )
}

///|
async test "UCS literal map keys and pattern mismatches" {
  assert_eq(run("if false is false then 1 else 0"), "=> 1")
  assert_eq(
    run(
      "if #{nil: \"n\", true: \"t\", false: \"f\", -1: \"neg\"} is #{nil: $a, true: $b, false: $c, -1: $d} then @{$a, $b, $c, $d} else 0",
    ),
    "=> @{n, t, f, neg}",
  )
  assert_eq(run("if #{\"a\": 1} is #{\"b\": $x} then 1 else 0"), "=> 0")
  assert_eq(run("if #{\"a\": 1} is #{\"a\": 2} then 1 else 0"), "=> 0")
  assert_eq(run("if 1 is #{} then 1 else 0"), "=> 0")
  assert_eq(run("if @{1, 2} is @{ .._ } then \"any\" else 0"), "=> any")
  assert_eq(run("if 1 is (2 with $x = 3) | 1 then 1 else 0"), "=> 1")
  assert_eq(run("if 1 is true | ((1 | 2) with $y = 0) then 1 else 0"), "=> 1")
}

///|
async test "UCS pattern syntax errors and unfinished input" {
  assert_true(
    syntax_error_of("if 1 is -$x then 1 else 0").contains(
      "expected a number after `-` in a pattern",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is 1 as &f then 1 else 0").contains(
      "expected a `$` name after `as`",
    ),
  )
  assert_true(
    syntax_error_of("if #{} is #{ -$x: 1 } then 1 else 0").contains(
      "expected a number after `-` in a map pattern key",
    ),
  )
  assert_true(
    syntax_error_of("if #{} is #{ .., \"a\": 1 } then 1 else 0").contains(
      "`..` must be the last item in a map pattern",
    ),
  )
  assert_true(
    syntax_error_of("if #{} is #{ \"a\": 1 \"b\": 2 } then 1 else 0").contains(
      "expected `,` or `}` in map pattern",
    ),
  )
  assert_true(
    syntax_error_of("if @{} is @{ $x $y } then 1 else 0").contains(
      "expected `,` or `}` in vector pattern",
    ),
  )
  assert_true(
    syntax_error_of("$e = { $x = 1 }; if $e is { , $x } then 1 else 0").contains(
      "expected a field in an env pattern",
    ),
  )
  assert_true(
    syntax_error_of("if { true then 1 false then 2 }").contains(
      "expected `;` or `}` in branch block",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { 1 then 2 3 then 4 }").contains(
      "expected `;` or `}` in pattern branch block",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { else 2 }").contains(
      "expected a pattern branch before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if! 1 is { 1 then 2 } else 3; 4").contains(
      "`if!` takes one condition chain; write nested branches with `if`",
    ),
  )
  assert_true(
    syntax_error_of("if! true and { true then 1 } else 3; 4").contains(
      "`if!` takes one condition chain; write nested branches with `if`",
    ),
  )
  assert_true(
    syntax_error_of(
      "if @{1} is true | (@{ $a, ..$rest, $b } with $a = 0) then 1 else 0",
    ).contains("`with` cannot bind `$a`"),
  )
  assert_true(
    syntax_error_of(
      "if @{} is true | (@{ $a, ..$rest, $b } with $rest = 0) then 1 else 0",
    ).contains("`with` cannot bind `$rest`"),
  )
  assert_true(
    syntax_error_of(
      "if #{\"a\": 1} is true | (#{ \"a\": $x } with $x = 0) then 1 else 0",
    ).contains("`with` cannot bind `$x`"),
  )
  assert_true(
    syntax_error_of("if 1 is ((nil with $a = 1) with $b = 2) then 1 else 0").contains(
      "`with` is only allowed on an alternative of `|`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is").contains(
      "expected a pattern, found end of input",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is (1 with").contains(
      "expected a binding after `with`",
    ),
  )
  assert_true(
    syntax_error_of("$e = { $x = 1 }; if $e is { $x = 1").contains(
      "unclosed env pattern",
    ),
  )
  assert_true(
    syntax_error_of("$e = { $x = 1 }; if $e is { $x,").contains(
      "unclosed env pattern",
    ),
  )
  assert_true(
    syntax_error_of("if @{} is @{").contains("unclosed vector pattern"),
  )
  assert_true(
    syntax_error_of("if @{} is @{ $x").contains("unclosed vector pattern"),
  )
  assert_true(syntax_error_of("if #{} is #{").contains("unclosed map pattern"))
  assert_true(
    syntax_error_of("if #{} is #{ \"a\": 1").contains("unclosed map pattern"),
  )
  assert_true(
    syntax_error_of("if { true then 1").contains("unclosed branch block"),
  )
  assert_true(
    syntax_error_of("if { true then 1;").contains("unclosed branch block"),
  )
  assert_true(
    syntax_error_of("if 1 is { 1 then 2").contains(
      "unclosed pattern branch block",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { 1 then 2;").contains(
      "unclosed pattern branch block",
    ),
  )
  assert_true(
    syntax_error_of("if { true then 1; else 2").contains(
      "unclosed branch block",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { 1 then 2; else 3").contains(
      "unclosed pattern branch block",
    ),
  )
  assert_true(
    syntax_error_of("if true").contains(
      "expected `then` after a condition, found end of input",
    ),
  )
  assert_true(
    syntax_error_of("if true then").contains(
      "expected an expression after `then`",
    ),
  )
  assert_true(
    syntax_error_of("if! true").contains(
      "expected `else` or `;` after `if!` condition",
    ),
  )
}

///|
async test "UCS branch blocks keep tail calls flat" {
  assert_eq(
    run(
      "down($n, $acc = 0) = if { $n == 0 then $acc; true then down($n - 1, $acc + $n) }; down(10000)",
    ),
    "=> 50005000",
  )
}

///|
async test "UCS env pattern field expressions can index and read" {
  assert_eq(
    run("$e = { $xs = @{7} }; if $e is { $xs.[0] = $v } then $v else 0"),
    "=> 7",
  )
}

///|
async test "UCS nested with default placement and map pattern incompleteness" {
  assert_true(
    syntax_error_of(
      "if 1 is ((nil with $a = 1) | true with $b = 2) then 1 else 0",
    ).contains("`with` is only allowed on an alternative of `|`"),
  )
  assert_true(
    syntax_error_of("if #{} is #{ ..").contains("unclosed map pattern"),
  )
}

///|
async test "UCS with placement rejects nested patterns inside alternatives and collections" {
  let message = "`with` is only allowed on an alternative of `|`"
  for
    source in [
      "if 1 is true | ((nil with $a = 1) with $b = 2) then 1 else 0", "if 1 is true | @{ (nil with $a = 1) } then 1 else 0",
      "if 1 is true | @{ $x, ..$rest, (nil with $a = 1) } then 1 else 0", "if 1 is true | #{ \"k\": (nil with $a = 1) } then 1 else 0",
      "if 1 is true | { $k = (nil with $a = 1) } then 1 else 0",
    ] {
    assert_true(syntax_error_of(source).contains(message))
  }
}

///|
async test "UCS else placement follows the split" {
  assert_eq(
    run(
      "parity($n) = if { $n < 0 then \"negative\"; $n % 2 is { 0 then \"even\"; else \"odd\" } }; @{parity(-1), parity(0), parity(3)}",
    ),
    "=> @{negative, even, odd}",
  )
  assert_eq(
    run(
      "parity($n) = if { $n < 0 then \"negative\"; $n % 2 is 0 then \"even\" } else \"odd\"; @{parity(-1), parity(0), parity(3)}",
    ),
    "=> @{negative, even, odd}",
  )
  assert_eq(
    run("if @{1} is { @{0} then \"zero\"; else \"other\" }"),
    "=> other",
  )
  assert_eq(run("if @{0} is { @{0} then \"zero\"; else \"other\" }"), "=> zero")
  assert_eq(run("if true and { false then 1; else 2 }"), "=> 2")
  assert_eq(run("if true and { true then 1; else 2 }"), "=> 1")
  assert_eq(run("if false and { false then 1; else 2 } else 3"), "=> 3")
  assert_eq(run("if false and { true then 1 } else 2"), "=> 2")
  assert_eq(run("if true and { false then 1 } else 2"), "=> 2")
  assert_eq(run("if true and { true then 1 } else 2"), "=> 1")
  assert_eq(run("if true and { false then 1 }"), "=> nil")
  assert_eq(run("if @{1} is { @{0} then \"zero\" } else \"other\""), "=> other")
  assert_eq(
    run("if @{1} is { @{0} then \"zero\"; else \"inner\" } else \"outer\""),
    "=> inner",
  )
  assert_eq(run("if false and true then 1 else 2"), "=> 2")
  assert_eq(run("if! @{1} is @{ $a } and $a > 0 else \"bad\"; $a"), "=> 1")
  assert_eq(run("if! @{0} is @{ $a } and $a > 0 else \"bad\"; $a"), "=> bad")
  // Brace-less is/and shorthands do not own an else inside an if block.
  assert_eq(run("if { true then 1; else 2 }"), "=> 1")
  assert_eq(run("if { false then 1; else 2 }"), "=> 2")
  assert_eq(run("if { false then 1; false then 2; else 3 }"), "=> 3")
  assert_eq(run("if { false then 1; else 2 } else 3"), "=> 2")
  assert_eq(run("if { false then 1 } else 3"), "=> 3")
  assert_eq(run("if { true then 1; else 2 } else 3"), "=> 1")
  assert_eq(run("$x = 1; if $x is { 0 then 1 } else 3"), "=> 3")
  assert_eq(run("$x = 0; if $x is { 0 then 1 } else 3"), "=> 1")
  assert_eq(run("$x = 1; if $x is { 0 then 1; else 2 } else 3"), "=> 2")
  assert_eq(run("if false and { false then 1; else 4 } else 2"), "=> 2")
  assert_eq(run("if true and { false then 1; else 4 } else 2"), "=> 4")
  assert_true(
    syntax_error_of(
      "if { $n < 0 then \"negative\"; $n % 2 is 0 then \"even\" else \"odd\" }",
    ).contains("expected `;` before `else`"),
  )
  assert_true(
    syntax_error_of("if { true and false then 1 else 2 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if { true then 1 else 2 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { 1 then 2 else 3 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if true and { false then 1 else 2 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_true(
    syntax_error_of("if 1 is { true then 1; else 2; false then 3 }").contains(
      "`else` must be the last clause in a pattern branch block",
    ),
  )
  assert_true(
    syntax_error_of("if { true then 1; else 2; false then 3 }").contains(
      "`else` must be the last clause in a branch block",
    ),
  )
  assert_true(
    syntax_error_of("if { else 2 }").contains("expected a branch before `else`"),
  )
}

///|
async test "UCS flat-if adjacency and reserved name edges" {
  assert_eq(run("if ! true then 1 else 2"), "=> 2")
  assert_eq(run("if !false then 1 else 2"), "=> 1")
  assert_eq(run("if!true else \"bad\"; 7"), "=> 7")
  assert_true(
    syntax_error_of("if { 67 is { 1 then 3; 2 then 4 } else 5 }").contains(
      "expected `;` before `else`",
    ),
  )
  assert_eq(
    run(
      "$with = 1; $is = 2; $and = 3; $then = 4; $as = 5; $with + $is + $and + $then + $as",
    ),
    "=> 15",
  )
}
