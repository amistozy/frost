# Frost

A language with first-class environments, immutable data and UCS-style pattern matching.

Frost is small; this page covers only what sets it apart. [SPEC.md](SPEC.md) is
the normative specification, and [examples/](examples) holds runnable programs.

## Quick start

```text
moon run cmd/main -- examples/tour.frost   # run one example
moon run cmd/examples                      # run all examples

moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print
moon run cmd/main                          # start the REPL

moon test                                  # run the test suite
```

## First-class environments

An environment — a set of names bound to values — is an ordinary value. Every
value is a payload plus an optional scope, so fields, methods and namespaces are
just names attached to a value, and any value can carry them. `$x` reads a
value, `&f` reads a callable name, and a bare `f` calls it (with no arguments
when no parentheses follow).

Code runs in a frame around a subject (`self`). A dot opens a frame on its
receiver, and a block answers its last expression or, when it ends in bindings,
its subject with those names added to its scope. `self = value` and `[i] = value`
switch the subject; a receiver of `nil` resolves to the current `self` (so
`nil.{ ... }` is `self.{ ... }` and `self = nil` is `self = self`); a normal
lookup checks the block, the subject's scope, then the builtins, then `nil`,
while `^` reads the caller's names explicitly.

```frost
$x = 1;
$p = { $x = 10; $xs = @{1, 2} };

$p.$xs.[0] += 5;

> @{{ $x = 2; $x }, $x, $p.$xs, $p.{ $x }};
// @{2, 1, @{6, 2}, 10}

$n = nil;
$n.$x = 1;

> $n.type; // env: attaching a name to nil gives an env
```

### Dynamic functions and callable values

A plain call is dynamic: it extends the caller's frame with the parameters.
Reading a function as a value (`&f`) instead wraps it into a callable value
carrying the current value and scope snapshot with `&call` bound, so passing a
function around captures the scope where it was read. A lambda
`{ $x -> body }` is sugar for the current value with `call($x) = body`, and
`$e.{ $x -> body }` closes over `$e`. Trailing blocks become lambda arguments,
and `$x, $y <- f(a); rest` means `f(a) { $x, $y -> rest }`. Tail calls run in
constant stack space.

```frost
$x = 2;
foo = $x;
show = { $x = 42; foo };

> show; // 42: a direct call sees the caller's $x

$x = "global";
who = $x;
bar(&f) = { $x = "local"; f };

> bar(&who); // global: &who captured the scope where it was read

$e = { $x = 10 };
&g = $e.{ $y -> $x + $y };

> g(5); // 15: the dot lambda closed over $e
```

### Protocols are scope bindings

Display, equality and order, arithmetic, calls and indexing dispatch through
names in a value's scope: `str`, `key`, `add`/`sub`/`mul`/`div`/`mod`, `neg`,
`call`, `get` and `set`. Defining one of them in a scope extends the value
without any class or trait system. Hooks are ordinary definitions called with
positional arguments in a frame on the value; `str` must answer a string,
`get`/`set` are resolved by normal lookup in the current frame, and `set`'s
answer becomes the new subject. Section 9.2 of [SPEC.md](SPEC.md) gives the
full contracts and error texts.

```frost
$p = {
  $x = 1;
  str = "p("($x)")";
  add($o) = $x + $o;
  key = $x;
};

> @{$p, $p + 1, $p == 1, $p < 2}; // @{p(1), 2, true, true}

$base = { step = "base" };
$child = $base.{ step = "child" };

> $child.step; // child
```

## Immutable data

Values are immutable and collections are persistent. Update syntax rebuilds the
value along a path without mutating the old one. In a binding list every
right-hand side and path index sees the frame the statement started in, while
writes apply left to right, so updates compose.

```frost
$xs = @{1, 2, 3};
$ys = $xs.{[0] = [2], [2] = [0]};

> @{$xs, $ys}; // @{@{1, 2, 3}, @{3, 2, 1}}
```

## UCS-style pattern matching conditionals

`if`, `is` and `and` are split points that nest freely. Conditions are joined by
`and`; an `expr is pattern` atom captures for later conditions and the branch.
`else` follows the closing brace of its own split, and a nested split without
`else` falls through to the next enclosing branch. `if? <branch>; rest` uses the
rest of the block as fallback, and `if! <condition> [else fallback]; rest` runs
`rest` on success with captures in scope.

Patterns include literals, `$x`/`!$x` captures, vector patterns with `..$rest`,
map patterns with a trailing `..`, always-partial env patterns
`{ expr = pattern, ... }` whose fields evaluate in a frame on the matched value,
or-patterns `p1 | p2` with `(p with $x = expr)` defaults, and `as`. Literal,
vector and map patterns are pure structural checks and never run hooks.

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";

> @{describe(-1), describe(0), describe(1)};
// @{negative, zero, positive}

$point = { $x = 2; $y = 3 };

> if $point is { $x, $y = $n, $x + $y = 5 } then $n else 0; // 3
```

```frost
parity($n) = if {
  $n < 0 then "negative";
  $n % 2 is { 0 then "even"; _ then "odd" }
};

> @{parity(-1), parity(0), parity(3)}; // @{negative, even, odd}

sign($n) = {
  if! $n < 0 else "non-negative";
  "negative"
};

> @{sign(-1), sign(1)}; // @{negative, non-negative}
```

## Modules are values

A module path is an expression: `./math` evaluates to the module's value, often
an environment namespace from a module ending in bindings. An env pattern
destructures it. Modules are cached per interpreter and cycles are errors; an
error inside a module is located in that module's own source, labelled with the
module's id, with the import chain in the message.

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;

> $math.add(2, 3);

if! ./math is { $pi, &add };
> add(4, 5);
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
