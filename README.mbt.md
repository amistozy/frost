# Frost

Frost is a small, expression-oriented programming language and tree-walking
interpreter written in [MoonBit](https://www.moonbitlang.com/). It is built
around four deliberate design choices:

- **An immutable environment map.** The environment is a persistent map from
  names to values. A block evaluates its statements in a map extended by its
  `name = value;` bindings and leaves the previous map untouched; there are no
  binding cells and no assignment.
- **Dynamic typing.** Every value carries its type at runtime: `nil`, `bool`,
  `number`, `string`, `vector`, `map` or `function`. Operations check operand
  types and report errors with source positions.
- **Dynamic scoping.** A function does not capture its definition environment.
  Calling one extends the **caller's** environment with the parameters, so free
  names are resolved at the call site.
- **Immutable bindings and data.** Vectors are the standard library's
  persistent vector (`@immut/vector`); maps are its persistent sorted map
  (`@immut/sorted_map`), keyed by strings, just like the environment. `cons`,
  `append`, `put` and `remove` return new values and share untouched
  structure. There is no variable assignment; every binding is immutable.

## Quick start

```text
moon run cmd/main -- examples/tour.frost    # run a script
moon run cmd/main -- -e "1 + 2 * 3"         # evaluate an expression
moon run cmd/main                            # start the REPL
moon test                                    # run the test suite
```

The REPL keeps top level bindings between inputs, accepts multi-line programs,
and supports `:help`, `:clear` (or `:cls`) and `:quit`.

```text
frost> greet(name) = "Hello, " + name;
frost> greet("Frost")
"Hello, Frost"
frost> map([1, 2, 3]) { x -> x * x }
[1, 4, 9]
```

## A first program

```frost
// Vectors and maps are immutable; builtins return new values.
numbers = [1, 2, 3, 4, 5];
println(map(numbers) { x -> x * 2 });
println(filter(numbers) { x -> x % 2 == 1 });

counts = #{"one": 1, "two": 2};
with_three = set(counts, "three", 3);
println([get(counts, "three"), get(with_three, "three")]); // [nil, 3]

fact(n) = {
  if (n <= 1) 1 else n * fact(n - 1)
};
println(fact(6)); // 720
```

## Language guide

### Comments and layout

`//` starts a line comment. Top-level statements and statements in a block are
separated by `;`; the semicolon before `}` and after a statement that ends in a
block may be omitted. A block is an expression: it creates a new scope and
evaluates to its last expression (or `nil` when the last statement is a binding).
A block that starts with `params ->` is a lambda instead. `name = value;` binds
in the current block. Whitespace and newlines are not otherwise significant.

### Values

| Type | Examples | Notes |
| --- | --- | --- |
| `nil` | `nil` | The "no value" value; returned by top-level bindings, a block ending in a binding, an `if` without `else`, and builtins such as `println`. |
| `bool` | `true`, `false` | Only `false` and `nil` are falsy. |
| `number` | `42`, `3.5`, `1e3` | All numbers are IEEE-754 doubles, printed without a trailing `.0` when integral. |
| `string` | `"hello"`, `"line\nbreak"` | Escapes: `\n`, `\t`, `\r`, `\\`, `\"`, `\'`. |
| `vector` | `[1, 2, 3]` | Persistent indexed sequence; `xs[i]` reads one element, `cons` and `append` return new vectors. |
| `map` | `#{"a": 1}` | Persistent ordered map; keys are strings, and a key of another type is converted to its `str` form. |
| `function` | `{ x -> x + 1 }`, `map` | First-class; builtins are function values too. |

Vectors and maps print deterministically. A map key is its `str` form, so `1`
and `"1"` name one entry and `m[true]` is `m["true"]`. Entries print in the
standard library's string order — shorter strings first, then by code unit,
which is also the environment's order for names — so `"2"` sorts before `"10"`
even though `"10" < "2"`:

```frost
println(#{"b": 2, "a": 1, 1: "one", true: "yes"});
// prints: #{"1": "one", "a": 1, "b": 2, "true": "yes"}
println(keys(#{"10": 1, "2": 2}));
// prints: ["2", "10"]
```

### Operators

From loosest to tightest:

```text
$    ||    &&    == !=    < <= > >=    + -    * / %    ! - (unary)    call, index
```

- `f $ x` applies `f` to everything on its right. `$` binds loosest and is right
  associative, so `f $ g $ x` is `f(g(x))` and `f $ 1 + 2` is `f(3)`. When the
  left side is already a call, the argument is appended: `f(a) $ b` is
  `f(a, b)`.
- `xs[i]` is sugar for `get(xs, i)` and binds tightest, like a call. It works on
  vectors (by index) and maps (by key); a missing index or key is `nil`, just
  like `get`, and a non-collection on the left is a runtime error.
- `+` adds two numbers, concatenates two strings, or appends two vectors.
- `-`, `*`, `/` and `%` require numbers. Division by zero is an error.
- `==` and `!=` compare structurally: vectors and maps compare by value, functions
  by identity.
- `<`, `<=`, `>`, `>=` compare two numbers or two strings.
- `&&` and `||` short-circuit and return one of their operands, not a coerced
  boolean: `nil || 5` is `5`, `0 && 5` is `5`.
- `!` negates truthiness; unary `-` negates a number.

### Bindings and blocks

Frost has immutable bindings, not mutable variables. A block creates a scope;
`name = value;` binds a name for the rest of that block, and one statement can
bind several names at once: `a = 1, b = 2;`. An element may also be a function
definition: `f(x) = x * 2, n = 3;`.

```frost
x = 1;
{
  x = 2;
  println(x) // 2
};
println(x);  // 1: the block had its own x

{ x = 1; y = 2; x + y } // 3: the block's value is its last expression
{ a = 1, b = 2; a + b } // 3: one statement binds both names
{ f(x) = x * 2, n = 3; f(n) } // 6: a definition can join the list
```

- The environment is an immutable persistent map. A binding returns a new map;
  it never modifies the environment used by the surrounding expression.
- A block is an expression. Its statements run in a new environment, and the
  value of its last expression is the value of the block. A block ending in a
  binding (or an empty block) evaluates to `nil`. A block starting with lambda
  parameters and `->` is a function value instead; see below.
- `name = value;` extends the current block's environment for the following
  statements. The binding is not visible outside the block.
- `a = 1, b = 2;` binds several names in one statement, and an element may also
  be a function definition: `f(x) = x * 2, g(y) = y + 1;`. Every right-hand
  side is evaluated in the environment the statement started in, before any of
  the names is bound, so a name in the list is not visible to the other
  right-hand sides; it means what `let a = 1 and b = 2 in ...` means in OCaml.
  A name may not appear twice in one list.
- At the top level, `name = value;` adds a binding to the interpreter's global
  environment for later top-level items and later REPL inputs. `f(a) = expr;`
  defines a named function; it is a binding like any other, so a definition
  inside a block is local to that block, and either form may sit in a binding
  list.
- `{ x, y -> expr }` is a lambda value; see the trailing-lambda section.
- Shadowing is allowed and always local. There is no assignment operator.
- Function bodies are expressions, usually blocks. Local bindings are ordinary
  `name = value;` statements in the function's block.
- Expression statements sequence effects inside a block:
  `println("step"); result`.

```frost
x = 10;
{ x = 1, y = x; y } // 10: `y = x` uses the outer `x`, not its sibling
```

### Functions and dynamic scoping

```frost
add(a, b) = a + b;
double = { x -> x * 2 };
println(add(1, 2));       // 3
println(double(21));      // 42
println(add);             // <function add(2)>
```

Functions are values, so they can be passed to `map`, `filter` and `reduce`.
Parameters may carry defaults and calls may name their arguments:

```frost
greet(name, greeting = "Hello") = greeting + ", " + name;
println(greet("Frost"));                       // "Hello, Frost"
println(greet(greeting = "Hi", name = "Frost")); // "Hi, Frost"
println(greet("Frost", greeting = "Hi"));      // "Hi, Frost"
```

Named arguments bind first: each one extends the call environment under its own
name, even when no parameter has that name, so a dynamically scoped body can
still read it. The remaining parameters then take the positional arguments in
order, fall back to their default, or become `nil`; extra positional arguments
are ignored, so a call never fails on arity. A default is evaluated at call
time, left to right, in the environment built so far, so it may refer to
earlier parameters (`f(a, b = a + 1)`), and defaults need not be trailing:
`f(a = 1, b)` is fine, with a positional argument still filling `a` first.
Applying a function evaluates its body expression (usually a block) and returns
that value. There is no definition environment stored in a closure. Instead, a
call extends the **caller's** environment with the parameters, so free names
resolve at the call site:

```frost
x = "global";
who() = x;
with_local() = {
  x = "local";
  who()
};
println(who());        // "global"
println(with_local()); // "local"
```

This is dynamic scoping. It also means a function returned from a call cannot see
the caller's locals later; only the environment at the time of the call is
available:

```frost
make_adder = { x -> { y -> x + y } };
add2 = make_adder(2);
add2(3)   // runtime error: undefined variable `x`
```

Calling the inner function immediately works because the inner call extends the
outer call's environment, which still binds `x`:

```frost
add = { x -> ({ y -> x + y })(3) };
add(2) // 5
```

Top level functions can recurse because calls can reach the global binding of
their name. A block-local `{ f(n) = ...; f(...) }` also recurses as long as the
call happens inside the block, where the definition is visible.

A call in **tail position** does not grow the stack: the last expression of a
block, the chosen branch of an `if`, and the operand that `&&` or `||` returns
are all evaluated in tail position, and `apply` loops instead of recursing. So
the usual way to write a loop works on any size of input:

```frost
sum(n, acc = 0) = if (n == 0) acc else sum(n - 1, acc + n);
println(sum(100000)); // 5000050000
```

Deep *non-tail* recursion (for example `fib(n) = fib(n - 1) + fib(n - 2)`) still
uses host stack proportional to its depth, which on the wasm backend is a few
hundred frames.

### Trailing lambdas and block arguments

A block with `->` parameters is a lambda value, anywhere it appears:

```frost
inc = { x -> x + 1 };
inc(2); // 3

add = { x, y -> x + y };
add(2, 3); // 5

thunk = { -> 41 + 1 };
thunk(); // 42
```

A plain block used directly as a call argument becomes a zero-argument lambda:

```frost
apply0(thunk) = thunk();
apply0({ 41 + 1 }); // 42
```

Calls accept any number of trailing lambdas:

```frost
pair(f, g) = [f(), g()];
pair { 1 } { 2 }; // [1, 2]

both(f, g) = [f(1), g(2)];
both { x -> x + 1 } { y -> y * 10 }; // [2, 20]
```

Parameterized trailing lambdas work with the higher-order builtins:

```frost
map([1, 2, 3]) { x -> x * 2 };          // [2, 4, 6]
filter([1, 2, 3, 4]) { x -> x % 2 == 0 }; // [2, 4]
fold([1, 2, 3], 0) { acc, x -> acc + x }; // 6
```

- `{ x, y -> body }` is an ordinary lambda value; it is not executed as a block.
- A plain `{ ... }` is still an ordinary block expression. In direct argument
  position, including a trailing block, it becomes a zero-argument lambda.
- `f(args) { ... }` appends each trailing lambda to the argument list in order.
  Repeat blocks for multiple trailing lambdas: `f(a) { 1 } { 2 }`.
- `f { ... }` is the no-parentheses form when the trailing lambdas are the only
  arguments.
- Only direct block arguments are converted. `x = { ... }; f(x)` first evaluates
  the block and passes its value.
- Use `;` when a block statement should follow a call instead of being a trailing
  lambda.

### Method calls (UFCS)

`value.name(arguments)` calls `name` with the receiver as its first argument, so
it means exactly `name(value, arguments)`. The name is looked up like any other
variable at the call site, so builtins and user functions both work this way:

```frost
println([1, 2, 3].map { x -> x * 2 }); // [2, 4, 6]
println("abc".upper());               // "ABC"
println([1, 2].length);               // 2: no parentheses needed
add(a, b) = a + b;
println(1.add(2));                    // 3
```

Calls chain left to right, so `[1, 2].concat([3]).rev()` is
`rev(concat([1, 2], [3]))`. A method name that is not bound is a runtime
error (`undefined method `nope``), and `value.name` may not take `=` on the left
of a definition: `f(a) = expr` still needs a plain name.

### Control flow

`if` is an expression; a missing `else` yields `nil`.

```frost
label = if (n < 0) "negative" else if (n == 0) "zero" else "positive";
```

Loops are written as recursive functions, with the loop's call in tail
position:

```frost
sum_to(n, acc = 0) = if (n == 0) acc else sum_to(n - 1, acc + n);
println(sum_to(10)); // 55
```

The non-tail version `sum_to(n) = if (n <= 0) 0 else n + sum_to(n - 1)` gives
the same answers but its stack grows with `n`; the accumulator form above runs
in constant stack space.

### Strings and collections

```frost
println(length("你好"));                 // 2 (Unicode code points)
println(substring("你好世界", 1, 3));    // "好世"
println(join(split("a,b,c", ","), "-")); // "a-b-c"
println([upper("aBc"), trim("  hi  ")]); // ["ABC", "hi"]

xs = [1, 2, 3];
println(xs[1]);             // 2: sugar for get(xs, 1)
println(get(xs, 0));        // 1
println(concat([0], xs));   // [0, 1, 2, 3]
println(rev(xs));           // [3, 2, 1]
println(contains(xs, 2));   // true

m = #{"a": 1};
n = set(m, "b", 2);
println([get(m, "b"), get(n, "b")]); // [nil, 2]
println([keys(n), values(n)]);       // [["a", "b"], [1, 2]]
```

### Builtins

| Builtin | Arity | Description |
| --- | --- | --- |
| `print(v)` | 1 | Write the display form of `v` (strings unquoted). |
| `println(v?)` | 0–1 | Like `print`, then a newline. |
| `str(v)` | 1 | Display form as a string. |
| `repr(v)` | 1 | Unambiguous form as a string (strings quoted). |
| `type(v)` | 1 | Type name. |
| `length(v)` | 1 | Length of a string (code points), vector or map. |
| `is_empty(v)` | 1 | Whether a string, vector or map is empty. |
| `get(xs, i)` / `get(m, k)` | 2 | Element or value, `nil` when missing. `xs[i]` is sugar for `get`. |
| `push(xs, x)` | 2 | Vector with `x` appended. |
| `pop(xs)` / `peek(xs)` | 1 | Vector without its last element / its last element; `nil` when empty. |
| `concat(a, b)` | 2 | Concatenate two vectors (also `a + b`). |
| `slice(xs, start, end)` | 3 | Elements `[start, end)`. |
| `take(xs, n)` / `drop(xs, n)` | 2 | First `n` / all but the first `n` elements. |
| `rev(xs)` | 1 | Reverse a vector. |
| `make(n, x)` / `makei(n, f)` / `singleton(x)` | 1–2 | Build a vector of `n` copies, from an index function, or one element. |
| `map(xs, f)` | 2 | Apply `f` to each element. |
| `filter(xs, f)` | 2 | Keep elements where `f` is truthy. |
| `fold(xs, init, f)` | 3 | Left fold with `f(acc, item)`; on a map `f(acc, key, value)`. |
| `range(start, end)` | 2 | Integer vector from `start` up to `end` (exclusive). |
| `contains(coll, x)` | 2 | Element in a vector, key in a map, or substring in a string. |
| `set(xs, i, x)` / `set(m, k, v)` | 3 | New vector with `i` replaced / new map with `k` bound to `v`. |
| `remove(m, k)` | 2 | New map without `k`. |
| `keys(m)`, `values(m)` | 1 | Elements in key order. |
| `split(s, sep)` | 2 | Split a string. |
| `join(xs, sep)` | 2 | Join a vector of strings. |
| `trim(s)`, `upper(s)`, `lower(s)` | 1 | String transformations. |
| `substring(s, start, end)` | 3 | Character-indexed slice. |
| `starts_with(s, p)`, `ends_with(s, p)` | 2 | Prefix / suffix test. |
| `parse_number(s)` | 1 | Parse a number, or `nil` on failure. |
| `abs(n)`, `min(a, b)`, `max(a, b)` | 1/2 | Numeric helpers. |
| `assert(cond, message)` | 2 | Raise a runtime error when `cond` is falsy. |
| `error(message)` | 1 | Raise a runtime error. |

### Errors

Syntax errors and runtime errors carry a `Position`: a line and a column. The
column is the token that names the failure — the variable that is undefined, the
operator whose operands do not fit, the method that is missing — so the CLI can
print the message, the source line, and a caret under that column:

```text
frost: runtime error: line 2: undefined variable `nope`
  2 | nope + 1
    | ^
frost: syntax error: line 1, column 5: expected an expression, found `;`
  1 | x = ;
    |     ^
```

A binary operator error points at the operator, and `undefined method` points at
the method name rather than at the receiver. Tabs before the caret are copied
into the caret line, so the two lines advance alike in a terminal.

`FrostError` has three variants: `SyntaxError(Position, String)`,
`RuntimeError(Position, String)` and `IncompleteInput(String)`. `message` returns
the one line summary above, and `render(source)` adds the quoted line. The REPL
uses `IncompleteInput` to keep reading a multi-line program instead of reporting
an error; an unfinished input has no line to point at yet, so it renders as the
message alone.

## Implementation

Frost parses a program into a syntax tree, lowers that tree into a small core
IR, and walks the IR. The library package is:

| File | Purpose |
| --- | --- |
| `token.mbt` | Lexer: tokens, positions, string escapes, comments. |
| `ast.mbt` | Syntax tree with source lines, including the three call spellings. |
| `parser.mbt` | Recursive-descent parser with the precedence ladder above. |
| `lower.mbt` | Lowers the syntax tree to the core IR: every call becomes one `CCall`. |
| `ir.mbt` | Core IR: one call node for every spelling; the callee is an expression or a method name. |
| `position.mbt` | Where a diagnostic points: line, column, and the quoted source line a caret goes under. |
| `value.mbt` | Runtime values, display/repr for every kind including vectors and maps, the map-key conversion, structural equality, `Show`/`Eq` impls. |
| `env.mbt` | Immutable persistent environment map: bind and lookup. |
| `eval.mbt` | Evaluator for the core IR, function application, operators. |
| `builtins.mbt` | Builtin functions. |
| `error.mbt` | `FrostError` and diagnostic helpers. |
| `cmd/main/main.mbt` | CLI: script, `-e`, stdin and REPL modes. |

A program runs in three stages. `parse_program` builds the syntax tree, which
keeps `f(a)`, `f $ x` and `x.f(a)` as three nodes: the parser has to tell the
first apart from `f(a) = expr` before it knows whether it is reading a
definition. `lower_program` turns that tree into the core IR, where all three
spellings are one `CCall` whose callee is either an expression to evaluate or a
method name to look up in the caller's environment. `Interpreter` then evaluates
the IR. Merging the call forms once, at lowering time, is what makes the
evaluator's call path single: an expression has one call case, and the
tail-call trampoline only ever applies a value to already-evaluated arguments,
so it does not care how the call was written.

The public API is small:

```moonbit nocheck
let interpreter = @frost.Interpreter::new()
let value = interpreter.eval("x = 1; x + 1")
println(value.repr())        // 2
println(interpreter.take_output())
```

`Value` implements the standard `Show` and `Eq` traits: interpolating a value
renders it the way `str` does, and `==` is Frost's structural equality (vectors
and maps by value, functions by identity). `FrostError` implements `Show` with
`message`, the one line summary; a host that holds the source calls
`render(source)` to get that line followed by the quoted source line and the
caret, and reads the position back through `Position::line` and
`Position::column` when it wants to place the message itself.

