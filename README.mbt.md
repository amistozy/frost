# Frost

Frost is a small language built around three ideas: first-class environments,
immutable data, and UCS-style pattern matching conditionals. It is dynamically
typed and dynamically scoped for plain functions, while callable values capture
their scope.

[SPEC.md](SPEC.md) is the normative specification, and [examples/](examples)
holds runnable programs.

## Quick start

```text
moon run cmd/main -- examples/tour.frost   # run one example
moon run cmd/examples                      # run all examples

moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print
moon run cmd/main                          # start the REPL

moon test                                  # run the test suite
```

## Environments and frames

Every value is a payload plus an optional **scope** overlay. An environment is
just a value whose payload is a scope, so fields, methods, namespaces and plain
data share one representation: attaching a name to any non-`nil` value extends
its scope without changing its payload or type. Attaching a name to `nil`
produces an `env` value.

`$x` names a value slot and `&f` names a callable slot; a bare `f` calls `&f`
with no arguments. Code runs in a frame around a **subject** (`self`):

- A block binds names in the frame's `own` table; its answer is its last
  statement's value, or the current subject with its own names attached when it
  ends in bindings.
- A dot opens a frame whose subject is the receiver and whose scope is the
  receiver's scope. `receiver.f(args)` is `receiver.{ f(args) }`,
  `receiver.$x` reads a field, and `receiver.[i]` is `receiver.{ get(i) }`.
- Lookup checks the frame's own names, then the subject's scope, then host
  operations registered with `register_async_op`, then the builtins, then
  answers `nil`. `^name` reads the caller's names through the ambient table
  instead.
- `self = value` or `[i] = value` switches the subject; a `nil` receiver or a
  `nil` assigned value resolves to the current `self`, so `self = nil` is
  `self = self`.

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

## Immutable data and update paths

Vectors, maps and environments are immutable and persistent. Update syntax
rebuilds the value along a path and leaves the old value unchanged. In a binding
list, every right-hand side and path index is evaluated in the frame where the
statement started, then the writes apply left to right, so updates compose.

```frost
$xs = @{1, 2, 3};
$ys = $xs.{[0] = [2], [2] = [0]};

> @{$xs, $ys}; // @{@{1, 2, 3}, @{3, 2, 1}}
```

## Functions and closures

A direct call to a plain function is dynamic: it extends the caller's frame
with the parameters. Reading a function as a value (`&f`) wraps it into a
callable value carrying the current payload and scope snapshot with `&call`
bound, so passing it around captures the scope where it was read.

A lambda `{ $x -> body }` is sugar for the current value with
`call($x) = body`, and `$e.{ $x -> body }` closes over `$e`. Trailing blocks
become lambda arguments, and `$x, $y <- f(a); rest` is sugar for
`f(a) { $x, $y -> rest }`. Tail calls use constant stack space.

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

## Strings and interpolation

String literals concatenate when adjacent, and `(expr)` holes can follow a
literal or another hole. Whitespace and comments between pieces are ignored;
write newlines in the value as `\n` or `\r\n`. `?{...}` labels each expression
with its own source text.

```frost
$name = "Frost";
$version = 1;

> "Welcome to "($name)" "($version); // Welcome to Frost 1
> ?{ 1 + 2, $name };                 // {1 + 2 = 3, $name = Frost}
```

## Pattern matching and conditionals

`if`, `is` and `and` are split points that nest freely. An `expr is pattern`
condition evaluates `expr` once and binds pattern captures for later conditions
and the branch body. Branches in `if { ... }` are tried in order; a nested split
without `else` falls through to the next enclosing branch, and an `if` with no
matching branch and no `else` answers `nil`. `if? <branch>; rest` keeps the
matching branch inline with `rest` as fallback, while
`if! <condition> [else fallback]; rest` runs `rest` on success with captures in
scope.

Patterns include literals, `$x`/`&f` captures, non-`nil` captures `$x?`/`&f?`,
vector patterns with `..$rest`, map patterns with `..`, always-partial env
patterns `{ expr = pattern, ... }` whose fields evaluate in a frame on the
matched value, or-patterns `p1 | p2` with `(p with $x = expr)` defaults, and
`as`. Literal, vector and map patterns are pure structural checks and never run
hooks.

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";

