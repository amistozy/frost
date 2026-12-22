# Frost

Frost is a small expression-oriented language with dynamic typing, immutable
persistent data, and first-class scopes. Its conditionals use UCS-style pattern
matching: `if`, `is`, and `and` are split points that can nest freely, and every
branch carries an expression.

Frost is implemented as a tree-walking interpreter in
[MoonBit](https://www.moonbitlang.com/): a lexer and recursive-descent parser
build a syntax tree, lowering turns it into a small core IR, and an evaluator
walks that IR with a tail-call trampoline. Vectors and maps are MoonBit's
persistent `@immut/vector` and `@immut/sorted_map`.

## Quick start

From a checkout:

```text
moon run cmd/main -- examples/tour.frost   # run one script
moon run cmd/examples                      # run every example
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

The installed command is `frost`; from a checkout, `moon run cmd/main --` stands
in for it. `examples/` holds a tour, FizzBuzz, a multiplication table, a lazy
stream, a record/lens example, an operators example, open recursion, sorting,
quicksort, closures, ambient lookup, a loop example, and a UCS conditional
showcase.

| Invocation | Runs |
| --- | --- |
| `frost FILE` | the program in `FILE` |
| `frost -` | the program on standard input |
| `frost -e SOURCE` | `SOURCE`, then prints its value |
| `frost` | the interactive REPL |
| `frost --help`, `frost --version` | the usage text or the version |

A script prints only what it writes with `print`, `println` or `>`; `-e` also
shows the value of its last expression. The REPL evaluates input as soon as it
is complete, so definitions and blocks may span lines, and top-level bindings
persist. `:help` lists the commands, `:clear` clears the screen, and `:quit`
leaves.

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

`$numbers = ...` extends the environment. Builtins return new values, so
`$counts` still lacks `"three"`. A trailing `{ ... }` block after a name or dot
call is appended as the call's last argument; a block with no `->` header is a
zero-argument lambda. `fact(...)` calls the function bound by the definition.

## Language

### Source and values

`//` starts a comment. Statements are separated by `;`, which may be omitted only
before a closing `}` and at the end of the program. A newline is not a separator:
when the next token can continue the expression, it does.

Numbers are decimal (`42`, `3.5`, `1e3`) and always IEEE-754 doubles. Strings are
double-quoted, with `\n`, `\t`, `\r`, `\\`, `\"` and `\'`; a `(expression)` after
the quotes interpolates. `@{...}` is a vector literal, `#{...}` a map literal, and
`{...}` is a block or lambda. Inside a vector literal, `..expr` spreads a
vector's elements in order; `nil` contributes nothing, so
`@{1, ..if $ok then @{2, 3}, 4}` is a conditional spread. Any other spread value
is a runtime error.

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | The absent value: a missing `get`, an empty `pop`/`peek`, or a failed `parse_number`. Carries no scope; a dot on `nil` is transparent. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5`, `1e3` | IEEE-754 double, printed without a trailing `.0`. |
| `string` | `"hello"` | Unicode text; `length` counts code points. |
| `vector` | `@{1, 2, 3}` | Persistent indexed sequence. |
| `map` | `#{"a": 1}` | Persistent map whose keys are normalized to strings. |
| `env` | `{ $x = 1 }`, `{}`, `{ $x -> $x + 1 }` | A pure scope value; prints as `<env>`. Every value except `nil` can carry fields and a `&call` field, so a lambda or escaped function has its payload's type. |

A value's text is meant for a reader: strings are unquoted and collections use
their notation, so `@{1, "2"}` and `@{1, 2}` both print `@{1, 2}` but are not
equal.

A map key is the value's text form: a string is itself, an env at top level
answers through its own `str`, and every other value uses its display text (a
nested env inside a collection is `<env>`). Thus `1` and `"1"` name one entry.

```frost
> #{"b": 2, "a": 1, 1: "one", true: "yes"}; // #{1: one, a: 1, b: 2, true: yes}
> #{"a": 1, "1": "text", 1: "one"}; // #{1: one, a: 1}: the later key wins
$k = { str = "k" };
> #{$k: 1, "k": 2}; // #{k: 2}: the env answered "k"
$e = {};
> #{ $e: 1 }.keys; // @{<env>}: no str, so <env>
```

```frost
$xs = @{1, 2};
> @{0, ..$xs, 3};                // @{0, 1, 2, 3}
> @{..$missing, ..nil, 4};       // @{4}: missing names and nil are nil
> @{1, ..if false then @{2}, 3}; // @{1, 3}
```

### Names and bindings

There are two kinds of names, and both slots hold ordinary values and take the
same binding syntax:

- `$x` reads the value in the `$` slot.
- `&x` reads the value in the `&` slot; the bare name `x` calls it.

A call always travels through a name, so a value that should be called is given
an `&` name first. A `&` name may hold data or a callable value — any value whose
scope carries `&call`; calling a non-callable value is a runtime error.

A normal name read checks the current frame's own names, then the subject's scope
overlay, then the shared builtin table; a name none of them holds reads as
`nil`. Every frame thus logically captures every name, with `nil` as the default.
Code inside a dot frame (or callable value frame) reads names from the frame that
opened it explicitly with `^`: `^$x` and `^&f` read the caller's `$` and `&`
slots, and `^f(...)` or `^f` calls an ambient `&f`; an absent ambient name also
reads as `nil`. The prefix reads only the ambient table and is read-only: `^`
cannot be bound or written. Calling a name whose value is `nil` (including a
missing one) is a runtime error, `cannot call a value of type nil`. A plain
function call extends the caller's frame with its parameters in `own`; it does
not open a fresh frame.

A binding is a statement, not an expression: it extends the environment for the
rest of the block and has no value. (A block ending in one answers the current
subject with the new names in its scope; at top level that is the environment it
built, and a host evaluating a program that ends in one gets `nil` because there
is no final expression.)

`$x = value` and `&f = value` bind the two slots. Either holds any value, and both
accept the same binding forms: `=`, `op=`, `.=`, and write paths. Several
bindings may share one statement; every right-hand side is read in the
environment the statement started in, then the bindings apply left to right. A
path write reaches and writes its target when its turn comes, against the value
the target then holds, so two path writes compose while their values still read
the starting frame.

```frost
$count = 1;
$count += 1;
> $count; // 2
$a = 1, &b = 2;
> @{$a, &b}; // @{1, 2}
```

`$x op= v` is `$x = $x op v` for `+`, `-`, `*`, `/` and `%`; `$x .= tail` is
`$x = $x.tail`. The same forms work on `&` names (`&x += 1`, `&x .= tail`). A
write path (`$p.$x`, `&p.$x`, `$p.$xs.[0] += 10`) rebuilds the value along the
path and leaves the old one untouched; its right-hand side is read in the frame
the statement started in, and the write is applied when the element's turn
comes.

```frost
$p = { $x = 1; $xs = @{1, 2} };
$p.$x = 2;
$p.$xs.[0] += 10;
> @{$p.$x, $p.$xs.[0]}; // @{2, 11}
```

`self = value` and `[i] = value` bind the **subject** instead of a name: they open
a frame on the value, the way a dot does. A leading `.` is sugar for `self =`, so
`.value` is the same statement. Every subject switch follows one rule:

- the new frame's `bindings` is the receiver's scope overlay — its own names for
  an env, empty for a literal (the shared builtin table remains the final lookup
  fallback, and an absent name reads as `nil`);
- the frame's earlier own names sink into the ambient: they stay readable only
  through `^`, no longer join the scope a block answers, and a closure made
  after the switch does not capture them;
- the previous subject's scope is forgotten.

A `nil` receiver is transparent: a dot on `nil` opens no frame and keeps the
current subject, so `nil.{ ... }`, `nil.name`, `nil.$x`, `nil.f(...)` and
`nil.[i]` run their body in the current frame. `self = nil` switches nothing,
and because `nil` carries no scope, attaching names through a transparent `nil`
dot extends the current subject: at top level `$n = nil; $n.$x = 1` leaves `$n`
as an env with `$x = 1`. This is what makes `.if cond then { $x += 1 }` thread
the updated env when `cond` is true and leave `$x` unchanged when it is false.

Index entries and path writes are applied in order, so they compose, and every
right-hand side reads the old subject or starting frame.

```frost
$xs = @{1, 2};
> $xs.{[0] = 9};              // @{9, 2}
> $xs.{[0] = 9, [1] = 8};     // @{9, 8}
> $xs.{[0] = [1], [1] = [0]}; // @{2, 1}: both values read the old subject
$ys = @{1, 2, 3};
> { $ys.[0] = $ys.[2], $ys.[2] = $ys.[0]; $ys }; // @{3, 2, 1}
> 1.{ .2; self };             // 2: `.e` is sugar for `self = e`
$n = nil;
$n.$x = 1;
> $n.type;                     // env: attaching a name to nil gives an env
```

`> expr` prints `expr` and answers `nil`, like `println`. It is a statement
only; inside an expression `>` is the comparison.

### Blocks and scopes

A block is an expression that runs in a scope. A binding statement extends the
environment as a side effect. An expression statement only evaluates for its
value and effects without changing the subject; a leading `.e` is sugar for
`self = e`, so it threads the value as the subject for what follows.

A block answers:

- its last expression's value;
- otherwise, the current subject with the frame's own names added to its scope.
  This covers an empty block, a name binding and a subject write alike: a
  subject switch (`self =` or an index entry) empties `own` and sinks earlier
  names into the ambient, so a block ending directly in one answers just that
  subject, while a name bound after the switch joins the answered scope. At top
  level the subject is the builtin environment, so a binding block answers an
  env value.

`print`, `println`, `assert`, `each`, `> expr`, and an `if` (or an omitted
`if!` fallback) that matches no branch answer `nil`, so a block ending in one
answers `nil`.

```frost
$x = 1;
> { $x = 2; $x }; // 2: the block's own $x
> $x;             // 1: the block's scope stayed in the block
.if false then { $x += 1 };
> $x; // 1: a missing branch answers nil, and self = nil switches nothing
.if $x == 1 then { $x += 1 };
> $x; // 2: the branch answers the env carrying the update
```

### Functions and closures

`f($x) = expr` stores a plain function under `&f` in the current environment; a
bare `f(...)` calls it. A plain call is dynamic: it extends the caller's frame
with the parameters, so free names resolve in the calling frame. Reading `&f` as
a value wraps it in a callable value — the current payload, the frame snapshot,
and `&call = function`; at top level `&f` has payload `env` and prints as `<env>`.
A builtin follows the same rule: `$xs.&map` is `$xs.{ &call = &map }`, so its
payload is still `$xs` (type `vector`) and calling it later from another frame
still maps `$xs`.

A definition with no parameters drops the parentheses, so `f = expr` binds a
zero-parameter function. Parameters may have defaults, named arguments may be
supplied in any order at the call site, and `_` is a wildcard parameter that
consumes its positional argument without binding a name (multiple wildcards are
allowed and cannot take defaults).

```frost
double($x) = $x * 2;
> double(21); // 42
> &double;    // <env>: the callable value wrapping double at top level
greet($name, $greeting = "Hello") = $greeting + ", " + $name;
> greet("Frost");                       // Hello, Frost
> greet($greeting = "Hi", $name = "F"); // Hi, F
> @{1, 2, 3}.map(&double);              // @{2, 4, 6}
third(_, _, $x) = $x;
> third(1, 2, 3); // 3
```

A `=>` form defines a function and calls it at once: parameters start from the
values written beside them, or from the names themselves where none was written.
Every parameter defaults to the name it shadows, and that name exists only inside
the body; a recursive call that leaves a parameter out carries the caller's
current value for that name.

```frost
> f($i = 3, $acc = 0) => { if $i == 0 then $acc else { $acc += $i; f($i - 1) } }; // 6
$i = 2;
> @{f($i) => $i * 10, f => 7}; // @{20, 7}
```

A flattened named let moves the arrow to the left and mirrors it as `<=`: the
label names the loop and its starting parameters, and the rest of the block is
its body. `<= f($x = 1); rest` is `f($x = 1) => { rest }`. Like `<-`, the label
must start a statement; in an expression `<=` is still the comparison operator.

```frost
<= sum_to($n = 10, $acc = 0);
$acc += $n;
if $n == 0 then $acc else sum_to($n - 1) // 55
```

| Spelling | Meaning |
| --- | --- |
| `f($x) = body` | define; `$x` is required |
| `f(_, $x) = body` | define; the first positional argument is ignored |
| `f($x = 1) = body` | define; `1` is the default when `$x` is left out |
| `f($x) => body` | define and call; `$x` starts from the value it has there |
| `f($x = 1) => body` | define and call; `$x` starts from `1` |
| `f = body` | define with no parameters; a bare `f` calls it |
| `f($x = 1) { body }` | call `&f` with a named argument and a trailing lambda |

A lambda literal uses the same model: `{ $x, $y -> body }` desugars to the block
`{ call($x, $y) = body }`, i.e. the current value with its scope extended by
`&call`. Calling a name that holds it opens that value's scope and invokes its
`&call` field there. Free names and `self` therefore resolve in the captured
value — not in the call site or a dot receiver. A lambda value has its payload's
type and prints by payload (`<env>` at top level). A lambda written after a dot,
`$e.{ $y -> body }`, closes over the value on `$e`, so `self` sees that receiver.

```frost
$x = 2;
foo = $x;
show = {
  $x = 42;
  foo
};
> show; // 42: a direct call sees the caller's $x
$x = "global";
who = $x;
bar(&f) = { $x = "local"; f };
> bar(&who); // global: &who captured the top-level snapshot where it was read
$xs = @{1, 2};
> $xs.map { $x -> self.type }; // @{env, env}: the closure's subject is its env
$outer = "outer";
$e = {
  $outer = "inner";
  run(&f) = f(0);
};
> $e.run { $x -> $outer }; // outer: not $e's "inner" field
$e = { $x = 10 };
&g = $e.{ $y -> $x + $y };
> g(5); // 15: the dot lambda closed over $e
```

A trailing block after a call is appended as the call's last argument. A block
with an arrow header is that lambda; a plain block becomes a zero-argument
lambda. `$x, $y <- f(a); rest` is `f(a) { $x, $y -> rest }`; the bare
`<- f(a); rest` is `f(a) { rest }`. The rest is a closure scope of its own and
runs when the call runs it.

```frost
apply0(&thunk) = thunk;
apply1($x, &f) = f($x);
> apply0 { 41 + 1 };              // 42
> { $x <- apply1(41); $x + 1 };   // 42
> { $acc, $x <- @{1, 2, 3}.fold(0); $acc + $x }; // 6
```

A call in tail position does not grow the host stack, whether it calls a
definition or a callable value.

```frost
sum($n, $acc = 0) = if $n == 0 then $acc else sum($n - 1, $acc + $n);
> sum(100000); // 5000050000
```

### Calls and the dot

A call's callee is always a name. If the value under `&f` is a plain function,
the call extends the caller's frame with the parameters in `own` (dynamic scope);
if it is a value whose scope carries `&call`, the call opens that value's scope
and runs `&call` there with the same arguments, with the value as `self`. Reading
a function as a value creates such a callable value over the current scope, so an
escaped function is a callable value whatever its payload.

| Spelling | Meaning |
| --- | --- |
| `f` | call `&f` with no arguments |
| `f($x, $y = 2)` | call with a positional and a named argument |
| `f $ x` | apply `&f` to the rest of the expression |
| `$xs.f($x)` | call `&f` in a frame on `$xs` |
| `$xs.f` | the same call with no arguments |
| `$xs.{ ... }` | run a block in a frame on `$xs` |
| `$e.{ $x -> body }` | a lambda literal closing over the frame on `$e` |
| `$e.$x`, `$e.&f` | read a name in the frame on `$e` |
| `$xs.[i]` | `get(i)` in that frame |

A dot opens a fresh frame on its receiver:

- `bindings` is the receiver's scope overlay — its own names for an env, and
  empty for a literal, with the shared builtin table as the final lookup fallback
  and `nil` for an absent name;
- `subject` is the receiver;
- `ambient` is the caller's names plus the frame's earlier own names.

A plain function call is not a dot form: it extends the current frame with its
parameters in `own` and leaves `bindings`, `ambient` and `subject` alone.

A normal lookup tries `own`, then `bindings`, then the shared builtin table, then
`nil`; names bound inside a block shadow the receiver's scope. The `ambient` is not part
of normal lookup: read it explicitly with `^`, as in `$e.{ ^$later }`. The
previous subject's table is forgotten, and the receiver is not passed as an
argument. A dot on `nil` is transparent: it opens no frame, keeps the caller's
subject and evaluates the body in the caller's frame, so `nil.type` asks the
current subject's type and `nil.f()` calls a name from the current frame. A
`nil` receiver carries no scope; attaching names through it extends the current
subject instead. `self` is a keyword: it reads the frame's subject, or the
environment an env subject has built, and no binding can shadow it. A block
after a dot may
be a lambda literal: `$e.{ $y -> body }` is the env block `{ call($y) = body }`
evaluated in the frame on `$e`, so the closure sees `$e`'s names and `self`.

```frost
> @{1, 2, 3}.map { $x -> $x * 2 }; // @{2, 4, 6}
> @{1, 2}.length; // 2
> 1.{ add($b) = self + $b; add(2) }; // 3: a local method reads the receiver
length($xs) = 99;
> @{1, 2}.length;  // 2: the frame brings the builtin
> length(@{1, 2}); // 99: a plain call reads the binding
$e = { $x = 1 }; $later = 3;
> $e.{ @{$x, ^$later} }; // @{1, 3}
```

### Module paths

A relative module path expression `./math` (or `../shared/util`) loads a module
and evaluates to its value. The syntax has no `.frost` suffix and no trailing
slash, and the path ends at whitespace or punctuation. The value can be an env
namespace (the answer of a file ending in bindings), a number, a vector, a
callable value, or any other value; an env pattern destructures named fields:

```frost
$math = ./math;
> $math.add(2, 3);
if! ./math is { $pi, &add };
> add(4, 5);
```

The default filesystem loader resolves `<spec>.frost` first and then
`<spec>/<name>.frost` (the directory entry named after the last segment),
relative to the importing module's directory. Modules are cached per interpreter
by canonical path, initialized once, and a cycle is a runtime error. A host
embeds the interpreter with `Interpreter::with_loader` and `set_base_dir`;
`module_paths(source)` lists the path expressions in a source so the CLI can
preload module sources before evaluation.

### Operators

Loosest to tightest: `||`, `&&`, `==`/`!=`, the comparisons, `+`/`-`, `*`/`/`/`%`,
unary `-`/`!`, then calls, dots, indexes and primaries. `$` binds loosest and is
right associative.

- `+` adds numbers, concatenates strings or vectors; `-`, `*`, `/` and `%`
  require numbers. Division by zero is an error.
- A pair the arithmetic operators cannot use asks the **left** value for `add`,
  `sub`, `mul`, `div` or `mod`, in a frame on it.
- Unary `-` negates a number directly; any other value is asked for its `neg`
  hook, called in a frame on that value.
- `==` and `!=` read an env's `key` on both sides, then compare structurally.
  Functions and keyless envs are never equal; a cyclic `key` chain is reported.
- `<`, `<=`, `>`, `>=` order every data value by type rank (`nil`, bool, number,
  string, vector, map), then by contents in shortlex order. Envs take part
  through `key`; functions, keyless envs and NaN are reported.
- `&&` and `||` short-circuit and return an operand. `!` negates truthiness.
  `[i]` is `get(i)`.

```frost
> @{1 + 2, 2 * 3, 10 / 4, 10 % 4}; // @{3, 6, 2.5, 2}
> @{nil || 5, 0 && 5};             // @{5, 5}
> @{"z" < "aa", @{2} < @{1, 9}};   // @{true, true}
$p = { $k = 2; key = $k };
> @{$p == 2, $p < 3};              // @{true, true}
```

### Control flow

A block `{ ... }` is an ordinary statement block. `if` is an expression; the
UCS-style form writes conditions without parentheses and marks branches with
`then` / `else`, both of which carry an expression:

```frost
classify($n) = if $n < 0 then "negative" else if $n == 0 then "zero" else "positive";
> @{classify(-1), classify(0), classify(1)};
// @{negative, zero, positive}
> if false then "yes"; // nil: an `if` without else answers nil
> 1.{ if true then self }; // 1: `then` always carries an expression
```

A branch block tries guarded conditions in order; `else` sits after its closing
brace:

```frost
describe($n) = if {
  $n < 0 then "negative";
  $n == 0 then "zero"
} else "positive";
> @{describe(-1), describe(0), describe(1)}; // @{negative, zero, positive}
> 1.{ if { true then self } else 5 }; // 1
```

`is` introduces a pattern. A pattern block splits one scrutinee over several
patterns, and each branch may add further conditions with `and`:

```frost
sum_or_zero($xs) = if $xs is @{ $a, $b } then $a + $b else 0;
single_positive($xs) = if $xs is { @{} then 0; @{ $only } and $only > 0 then $only } else nil;
> @{sum_or_zero(@{1, 2}), sum_or_zero(@{1}), single_positive(@{5}), single_positive(@{0})};
// @{3, 0, 5, nil}
```

Patterns are:

- `_`, which matches anything without binding; `$x` / `&f`, which match any
  value and bind it to that name slot; `!$x` / `!&f`, which match only non-`nil`
  values and bind them (`false` still matches); and `p as $x`, which matches `p`
  and also binds the whole value to `$x`;
- literal patterns: `nil`, booleans, numbers (including negative numbers) and
  strings;
- vector patterns `@{}` / `@{ p, ... }`: without `..` the length must equal the
  number of patterns; with at most one `..` or `..$rest` between a fixed prefix
  and fixed suffix, the value must have at least that many items and `..$rest`
  binds the middle items as a new vector;
- map patterns `#{ key: p, ... }`: keys are literal `nil`, booleans, numbers or
  strings; without `..` the key set must match exactly, while `..` allows extra
  entries;
- env patterns `{ expr = pattern, ... }`: there is no `..`, because an env may
  carry any bindings and is never matched exhaustively;
- or patterns `p1 | p2`: alternatives are tried left to right, the first match
  supplies its captures, and failed alternatives discard any captures they
  collected. Alternatives need not bind the same names; a name not bound by the
  selected alternative resolves in the surrounding frame. `as` binds tighter
  than `|`, and parentheses group patterns, so `(1 | 2) as $x` aliases the whole
  choice;
- `(p with $x = expr, &f = expr)` on an alternative adds bindings when it
  matches: defaults are evaluated left to right in the surrounding frame (they
  do not see captures of the pattern or earlier defaults), and `with` may not
  rebind a name the alternative already binds or repeat a name. `with` is only allowed on an
  alternative of `|`.

Env patterns are always partial. A `nil` value never matches an env pattern: the
match fails before any field expression is evaluated, so an env pattern works
directly on a forgiving lookup such as `$m.get($key) is { $x }`. Otherwise,
fields are checked from left to right: each `expr` is evaluated in a frame on the
matched value (the same frame a dot form opens on it, including the shared
builtin fallback) and its result is matched against `pattern`. `$x` abbreviates
`$x = $x`, `!$x` abbreviates `$x = !$x`, and `&f` / `!&f` abbreviate `&f = &f`
/ `&f = !&f`. Extra env bindings are ignored. Evaluation uses ordinary Frost
rules, so field expressions may call methods or hooks; a missing name reads as
`nil` (so `{ $x }` matches a missing field as `nil`, while `!$x` requires a
non-nil value), and other evaluation errors are reported as runtime errors
rather than treated as a mismatch. Captures are bound only after all fields
match; earlier captures do not affect later field expressions, and a failed
field stops evaluation of the remaining fields.

```frost
$point = { $x = 2; $y = 3 };
if $point is { $x, $y = $n, $x + $y = 5 } then $n else 0

$box = { $value = 10; scale($k) = $value * $k };
if $box is { $value, &scale } then scale(2) else 0

$m = #{"a": 1};
if $m.["a"] is !$value then $value else 0
```

Or-patterns can nest anywhere a pattern is accepted, including vector elements,
map values, env field patterns and whole env patterns. A later `and` condition
failing does not retry another alternative. `with` defaults run only when their
alternative matches; an error raised while evaluating a default propagates as a
runtime error. `|` is a pattern token only; `||` remains the logical operator.

```frost
if $n is 1 | 2 then "small";
$m = #{"a": 5};
if $m.["a"] is !$x | (nil with $x = 0) then $x else 0
```

Literal, vector and map patterns are pure structural checks and never call hooks.
A `{ ... }` after `is` is an env pattern when it uses env-field syntax
(`expr = pattern`, commas, or a lone `$x` / `&f` / `!$x` / `!&f` shorthand), and
a pattern branch block otherwise.

Conditions are joined by `and`, and captures flow to the right and into the
selected branch. `expr is $x` binds any value; `expr is _` evaluates for its
effects. `if`, `is`, and `and` are all split points and may nest arbitrarily:
`and { ... }` is a nested term split and `expr is { ... }` is a nested pattern
split. A nested split's `else` follows its own closing brace; without an `else`,
failure falls through to the next branch of the enclosing split.

```frost
if @{1, 2} is @{ $a, ..$rest } and $a + 1 is $n and $n > 0 then $n else 0
if @{0} is {
  @{ $a } and { $a > 0 then "positive" } else "zero"
} else "other"
parity($n) = if {
  $n < 0 then "negative";
  $n % 2 is { 0 then "even"; _ then "odd" }
};
> @{parity(-1), parity(0), parity(3)}; // @{negative, even, odd}
```

An `if` with no matching branch and no `else` answers `nil`. `if?` keeps the
matching branch inline and uses the rest of the enclosing block as fallback;
`if!` writes the failure branch inline and runs the rest on success:

```frost
describe($n) = {
  if? {
    $n < 0 then "negative";
    $n == 0 then "zero"
  };
  "positive"
};
sign($n) = {
  if! $n < 0 else "non-negative";
  "negative"
};
> @{describe(-1), describe(0), describe(1)}; // @{negative, zero, positive}
> @{sign(-1), sign(1)}; // @{negative, non-negative}
> 1.{ if? true then self; 2 }; // 1
> 1.{ if! false; 2 }; // nil
```

`if?` and `if!` are statement-only and share `is` / `and` conditions with `if`.
Every `if?` branch has a `then` expression and `if?` does not take an `else`.
`if!` takes a single condition chain (no nested splits) with an optional
`else fallback` before the `;`; an omitted fallback answers `nil` when the
condition fails. Captures from a successful `if!` condition remain in scope in
the rest of the block. Loops are recursive functions with the call in tail
position.

### Envs and hooks

A block that ends in a binding answers the current subject with the frame's
names laid over its scope; at top level the current subject is the pure `env`
payload, so `$e = { $x = 1 }` is a first-class scope. `nil` carries no scope:
attaching names to it through a transparent dot produces an env instead. An env
prints as `<env>` unless it binds its own `str`, and takes part in `==` and
ordering through `key`. Any non-`nil` payload can carry fields and methods:
`$x = 42; $y = $x.{ $z = 1 }` is still the number 42 with `$z` in its scope. A method is a function binding in the
value's scope; the dot frame makes the scope visible and binds `self` to the
receiver. A value whose scope binds `&call` is callable: `&f = $e` then `f(...)`
opens `$e`'s scope and invokes its `&call` field there. A named function member is
a plain function; a dot call runs it in the frame on the value, and reading it as
a value (`$e.&f`) wraps it in a callable value over that value.

```frost
$point = {
  $x = 1;
  $y = 2;
  shifted($dx, $dy) = { $x = $x + $dx; $y = $y + $dy }
};
> @{$point.$x, $point.{ $x + $y }}; // @{1, 3}
$moved = $point.shifted(10, 20);
> @{$moved.$x, $moved.$y}; // @{11, 22}
```

An env can answer its own text, arithmetic and comparison: `str` is its
rendering, `add`/`sub`/`mul`/`div`/`mod` the binary operator fallbacks, `neg`
the unary negation hook, and `key` its place in equality and order. `key` may be
any data value; an env key is followed through its own `key`. A map key is the
env's text, never its `key`.

```frost
$p = { $x = 1; str = "p("($x)")"; add($o) = $x + $o; neg = -$x; key = $x };
> @{$p, $p + 1, -$p, $p == 1, $p < 2}; // @{p(1), 2, -1, true, true}
```

A dot block on an env derives a new env, and a method can be overridden:

```frost
$base = { process = "start -> "(step)" -> end"; step = "base" };
$child = $base.{ step = "child" };
> @{$base.process, $child.process};
// @{start -> base -> end, start -> child -> end}
```

### Strings, vectors and maps

`get` is forgiving: a missing index or key is `nil`. `slice` and `set` check
their bounds; `take` and `drop` clip.

```frost
> @{"你好".length, "a,b,c".split(",").join("-")}; // @{2, a-b-c}
$xs = @{1, 2, 3};
> @{$xs.[1], $xs.rev, $xs.contains(2)}; // @{2, @{3, 2, 1}, true}
> @{3, 1, 2}.sort;                       // @{1, 2, 3}
$m = #{"a": 1};
$n = $m.set("b", 2);
> @{$m.["b"], $n.["b"]}; // @{nil, 2}
> $n.keys;               // @{a, b}
```

### Interpolation

A string continues with `(expression)` where a value belongs; the text after the
hole continues the same literal.

```frost
$name = "Frost";
> "hello "($name)"!";             // hello Frost!
> "n = "(1 + 1);                 // n = 2
> "a"(1)"b"(2);                  // a1b2
```

`?{ ... }` is a labelled interpolation: each comma-separated expression is
written with its source text as a label, with runs of whitespace collapsed to one
space and outer whitespace removed. `?{}` is the empty labelled string.

```frost
$name = "Frost";
> ?{ 1 + 2 };         // {1 + 2 = 3}
> ?{ $name, 1 + 1 };  // {$name = Frost, 1 + 1 = 2}
```

### Errors

A syntax or runtime error carries a position. The CLI prints the message, the
source line and a caret, then exits with status 1:

```text
frost: runtime error: line 1: cannot call a value of type nil
  1 | nope + 1
    | ^
frost: syntax error: line 1, column 6: expected an expression, found `;`
  1 | $x = ;
    |      ^
```

`FrostError` has `SyntaxError(Position, String)`, `RuntimeError(Position, String)`
and `IncompleteInput(String)`. `message` is the one-line summary and
`render(source)` adds the quoted line and caret. The REPL uses `IncompleteInput`
to keep reading multi-line input.

## Builtins

Method builtins read a subject as `self`; the usual spelling is a dot
(`$xs.push($x)`, `$m.set("k", 1)`, `"a".to_upper`). A plain call uses the
subject of the frame that wrote it. Eight more take no subject: `print`,
`println`, `assert`, `error`, `range`, `make`, `makei` and `singleton`. Most
methods are thin wrappers over the MoonBit standard library method of the same
name.

A builtin is a function under an `&` name. A dot on an ordinary value starts
from the builtin table, so a local `length($xs) = 99` does not change
`@{1, 2}.length`; an env receiver reads its own scope first. Reading a builtin
through a dot binds that receiver: `$xs.&map` is `$xs.{ &call = &map }`, whose
payload is still `$xs`. Callbacks may be definition functions, builtins, or
callable values (including lambdas). `nil` carries no scope and has no methods
of its own: a dot on `nil` is transparent, so `nil.type` and `nil.str` read the
current subject and `nil.f()` calls `f` from the current frame.

### Output, types and errors

| Call | Arguments | Description |
| --- | --- | --- |
| `print($v)` | 1 | Write the text of `$v`, without a newline; answers `nil`. |
| `println($v?)` | 0–1 | Like `print`, then a newline; answers `nil`. |
| `$v.str` | 0 | The text of `$v` as a string. |
| `$v.type` | 0 | Type name. |
| `assert($cond, $message)` | 2 | Raise a runtime error when `$cond` is falsy; a passing call answers `nil`. |
| `error($message)` | 1 | Raise a runtime error with the text of `$message`. |

An env can answer `str` itself; a `str` that renders its own env stops at a depth
limit, and an env without one renders as `<env>`.

### Vectors

| Call | Arguments | Description |
| --- | --- | --- |
| `$xs.length`, `$xs.is_empty` | 0 | Number of elements; whether there are none. |
| `$xs.get($i)` | 1 | Element at `$i`, or `nil`. `$xs.[$i]` is sugar. |
| `$xs.push($x)` | 1 | Vector with `$x` appended. |
| `$xs.pop`, `$xs.peek` | 0 | Vector without its last element / its last element. |
| `$xs.concat($ys)` | 1 | Concatenate vectors (also `$a + $b`). |
| `$xs.slice($start, $end)` | 2 | Elements `[$start, $end)`; out of range is an error. |
| `$xs.take($n)`, `$xs.drop($n)` | 1 | First `$n` / all but the first `$n`, clipped. |
| `$xs.rev` | 0 | Reverse a vector. |
| `$xs.sort` | 0 | New vector in the language's order: by type, then by contents. |
| `$xs.sort_by(&f)` | 1 | New vector ordered by what `f` answers; equal answers keep their order. |
| `$xs.contains($x)` | 1 | Whether an element equals `$x` by `==` (an env's `key` counts). |
| `$xs.set($i, $x)` | 2 | New vector with index `$i` replaced; out of range is an error. |
| `$xs.map(&f)`, `$xs.filter(&f)` | 1 | Apply `f` / keep elements where `f` is truthy. |
| `$xs.fold($init, &f)` | 2 | Left fold with `f($acc, $item)`. |
| `$xs.each(&f)` | 1 | Call `f` on each element, in order; answers `nil`. |
| `make($n, $x)`, `makei($n, &f)`, `singleton($x)` | 1–2 | Copies of `$x`, elements from `f($i)`, or one element. |
| `range($start, $end)` | 2 | Integer vector from `$start` up to `$end`, exclusive. |

### Maps

| Call | Arguments | Description |
| --- | --- | --- |
| `$m.length`, `$m.is_empty` | 0 | Number of entries; whether there are none. |
| `$m.get($k)` | 1 | Value for key `$k`, or `nil`. `$m.[$k]` is sugar. |
| `$m.set($k, $v)` | 2 | New map with `$k` bound to `$v`. |
| `$m.remove($k)` | 1 | New map without key `$k`. |
| `$m.merge($other)` | 1 | New map with `$other`'s entries taking precedence. |
| `$m.contains($k)` | 1 | Whether the map has key `$k`. |
| `$m.keys`, `$m.values` | 0 | Keys as strings / values, in key order. |
| `$m.fold($init, &f)` | 2 | Left fold with `f($acc, $key, $value)`. |
| `$m.each(&f)` | 1 | Call `f($key, $value)` on each entry, in key order; answers `nil`. |
| `$m.map(&f)`, `$m.filter(&f)` | 1 | Map entries with `f($key, $value)` / keep entries where `f` is truthy. |

### Strings

| Call | Arguments | Description |
| --- | --- | --- |
| `$s.length`, `$s.is_empty` | 0 | Length in code points; whether it is empty. |
| `$s.get($i)` | 1 | Code point at `$i` as a one-character string, or `nil` if out of range. |
| `$s.slice($start, $end)` | 2 | Code-point slice `[$start, $end)`; out of range is an error. |
| `$s.take($n)`, `$s.drop($n)` | 1 | First `$n` / all but the first `$n` code points, clipped. |
| `$s.rev` | 0 | Reverse a string. |
| `$s.concat($t)` | 1 | Concatenate strings (also `$s + $t`). |
| `$s.contains($needle)` | 1 | Whether `$s` contains `$needle`. |
| `$s.split($sep)` | 1 | Split on `$sep`; an empty separator splits into code points. |
| `$xs.join($sep)` | 1 | Join a vector of strings. |
| `$s.trim`, `$s.trim_start`, `$s.trim_end` | 0 | Strip surrounding / leading / trailing whitespace. |
| `$s.to_upper`, `$s.to_lower` | 0 | Change case. |
| `$s.has_prefix($p)`, `$s.has_suffix($p)` | 1 | Prefix / suffix test. |
| `$s.replace($old, $new)`, `$s.replace_all($old, $new)` | 2 | Replace the first / every occurrence. |
| `$s.repeat($n)` | 1 | Repeat `$n` times; a negative `$n` is an error. |
| `$s.parse_number` | 0 | Parse a number, ignoring surrounding whitespace; `nil` on failure. |

### Numbers

| Call | Arguments | Description |
| --- | --- | --- |
| `$n.abs`, `$n.ceil`, `$n.floor`, `$n.round`, `$n.trunc`, `$n.sqrt`, `$n.signum` | 0 | Numeric unary methods. |
| `$n.is_nan`, `$n.is_inf`, `$n.is_finite` | 0 | Numeric predicates. |
| `$n.min($other)`, `$n.max($other)` | 1 | Smaller / larger of two numbers. |
| `$n.clamp($low, $high)` | 2 | Clamp `$n` into `[$low, $high]`. |

## Implementation

The parser keeps the source's shape: call spellings, dot forms and index entries
stay separate. It also desugars lambda literals to the env block `{ call(...) =
... }`, while definitions stay function literals. Lowering turns every call into
one `CCall`, every ambient read or call into `CAmbientRef`/`CAmbientCall`, every
index read into `get`, every write under a dot into the forms that rebuild the
value, every pattern into a core pattern (with env field expressions lowered to
core nodes), and an `f(...) => body` loop into a `let` that defines the function
and calls it.

UCS splits lower to `CoreUcs`: a term split (`if { ... }` / `and { ... }`), a
pattern split (`scrutinee is { ... }`), and nested splits in branch tails
(`CTailNested`, which carries a whole `CoreUcs` and so nests term and pattern
splits freely). At run time, literal, vector and map patterns are matched
structurally; an env pattern builds a frame on the matched value and evaluates
each field expression in it from left to right, binding captures only after all
fields match. Or-patterns try alternatives left to right and truncate captures
back to where the choice began on a failed alternative; a `with` alternative
evaluates its defaults in the surrounding frame after its inner pattern matches.

Statements become expressions: `$x = e; rest` is a `CLet`, a binding list becomes
a `CPrepare` that evaluates all right-hand sides in the outer frame into slots the
frame carries, followed by sequential `CLet`/`CWith` applications (a one-element
list covers `[i] = e; rest` too), and an expression statement sequences as a
nameless `CLet`. A block that ends in any binding — a name binding or a subject
write — answers `CEnvValue`, the current subject with the frame's scope; a tail
`self = e` lowers to a `CWith` around that body. A whole program lowers the same
way; its final answer is wrapped in a one-slot `CPrepare` around `CEnvValue`, so
the prepare slot carries the answer while the `CEnvValue` records the frame the
program ended in, and a top-level binding that writes no subject still answers
nil. Lowering also places argument
values beside the dot form that reads them, in one array the frame carries.

The evaluator has one call case: a plain function runs in the caller's frame,
with the parameters in `own` (dynamic scope), while a callable value opens the
scope it carries first and then runs its `&call` field there. Reading a function
as a value wraps it in a callable value over the current payload and scope, so a
value is a payload plus an optional scope and tables store raw function entries
or ordinary values. Every non-`nil` subject switch rebuilds the frame around
the receiver's scope (receiver scope, empty own, old bound names as ambient,
receiver as subject); a `nil` receiver is transparent and leaves the frame as it
is. The fast paths for a single dot name read or one dot call resolve through
the same rule without building a frame. The trampoline applies
already-evaluated arguments to tail calls, so recursion stays flat.

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer: tokens, positions, escapes, comments. |
| `ast.mbt` | Syntax tree: calls, bindings, subject, indexes, dot forms, loop forms, UCS splits and patterns. |
| `parser.mbt` | Recursive-descent parser for the precedence ladder, UCS splits and patterns. |
| `lower.mbt` | Lowers syntax to core IR: `CCall`, dot writes, let forms, prepared values, a loop's definition and call, patterns and UCS splits. |
| `ir.mbt` | Core IR: an expression tree with `CWith`, `CLet`, `CPrepare`, `CEnvValue`, `CPrepared`, `CSelfRef`, `CUcs` and `CorePattern`. |
| `position.mbt` | Line and column of a diagnostic. |
| `value.mbt` | Runtime values, display, map keys, host `Eq`/`Show`. |
| `env.mbt` | Immutable frame: own names, subject table, ambient, subject, prepared slots. |
| `eval.mbt` | Evaluator, application, operators, dot frames, pattern matching, UCS splits, trampoline. |
| `module.mbt` | Module path loading: loader interface, cache, cycle detection, module evaluation. |
| `builtins.mbt` | Builtin functions and their initial table. |
| `error.mbt` | `FrostError`, messages and source snippets. |
| `cmd/main/main.mbt` | CLI: script, `-e`, standard input, REPL and module preloading. |
| `cmd/golden/main.mbt` | Replays `golden/cli.jsonl`. |
| `cmd/examples/main.mbt` | Runs every `examples/*.frost`. |
| `editors/vscode/` | TextMate grammar and language configuration. |

### Public API

The library exposes `Interpreter`, `Value`, `Position`, `FrostError` and the
module loader interface (`ModuleLoader`, `ModuleLoad`, `ModuleSource`,
`module_paths`).

```moonbit nocheck
///|
fn run() -> Unit raise FrostError {
  let interpreter = @frost.Interpreter::new()
  let value = interpreter.eval("$x = 1; $x + 1")
  println(interpreter.display(value)) // 2
  println(interpreter.take_output()) // whatever the program printed
}
```

`Value` implements `Show` and `Eq`: `Show` is the host's `display` text (`<env>`
for a pure scope payload, because it cannot run Frost code), and `Eq` is
structural equality of payloads. Frost's `==` additionally reads a value's `key`
hook; a keyless env (or raw function entry) is never equal. `Interpreter` and
`Position` hide their fields the same way: a host sees the type name and its
methods. `FrostError::message` is the one-line summary, and `render(source)` adds
the source line and caret.

