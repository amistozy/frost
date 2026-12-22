# Frost Language Specification

Status: draft, version 0.1.

This document is the normative description of Frost's language semantics. The
implementation in MoonBit, the examples and the prose in `README.mbt.md` are
non-normative where they differ from this specification. The executable
conformance suite is `spec_test.mbt`.

The key words MUST, MUST NOT, SHOULD and MAY are to be interpreted as described
in RFC 2119.

## 1. Conformance

A conforming implementation MUST:

- accept the syntax and evaluate the program forms described here, including
  UCS conditionals, patterns and nested splits;
- preserve immutability of values and persistent collections;
- follow the evaluation orders and frame rules in sections 4, 6, 7 and 8;
- report syntax, runtime and incomplete-input failures through the public error
  model in section 10.

A conforming implementation MAY choose its internal representation, evaluation
strategy and resource limits, provided observable results and errors follow this
specification. The conformance tests in `spec_test.mbt` are grouped by section
number using test names beginning with `spec`.

## 2. Lexical Structure

### 2.1 Source text and statements

- `//` starts a line comment that ends at the next newline or end of input.
- Spaces, tabs, carriage returns and newlines are whitespace. A newline is not a
  statement separator; it separates tokens only.
- Statements are separated by `;`. The separator MAY be omitted immediately
  before `}` and at the end of the program. Two statements with neither `;` nor
  a closing `}` between them are a syntax error.
- An empty program is valid and evaluates to an empty environment in a host
  evaluation context.

### 2.2 Literals

- Numbers are decimal and are represented as IEEE-754 binary64 values. They have
  an optional fractional part and an optional decimal exponent (`42`, `3.5`,
  `1e3`, `2.5e-2`). Unary `-` is an operator, not part of the literal.
- Strings are delimited by double quotes. The recognized escapes are `\n`, `\t`,
  `\r`, `\\`, `\"` and `\'`. An unescaped newline or end of input before the
  closing quote is an error; end of input inside a string is incomplete input.
- A `(expression)` immediately after a string literal or after an interpolation
  hole continues that literal as an interpolated hole. Adjacent text pieces and
  holes form one interpolated string.
- `nil`, `true` and `false` are literals. `self` is a keyword expression, not a
  binding name.
- `@{...}` is a vector literal and `#{...}` is a map literal. Both allow an
  optional trailing comma. Empty literals are `@{}` and `#{}`. Inside a vector
  literal, `..expr` spreads `expr` in place: entries are evaluated left to
  right and each spread expression once, a vector contributes its elements in
  order, and `nil` contributes nothing (so `..if cond then xs` conditionally
  spreads `xs`). Any other spread value raises a runtime error. `..` is only a
  vector-literal prefix, not a general expression operator.
- `?{...}` is a labelled interpolation. Each comma-separated entry is an
  expression; its label is the source text of that expression with runs of
  whitespace collapsed to one space and surrounding whitespace removed. The
  value renders as `{label = value, ...}` in entry order; `?{}` renders as `{}`,
  and a trailing comma is allowed.

### 2.3 Names and tokens

- `$name` and `&name` are the two name slots. A bare identifier is a call of
  `&name` with no arguments, except for keywords.
- Identifiers start with an ASCII letter or `_` and continue with ASCII letters,
  digits or `_`.
- Keywords are `if`, `else`, `true`, `false`, `nil` and `self`. Words such as
  `is`, `and`, `then` and `as` are contextual identifiers recognized by condition
  and pattern syntax, not lexical keywords; `env` is not a keyword either.
- Operators and punctuation are `(`, `)`, `{`, `}`, `[`, `]`, `,`, `;`, `:`,
  `.`, `=`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `+`, `-`, `*`, `/`, `%`, `!`,
  `&&`, `||`, `$`, `^`, `?`, `->`, `=>`, `<-`, `.=` and the augmented assignment
  tokens `+=`, `-=`, `*=`, `/=`, `%=`. `@{` and `#{` are single tokens; a `..`
  pattern marker is two consecutive `.` tokens.
- `<=` is the loop-label marker at the start of a statement and the comparison
  operator inside expressions; `<-` starts a continuation statement.
- Lexical errors are syntax errors. Input that ends while a token, string,
  comment or delimiter can still be completed is incomplete input.

## 3. Values, Types and Representation

