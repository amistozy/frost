# Frost

Frost is a small, dynamically typed language designed to be easy to embed in
MoonBit applications. Its core ideas are:

- **First-class environments.** Every value is a payload with an optional scope
  overlay, so fields, methods, namespaces and environments share one
  representation.
- **Persistent immutable data.** Vectors, maps and environments are immutable;
  updates rebuild a path and leave the old value intact.
- **UCS-style pattern conditionals.** `if`, `is` and `and` are split points that
  nest freely and bind captures only on success.
- **Dynamic scope and closures.** Direct calls to plain functions are
  dynamically scoped; reading `&f` as a value captures the current scope.
- **Explicit-continuation async.** `$x <- op(args); rest` suspends without
  making the interpreter asynchronous, with structured tasks, timeouts and
  built-in process, HTTP and filesystem operations.
- **A host embedding API.** `Interpreter::builder()` exposes capability grants,
  custom host functions with call context, recoverable failures, resource
  budgets and JSON conversion helpers.

[SPEC.md](SPEC.md) is the normative language specification,
[examples/](examples) contains runnable Frost programs,
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt) is a runnable MoonBit embedding
example, and [CHANGELOG.md](CHANGELOG.md) lists release notes.

## Quick start

Requires a MoonBit toolchain. The module name is `amistozy/frost` and the only
external dependency is `moonbitlang/x`.

```text
moon run cmd/main -- examples/tour.frost   # run one example
moon run cmd/examples                      # run all examples
moon run cmd/host_demo                     # run host embedding demo

moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print
moon test                                  # run the test suite
moon run cmd/golden                        # replay CLI golden cases
```

## Language tour

### Values, environments and frames

Every value is a payload plus an optional **scope** overlay. An environment is
just a value whose payload is a scope, so fields, methods, namespaces and plain
data share one representation. Attaching a name to any non-`nil` value extends
its scope without changing its payload or type. Attaching a name to `nil`
produces an `env` value.

`$x` names a value slot and `&f` names a callable slot; a bare `f` calls `&f`
with no arguments. Code runs in a frame around a **subject** (`self`):

- A block binds names in its frame's `own` table. Its answer is its last
  statement's value, or the current subject with its own names attached when it
  ends in bindings.
- A dot opens a frame whose subject is the receiver and whose scope is the
  receiver's scope. `receiver.f(args)` is `receiver.{ f(args) }`,
  `receiver.$x` reads a field, and `receiver.[i]` is `receiver.{ get(i) }`.
- Lookup checks the frame's own names, then the subject's scope, then the
  shared builtin table (including async builtins), then answers `nil`. `^name`
  reads the caller's names through the ambient table instead.
- `self = value` or `[i] = value` switches the subject. A `nil` receiver or a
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

### Persistent data and update paths

Vectors, maps and environments are immutable and persistent. Update syntax
rebuilds the value along a path and leaves the old value unchanged. In a
binding list, every right-hand side and path index is evaluated in the frame
where the statement started, then writes apply left to right, so updates
compose.

```frost
$xs = @{1, 2, 3};
$ys = $xs.{[0] = [2], [2] = [0]};

> @{$xs, $ys}; // @{@{1, 2, 3}, @{3, 2, 1}}
```

Maps normalize keys through their rendered text, so `1` and `"1"` name the same
entry, and entries iterate in sorted key order.

The JSON builtins convert between JSON text and data values: `json_parse($text)`
turns JSON into vectors, maps, strings, numbers, booleans and `nil`, and
`json_stringify($value)` renders those values back to JSON text; environments,
functions, tasks and non-finite numbers are not JSON data and raise runtime
errors.

### Functions, closures and dynamic scope

A direct call to a plain function extends the caller's frame with its
parameters. Reading a function as a value (`&f`) wraps it into a callable value
carrying the current payload and scope snapshot with `&call` bound, so passing
it around captures the scope where it was read.

