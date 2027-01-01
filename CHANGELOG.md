# Changelog

All notable changes to Frost are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.0] - 2027-01-01

### Added

- Added a release workflow: pushing a `v*` tag builds the native `frost` CLI
  on Linux, Windows and macOS and attaches the archives plus `SHA256SUMS.txt`
  to the GitHub Release. The workflow also packages the VS Code extension as
  `frost-language-<version>.vsix` and attaches it; the extension version now
  matches the release version. Linux and Windows gate the release in
  `.github/workflows/release.yml`, while `.github/workflows/release_macos.yml`
  builds the macOS archive separately and attaches it when a hosted macOS
  runner is available, so macOS capacity shortages do not block the other
  assets. `.github/workflows/check_macos.yml` runs macOS checks as a separate
  workflow, and `.github/workflows/retry_unassigned.yml` retries once when
  every failed job in a macOS run was cancelled before a runner started. The
  release workflows can also be run manually for an existing tag.
- The VS Code extension can run the current Frost buffer (`Frost: Run File`)
  or the selected text (`Frost: Run Selection`). The source is piped to the
  configured CLI as `<executable> -` with the Frost file's directory as the
  working directory, so the buffer does not need to be saved first; output and
  stderr stream to a `Frost Run` output channel.
- Module-aware checking and editor navigation: `frost check` resolves and
  parses every module reachable through module path expressions, reporting
  missing modules, module syntax errors and circular imports; `--no-modules`
  restricts it to the input source, and `check --json` reports module failures
  as kind `module` at the import expression. The VS Code extension uses
  `check --json --no-modules -` for fast per-file live diagnostics and resolves
  module paths with Go to Definition (`F12` or Ctrl+click) to the resolved
  module file. Module load errors now report normalized paths using the base
  directory's separator style. Added `module_path_locations(source)` to the
  host API.
- Added `examples/ucs_handler.frost`, a compact handler showing `if!`, pattern
  blocks, nested `and` splits, or-patterns and fallthrough.

### Changed

- The UCS and pattern words `is`, `and`, `then`, `as` and `with` are now
  reserved keywords rather than contextual identifiers and can no longer be
  used as bare names.
- UCS split points now put their own `else` inside braces as a final `; else`
  clause (`if { ...; else e }`, `and { ...; else e }`,
  `expr is { ...; else e }`); a trailing `else` after the outermost split is
  the whole expression's fallback and is allowed even when the split already has
  its own `else` (then it is unreachable). Brace-less shorthands carry no
  `else`. `if!` is parsed as sugar for an ordinary `if`; a top-level
  `if scrutinee is` is a `UcsPatternSplit` split directly, with the
  expression-level fallback stored separately, and the internal
  `CondAtom`/`CondIs` representation was removed.

### Fixed

- VS Code extension: single `|` in or-patterns is highlighted as an operator,
  and `with` is highlighted as a keyword.
- `if !cond` is now parsed as an ordinary `if` with unary negation; `if?` and
  `if!` require `if` and `?`/`!` to be adjacent.
- Module path expressions inside functions and lambdas defined in a module now
  resolve against the defining module's base directory when called later from
  another module, matching the loader preload table and `frost check`.

## [0.4.1]

### Added

- Added `frost check [--json] FILE|-`, which parses a program without
  evaluating or rewriting it; `--json` prints `{"ok":true}` or a syntax error's
  kind, line, column and message for editors. Added `check_source(source)` to the
  host API.
- The VS Code extension publishes diagnostics from `frost check --json -`
  (configurable with `frost.executable` and `frost.arguments`).

### Fixed

- VS Code extension: `Ctrl+/` now toggles `//` line comments on `.frost` files.

## [0.4.0]

### Added

- Added `json_parse($text)` and `json_stringify($value)` builtins for converting
  between JSON text and Frost data values.
- Added `wait_all($tasks)` async builtin: waits for every task and resumes with
  their values in input order, or with `nil` and the earliest input failure's
  reason; an empty vector resumes immediately with `@{}`.
- Added parser fuzzing and evaluator property tests, plus structured concurrency
  and JSON examples.

### Changed

- Breaking: spawned tasks are now structured: a task completes only after its
  completion callback has recorded its result and all of its child tasks have
  completed. A failing child cancels its siblings and fails its parent (and
  ancestors) even if the parent already called its callback; a cancelled child
  counts as an ordinary completion. Spawning a child after a task's callback
  ran or after it finished is a runtime error.
- Breaking: `wait_any($tasks)` now resumes with the winning task's value
  directly (or `nil` plus the error slot on failure) instead of an environment
  with `$task` and `$value` fields.
- Breaking: removed `FrostError::IncompleteInput` and
  `FrostError::is_incomplete()`. Input that ends while a construct is unfinished
  is now a `SyntaxError` at the end-of-input position (or at the opening quote
  for an unterminated string), so diagnostics render source snippets.

## [0.3.2]

### Added

- Added `examples/lambda_recursion.frost` and documented that a lambda is a
  callable env whose body can recurse with `call(...)`, without needing a named
  function or special recursive-lambda form.

