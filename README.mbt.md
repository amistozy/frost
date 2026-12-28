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
moon run cmd/host_demo                     # run host embedding demo

moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print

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
- Lookup checks the frame's own names, then the subject's scope, then the
  shared builtin table (including async builtins), then answers `nil`. `^name`
  reads the caller's names through the ambient table instead.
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
latest recorded failure, not every `nil` result. When a runtime error is
rendered, the slot text is appended as a `last failure:` line.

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

## Files

`read_text($path)`, `write_text($path, $text)`, `exists($path)` and
`read_dir($path)` are synchronous builtins in the shared builtin table, backed
by `moonbitlang/x/fs`:

```frost
write_text("notes.txt", "hello");
$text = read_text("notes.txt");
$found = exists("notes.txt");
$names = read_dir(".");
> @{$text, $found, $names.contains("notes.txt")}
```

`read_text` answers the file text as a string, `write_text` writes UTF-8 text
and answers `nil`, `exists` answers a boolean, and `read_dir` answers a vector
of entry names as strings. Wrong argument shapes and filesystem errors raise
runtime errors.

## Async operations

Async operations use explicit continuations. The continuation statement
`$value <- op(args); rest` is sugar for `op(args) { $value -> rest }`: the
evaluator stays synchronous and the continuation runs when the operation
completes. No host registration is involved; every async operation is a builtin
in the shared builtin table:

```frost
> "starting";
<- sleep(1);
> "after sleep";
```

`Interpreter::eval_async` is the interpreter's evaluation entry point: it runs
the program inside MoonBit's async runtime and waits for pending operations and
spawned tasks. A failed operation records its reason in the current task's
error slot, resumes its continuation with `nil`, and lets `why` explain it.

One-shot host operations use the same continuation form.
`run_process($command, $args)` runs a child process with empty stdin, collects
stdout and stderr, and answers an env with `$code`, `$stdout` and `$stderr`;
`$args` is a vector of strings. `http_get($url)` performs an HTTP GET and
answers an env with `$status` and `$body` (the decoded response text).
Operational failures record their reason in the error slot and resume with
`nil`.

```frost
$result <- run_process("moon", @{"version"});
$page <- http_get("http://example.com/");
> @{$result.$code, $page.$status};
```

`spawn` provides concurrent tasks on top of the same runtime. `spawn` returns
an opaque `task` handle; its body receives a callback parameter `&k` and calls
`k(result)` when finished. Spawn tasks before waiting so their work can
overlap; their prints interleave while each task is suspended:

```frost
$first = spawn { &k ->
  > "first: start";
  <- yield;
  > "first: resume";
  k(21 * 2)
};
$second = spawn { &k ->
  > "second: start";
  <- yield;
  > "second: resume";
  k("hello")
};
> "main: waiting";

$number <- $first.wait;
$message <- $second.wait;
> @{$number, $message};
```

Task handles also control task lifetime: `$task.cancel` fails a running task
with `task cancelled`, cancels its pending operation and child tasks, and wakes
its waiters with `nil`. `$task.wait_timeout($ms)` waits like `.wait`, but resumes
with `nil` and `wait timed out` if the task does not finish in `$ms`
milliseconds; it does not cancel the task. `wait_any($tasks)` waits for the
first completed task in a non-empty vector and resumes with an env holding
`$task` and `$value` on success, or with `nil` and the transferred failure
reason when that task failed.

Every interpreter includes callback-style built-in async operations:
`sleep($ms)`, `yield`, `run_process($command, $args)`, `http_get($url)` and
`wait_any($tasks)`. Task handles provide `$task.wait`, `$task.cancel` and
`$task.wait_timeout($ms)`. Operations and waits take the continuation as their
last Frost argument and are normally written with `<-`; ordinary frame bindings
can shadow their names.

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

## Hosting Frost

MoonBit applications can embed an interpreter with explicit capabilities and
resource budgets through `Interpreter::builder()`:

```moonbit nocheck
///|
let interpreter = @frost.Interpreter::builder()
  .with_loader(loader)
  .allow_filesystem_in("data")
  .add_function("double", args => {
    guard args.length() == 1 else { return Err("`double` expects 1 argument") }
    guard args[0].as_number() is Some(n) else {
      return Err("`double` expects a number")
    }
    Ok(@frost.Value::number(n * 2.0))
  })
  .add_context_function("kind", call => {
    Ok(@frost.Value::string(call.receiver.type_name()))
  })
  .timeout_ms(1000)
  .output_limit(1_000_000)
  .build()
```

The builder starts with the pure language builtins only; grant
`allow_filesystem`, `allow_filesystem_in(root)`, `allow_process`, `allow_http`
or `allow_all`. Host functions are registered with `add_function` and
`add_async_function`, return `Result[Value, String]`, and can replace a builtin
of the same name. `add_context_function` and `add_async_context_function`
receive a `HostCall` with the effective `receiver` (`self`: the dot's value, or
the calling frame's subject for a plain call) and positional `arguments`.
Synchronous host failures raise a runtime error at the call site by default;
`host_error_mode(HostErrorMode::Recoverable)` instead records the reason in the
calling task's error slot, readable through `why`, and answers `nil`. Values can
be built and read with `Value::from_array`, `Value::from_map`,
`Value::from_env`, `Value::as_vector`, `Value::as_map` and `Value::as_env`;
environment slots use the language spellings `$x` and `&f`. `Value::to_json`,
`Value::from_json`, `Value::to_json_string` and `Value::from_json_string`
convert between Frost data and `moonbitlang/core/json` values. Budgets include
`step_limit`, `timeout_ms`, `output_limit` and `Interpreter::cancel`;
exceeding a budget raises a runtime error, anchored at the node being evaluated
or the last evaluated node when a pending operation times out. A runnable
embedding example lives in
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt); run it with
`moon run cmd/host_demo`.

## License

Apache License 2.0. See [LICENSE](LICENSE).