Frost is dynamically typed. Every value has a payload and an optional scope
overlay. Attaching fields or methods to a value changes its scope, not its
payload or type. `nil` never carries a scope: attaching names to it produces a
pure `env` value with that scope.

The payload types are:

| Type | Payload | Notes |
| --- | --- | --- |
| `nil` | absent value | Never carries a scope; also the result of a missing `get`, empty `pop`/`peek`, or failed `parse_number`. |
| `bool` | `true`, `false` | Only these values and `nil` are falsy. |
| `number` | IEEE-754 double | Arithmetic is floating-point; `NaN` and signed zero follow IEEE rules except where comparison errors are specified. |
| `string` | Unicode text | `length` counts code points. Strings are immutable. |
| `vector` | persistent indexed sequence | Indexed `get` returns `nil` when out of range; `set` and `slice` validate bounds. |
| `map` | persistent map with string keys | Keys are normalized to strings as described below; entries iterate in sorted key order. |
| `env` | pure scope payload | A first-class environment, printed as `<env>` unless it supplies `str`. |

- Every value other than `nil` MAY carry a scope overlay. A scope overlay is an
  immutable name table; extending a value's scope produces a new value sharing
  the same payload. Functions and callable values use this mechanism as well.
- `nil` carries no scope overlay. A dot form on `nil` is transparent: it does
  not open a frame or switch the subject, and evaluates its body in the current
  frame with the current subject; `self = nil` switches nothing. Attaching
  names to `nil` through such a form yields an `env`.
- A raw function entry (a plain function or a builtin) is not a data value.
  Reading it as a value wraps it in a callable value over the current payload
  and scope snapshot, with `&call` bound to the function.
- A value whose scope binds `&call` is callable. Calling any other non-function
  value is a runtime error.
- `print`, `println`, `assert`, `each`, `> expr`, and an `if` (or omitted `if!`
  fallback) that matches no branch answer `nil`. There is no separate function
  type in the source language: a function is a value whose scope carries
  `&call`.

### 3.1 Truthiness

`nil` and `false` are falsy. Every other value, including `0`, `""`, empty
vectors, empty maps and empty environments, is truthy. `!` negates truthiness.
`&&` and `||` short-circuit and return one of their operands.

### 3.2 Display and map keys

Display text is for a reader: strings are unquoted, vectors use `@{...}`, maps
use `#{...}`, and environments use `<env>` unless they bind `str` (or another
custom rendering hook in the host). A value's `str` field, when callable, is
invoked with that value as `self` when rendering it.

Map keys are normalized as follows:

- a string key is used as-is;
- a non-string value is converted through its text form: an environment uses its
  `str` hook when present, and every other value uses its display text;
- consequently `1` and `"1"` name the same map entry, and a later entry for an
  equal normalized key replaces an earlier entry.

### 3.3 Equality and ordering

- Data payloads compare structurally: `nil`, booleans, numbers and strings by
  value; vectors and maps by contents. Vectors and maps use the standard
  library's shortlex order (shorter first, then element/entry by element/entry).
- `==` and `!=` ask an environment's `key` hook on both sides, following chains
  of keys. Environments without `key`, functions and callable values are never
  equal; a cyclic key chain is a runtime error.
- `<`, `<=`, `>` and `>=` order data values by type rank: `nil` < bool < number
  < string < vector < map, then by payload contents. Environments participate
  through their `key` chain. Functions, keyless environments and `NaN` cannot be
  ordered and produce a runtime error when an ordering needs them.
- Signed zeroes compare equal. A comparison that nests beyond the
  implementation's documented depth limit MUST report a runtime error rather
  than recurse forever.

## 4. Environments and Frames

A frame has four semantic parts:

- `own`: names bound in the current block or call frame;
- `bindings`: the subject's scope overlay, if the subject is an environment (or
  an empty overlay for a literal payload);
- `ambient`: the caller's names, reachable only through `^`;
- `subject`: the value that `self` and the frame's dot spellings address.

Every frame and env logically captures every name, with `nil` as the default.
A normal name lookup resolves in this order:

1. `own`;
2. the subject's scope overlay (`bindings`);
3. the shared builtin table;
4. `nil`.

A bare function call extends the caller's frame by adding parameter bindings to
`own`; it does not open a fresh frame, change `bindings`, or change `subject`.
Reading `^name` resolves only in `ambient`, and a missing ambient name also
reads as `nil`; `^` is read-only and cannot be bound. Dot forms and env-pattern
field evaluation use the same lookup, so a missing field or method name reads as
`nil`. Calling any value whose payload is not callable (including a missing
function name, which reads as `nil`) raises a runtime error.

