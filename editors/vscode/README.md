# Frost for VS Code

Language support for [Frost](https://github.com/amistozy/frost), a small
dynamically typed language with first-class environments and immutable data.

## Features

- TextMate syntax highlighting for Frost source files (`.frost`).
- Bracket, quote and comment configuration, including `Ctrl+/` toggling of
  `//` line comments.
- Syntax diagnostics in the Problems panel and as wavy underlines. The
  extension runs the configured Frost CLI as
  `<executable> check --json -` with the current buffer on standard input and
  never edits the document.

## Requirements

Syntax diagnostics require a `frost` CLI whose `check` command supports
`--json`. A native CLI can be built from the Frost repository:

```text
moon build cmd/main --target native --release
```

Tagged Frost releases also attach prebuilt native CLI archives
(`frost-<version>-linux-x64.tar.gz`, `frost-<version>-macos-arm64.tar.gz`,
`frost-<version>-windows-x64.zip`) and a VS Code extension package
(`frost-language-<version>.vsix`) on the
[Releases](https://github.com/amistozy/frost/releases) page.

## Configuration

- `frost.executable`: path or command name of the Frost CLI. The default is
  `frost`. Set it to the absolute path of the built native CLI (for example
  `_build/native/release/build/cmd/main/main.exe` on Windows).
- `frost.arguments`: extra arguments placed before `check --json -`. Leave
  this empty for the native CLI. When the workspace root is the Frost
  repository, `frost.executable` can be set to `moon` and `frost.arguments`
  to `["run", "cmd/main", "--"]`.

Use the Extensions view's `...` menu and `Install from VSIX...` to install a
downloaded extension package.
