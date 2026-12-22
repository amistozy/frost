# Frost

A language with first-class environments, immutable data and UCS-style pattern
matching.

Frost is a small language where an environment — a set of names bound to values
— is an ordinary value. Values are immutable, and functions, records, modules
and closures are all values that carry environments. [SPEC.md](SPEC.md) is the
normative specification, and `spec_test.mbt` is its conformance suite.

## Quick start

```text
moon run cmd/main -- examples/tour.frost   # run one script
moon run cmd/examples                      # run every example
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

From a checkout, `moon run cmd/main --` stands in for the installed `frost`
command. `frost FILE` runs a script, `frost -` reads standard input,
`frost -e SOURCE` prints the result unless it is `nil`, and `frost --help` shows
the usage. Scripts print only with `print`, `println` or `>`; errors go to
standard error with a source line and caret. Module paths resolve from the
script's directory (or the current directory for `-e`, stdin and the REPL).

The REPL evaluates input once it is complete and keeps top-level bindings
(`:help`, `:clear`, `:quit`):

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

### Values and literals

Values are immutable. `//` starts a comment and `;` separates statements
(optional before `}` and at the end of a program). Numbers are decimal IEEE-754
doubles (`42`, `3.5`, `1e3`); strings are double-quoted with `\n`, `\t`, `\r`,
`\\`, `\"`, `\'` and `(expr)` holes. `@{...}` is a vector literal, `#{...}` a
map literal, `{...}` a block or lambda; both literals allow a trailing comma.
Inside a vector literal, `..expr` spreads a vector's elements (or nothing when
`nil`).

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | Absent value; no scope, and a dot on `nil` is transparent. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5` | IEEE-754 double. |
| `string` | `"hello"` | Unicode text; lengths and indices count code points. |
| `vector` | `@{1, 2}` | Persistent indexed sequence. |
| `map` | `#{"a": 1}` | Persistent map with normalized string keys, iterated in sorted key order. |
| `env` | `{ $x = 1 }` | Pure scope value; prints `<env>` unless it defines `str`. Every non-`nil` value can carry a scope and `&call`, so a callable keeps its payload's type. |

Strings print unquoted and collections use their notation. A value's own
`str = ...` hook renders it everywhere, including in collections and map keys.
Map keys normalize to text, so `1` and `"1"` name one entry and a later entry
wins; entries iterate by key string comparison (shorter first, then UTF-16 code
units).

### Environments and blocks

`$x` reads a value, `&f` reads a callable name, and a bare `f` calls it
(`f` takes no arguments when no parentheses follow; `f()` is a syntax error).
Names resolve in the current block, then the subject's scope, then the
builtins, then `nil`; `^` reads the caller's names explicitly. Calling a
non-callable value, including a missing name, is a runtime error.

Bindings are statements: `$x = value`, `&f = value`, and the sugar `op=`
(`+ - * / %`), `.=` (dot tail) and write paths (`$p.$x = 1`,
`$p.$xs.[0] += 10`, `$e.f($x) = body`) rebuild values without mutation. A
binding list (`$a = 1, &b = 2`) evaluates every value and path index in the
starting frame, then applies bindings left to right.