### 4.1 Dot frames and subject switches

A dot form `receiver.{ ... }` opens a fresh frame on the receiver:

- its `bindings` is the receiver's own scope overlay (empty for a literal);
- its `subject` is the receiver;
- its `ambient` is the caller's names plus the caller frame's earlier `own`
  names;
- the previous subject's scope is forgotten.

A `self = value` or `[i] = value` binding switches the subject with the same
frame-rebuilding rule. Earlier `own` names sink into `ambient`, remain readable
only through `^`, and no longer join the environment a block answers. A closure
created after the switch does not capture the sunk names.

A receiver of `nil` is transparent: `nil.{ ... }`, `nil.name`, `nil.$x`,
`nil.f(...)` and `nil.[i]` do not open a frame or change the subject; their body
runs in the caller's frame with the caller's subject unchanged, and
`self = nil` is a no-op. Because `nil` carries no scope, a binding block under
such a dot extends the current subject (at top level producing an `env`), so
`$n = nil; $n.$x = 1` leaves `$n` as an env with `$x = 1`.

The keyword `self` reads the frame's subject. If the frame has `own` names over
an environment subject, reading `self` produces the subject value with the
frame's current scope snapshot attached.

### 4.2 Block answers

A block evaluates its statements in order. Its answer is:

- the value of its last expression, if the last statement is an expression;
- otherwise — when the block is empty or ends in a binding — the current subject
  with the frame's own names added to its scope (laid over the subject's scope
  overlay). A subject write (`self =` or an index entry) empties the frame's own
  names and sinks the earlier ones into the ambient, so a block ending directly
  in a subject write answers the resulting subject itself, while a name bound
  after the switch joins the answered scope.

A last statement that answers `nil` — `print`, `println`, `assert`, `each`,
`> expr`, or a conditional with no matching branch and no fallback — makes the
block answer `nil`.

At top level, a program that ends in a name binding records the extended
environment for later REPL/host evaluations; a host evaluation of such a program
answers `nil` (there is no final expression value).

## 5. Expressions and Operators

Precedence from loosest to tightest:

1. `$` (right-associative name-call application);
2. `||`;
3. `&&`;
4. `==`, `!=`;
5. `<`, `<=`, `>`, `>=`;
6. `+`, `-`;
7. `*`, `/`, `%`;
8. unary `-`, `!`;
9. calls, dots, indexes and primary expressions.

All binary operators except short-circuit operators evaluate their left operand
before their right operand. A call resolves its callee name before evaluating
its arguments, and arguments are evaluated left to right. Dot forms evaluate
their receiver first, then the values written beside the dot left to right, then
the body in the frame opened on the receiver.

### 5.1 Arithmetic and hooks

- `+` adds numbers, concatenates strings, and concatenates vectors.
- `-`, `*`, `/` and `%` require numbers. Division or remainder by zero is a
  runtime error.
- When an arithmetic pair is not directly supported, the left operand's scope is
  asked for the corresponding hook (`add`, `sub`, `mul`, `div`, `mod`) and the
  hook runs in a frame on that left value. If no hook exists, the operator
  reports a runtime error.
- Unary `-` negates a number directly. For any other value, the value's scope is
  asked for its `neg` hook, called with no arguments in a frame on that value;
  if no such hook exists, `-` reports a runtime error. A numeric payload keeps
  its built-in behavior even when it carries a scope.
- Unary `!` returns the negation of truthiness.

### 5.2 Equality, ordering and short-circuit

- `==` and `!=` produce a boolean using section 3.3; they never call arithmetic
  hooks.
- Comparisons produce booleans using the ordering in section 3.3; invalid
  comparisons raise a runtime error.
- `&&` returns its left operand when it is falsy, otherwise its right operand;
  `||` returns its left operand when it is truthy, otherwise its right operand.
  Only the selected operand is evaluated.
- `[i]` reads `get(i)` in the current frame. A leading `.e` in a statement is
  sugar for `self = e`.

### 5.3 Control flow and UCS conditionals

- Blocks `{ ... }` remain ordinary statement blocks. `if` is an expression.
  Every `then` and `else` clause carries an expression; an empty body is a
  syntax error.