`Interpreter` owns the current global environment, a function-identity counter
and an output buffer. Top level bindings replace the global environment with an
extended immutable map; they never mutate an existing environment. `print` and
`println` append to the output buffer instead of writing to the process directly,
which keeps evaluation deterministic for tests and lets the CLI place program
output correctly around prompts and errors.

Maps are `@immut/sorted_map.SortedMap[String, Value]` values: insertion and
removal copy only the root-to-leaf path and share every untouched subtree, and
iteration runs in key order. Keys are strings, the same as variable names: a
key of another type is rendered the way `str` renders it, so `1` and `"1"`
name one entry, `m[true]` is `m["true"]`, and entries print in the standard
library's string order — shorter strings first, then code unit — rather than
by a synthesized cross-type rank. The environment uses the same
`SortedMap[String, Value]`, so looking a variable up allocates nothing, and
the builtins are the map's own methods, so `set`, `get`, `remove` and `keys`
need no layer of their own. The whitebox tests insert, look up and remove 1000
keys, check that iteration is ordered, and check that binding into a map leaves
the receiver unchanged.

## Development

```text
moon check --deny-warn
moon test
moon fmt
moon info
```

`.github/workflows/stable_check.yml` runs on every push to `main`, on every pull
request and on demand, on Ubuntu, macOS and Windows. Each job installs the latest
toolchain, fetches the package registry, then runs `moon check --deny-warn`,
`moon fmt` followed by `git diff --exit-code` (so any formatting difference
fails the build), `moon test --target all`, `moon test --target all --release`,
and finally the tour script through the CLI, which the library tests do not
cover.
