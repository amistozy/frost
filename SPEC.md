# Frost Language Specification

Status: draft, version 0.5.0.

This document specifies the observable behavior of Frost and the reference host
interface. The MoonBit implementation, the programs in `examples/` and
`README.mbt.md` are informative where they disagree with this specification.
The executable conformance suite is `spec_test.mbt`: each test name identifies
the section it exercises. Additional test files cover the host API and the
async runtime in greater depth.

The key words MUST, MUST NOT, SHOULD and MAY are to be interpreted as described
in RFC 2119.

## Terms and conventions

- A **value** is a payload together with an optional **scope overlay** (section
  3).
- A **frame** (section 4) has `own`, `bindings`, `ambient` and `subject` parts.
  Its **subject** is the value that `self` and dot forms address; its
  **ambient** names are those of the enclosing code, visible only through `^`.
- An expression, statement or program **answers** the value it evaluates to.
- A **hook** is a callable stored under a reserved `&` name in a value's scope
  (section 9.2).
- A **runtime error** aborts evaluation and is reported as a `RuntimeError`. A
  **recoverable failure** instead records a reason and answers `nil` (section
  9.3).
- Unless stated otherwise, error texts and resource limits describe the
  reference implementation; message texts not fixed by this document are
  implementation-defined.

## Contents

