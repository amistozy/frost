# Frost

Frost is a small, dynamically typed language designed for embedding in MoonBit
applications. A host grants capabilities, exposes MoonBit functions, and
evaluates Frost programs that share a single uniform value model: every value
is a payload with an optional scope of names attached to it.

The language is built around six ideas:

- **Environments everywhere.** Fields, methods, namespaces, records and
  environments are the same thing: names attached to a value.
- **Persistent data.** Vectors, maps and environments are immutable; an update
  rebuilds one path and leaves every earlier value untouched.
- **UCS-style conditionals.** `if`, `is` and `and` are split points that nest
  freely and bind captures only on success.
- **Dynamic scope plus closures.** Calling a plain function is dynamically
  scoped; reading `&f` as a value captures the current scope and makes it a
  closure.
- **Explicit-continuation async.** `$x <- op(args); rest` suspends without
  making the interpreter asynchronous, with structured tasks, cancellation,
  timeouts and built-in process, HTTP and filesystem operations.
- **Host control.** `Interpreter::builder()` configures capabilities, host
  functions with call context, error handling, resource budgets and JSON
  conversion.

[SPEC.md](SPEC.md) is the normative language specification,
[examples/](examples) contains runnable Frost programs,
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt) is a runnable MoonBit embedding
example, and [CHANGELOG.md](CHANGELOG.md) records releases.

## Contents