- A condition is a chain of condition atoms joined by `and`, evaluated left to
  right. An atom is either:
  - an ordinary expression, tested by truthiness; or
  - `expr is pattern`, which evaluates `expr` once and matches the result
    against `pattern`.
  Captures from a successful atom extend the environment for later atoms and for
  the branch body. `expr is $x` is an irrefutable capture usable as a binding;
  `expr is _` evaluates the expression for its effects without binding. A failed
  atom fails the branch; it leaks no captures, and later atoms are not evaluated.
- `if cond then then_expr [else else_expr]` evaluates its condition chain. If it
  holds, the then branch runs; otherwise the else branch runs, or the current
  subject when no `else` is written.
- A branch block `if { branch; ... } [else expr]` tries branches in order. A
  pattern block `if scrutinee is { pattern-branch; ... } [else expr]` evaluates
  its scrutinee once and tries pattern branches in order. `else` is always
  written outside the braces of the split it belongs to. Branch forms are
  `condition then expr` (a condition chain may use `is` and nested splits) and
  `pattern [and condition-chain] then expr`; a pattern branch binds its pattern
  captures before evaluating its conditions and body. Temporary bindings are
  written with `expr is $x` rather than as standalone clauses inside the branch
  block.
- `and { ... }` is a nested term split and `expr is { ... }` is a nested pattern
  split. `if`, `is`, and `and` are split points and nest arbitrarily: a nested
  split can appear wherever a condition chain reaches its tail, inside term or
  pattern branch blocks alike. A nested pattern split evaluates its scrutinee
  once after the preceding conditions succeed. A nested split's optional `else`
  follows its own closing brace; if it has no `else` and no branch matches,
  evaluation falls through to the next branch of the enclosing split. A nested
  split with `else` is full and absorbs fallthrough.
- `if?` keeps its matching branch inline and uses the rest of the enclosing block
  as fallback: `if? <condition> then inline; rest`, `if? { ... }; rest`, and
  `if? scrutinee is { ... }; rest` are accepted. Every `if?` branch contains
  `then expr`; `then` and its expression are mandatory, and `if?` does not take
  an `else`.
- `if! <condition> else fallback; rest` keeps the failure branch inline and runs
  `rest` on success with condition captures in scope; the `else fallback` clause
  may be omitted as `if! <condition>; rest`, which answers `nil` when the
  condition fails. Its condition is a single condition chain; nested splits are
  not allowed in an `if!` condition. Both flat forms are statement-only; a
  written `else` always carries an expression.
- The outermost `if` with no matching branch and no `else` answers `nil`. Nested
  splits without `else` are transparent failures: they let the enclosing split
  continue trying its next branch.
- Pattern captures are bound only on the success path; a failed branch or
  condition chain leaks no bindings. Literal, vector and map patterns are pure
  structural checks and MUST NOT invoke hooks such as `key`, `str`, or `get`.
  Env patterns evaluate their field expressions as ordinary code.