A block answers its last expression, or `nil` when that expression answers
`nil` (`print`, `println`, `assert`, `each`, unmatched `if`). A block ending in
a binding answers its subject (`self`) with the block's names added to the
subject's scope, so at top level `{ $x = 1 }` is an environment value.
`self = value` and `[i] = value` switch the subject (`.e` is sugar for
`self = e`); a dot on `nil` is transparent, so `$n = nil; $n.$x = 1` gives `$n`
an env. Top-level bindings persist across evaluations.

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
> $n.type; // env
```

### Functions and calls

`f($x, $y = default) = body` binds a plain function under `&f`; `_` ignores a
positional argument, and defaults evaluate at call time. A plain call extends
the caller's frame with its parameters (dynamic scope). Reading a function as a
value (`&f`) wraps it in a callable value over the current value and names;
calling that value opens its captured scope. Named arguments (`$x = v`) may
come in any order, and a duplicate is an error; builtins reject them.
`{ $x -> body }` is sugar for `{ call($x) = body }`, and `$e.{ $y -> body }`
closes over `$e`.

A trailing block after a name or dot call is its last lambda argument;
`$x, $y <- f(a); rest` is `f(a) { $x, $y -> rest }`. `f($x = 1) => body` defines
and calls at once (`<= f($x = 1); rest` is its statement form). Tail calls do
not grow the stack.

| Spelling | Meaning |
| --- | --- |
| `f`, `f(args)` | call `&f` with no arguments / with arguments |
| `f $ x` | append the rest as the last argument (`f(a) $ b` is `f(a, b)`) |
| `$xs.f($x)`, `$xs.f` | call `&f` in a frame on `$xs` |
| `$xs.{ ... }` | run a block in a frame on `$xs` |
| `$e.$x`, `$e.&f`, `$xs.[i]` | read a name / `get(i)` in a frame on the receiver |
| `$e.{ $x -> body }` | a lambda closing over the value on `$e` |

A dot opens a frame on its receiver: the receiver's scope gives the frame its
names (with builtins as fallback) and the receiver becomes `self`. Caller
locals are hidden except through `^`, so `length($xs) = 99` does not change
`@{1, 2}.length` (but `length(@{1, 2})` sees it). A method called through a dot
runs in that frame and sees the receiver's fields and `self`; reading it as a
value (`$xs.&map`) binds the receiver into the callable value. `self` is never
shadowed.

```frost
double($x) = $x * 2;
greet($name, $greeting = "Hello") = $greeting + ", " + $name;
> @{double(21), greet($name = "Frost", $greeting = "Hi"), @{1, 2}.map(&double)};
// @{42, Hi, Frost, @{2, 4}}
sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n);
> sum(100000); // 5000050000
$e = { $x = 10 };
&g = $e.{ $y -> $x + $y };
> @{g(5), 1.{ add($b) = self + $b; add(2) }}; // @{15, 3}
```

### Module paths

A relative module path `./math` (or `../shared/util`) loads a module and
evaluates to its value, with no `.frost` suffix and no trailing slash. The value
can be an env namespace or any other value; an env pattern destructures it:

```frost
// next to this script, math.frost exports $pi and &add
$math = ./math;
> $math.add(2, 3);
if! ./math is { $pi, &add };
> add(4, 5);
```

The loader resolves `<spec>.frost` first, then `<spec>/<name>.frost` relative
to the importing module's directory. Modules are cached per interpreter by
canonical id and a cycle is a runtime error. A module body runs as a block in a
fresh frame over the builtins, so a module ending in bindings answers an env. A
host uses `Interpreter::with_loader` and `set_base_dir`; `module_paths(source)`
lists paths for preloading.

### Operators

Loosest to tightest: `$` (right associative), `||`, `&&`, `==`/`!=`, the
comparisons, `+`/`-`, `*`/`/`/`%`, unary `-`/`!`, then calls, dots, indexes and
primaries.

- `+` adds numbers, strings or vectors; `-`, `*`, `/` and `%` require numbers;
  division or remainder by zero is an error. Operations whose payloads do not
  fit fall back to the left value's `add`, `sub`, `mul`, `div` or `mod` hook
  (and `neg` for unary `-`), called in a frame on that value.
- `==` and `!=` compare data structurally and a pure env through its `key` hook
  chain; functions and keyless envs are never equal, and cyclic or deep keys are
  errors. Data values keep their intrinsic equality and order even with a `key`
  field.
- `<`, `<=`, `>`, `>=` order by type rank (`nil`, bool, number, string, vector,
  map), then shortlex contents; envs participate through `key`; functions,
  keyless envs and NaN cannot be ordered.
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

`if cond then a else b` is an expression; with no matching branch and no `else`
it answers `nil`. A branch block `if { c1 then e1; ... } [else e]` tries
conditions in order; a pattern block `if scrutinee is { p then e; ... }
[else e]` evaluates the scrutinee once. Conditions join with `and`, and
`expr is pattern` captures flow to later conditions and the branch. `if`, `is`
and `and` are split points that nest (`and { ... }`, `expr is { ... }`); a
nested split without `else` falls through to the next enclosing branch.
`if? <branch>; rest` uses the rest of the block as fallback;
`if! <cond> [else fallback]; rest` runs `rest` on success (one condition
chain). Both are statement-only.

Patterns are `_`; `$x`/`&f` captures; `!$x`/`!&f` non-`nil` captures; `p as $x`;
literals; vectors `@{}` / `@{ ... }` (optional `..` or `..$rest`); maps
`#{ key: p, ... }` (literal keys by pure text; exact set unless a trailing
`..`); envs `{ expr = pattern, ... }` (partial, `nil` never matches, fields
evaluate left to right in a frame on the value, `$x`/`!$x` shorthand);
or-patterns `p1 | p2` (first match wins, failed captures discarded, `as` binds
tighter than `|`); and `(p with $x = expr, ...)` on an alternative, with
defaults evaluated in the surrounding frame. Literal, vector and map patterns
never call hooks. A `{` after `is` is an env pattern for env-field syntax and a
branch block otherwise; `{}` is an empty branch block.

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";
> @{describe(-1), describe(0), describe(1)}; // @{negative, zero, positive}
$point = { $x = 2; $y = 3 };
> if $point is { $x, $y = $n, $x + $y = 5 } then $n else 0; // 3
single_positive($xs) = if $xs is { @{} then 0; @{ $only } and $only > 0 then $only } else nil;
> @{single_positive(@{5}), single_positive(@{0})}; // @{5, nil}
sign($n) = { if! $n < 0 else "non-negative"; "negative" };
> @{sign(-1), sign(1)}; // @{negative, non-negative}
```

### Environments and hooks

Any value can carry fields and methods, and a value whose scope binds `&call`
is callable. Hooks are definitions in a scope: `str` renders a value, `key`
gives a pure env its equality and order, `add`/`sub`/`mul`/`div`/`mod` and `neg`
are operator fallbacks, `call` is the call protocol, and `get`/`set` handle
indexing in frames on the value. A dot block on an env derives a new env.

```frost
$p = { $x = 1; str = "p("($x)")"; add($o) = $x + $o; key = $x };
> @{$p, $p + 1, $p == 1, $p < 2}; // @{p(1), 2, true, true}
$base = { step = "base" };
$child = $base.{ step = "child" };
> $child.step; // child
```

### Collections and interpolation

`get` is forgiving (a missing index or key is `nil`); `slice` and `set` check
bounds; `take` and `drop` clip. A string continues with `(expr)` holes rendered
like `str`; `?{...}` is a labelled interpolation rendering
`{label = value, ...}` from each expression's source text (`?{}` renders `{}`).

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

Errors carry a one-based position; the CLI prints the message, source line and
caret and exits with status 1:

```text
frost: runtime error: line 1: cannot call a value of type nil
  1 | nope + 1
    | ^
