# Frost

A language with first-class environments, immutable data and UCS-style pattern matching.

The interpreter is written in [MoonBit](https://www.moonbitlang.com/): a lexer
and recursive-descent parser feed a lowering pass and a tree-walking evaluator
with a tail-call trampoline; vectors and maps are persistent
`@immut/vector` and `@immut/sorted_map`. [SPEC.md](SPEC.md) is the normative
language specification, and `spec_test.mbt` is its executable conformance
suite.

## Quick start

```text
moon run cmd/main -- examples/tour.frost   # run one script
moon run cmd/examples                      # run every example
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

From a checkout, `moon run cmd/main --` stands in for the installed `frost`
command.

| Invocation | Runs |
| --- | --- |
| `frost FILE` | the program in `FILE` |
| `frost -` | the program on standard input |
| `frost -e SOURCE` | `SOURCE`, then prints its value unless it is `nil` |
| `frost` | the interactive REPL (`:help`, `:clear`, `:quit`) |
| `frost --help`, `frost --version` | the usage text or the version |

Scripts print only what they write with `print`, `println` or `>`. Errors go to
standard error as `frost: <message>` with a source line and caret, and the
process exits with status 1. Relative module paths resolve from the script's
directory, or from the current directory for `-e`, standard input and the REPL.
The REPL evaluates input once it is complete and keeps top-level bindings.

```text
frost> double($x) = $x * 2;
frost> @{1, 2, 3}.map(&double)
@{2, 4, 6}
```

## A first program

```frost
$numbers = @{1, 2, 3, 4, 5};
> $numbers.map { $x -> $x * 2 };          // @{2, 4, 6, 8, 10}
> $numbers.filter { $x -> $x % 2 == 1 };  // @{1, 3, 5}

$counts = #{"one": 1, "two": 2};
$with_three = $counts.set("three", 3);
> @{$counts.["three"], $with_three.["three"]}; // @{nil, 3}

fact($n) = if $n <= 1 then 1 else $n * fact($n - 1);
> fact(6); // 720
```

A trailing `{ ... }` block after a name or dot call is its last argument; with
no `->` header it is a zero-argument lambda. Builtins return new values.

## Language

### Values and names

`//` starts a comment. Statements are separated by `;` (optional before `}` and
at the end of a program or module); a newline only separates tokens. Numbers
are decimal IEEE-754 doubles (`42`, `3.5`, `1e3`). Strings use `\n`, `\t`, `\r`,
`\\`, `\"` and `\'` and interpolate with `(expr)` (see [Interpolation](#collections-and-interpolation)).
`@{...}` is a vector literal, `#{...}` a map literal, and `{...}` a block or
lambda; collection literals allow a trailing comma. Inside a vector literal,
`..expr` spreads a vector's elements (or nothing when `nil`); any other spread
value is a runtime error.

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | Absent value: missing `get`, empty `pop`/`peek`, failed `parse_number`. Carries no scope; a dot on `nil` is transparent. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5`, `1e3` | IEEE-754 double; integral values print without `.0`. |
| `string` | `"hello"` | Unicode text; `length` counts code points. |
| `vector` | `@{1, 2}` | Persistent indexed sequence. |
| `map` | `#{"a": 1}` | Persistent map with normalized string keys; entries iterate in sorted key order. |
| `env` | `{ $x = 1 }`, `{}`, `{ $x -> $x + 1 }` | Pure scope value; prints `<env>` unless it binds a custom `str`. Every non-`nil` value can carry a scope and `&call`, so a callable keeps its payload's type. |

Text is meant for a reader: strings are unquoted and collections use their
notation. Rendering in the language runs a value's custom `str` hook (written
`str = ...`, a zero-parameter definition) anywhere the value appears, including
inside collections and as a map key; the hook must answer a string. Map keys are
normalized to text — a string as-is, any other key rendered (so `1` and `"1"`
name one entry and a later entry wins) — and entries iterate by key string
comparison (shorter first, then UTF-16 code units). Map pattern keys use the
pure text form without hooks.

There are two name slots: `$x` reads the `$` slot and `&x` reads the `&` slot,
while a bare identifier calls `&x` (with no arguments when no parentheses
follow, so `f` is a zero-argument call and `f()` is a syntax error). A normal
lookup checks the frame's own names, then the subject's scope, then the shared
builtin table, then `nil`; `^$x`, `^&f` and `^f(...)` read the caller's names
explicitly (read-only, missing reads as `nil`). Calling a non-callable value,
including a missing name, is a runtime error.

A binding statement has no value and extends the environment for the rest of its
block. `$x = value` and `&f = value` bind slots; `op=` (`+ - * / %`) and `.=`
(dot tail) are sugar, and write paths (`$p.$x = 1`, `$p.$xs.[0] += 10`,
`$e.f($x) = body`) rebuild the value along the path without mutation. A binding
list (`$a = 1, &b = 2`) evaluates every right-hand side and path index in the
starting frame, then applies elements left to right, so path writes compose and
a later duplicate wins. Definitions `f($x) = body` bind `&f`; `f = body` is a
zero-parameter function.

A frame has `own` names, the subject's scope overlay (`bindings`), `ambient`
names readable only with `^`, and a `subject`. A block answers its last
expression, or `nil` when that statement is `> expr` or an expression answering
`nil` (`print`, `println`, `assert`, `each`, unmatched `if`); otherwise (an
empty block or one ending in a binding) it answers the current subject with the
frame's own names laid over its scope. A subject switch (`self =`, an index
entry, or a leading `.e` sugar for `self = e`) to a non-`nil` value opens a
frame on the new subject and sinks earlier own names into the ambient; a block
ending directly in such a switch answers just that subject. A `nil` receiver is
transparent: a dot on `nil` opens no frame and `self = nil` is a no-op, so
attaching names through a transparent `nil` dot attaches them to the current
subject (`$n = nil; $n.$x = 1` leaves `$n` an env). `self` reads the subject with
the frame's own names laid over its scope. At top level the persistent global
frame records bindings for later evaluations; a program answers its final
expression's value, the subject after a final subject write, and `nil` after a
final name binding, `>` statement or empty program.