### Runtime notes

- A `Value` is a payload plus an optional scope overlay; literals use no overlay
  (`scope = None`) over the shared initial builtin table. A dot block or callable
  wrapper stores only its own names while preserving the payload. An `Env` frame
  keeps own names, the receiver's scope overlay as `bindings`, an ambient table,
  the subject value and prepared slots. A normal lookup tries own names, then
  `bindings`, then the shared builtin table, then `nil`; `^` reads the ambient
  table directly and also defaults to `nil`. When a frame contributes its own names to a child frame's ambient, a
  bare function among them is wrapped into a callable value over that frame's
  subject and snapshot. The payload is a value-type enum inside the `Value`
  block (with private boxes around the standard library's vector and map), so a
  number, boolean or string value needs one heap block instead of two; small
  integral numbers are shared constants.
- Every subject switch rebuilds the frame around the receiver's scope; earlier own
  names sink into the ambient and the old subject's scope is forgotten.
- A module path expression calls the interpreter's loader with the current module
  base directory and the written path. Successful loads are cached by canonical
  id and evaluated once as a block in a fresh frame with the builtin subject;
  nested paths resolve against the module's own base directory, cycles are
  detected through the evaluation stack, and the interpreter's captured frame,
  prepared slots and base directory are restored around module evaluation. The
  CLI preloads module sources from `module_paths` because its filesystem API is
  asynchronous while evaluation itself stays synchronous.
- A callable value opens its scope and invokes its `&call` field there. A plain
  function call extends the caller's frame with the parameters in `own` (dynamic
  scope); a default expression is the only part that needs a frame of its own.
  The trampoline keeps tail calls in constant stack space. One- and two-argument
  positional calls keep their values in the call record instead of building an
  argument array, and builtins read an inline-or-array `BuiltinArguments` view
  over the same small-call shape. A simple `if cond then a else b` lowers to a
  direct `CIf` instead of walking the general conditional split.