### Changed

- Clarified the spawned-task completion contract: a task finishes only by
  calling its `&k` callback, failing, or being cancelled. A body that returns
  without calling `&k` leaves the task running; the runtime does not diagnose
  it, and if no host work remains its pending continuations simply never run.
  `wait_timeout` and `timeout_ms` bound waits.

### Fixed

- CLI module probing now reports any `realpath` or `read_text` failure as a
  module load failure instead of propagating non-OS errors.

## [0.3.1]

### Changed

- Reduced call trace bookkeeping overhead by storing active frames in
  depth-indexed parallel arrays and materializing `CallFrame` objects only when
  a failure snapshots the stack; call names strip their sigil at snapshot time
  instead of allocating on every call. Hot-path benchmarks are now within about
  0-3% of the pre-trace baseline instead of 10-19% slower.
- Documented the GCC 15 native-release workaround for the bundled core/x
  filesystem binding and wrapped the Linux CI compiler with
  `-Wno-error=incompatible-pointer-types`.

## [0.3.0]

### Added

- Runtime errors now carry a `CallTrace` (`RuntimeError(Position, String,
  CallTrace)`): bounded active call frames innermost first, tail calls replace
  frames, spawned tasks record their task id and call frames carry their module
  id. `CallTrace::empty()`, `FrostError::call_trace()`, `FrostError::render`
  and `Interpreter::render_error` render `call trace:` / `last failure trace:`
  sections; `Interpreter::last_trace()` exposes the most recent failure trace.
  Recoverable failures keep a reason and trace record in the error slot and
  transfer it across tasks.
- Structured module load failures: `FrostError::ModuleError(ModuleFailure)`
  keeps each crossed module's path expression, canonical id, importing position
  and cause (`FrostError`), preserving traces captured inside modules.
  Renderers emit one module header per boundary and quote the failing module's
  source instead of flattening nested diagnostics into a `RuntimeError`
  message.
- Process command allowlist via `allow_process_commands(commands)` and HTTP host
  allowlist via `allow_http_hosts(hosts)` (HTTP/HTTPS only, case-insensitive
  host matching, ports ignored, userinfo rejected). Restricted calls fail
  recoverably with `nil` and a `why` reason.

### Changed

- Breaking: `FrostError::RuntimeError` takes a third `CallTrace` payload and
  `FrostError::render` includes the attached call trace; `FrostError` also gains
  `ModuleError(ModuleFailure)` and module load failures now match it rather than
  `RuntimeError`; update pattern matches and render expectations.
- Restricted filesystem roots now reject symbolic links below the root so a
  link cannot escape the sandbox, in addition to lexical path containment;
  added cross-platform capability tests for symlink, process and HTTP
  restrictions.

## [0.2.0]

### Added

- Host embedding API via `Interpreter::builder()`: explicit capability grants,
  filesystem root restriction, synchronous and asynchronous host functions,
  call-context variants via `HostCall` (effective receiver and arguments),
  selectable recoverable host error mode, resource budgets (`step_limit`,
  `timeout_ms`, `output_limit`, `Interpreter::cancel`) and JSON conversion
  helpers (`to_json`, `from_json`, `to_json_string`, `from_json_string`).
- Runnable host embedding demo `cmd/host_demo`, discovery module loader support,
  and cross-platform host tests covering capabilities, budgets, error slots,
  timeout positions and JSON edge cases.
- Filesystem path normalization and lexical root containment checks for
  restricted interpreters, with dedicated whitebox tests.

### Changed

- Clarified runtime diagnostics: timeout errors include the budget in
  milliseconds and pending operation timeouts are anchored at the root task's
  last evaluated or suspended position; root continuation errors propagate.
- Expanded language and async coverage for named-argument dot calls,
  multi-value dot forms, finished-task waits and `eval_async` requirement
  diagnostics; removed unreachable evaluator, parser, token and lowering
  branches.
- Rewrote README and the language specification (including a new host
  embedding section), refreshed module metadata, keywords and description, and
  added this changelog.

## [0.1.0]

### Added

- Frost language runtime: persistent environments, vectors and maps, UCS-style
  pattern matching and conditionals, dynamic-scope functions and closures,
  module loading, and recoverable failures (`fail` / `why`).
- Built-in filesystem, process and HTTP operations, plus explicit-continuation
  async operations: `sleep`, `yield`, `spawn`, task waits, `run_process` and
  `http_get`.
- Command-line interface (`frost FILE`, `frost -`, `frost -e SOURCE`), golden
  CLI battery and examples runner.
- VS Code syntax highlighting and cross-platform CI for Linux, macOS and
  Windows.

[Unreleased]: https://github.com/amistozy/frost/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/amistozy/frost/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/amistozy/frost/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/amistozy/frost/compare/v0.3.2...v0.4.0
[0.3.2]: https://github.com/amistozy/frost/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/amistozy/frost/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/amistozy/frost/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/amistozy/frost/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/amistozy/frost/releases/tag/v0.1.0