- Patterns are:
  - `_`, which matches any value without binding;
  - `$x` and `&f` captures, which match any value and bind it in the named slot;
  - `!$x` and `!&f`, which match only non-`nil` values and bind them in the
    named slot (`false` is non-`nil` and matches);
  - `p as $x`, which matches `p` and also binds the whole value to `$x`;
  - literals: `nil`, booleans, numbers (including negative numbers) and strings;
  - vector patterns `@{}` / `@{ p, ... }` with at most one `..` or `..$rest`
    between fixed prefix and suffix patterns. Without `..`, the length MUST equal
    the number of patterns. With `..` or `..$rest`, the number of items MUST be
    at least the prefix plus suffix count; `..$rest` binds the middle items as a
    new vector, and `..` ignores them;
  - map patterns `#{ literal-key: p, ... }` with optional `..` for extra keys.
    A key is a literal `nil`, boolean, number or string and is matched by the
    pure text form of section 3.2 (`nil`, `true`/`false`, the number text, or the
    string itself). Without `..`, the key set MUST match exactly;
  - env patterns `{ expr = pattern, ... }`. `$x` abbreviates `$x = $x`, `!$x`
    abbreviates `$x = !$x`, and `&f` / `!&f` abbreviate `&f = &f` / `&f = !&f`.
    An env pattern has at least one field and no `..`: it is always partial, and
    extra bindings of the matched value are ignored. A `nil` matched value does
    not match an env pattern, and its field expressions are not evaluated.
    Otherwise fields are checked left to right. Let `v` be the matched value; each field's
    `expr` is evaluated in the frame that `v.{ expr }` would open (the value's
    scope overlay, `v` as subject, the caller's ambient, and the shared builtin
    fallback), and the result is matched against `pattern`. Missing names read as
   `nil` by ordinary lookup, so `{ $x }` matches an absent field as `nil` while
   `!$x` requires a non-nil value. Other evaluation errors are runtime errors and
   MUST NOT be treated as mismatches. Field expressions may call methods and
   hooks. Captures are bound only after all fields match and do not affect the
   evaluation of later field expressions; a mismatch stops the remaining fields.
  A `{` after `is` begins an env pattern when its contents use env-field syntax
  (`expr = pattern`, commas, or a single `$x` / `&f` / `!$x` / `!&f` shorthand)
  and otherwise begins a pattern branch block; `{}` is an empty branch block;
  - or patterns `p1 | p2 | ...`: alternatives are tried left to right; the first
    matching alternative supplies the captures, and captures collected by failed
    alternatives MUST be discarded. Alternatives are NOT required to bind the
    same names. `as` binds tighter than `|`; parentheses group a pattern, so
    `(p1 | p2) as $x` aliases the whole choice. `|` is not an expression
    operator;
  - `(p with $x = expr, &f = expr, ...)` on an alternative of an or-pattern:
    when `p` matches, each default is evaluated left to right in the surrounding
    frame and added as a capture in its slot. A default MUST NOT refer to
    bindings introduced by the same pattern. A `with` binding MUST NOT name a
    capture that `p` itself binds or repeat another default, and `with` is only
    valid on an alternative of `|`. Defaults are evaluated only for the selected
    alternative; an error raised by a default propagates.
  An or-pattern may appear in any pattern position, including vector elements,
  map values, env field patterns and whole env patterns. Once an alternative
  matches, a later condition atom failing does NOT retry the remaining
  alternatives. Names not bound by the selected alternative keep ordinary lookup
  (section 4), ending in the surrounding frame or `nil`. Side effects performed
  while evaluating a failed alternative's env field expressions are not rolled
  back.
- Function calls in tail position MUST be evaluated without growing the host
  call stack, including branches of these conditionals.

## 6. Bindings and Statements

A binding statement is not an expression and has no value. It extends the
environment for the rest of its block. The binding targets are:

- `$name` and `&name` name slots;
- `self`, the current subject;
- `[index]`, one element of the current subject;
- a write path beginning at a name, `self`, or a leading `[index]`, followed by
  field steps (`.$x`, `.&f`), index steps (`.[i]`) and optionally a final
  definition call step (`.f(...)`).

### 6.1 Single bindings and sugar

- `$name = value` and `&name = value` bind the respective slot.
- `$name op= value` is sugar for `$name = $name op value` for `+`, `-`, `*`,
  `/` and `%`; `&name` takes the same forms.
- `$name .= tail` is sugar for `$name = $name.tail`; `&name` takes the same
  form.
- `self = value` opens a frame on the value as in section 4.1.
- `[i] = value` is `self = set(i, value)` and applies when the element's turn
  comes. `[i] op= v` and `[i] .= f` use the entry's already evaluated index for
  their read.
- A function definition `f($x, $y = default) = body` binds a function under
  `&f`; `f = body` binds a zero-parameter function. Definitions obey the function
  rules in section 7.

### 6.2 Binding lists

A binding list `e1, e2, ..., en` is applied as follows:

1. Every written value — each right-hand side, each `op=` operand, each `.=`
   tail value, and every index expression along a path — is evaluated in the
   frame the statement started in, in source order. A path `op=`/`.=` form also
   derives its new value by reading the path's old contents in that starting
   frame.
2. The elements are then applied left to right to the current frame/target.
   A later element sees the frame and target that earlier elements built.
3. If the same name is bound twice, both values are read from the starting frame
   and the later binding wins. The same applies to a repeated leading index
   entry or path write to the same target.

A path write is applied when its element's turn comes: it traverses the current
target, rebuilds the value along the path without mutating the old value, and
rebinds the base (`$name`, `&name`), switches `self`, or stores through the
leading index's `set`. Consequently two path writes to one value compose when
they target different fields/indexes, and the later write wins when they target
the same place. A path write cannot mutate a value another name still holds.

`self = value` and `[i] = value` entries are applied in order and compose in the
same way; their right-hand sides read the starting frame/subject.