A lambda `{ $x -> body }` is sugar for the current value with
`call($x) = body`, and `$e.{ $x -> body }` closes over `$e`. Because the lambda
is itself a callable env, its body can invoke `call(...)` to run the same lambda
again, so recursive lambdas need no named function or separate recursion form.
Trailing blocks become lambda arguments, and `$x, $y <- f(a); rest` is sugar for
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

$factorials = range(1, 7).map { $n ->
  if $n <= 1 then 1 else $n * call($n - 1)
};

> $factorials; // @{1, 2, 6, 24, 120, 720}
```

### Strings and interpolation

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

### Patterns and UCS conditionals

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

### Protocols are scope bindings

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

### Recoverable failures

Operations that can fail end in `nil` instead of raising. `fail($message)`
records the rendered message in the interpreter's error slot and answers `nil`;
`why` reads the most recent recorded text, or `nil` when the slot is empty.
Success, `why` and pattern matching do not clear the slot, so `why` explains the
latest recorded failure, not every `nil` result. When a runtime error is
rendered, the slot text is appended as a `last failure:` line, followed by the
failure's call trace when it was recorded inside called functions.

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

### Modules are values

A module path expression such as `./math` evaluates to the module's value,
often an environment namespace from a module ending in bindings. Paths are
relative (`./name` or `../shared/name`), omit the `.frost` suffix and are
resolved by a host loader against the directory of the code holding the
expression. Modules are cached per interpreter, and circular imports or failures
inside a module report a structured `ModuleError(ModuleFailure)` chain located
in the module's own source: each crossed module keeps its path expression,
canonical id, importing line and cause, and diagnostics show one
`cannot load module ...` line per boundary followed by the failing module's
snippet and preserved call trace.

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;

> $math.add(2, 3);

if! ./math is { $pi, &add };
> add(4, 5);
```

### Files and asynchronous operations

The standard environment includes synchronous filesystem builtins backed by
`moonbitlang/x/fs`: `read_text($path)`, `write_text($path, $text)`,
`exists($path)` and `read_dir($path)`. `write_text` answers `nil`, `exists`
answers a boolean, and `read_dir` answers a vector of entry names; wrong
argument shapes and filesystem failures raise runtime errors.

```frost
write_text("notes.txt", "hello");
$text = read_text("notes.txt");
$found = exists("notes.txt");
$names = read_dir(".");
> @{$text, $found, $names.contains("notes.txt")};
```

Async operations use explicit continuations. `$value <- op(args); rest` is
sugar for `op(args) { $value -> rest }`: the evaluator stays synchronous, and
the continuation runs when the operation completes. A failed operation records
its reason in the current task's error slot, resumes its continuation with
`nil`, and lets `why` explain it.

```frost
> "starting";
<- sleep(1);
> "after sleep";
```

`spawn` provides structured concurrency. It returns an opaque `task` handle;
the body receives a completion callback `&k` and calls `k(result)` when done.
A spawned task is a child of its spawning task and completes only after `k` has
recorded its result and all of its children have completed. A child failure
cancels its siblings and fails the parent (even if the parent already called
`k`); a cancelled child counts as completed. `$task.wait` waits for the result,
`$task.cancel` fails a running task with `task cancelled` and propagates to
child tasks, `$task.wait_timeout($ms)` waits with a `wait timed out` fallback
without cancelling the task, `wait_any($tasks)` waits for the first completed
task's value in a non-empty vector, and `wait_all($tasks)` waits for every task
and returns their values in input order.

A body that returns without calling `k` leaves the task running (a failing
child can still fail it); the runtime neither auto-completes it nor reports an
error, just as an unresolved promise remains pending. Use
`$task.wait_timeout($ms)` or the interpreter's `timeout_ms` budget to bound
waits. When no host operation or task keeps evaluation alive, continuations
waiting on unfinished Frost tasks do not run.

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

`run_process($command, $args)` runs a child process with empty stdin and
answers an env with `$code`, `$stdout` and `$stderr`; `$args` is a vector of
strings. `http_get($url)` answers an env with `$status` and decoded `$body`.
Operational failures record their reason and resume with `nil`.