- [Quick start](#quick-start)
- [Language guide](#language-guide)
- [Builtin reference](#builtin-reference)
- [Command-line interface](#command-line-interface)
- [Editor support](#editor-support)
- [Examples](#examples)
- [Embedding Frost](#embedding-frost)
- [Development](#development)
- [License](#license)

## Quick start

A MoonBit toolchain is required. The module is `amistozy/frost`; its only
external dependency is `moonbitlang/x`.

```text
moon run cmd/main -- examples/tour.frost   # run one example
moon run cmd/examples                      # run every example
moon run cmd/host_demo                     # run the embedding demo

moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print
moon test                                  # run the test suite
moon run cmd/golden                        # replay the CLI golden cases

# Build a standalone native CLI for the terminal and the editor extension.
moon build cmd/main --target native --release
```

The native executable is written to
`_build/native/release/build/cmd/main/main.exe` on Windows and to the matching
`main` path on other systems. Tagged releases publish prebuilt archives
(`frost-<version>-linux-x64.tar.gz`, `frost-<version>-macos-arm64.tar.gz`,
`frost-<version>-windows-x64.zip`), a VS Code extension package
(`frost-language-<version>.vsix`) and `SHA256SUMS.txt` on the
[Releases](https://github.com/amistozy/frost/releases) page, so users can
download a CLI or install the extension without building from source.

## Language guide

### A first program

```frost
$name = "Frost";
greet($who) = "Hello, " + $who;
> greet($name);

$marks = @{1, 2, 3}.map { $n -> $n * 10 };
> $marks; // @{10, 20, 30}
```

A bare `name` calls the callable bound to `&name` with no arguments; `$name`
reads a value. `> expr` prints a value the way `println` does and answers
`nil`. `name($x, $y = default) = body` defines a plain function under
`&name`.

### Values, scopes and frames

Every value is a payload plus an optional **scope** overlay. An environment is
a value whose payload is a scope, so fields, methods, namespaces and data all
share one representation. Attaching a name to any non-`nil` value extends its
scope without changing its payload or type; attaching a name to `nil` produces
a pure `env` value. Values are immutable: extending a scope produces a new
value that shares the old payload.

Code executes in a frame with four parts: `own` names bound by the current
block or call, the subject's scope overlay (`bindings`), the caller's `ambient`
names (read only through `^name`), and the `subject` that `self` and dot forms
address. Normal lookup checks `own`, then the subject's scope, then the shared
builtin table (including async builtins), and finally answers `nil`. A missing
name is therefore `nil`; calling it is a runtime error.

A dot opens a frame whose subject is the receiver and whose scope is the
receiver's scope:

- `receiver.{ body }` runs `body` with the receiver as subject;
- `receiver.f(args)` is `receiver.{ f(args) }`;
- `receiver.$x` reads a field and `receiver.[i]` is `receiver.{ get(i) }`.

`self = value` and `[i] = value` switch the subject, sinking earlier own names
into the ambient table. A `nil` receiver or a `nil` value assigned to `self`
resolves to the current subject, so `self = nil` is `self = self`. The keyword
`self` reads the subject with the frame's own names laid over its scope.

```frost
$x = 1;
$p = { $x = 10; $xs = @{1, 2} };

$p.$xs.[0] += 5;

> @{{ $x = 2; $x }, $x, $p.$xs, $p.{ $x }};
// @{2, 1, @{6, 2}, 10}

> 2.{ double = self * 2; double }; // 4

$n = nil;
$n.$x = 1;

> $n.type; // env: attaching a name to nil gives an env
```

### Persistent data and JSON

Vectors, maps and environments are immutable and persistent. An update path
rebuilds the value along that path and leaves the original value unchanged. In
a binding list, every right-hand side and path index is evaluated in the frame
where the statement began, and writes are then applied left to right, so
updates to different fields or elements compose.

```frost
$xs = @{1, 2, 3};
$ys = $xs.{[0] = [2], [2] = [0]};

> @{$xs, $ys}; // @{@{1, 2, 3}, @{3, 2, 1}}

$counts = #{"one": 1};
$more = $counts.set("two", 2);

> @{$counts.length, $more.keys}; // @{1, @{one, two}}
```

Map keys are normalized through their rendered text, so `1` and `"1"` name the
same entry; entries iterate in sorted key order. Vectors keep their insertion
order. Neither vectors nor maps mutate in place, so sharing them across blocks
and closures is safe.

`json_parse($text)` converts JSON text into Frost data: objects become maps
with string keys, arrays become vectors, `null` becomes `nil`, and booleans,
numbers and strings keep their JSON meaning. `json_stringify($value)` renders
JSON data back to JSON text. Environments, functions, tasks and non-finite
numbers are not JSON data; parsing malformed JSON and stringifying non-JSON
data raise runtime errors.

```frost
$data = json_parse("{\"name\": \"Frost\", \"items\": [1, true, null]}");

> $data.["name"];        // Frost
> json_stringify($data); // {"name":"Frost","items":[1,true,null]}
```

### Functions, closures and dynamic scope

A direct call to a plain function is dynamically scoped: its parameters are
added to the caller's frame. Reading a function as a value (`&f` or `$e.&f`)
instead wraps it in a callable value carrying the current payload and scope
snapshot with `&call` bound; calling it later uses that captured scope.

A lambda `{ $x -> body }` is sugar for the current value with
`call($x) = body`, so it closes over the value where it is written;
`$e.{ $x -> body }` closes over `$e`. Because the lambda is itself a callable
value whose subject has `&call`, its body can call `call(...)` to recurse
without a named function. Trailing blocks become lambda arguments, and
`$x, $y <- f(a); rest` is sugar for `f(a) { $x, $y -> rest }`. Tail calls use
constant stack space.

`f($x = initial) => body` defines a function and calls it immediately; every
parameter defaults to the same-named value in scope, and a recursive call that
omits a parameter carries the caller's current value. At statement start,
`<= f($x = initial); rest` is the loop form: the rest of the block becomes the
function body.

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

Adjacent string literals concatenate, and `(expr)` holes can follow a literal
or another hole. Whitespace and comments between pieces are ignored; write
newlines in the value as `\n` or `\r\n`. `?{...}` labels each expression with
its own source text.

```frost
$name = "Frost";
$version = 1;

> "Welcome to "($name)" "($version); // Welcome to Frost 1
> ?{ 1 + 2, $name };                 // {1 + 2 = 3, $name = Frost}
```

### Patterns and UCS conditionals

`if`, `is` and `and` are split points that nest freely. A condition chain joins
condition atoms with `and`, evaluated left to right: an atom is an expression
tested by truthiness, or `expr is pattern`, which evaluates `expr` once and
binds captures for the rest of the chain and the branch body. Captures bind
only on success, and a failed atom prevents later atoms from running.

Each split may be written with braces or as a single-branch shorthand:

- `if { branch; ... [; else expr] }` / `if condition then expr`
- `expr is { pattern-branch; ... [; else expr] }` /
  `expr is pattern [and condition ...] then expr`
- `and { branch; ... [; else expr] }` /
  `and condition [and condition ...] then expr`

A split's own `else` is the last clause inside its braces, preceded by `;`. An
`else` after the outermost split is the expression-level fallback. If both are
written, the split's own `else` wins and the expression-level fallback is
unreachable. Prefer the expression-level fallback when it applies to the whole
conditional; use a split's own `; else` only when the fallback belongs to that
nested split. Without an `else`, a nested split that matches no branch falls
through to the next enclosing branch, and the outermost expression answers
`nil` when nothing matches.

`if? <branch>; rest` keeps a matching branch inline and uses `rest` as the
expression-level fallback; a braced `if?` block may still contain its own final
`; else` clause. `if! <condition> [else fallback]; rest` is shorthand for
`if <condition> then rest else fallback` and runs `rest` on success with the
condition captures in scope. Both are statement-only.

Patterns cover literals, `$x`/`&f` captures, non-`nil` captures `$x?`/`&f?`,
vector patterns with `..$rest`, map patterns with `..`, env patterns
`{ expr = pattern, ... }` whose fields are evaluated in a frame on the matched
value, or-patterns `p1 | p2` with optional `(p with $x = expr)` defaults, and
`as`. Literal, vector and map patterns are pure structural checks and never
run hooks.

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";

> @{describe(-1), describe(0), describe(1)};
// @{negative, zero, positive}

$point = { $x = 2; $y = 3 };

> if $point is { $x, $y = $n, $x + $y = 5 } then $n else 0; // 3

> if @{1, 2, 3} is @{ $first, ..$rest } then @{$first, $rest} else 0;
// @{1, @{2, 3}}

parity($n) = if {
  $n < 0 then "negative";
  $n % 2 is 0 then "even"
} else "odd";

> @{parity(-1), parity(0), parity(3)}; // @{negative, even, odd}

grade($score) = if {
  $score >= 90 then "A";
  $score >= 60 then "pass";
  $score >= 0 then "fail"
} else "invalid";

> @{grade(95), grade(70), grade(50), grade(-1)};
// @{A, pass, fail, invalid}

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
arguments in a frame on the value: `&str` must answer a string, `&key` feeds
env equality and ordering, `get`/`set` resolve by normal lookup, and `&set`'s
answer becomes the frame's new subject. Section 9.2 of [SPEC.md](SPEC.md)
specifies every hook contract and error text.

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

Operations that can fail answer `nil` instead of raising. `fail($message)`
renders its argument, stores the text in the interpreter's error slot and
answers `nil`; `why` reads the most recent recorded text, or `nil` when the slot
is empty. Success, `why` and pattern matching never clear the slot, so `why`
describes the latest recorded failure rather than every `nil` result. When a
runtime error is rendered, the interpreter appends the slot text as a
`last failure:` line, followed by that failure's call trace when it has one.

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

A module path expression such as `./math` evaluates to the value produced by
that module, often an environment namespace from a module ending in bindings.
Paths are relative (`./name` or `../shared/name`), omit the `.frost` suffix and
are resolved by a host loader against the directory of the code holding the
expression. Modules are cached per interpreter; circular imports and failures
inside a module report a structured `ModuleError(ModuleFailure)` chain located
in the failing module's own source. Each crossed module keeps its path
expression, canonical id, importing line and cause, and diagnostics show one
`cannot load module ...` line per boundary followed by the failing module's
snippet and preserved call trace.

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;

> $math.add(2, 3);

if! ./math is { $pi, &add };
> add(4, 5);
```

### Files, processes and asynchronous tasks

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
sugar for `op(args) { $value -> rest }`: the evaluator stays synchronous, the
operation call answers `nil` immediately, and the continuation runs when the
operation completes. A failed operation records its reason in the current
task's error slot, resumes its continuation with `nil`, and makes `why` report
it.

```frost
> "starting";
<- sleep(1);
> "after sleep";
```

`spawn` implements structured concurrency. It answers an opaque `task` handle;
the body receives a completion callback `&k` and calls `k(result)` when its
work is done. A spawned task is a child of the task that spawned it and
completes only after `k` has recorded its result and every child has completed.
A failing child cancels its siblings and fails its parent, even when the parent
already called `k`; a cancelled child counts as completed. `$task.wait`
registers a continuation for the result, `$task.cancel` fails a running task
with `task cancelled` and propagates to its children,
`$task.wait_timeout($ms)` waits with a `wait timed out` fallback without
cancelling the task, `wait_any($tasks)` resumes with the first completed task's
value, and `wait_all($tasks)` waits for every task and answers their values in
input order.

A body that returns without calling `k` leaves the task running; a failing
child can still fail it, but the runtime neither completes it automatically nor
reports an error. Use `$task.wait_timeout($ms)` or the interpreter's
`timeout_ms` budget to bound waits. When no host operation or task keeps
evaluation alive, continuations waiting on unfinished Frost tasks do not run.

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
answers an env holding `$code`, `$stdout` and `$stderr`; `$args` is a vector of
strings. `http_get($url)` answers an env holding `$status` and the decoded
`$body`. Operational failures record their reason and resume with `nil`.

`Interpreter::eval_async` is the public evaluation entry point used by hosts.
It runs the program inside MoonBit's async runtime, waits for pending host
operations and spawned task work, and answers the root task's final
continuation value. An unfinished Frost task with no remaining host work does
not keep the evaluation alive.

## Builtin reference

Builtins live under their `&` names in the shared builtin table, so a dot call
such as `$value.name(...)` gives the builtin `self = $value`. Builtins accept
positional arguments only; a named argument is a runtime error. [SPEC.md](SPEC.md)
section 9.1 specifies every contract and error text.

| Area | Builtins |
| --- | --- |
| Output and failures | `print`, `println`, `fail`, `why` |
| Values | `str`, `type`, `length`, `is_empty`, `get`, `set`, `contains` |
| Vectors | `push`, `pop`, `peek`, `concat`, `slice`, `take`, `drop`, `rev`, `join`, `map`, `filter`, `fold`, `each`, `sort`, `sort_by`, `make`, `makei`, `singleton`, `range` |
| Maps | `remove`, `merge`, `keys`, `values`, `each`, `fold`, `map`, `filter` |
| Strings | `split`, `trim`, `trim_start`, `trim_end`, `to_upper`, `to_lower`, `has_prefix`, `has_suffix`, `replace`, `replace_all`, `repeat`, `parse_number` |
| Numbers | `abs`, `ceil`, `floor`, `round`, `trunc`, `sqrt`, `signum`, `is_nan`, `is_inf`, `is_finite`, `min`, `max`, `clamp` |
| JSON | `json_parse`, `json_stringify` |
| Files | `read_text`, `write_text`, `exists`, `read_dir` |
| Async and tasks | `spawn`, `wait`, `wait_any`, `wait_all`, `wait_timeout`, `cancel`, `sleep`, `yield`, `run_process`, `http_get` |

## Command-line interface

```text
frost FILE             Run a source file
frost -                Run a program read from standard input
frost -e SOURCE        Evaluate SOURCE and print its value
frost check FILE       Check a program and its modules without execution
frost check -          Check a program read from standard input
frost -h, --help       Show help
frost -V, --version    Show the version
```

`moon run cmd/main --` forwards these arguments to the CLI. Running a file
executes it for its output and does not print its final value; `-e` evaluates
the source and prints a non-`nil` result with the interpreter's display rules.
Module paths resolve against the script's directory, or the current directory
for `-`, `-e` and `frost check -`. The reference CLI loader tries
`<spec>.frost` first and then `<spec>/<name>.frost`, where `name` is the last
path segment.

`frost check` parses the source and every module reachable through its module
path expressions, resolving them like a file run, and never evaluates the
program or writes a file. A missing module, a syntax error in a module or a
circular module import is reported like a runtime module failure. With
`--json`, `frost check --json FILE|-` prints one JSON object on standard
output — `{"ok":true}`, or on failure an object with `ok`, `kind`, `line`,
`column` and `message` fields — and exits non-zero when the source or a module
has an error. Entry syntax errors use kind `syntax`; module errors use kind
`module` with `line` and `column` at the import expression in the checked
source and `message` summarizing the module chain and its cause. Without
`--json`, a failure prints the usual rendered diagnostic on standard error and
success is silent. `frost check --no-modules FILE|-` checks only the given
source without reading imported modules, which lets editors run fast per-file
diagnostics.

Diagnostics quote the source line with a caret under the failing column, add a
`call trace:` of enclosing calls for failures inside called functions (with the
task id for spawned tasks and module ids for module positions), and append the
last recoverable failure as a `last failure:` line followed by its trace when
available. A module load failure renders one `cannot load module` boundary per
crossed module and quotes the failing module's own source.

## Editor support

The VS Code extension in [editors/vscode](editors/vscode) provides TextMate
syntax highlighting, bracket and quote pairing, `Ctrl+/` toggling of `//` line
comments, per-file syntax diagnostics, Go to Definition navigation for module
paths, and commands to run the current file or the selected text. It checks
the active document by running the configured executable as
`<executable> check --json --no-modules -` with the buffer on standard input
from the Frost file's directory, so live diagnostics parse only the current
buffer and saving does not trigger checks; use `frost check FILE` to check the
module graph. Go to Definition (`F12` or Ctrl+click) on a module path such as
`./math` opens the resolved `math.frost` or `math/math.frost` file.
`Frost: Run File` and `Frost: Run Selection` run `<executable> -` on the buffer
or selection (without saving it) and stream the output to a `Frost Run` output
channel; the working directory is the Frost file's directory, or the workspace
folder for untitled documents. The extension never edits the document.

Install the extension from a release's `frost-language-<version>.vsix` asset
(Extensions → `...` → Install from VSIX), or run it from this repository.

Build the native CLI once, or download a prebuilt archive from the
[Releases](https://github.com/amistozy/frost/releases) page:

```text
moon build cmd/main --target native --release
```

Then set `frost.executable` to the absolute path of the built executable
(`_build/native/release/build/cmd/main/main.exe` on Windows; omit the `.exe` on
other platforms) and leave `frost.arguments` empty. The path works for files in
any workspace. Alternatively, when the workspace root is this repository, set
`frost.executable` to `moon` and `frost.arguments` to `["run", "cmd/main",
"--"]`.

## Examples

`moon run cmd/examples` runs every script in [examples/](examples), reports
failures and exits non-zero if any script fails. Run a single script with
`moon run cmd/main -- examples/<name>.frost`.

| Script | Demonstrates |
| --- | --- |
| `tour.frost` | a short tour of the language |
| `fizzbuzz.frost` | FizzBuzz |
| `loop.frost` | `f(args) => body` loops and parameter defaults |
| `times_table.frost` | `<=` loop labels and flat `if?`/`if!` control flow |
| `strings.frost` | string concatenation and interpolation |
| `sorting.frost` | sorting mixed values with the language's ordering |
| `qsort.frost` | quicksort over immutable vectors |
| `ucs.frost` | UCS conditionals, patterns and nested splits |
| `ambient.frost` | receiver scopes and `^name` ambient reads |
| `closures.frost` | lambdas as callable envs that close over a value |
| `lambda_recursion.frost` | recursion through `call(...)` inside a lambda |
| `open_recursion.frost` | methods dispatched on the receiver |
| `lens.frost` | records and dot-path lenses |
| `stream.frost` | lazy streams represented as environments |
| `errors.frost` | recoverable failures with `fail` and `why` |
| `operators.frost` | `str` and arithmetic hooks defining operators |
| `json.frost` | `json_parse` and `json_stringify` |
| `async.frost` | continuations, `spawn`, `wait` and failure transfer |
| `structured_concurrency.frost` | structured spawn, sibling cancellation and cancellation propagation |

## Embedding Frost

MoonBit hosts import the package as `@frost`. `Interpreter::new()` creates an
interpreter with the full standard environment and no module loader;
`Interpreter::with_loader(loader)` adds module resolution; and
`Interpreter::builder()` starts with only the pure language builtins so every
host capability must be granted explicitly.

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

**Capabilities.** A newly built `InterpreterBuilder` has pure language builtins
only; a builtin that was not granted reads as a missing name (`nil`). Grant
filesystem access with `allow_filesystem()` (unrestricted) or
`allow_filesystem_in(root)` (paths are normalized and contained in `root`, and
existing symbolic links below the root are rejected so a link cannot escape),
process access with `allow_process()`,
`allow_process_commands(commands)`, HTTP access with `allow_http()` or
`allow_http_hosts(hosts)`, or everything with `allow_all()`.
`allow_process_commands` accepts only the exact command strings listed;
`allow_http_hosts` accepts only absolute `http://` and `https://` URLs whose
host matches one of the listed hosts case-insensitively (ports are ignored and
userinfo is rejected). A later broader grant replaces an allowlist. Restricted
process and HTTP calls fail recoverably with `nil` and a `why` reason, while
filesystem root violations raise a runtime error naming the path and root.

**Module loading.** A loader has type `(String, String) -> ModuleLoad` and
receives a base directory and a path expression. Return
`ModuleLoaded(ModuleSource::new(id, base_dir, source))` or
`ModuleFailed(message)`. `set_base_dir(dir)` / `with_base_dir(dir)` set the
entry directory; `module_paths(source)` lists the module path tokens written in
a source text (raising `FrostError` on a lexical error) and
`module_path_locations(source)` pairs each token with its `Position`, so a host
can preload module sources before evaluating. Module paths inside a function or
lambda resolve against the base directory of the module that defines the code,
even when the function is called later from another module.

**Host functions.** Register synchronous functions with
`add_function(name, (Array[Value]) -> Result[Value, String])` and asynchronous
functions with
`add_async_function(name, async (Array[Value]) -> Result[Value, String])`. The
`add_context_function` and `add_async_context_function` variants receive a
`HostCall` with the effective `receiver` (`self`: the dot receiver, or the
calling frame's subject for a plain call) and positional `arguments` (without
the trailing continuation for async functions). Names are written without the
`&` sigil and may replace a builtin of the same name.

A synchronous host function's `Err(reason)` raises a runtime error at the call
site by default. With `host_error_mode(HostErrorMode::Recoverable)` it instead
records `reason` in the calling task's error slot, readable through `why`, and
answers `nil`. Asynchronous host failures always record the reason and resume
their continuation with `nil`; MoonBit errors raised by an asynchronous host
function are converted to that reason as well.

**Values and JSON.** Hosts create values with `Value::nil`, `Value::boolean`,
`Value::number`, `Value::string`, `Value::from_array`, `Value::from_map` and
`Value::from_env`, and inspect them with `Value::as_string`, `as_number`,
`as_bool`, `as_vector`, `as_map`, `as_env`, `get_field`, `is_callable`,
`is_truthy`, `is_nil`, `type_name` and `display`. Environment entries use the
language spellings `$x` and `&f`. `Value::to_json`, `Value::from_json`,
`Value::to_json_string` and `Value::from_json_string` convert between Frost
data and `moonbitlang/core/json` values: `nil`, booleans, finite numbers,
strings, vectors and maps convert recursively, while environments, functions,
tasks and non-finite numbers answer `None` from `to_json`.

**Evaluation and checking.** `eval_async(source)` evaluates a program, raising
`FrostError` on failure and answering the root task's final value. Top-level
names, cached modules, the error slot and buffered output persist across calls
on the same interpreter until replaced or drained. `check_source(source)`
validates lexing and parsing without evaluating the program and raises
`FrostError` on the first syntax error; editors use it for diagnostics.
`take_output()` returns and clears buffered `print`/`println` output.

**Errors and rendering.** `FrostError` has three cases:
`SyntaxError(position, message)`, `RuntimeError(position, message, trace)` and
`ModuleError(ModuleFailure)`. `message` produces a one-line summary and
`render(source)` adds the quoted source line and caret plus any call trace.
`Interpreter::render_error(error, source)` resolves module sources, quotes a
module's own source under its canonical id, renders module load chains, and
appends the last recoverable failure and its trace when the slot holds one.
`FrostError::call_trace()` returns the attached `CallTrace` (at most 32
innermost frames; frames are innermost first, with the omitted outer count and
task id); `Interpreter::last_trace()` returns the most recent failure's trace,
including recoverable failures. `Interpreter::display(value)` renders a value
using the interpreter, including any `&str` hook (raising if the hook fails).
Host function errors raised in the default mode point at the host call site
with the enclosing Frost call trace.

**Budgets and cancellation.** `step_limit`, `timeout_ms`, `output_limit` and
`Interpreter::cancel()` bound one evaluation. Exceeding a budget raises a
runtime error: step and output limits point at the offending node,
`evaluation timed out after N ms` is anchored at the last evaluated node or
pending operation of the root task, and a timeout also cancels pending
asynchronous host operations. `cancel()` cooperatively stops the evaluation at
the next step with `evaluation cancelled`. A runnable embedding example is
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt); run it with
`moon run cmd/host_demo`.

## Development

- Core language: `token.mbt`, `position.mbt`, `parser.mbt`, `ast.mbt`, `ir.mbt`,
  `lower.mbt` and `eval.mbt`; values and environments in `value.mbt` and
  `env.mbt`.
- Standard environment: `builtins.mbt`, `json_builtins.mbt`, `fs_builtins.mbt`,
  `process_builtins.mbt`, `http_builtins.mbt`, and the async task runtime in
  `async.mbt`.
- Embedding: `host.mbt`, `json.mbt`, `module.mbt` and `error.mbt`.
- Executables: `cmd/main` (CLI), `cmd/golden` (CLI golden battery),
  `cmd/examples` (examples runner) and `cmd/host_demo` (embedding demo).
- Tests: `*_test.mbt` (blackbox) and `*_wbtest.mbt` (whitebox) files in the
  root package; `spec_test.mbt` is grouped by specification section, while
  `fuzz_wbtest.mbt` and `property_test.mbt` cover parser fuzzing and evaluator
  properties.
- Editor: `editors/vscode` (grammar, language configuration and diagnostics).
- CI: `.github/workflows/stable_check.yml` checks Linux and Windows with
  `moon fmt`, `moon check --deny-warn`, `moon test --target all` (debug and
  release), the golden battery, examples and the host demo, and
  `.github/workflows/check_macos.yml` runs the same checks on macOS as a
  separate workflow. `.github/workflows/retry_unassigned.yml` re-runs a failed
  macOS run once when every failed job was cancelled before a runner started
  it. `.github/workflows/release.yml` builds the native CLI on Linux and
  Windows for every `v*` tag, packages the VS Code extension as a VSIX, and
  attaches the archives plus `SHA256SUMS.txt` to the GitHub Release;
  `.github/workflows/release_macos.yml` builds the macOS archive in parallel
  and attaches it (refreshing `SHA256SUMS.txt`) when a hosted macOS runner is
  available. Both release workflows can also be dispatched manually for an
  existing tag. The VS Code extension version in `editors/vscode/package.json`
  matches the Frost release version.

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
`moonbitlang/x/fs` bind the same native runtime symbol with different buffer
types; CI wraps the compiler with that flag until the upstream fix is released.

The repository includes a pre-commit hook that runs `moon check`. Enable it
locally with `git config core.hooksPath .githooks` (see `.githooks/README.md`).

## License

Apache License 2.0. See [LICENSE](LICENSE). Release history is in
[CHANGELOG.md](CHANGELOG.md).