### 6.3 Other statements

- An expression statement evaluates for its value and effects without changing
  the frame's subject.
- `> expr` is a statement that prints `expr` the way `println` does and answers
  `nil`. Inside an expression, `>` is comparison.
- A binding statement ends the block's answer as described in section 4.2.

## 7. Functions, Calls and Closures

### 7.1 Definitions and parameters

- A definition `f($x, $y = default) = body` stores a plain function under `&f`.
  Parameters are positional unless a definition or call writes a default/named
  form. Defaults are evaluated at call time in the call frame built so far.
- Missing parameters without a default become `nil`; extra positional arguments
  are ignored.
- Named arguments are written `$param = value` or `&param = value` at the call
  site. Named arguments may appear in any order, bind under their parameter name,
  and a name supplied twice is a runtime error.
- `_` is a wildcard parameter: it consumes one positional argument without
  binding a name. Multiple wildcards are allowed and a wildcard cannot have a
  default.
- `f($x = initial) => body` defines and immediately calls a function. Every
  parameter defaults to the name it shadows if no value is written. The flattened
  `<= f($x = initial); rest` form is equivalent to `f($x = initial) => { rest }`.
- A function call in tail position MUST use constant host stack space.

### 7.2 Dynamic scope and callable values

- Calling a plain function `&f` directly extends the caller's frame with the
  parameters in `own` (dynamic scope). It leaves `bindings`, `ambient` and
  `subject` unchanged.
- Reading a function as a value (for example `&f` or `$e.&f`) wraps it in a
  callable value over the current payload and scope snapshot, with `&call`
  bound to the function. Calling that value opens its captured scope frame and
  invokes `&call` there, using the value as `subject`.
- Storing `&f` in a value and calling it later therefore preserves the scope
  snapshot from where the value was read; a direct call does not.
- A lambda literal `{ $x, $y -> body }` is sugar for the block
  `{ call($x, $y) = body }`, i.e. the current value with `&call` added to its
  scope. Its free names and `self` resolve in that captured value, not in the
  call site. A lambda written after a dot (`$e.{ ... -> body }`) closes over the
  receiver `$e`.
- A trailing block after a name or dot call is appended as a lambda argument. A
  block with an arrow header is that lambda; a plain block becomes a
  zero-argument lambda. The continuation form `$x, $y <- f(a); rest` is sugar for
  `f(a) { $x, $y -> rest }`; the bare `<- f(a); rest` uses a zero-parameter
  lambda. The rest of the block runs when and as often as the call invokes that
  lambda.

## 8. Calls, Dots and Paths

### 8.1 Call spellings

- `f` calls `&f` with no arguments; `f(args)` calls it with the written
  arguments; `f $ x` appends the rest of the expression as the last argument.
- `$xs.f(args)` evaluates a dot call in a frame on `$xs`.
- A call always goes through a name. Calling a name whose value is not callable
  (no plain function and no `&call` scope field) is a runtime error.

### 8.2 Dot forms

The dot forms are unified:

- `receiver.{ body }` runs `body` in a frame on `receiver`;
- `receiver.f(args)` is `receiver.{ f(args) }`;
- `receiver.$x` and `receiver.&f` read a name from a frame on `receiver`;
- `receiver.[i]` is `receiver.{ get(i) }`.

Evaluation order is receiver, then written values left to right, then the body in
the new frame. A pure builtin dot call MAY omit building a frame only when doing
so is unobservable; user-visible results and lookup rules MUST match the frame
model. A plain function called as a dot method runs in the dot frame, so its
free names see the receiver's scope and `self` is the receiver.

### 8.3 Write paths

A write path is evaluated as section 6.2 specifies. Each path step reads the
current level in the frame opened by the previous level. Field steps write a
field in an environment (rebuilding the environment); index steps use the
current frame's `get`/`set` methods; a call step defines a function field under
its `&name`. `$e.$x += v`, `$e.$x .= f` and `$e.f(params) = body` follow the same
old-value/apply rules as other binding sugar. A leading index path uses the same
`get` and `set` as a bare `[i]` entry.

### 8.4 Module paths

A module path expression is a relative path starting with `./` or `../`, written
without the `.frost` suffix and without a trailing `/` (those forms are syntax
errors). It evaluates to the value produced by the module at that path.