`Interpreter::eval_async` is the public evaluation entry point: it runs the
program inside MoonBit's async runtime and waits for pending host operations and
spawned task work, answering the root task's final continuation value. An
unfinished Frost task with no remaining host work does not keep the evaluation
alive.

## Command-line interface

```text
frost FILE             Run a source file
frost -                Run a program read from standard input
frost -e SOURCE        Evaluate SOURCE and print its value
frost -h, --help       Show help
frost -V, --version    Show the version
```

`moon run cmd/main --` forwards these arguments. Diagnostics render the source
line and a caret under the failing column, a `call trace:` of enclosing calls
when a failure happens inside called functions (with the task id for spawned
tasks and module ids for module positions), and append the last recoverable
failure as a `last failure:` line followed by its trace when available.

## Hosting Frost

MoonBit applications import the package as `@frost` and can build restricted
interpreters with explicit capabilities and resource budgets. Use
`Interpreter::new()` for the full standard environment with no module loader,
`Interpreter::with_loader(loader)` to add module resolution, or
`Interpreter::builder()` to start from the pure language builtins only:

```moonbit nocheck
///|
let interpreter = @frost.Interpreter::builder()
  .with_loader(loader)
  .with_base_dir("/app")
  .allow_filesystem_in("/app/data")
  .add_function("double", args => {
    guard args.length() == 1 && args[0].as_number() is Some(n) else {
      return Err("`double` expects one number")
    }
    Ok(@frost.Value::number(n * 2.0))
  })
  .add_context_function("kind", call => {
    Ok(@frost.Value::string(call.receiver.type_name()))
  })
  .add_async_context_function("slow_kind", async fn(call) {
    @async.pause()
    Ok(@frost.Value::string(call.receiver.type_name()))
  })
  .host_error_mode(@frost.HostErrorMode::Recoverable)
  .step_limit(1_000_000)
  .timeout_ms(5_000)
  .output_limit(1_000_000)
  .build()
```

**Capabilities.** A builder starts with pure language builtins only. Grant
`allow_filesystem()` (unrestricted), `allow_filesystem_in(root)` (restricts paths
to `root`; existing symbolic links below the root are rejected so a link cannot
escape), `allow_process()`, `allow_http()` or `allow_all()`.
`allow_process_commands(commands)` restricts `run_process` to the exact command
strings listed; `allow_http_hosts(hosts)` restricts `http_get` to `http://` and
`https://` URLs whose host matches one of `hosts` case-insensitively (port
ignored, userinfo rejected). A restricted process or HTTP call fails
recoverably with `nil` and a `why` reason. Filesystem root violations raise a
runtime error naming the path and root, including when a path traverses a
symbolic link below the root.

**Host functions.** Register synchronous functions with `add_function(name,
(Array[Value]) -> Result[Value, String])` and asynchronous functions with
`add_async_function(name, async (Array[Value]) -> Result[Value, String])`. The
`..._context_function` variants receive a `HostCall` exposing the effective
`receiver` (`self`: the dot's value, or the calling frame's subject for a plain
call) and positional `arguments` (for async functions, without the trailing
continuation). Names are written without the `&` sigil and may replace a
builtin of the same name.

A synchronous host function's `Err(reason)` raises a runtime error at the call
site by default. With `host_error_mode(HostErrorMode::Recoverable)` it instead
records the reason in the calling task's error slot, readable through `why`,
and answers `nil`. Asynchronous host failures always record the reason and
resume their continuation with `nil`; MoonBit errors raised by asynchronous host
functions are converted to that reason too.