- Reading a function (`&f` or `$v.&f`) wraps a raw function entry into a callable
  value: the reader's payload, the current scope snapshot and `&call`. Environment
  tables themselves store raw function entries and data values.
- Payload owns data semantics: numbers/strings/vectors for `+`, and payload
  equality/order for data values even when their scope carries a `key` or `add`
  field; a pure scope payload (`env`) uses its scope's `&add`/`&key` hooks.
  Display follows method lookup for `str`: a value's own `&str` shadows the
  builtin default for any payload. `&call` is the call protocol of any value's
  scope.
- Values are immutable and share structure: vector `push`/`concat` and map
  `set`/`remove` copy only the affected path. `Position` and `BuiltinCall` are
  value types, keeping positions inline in nodes and builtin invocation records
  allocation-free.
- A dot call whose body is one call resolves the callee once. A `Pure` builtin
  runs without a frame; other methods run in the frame the dot opens, and the
  fast lookup mirrors `with_env`. Dot forms with one or two written values reuse
  depth-indexed buffers, and callbacks pass one- or two-argument calls in the
  call record. Conditions compare scalars directly without building a boolean
  value, and binary/dot operands take fast paths through `eval_operand`.
- `sort` and `sort_by` use the standard library's stable sort, with a direct
  numeric comparator when all keys are numbers; otherwise the first error a
  comparison raises is saved and raised once the sort returns.
