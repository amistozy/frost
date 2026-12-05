# Frost

Frost is a small, expression-oriented programming language with dynamic typing,
dynamic scoping and immutable data. It is implemented as a tree-walking
interpreter in [MoonBit](https://www.moonbitlang.com/): a lexer, a
recursive-descent parser, a core IR that merges every call spelling, an
evaluator with a tail-call trampoline, and a standard library built from
MoonBit's persistent vectors and sorted maps.

Four choices shape the language:

- **An immutable environment.** Names live in a persistent map. A binding
  returns a new map and leaves the previous one untouched, so there are no
  binding cells and no assignment.
- **Dynamic typing.** Every value carries its type at runtime: `nil`, `bool`,
  `number`, `string`, `vector`, `map` or `function`. Operations check their
  operands and report errors with source positions.
- **Dynamic scoping.** A function stores no definition environment. Calling one
  extends the **caller's** environment with the parameters, so free names are
  resolved where the function is called.
- **Immutable data.** Vectors and maps are the standard library's persistent
  `@immut/vector` and `@immut/sorted_map`: operations return new values and
  share every untouched part. Map keys are strings, the same as variable names.

## Quick start

The project builds with the MoonBit toolchain. From a checkout:

```text
moon run cmd/main -- examples/tour.frost   # run a script
moon run cmd/main -- -e "1 + 2 * 3"        # evaluate one expression
moon run cmd/main                          # start the REPL
moon test                                  # run the test suite
```

The CLI calls itself `frost`. From a checkout, `moon run cmd/main --` stands in
for the installed command: it runs a file, reads a program from standard input
with `-`, evaluates one expression with `-e` (and prints the result), or starts
the REPL when given no arguments. `--help` and `--version` print and exit.

| Invocation | Runs |
| --- | --- |
| `frost FILE` | the program in `FILE` |
| `frost -` | the program on standard input |
| `frost -e SOURCE` | `SOURCE`, then prints its value |
| `frost` | the interactive REPL |

The REPL evaluates input as soon as it is complete, so a definition or block may
span several lines. Top-level bindings persist between inputs. `:help` lists the
commands, `:clear` (or `:cls`) clears the screen, and `:quit` (or `:q`) leaves.

```text
frost> greet(name) = "Hello, " + name;
frost> greet("Frost")
"Hello, Frost"
frost> [1, 2, 3].map { x -> x * x }
[1, 4, 9]
```

## A first program

```frost
// Vectors and maps are immutable; builtins return new values.
numbers = [1, 2, 3, 4, 5];
println $ numbers.map { x -> x * 2 };          // [2, 4, 6, 8, 10]
println $ numbers.filter { x -> x % 2 == 1 };  // [1, 3, 5]

counts = #{"one": 1, "two": 2};
with_three = counts.set("three", 3);
println $ [counts.get("three"), with_three.get("three")]; // [nil, 3]

fact(n) = if (n <= 1) 1 else n * fact(n - 1);
println(fact(6)); // 720
```

## Language

### Comments, layout and literals

`//` starts a comment that runs to the end of the line. Statements are separated
by `;`; the semicolon may be omitted before a closing `}` and after a statement
that ends in a braced block. Whitespace and newlines are otherwise not
significant, so a program can be written on one line or many.

- Identifiers are ASCII letters, digits and `_`, starting with a letter or `_`.
- Numbers are decimal: `42`, `3.5`, `1e3`, `1.5e-2`. Every number is an IEEE-754
  double, printed without a trailing `.0` when it is integral.
- Strings are double-quoted. The escapes are `\n`, `\t`, `\r`, `\\`, `\"` and
  `\'`; a newline inside a string must be written as `\n`.

### Values

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | The "no value" value: the result of a binding, a block ending in a binding, an `if` without `else`, and builtins such as `println`. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5`, `1e3` | IEEE-754 doubles, printed without a trailing `.0` when integral. |
| `string` | `"hello"`, `"line\nbreak"` | Unicode text; `length` counts code points. |
| `vector` | `[1, 2, 3]` | Persistent indexed sequence; `push`, `concat` and `set` return new vectors and share structure. |
| `map` | `#{"a": 1}` | Persistent sorted map; keys are strings, and a key of another type is converted to its `str` form. |
| `function` | `{ x -> x + 1 }`, `map` | First-class; builtins are values too. |

A map key is its display form, so `1` and `"1"` name the same entry, `m[true]`
is `m["true"]`, and a collection used as a key is its text form. Entries print
in the standard library's string order — shorter strings first, then by code
unit — which is also the order the environment gives names. That order is not
the same as `<` on strings, which is dictionary order:

```frost
println $ #{"b": 2, "a": 1, 1: "one", true: "yes"};
// #{"1": "one", "a": 1, "b": 2, "true": "yes"}
println $ #{"a": 1, "1": "text", 1: "one"};
// #{"1": "one", "a": 1}: the later key overwrites the earlier one
println $ #{"10": 1, "2": 2}.keys;
// ["2", "10"], while "10" < "2" is true
```

### Bindings and blocks

Frost has immutable bindings, not mutable variables. A block is an expression:
it runs its statements in a new scope and evaluates to its last expression, or
to `nil` when the last statement is a binding. `name = value;` binds a name for
the rest of the block.

```frost
x = 1;
{
  x = 2;
  println(x) // 2
};
println(x); // 1: the block had its own x

{ a = 1, b = 2; a + b } // 3: one statement binds both names
{ f(n) = n * 2, n = 3; f(n) } // 6: a definition can join the list
```

- A binding extends the current environment; the surrounding expression keeps
  the old one. Shadowing is local and disappears when the block ends.
- `a = 1, b = 2;` binds several names in one statement, and an element may also
  be a function definition: `f(x) = x * 2, g(y) = y + 1;`. Every right-hand side
  is evaluated in the environment the statement started in, before any of the
  names is bound, so siblings cannot see each other (`x = 1, y = x` reads the
  outer `x`), and a name may not appear twice in one list.
- At the top level a binding extends the interpreter's global environment for
  later statements and later REPL inputs. Inside a block it is local to that
  block. Function definitions are bindings like any other.
- A block that begins with lambda parameters and `->` is a function value, not
  a block to run; see below.
- Expression statements sequence effects: `println("step"); result`.
- There is no assignment operator and no mutable variable.

### Operators

From loosest to tightest:

```text
$    ||    &&    == !=    < <= > >=    + -    * / %    ! - (unary)    call, index
```

- `f $ x` applies `f` to everything on its right. `$` is right associative, so
  `f $ g $ x` is `f(g(x))`, and `f $ 1 + 2` is `f(3)`. When the left side is
  already a call, the argument is appended: `f(a) $ b` is `f(a, b)`.
- `xs[i]` is sugar for `xs.get(i)` and binds tightest, like a call. It works on
  vectors (by index) and maps (by key); a missing index or key is `nil`, and a
  non-collection on the left is a runtime error.
- `+` adds two numbers, concatenates two strings, or appends two vectors.
  `-`, `*`, `/` and `%` require numbers; division by zero is an error.
- `==` and `!=` compare structurally: numbers and strings by value, vectors and
  maps by contents, functions by identity. Values of different types are not
  equal, and `==` across types is never an error.
- `<`, `<=`, `>`, `>=` compare two numbers or two strings; strings compare in
  dictionary order.
- `&&` and `||` short-circuit and return one of their operands, not a coerced
  boolean: `nil || 5` is `5` and `0 && 5` is `5`.
- `!` negates truthiness; unary `-` negates a number.

```frost
f(x) = x;
println(f $ 1 + 2);   // 3: f(3)
println(nil || 5);    // 5
println(0 && 5);      // 5: 0 is truthy
println([1, 2][0]);   // 1
```

### Functions

`f(a, b) = expr;` defines a named function; `{ x, y -> expr }` is an anonymous
one. Functions are values, so they can be passed to `map`, `filter` and `fold`.

```frost
add(a, b) = a + b;
double = { x -> x * 2 };
println(add(1, 2)); // 3
println(double(21)); // 42
println(add);        // <function add(2)>
```

Parameters may carry defaults, and calls may name their arguments:

```frost
greet(name, greeting = "Hello") = greeting + ", " + name;
println(greet("Frost"));                          // Hello, Frost
println $ greet(greeting = "Hi", name = "Frost"); // Hi, Frost
```

- Named arguments bind first, under their own names, even when no parameter has
  that name, so a dynamically scoped body can still read them.
- The remaining parameters then take the positional arguments in order, fall
  back to their default, or become `nil`. Extra positional arguments are
  ignored by user-defined functions, so their calls never fail on arity
  (builtins check their own).
- Defaults are evaluated at call time, left to right, in the environment built
  so far, so `f(a, b = a + 1)` works. They need not be trailing: `f(a = 1, b)`
  is fine, with a positional argument still filling `a` first.

A function stores no definition environment; a call extends the **caller's**
environment with the parameters. Free names therefore resolve at the call site:

```frost
x = "global";
who() = x;
with_local() = {
  x = "local";
  who()
};
println(who());        // global
println(with_local()); // local
```

The flip side is that a function returned from a call cannot see the caller's
locals later, because the call is over:

```frost
make_adder = { x -> { y -> x + y } };
make_adder(2)(3) // runtime error: undefined variable `x`
```

Calling the inner function before returning works, because the inner call
extends the outer call's environment, which still binds `x`:

```frost
add = { x -> ({ y -> x + y })(3) };
println(add(2)); // 5
```

Top-level functions can recurse because a call can reach the global binding of
its name. A block-local `{ f(n) = ...; f(...) }` recurses too, as long as the
call happens inside the block where the definition is visible.

A call in **tail position** does not grow the host stack: the last expression of
a block, the chosen branch of an `if`, and the operand that `&&` or `||`
returns are all in tail position, and the evaluator loops instead of recursing.
That makes the usual recursive loop run in constant space:

```frost
sum(n, acc = 0) = if (n == 0) acc else sum(n - 1, acc + n);
println(sum(100000)); // 5000050000
```

Non-tail recursion, such as `fib(n) = fib(n - 1) + fib(n - 2)`, still uses host
stack proportional to its depth.

### Calls and lambdas

There are three spellings of a call, and they all mean the same thing:

| Spelling | Meaning |
| --- | --- |
| `f(a, b = 2)` | call `f` with a positional and a named argument |
| `f $ x` | apply `f` to the rest of the expression |
| `x.f(a)` | call `f` with `x` as its first argument |

The method form is plain UFCS: `value.name(arguments)` is
`name(value, arguments)`, and the name is looked up like any other variable at
the call site, so builtins and user functions both work. A method call with no
arguments drops the parentheses: `xs.rev` and `"a".upper` are calls, not
fields. Calls chain left to right, so `[1, 2].concat([3]).rev` is
`rev(concat([1, 2], [3]))`.

```frost
println $ [1, 2, 3].map { x -> x * 2 }; // [2, 4, 6]
println("abc".upper);                  // ABC
println([1, 2].length);                // 2
add(a, b) = a + b;
println(1.add(2));                     // 3
```

A braced block in direct argument position becomes a zero-argument lambda, a
trailing lambda is appended to the argument list, and several may follow:

```frost
apply0(thunk) = thunk();
println(apply0({ 41 + 1 })); // 42: the block becomes a lambda

pair(f, g) = [f(), g()];
println(pair { 1 } { 2 }); // [1, 2]

both(f, g) = [f(1), g(2)];
println $ both { x -> x + 1 } { y -> y * 10 }; // [2, 20]
```

- `{ x, y -> body }` is a lambda value anywhere it appears, not a block to run.
- Only a direct block argument is converted. `x = { ... }; f(x)` evaluates the
  block and passes its value.
- `f(args) { ... }` appends each trailing lambda in order; `f { ... }` is the
  no-parentheses form when the trailing lambdas are the only arguments.
- Put `;` after a call when a block statement follows it instead of a trailing
  lambda.

### Control flow

`if` is an expression, and a missing `else` yields `nil`:

```frost
classify(n) = if (n < 0) "negative" else if (n == 0) "zero" else "positive";
println $ [classify(-1), classify(0), classify(1)];
// ["negative", "zero", "positive"]
println(if (false) "yes"); // nil
```

Loops are written as recursive functions, with the loop's call in tail
position. The accumulator form runs in constant stack space; the non-tail
`sum_to(n) = if (n <= 0) 0 else n + sum_to(n - 1)` grows with `n`.

```frost
sum_to(n, acc = 0) = if (n == 0) acc else sum_to(n - 1, acc + n);
println(sum_to(10)); // 55
```

### Strings, vectors and maps

```frost
println("你好".length);                  // 2: code points
println("你好世界".substring(1, 3));     // 好世
println $"a,b,c".split(",").join("-");   // a-b-c
println $ ["aBc".upper, "  hi  ".trim];  // ["ABC", "hi"]

xs = [1, 2, 3];
println(xs[1]);             // 2: sugar for xs.get(1)
println([0].concat(xs));    // [0, 1, 2, 3]
println(xs.rev);            // [3, 2, 1]
println(xs.contains(2));    // true

m = #{"a": 1};
n = m.set("b", 2);
println $ [m.get("b"), n.get("b")]; // [nil, 2]
println $ [n.keys, n.values];       // [["a", "b"], [1, 2]]
```

`get` is forgiving — a missing index or key is `nil` — while `slice`, a vector
`set` and `substring` check their bounds and report an error. `take` and `drop`
clip to the length of the vector.

### Builtins

Builtins are ordinary function values, so the first argument can move to the
front as a receiver: `xs.push(4)`, `m.set("k", 1)`, `"a".upper`. The tables
below list the plain function forms.

#### Output, types and errors

| Builtin | Arity | Description |
| --- | --- | --- |
| `print(v)` | 1 | Write the display form of `v` (strings unquoted), without a newline. |
| `println(v?)` | 0–1 | Like `print`, then a newline. |
| `str(v)` | 1 | Display form as a string. |
| `repr(v)` | 1 | Unambiguous form as a string (strings quoted). |
| `type(v)` | 1 | Type name. |
| `assert(cond, message)` | 2 | Raise a runtime error when `cond` is falsy. |
| `error(message)` | 1 | Raise a runtime error with the display form of `message`. |

#### Vectors

| Builtin | Arity | Description |
| --- | --- | --- |
| `length(xs)`, `is_empty(xs)` | 1 | Number of elements; whether there are none. |
| `get(xs, i)` | 2 | Element at `i`, or `nil` when missing. `xs[i]` is sugar for it. |
| `push(xs, x)` | 2 | Vector with `x` appended. |
| `pop(xs)`, `peek(xs)` | 1 | Vector without its last element / its last element; `nil` when empty. |
| `concat(a, b)` | 2 | Concatenate two vectors (also `a + b`). |
| `slice(xs, start, end)` | 3 | Elements `[start, end)`; out of range is an error. |
| `take(xs, n)`, `drop(xs, n)` | 2 | First `n` / all but the first `n` elements, clipped to the vector. |
| `rev(xs)` | 1 | Reverse a vector. |
| `make(n, x)`, `makei(n, f)`, `singleton(x)` | 1–2 | `n` copies of `x`, elements from `f(index)`, or a one-element vector. |
| `map(xs, f)`, `filter(xs, f)` | 2 | Apply `f` to each element / keep the elements where `f` is truthy. |
| `fold(xs, init, f)` | 3 | Left fold with `f(acc, item)`. |
| `range(start, end)` | 2 | Integer vector from `start` up to `end`, exclusive. |
| `contains(xs, x)` | 2 | Whether the vector has an element equal to `x`. |
| `set(xs, i, x)` | 3 | New vector with index `i` replaced; out of range is an error. |

#### Maps

| Builtin | Arity | Description |
| --- | --- | --- |
| `length(m)`, `is_empty(m)` | 1 | Number of entries; whether there are none. |
| `get(m, k)` | 2 | Value for key `k`, or `nil` when missing. `m[k]` is sugar for it. |
| `set(m, k, v)` | 3 | New map with `k` bound to `v`. |
| `remove(m, k)` | 2 | New map without `k`. |
| `contains(m, k)` | 2 | Whether the map has key `k`. |
| `keys(m)`, `values(m)` | 1 | Keys as strings / values, in key order. |
| `fold(m, init, f)` | 3 | Left fold with `f(acc, key, value)`. |

#### Strings

| Builtin | Arity | Description |
| --- | --- | --- |
| `length(s)`, `is_empty(s)` | 1 | Length in code points; whether it is empty. |
| `contains(s, needle)` | 2 | Whether `s` contains `needle`. |
| `split(s, sep)` | 2 | Split on a non-empty separator. |
| `join(xs, sep)` | 2 | Join a vector of strings with `sep`. |
| `trim(s)`, `upper(s)`, `lower(s)` | 1 | Strip surrounding whitespace / change case. |
| `substring(s, start, end)` | 3 | Code-point slice `[start, end)`; out of range is an error. |
| `starts_with(s, p)`, `ends_with(s, p)` | 2 | Prefix / suffix test. |
| `parse_number(s)` | 1 | Parse a number, ignoring surrounding whitespace; `nil` on failure. |

#### Numbers

| Builtin | Arity | Description |
| --- | --- | --- |
| `abs(n)` | 1 | Absolute value. |
| `min(a, b)`, `max(a, b)` | 2 | Smaller / larger of two numbers. |

### Errors

A syntax or runtime error carries a `Position` — a line and a column. The
position points at the token that names the failure: the undefined variable, the
operator whose operands do not fit, the missing method. The CLI prints the
message, the source line and a caret under that column to standard error, and
exits with status 1:

```text
frost: runtime error: line 1: undefined variable `nope`
  1 | nope + 1
    | ^
frost: syntax error: line 1, column 5: expected an expression, found `;`
  1 | x = ;
    |     ^
```

A binary operator error points at the operator, and a missing method points at
the method name rather than at the receiver. Tabs before the caret are copied
into the caret line, so the two lines advance alike in a terminal.

`FrostError` has three variants: `SyntaxError(Position, String)`,
`RuntimeError(Position, String)` and `IncompleteInput(String)`. `message` is the
one-line summary, and `render(source)` appends the quoted line and caret. The
REPL uses `IncompleteInput` to keep reading a multi-line program; an unfinished
input has no line to point at yet, so it renders as the message alone.

## Implementation

### Pipeline

Frost parses a program into a syntax tree, lowers that tree into a small core
IR, and walks the IR.

`parse_program` builds the syntax tree. It keeps `f(a)`, `f $ x` and `x.f(a)` as
three nodes, because the parser has to tell the first apart from `f(a) = expr`
before it knows whether it is reading a definition. `lower_program` turns that
tree into the core IR, where all three spellings are one `CCall` whose callee is
either an expression to evaluate or a method name to look up in the caller's
environment. `Interpreter` then evaluates the IR.

Merging the call forms once, at lowering time, keeps the evaluator's call path
single: an expression has one call case, and the tail-call trampoline only ever
applies a value to already-evaluated arguments, so it does not care how the call
was written.

### Files

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer: tokens, positions, string escapes, comments. |
| `ast.mbt` | Syntax tree, including the three call spellings. |
| `parser.mbt` | Recursive-descent parser for the precedence ladder above. |
| `lower.mbt` | Lowers the syntax tree to the core IR: every call becomes one `CCall`. |
| `ir.mbt` | Core IR: one call node for every spelling; the callee is an expression or a method name. |
| `position.mbt` | Where a diagnostic points: line and column. |
| `value.mbt` | Runtime values, display/repr for every kind, the map-key conversion, structural equality, `Show`/`Eq` impls. |
| `env.mbt` | Immutable persistent environment map: bind, lookup, bulk construction. |
| `eval.mbt` | Evaluator for the core IR, function application, operators, the trampoline. |
| `builtins.mbt` | Builtin functions and the builtin table. |
| `error.mbt` | `FrostError`, messages and source snippets. |
| `cmd/main/main.mbt` | CLI: script, `-e`, standard input and REPL modes. |

### Public API

The library exposes `Interpreter`, `Value`, `Position` and `FrostError`.

```moonbit nocheck
let interpreter = @frost.Interpreter::new()
let value = interpreter.eval("x = 1; x + 1")
println(value.repr())        // 2
println(interpreter.take_output())
```

`Value` implements the standard `Show` and `Eq` traits: interpolating a value
renders it the way `str` does, and `==` is Frost's structural equality.
`FrostError` implements `Show` with `message`; a host that holds the source calls
`render(source)` for the line and caret, and reads `Position::line` and
`Position::column` when it wants to place the message itself.

`Interpreter` owns the global environment, a function-identity counter and an
output buffer. Top-level bindings replace the global environment with an
extended immutable map; they never mutate an existing environment. `print` and
`println` append to the output buffer instead of writing to the process, which
keeps evaluation deterministic for tests and lets the CLI order program output
around prompts and errors.

### Runtime notes

- The environment is a `SortedMap[String, Value]`; a variable name is a string,
  so a lookup allocates nothing.
- Vectors are `@immut/vector`: a bitmapped trie with a tail buffer. Reading an
  element costs O(log32 n), `push` is amortised O(1), and `concat` and `slice`
  share untouched structure.
- Maps are `@immut/sorted_map`: insertion and removal copy only the
  root-to-leaf path and share every untouched subtree, and iteration runs in
  key order.
- The whitebox tests insert, look up and remove 1000 keys, check that iteration
  is ordered, and check that binding into a map leaves the receiver unchanged.

## Development

```text
moon check --deny-warn
moon test
moon fmt
moon info
```

`moon test --target all` runs the suite on wasm, wasm-gc, JavaScript and native;
`--release` runs the same tests with optimisations on. `moon info` updates
`pkg.generated.mbti`, so a public API change shows up as a diff.

`.github/workflows/stable_check.yml` runs on every push to `main`, on every pull
request and on demand, on Ubuntu, macOS and Windows. Each job installs the latest
toolchain, runs `moon update`, then `moon check --deny-warn`, `moon fmt`
followed by `git diff --exit-code` (so any formatting difference fails the
build), `moon test --target all`, `moon test --target all --release`, and
finally the tour script through the CLI, which the library tests do not cover.

## License

Apache License 2.0. See [LICENSE](LICENSE).