```frost
$x = 1;
$p = { $x = 10; $xs = @{1, 2} };
$p.$xs.[0] += 5;
> @{{ $x = 2; $x }, $x, $p.$xs, $p.{ $x }};
// @{2, 1, @{6, 2}, 10}
$xs = @{1, 2};
> $xs.{[0] = [1], [1] = [0]}; // @{2, 1}: both values read the old subject
$n = nil;
$n.$x = 1;
> $n.type; // env: attaching a name to nil gives an env
```

### Functions and calls

`f($x, $y = default) = body` stores a plain function under `&f`; `_` is a
wildcard parameter and defaults are evaluated at call time in the frame built so
far. Calling a plain function directly extends the caller's frame with the
parameters (dynamic scope). Reading a function as a value (`&f`) wraps it in a
callable value over the current payload and scope snapshot with `&call` bound;
calling a callable value opens that scope. Named arguments (`$x = v`) may come
in any order, bind their names in the call frame, and a duplicate name is an
error; builtins reject named arguments. A lambda `{ $x -> body }` is sugar for
`{ call($x) = body }`, closing over the current value, not the call site; a
lambda written after a dot (`$e.{ $y -> body }`) closes over `$e`.

A trailing block after a name or dot call is appended as a lambda argument (a
block with `->` is that lambda, a plain block is a zero-argument one). The
continuation `$x, $y <- f(a); rest` is `f(a) { $x, $y -> rest }`; bare
`<- f(a); rest` uses a zero-parameter lambda. `f($x = 1) => body` defines and
immediately calls a function whose parameters default to the names they shadow;
`<= f($x = 1); rest` is its statement form. Tail calls do not grow the host
stack.

| Spelling | Meaning |
| --- | --- |
| `f`, `f(args)` | call `&f` with no arguments / with arguments |
| `f $ x` | append the rest as the last argument (`f(a) $ b` is `f(a, b)`) |
| `$xs.f($x)`, `$xs.f` | call `&f` in a frame on `$xs` |
| `$xs.{ ... }` | run a block in a frame on `$xs` |
| `$e.$x`, `$e.&f`, `$xs.[i]` | read a name / `get(i)` in a frame on the receiver |
| `$e.{ $x -> body }` | a lambda closing over the value on `$e` |