> @{describe(-1), describe(0), describe(1)};
// @{negative, zero, positive}

$point = { $x = 2; $y = 3 };

> if $point is { $x, $y = $n, $x + $y = 5 } then $n else 0; // 3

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

## Protocols are scope bindings

Display, equality and ordering, arithmetic, calls and indexing dispatch through
names in a value's scope: `str`, `key`, `add`/`sub`/`mul`/`div`/`mod`, `neg`,
`call`, `get` and `set`. Defining one in a scope extends the value without a
class or trait system. Hooks are ordinary definitions called with positional
arguments in a frame on the value; `&str` must answer a string, `&key` feeds
env equality/ordering, `get`/`set` resolve by normal lookup, and `&set`'s answer
becomes the frame's new subject. Section 9.2 of [SPEC.md](SPEC.md) gives the
complete contracts and error texts.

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

## Recoverable failures

Operations that can fail end in `nil` instead of raising. `fail($message)`
records the rendered message in the interpreter's error slot and answers `nil`;
`why` reads the most recent recorded text, or `nil` when the slot is empty.
Success, `why` and pattern matching do not clear the slot, so `why` explains the
latest recorded failure, not every `nil` result. Synchronous code and root
continuations share the root slot; each spawned task has its own slot, and a
failed child transfers its reason to the joining task just before the parent's
continuation runs. When a runtime error is rendered, the root slot text is
appended as a `last failure:` line.

```frost
div($x, $y) =
  if $y == 0
  then fail("division by zero")
  else $x / $y;

test($x, $y) =
  if div($x, $y) is $v?
  then "result: "($v)
  else "error: "(why);

> test(6, 2); // result: 3
> test(1, 0); // error: division by zero
```

## Tasks and asynchronous continuations

Frost calls asynchronous code with explicit continuations: a CPS function takes
its continuation as its last parameter, a continuation receives one result
value, and `<-` passes the rest of the block as the final argument. There is no
hidden rewriting. `sleep($ms, &k)` queues a timer on the interpreter's virtual
clock, `spawn { &done -> ... }` queues a child task with its own error slot, and
`join($t)` / `await($t)` resume the waiting task when the child completes. A
failed child passes `nil` and transfers its failure text to the parent; use
`why` in the continuation to read it. `yield(&k)` yields to the ready queue and
`cancel($t)` abandons a pending task. Task handles are opaque values of type
`task`.

A host can add its own CPS operation with
`Interpreter::register_async_op(name, handler)`: the handler receives the
arguments before the continuation and a completion callback taking
`AsyncOk(value)` or `AsyncFailed(reason)`. `Interpreter::eval` drives the
scheduler until idle after the root program; hosts with deferred completions
can call `step()` or `run_until_idle()` when their operation finishes.

```frost
fetch($url, &k) = {
  if! $url.has_prefix("https://") else k(fail("invalid url"));
  $tick <- sleep(10);
  k("body: " + $url)
};

report($url, &k) = {
  $body <- fetch($url);
  if $body is $b? then k("ok: "($b)) else k("error: "(why))
};

both($left, $right, &k) = {
  $t1 = spawn { &done -> $v <- fetch($left); done($v) };
  $t2 = spawn { &done -> $w <- fetch($right); done($w) };
  $x <- join($t1);
  $y <- await($t2);
  if $x is $p? and $y is $q? then k(@{$p, $q}) else k(nil)
};

report("http://bad") { $text -> > $text }; // error: invalid url
both("https://a", "https://b") { $pair -> > $pair };
// @{body: https://a, body: https://b}
```

## Modules are values

A module path expression such as `./math` evaluates to the module's value,
often an environment namespace from a module ending in bindings. Modules are
cached per interpreter; circular imports and failures inside a module report an
error located in the module's own source, labelled with its canonical id and
import chain.

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;

> $math.add(2, 3);

if! ./math is { $pi, &add };
> add(4, 5);
```

## License

Apache License 2.0. See [LICENSE](LICENSE).