**Values and JSON.** Hosts build values with `Value::nil`, `Value::boolean`,
`Value::number`, `Value::string`, `Value::from_array`, `Value::from_map` and
`Value::from_env`, and inspect them with `Value::as_string`, `as_number`,
`as_bool`, `as_vector`, `as_map`, `as_env`, `get_field`, `is_callable`,
`is_truthy`, `is_nil`, `type_name` and `display`. Environment slots use the
language spellings `$x` and `&f`. `Value::to_json`, `Value::from_json`,
`Value::to_json_string` and `Value::from_json_string` convert between Frost
data and `moonbitlang/core/json` values: `nil`, booleans, finite numbers,
strings, vectors and maps convert recursively, while environments, functions,
tasks and non-finite numbers answer `None` from `to_json`.

**Budgets and cancellation.** `step_limit`, `timeout_ms`, `output_limit` and
`Interpreter::cancel` bound one evaluation. Exceeding a budget raises a runtime
error: step and output limits point at the offending node, and a timeout is
reported as `evaluation timed out after N ms` at the last evaluated node or
pending operation of the root task. `timeout_ms` also cancels pending
asynchronous host operations.

**Evaluating and rendering.** `eval_async(source)` evaluates a program and
returns the root task's final value or raises `FrostError`. A runtime
`FrostError` (`RuntimeError(position, message, trace)`) carries its bounded
`CallTrace` (at most 32 innermost frames; `frames` innermost first, `omitted`
outer count and `task` id); `FrostError::call_trace()` reads it and
`FrostError::render` includes it. A module failure is
`ModuleError(ModuleFailure)` and preserves its path/module/cause chain instead
of flattening it into a runtime message. `take_output()` returns and clears
buffered `print`/`println` output. `Interpreter::display(value)` renders a
result using the interpreter (including any `&str` hook and raising if it
fails), and `render_error(error, source)` renders a `FrostError` against the
source or module it came from, including module load chains, the attached call
trace and the trace of the last recoverable failure when present. Host function
errors in raise mode point at the host call site with the enclosing call trace.
`last_trace()` returns the most recent failure's `CallTrace` (including
recoverable failures) for hosts that format diagnostics themselves. A runnable
embedding example is [cmd/host_demo/main.mbt](cmd/host_demo/main.mbt); run it
with `moon run cmd/host_demo`.

## Repository layout and development

- Core interpreter: `token.mbt`, `parser.mbt`, `ast.mbt`, `ir.mbt`, `lower.mbt`
  and `eval.mbt`; values and environments in `value.mbt` and `env.mbt`; async
  runtime and builtins in `async.mbt`, `builtins.mbt`, `fs_builtins.mbt`,
  `process_builtins.mbt` and `http_builtins.mbt`.
- Embedding: `host.mbt`, `json.mbt`, `module.mbt` and `error.mbt`.
- Executables: `cmd/main` (CLI), `cmd/golden` (CLI golden battery),
  `cmd/examples` (examples runner) and `cmd/host_demo` (host embedding demo).
- Tests: `*_test.mbt` (blackbox) and `*_wbtest.mbt` (whitebox) alongside the
  root package; `spec_test.mbt` is grouped by specification section.
- Editor support lives in `editors/vscode`, and CI
  (`.github/workflows/stable_check.yml`) checks Linux, macOS and Windows with
  `moon fmt`, `moon check --deny-warn`, `moon test --target all` (debug and
  release), the golden battery, examples and the host demo.

Useful validation commands:

```text
moon fmt && moon check --deny-warn
moon test
moon test --target native
moon test --enable-coverage && moon coverage analyze
moon run cmd/golden
moon run cmd/examples
moon run cmd/host_demo
moon publish --dry-run
```

On Linux with GCC 15, native release builds may need
`-Wno-error=incompatible-pointer-types` because the bundled core async fs and
`moonbitlang/x/fs` currently bind the same native runtime symbol with different
buffer types; CI wraps the compiler with that flag until the upstream fix is
released.

The repository includes a pre-commit hook that runs `moon check`. Enable it
locally with `git config core.hooksPath .githooks` (see `.githooks/README.md`).

## License

Apache License 2.0. See [LICENSE](LICENSE). Release history is in
[CHANGELOG.md](CHANGELOG.md).