A dot opens a frame on its receiver: `bindings` is the receiver's scope overlay
(empty for a literal, with the shared builtin table as final fallback),
`subject` is the receiver, and `ambient` is the caller's names. A dot frame does
not see the caller's local bindings except through `^`, and a local definition
such as `length($xs) = 99` does not take `length` from `@{1, 2}.length` (a plain
call `length(@{1, 2})` sees the local binding). A plain function called through
a dot runs in the dot frame, so its free names see the receiver's scope and
`self` is the receiver. Reading a method as a value (`$xs.&map`) binds the
receiver into the callable value. `self` is never shadowed.

```frost
double($x) = $x * 2;
greet($name, $greeting = "Hello") = $greeting + ", " + $name;
> @{double(21), greet("Frost"), @{1, 2, 3}.map(&double)}; // @{42, Hello, Frost, @{2, 4, 6}}
sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n);
> sum(100000); // 5000050000
$e = { $x = 10 };
&g = $e.{ $y -> $x + $y };
> @{g(5), 1.{ add($b) = self + $b; add(2) }}; // @{15, 3}
```

### Module paths

A relative module path `./math` (or `../shared/util`) loads a module and
evaluates to its value; the syntax has no `.frost` suffix and no trailing
slash. A module value may be an env namespace, a number, a vector or any other
value, and an env pattern destructures its fields:

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;
> $math.add(2, 3);
if! ./math is { $pi, &add };
> add(4, 5);
```

The filesystem loader resolves `<spec>.frost` first and then
`<spec>/<name>.frost` relative to the importing module's directory. Modules are
cached per interpreter by canonical id after a successful evaluation, and a
cycle is a runtime error. A module body runs as a block in a fresh frame over
the builtins, with no caller bindings or globals; a module ending in name
bindings answers an environment. A host embeds the interpreter with
`Interpreter::with_loader` and `set_base_dir`; `module_paths(source)` lists the
path expressions for preloading.

### Operators

Loosest to tightest: `$` (right associative), `||`, `&&`, `==`/`!=`, the
comparisons, `+`/`-`, `*`/`/`/`%`, unary `-`/`!`, then calls, dots, indexes and
primaries.

- `+` adds numbers, concatenates strings or vectors; `-`, `*`, `/` and `%`
  require numbers; division or remainder by zero is an error. The built-in
  operation applies when both payloads fit, even if the left value carries
  hooks.
- Otherwise the left value's scope is asked for its `add`, `sub`, `mul`, `div`
  or `mod` hook, called with the right operand in a frame on it. Unary `-`
  negates a number directly or calls the value's `neg` hook.
- `==` and `!=` compare data payloads structurally and a pure env through its
  `key` hook chain (data payloads keep their intrinsic equality even with a
  `key` field). Functions and keyless envs are never equal; cyclic or overly
  deep keys are errors.
- `<`, `<=`, `>`, `>=` order by type rank (`nil`, bool, number, string, vector,
  map), then by contents in shortlex order (strings compare shorter-first, then
  UTF-16 code units). Envs participate through `key`; functions, keyless envs
  and NaN cannot be ordered.
- `&&` and `||` short-circuit and return an operand; `!` negates truthiness;
  `[i]` reads `get(i)` in the current frame.

```frost
> @{1 + 2, 2 * 3, 10 / 4, 10 % 4}; // @{3, 6, 2.5, 2}
> @{nil || 5, 0 && 5, !nil};       // @{5, 5, true}
> @{"z" < "aa", @{2} < @{1, 9}};   // @{true, true}
$p = { $k = 2; key = $k };
> @{$p == 2, $p < 3};              // @{true, true}
```

### Control flow and patterns

`if cond then a else b` is an expression; an `if` with no matching branch and no
`else` answers `nil`. A branch block `if { c1 then e1; ... } [else e]` tries
guarded conditions in order, and a pattern block `if scrutinee is { p1 then e1;
... } [else e]` evaluates its scrutinee once. Conditions are joined by `and`;
an atom is an expression tested by truthiness or `expr is pattern`, whose
captures extend later atoms and the branch body. `if`, `is` and `and` are split
points: `and { ... }` is a nested term split and `expr is { ... }` a nested
pattern split; a nested `else` follows its own brace, and a nested split without
`else` falls through to the next enclosing branch. `if? <branch>; rest` uses the
rest of the block as fallback; `if! <condition> [else fallback]; rest` runs
`rest` on success (single condition chain, captures in scope). Both are
statement-only.

Patterns are `_`; `$x`/`&f` captures; `!$x`/`!&f` non-`nil` captures (`false`
matches); `p as $x`; literal `nil`/bool/number/string patterns; vector patterns
`@{}`/`@{ p, ... }` (without `..` exact length; with `..` or `..$rest` a prefix
and suffix, `..$rest` binding the middle); map patterns `#{ key: p, ... }`
(literal keys matched by pure text; exact key set unless a trailing `..`);
env patterns `{ expr = pattern, ... }` (always partial; `nil` never matches;
fields evaluate left to right in a frame on the matched value; `$x`/`!$x`/`&f`
shorthand; captures bound after all fields match); or-patterns `p1 | p2` (first
match wins, failed captures discarded, alternatives may bind different names,
`as` binds tighter than `|`); and `(p with $x = expr, ...)` on an alternative,
whose defaults evaluate left to right in the surrounding frame. Literal, vector
and map patterns never call hooks. A `{` after `is` is an env pattern for
env-field syntax (`expr = pattern`, commas, or a lone name shorthand) and a
branch block otherwise; `{}` is an empty branch block.

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";
> @{describe(-1), describe(0), describe(1)}; // @{negative, zero, positive}
single_positive($xs) = if $xs is { @{} then 0; @{ $only } and $only > 0 then $only } else nil;
> @{single_positive(@{5}), single_positive(@{0})}; // @{5, nil}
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

