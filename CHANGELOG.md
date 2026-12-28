# Changelog

All notable changes to Frost are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0]

### Added

- Frost language runtime: persistent environments, vectors and maps, UCS-style
  pattern matching and conditionals, dynamic-scope functions and closures,
  module loading, and recoverable failures (`fail` / `why`).
- Built-in filesystem, process and HTTP operations, plus explicit-continuation
  async operations: `sleep`, `yield`, `spawn`, task waits, `run_process` and
  `http_get`.
- Host embedding API via `Interpreter::builder()`, including capability grants,
  filesystem root restriction, synchronous and asynchronous host functions with
  call context, recoverable host error mode, resource budgets and JSON helpers.
- Command-line interface (`frost FILE`, `frost -`, `frost -e SOURCE`), golden
  CLI battery, examples runner and runnable host embedding demo.
- VS Code syntax highlighting and cross-platform CI for Linux, macOS and
  Windows.

[Unreleased]: https://github.com/amistozy/frost/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/amistozy/frost/releases/tag/v0.1.0