```

`FrostError` has `SyntaxError(Position, String)`, `RuntimeError(Position, String)`
and `IncompleteInput(String)`, with `message()`, `render(source)`,
`is_incomplete()` and `Show`. `IncompleteInput` keeps the REPL reading.

## Builtins

Method builtins read their subject as `self` (with a dot like `$xs.push($x)`, or
a plain call's current subject). Eight take no subject: `print`, `println`,
`assert`, `error`, `range`, `make`, `makei` and `singleton`. Builtins reject
named arguments. A dot on an ordinary value starts from the builtin table, so a
local `length($xs) = 99` does not change `@{1, 2}.length`; an env receiver reads
its own scope first. Reading a builtin through a dot binds the receiver
(`$xs.&map`). A dot on `nil` reads the current subject.

- **Output and errors**: `print($v)`, `println($v?)`, `str`, `type`, `assert($cond,
  $message)` (both arguments required; raises when falsy), `error($message)`.
- **Vectors**: `length`, `is_empty`, `get($i)` (`nil` out of range; `[i]`),
  `set($i, $x)` (bounds error), `push($x)`, `pop`/`peek` (empty `nil`),
  `concat($ys)` (`+`), `slice($start, $end)` (bounds error), `take`/`drop`
  (clip), `rev`, `sort` (stable, language order), `sort_by(&f)` (key once per
  element), `contains($x)` (`==`), `map(&f)`, `filter(&f)`, `fold($init, &f)`
  with `f($acc, $item)`, `each(&f)` (`nil`); plain `make($n, $x)`,
  `makei($n, &f)` with `f($i)`, `singleton($x)`, `range($start, $end)`
  (exclusive).
- **Maps**: `length`, `is_empty`, `get($k)` (`nil`), `set($k, $v)`,
  `remove($k)`, `merge($m)` (`$m` wins), `contains($k)`, `keys`/`values`,
  `map(&f)`/`filter(&f)` with `f($key, $value)`, `fold($init, &f)` with
  `f($acc, $key, $value)`, `each(&f)` (`nil`).
- **Strings**: `length`, `is_empty`, `get($i)` (one character or `nil`),
  `slice($start, $end)` (bounds error), `take`/`drop` (clip), `rev`,
  `concat($t)` (`+`), `contains($needle)`, `split($sep)` (empty separator splits
  code points), `join($sep)`, `trim`, `trim_start`, `trim_end`, `to_upper`,
  `to_lower`, `has_prefix($p)`, `has_suffix($p)`, `replace($old, $new)` (first),
  `replace_all($old, $new)` (every), `repeat($n)`, `parse_number` (`nil` on
  failure).
- **Numbers**: `abs`, `ceil`, `floor`, `round`, `trunc`, `sqrt`, `signum`,
  `is_nan`, `is_inf`, `is_finite`, `min($x)`, `max($x)`, `clamp($low, $high)`.

`make`, `makei` and `range` refuse more than 1,000,000 items; comparisons and
`key` chains stop at depth 100; `str` rendering stops at depth 64.

## Implementation

The interpreter is written in [MoonBit](https://www.moonbitlang.com/) with
persistent `@immut/vector` and `@immut/sorted_map`. A lexer and
recursive-descent parser build a syntax tree; lowering turns it into a small
core IR; an evaluator walks it with immutable frames and a tail-call trampoline.
Source layout: `token.mbt`, `ast.mbt`, `parser.mbt` (front end); `lower.mbt`,
`ir.mbt` (lowering); `value.mbt`, `env.mbt`, `eval.mbt`, `builtins.mbt`,
`module.mbt`, `error.mbt` (runtime); `cmd/` (CLI, golden runner, examples);
`editors/vscode/` (editor support); `spec_test.mbt`, other `*_test.mbt` files and
`bench.mbt` (tests and benchmarks).

### Public API

`Interpreter` offers `new()`, `with_loader(loader)`, `set_base_dir(dir)`,
`eval(source) -> Value`, `display(value) -> String` and `take_output() -> String`.
`Value` offers `display()`, `is_nil()`, `is_truthy()`, `type_name()`, `Eq` and
`Show` (host `display` is pure; `Interpreter::display` runs Frost hooks).
`Position` has `new`, `line` and `column`; `FrostError` has the three cases
above plus `is_incomplete`, `message`, `render` and `Show`. Modules use
`ModuleSource::new(id, base_dir, source)`, `ModuleLoad`
(`ModuleLoaded`/`ModuleFailed`), `ModuleLoader = (String, String) -> ModuleLoad`
and `module_paths(source)`.

```moonbit nocheck
///|
fn run() -> Unit raise @frost.FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval("$x = 1; $x + 1")
  println(interpreter.display(value)) // 2
  println(interpreter.take_output()) // whatever the program printed
}
```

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
changes should update both [SPEC.md](SPEC.md) and `spec_test.mbt`.

## License

Apache License 2.0. See [LICENSE](LICENSE).