### Envs and hooks

A block ending in a binding answers the current subject with the frame's own
names added to its scope; at top level that is a pure `env` value. Any non-`nil`
payload can carry fields and methods, and a value whose scope binds `&call` is
callable. A scope can bind hooks, written as definitions: `str = ...` renders
the value, `key = ...` supplies equality/order for a pure env, `add($o) = ...`
(and `sub`, `mul`, `div`, `mod`) are arithmetic fallbacks, `neg = ...` is unary
`-`, `call($x) = ...` is the call protocol, and `get`/`set` answer index reads
and writes in frames on the value. Data payloads ignore scope `key` and
arithmetic hooks when their intrinsic operation applies.

```frost
$p = { $x = 1; str = "p("($x)")"; add($o) = $x + $o; neg = -$x; key = $x };
> @{$p, $p + 1, -$p, $p == 1, $p < 2}; // @{p(1), 2, -1, true, true}
$base = { process = "start -> "(step)" -> end"; step = "base" };
$child = $base.{ step = "child" };
> @{$base.process, $child.process};
// @{start -> base -> end, start -> child -> end}
```

### Collections and interpolation

`get` is forgiving (missing index or key is `nil`); `slice` and `set` check
bounds; `take` and `drop` clip. Vectors and maps are persistent, so every
builtin returns a new value. A string continues with `(expr)` holes rendered the
way `str` does; `?{...}` is a labelled interpolation whose labels are the source
text of each expression with whitespace collapsed, rendering as
`{label = value, ...}` (`?{}` renders as `{}`).

```frost
$name = "Frost";
> @{"hello "($name), "a,b".split(","), @{3, 1, 2}.sort};
// @{hello Frost, @{a, b}, @{1, 2, 3}}
> ?{ 1 + 2, $name }; // {1 + 2 = 3, $name = Frost}
$m = #{"a": 1};
$n = $m.set("b", 2);
> @{$m.["b"], $n.["b"], $n.keys}; // @{nil, 2, @{a, b}}
```

### Errors

A syntax or runtime error carries a one-based position; the CLI prints the
message, source line and caret and exits with status 1:

```text
frost: runtime error: line 1: cannot call a value of type nil
  1 | nope + 1
    | ^
```

`FrostError` has `SyntaxError(Position, String)`,
`RuntimeError(Position, String)` and `IncompleteInput(String)`, with
`message()`, `render(source)`, `is_incomplete()` and `Show`. `IncompleteInput`
keeps the REPL reading a multi-line program.

## Builtins