- The host loader resolves the path against the directory of the module that
  writes the expression (the entry program's directory at top level). The
  default filesystem loader tries `<spec>.frost` first and then
  `<spec>/<name>.frost`, where `name` is the last path segment; the file wins
  when both candidates exist. Missing or malformed candidates raise a runtime
  error at the path expression.
- The loader returns a canonical module id, the module's base directory and its
  source. A module is evaluated at most once per interpreter, cached by canonical
  id; the cached value (of any type) is shared by later requests. A cycle
  detected through ids is a runtime error.
- A module body is evaluated as a block in a fresh frame over the builtin
  environment, with no caller bindings, ambient names or global bindings; its
  answer is the module's value. Bindings made inside a module do not leak into
  the importing frame, and the module's own base directory resolves path
  expressions nested inside it.
- Syntax and runtime errors raised while evaluating a module are reported as a
  runtime error at the importing path expression, naming the module and the
  cause. An interpreter with no loader reports that module paths are
  unavailable.

## 9. Standard Environment and Hooks

The standard environment provides at least these names and contracts:

- Output/errors: `print` and `println` write text and answer `nil`; `assert`
  raises a runtime error when its first argument is falsy and answers `nil`
  otherwise; `error` raises a runtime error with its rendered message.
- Values: `str`, `type`, `length`, `is_empty`, equality/order operators, and
  collection/string builtins described in the README's Builtins reference.
- Vectors: `get`, `set`, `push`, `pop`, `peek`, `concat`, `slice`, `take`,
  `drop`, `rev`, `map`, `filter`, `fold`, `each`, `sort`, `sort_by`, `contains`,
  `make`, `makei`, `singleton`, and `range`.
- Maps: `get`, `set`, `remove`, `merge`, `keys`, `values`, `contains`,
  `is_empty`, `length`, `each`, `fold`, `map`, and `filter`; keys are normalized
  as in section 3.2 and iterate in sorted order.
- Vector and map `each` run their callback for its effects and answer `nil`.
- Strings: `length`, `get`, `slice`, `take`, `drop`, `rev`, `concat`, `split`,
  `join`, `trim`, `trim_start`, `trim_end`, `to_upper`, `to_lower`, `has_prefix`,
  `has_suffix`, `replace`, `replace_all`, `repeat`, `contains`, `parse_number`.
  String lengths, indices and slices count code points; `get` answers a
  one-character string or `nil`, `slice` requires an in-bounds range,
  `take`/`drop` clip, `rev` reverses, and `concat` (like `+`) concatenates two
  strings.
- Numbers: arithmetic, `abs`, `ceil`, `floor`, `round`, `trunc`, `sqrt`,
  `signum`, `is_nan`, `is_inf`, `is_finite`, `min`, `max`, and `clamp`.

A scope may bind hooks that extend a value:

- `str` renders the value when displayed/printed;
- `key` supplies an equality/ordering key for an environment;
- `add`, `sub`, `mul`, `div`, `mod` implement binary arithmetic fallbacks using
  the value as the left operand; `neg` implements unary `-` using the value as
  the receiver;
- `call` makes a value callable when accessed through `&call`;
- `get` and `set` provide indexed reads and writes for a frame's subject.

Hooks are ordinary values/plain functions and follow the same frame and dynamic
scope rules as other calls. A hook that recurses without making progress is
bounded by an implementation limit and MUST raise a runtime error instead of
overflowing the host stack.

## 10. Errors and Resource Limits

The public error model has three cases:

- `SyntaxError(Position, String)`: malformed source at a source position;
- `RuntimeError(Position, String)`: evaluation failed at a source position;
- `IncompleteInput(String)`: input ended while more source could complete it.

Positions are one-based line and column values. `message` produces a one-line
summary; `render(source)` adds the quoted source line and a caret. The REPL
uses `IncompleteInput` to decide whether to keep reading.

Runtime errors include, at least: calling a non-callable value, wrong argument
shapes where a builtin requires a shape, invalid types, index/slice bounds where
checked, division by zero, invalid comparisons, cyclic comparison keys,
duplicate named arguments, and resource-limit failures. Env pattern field
evaluation that raises an evaluation error is a runtime error (section 5.3).

An implementation MAY enforce documented limits on collection sizes, traversal
depth, rendering depth and stack usage, but MUST report exceeding them as a
runtime error rather than crash the host. Existing implementation limits are
listed in the README runtime notes and are not part of the core language syntax.
