# Frost

Frost is a small, expression-oriented language with dynamic typing, dynamic
scoping and immutable data, implemented as a tree-walking interpreter in
[MoonBit](https://www.moonbitlang.com/). A lexer and a recursive-descent parser
build a syntax tree, lowering turns that tree into a small core IR, and an
evaluator walks the IR with a tail-call trampoline. The runtime data comes from
MoonBit's standard library: persistent vectors and sorted maps.

## Contents

- [Quick start](#quick-start)
- [A first program](#a-first-program)
- [Language](#language)
  - [Source](#source), [values](#values), [bindings](#bindings),
    [blocks](#blocks-and-scopes)
  - [Functions](#functions), [calls and the dot](#calls-and-the-dot),
    [operators](#operators), [control flow](#control-flow)
  - [Envs](#envs), [strings, vectors and maps](#strings-vectors-and-maps),
    [errors](#errors)
- [Builtins](#builtins)
- [Implementation](#implementation)
- [Development](#development)
- [License](#license)

## Quick start

From a checkout:

```text
moon run cmd/main -- examples/tour.frost   # run one script
moon run cmd/examples                      # run every example
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

The installed command is called `frost`; from a checkout, `moon run cmd/main --`
stands in for it. `examples/` holds a tour, FizzBuzz, a lazy stream, a record/lens
example, an operators example, where a vector and a path are envs that print
themselves and answer `+` and `/`, and an open-recursion example, where an env
derived from another overrides a step its parent's method calls; `moon run
cmd/examples` runs all of them.

| Invocation | Runs |
| --- | --- |
| `frost FILE` | the program in `FILE` |
| `frost -` | the program on standard input |
| `frost -e SOURCE` | `SOURCE`, then prints its value |
| `frost` | the interactive REPL |
| `frost --help`, `frost --version` | the usage text or the version |

A script prints only what it writes with `print`, `println` or `>`; `-e` also
shows the value of its last expression. The REPL evaluates an input as soon as
it is complete, so a definition or a block may span several lines, and top-level
bindings persist between inputs. `:help` lists the commands, `:clear` (or
`:cls`) clears the screen, and `:quit` (or `:q`) leaves.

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
> $numbers.map { $x -> $x * 2 };          // @{2, 4, 6, 8, 10}
> $numbers.filter { $x -> $x % 2 == 1 };  // @{1, 3, 5}

$counts = #{"one": 1, "two": 2};
$with_three = $counts.set("three", 3);
> @{$counts.["three"], $with_three.["three"]}; // @{nil, 3}

fact($n) = if ($n <= 1) 1 else $n * fact($n - 1);
> fact(6); // 720
```

`$numbers = ...` is a statement that extends the environment, and
`$counts.set(...)` produces a second map: the first one still lacks `"three"`. A
dot runs a call in a frame on its receiver, so `$numbers.map { ... }` runs `&map`
with the vector as its subject, and the trailing block is the lambda it takes.
`fact($n) = ...` binds a function, which a bare `fact(...)` calls.

## Language

### Source

`//` starts a comment that runs to the end of the line. Statements are separated
by `;`: it is needed between two statements, and may be omitted only before the
closing `}` of a block and at the end of the program. A newline is not a
separator: when the next token can continue the expression, it does, so
`$xs = @{1, 2}` followed by `> $xs` is the binding `$xs = @{1, 2} > $xs`; the
`;` after the vector is what makes the next line a print statement.

- Identifiers are ASCII letters, digits and `_`, starting with a letter or `_`.
  A name carries one of two sigils: `$x` holds a value and `&f` holds a function.
- A bare name is a call with no arguments: `f` runs `&f`. Parentheses mean
  arguments, so there is no `f()`.
- Numbers are decimal: `42`, `3.5`, `1e3`, `1.5e-2`. Every number is an IEEE-754
  double, printed without a trailing `.0` when it is integral.
- Strings are double-quoted. The escapes are `\n`, `\t`, `\r`, `\\`, `\"` and
  `\'`; a newline inside a string has to be written `\n`. A `(expression)`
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
| `env` | `{ $x = 1 }`, `{}` | The environment a block built: printed as `<env>`, equal and ordered through `key` only, a map key through its `&str`. |
| `function` | `{ $x -> $x + 1 }`, `&f` | An anonymous reference. Reading `&f` gives it; the bare `f` calls it. |

A string prints as itself; a vector or a map prints as its notation with each
entry written the same way; nothing is quoted. `@{1, "2"}` and `@{1, 2}`
therefore both print `@{1, 2}`, although the two values are not equal. The text
is written for a reader, not for reading back, and a value has no second,
source-shaped form. The one place the source text itself is written out is
`?{ ... }`, whose labels are the expressions as they were written.

A map key is its text form: `1` and `"1"` name the same entry, an env answers with
the `&str` it carries — its own, or the builtin that writes `<env>` — and any
other value is its display form, so a collection used as a key is its text form.
Reading an env key runs that `&str`, so it can raise the way `str` does. Entries
print in the standard library's string order — shorter strings first, then by code
unit — which is the order the environment gives names and the order `<` uses on
strings:

```frost
> #{"b": 2, "a": 1, 1: "one", true: "yes"};
// #{1: one, a: 1, b: 2, true: yes}
> #{"a": 1, "1": "text", 1: "one"};
// #{1: one, a: 1}: the later key overwrites the earlier one
> #{"10": 1, "2": 2}.keys;
// @{2, 10}: "2" is shorter, so "2" < "10" too
$k = { str = "k" };
> #{$k: 1, "k": 2};
// #{k: 2}: the env answered "k"
$e = {};
> #{ $e: 1 }.keys;
// @{<env>}: the builtin `&str`
```

### Bindings

A binding is a statement, not an operator: it extends the environment for the
rest of the block and evaluates to `nil`. `$x = value` binds a value and
`&f = value` a function, which has to hold one.

```frost
$count = 1;
$count = $count + 1;
> $count; // 2
&double = { $x -> $x * 2 };
> double(21); // 42
```

Several names may be bound in one statement, and a definition may join the list.
Every value is evaluated in the environment the statement started in, before any
element is applied, so siblings cannot see each other; the elements are then
applied in the order they were written, so a name may appear twice and the last
one wins.

```frost
$a = 1, $b = 2;
> $a + $b;                           // 3
> { f($n) = $n * 2, $n = 3; f($n) }; // 6
```

`self = value` binds no name: it opens a frame on the value the way a dot does
(see [Envs](#envs)). `[i] = value` is that same binding one step further,
`self = set(i, value)`, applied when its turn comes rather than while the values
are read — which is what lets the entries of one statement compose:

```frost
$xs = @{1, 2};
> $xs.{[0] = 9};              // @{9, 2}: one index entry
> $xs.{[0] += 10};            // @{11, 2}: the sugar on one element
> $xs.{[0] = 9, [1] = 8};     // @{9, 8}: the entries compose
> $xs.{[0] = [1], [1] = [0]}; // @{2, 1}: values read the old subject
> $xs.{[0] = 9, $a = 1; $a};  // 1: a name beside an entry
> $xs.{$y = 1}.$y;            // 1: a block of names is a scope
```

The sugar forms belong to a name: `$x op= v` is `$x = $x op v`, with `op` one of
`+`, `-`, `*`, `/` and `%`, and `$x .= tail` is `$x = $x.tail`. Both reach an
index entry as well, where the `[i]` on the right reuses the index the entry
already evaluated, so `i` is written once and evaluated once.

```frost
$count = 0;
$count += 1;
$count += 2 * 3;
$count *= 2;
> $count; // 14

$xs = @{1, 2, 3};
$xs .= take(2);
$xs .= rev;
> $xs; // @{2, 1}
```

A write can reach inside a value. The base is a value name, `self`, or a leading
`[i]` for one element of the subject, and any number of fields and indexes follow
it, then `=`, `op=` or `.=`. A write under a dot is a block that binds the name in
the frame the base opens, and the base is rebound to what that block answers — a
field makes a new env and an index the collection `set` returns — so nothing is
mutated and a value another name holds stays as it was.

Every value the statement writes is evaluated first, in the frame the statement
started in and in source order: the index of each step, then the value, or the
values of the `.=` tail. Only then are the levels read, inside the blocks, so
`$e.$missing.[f()] = g()` runs `f` and `g` before it reports the missing name.

```frost
$p = { $x = 1, $xs = @{1, 2} };
$p.$x = 2;                  // write a field
$p.$y = "new";              // add one
$p.$xs.[0] += 10;           // reach through a field into a vector
> @{$p.$x, $p.$xs.[0], $p.$y}; // @{2, 11, new}

$q = @{1, 2};
$q.[0] = 9;
> $q; // @{9, 2}: a new vector, the old one untouched

$rows = @{@{1, 2}, @{3}};
> $rows.{[0].[1] += 10}; // @{@{1, 12}, @{3}}: a path from an element
```

A leading `[i]` keeps the meaning it has on its own: the same `get(i)`, and its
store goes through the same `set` an `[i] = v` entry calls, in the frame that
wrote it. A function field is a function stored under an `&` name, and the
definition sugar works under a dot the way it works on a name:

```frost
$p = {};
$p.f = 42;              // the zero-parameter definition: &f = { -> 42 }
> $p.f; // 42
$p.double($x) = $x * 2;
> $p.double(21); // 42
> $p.&double;    // <function>
```

`> expr` is a statement that prints: it is `println $ expr`, so everything after
the `>` is one expression and the statement answers what `println` answers. It
heads a statement only — inside an expression the same `>` is the comparison.

```frost
> 1 + 1;                 // 2
$xs = @{1, 2};
> $xs;                   // @{1, 2}
```

### Blocks and scopes

A block is an expression: it runs its statements in a new scope and evaluates to
what its last statement produced. Because a block that ends in a name binding is
the **environment** it built, a block is also how a scope is written down; the
one exception is a last statement that writes the subject, `self = value` or
`[i] = value`, which answers the subject it produced.

```frost
$x = 1;
{
  $x = 2;
  > $x // 2
};
> $x; // 1: the block had its own $x
```

### Functions

A function is a lambda with a name. `f($x) = expr` binds one, and calling it is
the bare name; `&f` is the function itself:

```frost
double($x) = $x * 2;
> double(21); // 42: the bare name calls it
> &double;    // <function>: reading it gives the function
```

A definition with no parameters drops the parentheses: `f = expr` binds a
zero-parameter function, so `f` is a call and `&f` the function itself.
`f = { $x -> $x }` therefore binds a zero-parameter function whose *body* is that
lambda, and `f(1)` drops the argument; a body you meant as a function has to name
its parameters.

A `$` name holds a value, an `&` name holds a function, and a bare name calls the
function. The sigils live in separate slots, so a value and a function can carry
the same letters:

```frost
$x = 42;
x = 7;
> @{x, $x}; // @{7, 42}: the call and the value do not interfere
```

Binding a function does not label it: `&double` and an alias of it both print
`<function>`. A builtin is the exception, because the builtin value stores its
name: `&map` prints `<builtin map>`. Functions also have no equality — `==` is
false for any two of them, even two references to the same function:

```frost
double($x) = $x * 2;
&d2 = &double;
> @{&d2, &d2 == &double, &map}; // @{<function>, false, <builtin map>}
```

A function handed to another function is a value: `&f` reads it, while `f` is
always a call. A function parameter is therefore a `&` name, and `&f = value`
checks that the value is a function:

```frost
double($x) = $x * 2;
> @{1, 2, 3}.map(&double); // @{2, 4, 6}

twice(&thunk) = thunk + thunk;
t = 21;
> twice(&t); // 42
```

```frost
&f = 1; // runtime error: `&f` needs a function, got number
```

Parameters may carry defaults, and calls may name their arguments; both use the
binding sugar. Defaults are evaluated at call time, in the frame built so far, so
a default may read an earlier parameter.

```frost
greet($name, $greeting = "Hello") = $greeting + ", " + $name;
> greet("Frost");                       // Hello, Frost
> greet("Frost", "Hi");                 // Hi, Frost
> greet($greeting = "Hi", $name = "F"); // Hi, F
```

`f $ x` applies a name call to everything on its right, which saves parentheses
when a call is the last thing in a statement:

```frost
f($x) = $x;
> f $ 1 + 2; // 3: f(3)
```

`{ $x, $y -> body }` is a lambda value wherever it appears. A **trailing** block
after a call is a zero-argument lambda appended to its arguments, and several may
follow in order:

```frost
apply0(&thunk) = thunk;
> apply0 { 41 + 1 }; // 42: the trailing block is a lambda

pair(&f, &g) = @{f, g};
> pair { 1 } { 2 }; // @{1, 2}

both(&f, &g) = @{f(1), g(2)};
> both { $x -> $x + 1 } { $y -> $y * 10 }; // @{2, 20}
```

Only a trailing block becomes a lambda; a block anywhere else is an ordinary
value, so `apply0({ 41 + 1 })` passes `42` while `apply0({ -> 41 + 1 })` passes a
lambda. Put `;` after a call when a block statement follows it instead of a
trailing lambda.

The rest of a block can be a call's last argument too: `$x, $y <- f(a); rest` is
`f(a) { $x, $y -> rest }`. The statement keeps the call, the parameters and the
rest apart, and lowering is where they become one call, so the statement answers
what the call answers.

```frost
apply1($x, &f) = f($x);
> { $y <- apply1(41); $y + 1 }; // 42
```

The arrow may also stand alone: `<- f(a); rest` is `f(a) { rest }`, the same
statement with no parameters to hand the rest.

```frost
apply0(&thunk) = thunk;
> { <- apply0; 41 + 1 }; // 42
```

Everything after the `;` to the end of the enclosing block — or of the program,
where the statement is at the top level — is that argument, so the rest is a
scope of its own and runs when the call runs it — never, once or many times:

```frost
twice(&f) = @{f(1), f(2)};
> { $x <- twice; $x * 10 }; // @{10, 20}
```

Several may follow, each handing the rest to its own call, so
`$a <- f(1); $b <- g(2); $a + $b` is `f(1) { $a -> g(2) { $b -> $a + $b } }`. A
dot call takes the rest the way it takes a trailing block:

```frost
apply1($x, &f) = f($x);
> { $x <- apply1(41); 0 };                       // 0: the call's answer
> { $a <- apply1(1); $b <- apply1(2); $a + $b }; // 3: two calls, nested
> { $acc, $x <- @{1, 2, 3}.fold(0); $acc + $x }; // 6: a dot call
```

`<-` is one token, so the comparison keeps its space: `$x < -1`.

A function stores no definition environment; a call extends the **caller's** frame
with the parameters, so free names resolve where the name is written:

```frost
$x = "global";
who = $x;
with_local = {
  $x = "local";
  who
};
> who;        // global
> with_local; // local
```

The flip side is that a function returned from a call cannot see the caller's
locals later, because the call is over:

```frost
make_adder($x) = { $y -> $x + $y };
&add2 = make_adder(2);
add2(3) // runtime error: undefined name `$x`
```

Calling the inner function before returning works, because the inner call extends
the outer call's frame, which still binds `$x`:

```frost
add($x) = { inner($y) = $x + $y; inner(3) };
> add(2); // 5
```

A call in **tail position** does not grow the host stack: the last expression of a
block, the chosen branch of an `if`, and the operand that `&&` or `||` returns are
all in tail position, and the evaluator loops instead of recursing. That makes the
usual recursive loop run in constant space:

```frost
sum($n, $acc = 0) = if ($n == 0) $acc else sum($n - 1, $acc + $n);
> sum(100000); // 5000050000
```

Non-tail recursion, such as `fib($n) = fib($n - 1) + fib($n - 2)`, still uses host
stack proportional to its depth.

### Calls and the dot

A call's callee is always a name, and every dot spelling is one form — a frame on
its receiver:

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

A name is the only thing that can be called: `(expr)(1)`, `f(1)(2)` and `&f(1)`
are syntax errors, so a computed function is given a name first (`&h = ...; h`).

The frame a dot opens brings the receiver's environment — the builtin table for
an ordinary value, its own table for an env — makes the receiver its **subject**
(the value `self` reads), and keeps what the code that wrote the dot had bound as
its ambient. A value therefore brings `length`, `map`, `println` and `type` with
it: an ordinary binding of one of those names cannot take it away from a value,
while a name no builtin claims is read from the code that wrote the dot. The
receiver is **not** an argument, and calls chain left to right.

```frost
> @{1, 2, 3}.map { $x -> $x * 2 }; // @{2, 4, 6}
> "abc".upper;    // ABC
> @{1, 2}.length; // 2
add($b) = self + $b;
> 1.add(2); // 3
length($xs) = 99;
> @{1, 2}.length;  // 2: the frame brings the builtin
> length(@{1, 2}); // 99: a plain call reads the binding
```

The receiver and the arguments a call wrote are evaluated in the frame that wrote
the dot, receiver first and in source order, and only then does the body run — so
`x.f(y)` reads `x`, then `y`, then looks `&f` up in the frame. A name a dot reads
is looked up there too: the receiver's own names first, then the names beside it,
the caller's included. `$e` therefore need not be an env, and `$x` need not be a
field of anything:

```frost
$later = 3;
$e = {};
> $e.$later;     // 3: the frame reads the caller's name
> $e.{ $later }; // 3: the same frame, the same name
```

`self` is a keyword, not a name: no binding, parameter or argument can shadow it,
so a method body always reads its receiver. A plain call takes the subject of the
frame that wrote it, so a function called from inside a method reads the same
`self`. The program is the first such frame, and its subject is the builtin
environment, so at the top level `self` is the environment in scope:
`self.type` is `env`, `self.println(1)` works, and `self.{ ... }` runs a block
there.

A frame whose subject is an env reads `self` as the environment it has built, so a
block on an env can reach the names it bound through `self`; on any other value
`self` is the value itself:

```frost
> 2.{ self * 10 + 1 };                 // 21
> @{1, 2, 3}.{ map { $x -> $x * 2 } }; // @{2, 4, 6}
$n = 3;
> $n.{ self + $n }; // 6: the caller's $n is still here
$e = { $x = 1 };
> $e.{ $x = 10; self.$x }; // 10: `self` is the scope
```

`self = value` writes the subject: it opens a frame on the value the way a dot
does, so the value's table becomes the frame's bindings and the names the frame
had bound move into the ambient — still visible, no longer in front. That is what
makes `{ ...; self = $e; ... }` and `$e.{ ... }` one form:

```frost
$value = 42;
$saved = {};
$value = 10;
> $value; // 10
self = $saved;
> $value;      // 42: the snapshot's name answers again
> $saved.type; // env: the binding that holds it is still in reach
```

Any other value brings the builtin table, so a binding that shadowed a builtin
gives way too:

```frost
map($f) = "user";
> map { $x -> $x }; // user: a plain call reads the binding
self = @{1, 2};
> self.length;      // 2: the subject is a vector now
> map { $x -> $x }; // @{1, 2}: the builtin came with the subject
```

### Operators

Expressions ladder from loosest to tightest: `||`, `&&`, `==` and `!=`, the
comparisons, `+` and `-`, `*`, `/` and `%`, unary `-` and `!`, then calls, dot
forms, indexes and primaries. `$` binds loosest of all and is right associative.

- `+` adds two numbers, concatenates two strings, or concatenates two vectors.
  `-`, `*`, `/` and `%` require numbers; division by zero is an error.
- A pair the arithmetic operators cannot use asks the value on the **left** for a
  function of its own — `add`, `sub`, `mul`, `div` or `mod` — which is how an env
  answers them ([Envs](#envs)). A pair that brings none is the error the operator
  reports.
- `==` and `!=` compare through the `key` an env answers ([Envs](#envs)), then
  structurally: numbers and strings by value, vectors and maps by contents. Both
  sides are read through their key, so an env and a plain value compare either way
  round, and a key may be any data value. Values of different types are not equal.
  A function, and an env that answers no `key`, have no contents to compare, so
  `==` is false for them: `$e == $e` is `false`, and so is `&f == &f`. A chain
  of `key`s that returns itself is reported rather than followed forever.
- `<`, `<=`, `>`, `>=` put every data value in one total order. Values of
  different types compare by the rank the type table lists them in — `nil`,
  booleans, numbers, strings, vectors, maps — and values of one type compare by
  contents in the standard library's shortlex order: the shorter value first, then
  strings by UTF-16 code unit, vectors element by element and maps entry by entry.
  An env takes part by answering `key`, which may be any data value; a key that is
  an env is read through its own `key` ([Envs](#envs)). A function, an env that
  reaches no key, and NaN have no place in the order, and the operator reports
  each instead of choosing one.
- `&&` and `||` short-circuit and return one of their operands, not a coerced
  boolean: `nil || 5` is `5` and `0 && 5` is `5`.
- `!` negates truthiness; unary `-` negates a number. `&` is not an operator: it
  starts a function name. `[i]` is `get(i)`, sugar for a call in the frame where
  the bracket is written.

```frost
f($x) = $x;
> f $ 1 + 2;   // 3
> nil || 5;    // 5
> 0 && 5;      // 5: 0 is truthy
> @{1, 2}.[0]; // 1
```

### Control flow

`if` is an expression, and a missing `else` yields `nil`:

```frost
classify($n) = if ($n < 0) "negative" else if ($n == 0) "zero" else "positive";
> @{classify(-1), classify(0), classify(1)};
// @{negative, zero, positive}
> if (false) "yes"; // nil
```

Loops are written as recursive functions, with the loop's call in tail position.
The accumulator form runs in constant stack space; the non-tail
`sum_to($n) = if ($n <= 0) 0 else $n + sum_to($n - 1)` grows with `$n`.

```frost
sum_to($n, $acc = 0) = if ($n == 0) $acc else sum_to($n - 1, $acc + $n);
> sum_to(10); // 55
```

### Envs

A block that ends in a name binding is the environment it built, and an env is a
first-class value: a scope you can pass around. It prints as `<env>`, takes part
in `==` and in the orderings only through `key`, and in a map key through its
`&str`; a program reads its names, calls its functions and runs blocks in it.

```frost
$point = {
  $x = 1;
  $y = 2;
  shifted($dx, $dy) = { $x = $x + $dx; $y = $y + $dy }
};
> $point.$x;          // 1
> $point.{ $x + $y }; // 3
moved = $point.shifted(10, 20);
> @{moved.$x, moved.$y}; // @{11, 22}
```

- A method is a function binding in the env, and the receiver is **not** passed as
  an argument: `$point.shifted(10, 20)` calls `shifted` with two arguments, in a
  frame holding the env's names in front of the caller's. `$point.&shifted` is the
  function itself.
- An env receiver brings its own table, so its names answer first and the builtins
  are not consulted ahead of them: `$e.length($xs)` reads the env's `length`. A dot
  on a value is the other way round.
- Arguments are evaluated in the **caller's** environment, so `$e.m($x)` passes the
  caller's `$x` and never one of the env's fields.
- An env is a snapshot of the names it had when the block ran: those win over
  later caller bindings.
- A field is written the way it is read: `$e.$x = 2` is `$e = $e.{ $x = 2 }`, a
  block that binds the name in the frame the receiver opens and answers the env it
  built. The env is copied, so the old one is untouched; `$e.&f = ref` writes a
  function field, which has to hold a function.
- An env can describe itself: bind `str` and `println($e)`, `str`, an interpolation
  hole and a collection entry write the env with it, calling the field with the
  env as `self`. Without one the env is `<env>`, and a `str` that writes the env it
  belongs to stops at a depth limit. See
  [Output, types and errors](#output-types-and-errors) for the host's side.

```frost
$point = { $x = 1, $y = 2 };
$named = $point.{ str = "("($x)", "($y)")" };
> $named;    // (1, 2)
> @{$named}; // @{(1, 2)}
```

- An env can answer the arithmetic operators the same way: the operators add
  numbers, strings and vectors themselves, and anything else calls the function
  the left value brings — `add`, `sub`, `mul`, `div`, `mod` — in a frame on it.
  The left side is the receiver, so the right side's function is never asked, and
  a pair that finds none reports the operator's error.

```frost
$p = {
  $x = 1;
  add($other) = @{self.$x + $other.$x};
  sub($other) = @{self.$x - $other.$x}
};
$q = { $x = 2 };
> $p + $q; // @{3}
> $p - $q; // @{-1}
```

- One name gives a type its place in the order: bind `key` and `<`, `<=`, `>`,
  `>=` compare the keys, reading both sides through them. A key may be any data
  value — nil, a boolean, a number, a string, a vector or a map — and a key that
  is an env is read through its own `key`, so a chain of envs ends at a data
  value. `==`, `!=` and `contains` read it too, so the equality a type defines and
  the order it defines agree. An env whose chain reaches no key has neither, and a
  chain that returns itself is reported. A map key reads `&str`, not `key`, so the
  two protocols stay apart.

```frost
$a = { $k = 2; key = $k };
$b = { $k = 3; key = $k };
$c = { $k = @{1, 2}; key = $k };
> @{$a < $b, $b < $a, 1 < $a}; // @{true, false, true}
> @{$a == 2, $a == $b};        // @{true, false}
> @{$c < @{1, 3}, $c == @{1, 2}}; // @{true, true}
```

`$e.$x` and `$e.{ $x }` are the same form, so both read the env's own names and
then the names beside the frame:

```frost
$e = {};
$later = 3;
> $e.{ $later }; // 3: the block's frame reads the caller's name
> $e.$later;     // 3: the same frame, the same fallback
```

`self` is not one of the names an env records: a block binds its own names and
nothing else. What `self` reads is the frame — on an env subject, the environment
it has built, so `$e.{ self }` has `e`'s names and a block that binds `$y` first
reads it back as `self.$y`. On any other subject it is the value. Any value heads
a frame, so a read on anything but an env simply has no names of its own: `42.$x`
reports `undefined name`, and `42.{ self }` is how a value reaches its subject.

Because a block that ends in a name binding is the environment it built, a dot
block on an env derives one:

```frost
$e = { $x = 1; $y = 2 };
$e2 = $e.{ $x = 10 };
> @{$e2.$x, $e2.$y}; // @{10, 2}
> $e.{}.type;        // env: the env's own names
```

`$e.{}` carries `e`'s names, like every dot block on an env: an env keeps the
names of the block that built it, and the caller's names are not part of it. The
empty block is a scope too, so on a value `1.{}` is an environment as well — one
holding the builtins, with `self` still reading `1`; to answer the value itself a
block ends in an expression or a subject write (`1.{ self }`, `@{1}.{[0] = 9}`).

A dot block **switches the subject**: the frame it opens brings the receiver's
names, not the previous receiver's, so nesting two of them replaces the subject
instead of stacking two tables. A name the enclosing block bound is still visible,
because a binding goes into the ambient as well as the frame:

```frost
$e1 = { $a = 1 };
$e2 = {};
> $e1.{ $y = 1; $e2.{ $y } }; // 1: $y was bound inside the outer block
$e1.{ $e2.{ $a } }                   // runtime error: undefined name `$a`
```

### Strings, vectors and maps

```frost
> "你好".length;            // 2: code points
> "你好世界".substring(1, 3); // 好世
> "a,b,c".split(",").join("-");   // a-b-c
> @{"aBc".upper, "  hi  ".trim};  // @{ABC, hi}

xs = @{1, 2, 3};
> xs.[1];          // 2: sugar for xs.get(1)
> @{0}.concat(xs); // @{0, 1, 2, 3}
> xs.rev;          // @{3, 2, 1}
> xs.contains(2);  // true

m = #{"a": 1};
n = m.set("b", 2);
> @{m.["b"], n.["b"]};        // @{nil, 2}
> @{n.keys, n.values};       // @{@{a, b}, @{1, 2}}
```

`get` is forgiving — a missing index or key is `nil` — while `slice`, a vector
`set` and `substring` check their bounds and report an error. `take` and `drop`
clip to the length of the vector. `$xs.[$i]` and `$m.[$k]` are `get`;
`$xs.{[0] = 9}` is `$xs.set(0, 9)` and answers the new vector, while
`$xs.[0] = 9` is a binding that rebinds `$xs`.

### Interpolation

A string literal continues with `(expression)` where a value belongs, and the text
after the hole continues the same literal:

```frost
name = "Frost";
> "hello "(name)"!";             // hello Frost!
> "n = "(1 + 1);                 // n = 2
> "a"(1)"b"(2);                  // a1b2
> "total: "({ $n = 3; $n * 2 }); // total: 6
```

A hole writes its value the way `str` does, so a collection is its notation; an
env answers with its own `str` when it has one. `?{expr1, expr2}` is one
interpolated literal in that shape — `"{expr1 = "(expr1)", expr2 = "(expr2)}"` —
whose labels are the source text of the expressions it names:

```frost
$x = 1;
> ?{$x, $x + 1}; // {$x = 1, $x + 1 = 2}
> ?{"a" + "b"};  // {"a" + "b" = ab}
> ?{};           // {}
```

### Errors

A syntax or runtime error carries a `Position` — a line and a column. The position
points at the token that names the failure: the undefined name, the operator whose
operands do not fit, the name a dot could not read. The CLI prints the message,
the source line and a caret under that column to standard error, and exits with
status 1:

```text
frost: runtime error: line 1: undefined name `&nope`
  1 | nope + 1
    | ^
frost: syntax error: line 1, column 6: expected an expression, found `;`
  1 | $x = ;
    |      ^
```

A binary operator error points at the operator, and a name a dot reads points at
that name rather than at the receiver. Tabs before the caret are copied into the
caret line, so the two lines advance alike in a terminal.

`FrostError` has three variants: `SyntaxError(Position, String)`,
`RuntimeError(Position, String)` and `IncompleteInput(String)`. `message` is the
one-line summary, and `render(source)` appends the quoted line and caret. The REPL
uses `IncompleteInput` to keep reading a multi-line program; an unfinished input
has no line to point at yet, so it renders as the message alone.

## Builtins

Thirty-one builtins work on a subject: they read it as `self`, and the usual
spelling is a dot — `$xs.push($x)`, `$m.set("k", 1)`, `"a".upper`. The arity
counts only the arguments you write. A builtin called plainly takes the subject
of the frame that wrote the call, so inside a method body `map { ... }` works on
that body's receiver; at the top level the subject is the environment in scope,
so a builtin that wants a vector reports a type error rather than a missing
subject. Ten more take no subject and are called plainly: `print`, `println`,
`assert`, `error`, `min`, `max`, `range`, `make`, `makei` and `singleton`.

A builtin is a function under an `&` name, so `&map` is the builtin itself. A frame
a dot opens on a value starts from the builtin table, so `length($xs) = 99` leaves
`@{1, 2}.length` at `2` while a plain `length(@{1, 2})` reads the binding. An env
receiver is the other way round — it brings its own table, so `$e.length($xs)`
reads the env's `length` first.

### Output, types and errors

| Call | Arguments | Description |
| --- | --- | --- |
| `print($v)` | 1 | Write the text of `$v`, without a newline. |
| `println($v?)` | 0–1 | Like `print`, then a newline. |
| `$v.str` | 0 | The text of `$v` as a string. |
| `$v.type` | 0 | Type name. |
| `assert($cond, $message)` | 2 | Raise a runtime error when `$cond` is falsy. |
| `error($message)` | 1 | Raise a runtime error with the text of `$message`. |

The text a value prints with is also what `str` answers ([Values](#values)). An
env can answer differently: when it binds a `&str` of its own — not the builtin
every frame carries — `println`, `str`, an interpolation hole and a collection
entry all call it with the env as `self`, and a `&str` that writes the env it
belongs to stops at a depth limit with a runtime error instead of recursing. A
map key of an env is that same text, so an env without a `&str` of its own keys as
`<env>`. The host method `Value::display` cannot run Frost code, so it writes
`<env>`; an env's text is the interpreter's.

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
| `$xs.contains($x)` | 1 | Whether the vector has an element equal to `$x` by `==`, so an env's `key` counts. |
| `$xs.set($i, $x)` | 2 | New vector with index `$i` replaced; out of range is an error. |
| `$xs.map(&f)`, `$xs.filter(&f)` | 1 | Apply `f` to each element / keep the elements where `f` is truthy. |
| `$xs.fold($init, &f)` | 2 | Left fold with `f($acc, $item)`. |
| `$xs.each(&f)` | 1 | Call `f` on each element, in order; answers `nil`. |
| `make($n, $x)`, `makei($n, &f)`, `singleton($x)` | 1–2 | `$n` copies of `$x`, elements from `f($i)`, or a one-element vector. |
| `range($start, $end)` | 2 | Integer vector from `$start` up to `$end`, exclusive. |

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
| `$m.each(&f)` | 1 | Call `f($key, $value)` on each entry, in key order; answers `nil`. |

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

Frost parses a program into a syntax tree, lowers that tree into a small core IR,
and walks the IR.

`parse_program` keeps the source's shape. `f($x)`, `f $ $x`, `$xs.map($x)`,
`$xs.map`, `$xs.$x`, `$xs.{ ... }` and `[i]` stay separate nodes, because the
parser has to tell a call from `f($x) = expr` before it knows whether it is
reading a definition, an index entry `[i] = value` from one, and a write under a
dot from a definition too. A dot that reads or calls is a `With`: the receiver, the
values the form wrote beside it, and the block to run in the frame the receiver
opens. A write under a dot is a `BindPath`: the base, the steps and what goes at
the end of the path, exactly as written.

`lower_program` is where the spellings become semantics. Every call becomes one
`CCall` that names its callee, and `[i]` becomes `get(i)`. A write under a dot
becomes the forms the language gives it — `$e.$x = v` is `$e = $e.{ $x = v }`,
`$e.$x += v` reads `$x` inside that block, `$e.$x .= f` applies `f` to it — with
the values the statement writes evaluated in the frame the dot is written in, in
source order, and travelling in one array the outermost form carries, which the
block reads through `CPrepared`. A binding keeps its three other targets apart —
`CBNamed`, `CBSelf` and `CBIndex` — because an index entry is applied when its
turn comes, while every value was read with all the others. `CWith` runs a body in
the frame a receiver opens and `CSelfRef` reads that frame's subject.

Merging the call forms once, at lowering time, keeps the evaluator's call path
single: an expression has one call case, and the tail-call trampoline only ever
applies a value to already-evaluated arguments, so it does not care how the call
was written. A dot whose block is one name read, or one call of a builtin that
reads only its receiver and its arguments, skips the frame; everything else opens
one.

### Files

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer: tokens, positions, string escapes, comments. |
| `ast.mbt` | Syntax tree: the call spellings, bindings, the subject, indexes, dot forms, and a write under a dot as written. |
| `parser.mbt` | Recursive-descent parser for the precedence ladder above. |
| `lower.mbt` | Lowers the syntax tree to the core IR: every call becomes one `CCall`, and every write under a dot becomes its forms. |
| `ir.mbt` | Core IR: one call node for every spelling, plus `CWith`, `CPrepared`, `CSelfRef` and `CIndexRef`. |
| `position.mbt` | Where a diagnostic points: line and column. |
| `value.mbt` | Runtime values, display for every kind, the map-key conversion, the host's structural `Eq`, `Show`/`Eq` impls. |
| `env.mbt` | Immutable environment: the frame's own names, the subject's table, the ambient, and the subject itself. |
| `eval.mbt` | Evaluator for the core IR, function application, operators, dot frames, the trampoline. |
| `builtins.mbt` | Builtin functions and the environment they are installed in. |
| `error.mbt` | `FrostError`, messages and source snippets. |
| `cmd/main/main.mbt` | CLI: script, `-e`, standard input and REPL modes. |
| `cmd/golden/main.mbt` | Replays `golden/cli.jsonl` through the interpreter and compares the output. |
| `cmd/examples/main.mbt` | Runs every `examples/*.frost` script through the interpreter, for the CI example step. |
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

`Value` implements the standard `Show` and `Eq` traits: `Show` renders a value the
way the host's `display` does — the same text as `str`, except that an env is
`<env>` because `Show` cannot run Frost code — and `Eq` is the structural equality
a host can run without a frame. Frost's `==` is `values_equal` in `eval.mbt`, which
asks an env's `key` first because only the interpreter can run it, and otherwise
applies the same rule: an env and a function have no contents, so `Eq` never finds
two of them equal and `&f == &f` stays false, while `$a == $b` holds when their
keys are equal. `Show` renders them as `<env>`, `<function>` and `<builtin map>`.
A value is one enum rather than a struct around one, and the type is declared the
way the standard library declares its containers: another package sees the type
name and its methods, not the constructors. Building a value therefore costs one
allocation, and reading one costs no indirection. `Interpreter` and `Position` are
declared the same way: a host sees the type name and its methods, not the fields
or the constructors.

`FrostError` implements `Show` with `message`; a host that holds the source calls
`render(source)` for the line and caret, and reads `Position::line` and
`Position::column` when it wants to place the message itself.

`Interpreter` owns the global environment, the initial environment (the builtins,
frozen), an output buffer and the slots evaluation needs. Top-level bindings
replace the global environment with an extended immutable map; they never mutate
an existing environment. `print` and `println` write the value straight into that
buffer — a string as it is, anything else as its text — instead of building a
string and copying it in; keeping output in the interpreter also keeps evaluation
deterministic for tests and lets the CLI order program output around prompts and
errors.

### Runtime notes

- The environment is three `SortedMap[String, Value]`s and a subject: the names
  this frame bound, the names the subject brings, what the code that opened the
  frame had bound, and the value `self` reads. A lookup tries the three tables in
  that order, so it costs at most three map searches at any depth of recursion. A
  bind writes only the frame's own table, which holds one to three names — that is
  why a call inserts its parameters without touching the forty-one the program
  starts with.
- A dot form evaluates its receiver and the values it wrote into one array, then
  keeps that array in an interpreter slot while its block runs; `Prepared` reads
  index into it. A block that wrote nothing of its own leaves the slot alone, so
  the nested blocks of a path write read the array the statement's form installed.
  The slot is saved and restored around the block, so a dot inside a block cannot
  disturb the form that is still reading its values.
- A call's frame is the caller's frame with the parameters bound into its own
  table; only a default expression needs a frame of its own, because it runs in the
  frame built so far. A frame hands its own names to the frames opened inside it as
  their ambient, once per frame, and a block that ends in a binding merges them
  over the subject's table to make the env it returns. Both merges are a handful
  of insertions, and neither happens on a call.
- A call hands `apply` six things — the environment the callee runs in, the
  receiver a dot's fast path supplied, the callee, the argument values, the names
  the call wrote when there are any, and the position — through one record the
  interpreter owns and rewrites, not through a tuple or an enum payload. That
  record is what keeps a tail call allocation-free: a loop that runs a million
  iterations rewrites the same six words.
- A call evaluates its arguments into one array of values, and collects the names
  it wrote beside them only when it wrote one, so an ordinary call allocates the
  values and nothing else. A dot whose arguments are exactly the values the form
  evaluated hands that array on instead of copying it.
- A literal carries the value it denotes, built once while the program is lowered
  rather than on every evaluation, and a map literal is built in one pass over its
  entries rather than one insertion per entry.
- The builtins live in the initial environment, which is built once and never
  extended, and the program is a frame over it with that environment as its
  subject: the frame's `bindings` are that table and its ambient is empty. A dot
  on a value opens a frame that brings the same table, which is what keeps a
  binding from taking over `length` or `map`; an env brings its own. A builtin
  reads its subject as `self` instead of from an argument slot.
- A dot call whose body is one call resolves the callee once and leaves it in the
  call record: a pure builtin runs without opening a frame, and a user method with
  no written values runs in the frame the dot would open, so the body is not
  walked twice.
- `&f = ...` binds a function and `$x = ...` a value; a bare name calls `&f`, and
  reading a name never calls it. A call's callee is a name, so a computed function
  is given one first (`&h = ...; h`). A bare name in tail position is still a tail
  call.
- Vectors are `@immut/vector`: a bitmapped trie with a tail buffer. Reading an
  element costs O(log32 n), `push` is amortised O(1), and `concat` and `slice`
  share untouched structure.
- Maps are `@immut/sorted_map`: insertion and removal copy only the root-to-leaf
  path and share every untouched subtree, and iteration runs in key order. That
  insert is the remaining cost of a call, and the reason a call still allocates:
  dynamic scope has to extend a table with the parameters. An environment never
  iterates in key order, so `@immut/hashmap` was tried for it too; on the call
  workload — two binds and three lookups in a four-entry table — it measured twice
  as slow, because hashing a short name costs more than the two or three
  comparisons a four-entry tree needs.
- A value's text is written straight into the builder, and a string is its own
  text: `Value::display` hands the string back rather than copying it, and
  `map_key_of` takes a string key as it is. A map read by a string key therefore
  builds neither a second string nor a builder, which the map-read benchmark keeps
  in view.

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

`moon test --target all` runs the suite on wasm, wasm-gc, JavaScript and native;
`--release` runs the same tests with optimisations on. `moon info` updates
`pkg.generated.mbti`, so a public API change shows up as a diff.

`bench.mbt` holds eight hot-path benchmarks — the call chain, the higher-order
builtins, zero- and one-argument dot calls, a dot call on a function, a name read,
a map read by a string key and printing — which `moon bench` runs but the test
suite does not.

`moon run cmd/golden` replays `golden/cli.jsonl`, a compact battery of CLI-level
cases: every line is one program with the output (or the error) it must produce,
so a change in parsing, printing or diagnostics shows up as a diff even when the
unit tests still pass. Add a case by appending one line.

### Style

The library follows the standard library's shape, and `moon fmt` decides the
layout:

- one `///|` block per item, with a doc comment on everything `pub`; a `priv` type
  or helper is documented when its name does not say enough.
- a repeated complex type gets a private alias rather than a repeated spelling:
  `BuiltinFn` and `BuiltinEntry` name the builtin tables, and a read-only string
  parameter is a `StringView` (`expect_arguments`'s `name`), so passing a `String`
  does not copy it.
- `guard … else` for the early exit when the rest is the success path, rather than
  a `match` whose only other arm raises: `value_of`, `map_key_of`, `ordered_key`,
  the `expect_*` family and the negation case in `eval_core` all read that way.
- one source for each message. `arity_error` holds the only copy of "expects N
  argument(s), got M", `ordered_key` the only copy of the keyless-env comparison
  error, and `name_or_error` the only copy of "undefined name" — the frame and the
  dot fast paths both report it through it. Every builtin reads its arguments
  through `expect_arguments`, which is also where the number of them is checked.
- a named constant for a number a program can ask for: `MAX_ITEMS` is the one
  limit `make`, `makei` and `range` report.
- `if value is Some(x)` over `match` for a single `Option` check — `moongrep lint`
  rejects the other spelling — and `is_empty()` over `length() == 0`.

`.github/workflows/stable_check.yml` runs on every push to `main`, on every pull
request and on demand, on Ubuntu, macOS and Windows. Each job installs the latest
toolchain, runs `moon update`, then `moon check --deny-warn`, `moon fmt` followed
by `git diff --exit-code` (so any formatting difference fails the build),
`moon test --target all`, `moon test --target all --release`, the golden CLI
battery, and finally every `.frost` script under `examples/` through
`cmd/examples`, which the library tests do not cover.

## License

Apache License 2.0. See [LICENSE](LICENSE).