- `fold`, `each` and `makei` call their callbacks through one reusable argument
  array, and `print`/`println` write straight into the interpreter's buffer;
  integral numbers in the 32-bit range are written digit by digit from that
  buffer instead of building a temporary string. A string map key is handed
  through as itself, and `keys`/`values` build their result arrays at the map's
  known length.
- The reference interpreter enforces these limits: `make`, `makei` and `range`
  create at most 1,000,000 items; structural equality/ordering and `key` chains
  stop at comparison depth 100; rendering an env through its own `str` stops at
  depth 64. Exceeding a limit raises a runtime error instead of overflowing the
  host stack.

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

`moon test --target all` runs on wasm, wasm-gc, JavaScript and native; `--release`
enables optimisations. `moon info` updates `pkg.generated.mbti`. `bench.mbt` holds
the hot-path benchmarks. `cmd/golden` replays `golden/cli.jsonl`, one CLI case
per line. The normative language specification is [SPEC.md](SPEC.md), and
`spec_test.mbt` is its executable conformance suite; semantic changes should
update both.

The code follows the standard library's shape and `moon fmt` decides layout: one
`///|` block per item, doc comments on public items, `guard … else` for early
exits, one source for each message, private aliases for repeated complex types,
and `StringView` for read-only text. The CI workflow runs `moon check --deny-warn`,
`moon fmt` with a clean-diff check, both test-target passes, the golden battery
and every example.

## License

Apache License 2.0. See [LICENSE](LICENSE).
