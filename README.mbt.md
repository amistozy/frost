# Frost

Frost is a small, expression-oriented language with dynamic typing, dynamic
scoping and immutable data. It is implemented as a tree-walking interpreter in
[MoonBit](https://www.moonbitlang.com/): a lexer and a recursive-descent parser
build a syntax tree, lowering turns that tree into a small core IR, and an
evaluator walks the IR with a tail-call trampoline. The runtime data comes from
MoonBit's standard library — persistent vectors and sorted maps — and so does
the shape of the code.

Four choices shape the language:

- **A sigil says what a name holds.** `$x` names a value and `&f` names a
  function; the two never share a slot, so a value and a function can carry the
  same letters. A bare name is a **call**: `f` runs `&f`.
- **An immutable environment.** Names live in persistent maps. A binding
  returns a new environment and leaves the previous one untouched, so there are
  no binding cells and no assignment.
- **Dynamic scoping.** A function stores no definition environment: calling one
  extends the **caller's** frame with the parameters, so a free name resolves
  where it is written.
- **Every dot spelling is one form: a frame on its receiver.** `x.f(a)`,
  `x.$field`, `x.[i]` and `x.{ ... }` all run against `x`: the frame brings `x`'s
  own environment, makes `x` its **subject** — the value `self` reads — and reads
  anything else from the code that wrote the dot. The receiver and the values the
  dot wrote are evaluated in the frame the dot is written in, in source order,
  before the block runs.

## Contents

- [Quick start](#quick-start)
- [A first program](#a-first-program)
- [Language](#language)
  - [Source](#source), [values](#values), [bindings and blocks](#bindings-and-blocks)
  - [Functions and references](#functions-and-references), [calls and the dot](#calls-and-the-dot)
  - [Operators](#operators), [control flow](#control-flow), [envs](#envs)
  - [Strings, vectors and maps](#strings-vectors-and-maps), [errors](#errors)
- [Builtins](#builtins)
- [Implementation](#implementation)
- [Development](#development)
- [License](#license)

## Quick start

From a checkout:

```text
moon run cmd/main -- examples/tour.frost   # run a script
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

The CLI calls itself `frost`. From a checkout, `moon run cmd/main --` stands in
for the installed command.

| Invocation | Runs |
| --- | --- |
| `frost FILE` | the program in `FILE` |
| `frost -` | the program on standard input |
| `frost -e SOURCE` | `SOURCE`, then prints its value |
| `frost` | the interactive REPL |
| `frost --help`, `frost --version` | the usage text or the version |

A script prints only what it writes with `print` and `println`; `-e` also shows
the value of its expression.

The REPL evaluates an input as soon as it is complete, so a definition or a
block may span several lines, and top-level bindings persist between inputs.
`:help` lists the commands, `:clear` (or `:cls`) clears the screen, and `:quit`
(or `:q`) leaves.

```text
frost> double($x) = $x * 2;
frost> @{1, 2, 3}.map(&double)
@{2, 4, 6}
frost> { $count = 1; $step = 2 }
<env>
```

## A first program

```frost
// Vectors and maps are immutable; builtins return new values.
$numbers = @{1, 2, 3, 4, 5};
println $ $numbers.map { $x -> $x * 2 };          // @{2, 4, 6, 8, 10}
println $ $numbers.filter { $x -> $x % 2 == 1 };  // @{1, 3, 5}

$counts = #{"one": 1, "two": 2};
$with_three = $counts.set("three", 3);
println $ @{$counts.get("three"), $with_three.get("three")}; // @{nil, 3}

fact($n) = if ($n <= 1) 1 else $n * fact($n - 1);
println(fact(6)); // 720
```

Three things to notice. `$x = ...` is a statement that extends the environment;
values are never changed, so `$counts.set(...)` produces a second map and the
first one still lacks `"three"`. A dot is a call: `$numbers.map { ... }` runs
`&map` in a frame on the vector, and a trailing block is the lambda it takes.
`fact($n) = ...` is sugar for binding a function, which a bare `fact(...)` calls.

## Language

### Source

`//` starts a comment that runs to the end of the line. Statements are separated
by `;`; the semicolon may be omitted before a closing `}` and after a statement
that ends in a braced block. Whitespace and newlines are otherwise not
significant, so a program can be written on one line or many.

- Identifiers are ASCII letters, digits and `_`, starting with a letter or `_`.
  A name carries one of two sigils: `$x` holds a value, `&f` holds a function.
- A bare name is a call with no arguments: `f` runs `&f`. Parentheses mean
  arguments, so there is no `f()`.
- Numbers are decimal: `42`, `3.5`, `1e3`, `1.5e-2`. Every number is an IEEE-754
  double, printed without a trailing `.0` when it is integral.
- Strings are double-quoted. The escapes are `\n`, `\t`, `\r`, `\\`, `\"` and
  `\'`; a newline inside a string must be written as `\n`. A `(expression)`
  written right after the quotes interpolates it: `"n = "(n)`.

### Values

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | The "no value" value: the result of a binding, an `if` without `else`, and builtins such as `println`. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5`, `1e3` | IEEE-754 doubles, printed without a trailing `.0` when integral. |
| `string` | `"hello"`, `"line\nbreak"` | Unicode text; `length` counts code points. |
| `vector` | `@{1, 2, 3}` | Persistent indexed sequence; `push`, `concat` and `set` return new vectors and share structure. |
| `map` | `#{"a": 1}` | Persistent sorted map; keys are strings, and a key of another type is converted to its text form. |
| `env` | `{ $x = 1 }`, `{}` | The environment a block built. A scope, not data: printed as `<env>`, never equal, never a map key. |
| `function` | `{ $x -> $x + 1 }`, `&f` | An anonymous reference. Reading `&f` gives it; the bare `f` calls it. |

A map key is its display form, so `1` and `"1"` name the same entry, `#{"a": 1}.[true]`
reads `"true"`, and a collection used as a key is its text form. Entries print
in the standard library's string order — shorter strings first, then by code
unit — which is also the order the environment gives names. That order is not
the same as `<` on strings, which is dictionary order:

```frost
println $ #{"b": 2, "a": 1, 1: "one", true: "yes"};
// #{1: one, a: 1, b: 2, true: yes}
println $ #{"a": 1, "1": "text", 1: "one"};
// #{1: one, a: 1}: the later key overwrites the earlier one
println $ #{"10": 1, "2": 2}.keys;
// @{2, 10}, while "10" < "2" is true
```

### Bindings and blocks

Frost has immutable bindings, not mutable variables. A block is an expression:
it runs its statements in a new scope and evaluates to its last expression. A
block that ends in a name binding — the empty block included — evaluates to the
**environment** it built, so a block is how a scope is written down. The one
exception is a last statement that writes the subject, `self = value` or
`[i] = value`: those answer the subject they produced.

```frost
$x = 1;
{
  $x = 2;
  println($x) // 2
};
println($x); // 1: the block had its own $x

println({ $a = 1, $b = 2; $a + $b }); // 3: one statement binds both names
println({ f($n) = $n * 2, $n = 3; f($n) }); // 6: a definition can join the list
```

- A binding extends the current environment; the surrounding expression keeps
  the old one. Shadowing is local and disappears when the block ends.
- `$a = 1, $b = 2;` binds several names in one statement, and an element may
  also be a definition: `f($x) = $x * 2, $y = 1;`. Every value is evaluated in
  the environment the statement started in, before any element is applied, so
  siblings cannot see each other; the elements are then applied in the order they
  were written, so a name may appear twice and the last one wins.
- At the top level a binding extends the program's frame for later statements
  and later REPL inputs. Inside a block it is local to that block.
- Expression statements sequence effects: `println("step"); result`.
- `> expr` prints: it is `println $ expr`, so everything after the `>` is one
  expression and the statement answers what `println` answers. It heads a
  statement only — inside an expression the same `>` is the comparison — so
  `> 1 + 2` prints `3` and `1 > 2` is `false`.

```frost
> 1 + 1;                 // 2
$xs = @{1, 2};
> $xs;                   // @{1, 2}
```
- A block that ends in a name binding is the environment it built; a block that
  ends in a subject write — `self =`, `[i] =` or a path under `self` — answers
  that subject. See [Envs](#envs).

A binding can also be written in augmented form: `$x += 1` is `$x = $x + 1`, so
it reads the name and rebinds it. `self` is a binding target too, and so is an
index: `self = value` opens a frame on the value, and `[i] = value` is
`self = set(i, value)` applied where it is written. One list may mix all three,
and several index entries compose because each one sets the subject the entry
before it produced. Both sugar forms reach an index too: `[i] += v` updates the
element with `+` and `[i] .= f` applies a dot tail to it, reading the element
from the index the entry evaluated once.

```frost
$xs = @{1, 2};
println($xs.{[0] = 9});              // @{9, 2}: one index entry
println($xs.{[0] += 10});            // @{11, 2}: the sugar on one element
println($xs.{[0] = 9, [1] = 8});     // @{9, 8}: the entries compose
println($xs.{[0] = [1], [1] = [0]}); // @{2, 1}: values read the old subject
println($xs.{[0] = 9, $a = 1; $a});  // 1: a name beside an entry
println($xs.{$y = 1}.$y);            // 1: a block of names is a scope
```

```frost
$count = 0;
$count += 1;
$count += 2;
$count *= 10;
println($count); // 30
```

`-=`, `*=`, `/=` and `%=` work the same way. The value is one expression, so
`$n *= 1 + 2` is `$n = $n * (1 + 2)`, and the target has to be a value name,
`self`, or a path like `$e.$x`: a call result has nowhere to go.

A binding can also apply a dot form: `$x .= rev` is `$x = $x.rev`. The tail
after `.=` is exactly what a dot takes — a dot call, a name read or a block — so
`$xs .= take(2).rev` chains the same way and `$e .= { $y = 2 }` extends an env.
The tail's own values are evaluated beside the statement, in the frame that wrote
it, before the block reads the level they are applied to.

```frost
$xs = @{1, 2, 3};
$xs .= take(2);
$xs .= rev;
println($xs); // @{2, 1}

$e = { $x = 1 };
$e .= { $y = 2 };
println(@{$e.$x, $e.$y}); // @{1, 2}
```

A path write reaches inside a value: a base — a value name, `self`, or a leading `[i]`
for one element of the subject — then any number of fields and indexes, then
`=`, `op=` or `.=`. A leading `[i]` keeps the meaning it has on its own: the same
`get(i)`, and its store goes through the same `set` an `[i] = v` entry calls, so
`[i].$x = v` starts the way `[i]` reads. A write under a dot is a block that
writes the name in the frame the base opens, and the base is rebound to what that
block answers: a field makes a new env and an index the collection `set` returns,
so nothing is mutated and a value another name holds stays as it was. Every value
the statement writes — the index of each step, then the value — is evaluated in
the frame the statement started in, in source order, before any level is read, so
`$e.$missing.[f()] = g()` runs `f` and `g` before it reports the missing name.
The sugar forms read the level inside the block, so `+=` needs the place to exist
while a plain `=` may add a field an env did not have. Two path writes to one base
in one list both start from the value it had, so the later one replaces what the
first produced: `$p.$a = 1, $p.$b = 2` leaves only `$b`. Two statements compose.

```frost
$p = { $x = 1, $xs = @{1, 2} };
$p.$x = 2;                  // write a field
$p.$y = "new";              // add one
$p.$xs.[0] += 10;           // reach through a field into a vector
println(@{$p.$x, $p.$xs.[0], $p.$y}); // @{2, 11, new}

$q = @{1, 2};
$q.[0] = 9;
println($q); // @{9, 2}: a new vector, the old one untouched

$rows = @{@{1, 2}, @{3}};
println($rows.{[0].[1] += 10}); // @{@{1, 12}, @{3}}: a path from an element
```

A function field is a function stored under an `&` name, and it has to hold a
function. The definition sugar works under a dot the way it works on a name:
`$p.double($x) = $x * 2` defines one, `$p.f = 42` is the zero-parameter
definition, and `$p.&double` reads the function itself.

```frost
$p = {};
$p.f = 42;
println($p.f);          // 42
$p.double($x) = $x * 2;
println($p.double(21)); // 42
```

### Functions and references

A function is a lambda with a name. `f($x) = expr` binds one, and calling it is
the bare name; `&f` is the function itself:

```frost
double($x) = $x * 2;
println(double(21)); // 42: the bare name calls it
println(&double);    // <function>: reading it gives the function
```

A definition with no parameters drops the parentheses entirely — `f = expr` —
so `f` is a call and `&f` is the function:

```frost
double($x) = $x * 2;
greet = "hi";
println(@{double(21), greet}); // @{42, hi}
```

`f($x) = expr` is sugar: it binds a lambda under `&f`, with one parameter per
name. The forms differ in exactly one place, and it is worth knowing: a
definition with **no** parameters wraps its body, so `f = { $x -> $x }` binds a
zero-parameter function whose body is that lambda and the call `f(1)` drops the
argument — a body you meant as a function has to name its parameters to be one.

The rule is one line long: **a `$` name holds a value, an `&` name holds a
function, and a bare name calls one.** The two sigils live in separate slots, so
a value and a function can carry the same letters:

```frost
$x = 42;
x = 7;
println(@{x, $x}); // @{7, 42}: the call and the value do not interfere
```

A reference has no name: binding one does not label the value, so `&double`
and an alias of it both print `<function>`. Only a builtin carries a name,
because its name is part of what it is, and it prints `<builtin map>`. A
function is not data either, so it has no equality — two of them are never
equal, not even a value and itself:

```frost
double($x) = $x * 2;
&d2 = &double;
println(@{&d2, &d2 == &double, &map}); // @{<function>, false, <builtin map>}
```

A function handed to another function is a value: `&f` reads it, while `f` is
always a call. That is why the higher-order builtins take `&`:

```frost
double($x) = $x * 2;
println $ @{1, 2, 3}.map(&double); // @{2, 4, 6}

twice(&thunk) = thunk + thunk;    // a function parameter is a `&` name
t = 21;
println(twice(&t));               // 42
```

A function parameter is a `&` name because a bare name is a call: `twice(t)`
would call `t` once and pass its result. `&f = value` checks that the value is a
function, so an `&` name never holds anything else:

```frost
&f = 1; // runtime error: `&f` needs a function, got number
```

Parameters may carry defaults, and calls may name their arguments; both use the
binding sugar:

```frost
greet($name, $greeting = "Hello") = $greeting + ", " + $name;
println(greet("Frost"));                            // Hello, Frost
println $ greet($greeting = "Hi", $name = "Frost"); // Hi, Frost
```

- A named argument is a binding: `$x = 1` binds the value `$x`, `&f = expr` the
  function `&f`, and the definition form `f($x) = $x` the function `&f`.
- Named arguments bind first, under their own names, even when no parameter has
  that name, so a dynamically scoped body can still read them.
- The remaining parameters then take the positional arguments in order, fall
  back to their default, or become `nil`. Extra positional arguments are
  ignored by user-defined functions, so their calls never fail on arity
  (builtins check their own).
- Defaults are evaluated at call time, left to right, in the frame built so
  far, so `f($a, $b = $a + 1)` works. They need not be trailing.

### Calls and the dot

A call's callee is always a name:

| Spelling | Meaning |
| --- | --- |
| `f` | call `&f` with no arguments |
| `f($x, $y = 2)` | call `&f` with a positional and a named argument |
| `f $ x` | apply `&f` to the rest of the expression |
| `$xs.f($x)` | call `&f` in a frame on `$xs` |
| `$xs.f` | the same call with no arguments |
| `$xs.{ ... }` | run a block in a frame on `$xs` |
| `$e.$x`, `$e.&f` | read a name in the frame on `$e` |
| `$xs.[i]` | read one element: `get(i)` in that frame |

A name is the only thing that can be called: `(expr)(1)`, `f(1)(2)` and
`&f(1)` are syntax errors, so a computed function has to be given a name first
(`&h = ...; h`).

The dot is the only way to hand a value to a builtin or a method, and every dot
spelling is **a frame on the receiver**: `bindings` holds the environment the
receiver brings — the builtin table for an ordinary value, its own table for an
env — `self` is the receiver, and `ambient` holds what the code that wrote the
dot has bound. A value therefore brings `length`, `map`, `println` and `type`
with it: an ordinary binding of one of those names cannot take it away from a
value, while a name no builtin claims is read from the code that wrote the dot.
The receiver is **not** an argument. Calls chain left to right, so
`@{1, 2}.concat(@{3}).rev` reverses `@{1, 2, 3}`.

```frost
println $ @{1, 2, 3}.map { $x -> $x * 2 }; // @{2, 4, 6}
println("abc".upper);                  // ABC
println(@{1, 2}.length);                // 2
add($b) = self + $b;
println(1.add(2));                     // 3
length($xs) = 99;                // the name the dot looks up
println(@{1, 2}.length);                // 2: the frame brings the builtin
println(length(@{1, 2}));               // 99: a plain call reads the binding
$length = 0;                           // a value name, so it never competed
println(@{1, 2}.length);                // 2
println($length);                      // 0
map($f) = "user";
println $ @{1, 2}.map { $x -> $x * 2 };  // @{2, 4}: the builtin wins the dot
println(map { $x -> $x });              // user: a plain call reads the binding
```

The receiver and the arguments a call wrote are evaluated in the frame that wrote
the dot, receiver first and in source order, and only then does the body run — so
`x.f(y)` reads `x`, then `y`, then looks `&f` up in the frame. A name a dot reads
is looked up in that frame too: the receiver's own names first, then the names
beside it, the caller's included. `$e` therefore need not be an env, and `$x`
need not be a field of anything:

```frost
$later = 3;
$e = {};
println($e.$later);  // 3: the frame reads the caller's name
println($e.{ $later }); // 3: the same frame, the same name
```

`self` is a keyword, not a name: no binding, parameter or argument can shadow it,
so a method body always reads its receiver. A plain call takes the subject of the
frame that wrote it, so a function called from inside a method reads the same
`self` — that is how `sum` below uses `fold` and `length` without repeating the
dot.

The program is the first such frame: it never ends, and its subject is the builtin
environment, so `self` is the environment in scope at the top level. `self.type`
is `env`, `self.$x` reads a top-level `$x`, `self.println(1)` works, and
`self.{ ... }` runs a block in the current scope.

A frame whose subject is an env reads `self` as the environment it has built —
the names in scope right there — so a block on an env can reach the names it bound
through `self` too. On any other value `self` is the value itself:

```frost
println(2.{ self * 10 + 1 });                    // 21
println(@{1, 2, 3}.{ map { $x -> $x * 2 } });    // @{2, 4, 6}
$n = 3;
println($n.{ self + $n });                       // 6: the caller's $n is still here
$e = { $x = 1 };
println($e.{ $x = 10; self.$x });                // 10: `self` is the scope
```

`self = value` writes the subject: it opens a frame on the value the way a dot
does. The value's table becomes the frame's bindings — an env's own names, the
builtin table for anything else — and the names the frame had bound become its
ambient, so they stay visible but no longer shadow the subject's. That is what
makes `{ ...; self = $e; ... }` and `$e.{ ... }` one form, and it is how an env
snapshot is restored:

```frost
$value = 42;
$saved = {};
$value = 10;
println($value);      // 10
self = $saved;
println($value);      // 42: the snapshot's name answers again
println($saved.type); // env: the binding that holds it is still in reach
```

Any other value brings the builtin table, so a name the frame had bound for a
builtin gives way too — one rule, no special case:

```frost
map($f) = "user";
println(map { $x -> $x }); // user: a plain call reads the binding
self = @{1, 2};
println(self.length);      // 2: the subject is a vector now
println(map { $x -> $x }); // @{1, 2}: the builtin came with the subject
```

`value.{ ... }` is the block form of the same frame, so the body needs no name
for its receiver and may hold several statements. A block is a scope: one that
ends in a name binding evaluates to the environment it built, and one that ends in
a subject write evaluates to that subject. Because the subject can always be read
back with `self`, while an environment can only be built by a block, the
environment is the default.

```frost
println(1.{ $y = 5 }.$y);                     // 5: the block built a scope on 1
println(1.{ $y = 5; self });                   // 1: `self` is still the value
println(@{1, 2}.{[0] = 9});                    // @{9, 2}: an entry answers the vector
$e = { $x = 1 };
println($e.{ $y = 2 }.$y);                     // 2: an env keeps its names
```

A definition with no parameters is a body that reads `self` where it is called,
so it needs no receiver of its own: the same two lines work as a block and as a
method, because a dot call builds the same frame.

```frost
add($x, $y) = $x + $y;
sum = fold(0, &add);

$xs = @{1, 1, 4, 5, 1, 4};
println $ $xs.{ sum / length }; // 2.6666666666666665

avg = sum / length;
println $ $xs.avg;              // 2.6666666666666665
```

`sum` was written once and used twice — in a block on `$xs` and as a method on
it — and neither spelling passed the vector along. Called at the top level
instead, `sum` reports that `fold` expects a vector and got an env: it is a body
that wants a subject, and only a dot supplies one.

A dot block **switches the subject**: the frame it opens brings the receiver's
names, not the previous receiver's, so nesting two of them replaces the subject
instead of stacking two tables. A name the enclosing block bound is still
visible, because a binding goes into the ambient as well as the frame:

```frost
$e1 = { $a = 1 };
$e2 = {};
$e1.{ $y = 1; $e2.{ $y } } // 1: $y was bound inside the outer block
$e1.{ $e2.{ $a } }         // runtime error: undefined name `$a`
```

A trailing block is a zero-argument lambda, and several may follow:

```frost
apply0(&thunk) = thunk;
println(apply0 { 41 + 1 }); // 42: the trailing block is a lambda

pair(&f, &g) = @{f, g};
println(pair { 1 } { 2 }); // @{1, 2}

both(&f, &g) = @{f(1), g(2)};
println $ both { $x -> $x + 1 } { $y -> $y * 10 }; // @{2, 20}
```

- `{ $x, $y -> body }` is a lambda value anywhere it appears, not a block to run.
- Only a **trailing** block becomes a lambda. A block anywhere else is an
  ordinary value: `apply0({ 41 + 1 })` passes `42`, `apply0({ -> 41 + 1 })`
  passes a lambda, and `f $ { ... }` passes the block's value too.
- `f(args) { ... }` appends each trailing lambda in order; `f { ... }` is the
  no-parentheses form when the trailing lambdas are the only arguments.
- Put `;` after a call when a block statement follows it instead of a trailing
  lambda.

A function stores no definition environment; a call extends the **caller's**
frame with the parameters. Free names therefore resolve where the name is
written:

```frost
$x = "global";
who = $x;
with_local = {
  $x = "local";
  who
};
println(who);        // global
println(with_local); // local
```

The flip side is that a function returned from a call cannot see the caller's
locals later, because the call is over:

```frost
make_adder($x) = { $y -> $x + $y };
&add2 = make_adder(2);
add2(3) // runtime error: undefined name `$x`
```

Calling the inner function before returning works, because the inner call
extends the outer call's frame, which still binds `$x`:

```frost
add($x) = { inner($y) = $x + $y; inner(3) };
println(add(2)); // 5
```

A call in **tail position** does not grow the host stack: the last expression of
a block, the chosen branch of an `if`, and the operand that `&&` or `||`
returns are all in tail position, and the evaluator loops instead of recursing.
That makes the usual recursive loop run in constant space:

```frost
sum($n, $acc = 0) = if ($n == 0) $acc else sum($n - 1, $acc + $n);
println(sum(100000)); // 5000050000
```

Non-tail recursion, such as `fib($n) = fib($n - 1) + fib($n - 2)`, still uses
host stack proportional to its depth.

### Operators

From loosest to tightest:

```text
$    ||    &&    == !=    < <= > >=    + -    * / %    ! - (unary)    call, index
```

- `f $ x` applies `f` to everything on its right. `$` is right associative, so
  `f $ g $ x` is `f(g(x))`, and `f $ 1 + 2` is `f(3)`. When the left side is
  already a call, the argument is appended: `f(a) $ b` is `f(a, b)`.
- `xs.[i]` is sugar for `xs.get(i)` and binds tightest, like a call. It works
  on vectors (by index) and maps (by key); a missing index or key is `nil`, and
  a non-collection on the left is a runtime error. A bare `[i]` is the same
  call without a receiver: it reads the current subject, so
  `$xs.{ [$i] + [$j] }` adds two elements of `$xs`. In statement position the
  bracket writes instead: `[i] = value` is `self = set(i, value)`, applied when
  its turn in the statement comes.
- `+` adds two numbers, concatenates two strings, or appends two vectors.
  `-`, `*`, `/` and `%` require numbers; division by zero is an error.
- `==` and `!=` compare structurally: numbers and strings by value, vectors and
  maps by contents. Values of different types are not equal, and `==` is never an
  error. A `function` and an `env` are not data, so neither is ever equal to
  anything — `$e == $e` is `false`, and so is `&f == &f`.
- `<`, `<=`, `>`, `>=` compare two numbers or two strings; strings compare in
  dictionary order.
- `&&` and `||` short-circuit and return one of their operands, not a coerced
  boolean: `nil || 5` is `5` and `0 && 5` is `5`.
- `!` negates truthiness; unary `-` negates a number. `&` is not an operator:
  it starts a function name, and `&f` reads the function.
- `$x op= value` is a statement rather than an operator: it rebinds the value
  name as `$x = $x op value`, with `op` one of `+`, `-`, `*`, `/` and `%`. The
  same spelling writes the subject: `self += 1` is `self = self + 1`. The dot
  form `$x .= ...` is the same idea with a dot tail, and `self .= rev` works too.
  An index takes both: `[i] += v` is `[i] = [i] + v` and `[i] .= f` is
  `[i] = [i].f`, with the index on the right reusing the value the entry already
  evaluated — so `i` is written once and evaluated once. See
  [Bindings and blocks](#bindings-and-blocks).
- A path takes both too: `$e.$x += v` is `$e.$x = $e.$x + v`, and `$e.[i] .= f`
  applies the tail to the element and writes the result back under `$e`.

```frost
f($x) = $x;
println(f $ 1 + 2);   // 3: f(3)
println(nil || 5);    // 5
println(0 && 5);      // 5: 0 is truthy
println(@{1, 2}.[0]);   // 1
```

### Control flow

`if` is an expression, and a missing `else` yields `nil`:

```frost
classify($n) = if ($n < 0) "negative" else if ($n == 0) "zero" else "positive";
println $ @{classify(-1), classify(0), classify(1)};
// @{negative, zero, positive}
println(if (false) "yes"); // nil
```

Loops are written as recursive functions, with the loop's call in tail
position. The accumulator form runs in constant stack space; the non-tail
`sum_to($n) = if ($n <= 0) 0 else $n + sum_to($n - 1)` grows with `$n`.

```frost
sum_to($n, $acc = 0) = if ($n == 0) $acc else sum_to($n - 1, $acc + $n);
println(sum_to(10)); // 55
```

### Envs

A block that ends in a name binding is the environment it built: an `env` value. An
env is a scope, not a collection — it carries names to look up, not entries to
read.

```frost
counter = {
  $count = 0;
  $step = 1;
};
println(counter.type);   // env
println(counter);        // <env>, here and inside a collection
println(counter.$count); // 0
```

An env is opaque unless it says otherwise: it prints as `<env>`, `==` on one
answers `false` — even against itself — and it cannot be a map key. There is no
`keys`, `values`, `length` or indexing — to read a name, write it. Like every
value other than `false` and `nil`, an env is truthy, the empty one included.

`$e.m(args)` calls a name inside the env's scope, `$e.{ ... }` runs a block
there, and `$e.$x` reads one of the env's names:

```frost
$point = {
  $x = 1;
  $y = 2;
  shifted($dx, $dy) = { $x = $x + $dx; $y = $y + $dy }
};
println($point.$x);            // 1
println($point.{ $x + $y });   // 3
moved = $point.shifted(10, 20);
println(@{moved.$x, moved.$y}); // @{11, 22}
```

- A method is a function binding in the env, and the receiver is **not** passed
  as an argument: `$point.shifted(10, 20)` calls `shifted` with two arguments,
  in a frame holding the env's names in front of the caller's.
  `$point.&shifted` is the function itself.
- An env receiver brings its own table, so its names answer first and the
  builtins are not consulted ahead of them: an env's method that borrows a
  builtin name (`length`, `map`) answers calls on the env itself —
  `$e.length($xs)`. A dot on a value is the other way round: `@{1, 2}.length`
  inside that block is the builtin.
- The names a frame sees, in order: the env's own names, then what the code
  that wrote the dot has bound — the enclosing block's bindings and arguments,
  and a name the outermost caller had, which is how `$e1.{ $e2.{ $x } }` finds
  one. The other half of the rule is the subject switch: a name that only `$e1`
  brings is not in the frame `$e2` opens. The first match wins, a binding to
  `nil` included.
- Arguments are evaluated in the **caller's** environment, so `$e.m($x)` passes
  the caller's `$x` and never one of the env's fields.
- An env is a snapshot of the names it had when the block ran: those win over
  later caller bindings.
- A field is written the way it is read: `$e.$x = 2` is `$e = $e.{ $x = 2 }`, a
  block that binds the name in the frame the receiver opens and answers the env
  it built. The env is copied, so the old one is untouched and a name that shares
  it keeps its own value; `$e.&f = ref` writes a function field, which has to
  hold a function.
- An env can describe itself: bind `str` and `println($e)`, `str`, an
  interpolation hole and a collection entry write the env with it, calling the
  field with the env as `self`. Without one the env is `<env>`, and a `str` that
  writes the env it belongs to stops at a depth limit. See
  [Output, types and errors](#output-types-and-errors).

```frost
$point = { $x = 1, $y = 2 };
$named = $point.{ str = "("($x)", "($y)")" };
println($named);    // (1, 2)
println(@{$named}); // @{(1, 2)}
```

**A name read is a frame.** `$e.$x` and `$e.{ $x }` are one form, so both read
the env's own names and then the names beside the frame:

```frost
$e = {};
$later = 3;
println($e.{ $later }); // 3: the block's frame reads the caller's name
println($e.$later);     // 3: the same frame, the same fallback
```

`self` is not one of the names an env records: a block binds its own names and
nothing else. What `self` reads is the frame — on an env subject, the environment
it has built, so `$e.{ self }` has `e`'s names and a block that binds `$y` first
reads it back as `self.$y`. On any other subject it is the value. Any value heads
a frame, so a read on anything but an env simply has no names of its own:
`42.$x` reports `undefined name`, and `42.{ self }` is how a value reaches its
subject.

Because a block that ends in a name binding is the environment it built, a dot
block on an env derives one:

```frost
$e = { $x = 1; $y = 2 };
$e2 = $e.{ $x = 10 };
println(@{$e2.$x, $e2.$y}); // @{10, 2}
println($e.{}.type);       // env: the env's own names
```

`$e.{}` carries `e`'s names, like every dot block on an env: a value keeps the
names of the scope it came from, and the caller's names are not part of it. The
empty block is a scope too, so on a value `1.{}` is an environment as well — one
holding the builtins, with `self` still reading `1`; to answer the value itself a
block ends in an expression or a subject write (`1.{ self }`, `@{1}.{[0] = 9}`).

### Strings, vectors and maps

```frost
println("你好".length);                  // 2: code points
println("你好世界".substring(1, 3));     // 好世
println $"a,b,c".split(",").join("-");   // a-b-c
println $ @{"aBc".upper, "  hi  ".trim};  // @{ABC, hi}

xs = @{1, 2, 3};
println(xs.[1]);             // 2: sugar for xs.get(1)
println(@{0}.concat(xs));    // @{0, 1, 2, 3}
println(xs.rev);            // @{3, 2, 1}
println(xs.contains(2));    // true

m = #{"a": 1};
n = m.set("b", 2);
println $ @{m.get("b"), n.get("b")}; // @{nil, 2}
println $ @{n.keys, n.values};       // @{@{a, b}, @{1, 2}}
```

`get` is forgiving — a missing index or key is `nil` — while `slice`, a vector
`set` and `substring` check their bounds and report an error. `take` and `drop`
clip to the length of the vector.

### Interpolation

A string literal continues with `(expression)` where a value belongs, and the
text after the hole continues the same literal:

```frost
name = "Frost";
println("hello "(name)"!");             // hello Frost!
println("n = "(1 + 1));                 // n = 2
println("a"(1)"b"(2));                  // a1b2
println("total: "({ $n = 3; $n * 2 })); // total: 6
```

The hole is an expression like any other — it can call, index, bind inside a
block, or hold another literal — and its value is written the way `str` writes
it: a string is its own text, a collection its notation, and an env what its
`&str` answers. That is the text `println` writes, so interpolation and `str`
agree. The literal is one primary, so `"a"(1).length` is the length of `"a1"`.

Because a hole sits outside the quotes, an editor grammar needs no rule for it:
the text is a string and the hole is code, exactly as at the top level. An
interpolated literal with no closing `)` is unfinished input, so the REPL keeps
reading instead of reporting a syntax error.

`?{expr1, expr2}` is that same literal with the labels filled in: it writes `{`,
then each pair's **source text**, ` = `, and its value, and closes with `}`, so
the result reads as a record of the names it listed. That is the record an env
cannot print for itself, since an env carries every name the scope captured. The
result is an ordinary string, and the brackets take a comma-separated list like
`@{...}` and `#{...}`, so `?{}` is `{}` and a trailing comma is allowed.

```frost
$x = 1;
println(?{$x, $x + 1}); // {$x = 1, $x + 1 = 2}
println(?{"a" + "b"});   // {"a" + "b" = ab}
```

The label is the text as it was written, with runs of whitespace — newlines
included — written as one space, so an expression spread over several lines still
reads as one pair. It is a value like any other string, so it can be printed,
joined, or interpolated again; a label is only a label, so nothing is evaluated
twice.

### Errors

A syntax or runtime error carries a `Position` — a line and a column. The
position points at the token that names the failure: the undefined name, the
operator whose operands do not fit, the name a dot could not read. The CLI prints
the message, the source line and a caret under that column to standard error, and
exits with status 1:

```text
frost: runtime error: line 1: undefined name `&nope`
  1 | nope + 1
    | ^
frost: syntax error: line 1, column 6: expected an expression, found `;`
  1 | $x = ;
    |      ^
```

A binary operator error points at the operator, and a name a dot reads points at
that name rather than at the receiver. Tabs before the caret are copied
into the caret line, so the two lines advance alike in a terminal.

`FrostError` has three variants: `SyntaxError(Position, String)`,
`RuntimeError(Position, String)` and `IncompleteInput(String)`. `message` is the
one-line summary, and `render(source)` appends the quoted line and caret. The
REPL uses `IncompleteInput` to keep reading a multi-line program; an unfinished
input has no line to point at yet, so it renders as the message alone.

## Builtins

Thirty-one builtins work on a subject: they read it as `self`, so they are
called with a dot — `$xs.push($x)`, `$m.set("k", 1)`, `"a".upper`. The arity
counts only the arguments you write. A builtin called plainly takes the subject
of the frame that wrote the call, so inside a method body `map { ... }` works on
that body's receiver; at the top level the subject is the environment in scope,
which is a scope rather than a vector, so a method that wants a vector says so.
The ten functions with no subject (`print`, `println`, `assert`, `error`, `min`,
`max`, `range`, `make`, `makei`, `singleton`) are called plainly, without a dot.

A builtin is a function under an `&` name, so `&map` is the builtin itself; a
bare `map` is a call, and its subject is `self` in the frame that wrote it — at
the top level the environment in scope, so a builtin that wants a vector reports
a type error rather than a missing subject.

A dot reads a function name, so the builtin namespace it protects is the `&`
one: a frame that a dot opens on a value brings the builtin table, and
`length($xs) = 99` therefore leaves `@{1, 2}.length` at `2` while a plain
`length(@{1, 2})` reads the binding. A `$` name never competed — `$length = 0`
writes a different name. An env receiver is the other way round: it brings its
own table, so `$e.length($xs)` reads the env's own `length` first — see
[Envs](#envs).

### Output, types and errors

| Call | Arguments | Description |
| --- | --- | --- |
| `print($v)` | 1 | Write the text of `$v`, without a newline. |
| `println($v?)` | 0–1 | Like `print`, then a newline. |
| `$v.str` | 0 | The text of `$v` as a string. |
| `$v.type` | 0 | Type name. |
| `assert($cond, $message)` | 2 | Raise a runtime error when `$cond` is falsy. |
| `error($message)` | 1 | Raise a runtime error with the text of `$message`. |

There is one text for a value: a string is its own text, a collection is its
notation with the entries written the same way, and an env or a function is its
opaque form. Nothing is quoted, so a value is written for a reader rather than
for reading back: `@{1, "2"}` and `@{1, 2}` both print `@{1, 2}`, and a map key
is written as it is. An env can answer with its own text: when it binds a `&str`
of its own — not the builtin that every frame carries — `println`, `str`, an
interpolation hole and a collection entry all call it with the env as `self`, and
a `&str` that writes the env it belongs to stops at a depth limit with a runtime
error instead of recursing. The host method `Value::display` cannot run Frost
code, so it writes `<env>`; an env's text is the interpreter's.

### Vectors

| Call | Arguments | Description |
| --- | --- | --- |
| `$xs.length`, `$xs.is_empty` | 0 | Number of elements; whether there are none. |
| `$xs.get($i)` | 1 | Element at `$i`, or `nil` when missing. `$xs.[$i]` is sugar for it. |
| `$xs.push($x)` | 1 | Vector with `$x` appended. |
| `$xs.pop`, `$xs.peek` | 0 | Vector without its last element / its last element; `nil` when empty. |
| `$xs.concat($ys)` | 1 | Concatenate two vectors (also `$a + $b`). |
| `$xs.slice($start, $end)` | 2 | Elements `[$start, $end)`; out of range is an error. |
| `$xs.take($n)`, `$xs.drop($n)` | 1 | First `$n` / all but the first `$n` elements, clipped to the vector. |
| `$xs.rev` | 0 | Reverse a vector. |
| `make($n, $x)`, `makei($n, &f)`, `singleton($x)` | 1–2 | `$n` copies of `$x`, elements from `f($i)`, or a one-element vector. |
| `$xs.map(&f)`, `$xs.filter(&f)` | 1 | Apply `f` to each element / keep the elements where `f` is truthy. |
| `$xs.fold($init, &f)` | 2 | Left fold with `f($acc, $item)`. |
| `range($start, $end)` | 2 | Integer vector from `$start` up to `$end`, exclusive. |
| `$xs.contains($x)` | 1 | Whether the vector has an element equal to `$x`. |
| `$xs.set($i, $x)` | 2 | New vector with index `$i` replaced; out of range is an error. |

### Maps

| Call | Arguments | Description |
| --- | --- | --- |
| `$m.length`, `$m.is_empty` | 0 | Number of entries; whether there are none. |
| `$m.get($k)` | 1 | Value for key `$k`, or `nil` when missing. `$m.[$k]` is sugar for it. |
| `$m.set($k, $v)` | 2 | New map with `$k` bound to `$v`. |
| `$m.remove($k)` | 1 | New map without `$k`. |
| `$m.contains($k)` | 1 | Whether the map has key `$k`. |
| `$m.keys`, `$m.values` | 0 | Keys as strings / values, in key order. |
| `$m.fold($init, &f)` | 2 | Left fold with `f($acc, $key, $value)`. |

### Strings

| Call | Arguments | Description |
| --- | --- | --- |
| `$s.length`, `$s.is_empty` | 0 | Length in code points; whether it is empty. |
| `$s.contains($needle)` | 1 | Whether `$s` contains `$needle`. |
| `$s.split($sep)` | 1 | Split on a non-empty separator. |
| `$xs.join($sep)` | 1 | Join a vector of strings with `$sep`. |
| `$s.trim`, `$s.upper`, `$s.lower` | 0 | Strip surrounding whitespace / change case. |
| `$s.substring($start, $end)` | 2 | Code-point slice `[$start, $end)`; out of range is an error. |
| `$s.starts_with($p)`, `$s.ends_with($p)` | 1 | Prefix / suffix test. |
| `$s.parse_number` | 0 | Parse a number, ignoring surrounding whitespace; `nil` on failure. |

### Numbers

| Call | Arguments | Description |
| --- | --- | --- |
| `$n.abs` | 0 | Absolute value. |
| `min($a, $b)`, `max($a, $b)` | 2 | Smaller / larger of two numbers. |

## Implementation

### Pipeline

Frost parses a program into a syntax tree, lowers that tree into a small core
IR, and walks the IR.

`parse_program` builds the syntax tree, and keeps the source's shape: `f($x)`,
`f $ $x`, `$xs.map($x)`, `$xs.map`, `$xs.$x`, `$xs.{ ... }` and `[i]` stay
separate nodes, because it has to tell a call from `f($x) = expr` before it knows
whether it is reading a definition, an index entry `[i] = value` from one, and a
write under a dot — a base, the steps written under it and what goes at the end of
the path — from a definition too. A dot that reads or calls is a `With`: the
receiver, the values the form wrote, and the block to run in the frame the
receiver opens.

`lower_program` is where the spellings become semantics. Every call becomes one
`CCall` that names its callee; `[i]` becomes `get(i)`; a write under a dot becomes
the forms the language gives it, so `$e.$x = v` is `$e = $e.{ $x = v }`, `$e.$x +=
v` reads `$x` inside that block, and `$e.$x .= f` applies `f` to it. The values the
statement writes are evaluated in the frame the dot is written in, in source
order, before any level is read, and travel in one array the outermost form
carries, which the block reads through `CPrepared`. A binding keeps its three
other targets apart — `CBNamed`, `CBSelf` and `CBIndex` — because an index entry
is applied when its turn comes, while every value was read with all the others.
`CWith` runs a body in the frame a receiver opens, `CSelfRef` reads the frame's
subject, and `Interpreter` then evaluates the IR.

Merging the call forms once, at lowering time, keeps the evaluator's call path
single: an expression has one call case, and the tail-call trampoline only ever
applies a value to already-evaluated arguments, so it does not care how the call
was written. A dot whose block is one call of a builtin that reads only its
receiver and its arguments skips the frame, the way a method call used to;
everything else opens one.

### Files

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer: tokens, positions, string escapes, comments. |
| `ast.mbt` | Syntax tree: the call spellings, bindings, the subject, indexes, dot forms, and a write under a dot as written. |
| `parser.mbt` | Recursive-descent parser for the precedence ladder above. |
| `lower.mbt` | Lowers the syntax tree to the core IR: every call becomes one `CCall`, and every write under a dot becomes its forms. |
| `ir.mbt` | Core IR: one call node for every spelling, plus `CWith`, `CPrepared`, `CSelfRef` and `CIndexRef`. |
| `position.mbt` | Where a diagnostic points: line and column. |
| `value.mbt` | Runtime values, display for every kind, the map-key conversion, structural equality, `Show`/`Eq` impls. |
| `env.mbt` | Immutable environment: the frame's own names, the subject's table, the ambient, and the subject itself. |
| `eval.mbt` | Evaluator for the core IR, function application, operators, dot frames, the trampoline. |
| `builtins.mbt` | Builtin functions and the environment they are installed in. |
| `error.mbt` | `FrostError`, messages and source snippets. |
| `cmd/main/main.mbt` | CLI: script, `-e`, standard input and REPL modes. |
| `cmd/golden/main.mbt` | Replays `golden/cli.jsonl` through the interpreter and compares the output. |
| `editors/vscode/` | VS Code extension: the TextMate grammar and language configuration. |

### Public API

The library exposes `Interpreter`, `Value`, `Position` and `FrostError`.

```moonbit nocheck
///|
fn run() -> Unit raise FrostError {
  let interpreter = @frost.Interpreter::new()
  // 2
  println(interpreter.display(interpreter.eval("$x = 1; $x + 1")))
  // whatever the program printed
  println(interpreter.take_output())
}
```

`Value` implements the standard `Show` and `Eq` traits: `Show` renders a value
the way the host's `display` does — the same text as `str`, except that an env is
`<env>` because `Show` cannot run Frost code — and `==` is Frost's structural
equality. An `env` and a `function` are opaque to `==`: `Eq` never finds two of
them equal, so Frost's `==` answers `false` for them as well. `Show` renders them
as `<env>`, `<function>` and `<builtin map>`. A value is one enum rather than a
struct around one, and the type is declared the way the standard library declares
its containers: another package sees the type name and its methods, not the
constructors. Building a value therefore costs one allocation, and reading one
costs no indirection.

`FrostError` implements `Show` with `message`; a host that holds the source calls
`render(source)` for the line and caret, and reads `Position::line` and
`Position::column` when it wants to place the message itself.

`Interpreter` owns the global environment, the initial environment (the
builtins, frozen) and an output buffer. Top-level bindings replace the global
environment with an extended immutable map; they never mutate an existing
environment. `print` and `println` write the value straight into that buffer —
a string as it is, anything else as its text — instead of building a string
and copying it in; keeping output in the interpreter also keeps evaluation
deterministic for tests and lets the CLI order program output around prompts
and errors.

### Runtime notes

- The environment is three `SortedMap[String, Value]`s and a subject: the names
  this frame bound, the names the subject brings, what the code that opened the
  frame had bound, and the value `self` reads. A lookup tries the three tables in
  that order, so it costs at most three map searches at any depth of recursion. A
  bind writes only the frame's own table, which holds one to three names — that is
  why a call inserts its parameters without touching the forty-two the program
  starts with.
- A dot form evaluates its receiver and the values it wrote into one array, then
  keeps that array in an interpreter slot while its block runs; `Prepared` reads
  index into it. A block that wrote nothing of its own leaves the slot alone, so
  the nested blocks of a path write read the array the statement's form
  installed. The slot is saved and restored around the block, so a dot inside a
  block cannot disturb the form that is still reading its values.
- A call's frame is the caller's frame with the parameters bound into its own
  table; only a default expression needs a frame of its own, because it runs in
  the frame built so far. A frame hands its own names to the frames opened
  inside it as their ambient, once per frame, and a block that ends in a binding
  merges them over the subject's table to make the env it returns. Both merges
  are a handful of insertions, and neither happens on a call.
- A call hands `apply` six things — the environment the callee runs in, the
  receiver a dot's fast path supplied, the callee, the argument values, the
  names the call wrote when there are any, and the position — through one record
  the interpreter owns and rewrites, not through a tuple or an enum payload. That
  record is what keeps a tail call allocation-free: a loop that runs a million
  iterations rewrites the same six words. Sent through a fresh object instead,
  those six values cost 31 ns a step, and the six call benchmarks are 8–19%
  slower with them.
- A call evaluates its arguments into one array of values, and collects the
  names it wrote beside them only when it wrote one, so an ordinary call
  allocates the values and nothing else, and a builtin reads the array the call
  already built instead of copying it.
- A literal carries the value it denotes, built once while the program is
  lowered rather than on every evaluation, and a map literal is built in one
  pass over its entries rather than one insertion per entry.
- The builtins live in the initial environment, which is built once and never
  extended, and the program is a frame over it with that environment as its
  subject: the frame's `bindings` are that table and its ambient is empty. A dot
  on a value opens a frame that brings the same table, which is what keeps a
  binding from taking over `length` or `map`; an env brings its own. A builtin
  reads its subject as `self` instead of from an argument slot.
- `&f = ...` binds a function and `$x = ...` a value; a bare name calls `&f`, and
  reading a name never calls it. A call's callee is a name, so a computed
  function is given one first (`&h = ...; h`). A bare name in tail position is
  still a tail call.
- Vectors are `@immut/vector`: a bitmapped trie with a tail buffer. Reading an
  element costs O(log32 n), `push` is amortised O(1), and `concat` and `slice`
  share untouched structure.
- Maps are `@immut/sorted_map`: insertion and removal copy only the
  root-to-leaf path and share every untouched subtree, and iteration runs in key
  order. That insert is the remaining cost of a call, and the reason a call
  still allocates: dynamic scope has to extend a table with the parameters. An
  environment never iterates in key order, so `@immut/hashmap` was tried for it
  too; on the call workload — two binds and three lookups in a four-entry table
  — it measured twice as slow, because hashing a short name costs more than the
  two or three comparisons a four-entry tree needs.
- The whitebox tests insert, look up and remove 1000 keys, check that iteration
  is ordered, and check that binding into a map leaves the receiver unchanged.

## Development

```text
moon check --deny-warn
moon test
moon fmt
moon info
moon bench --target native --release
moon run cmd/golden
```

`moon test --target all` runs the suite on wasm, wasm-gc, JavaScript and native;
`--release` runs the same tests with optimisations on. `moon info` updates
`pkg.generated.mbti`, so a public API change shows up as a diff.

`bench.mbt` holds seven hot-path benchmarks — the call chain, the higher-order
builtins, zero- and one-argument dot calls, a dot call on a function, a name read
and printing — which `moon bench` runs but the test suite does not.

`moon run cmd/golden` replays `golden/cli.jsonl`, a compact battery of CLI-level
cases: every line is one program with the output (or the error) it must produce,
so a change in parsing, printing or diagnostics shows up as a diff even when the
unit tests still pass. Add a case by appending one line.

### Style

The library follows the standard library's shape, and `moon fmt` decides the
layout:

- one `///|` block per item, with a doc comment on everything `pub`; a `priv`
  type or helper is documented when its name does not say enough.
- `guard … else` for the early exit when the rest is the success path, rather
  than a `match` whose only other arm raises: `value_of`, `map_key_of`, the
  `expect_*` family and the negation case in `eval_core` all read that way.
- a message written in one place. `arity_error` holds the only copy of "expects
  N argument(s), got M", `map_key_of` the only copy of the env-as-key error, and
  `name_or_error` the only copy of "undefined name" — the frame and the dot fast
  paths both report it through it. Every builtin reads its arguments through
  `expect_arguments`, which is also where the number of them is checked.
- a named constant for a number a program can ask for: `MAX_ITEMS` is the one
  limit `make`, `makei` and `range` report.
- `if value is Some(x)` over `match` for a single `Option` check — `moongrep
  lint` rejects the other spelling — and `is_empty()` over `length() == 0`.

`.github/workflows/stable_check.yml` runs on every push to `main`, on every pull
request and on demand, on Ubuntu, macOS and Windows. Each job installs the latest
toolchain, runs `moon update`, then `moon check --deny-warn`, `moon fmt` followed
by `git diff --exit-code` (so any formatting difference fails the build),
`moon test --target all`, `moon test --target all --release`, the golden CLI
battery, and finally the tour script through the CLI, which the library tests do
not cover.

## License

Apache License 2.0. See [LICENSE](LICENSE).