Method builtins read their subject as `self`; the usual spelling is a dot
(`$xs.push($x)`, `$m.set("k", 1)`, `"a".to_upper`), and a plain call uses the
subject of the frame that wrote it. Eight builtins take no subject: `print`,
`println`, `assert`, `error`, `range`, `make`, `makei` and `singleton`. Builtins
are functions under `&` names and reject named arguments. A dot on an ordinary
value starts from the builtin table, so a local `length($xs) = 99` does not
change `@{1, 2}.length`; an env receiver reads its own scope first. Reading a
builtin through a dot binds the receiver (`$xs.&map`). `nil` has no methods: a
dot on `nil` is transparent and reads the current subject.

- **Output and errors**: `print($v)` (one argument, answers `nil`);
  `println($v?)` (zero or one argument, answers `nil`); `str` (rendered text);
  `type` (`nil`, `bool`, `number`, `string`, `vector`, `map`, `env`);
  `assert($cond, $message)` (both required; raises with the rendered message
  when falsy, else `nil`); `error($message)` (raises).
- **Vectors**: `length`, `is_empty`, `get($i)` (out of range `nil`; `[i]`
  sugar), `set($i, $x)` (bounds error), `push($x)`, `pop`/`peek` (empty
  `nil`), `concat($ys)` (also `+`), `slice($start, $end)` (bounds error),
  `take($n)`/`drop($n)` (clip), `rev`, `sort` (stable; language order;
  incomparable elements error), `sort_by(&f)` (key computed once per element,
  stable), `contains($x)` (by `==`), `map(&f)`/`filter(&f)`, `fold($init, &f)`
  with `f($acc, $item)`, `each(&f)` (answers `nil`); plain builtins
  `make($n, $x)`, `makei($n, &f)` with `f($i)`, `singleton($x)` and
  `range($start, $end)` (exclusive end).
- **Maps**: `length`, `is_empty`, `get($k)` (`nil` when missing), `set($k, $v)`,
  `remove($k)`, `merge($m)` (`$m` wins), `contains($k)`, `keys`/`values` (sorted
  key order), `map(&f)`/`filter(&f)` with `f($key, $value)`, `fold($init, &f)`
  with `f($acc, $key, $value)`, `each(&f)` (answers `nil`). Keys normalize as
  described above.
- **Strings**: `length`, `is_empty`, `get($i)` (one-character string or `nil`),
  `slice($start, $end)` (bounds error), `take($n)`/`drop($n)` (clip), `rev`,
  `concat($t)` (also `+`), `contains($needle)`, `split($sep)` (empty separator
  splits into code points), `join($sep)` on a vector, `trim`, `trim_start`,
  `trim_end`, `to_upper`, `to_lower`, `has_prefix($p)`, `has_suffix($p)`,
  `replace($old, $new)` (first), `replace_all($old, $new)` (every),
  `repeat($n)` (non-negative integer), `parse_number` (`nil` on failure).
  Lengths and indices count code points.
- **Numbers**: `abs`, `ceil`, `floor`, `round`, `trunc`, `sqrt`, `signum`,
  `is_nan`, `is_inf`, `is_finite`, `min($x)`, `max($x)`, `clamp($low, $high)`.

`make`, `makei` and `range` refuse more than 1,000,000 items; comparisons and
`key` chains stop at depth 100; `str` rendering stops at depth 64. Exceeding a
limit raises a runtime error.

## Implementation

The lexer produces tokens with one-based positions, including module path
tokens. The parser keeps call, dot and index spellings separate, desugars
lambdas to `{ call(...) = ... }`, and parses bindings, `=>`/`<=` loops, `<-`
continuations, trailing blocks and UCS forms. Lowering turns all calls into
`CCall`, dots into `CWith`, statements into `CLet`/`CPrepare`/`CEnvValue` chains
and UCS splits into `CTermSplit`/`CPatternSplit` with nested tails; a simple
`if` becomes `CIf`. A program's answer is wrapped in a one-slot `CPrepare`
around `CEnvValue`, which records the final global frame while a name-binding
program still answers `nil`. The evaluator uses immutable frames and a call
record; plain functions extend the caller's frame, callable values open their
captured scope, and the trampoline runs tail calls in constant stack space. The
fast paths for dot name reads and dot calls resolve through the same frame
rules without building frames when unobservable.

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer, positions, escapes, comments, module path tokens. |
| `ast.mbt`, `parser.mbt` | Syntax tree and recursive-descent parser. |
| `lower.mbt`, `ir.mbt` | Lowering and core IR (`CWith`, `CPrepare`, `CEnvValue`, `CUcs`, patterns). |
| `value.mbt`, `env.mbt`, `position.mbt` | Values, frames, diagnostics positions. |
| `eval.mbt` | Evaluator, calls, operators, dots, patterns, UCS splits, trampoline. |
| `module.mbt` | Module loader interface, cache, cycle detection, module evaluation. |
| `builtins.mbt`, `error.mbt` | Builtins and `FrostError`. |
| `cmd/main/main.mbt` | CLI: script, `-e`, stdin, REPL and module preloading. |
| `cmd/golden/main.mbt`, `cmd/examples/main.mbt` | Golden CLI replay and example runner. |
| `editors/vscode/` | TextMate grammar and language configuration. |
| `spec_test.mbt`, `*_test.mbt`, `bench.mbt` | Conformance/unit tests and benchmarks. |