- [1. Conformance](#1-conformance)
- [2. Lexical Structure](#2-lexical-structure)
- [3. Values, Types and Representation](#3-values-types-and-representation)
- [4. Environments and Frames](#4-environments-and-frames)
- [5. Expressions and Operators](#5-expressions-and-operators)
- [6. Bindings and Statements](#6-bindings-and-statements)
- [7. Functions, Calls and Closures](#7-functions-calls-and-closures)
- [8. Calls, Dots, Paths and Modules](#8-calls-dots-paths-and-modules)
- [9. Standard Environment and Hooks](#9-standard-environment-and-hooks)
- [10. Errors, Rendering and Resource Limits](#10-errors-rendering-and-resource-limits)
- [11. Async Operations and Tasks](#11-async-operations-and-tasks)
- [12. Host Embedding Interface](#12-host-embedding-interface)

## 1. Conformance

A conforming implementation MUST:

- accept the language syntax and evaluate every program form specified here,
  including UCS conditionals, patterns, nested splits and module paths;
- keep values immutable and data structures persistent;
- follow the lookup, frame and evaluation rules of sections 3 through 8;
- provide the standard environment, hooks and async/task semantics of sections
  9 and 11;
- report syntax errors, runtime errors and module load failures through the
  error model of section 10.

An implementation MAY choose its internal representation, evaluation strategy
and resource limits as long as observable results and errors match this
document. The reference implementation additionally exposes the embedding
interface of section 12.

## 2. Lexical Structure

### 2.1 Source text and statements

- `//` begins a line comment that extends to the next newline or to end of
  input.
- Spaces, tabs, carriage returns and newlines are whitespace. A newline
  separates tokens only; it is never a statement separator.
- Statements are separated by `;`. The separator MAY be omitted immediately
  before a closing `}` and at the end of a program or module. Two statements
  with neither `;` nor a closing `}` between them are a syntax error.
- An empty program is valid; it answers `nil` and leaves the interpreter's
  persistent global environment unchanged (section 4.2).

### 2.2 Literals

- **Numbers** are decimal IEEE-754 binary64 values: digits, an optional
  fractional part (`.` followed by digits) and an optional exponent (`e` or `E`,
  an optional sign and digits), as in `42`, `3.5`, `1e3` and `2.5e-2`. Unary
  `-` is an operator, not part of a literal. A malformed number is a syntax
  error.
- **Plain strings** are delimited by double quotes. The recognized escapes are
  `\n`, `\t`, `\r`, `\\`, `\"` and `\'`; any other escape is a syntax error. An
  unescaped newline or end of input before the closing quote is a syntax error
  located at the opening quote; the newline diagnostic suggests writing `\n`.
- **String expressions** begin with a string literal and may continue with any
  number of adjacent string literals or `(expression)` interpolation holes, in
  any order. Adjacent literals concatenate before evaluation (`"a" "b"` is
  `"ab"`), so one literal can span source lines without layout characters
  entering its value; newlines in the value are written `\n` or `\r\n`. Each
  hole is ordinary code evaluated left to right in the frame holding the
  literal and rendered as described in section 3.2, including a custom `&str`
  hook, which runs and may raise. Consecutive holes (`"a"(x)(y)`) and a trailing
  hole are allowed. Whitespace, newlines and comments between pieces are
  ignored. A parenthesized expression is not a string literal and cannot start
  or continue a string expression: `("a")(x)` is not interpolation.
- `nil`, `true` and `false` are literals. `self` is a keyword expression and not
  a binding name.
- **Vector literals** are written `@{...}` with an optional trailing comma;
  `@{}` is empty. Inside a vector literal, `..expr` spreads `expr` in place.
  Entries are evaluated left to right, and each spread expression exactly once:
  a vector contributes its elements in order, `nil` contributes nothing (so
  `..if cond then xs` conditionally spreads `xs`), and any other value raises a
  runtime error. `..` is a vector-literal prefix only, never a general
  expression operator.
- **Map literals** are written `#{...}` with an optional trailing comma; `#{}`
  is empty. Entries are `key: value` pairs evaluated left to right. Keys are
  normalized as in section 3.2; a later entry for an equal normalized key
  replaces an earlier one.
- **Labelled interpolation** `?{...}` contains comma-separated expressions with
  an optional trailing comma. Each label is the source text of its expression
  with runs of whitespace collapsed to one space and leading and trailing
  whitespace removed. The value renders as `{label = value, ...}` in entry
  order, each value rendered like an interpolated value (section 3.2); `?{}`
  renders as `{}`.

### 2.3 Names and tokens

- `$name` and `&name` are the two name slots. They are distinct: `$x` and `&x`
  name different slots. A bare identifier is a zero-argument call of `&name`,
  except for keywords.
- Identifiers start with an ASCII letter or `_` and continue with ASCII
  letters, digits or `_`.
- The keywords are `if`, `else`, `is`, `and`, `then`, `as`, `with`, `true`,
  `false`, `nil` and `self`. They are reserved tokens and cannot be used as bare
  identifiers; `$is` and `&is` are still valid names because the sigil forms
  are distinct tokens. `env` is not a keyword.
- Operators and punctuation are `(`, `)`, `{`, `}`, `[`, `]`, `,`, `;`, `:`,
  `.`, `=`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `+`, `-`, `*`, `/`, `%`, `!`,
  `&&`, `||`, `$`, `^`, `?`, `|`, `->`, `=>`, `<-`, `.=`, and the augmented
  assignment tokens `+=`, `-=`, `*=`, `/=`, `%=`. `@{` and `#{` are single
  tokens; a `..` marker is two consecutive `.` tokens. A `$` glued to an
  identifier forms a value name, while a lone `$` is the application operator.
  `$self` and `&self` are syntax errors.
- `<=` is the loop-label marker at the start of a statement and the comparison
  operator inside expressions. `<-` starts a continuation statement. `>` at the
  start of a statement begins a print statement and is the comparison operator
  inside expressions. `|` separates or-pattern alternatives and is not an
  expression operator. A `.` at the start of a statement is the `self =` sugar
  of section 6.3.
- A `.` followed by `/`, or `..` followed by `/`, starts a relative module path
  token (`./math`, `../shared/util`). The token continues over ASCII letters,
  digits, `_`, `.`, `/` and `-`, and ends at whitespace or any other character.
  A `.frost` suffix and a trailing `/` are syntax errors, and the last segment
  MUST be nonempty and MUST NOT be `.` or `..`. Module paths are expressions;
  section 8.4 specifies their evaluation.
- Lexical errors are syntax errors. Input that ends while a string literal,
  delimiter, argument list, pattern or other construct can still be completed
  is a syntax error at the end-of-input position, or at the opening quote for an
  unterminated string. A line comment that reaches end of input is complete.

## 3. Values, Types and Representation

Frost is dynamically typed. Every value is a payload plus an optional scope
overlay. Attaching fields or methods changes a value's scope, never its payload
or type. `nil` never carries a scope: attaching names to `nil` produces a pure
`env` value carrying that scope.

| Type | Payload | Notes |
| --- | --- | --- |
| `nil` | absent value | Never carries a scope; answers a missing `get`, an empty `pop`/`peek`, or a failed `parse_number`. |
| `bool` | `true`, `false` | Only these values and `nil` are falsy. |
| `number` | IEEE-754 double | Arithmetic is floating-point; `NaN` and signed zero follow IEEE rules except where comparison errors are specified. |
| `string` | Unicode text | `length` counts code points. Immutable. |
| `vector` | persistent indexed sequence | Indexed `get` answers `nil` when out of range; `set` and `slice` validate bounds. |
| `map` | persistent map with string keys | Keys are normalized as in section 3.2; entries iterate in sorted key order. |
| `env` | pure scope payload | First-class environment; renders as `<env>` unless a custom `&str` hook replaces it. |
| `task` | opaque task handle | Produced by `spawn` (section 11); not data, never equal, not orderable. |

- Every value other than `nil` MAY carry a scope overlay: an immutable name
  table. Extending a scope produces a new value sharing the same payload.
  Functions and callable values use this mechanism too.
- `nil` carries no scope overlay. A `nil` receiver resolves to the current
  `self` value (the frame's subject with its own names laid over its scope), so
  `nil.{ ... }`, `nil.name`, `nil.$x`, `nil.f(...)` and `nil.[i]` mean the same
  as the corresponding dot forms on `self`, and `self = nil` is `self = self`.
  Attaching names through a nil receiver extends the current subject (at top
  level, producing an `env`). Section 4.1 gives the frame rules.
- A raw function entry (a plain function or a builtin) is not a data value.
  Reading one as a value wraps it in a callable value over the current payload
  and scope snapshot, with `&call` bound to that function.
- A value whose scope binds `&call` is callable. Calling any other non-function
  value raises a runtime error.
- The source language has no separate function type: a function value is a
  value whose scope carries `&call`, and its `type` is the type of its payload
  (at top level, `env`).
- `print`, `println`, `each`, `> expr`, and an `if` (or omitted `if!` fallback)
  that matches no branch answer `nil`.

### 3.1 Truthiness

`nil` and `false` are falsy. Every other value, including `0`, `""`, empty
vectors, empty maps and empty environments, is truthy. `!` negates truthiness.
`&&` and `||` short-circuit and return one of their operands.

### 3.2 Display and map keys

Display text is intended for a reader, not for parsing back as source:

- a string renders as its own text without quotes;
- a vector renders as `@{...}` with elements rendered recursively and separated
  by `, `;
- a map renders as `#{key: value, ...}` with entries in sorted key order and
  values rendered recursively;
- an environment without a custom `&str` hook renders as `<env>`;
- `nil`, booleans and numbers use their literal spellings; a number is written
  as the standard library writes a `Double`, without a trailing `.0` when the
  value is integral;
- a task renders as `<task>`.

When the language renders a value — through `str`, `print`, `println`, `>`,
string interpolation, `?{...}`, nested collection values or map-key
normalization — a custom `&str` hook in the value's scope replaces the forms
above, as specified in section 9.2. The host-facing `Value::display` never runs
Frost code and renders a pure scope payload as `<env>`.

Map keys are normalized as follows:

- a string key is used as-is;
- a non-string key is converted through its rendered text: a value carrying a
  scope (an env, or a data value with fields) is rendered by the interpreter, so
  a custom `&str` hook applies and an env without one is `<env>`; a value with
  no scope uses its display text;
- therefore `1` and `"1"` name the same entry, and a later entry for an equal
  normalized key replaces an earlier one.

Map entries iterate in sorted key order, with keys compared as strings are
(section 3.3): the shorter key first, then UTF-16 code units.

### 3.3 Equality and ordering

- Data payloads compare structurally: `nil`, booleans, numbers and strings by
  value, and vectors and maps by contents recursively under these same rules.
- Strings compare in the standard library's shortlex order: shorter first, then
  UTF-16 code units. Vectors and maps compare in shortlex order too: the shorter
  one first, then element by element (for maps, entry by entry in key order,
  comparing key then value).
- A pure `env` payload takes part in `==`, `!=` and ordering through its `&key`
  hook (section 9.2). The key may be any value, and a key that is itself an env
  is followed through its own `&key`. A chain deeper than the implementation's
  comparison-depth limit raises a runtime error.
- Data payloads keep their intrinsic equality and ordering even when their scope
  carries a `&key` hook: numbers, strings, booleans, vectors and maps compare by
  payload.
- An environment whose `&key` chain reaches no key, and a raw function, are
  never equal to anything, not even themselves; callable values follow the rule
  of their payload. `==` and `!=` produce a boolean under these rules and never
  call arithmetic hooks. A `task` handle is never equal to anything and cannot
  be ordered.
- `<`, `<=`, `>` and `>=` order data values by type rank: `nil` < `bool` <
  `number` < `string` < `vector` < `map`, then by payload contents as above. An
  env is first reduced through its `&key` chain; an env with no key, a function,
  a task and `NaN` cannot be ordered, and an ordering that needs them raises a
  runtime error. A comparison that nests beyond the implementation's documented
  depth limit MUST raise a runtime error rather than recurse forever.
- Signed zeroes compare equal.

## 4. Environments and Frames

A frame has four semantic parts:

- `own`: names bound in the current block or call frame;
- `bindings`: the subject's scope overlay, empty when the subject has none;
- `ambient`: the names of the code that opened the frame, reachable only
  through `^`;
- `subject`: the value that `self` and the frame's dot spellings address.

Every frame and env logically captures every name, with `nil` as the default. A
normal name lookup resolves in this order:

1. `own`;
2. the subject's scope overlay (`bindings`);
3. the shared builtin table, including async builtins (section 11);
4. `nil`.

A direct call to a plain function extends the caller's frame by adding
parameter bindings to `own`; it does not open a fresh frame and does not change
`bindings` or `subject`. Reading `^name` resolves only in `ambient`, and a
missing ambient name also reads as `nil`; `^` is read-only and cannot be bound.
Dot forms and env-pattern field evaluation use the same lookup, so a missing
field or method name reads as `nil`. Calling a value whose payload is not
callable, including a missing function name that reads as `nil`, raises a
runtime error.

### 4.1 Dot frames and subject switches

A dot form `receiver.{ ... }` opens a fresh frame on its receiver (`nil`
resolves to the current `self`, as described below):

- its `bindings` is the receiver's own scope overlay, empty for a literal;
- its `subject` is the receiver;
- its `ambient` is the caller's own names laid over the caller's ambient, with
  any bare function among the caller's own names wrapped as a callable value
  over the caller's subject and scope snapshot;
- the previous subject's scope is forgotten.

The values written beside the dot are evaluated in the caller's frame before the
new frame opens (sections 5 and 8.2).

A `self = value` switches the subject with the same frame-rebuilding rule;
`[i] = value` is `self = set(i, value)` and switches to the value that `set`
answers. Earlier `own` names sink into `ambient`, remain readable only through
`^`, and no longer join the environment a block answers. A closure created
after the switch does not capture the sunk names.

A receiver of `nil` resolves to the current `self` value (the frame's subject
with its own names laid over its scope): `nil.{ ... }`, `nil.name`, `nil.$x`,
`nil.f(...)` and `nil.[i]` mean the same as the corresponding dot forms on
`self`, and `self = nil` is `self = self`. Attaching names through such a dot
therefore extends the current subject (at top level producing an `env`), so
`$n = nil; $n.$x = 1` leaves `$n` as an env with `$x = 1`.

The keyword `self` reads the frame's subject with the frame's own names laid
over the subject's scope overlay, with the frame's own names winning. When the
frame has no own names, `self` is the subject value itself.

### 4.2 Block answers

A block evaluates its statements in order. Its answer is:

- the value of its last statement, if that statement is an expression or a
  `<-` continuation statement (which lowers to a call);
- `nil`, if the last statement is `> expr` or an expression whose value is
  `nil`, including calls to `print`, `println` or `each` and a conditional with
  no matching branch and no fallback;
- otherwise — when the block is empty or ends in a binding statement (a single
  binding or a binding list) — the current subject with the frame's own names
  added to its scope (own names over the subject's scope overlay).

A subject switch (`self =` or an index entry) empties the frame's own names and
sinks earlier ones into the ambient, so a block ending directly in such a
switch answers the new subject, while a name bound after the switch joins the
answered scope. A `nil` assigned value resolves to the current `self` value (the
subject with earlier own names already in its scope), so a block ending in
`self = nil` answers that subject with its own names.

At top level, a program runs in the interpreter's persistent global frame,
whose subject is the builtin environment. Top-level bindings and definitions
extend that global environment for later host evaluations of the same
interpreter even when the program's answer is `nil`. The answer of a top-level
program is:

- `nil` for an empty program;
- the value of its last statement, if that statement is an expression or a `<-`
  continuation statement;
- `nil` if the last statement is `> expr`;
- if the last statement is a binding or binding list: the resulting subject
  when the statement contains a subject write (`self =`, `[i] =`, or a write
  path whose base is `self` or a leading `[i]`), and otherwise `nil` (a program
  ending only in name bindings or path writes rooted at names answers `nil`).

A block expression written at top level, such as `{ $x = 1 }`, is an expression
statement and answers by the block rule above, an env at top level.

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
9. calls, dots, indexes, trailing-block lambdas and primary expressions.

All binary operators other than `$` associate to the left and evaluate their
left operand before their right operand; short-circuit operators evaluate the
right operand only when it is needed. Unary operators nest to the right. A call
resolves its callee name before evaluating its arguments, and arguments are
evaluated left to right. Dot forms evaluate the receiver first, then the values
written beside the dot left to right, then the body in the frame opened on the
receiver. `f $ x` applies a name call to the rest of the expression as its last
argument, right-associatively; `f(a) $ b` appends `b` to the existing call
(`f(a, b)`); `(expr) $ x` is a syntax error because a call must go through a
name.

### 5.1 Arithmetic and hooks

- `+` adds numbers, concatenates strings and concatenates vectors.
- `-`, `*`, `/` and `%` require numbers. Division or remainder by zero raises a
  runtime error.
- The built-in operation applies whenever both payloads match a supported shape
  (number/number for `+ - * / %`, string/string and vector/vector for `+`), even
  when the left value carries a scope overlay with hooks.
- When an arithmetic pair is not directly supported, the left operand's `&add`,
  `&sub`, `&mul`, `&div` or `&mod` hook is tried (section 9.2), written
  `add($o) = ...` and so on; without a hook the operator raises a runtime error.
- Unary `-` negates a numeric payload directly even when it carries a scope
  overlay; any other value is passed to its `&neg` hook (section 9.2), written
  `neg = ...`, and without one `-` raises a runtime error.
- Unary `!` returns the negation of truthiness.

### 5.2 Equality, ordering, indexing and short-circuit

- `==` and `!=` produce a boolean under section 3.3 and never call arithmetic
  hooks.
- Comparisons produce booleans using the ordering of section 3.3; invalid
  comparisons raise a runtime error.
- `&&` returns its left operand when it is falsy and its right operand
  otherwise; `||` returns its left operand when it is truthy and its right
  operand otherwise. Only the operand producing the result is evaluated.
- `[i]` reads `get(i)` in the current frame: a call of `&get` resolved by normal
  lookup (section 4, contract in section 9.2), so a value's own `get` hook
  answers index reads in frames on that value and the shared builtin answers
  otherwise. A leading `.e` at the start of a statement is sugar for `self = e`.

### 5.3 Control flow and UCS conditionals

Blocks `{ ... }` are ordinary statement blocks. `if` is an expression. Every
`then` and `else` clause carries an expression; an empty body is a syntax error.
An `if` evaluates its condition chain; when a branch matches its body runs, and
otherwise the expression's fallback runs, or the conditional answers `nil` when
no fallback is written.

A condition chain is a sequence of expressions joined by `and`, evaluated left
to right and tested by truthiness. An `is` split `expr is pattern` evaluates
`expr` once, matches the result against `pattern`, and binds captures for the
remaining conditions and the branch body. `expr is $x` is an irrefutable
capture usable as a binding; `expr is _` evaluates the expression for its
effects without binding. Captures are bound only on the success path; a failed
condition or match fails the branch, leaks no captures and prevents later
conditions from running.

`if`, `is` and `and` are split points and nest arbitrarily. Each has a braced
form and a single-branch shorthand:

- an `if` split is `if { branch; ... [; else expr] }`, or the shorthand
  `if condition then expr`;
- an `is` split is `scrutinee is { pattern-branch; ... [; else expr] }`, or the
  shorthand `expr is pattern [and condition ...] then expr`;
- an `and` split is `and { branch; ... [; else expr] }`, or the shorthand
  `and condition [and condition ...] then expr`.

Branch forms are `condition [and condition ...] then expr` and
`pattern [and condition ...] then expr`; a pattern branch binds its pattern
captures before evaluating its conditions and body. Temporary bindings inside
such a block are written `expr is $x`, not as standalone clauses.

A split's own `else expr` clause is the final clause inside its braces and MUST
be preceded by `;`. It is that split's fallback; a split with its own `else` is
full and absorbs fallthrough. An `is` split is a pattern split: it evaluates its
scrutinee once before trying its pattern branches. An `and` split is a term
split. A nested split may appear wherever a condition chain reaches its tail,
inside term or pattern branch blocks alike; a nested pattern split evaluates its
scrutinee once after preceding conditions succeed. Without its own `else`, a
nested split with no matching branch falls through to the next branch of the
enclosing split.

A UCS expression may end with `else expr` after its outermost split; this is the
expression-level fallback, evaluated when the outermost split has no matching
branch and no own `else`. If the outermost split has its own `else`, that
fallback wins and the expression-level `else` is unreachable but still allowed.
A UCS expression with no matching branch and no fallback at either level answers
`nil`.

`if?` keeps its matching branch inline and uses the rest of the enclosing block
(or program) as the expression-level fallback: `if? <condition> then inline;
rest`, `if? { ... }; rest`, and `if? scrutinee is { ... }; rest` are accepted.
Every `if?` branch contains `then expr`; `then` and its expression are
mandatory, and `if?` does not take a trailing `else`. A braced `if?` block may
contain its own final `; else` clause. `if?` is statement-only.

`if! <condition> else fallback; rest` keeps the failure branch inline and runs
`rest` on success with condition captures in scope; the `else fallback` clause
may be omitted as `if! <condition>; rest`, which answers `nil` when the
condition fails. It is shorthand for `if <condition> then rest else fallback`
(or `if <condition> then rest` when no fallback is written). Its condition is a
single condition chain; nested splits and `and { ... }` are not allowed in an
`if!` condition. Both flat forms are statement-only; a written `else` always
carries an expression.

The `?` or `!` of `if?`/`if!` MUST immediately follow `if`; `if !cond` is an
ordinary `if` whose condition is `!cond`.

Pattern captures are bound only on the success path; a failed branch or
condition chain leaks no bindings. Literal, vector and map patterns are pure
structural checks and MUST NOT invoke hooks such as `&key`, `&str` or `&get`.
Env patterns evaluate their field expressions as ordinary code.

Patterns are:

- `_`, matching any value without binding;
- `$x` and `&f` captures, matching any value and binding it in the named slot;
- `$x?` and `&f?`, matching only non-`nil` values and binding them in the named
  slot (`false` is non-`nil` and matches);
- `p as $x`, matching `p` and also binding the whole value to `$x` (`as` binds
  only a `$` name);
- literals: `nil`, booleans, numbers (including negative numbers) and strings;
- vector patterns `@{}` / `@{ p, ... }` with at most one `..` or `..$rest`
  between fixed prefix and suffix patterns (`.._` is the same as `..`). Without
  `..` the item count MUST equal the pattern count. With `..` or `..$rest` the
  item count MUST be at least the prefix plus suffix count; `..$rest` binds the
  middle items as a new vector and `..` ignores them;
- map patterns `#{ literal-key: p, ... }` with an optional `..` (last item,
  optional trailing comma) allowing extra keys. A key is a literal `nil`,
  boolean, number (including negative) or string, matched by the pure text form
  of section 3.2 (`nil`, `true`/`false`, the number text or the string itself)
  without hooks. Without `..` the key set MUST match exactly;
- env patterns `{ expr = pattern, ... }`. `$x` abbreviates `$x = $x`, `$x?`
  abbreviates `$x = $x?`, and `&f` / `&f?` abbreviate `&f = &f` / `&f = &f?`.
  An env pattern has at least one field and no `..`; it is always partial and
  ignores extra bindings of the matched value. A `nil` matched value does not
  match an env pattern and its field expressions are not evaluated. Otherwise
  fields are checked left to right. Let `v` be the matched value: each field's
  `expr` is evaluated in the frame that `v.{ expr }` would open (the value's
  scope overlay, `v` as subject, the caller's ambient and the shared builtin
  fallback), and the result is matched against `pattern`. Missing names read as
  `nil` by ordinary lookup, so `{ $x }` matches an absent field as `nil` while
  `$x?` requires a non-nil value. Other evaluation errors are runtime errors and
  MUST NOT be treated as mismatches. Field expressions may call methods and
  hooks. Captures are bound only after all fields match and do not affect
  evaluation of later field expressions; a mismatch stops the remaining fields.
  A `{` after `is` begins an env pattern when its top-level contents use
  env-field syntax (a field `expr = pattern`, commas, or a single `$x` / `&f` /
  `$x?` / `&f?` shorthand), and otherwise begins a pattern branch block; `{}` is
  an empty branch block;
- or-patterns `p1 | p2 | ...`: alternatives are tried left to right; the first
  matching alternative supplies the captures, and captures collected by failed
  alternatives MUST be discarded. Alternatives are NOT required to bind the same
  names. `as` binds tighter than `|`, and parentheses group a pattern, so
  `(p1 | p2) as $x` aliases the whole choice. A name not bound by the selected
  alternative keeps ordinary lookup (section 4), ending in the surrounding frame
  or `nil`. `|` is not an expression operator;
- `(p with $x = expr, &f = expr, ...)` on an alternative of an or-pattern: when
  `p` matches, each default is evaluated left to right in the surrounding frame
  and added as a capture in its slot. A default MUST NOT refer to bindings
  introduced by the same pattern, and a `with` binding MUST NOT name a capture
  that `p` itself binds or repeat another default. `with` is valid only on an
  alternative of `|` itself, never nested inside vector, map or env patterns or
  another `with`. Defaults are evaluated only for the selected alternative, and
  an error raised by a default propagates.

An or-pattern may appear in any pattern position, including vector elements,
map values, env field patterns and whole env patterns. Once an alternative
matches, a later condition atom failing does NOT retry the remaining
alternatives. Side effects performed while evaluating a failed alternative's
env field expressions are not rolled back.

Function calls in tail position MUST be evaluated without growing the host call
stack, including branches of these conditionals.

## 6. Bindings and Statements

A binding statement is not an expression and has no value. It extends the
environment for the rest of its block. Binding targets are:

- `$name` and `&name` name slots;
- `self`, the current subject;
- `[index]`, one element of the current subject;
- a write path beginning at a name, `self` or a leading `[index]`, followed by
  field steps (`.$x`, `.&f`), index steps (`.[i]`) and optionally a final
  definition call step (`.f(params)` or `.f`).

### 6.1 Single bindings and sugar

- `$name = value` and `&name = value` bind the respective slot.
- `$name op= value` is sugar for `$name = $name op value` for `+`, `-`, `*`,
  `/` and `%`; `&name` takes the same forms. `self` and `[i]` accept the same
  sugar (`self op= v` is `self = self op v`).
- `$name .= tail` is sugar for `$name = $name.tail`, where `tail` is any dot
  tail; `&name` and `self` take the same form.
- `self = value` opens a frame on the value as in section 4.1; a `nil` value
  resolves to the current `self` (`self = nil` is `self = self`).
- `[i] = value` is `self = set(i, value)` and applies when the element's turn
  comes. `[i] op= v` and `[i] .= f` use the entry's already evaluated index for
  their read.
- A function definition `f($x, $y = default) = body` binds a function under
  `&f`; `f = body` binds a zero-parameter function. Definitions follow section
  7.
- A path definition `$e.f($x, $y = default) = body` (or `$e.f = body` for a
  zero-parameter function) defines a function field in the environment at the
  end of the path; it is valid only on the last step as the whole value of the
  binding, never with `op=` or `.=`.

### 6.2 Binding lists

A binding list `e1, e2, ..., en` mixes name bindings, subject bindings, index
entries, path writes and definitions in one statement. It applies as follows:

1. Every written value — each right-hand side, each `op=` operand, each `.=`
   tail value, and every index expression along a path, including a leading
   `[i]` — is evaluated in the frame the statement started in, in source order.
   A path `op=`/`.=` form also derives its new value by reading the path's old
   contents in that starting frame.
2. The elements are then applied left to right to the current frame and target.
   A later element sees the frame and target that earlier elements built.
3. If the same name is bound twice, both values are read from the starting
   frame and the later binding wins. The same applies to a repeated leading
   index entry or path write to the same target.

A path write is applied when its element's turn comes: it traverses the current
target, rebuilds the value along the path without mutating the old value, and
rebinds the base (`$name`, `&name`), switches `self` or stores through the
leading index's `set`. Two path writes to one value therefore compose when they
target different fields or indexes, and the later write wins when they target
the same place. A path write cannot mutate a value that another name still
holds.

`self = value` and `[i] = value` entries are applied in order and compose the
same way; their right-hand sides read the starting frame and subject.

### 6.3 Other statements

- An expression statement evaluates for its value and effects without changing
  the frame's subject, and answers its value.
- A leading `.` at the start of a statement is sugar for `self =`: `.e` is
  `self = e`, with the whole expression after the dot as the value. It answers
  the resulting subject when the value is non-`nil`, like any other subject
  switch.
- `> expr` prints `expr` the way `println` does and answers `nil`. Inside an
  expression, `>` is comparison. The statement form applies at statement start.
- A continuation statement `$x, $y <- f(a); rest` is sugar for
  `f(a) { $x, $y -> rest }`; the bare `<- f(a); rest` uses a zero-parameter
  lambda. The names before `<-` are parameters without defaults; the call after
  it must be a name, ambient or dot call, something a trailing block can be
  appended to. `rest` is the rest of the enclosing block or program and becomes
  the call's last argument as a lambda. The continuation statement answers what
  the call answers; `rest` runs when and as often as the call invokes that
  lambda.
- A binding statement or binding list ends the block's answer as described in
  section 4.2. `<=` starts a loop label at statement start, described in section
  7.1.

## 7. Functions, Calls and Closures

### 7.1 Definitions and parameters

- A definition `f($x, $y = default) = body` stores a plain function under `&f`.
  A parameter is a `$x` or `&g` name or the wildcard `_`. Parameters are
  positional unless a default is written. A default expression is evaluated at
  call time in the call frame built so far, left to right, so a later default
  can read earlier parameters (`f($a, $b = $a + 1)`). Duplicate parameter names
  are a syntax error.
- Missing parameters without a default become `nil`; extra positional arguments
  are ignored.
- `_` is a wildcard parameter: it consumes one positional argument without
  binding a name. Multiple wildcards are allowed, and a wildcard cannot have a
  default.
- Named arguments are written `$param = value` or `&param = value` at the call
  site. Named arguments may appear in any order and are evaluated left to right
  together with positional arguments. A named argument binds its name in the
  call frame's own names whether or not a parameter has that name, so the body
  can read it; if a parameter has that name, the parameter is satisfied by it
  and does not consume a positional argument. Remaining parameters take
  positional arguments in order. A name supplied twice raises a runtime error.
  Builtins do not accept named arguments and raise a runtime error for them.
- A zero-argument call is written `f` without parentheses; `f()` is a syntax
  error, and a zero-parameter definition is written `f = body`.
- `f($x = initial) => body` defines and immediately calls a function; its value
  is the value of that call. Every parameter defaults to the name it shadows: a
  parameter written `$x = initial` starts with `initial`, and a bare parameter
  `$x` starts from the value `$x` has where the form is written. Because each
  parameter's default reads the same-named value in the frame built so far, a
  recursive call that leaves a parameter out carries the caller's current value
  for that name. The flattened `<= f($x = initial); rest` form is equivalent to
  `f($x = initial) => { rest }`; it names the loop, takes the rest of the
  enclosing block or program as its body, and MUST start a statement. In an
  expression, `<=` remains the comparison operator.
- A function call in tail position MUST use constant host stack space. This
  holds for definitions, callable values, loops and tail positions inside
  conditional branches.

### 7.2 Dynamic scope and callable values

- A direct call to a plain function `&f` extends the caller's frame with the
  parameters in `own` (dynamic scope). It leaves `bindings`, `ambient` and
  `subject` unchanged. A plain function called through a dot runs in the dot
  frame, so its free names see the receiver's scope and `self` is the receiver.
- Reading a function as a value (for example `&f` or `$e.&f`) wraps it in a
  callable value over the current payload and scope snapshot (the frame's own
  names over its `bindings`), with `&call` bound to the function. Calling that
  value opens its captured scope as a frame (the callable value is the subject
  and its scope is `bindings`) and invokes the value bound to `&call` there,
  with the value as `self`.
- Storing `&f` in a value and calling it later therefore preserves the scope
  snapshot from where the value was read; a direct call does not.
- A lambda literal `{ $x, $y -> body }` is sugar for the block
  `{ call($x, $y) = body }`: the current value with `&call` added to its scope.
  Its free names and `self` resolve in that captured value, not at the call
  site. A lambda written after a dot (`$e.{ ... -> body }`) closes over the
  receiver `$e`; a lambda passed as a trailing block argument is evaluated where
  the call is written, so it closes over the value at the call site.
- A lambda's body can invoke `call(...)` to call the same lambda again: the
  lambda value is the subject and its scope binds `&call`, so recursion follows
  the ordinary callable-value contract without a separate recursion form.
- A trailing block after a name, ambient or dot call is appended as a lambda
  argument. A block with an arrow header is that lambda; a plain block becomes a
  zero-argument lambda whose body is the block. Multiple trailing blocks are
  appended in order. The continuation form `$x, $y <- f(a); rest` is sugar for
  `f(a) { $x, $y -> rest }`; the bare `<- f(a); rest` uses a zero-parameter
  lambda. The rest of the block runs when and as often as the call invokes that
  lambda.

## 8. Calls, Dots, Paths and Modules

### 8.1 Call spellings

- `f` calls `&f` with no arguments; `f(args)` calls it with the written
  arguments; `^f(args)` calls the ambient name `&f`; `f $ x` appends the rest of
  the expression as the last argument. `f()` is a syntax error.
- `$xs.f(args)` evaluates a dot call in a frame on `$xs`; a trailing block is
  appended as the last argument.
- A call always goes through a name: an argument list written after an
  expression that is not a name is a syntax error (`cannot call an expression;
  give it a name, like `&h = ...`, and call `h``). Calling a name whose value is
  not callable (no plain function entry and no `&call` scope field, including
  `nil` for a missing name) raises a runtime error naming the value's type
  (`cannot call a value of type ...`).
- The callee name is resolved before the arguments are evaluated; arguments are
  evaluated left to right.

### 8.2 Dot forms

The dot forms are unified:

- `receiver.{ body }` runs `body` in a frame on `receiver`;
- `receiver.f(args)` is `receiver.{ f(args) }`;
- `receiver.$x` and `receiver.&f` read a name from a frame on `receiver`;
- `receiver.[i]` is `receiver.{ get(i) }`, a call of `&get` in that frame
  (section 9.2);
- `receiver.{ $y -> body }` is a lambda literal evaluated in the frame on
  `receiver`.

Evaluation order is receiver, then written values left to right in the caller's
frame, then the body in the new frame. A pure builtin dot call MAY omit building
a frame only when doing so is unobservable; user-visible results, hooks, errors
and lookup rules MUST match the frame model. A plain function called as a dot
method runs in the dot frame, so its free names see the receiver's scope and
`self` is the receiver. Reading a method as a value (`$e.&f`, `$xs.&map`) wraps
it in a callable value over the receiver's payload and scope with `&call`, so
the receiver's payload type is preserved. A receiver of `nil` resolves to the
current `self` (section 4.1), and `self` reads the frame's subject with its own
names over the subject's scope (section 4.1).

### 8.3 Write paths

A write path is evaluated as section 6.2 specifies. Each path step reads the
current level in the frame opened by the previous level. Field steps write a
field in an environment, rebuilding the environment; index steps use the
current frame's `get`/`set` methods; a call step defines a function field under
its `&name` and is valid only as the last step with `=`. `$e.$x += v`,
`$e.$x .= f` and `$e.f(params) = body` follow the same old-value and apply rules
as other binding sugar (`$e.f = body` defines a zero-parameter function field).
A leading index path uses the same `get` and `set` as a bare `[i]` entry, with
the leading index evaluated once.

### 8.4 Module paths

A module path expression is a relative path starting with `./` or `../`, written
without the `.frost` suffix and without a trailing `/` (those forms are syntax
errors; section 2.3). It evaluates to the value produced by the module at that
path.

- The host loader resolves the path against the directory of the code holding
  the expression: the entry program's directory at top level (or the
  interpreter's base directory set by the host), and the base directory of the
  module that defines the code. That base belongs to the code itself: a
  function or lambda defined in a module resolves its module paths against the
  defining module's base directory even when called later from another module.
- The loader receives `(base_dir, spec)` and returns `ModuleLoaded(ModuleSource)`
  with a canonical module id, the module's base directory and its source, or
  `ModuleFailed(message)`. A `ModuleFailed` message is reported as-is as a
  runtime error at the path expression.
- The reference CLI installs a filesystem loader: it tries `<spec>.frost` first
  and then `<spec>/<name>.frost`, where `name` is the last path segment; the
  file candidate wins when both exist. A candidate that exists but is not a
  regular file, a directory without the expected entry and a missing module are
  reported as runtime errors naming the tried paths. The CLI preloads module
  sources with `module_paths(source)` and answers the loader from a table keyed
  by base directory and path, because its filesystem API is asynchronous while
  evaluation is synchronous. The entry base directory is a script's directory,
  or the current directory for `-e` and standard input.
- A successfully evaluated module is cached per interpreter by canonical id and
  evaluated once; the cached value, of any type, is shared by later requests. A
  module id already on the evaluation stack is a circular import: a runtime
  error at the path expression (`circular module import: a -> b -> a`).
- A module body is evaluated as a block (section 4.2) in a fresh frame over the
  builtin environment: its `bindings` and `ambient` are empty, its subject is a
  pure empty `env`, and no caller or global bindings are visible. Its answer is
  the module's value: a module ending in name bindings answers an environment
  holding those bindings, an empty module answers an empty environment, and a
  module ending in an expression answers that value. Bindings made inside a
  module do not leak into the importing frame, and the module's own base
  directory resolves path expressions nested inside it.
- A syntax or runtime failure while parsing or evaluating a module is reported
  as `ModuleError(ModuleFailure)` located in the failing module's own source
  position. Each `ModuleFailure` crossed records `spec` (the importing path
  expression as written), the resolved canonical `module_id`, the importing
  path expression's `position` and the `cause`, possibly another `ModuleError`.
  Rendering emits one ``cannot load module `<spec>` (`<id>`) at line L`` line
  per crossed module (with `` in module `<name>` `` when the importing path
  expression is inside a module), followed by the cause's own diagnostic, source
  snippet and preserved call trace; `FrostError::message` summarizes the chain
  on one line. An unfinished source construct is a syntax error at its
  end-of-input position, or at the opening quote for an unterminated string,
  reported in the module's own source like any other syntax error. Loader
  failures and circular imports remain runtime errors reported at the importing
  path expression.
- An interpreter created without a loader reports that module paths are
  unavailable (``cannot load module `<spec>`: this interpreter has no module
  loader``). A host installs a loader with `Interpreter::with_loader` and sets
  the entry directory with `Interpreter::set_base_dir`.

## 9. Standard Environment and Hooks

### 9.1 Builtins

The standard environment provides the following builtins under their `&` names
in the shared builtin table that every lookup falls back to. A builtin called
through a dot takes the receiver as the frame's subject; a plain call takes the
subject of the frame that wrote it. Builtins accept positional arguments only;
a named argument raises a runtime error.

- **Output and failures**: `print` takes one argument, writes its rendered text
  and answers `nil`; `println` takes zero or one argument, writes the text and
  a newline and answers `nil`. `fail($message)` renders its one argument, stores
  the text in the interpreter's error slot and answers `nil`; `why` takes no
  arguments and answers the slot text, or `nil` when no failure was recorded,
  leaving the slot unchanged.
- **Files**: `read_text($path)` answers the file text as a string;
  `write_text($path, $text)` writes the text and answers `nil`;
  `exists($path)` answers a boolean; `read_dir($path)` answers a vector of entry
  names as strings. They use synchronous host calls on the `native` and `wasm`
  backends; wrong argument shapes and filesystem failures raise runtime errors.
- **Values**: `str` answers the rendered text of its receiver as a string; `type`
  answers the receiver's type name (`nil`, `bool`, `number`, `string`, `vector`,
  `map`, `env`, `task`); `length` and `is_empty` accept strings, vectors and
  maps; equality and ordering use the operators of section 5.2.
- **Vectors**: `get`, `set`, `push`, `pop`, `peek`, `concat`, `slice`, `take`,
  `drop`, `rev`, `join`, `map`, `filter`, `fold`, `each`, `sort`, `sort_by`,
  `contains`, `make`, `makei`, `singleton` and `range`. `get` accepts any integer
  index and answers `nil` when the index is negative or out of range; `set` and
  `slice` require non-negative, in-bounds indices; `push($x)` appends one
  element and `concat($other)` concatenates another vector, both answering a
  new vector; `pop` answers the vector without its last element and `peek`
  answers its last element, both `nil` on an empty vector; `take`/`drop` clip;
  `rev` reverses; `join($separator)` joins the vector's string elements; `map`
  and `filter` call their callback with the element; `fold` calls
  `f($acc, $item)`; `each` runs its callback for its effects and answers `nil`;
  `sort` orders by section 3.3 and is stable; `sort_by` evaluates its key
  function once per element and is stable; `contains` uses `==` (including an
  env's `&key`); `make($n, $x)` repeats `$x`, `makei($n, &f)` calls `f($i)`,
  `singleton($x)` makes a one-element vector, and `range($start, $end)` is an
  integer vector from `$start` (inclusive) to `$end` (exclusive). `make`, `makei`
  and `range` refuse more than the documented item limit with a runtime error.
- **Maps**: `get`, `set`, `remove`, `merge`, `keys`, `values`, `contains`,
  `is_empty`, `length`, `each`, `fold`, `map` and `filter`. Keys are normalized
  as in section 3.2 and iterate in sorted key order (`keys` answers the string
  keys); `get` answers `nil` for a missing key; `set` answers the updated map;
  `remove` answers the map without the key; `merge($other)` lets `$other`'s
  entries win; `map` and `filter` call their callback with `f($key, $value)`, the
  key being a string, and keep the same key set or the matching entries; `fold`
  calls `f($acc, $key, $value)`; `each` runs its callback for its effects and
  answers `nil`; `contains` tests whether a key is present after normalization.
- **Strings**: `length`, `get`, `slice`, `take`, `drop`, `rev`, `concat`,
  `split`, `trim`, `trim_start`, `trim_end`, `to_upper`, `to_lower`,
  `has_prefix`, `has_suffix`, `replace`, `replace_all`, `repeat`, `contains` and
  `parse_number`. Lengths, indices and slices count code points; `get` answers a
  one-character string or `nil` when the index is negative or out of range;
  `slice` requires an in-bounds range `0 <= start <= end <= length`; `take` and
  `drop` clip; `rev` reverses; `concat` (like `+`) concatenates two strings;
  `split` splits on a separator and an empty separator splits into code points;
  `trim`, `trim_start`, `trim_end`, `to_upper` and `to_lower` transform the
  receiver; `has_prefix` and `has_suffix` test affixes; `replace` replaces the
  first occurrence and `replace_all` every occurrence; `repeat` takes a
  non-negative integer; `parse_number` ignores surrounding whitespace and
  answers a number or `nil` on failure; `contains` is a substring test.
- **Numbers**: arithmetic, `abs`, `ceil`, `floor`, `round`, `trunc`, `sqrt`,
  `signum`, `is_nan`, `is_inf`, `is_finite`, `min`, `max` and `clamp`. Numeric
  methods take numbers and validate their argument shapes.
- **JSON**: `json_parse($text)` parses JSON text into data: objects become maps
  with string keys, arrays become vectors, `null` becomes `nil`, and booleans,
  numbers and strings keep their JSON meaning. Malformed JSON and wrong argument
  shapes raise runtime errors. `json_stringify($value)` renders a data value as
  JSON text, with maps as objects and vectors as arrays; environments,
  functions, tasks and non-finite numbers are not JSON data and raise a runtime
  error.

### 9.2 Protocol hooks

A scope may bind hooks that extend a value. Hooks live under `&` names in the
value's scope overlay; source defines them with definitions (`str = ...`,
`key = ...`, `add($o) = ...`, `sub($o) = ...`, `mul($o) = ...`,
`div($o) = ...`, `mod($o) = ...`, `neg = ...`, `call(...) = ...`,
`get($i) = ...`, `set($i, $v) = ...`), which bind `&str`, `&key`, `&add`,
`&sub`, `&mul`, `&div`, `&mod`, `&neg`, `&call`, `&get` and `&set`
respectively. A scope without such a name has no hook. `&str`, `&key`, `&add`,
`&sub`, `&mul`, `&div`, `&mod`, `&neg` and `&call` are read from the value's own
scope overlay; `&get` and `&set` are resolved by normal lookup in the current
frame (section 4).

| Hook | Invoked by | Arguments | Answer |
| --- | --- | --- | --- |
| `&str` | rendering for display, interpolation, `?{...}`, nested values and map-key normalization | none | MUST be a string |
| `&key` | `==`, `!=`, ordering, `sort`, `sort_by`, and vector `contains` on a pure `env` | none | any value (env keys are followed) |
| `&add`, `&sub`, `&mul`, `&div`, `&mod` | binary arithmetic fallback (section 5.1) | the right operand | any value |
| `&neg` | unary `-` fallback on a non-number (section 5.1) | none | any value |
| `&call` | calling a value whose scope binds it | the call's arguments | any value |
| `&get` | `[i]`, `receiver.[i]` and path index reads | the index | any value |
| `&set` | `[i] = v` and index writes along paths | the index and the new value | the new subject of the frame |

Hooks are ordinary callables and follow the call rules of section 7. For every
hook except `&call`, the interpreter passes the positional arguments listed
above and never named ones; calling a callable value forwards the call's
arguments to `&call`. Missing parameters take their default or `nil`, extra
positional arguments are ignored, and a parameter default runs in the hook
frame. Unless stated otherwise a hook runs in a frame opened on the value: the
value is the subject and `self`, its scope is `bindings`, and the caller's names
are the ambient. A hook slot holding a value that cannot be called raises the
runtime error `` `&<name>` must be callable, got <type> ``; an error raised by a
hook propagates unchanged to the operation that invoked it.

- **`&str`**: Rendering a value calls a custom `&str` in its scope with no
  arguments. The answer MUST be a string; any other answer raises the runtime
  error `` `&str` must answer a string, got <type> ``. An environment without a
  custom `&str` renders as `<env>`, and a custom `&str` replaces the display
  form of any payload. Rendering that nests through `&str` past the render depth
  limit (section 10) raises `` `&str` renders too deeply; does it render
  `self`? ``. The shared builtin `str` is not a custom hook, and the host-facing
  `Value::display` does not run Frost code.
- **`&key`**: Only a pure `env` payload takes part in equality and ordering
  through `&key`; a data payload keeps its intrinsic equality and ordering even
  when its scope binds `&key`. The key may be any value, and a key that is
  itself an env is followed through its own `&key`. A chain past the comparison
  depth limit raises the runtime error `` `&key` is nested too deeply; does it
  return itself? ``, and nested collection comparison past the same limit
  reports `` comparison is nested too deeply; a `&key` may return itself ``. An
  env whose chain reaches no `&key` is never equal to anything and cannot be
  ordered; ordering reports `` `<op>` needs an env with a `&key` hook to compare
  by, and this env has none ``. Data payloads ignore `&key`; raw functions and
  `NaN` follow section 3.3. `==` and `!=` never call arithmetic hooks.
- **`&add`, `&sub`, `&mul`, `&div`, `&mod`**: The built-in operation applies
  whenever both payloads match a supported shape (section 5.1), even when the
  left value carries scope hooks; the right operand's hooks are never consulted.
  Otherwise the left operand's hook is called with the right operand as its only
  positional argument and its answer is the operator's answer. With no hook, `+`
  reports `` `+` expects two numbers, two strings, or two vectors, got <left> and
  <right> `` and `-`, `*`, `/`, `%` report `` `<op>` expects two numbers, got
  <left> and <right> ``. Division or remainder by zero remains a runtime error.
- **`&neg`**: A numeric payload is negated directly even when its scope binds
  `&neg`. For any other value the hook is called with no arguments and its
  answer is the answer of unary `-`; without a hook, `-` reports
  `` `-` expects a number or a `&neg` hook, got <type> ``.
- **`&call`**: A value is callable when its payload is a plain function or
  builtin, or when its scope binds `&call` (section 3). Calling a callable value
  opens its scope as a frame (the value is the subject) and invokes the value
  bound to `&call` with the call's arguments; if that value is itself callable
  through its own `&call`, the chain is followed the same way until a plain
  function or builtin runs. The answer of the chain is the call's answer. Calling
  a value that is not callable reports `` cannot call a value of type <type> ``;
  a `&call` slot holding a non-callable value reports
  `` `&call` must be callable, got <type> ``.
- **`&get` and `&set`**: `[i]`, `receiver.[i]` and path index reads lower to a
  call of `&get` with the index, and `[i] = v` and path index writes lower to a
  call of `&set` with the index and the new value. Both are resolved by normal
  lookup in the current frame, so a definition in an enclosing frame or in a
  subject's scope takes precedence over the shared builtins, and a value's own
  `get`/`set` answers indexing in frames on that value. The answer of `&set`
  becomes the frame's new subject (section 4.1). The shared builtin `get` takes
  one positional argument: on a string or vector it requires an integer index
  and answers the character or element, or `nil` when the index is missing,
  negative or out of range; on a map it normalizes the key as in section 3.2 and
  answers `nil` for a missing key. The shared builtin `set` takes an index and a
  value: on a vector it requires a non-negative integer index inside the vector
  and answers the updated vector; on a map it normalizes the key and answers
  the updated map with that key set. Wrong receiver types, indices, arities or
  named arguments to the shared builtins raise runtime errors naming `get` or
  `set`.

The interpreter-followed chains `&str` rendering and `&key` resolution are
bounded by the limits of section 10 and MUST raise a runtime error instead of
overflowing the host stack. Other hook recursion, such as an `&add` that applies
`+` to `self`, is ordinary Frost recursion and follows the same call and stack
rules as any other program.

### 9.3 Recoverable failures and the error slot

- Recoverable operations answer a non-nil value on success and `nil` on failure.
  An operation that can fail and has no meaningful result MUST answer a non-nil
  success value, such as `true`, rather than `nil`.
- The interpreter keeps one error slot, initially empty. `fail` and failed
  asynchronous operations write it (section 11); a later failure overwrites the
  earlier text. Successful operations, `why` and pattern matching do not clear
  it, and reading `why` leaves it unchanged.
- `why` answers the slot text, or `nil` when the slot is empty. It is the
  diagnostic of the most recent recoverable failure, not the cause of every
  `nil` value.
- Builtins that use `nil` for absence (`get`, `pop`, `peek`, `parse_number`) do
  not write the slot. `fail` is how a program records a reason before answering
  `nil`. Runtime errors are raised only by the interpreter and builtins; when
  `Interpreter::render_error` renders a runtime error while the slot holds text,
  it appends that text as a `last failure: <text>` line (section 10).

## 10. Errors, Rendering and Resource Limits

The public error model has three cases:

- `SyntaxError(Position, String)`: malformed or unfinished source at a source
  position;
- `RuntimeError(Position, String, CallTrace)`: evaluation failed at a source
  position, with the call trace captured when the error was raised;
- `ModuleError(ModuleFailure)`: loading a module failed across one or more
  module boundaries; `ModuleFailure` holds `spec`, `module_id`, `position` and
  `cause`.

Positions are one-based line and column values and also record which source
they belong to: the top-level source of an `eval_async`, or a registered module
source. `FrostError::message` produces a one-line summary: `syntax error: line
L, column C: ...` or `runtime error: line L: ...`. `FrostError::render(source)`
adds the quoted source line and a caret under the column for a position in the
top-level source, then the error's `call trace:` section when its trace has
frames; a module position renders as its message and trace without a source
snippet. For a `ModuleError`, `render` emits one module header per crossed
boundary followed by the cause's own rendering and trace, without module source
snippets. `FrostError::call_trace()` returns the trace attached to a runtime
error (the cause's trace for a module error), or `CallTrace::empty()` for
errors without one. A `ModuleError`'s `message` summarizes the crossed modules
and their cause on one line. `Interpreter::render_error(error, source)` renders
an error against the source it belongs to, quoting a registered module's own
source with its canonical id above the snippet and resolving every module
source in a load chain. For a runtime or module error, when the interpreter's
failure slot holds a record, `render_error` appends a `last failure: <text>`
line after the rendered diagnostic, followed by `last failure trace:` when that
failure's trace has frames; `message` does not read the slot. `FrostError`
implements `Show` with the same text as `message`.

A `CallTrace` holds `frames` (the active calls from the innermost frame
outward), `omitted` (outer frames beyond the trace limit) and `task` (the
spawned task id, `0` for the root task). Each `CallFrame` names the called
function without the leading `&` sigil, a host callback label such as `callback`
or `spawn body`, or an async operation name, and carries the call's `Position`
and the canonical `module_id` when the call site belongs to a module source. A
tail call replaces the current frame instead of adding one, matching
constant-stack tail calls. A trace keeps at most the 32 innermost frames; frames
beyond that are counted as omitted. The failing call's own frame is omitted when
its position is the error position, because the error already names that
location. `CallTrace::empty()` is the empty trace.

A `call trace:` section renders after the diagnostic when a runtime error has
non-empty frames, or `call trace (task N):` for a spawned task. Each frame
renders as `  in <name> (line L)`, with ` in module` and the module id in
backticks appended when the call position belongs to a module source (for
example, `` in module `lib` ``); omitted outer frames add a final
`  ... <count> more call(s)` line. Host function failures raised in raise mode
are anchored at the host call site and carry the trace of the enclosing Frost
calls.

Recoverable failures record a reason and the trace active when they were
recorded in the failure slot, and a failed task transfers both with its reason.
When `render_error` renders `last failure: <text>`, a non-empty trace for that
failure follows as `last failure trace:` (or `last failure trace (task N):`)
with the same frame lines. The `why` text itself remains the reason only.
`Interpreter::last_trace()` returns the trace of the most recent runtime failure
of the current evaluation, including recoverable failures; it is empty when
there is none.

Runtime errors include, at least: calling a non-callable value, a non-callable
hook slot, wrong argument shapes where a builtin requires a shape, invalid
types, index or slice bounds where checked, division by zero, invalid
comparisons, cyclic or overly deep comparison keys, duplicate named arguments,
module loading failures, resource-limit failures and failed host operations.
Env pattern field evaluation that raises an evaluation error is a runtime error
(section 5.3). Hook errors propagate unchanged (section 9.2).

An implementation MAY enforce documented limits on collection sizes, traversal
depth, rendering depth and other interpreter-followed chains, but MUST report
exceeding such a limit as a runtime error rather than crash the host. Ordinary
Frost recursion, including recursion through a hook, is not bounded by these
limits and may exhaust the host stack like any other program. The reference
implementation enforces these limits:

- `make`, `makei` and `range` refuse to create more than 1,000,000 items;
- structural equality/ordering and `&key` chains stop at comparison depth 100;
- rendering through `&str` stops at render depth 64.

Message texts beyond the formats above and the errors named in this section are
implementation-defined.

## 11. Async Operations and Tasks

Frost exposes asynchronous functionality through explicit continuations. Async
operations are ordinary builtins in the shared builtin table; hosts may also
register asynchronous host functions through the embedding API (section 12).

- An async operation takes a trailing continuation argument. Frost writes it
  with a continuation statement: `$value <- op(args); rest` is sugar for
  `op(args) { $value -> rest }`. The evaluator remains synchronous. The call
  expression answers `nil` immediately, and when the asynchronous work
  completes its continuation runs with the result. Ordinary Frost expressions
  and callback builtins such as `map`, `filter`, `fold`, `each` and `sort_by`
  stay synchronous; after an asynchronous operation, write the following steps
  in the continuation block reached through `<-`.
- Async work runs on MoonBit's single-threaded cooperative async runtime. Frost
  code between host suspension points runs atomically; there is no separate
  Frost event loop.
- `Interpreter::eval_async(source)` is the interpreter's public evaluation
  entry point. It establishes a MoonBit task group, runs the program and waits
  for all pending host operations and spawned task work. It answers the root
  task's final continuation value, or the initial program value when no
  continuation ran. An unfinished Frost task whose host work has ended does not
  by itself keep the task group alive, so continuations waiting on it do not
  run. Budgets configured on the interpreter are reset at the start of each
  evaluation.
- A successful operation resumes its continuation with the result. A failed
  operation records its reason in the calling task's error slot and resumes the
  continuation with `nil`, so `why` observes the failure. Operational errors use
  the operation's rendered failure text.
- `spawn($body)` starts a structured-concurrency Frost task and answers an
  opaque handle of type `task`, displayed as `<task>`, not data, never equal and
  not orderable. `$body` is called in the caller's frame with one completion
  callback parameter, conventionally `&k`; calling `k(value)`, or `k()` for
  `nil`, records the task's result. Calling `k` with more than one argument
  reports a runtime error in the task; calling it twice or after the task
  finished is ignored. A spawned task is a child of the task that spawned it;
  top-level spawned tasks are independent roots rather than children of a
  parent task.
- A task completes only after its body result is recorded with `k` and all of
  its children have completed. With no unfinished children it completes
  immediately. A body that returns without calling `k` leaves the task running,
  and a failing child can still fail it. A body that records `nil` through `k`
  while its own error slot holds text, or raises a runtime error, fails the
  task at once and cancels its unfinished children with `task cancelled`. If any
  child fails, its failure reason is transferred to the parent, which cancels
  its remaining children and fails in turn, even if its body already called `k`,
  propagating to its own parent. A cancelled child counts as an ordinary
  completion and does not fail its parent. Spawning a child after the task's
  callback ran or after it finished raises the runtime error `` `spawn` cannot
  add a child after its task stopped accepting them ``.
- The task method `$task.wait` waits for the task and resumes its continuation
  with the result, usually written `$result <- $task.wait; rest`. A task that
  finishes with `nil` while its own error slot holds text, or raises a runtime
  error, transfers its failure reason to the waiting task and yields `nil`.
  Waiters can bound the wait with `$task.wait_timeout($ms)` or the interpreter's
  `timeout_ms` budget. Tasks share the interpreter's output buffer.
- `$task.cancel` fails a not-yet-completed task with reason `task cancelled`,
  cancels its pending host operation and waits, marks pending waits inactive,
  recursively cancels child tasks and wakes waiters with `nil`; cancelling a
  completed task is a no-op. Cancellation is cooperative: it takes effect at
  suspension points and before a queued continuation runs, never in the middle
  of synchronous Frost code.
- `$task.wait_timeout($ms)` waits like `$task.wait`, but if the task has not
  completed after `$ms` non-negative integer milliseconds it resumes with `nil`
  and records `wait timed out` in the waiting task's error slot; it does not
  cancel the task.
- `wait_any($tasks)` takes a non-empty vector of task handles and resumes when
  the first task completes. A successful completion resumes with that task's
  value; if that task failed, the waiter receives `nil` and the failure reason
  is transferred to the waiting task's error slot. Empty vectors and non-task
  elements are runtime errors. A successful task whose value is `nil` resumes
  with `nil` without recording a failure.
- `wait_all($tasks)` takes a vector of task handles and resumes after every task
  completes. A successful wait resumes with a vector holding each task's value
  in input order; an empty vector resumes immediately with `@{}`. If any task
  failed, the wait still waits for every task, then resumes with `nil` and
  transfers the failure reason of the first failed entry in input order to the
  waiting task's error slot. Non-task elements are runtime errors.
- A task whose body has run its completion callback, or that has finished, does
  not register further waits or continuations; wait operations called from such
  a task answer `nil` without waiting.
- Every interpreter includes callback-style async operations in the shared
  builtin table; they take the continuation as their last Frost argument, and
  wrong argument shapes and operational failures resume with `nil` and set the
  error slot:
  - `sleep($ms)` waits for `$ms` non-negative integer milliseconds on MoonBit's
    async timer and resumes its continuation with `nil`.
  - `yield` yields once to MoonBit's async runtime and resumes its continuation
    with `nil`.
  - `run_process($command, $args)` runs a child process with empty stdin,
    collects its stdout and stderr, and resumes with an env whose `$code`,
    `$stdout` and `$stderr` fields hold the exit code and decoded streams;
    `$args` is a vector of strings.
  - `http_get($url)` performs an HTTP GET and resumes with an env whose
    `$status` and `$body` fields hold the response status code and decoded
    response text.

## 12. Host Embedding Interface

The MoonBit package exposes an interpreter for embedding Frost in host
applications. This section specifies the reference embedding API.

### 12.1 Interpreters and capabilities

- `Interpreter::new()` installs the full standard environment, including
  filesystem, process and HTTP builtins, and no module loader.
- `Interpreter::with_loader(loader)` installs the full standard environment and
  resolves module paths through `loader : (String, String) -> ModuleLoad`.
  `ModuleLoad` is `ModuleLoaded(ModuleSource)` or `ModuleFailed(String)`;
  `ModuleSource::new(id, base_dir, source)` supplies the canonical id, base
  directory and source text. `Interpreter::set_base_dir(dir)` sets the entry
  base directory.
- `Interpreter::builder()` starts with only the pure language builtins. A
  builder defaults to no module loader, base directory `"."`, no custom
  functions and no budgets. Builder methods return the builder:
  - `with_loader(loader)`, `with_base_dir(dir)`;
  - `allow_filesystem()` for unrestricted filesystem builtins,
    `allow_filesystem_in(root)` to restrict paths to `root`,
    `allow_process()`, `allow_process_commands(commands)`, `allow_http()`,
    `allow_http_hosts(hosts)` and `allow_all()`;
  - `add_function(name, function)`, `add_async_function(name, function)`,
    `add_context_function(name, function)` and
    `add_async_context_function(name, function)`;
  - `host_error_mode(mode)`, `step_limit(steps)`, `timeout_ms(ms)`;
  - `build()`.
- Capability availability is fixed when the interpreter is built. A builtin not
  granted by the builder behaves as a missing name (`nil`).
- `module_paths(source)` returns the module path tokens written in `source`, in
  order of appearance, raising `FrostError` on a lexical error;
  `module_path_locations(source)` returns the same tokens paired with the
  `Position` where each path starts. A host that preloads module sources uses
  them to find every module a source can reach.
- `allow_filesystem_in(root)` normalizes separators and `.`/`..` and checks
  lexical containment; a path outside the root raises the runtime error
  `` `<name>` path `<path>` is outside the allowed filesystem root `<root>` ``.
  It also inspects existing path components below the root and rejects any
  symbolic link there with the runtime error `` `<name>` path `<path>`
  traverses a symbolic link inside the allowed filesystem root `<root>` ``; the
  root path itself is trusted and not inspected.
- `allow_process_commands(commands)` permits only exact command strings in
  `run_process`; any other command resumes with `nil` and records the reason
  `` `run_process` command `<command>` is not allowed by this interpreter ``.
  Command matching performs no path or basename normalization.
- `allow_http_hosts(hosts)` permits only absolute `http://` and `https://` URLs
  whose host is in `hosts`, matched ASCII case-insensitively, with ports ignored
  and URLs containing userinfo rejected. Any other URL resumes with `nil` and
  records the reason `` `http_get` URL `<url>` is not allowed by this
  interpreter ``.
- Calling `allow_process()` or `allow_http()` after a restricted allowlist
  restores unrestricted access; `allow_all()` does the same for both and for
  filesystem access.

### 12.2 Host functions

- `HostFunction` has type `(Array[Value]) -> Result[Value, String]` and is
  registered under `&name` without the `&`; it receives the positional arguments
  the call wrote. By default `Err(reason)` raises a runtime error at the call
  site.
- `HostAsyncFunction` has type
  `async (Array[Value]) -> Result[Value, String]` and is called through the
  explicit continuation protocol; it receives the positional arguments without
  the trailing continuation. `Err(reason)` records the reason in the calling
  task's error slot and resumes the continuation with `nil`.
- `HostContextFunction` and `HostAsyncContextFunction` receive a `HostCall`
  whose public `receiver` field is the effective receiver (`self`): the dot's
  value for a dot call, or the calling frame's current subject for a plain call.
  Its `arguments` field holds the positional arguments, excluding the
  continuation for asynchronous functions.
- `HostErrorMode` selects how a synchronous host function's `Err(reason)` reaches
  Frost. `HostErrorMode::Raise`, the default, raises a runtime error at the call
  site. `HostErrorMode::Recoverable` records `reason` in the calling task's error
  slot, readable through `why`, and answers `nil`. Asynchronous host functions
  always record the reason and resume with `nil`; MoonBit errors raised by an
  asynchronous host function are converted to that reason.
- A host function may replace a standard builtin of the same name.

### 12.3 Host values and JSON

- `Value` is opaque to hosts and supports `Value::nil`, `Value::boolean`,
  `Value::number`, `Value::string`, `Value::from_array`, `Value::from_map` and
  `Value::from_env`, plus accessors `as_string`, `as_number`, `as_bool`,
  `as_vector`, `as_map`, `as_env`, `get_field`, `is_callable`, `is_truthy`,
  `is_nil`, `type_name` and `display`. Environment entries use the language
  spellings `$x` and `&f`.
- `Value::to_json` converts `nil`, booleans, finite numbers, strings, vectors
  and maps recursively to `moonbitlang/core/json` values and answers `None` for
  environments, functions, tasks and non-finite numbers. `Value::from_json`
  converts JSON objects to maps, arrays to vectors, strings, numbers and
  booleans to the corresponding data values, and JSON `null` to `nil`.
  `Value::to_json_string` renders JSON text or answers `None` when the value is
  not JSON data; `Value::from_json_string` parses JSON text or answers `None`
  when the text is invalid.

### 12.4 Evaluation, budgets and rendering

- `Interpreter::eval_async(source)` evaluates a program, raising `FrostError`
  on failure and returning the root task's value. Top-level names, modules, the
  error slot and the buffered output persist across calls on the same
  interpreter until the host replaces or drains them.
- `check_source(source)` checks that `source` is lexically and syntactically
  valid without evaluating it, raising `SyntaxError` on the first problem.
- `Interpreter::take_output()` returns and clears the text written by `print`
  and `println`. `Interpreter::set_output_sink(sink)` installs or clears a
  streaming receiver: while installed, each `print`/`println` call passes its
  rendered text chunk to `sink` (without a newline except for `println`'s own
  chunk) and `take_output()` answers the empty string.
  `Interpreter::display(value)` renders a value in the
  interpreter, running any `&str` hook and raising if it fails;
  `Interpreter::render_error(error, source)` renders an error with the source
  line and caret, the error's attached call trace, and the `last failure` line
  and trace (section 10). `FrostError::call_trace()` reads the trace attached to
  a runtime error, or returns `CallTrace::empty()` for errors without one.
- `Interpreter::last_trace()` returns the `CallTrace` recorded for the most
  recent runtime failure, including recoverable failures, of the current
  evaluation, or `CallTrace::empty()` when there is none.
- `Interpreter::cancel()` requests cooperative cancellation of the current
  evaluation; the next evaluation step raises `evaluation cancelled`.
- Budgets bound one evaluation and raise runtime errors when exceeded:
  - `step_limit(steps)` limits evaluator steps; exceeding it reports
    `evaluation step budget exceeded` at the node being evaluated.
  - `timeout_ms(ms)` limits wall-clock time, covering evaluator steps and
    pending asynchronous host operations; exceeding it reports
    `evaluation timed out after N ms` and cancels pending asynchronous host
    operations. The error is anchored at the last evaluated node of the root
    task, or at its pending wait or async operation when the timeout interrupts
    a suspended operation.
  - A negative limit removes that budget; each `eval_async` resets the step,
    timeout and cancellation state.
- `ModuleLoader`, `ModuleLoad`, `ModuleSource`, `FrostError` and all `Value`
  methods are public; the remaining types in this section are exposed through
  the builder and interpreter methods.
