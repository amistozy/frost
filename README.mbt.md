# Frost

Frost is a small, dynamically typed language for embedding in MoonBit
applications. Every value is a payload with an optional **scope** of names
attached to it, and the language is built around a few uniform ideas:

- **Everything is an environment.** Fields, methods, namespaces and records are
  names attached to values.
- **Data is persistent.** Vectors, maps and environments are immutable; an
  update rebuilds only the changed path.
- **Conditionals match and bind.** `if`, `is` and `and` are nested split points
  that bind captures only on success.
- **Functions use dynamic scope.** Calling a function sees the caller's frame;
  reading `&f` captures the current scope as a closure.
- **Async uses explicit continuations.** `$x <- op(args); rest` suspends without
  making the interpreter asynchronous.
- **Hosts stay in control.** `Interpreter::builder()` grants capabilities,
  registers host functions and sets resource budgets.

[SPEC.md](SPEC.md) is the normative language specification,
[examples/](examples) contains runnable programs, and
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt) is a runnable embedding demo.
[CHANGELOG.md](CHANGELOG.md) records releases.

## Contents

- [Quick start](#quick-start)
- [Language guide](#language-guide)
- [Builtins](#builtins)
- [Command-line interface](#command-line-interface)
- [Editor support](#editor-support)
- [Examples](#examples)
- [Embedding Frost](#embedding-frost)
- [Development](#development)
- [License](#license)

## Quick start

Frost needs a MoonBit toolchain. The module is `amistozy/frost`; its only
external dependency is `moonbitlang/x`.

```text
moon run cmd/main -- examples/tour.frost   # run one example
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate and print
moon run cmd/examples                      # run every example
moon run cmd/host_demo                     # run the embedding demo
moon test                                  # run the test suite
moon build cmd/main --target native --release
```

The native CLI is written to
`_build/native/release/build/cmd/main/main.exe` on Windows (a matching `main`
path on other systems). Tagged releases attach prebuilt CLI archives, the VS
Code extension (`frost-language-<version>.vsix`) and `SHA256SUMS.txt` to the
[Releases](https://github.com/amistozy/frost/releases) page.

## Language guide

### A first program

```frost
$name = "Frost";
greet($who) = "Hello, " + $who;

> greet($name);                    // Hello, Frost

$marks = @{1, 2, 3}.map { $n -> $n * 10 };
> $marks;                          // @{10, 20, 30}
```

`$name` reads a value, while `name` calls the callable bound to `&name`.
`f($x, $y = default) = body` defines a function, `@{}` and `#{}` construct
vectors and maps, and `> expr` prints a value like `println` and answers `nil`.
Reserved keywords are `if`, `else`, `is`, `and`, `then`, `as`, `with`, `true`,
`false`, `nil` and `self`.

### Values, scopes and frames

Every value is a payload plus an optional **scope**: names attached to it. An
environment is a value whose payload is a scope, so records, fields, methods
and namespaces share one representation. Attaching a name to a non-`nil` value
extends its scope without changing its payload; attaching a name to `nil`
creates a pure `env`. Values are immutable and share unchanged structure.

Code runs in a frame with `own` bindings, the subject's scope, read-only
`ambient` names (written `^name`), and the subject (`self`). Lookup checks
`own`, the subject's scope, then builtins, and otherwise answers `nil`; calling
a missing name is a runtime error.

A dot opens a frame on its receiver: `receiver.{ body }`, `receiver.f(args)` is
`receiver.{ f(args) }`, `receiver.$x` reads a field, and `receiver.[i]` is
`receiver.{ get(i) }`. `self = value` and `[i] = value` change the subject; a
`nil` receiver or value resolves to the current subject (`self = nil` is
`self = self`).

```frost
$x = 1;
$p = { $x = 10; $xs = @{1, 2} };

$p.$xs.[0] += 5;

> @{{ $x = 2; $x }, $x, $p.$xs, $p.{ $x }}; // @{2, 1, @{6, 2}, 10}
> 2.{ double = self * 2; double };            // 4

$n = nil;
$n.$x = 1;
> $n.type;                                     // env
```

### Persistent data and JSON

Vectors, maps and environments are immutable and persistent. An update rebuilds
the value along that path; in a binding list, right-hand sides and path indexes
are evaluated in the frame where the statement began and writes apply left to
right, so updates compose.

Map keys are normalized through their rendered text, so `1` and `"1"` name the
same entry; map entries iterate in sorted key order and vectors keep insertion
order.

```frost
$xs = @{1, 2, 3};
$ys = $xs.{[0] = [2], [2] = [0]};
> @{$xs, $ys}; // @{@{1, 2, 3}, @{3, 2, 1}}

$counts = #{"one": 1};
$more = $counts.set("two", 2);
> @{$counts.length, $more.keys}; // @{1, @{one, two}}
```

`json_parse($text)` turns JSON text into Frost data (objects become maps,
arrays vectors, `null` is `nil`), and `json_stringify($value)` renders JSON data
back to text. Environments, functions, tasks and non-finite numbers are not
JSON data; malformed JSON and non-JSON values raise runtime errors.

```frost
$data = json_parse("{\"name\": \"Frost\", \"items\": [1, true, null]}");
> $data.["name"];        // Frost
> json_stringify($data); // {"name":"Frost","items":[1,true,null]}
```

### Functions, closures and dynamic scope

A direct call to a plain function is dynamically scoped: its parameters extend
the caller's frame. Reading a function as a value (`&f` or `$e.&f`) wraps it in
a callable value carrying a snapshot of the current scope, so a later call uses
that captured scope.

A lambda `{ $x -> body }` is sugar for a callable value carrying
`call($x) = body`, so it closes over the value where it is written;
`$e.{ $x -> body }` closes over `$e`. Inside a lambda, `call(...)` recurses on
the lambda itself. Trailing blocks become lambda arguments, and
`$x, $y <- f(a); rest` is sugar for `f(a) { $x, $y -> rest }`. Tail calls run
in constant stack space.

`f($x = initial) => body` defines a function and calls it immediately; each
parameter defaults to the same-named value in scope. At statement start,
`<= f($x = initial); rest` makes the rest of the block the loop body.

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

Adjacent string literals concatenate, and `(expr)` holes may follow a literal or
another hole; whitespace and comments between pieces are ignored. Use `\n` or
`\r\n` for newlines. `?{...}` labels each expression with its source text.

```frost
$name = "Frost";
$version = 1;

> "Welcome to "($name)" "($version); // Welcome to Frost 1
> ?{ 1 + 2, $name };                 // {1 + 2 = 3, $name = Frost}
```

### Patterns and UCS conditionals

`if`, `is` and `and` are split points that nest freely. Conditions are
expressions joined by `and` and tested by truthiness left to right. The `is`
split evaluates `expr` once, matches `pattern`, and binds captures for the
remaining conditions and the branch body. Captures bind only on success, and a
failed condition or match prevents later conditions from running.

Each split has a braced form and a single-branch shorthand:

- `if { branch; ... [; else expr] }` / `if condition then expr`
- `expr is { pattern-branch; ... [; else expr] }` /
  `expr is pattern [and condition ...] then expr`
- `and { branch; ... [; else expr] }` /
  `and condition [and condition ...] then expr`

A split's own `else` is the last clause inside its braces, preceded by `;`. An
`else` after the outermost split is the expression-level fallback; prefer it
when it applies to the whole conditional. If both are written, the split's own
`else` wins and the expression-level fallback is unreachable. Without an
`else`, a nested split that matches no branch falls through to the next
enclosing branch, and the outermost expression answers `nil` when nothing
matches.

Patterns cover literals, `$x`/`&f` captures, non-`nil` captures `$x?`/`&f?`,
`as`, vector patterns with `..$rest`, map patterns with `..`, env patterns
`{ expr = pattern, ... }`, and or-patterns `p1 | p2` with optional
`(p with $x = expr)` defaults. Literal, vector and map patterns are pure
structural checks and never run hooks.

`if? <branch>; rest` keeps a matching branch inline and uses `rest` as the
expression-level fallback; a braced `if?` block may still contain its own final
`; else` clause. `if! <condition> [else fallback]; rest` is shorthand for
`if <condition> then rest else fallback` and runs `rest` on success with the
condition captures in scope. Both are statement-only.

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

sign($n) = {
  if! $n < 0 else "non-negative";
  "negative"
};

> @{sign(-1), sign(1)}; // @{negative, non-negative}
```

### Protocols are scope bindings

Display, equality, ordering, arithmetic, calls and indexing dispatch through
names in a value's scope: `str`, `key`, `add`/`sub`/`mul`/`div`/`mod`, `neg`,
`call`, `get` and `set`. Defining one extends the value without a class or trait
system; hooks are ordinary functions called with positional arguments in a
frame on the value. [SPEC.md](SPEC.md) section 9.2 lists every hook contract.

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
records the text in the interpreter's error slot and answers `nil`; `why` reads
the most recent recorded text. Success and pattern matching do not clear it.
Rendered runtime errors append the slot as a `last failure:` line with its call
trace when available.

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
that module, usually an environment namespace from a module ending in bindings.
Paths are relative (`./name`, `../shared/name`), omit `.frost`, and resolve by a
host loader against the directory of the code holding the expression. Modules
are cached per interpreter; circular imports and module failures report a
structured `ModuleError` chain with the failing module's own source and trace.

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;

> $math.add(2, 3);

if! ./math is { $pi, &add };
> add(4, 5);
```

### Files, processes and async tasks

The standard environment includes `read_text($path)`, `write_text($path, $text)`,
`exists($path)` and `read_dir($path)`. `write_text` answers `nil`, `exists`
answers a boolean and `read_dir` answers a vector of entry names; wrong
arguments and filesystem failures raise runtime errors.

```frost
write_text("notes.txt", "hello");
$text = read_text("notes.txt");
$found = exists("notes.txt");
$names = read_dir(".");
> @{$text, $found, $names.contains("notes.txt")};
```

Async uses explicit continuations: `$value <- op(args); rest` is sugar for
`op(args) { $value -> rest }`. The evaluator stays synchronous, the operation
answers `nil` immediately, and the continuation runs when it completes. A failed
operation records its reason in the task's error slot, resumes with `nil`, and
makes `why` report it.

```frost
> "starting";
<- sleep(1);
> "after sleep";
```

`spawn` implements structured concurrency. Its body receives a completion
callback `&k`; the task completes only after `k(result)` records its result and
all child tasks finish. A failing child cancels its siblings and fails its
parent. Use `$task.wait`, `$task.cancel`, `$task.wait_timeout($ms)`,
`wait_any($tasks)` and `wait_all($tasks)` to coordinate tasks. Keep waits
bounded (for example with `wait_timeout` or the interpreter's `timeout_ms`
budget); a body that returns without calling `k` leaves its task running.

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

`run_process($command, $args)` runs a child process with empty stdin and answers
an env holding `$code`, `$stdout` and `$stderr`. `http_get($url)` answers an env
holding `$status` and the decoded `$body`. Operational failures record their
reason and resume with `nil`. Hosts evaluate programs with
`Interpreter::eval_async(source)`.

## Builtins

Builtins live under their `&` names in the shared builtin table, so
`$value.name(...)` gives the builtin `self = $value`. Builtins accept positional
arguments only; named arguments are runtime errors. [SPEC.md](SPEC.md) section
9.1 specifies every contract and error text.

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
frost -                Run a program from standard input
frost -e SOURCE        Evaluate SOURCE and print its value
frost check FILE       Check a program and its modules without execution
frost check -          Check a program from standard input
frost -h, --help       Show help
frost -V, --version    Show the version
```

`moon run cmd/main --` forwards these arguments to the CLI. Running a file
executes it for its output and does not print its final value; `-e` evaluates
the source and prints a non-`nil` result. Module paths resolve against the
script's directory (the current directory for `-`, `-e` and `frost check -`).
The reference loader tries `<spec>.frost` first, then `<spec>/<name>.frost`
where `name` is the last path segment. Printed output streams through an async
queue while evaluation yields to asynchronous operations; a purely synchronous
program flushes its output when it finishes.

`frost check` parses the source and every reachable module without evaluating or
writing files. `--json` prints one object (`{"ok":true}` or an object with
`ok`, `kind`, `line`, `column` and `message`) and exits non-zero on errors;
syntax errors use kind `syntax`, module failures kind `module` at the import
expression. `--no-modules` checks only the given source, which is what the
editor uses for fast per-file diagnostics. Without `--json`, failures print the
usual rendered diagnostic on standard error and success is silent.

Diagnostics quote the source line and failing column, add a `call trace:` for
failures inside calls, and append the last recoverable failure as a
`last failure:` line when available. Module failures show one
`cannot load module ...` line per crossed module and quote the failing module's
own source.

## Editor support

The VS Code extension in [editors/vscode](editors/vscode) provides syntax
highlighting, bracket and quote pairing, `Ctrl+/` comment toggling, per-file
syntax diagnostics, Go to Definition for module paths, and `Frost: Run File` /
`Frost: Run Selection` commands plus `Frost: Stop Run` for an active run.
Diagnostics run `<executable> check --json --no-modules -` against the current
buffer, so saving does not trigger checks; Run commands stream output to a
`Frost Run` channel. The extension never edits the document.

Install `frost-language-<version>.vsix` from a release (Extensions → `...` →
Install from VSIX), or build the native CLI and set `frost.executable` to its
absolute path (with `frost.arguments` empty):

```text
moon build cmd/main --target native --release
```

When the workspace root is this repository, `frost.executable = moon` and
`frost.arguments = ["run", "cmd/main", "--"]` also work.

## Examples

`moon run cmd/examples` runs every program in [examples/](examples) and reports
failures. Run one script with `moon run cmd/main -- examples/<name>.frost`.

Start with `tour.frost`, `ucs.frost`, `closures.frost`, `async.frost` and
`structured_concurrency.frost`. The directory also covers loops, strings,
sorting, lenses, streams, recoverable failures, JSON and protocols.

## Embedding Frost

MoonBit hosts import the package as `@frost`. `Interpreter::new()` creates an
interpreter with the full standard environment and no module loader;
`Interpreter::with_loader(loader)` adds module resolution; and
`Interpreter::builder()` starts with only pure language builtins so every host
capability must be granted explicitly.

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
  .host_error_mode(@frost.HostErrorMode::Recoverable)
  .step_limit(1_000_000)
  .timeout_ms(5_000)
  .build()
```

- **Capabilities.** A new builder has pure builtins only; missing grants read as
  `nil`. Grant filesystem access with `allow_filesystem()` or
  `allow_filesystem_in(root)` (rejects symlinks below the root), process access
  with `allow_process()` / `allow_process_commands(commands)`, HTTP with
  `allow_http()` / `allow_http_hosts(hosts)`, or everything with `allow_all()`.
- **Modules.** A loader has type `(String, String) -> ModuleLoad` and receives a
  base directory and path expression; return
  `ModuleLoaded(ModuleSource::new(id, base_dir, source))` or
  `ModuleFailed(message)`. `set_base_dir` / `with_base_dir` set the entry
  directory; `module_paths(source)` and `module_path_locations(source)` expose
  the module path tokens in a source text.
- **Host functions.** `add_function` and `add_async_function` register
  synchronous and async functions; `add_context_function` and
  `add_async_context_function` receive a `HostCall` with the effective receiver
  and positional arguments. Names are written without `&`. A synchronous
  `Err(reason)` raises at the call site by default; with
  `HostErrorMode::Recoverable` it records `reason` for `why` and answers `nil`.
  Async host failures always record their reason and resume with `nil`.
- **Values and JSON.** Create values with `Value::nil`, `Value::boolean`,
  `Value::number`, `Value::string`, `Value::from_array`, `Value::from_map` and
  `Value::from_env`; inspect them with the `as_*`, `get_field`, `type_name` and
  `display` methods. `Value::to_json`, `from_json`, `to_json_string` and
  `from_json_string` convert between Frost data and `moonbitlang/core/json`.
- **Evaluation and errors.** `eval_async(source)` evaluates a program and returns
  the root task's final value; top-level names, cached modules, the error slot
  and buffered output persist across calls on the same interpreter.
  `check_source(source)` validates lexing and parsing without evaluating;
  `take_output()` returns and clears buffered output. `set_output_sink(sink)`
  installs a streaming receiver for `print`/`println` instead: each print call
  passes one string chunk to `sink`, and `take_output()` stays empty.
  `FrostError` is a `SyntaxError`, `RuntimeError` or `ModuleError`;
  `render(source)` and `Interpreter::render_error(error, source)` quote the
  failing source line and add traces, and `FrostError::call_trace()` returns
  the attached `CallTrace`.
- **Budgets.** `step_limit`, `timeout_ms` and `Interpreter::cancel()` bound one
  evaluation; exceeding a limit raises a runtime error and a timeout cancels
  pending async host operations.

A runnable example is
[cmd/host_demo/main.mbt](cmd/host_demo/main.mbt); run it with
`moon run cmd/host_demo`. See [SPEC.md](SPEC.md) for every host method and error
text.

## Development

- Core language: `token.mbt`, `position.mbt`, `parser.mbt`, `ast.mbt`, `ir.mbt`,
  `lower.mbt` and `eval.mbt`; values and environments in `value.mbt` and
  `env.mbt`.
- Standard environment: `builtins.mbt`, `json_builtins.mbt`, `fs_builtins.mbt`,
  `process_builtins.mbt`, `http_builtins.mbt` and the async runtime in
  `async.mbt`; embedding APIs in `host.mbt`, `json.mbt`, `module.mbt` and
  `error.mbt`.
- Executables: `cmd/main` (CLI), `cmd/golden` (golden battery),
  `cmd/examples` (examples runner) and `cmd/host_demo` (embedding demo).
- Tests: `*_test.mbt` (blackbox) and `*_wbtest.mbt` (whitebox) in the root
  package; `spec_test.mbt` follows the specification sections, while
  `fuzz_wbtest.mbt` and `property_test.mbt` cover parser fuzzing and evaluator
  properties. The VS Code extension lives in `editors/vscode`.

Useful validation commands:

```text
moon fmt && moon check --deny-warn
moon test
moon test --target native
moon test --enable-coverage && moon coverage analyze
moon run cmd/golden
moon run cmd/examples
moon run cmd/host_demo
node --test editors/vscode/test/grammar.test.js editors/vscode/test/extension.test.js
moon publish --dry-run
```

CI runs formatting, strict checks, tests, the golden battery, examples, the
host demo and the VS Code extension tests on Linux, Windows and macOS.
Release workflows build native archives for every `v*` tag and attach them,
the VS Code extension package and `SHA256SUMS.txt` to the GitHub Release. On
Linux with GCC 15, native release builds may need
`-Wno-error=incompatible-pointer-types` because bundled core
async fs and `moonbitlang/x/fs` bind the same runtime symbol with different
buffer types.

Enable the repository's pre-commit hook with
`git config core.hooksPath .githooks` (see `.githooks/README.md`).

## License

Apache License 2.0. See [LICENSE](LICENSE). Release history is in
[CHANGELOG.md](CHANGELOG.md).