### Public API

`Interpreter` provides `new()`, `with_loader(loader)`, `set_base_dir(dir)`,
`eval(source) -> Value`, `display(value) -> String` and `take_output() -> String`.
`Value` provides `display()`, `is_nil()`, `is_truthy()`, `type_name()`, `Eq` and
`Show` (host `display` does not run Frost code and shows `<env>` for a pure
scope; `Interpreter::display` runs `&str` hooks). `Position` exposes
`new(line, column)`, `line()` and `column()`. `FrostError` has the three cases
above plus `is_incomplete()`, `message()`, `render(source)` and `Show`. Modules
use `ModuleSource::new(id, base_dir, source)`, `ModuleLoad` (`ModuleLoaded` or
`ModuleFailed`), `ModuleLoader = (String, String) -> ModuleLoad` and
`module_paths(source)`.

```moonbit nocheck
///|
fn run() -> Unit raise @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval("$x = 1; $x + 1")
  println(interpreter.display(value)) // 2
  println(interpreter.take_output()) // whatever the program printed
}
```

### Runtime notes

- Values are a value-type payload enum with private boxes for the persistent
  vector and sorted map, sharing `nil`, booleans and small integral numbers
  (`[-16, 2048]`); literals are built once at lowering. Frames carry own names,
  the subject's scope overlay, ambient names, the subject and prepared slots.
- Reading a function wraps it into a callable value over the current payload and
  scope snapshot; tables store raw function entries. Method and index forms lower
  to ordinary calls resolved in the frame, so a value's `get`/`set` hooks shadow
  the builtins there. `&str` rendering is bounded by `MAX_RENDER_DEPTH = 64` and
  ignores the builtin `str` itself.
- Only a pure env payload follows its `&key` chain; data payloads stay intrinsic.
  Keys and nested comparisons stop at `MAX_COMPARE_DEPTH = 100`. `sort` and
  `sort_by` use the standard library's stable sort with a numeric fast path,
  saving the first comparison error until the sort returns; `sort_by` evaluates
  its key once per element.
- `make`, `makei` and `range` enforce `MAX_ITEMS = 1_000_000`. Printing integral
  doubles in the 32-bit range writes digits directly into the output builder;
  `fold`, `each` and `makei` reuse one callback argument array; dot forms with
  one or two written values reuse depth-indexed buffers; small calls keep their
  arguments inline in the call record and `BuiltinArguments`.
- Module paths call the interpreter's loader with the current base directory;
  successful results are cached by canonical id and in-progress ids on
  `module_stack` are cycles. Module bodies run as blocks in a fresh frame over
  the builtins, and the interpreter restores its captured frame, prepared slots
  and base directory afterwards. The CLI preloads sources with `module_paths`
  because its filesystem API is asynchronous while evaluation is synchronous.

## Development

```text
moon check --deny-warn
moon test --target all
moon test --target all --release
moon fmt
moon info
moon bench --target native --release
moon run cmd/golden
moon run cmd/examples
moonx moonbit-community/moongrep -- lint
```

`moon info` updates `pkg.generated.mbti`; `cmd/golden` replays
`golden/cli.jsonl`; `cmd/examples` runs every `examples/*.frost`. Semantic
changes should update both [SPEC.md](SPEC.md) and `spec_test.mbt`. Code follows
the standard library's shape (`///|` blocks, doc comments on public items,
`guard … else` early exits, `StringView` for read-only text) with `moon fmt`
deciding layout.

## License

Apache License 2.0. See [LICENSE](LICENSE).
