# Frost for VS Code

Language support for [Frost](https://github.com/amistozy/frost), a small
dynamically typed language with first-class environments and immutable data.

## Features

- TextMate syntax highlighting for Frost source files (`.frost`).
- Bracket, quote and comment configuration, including `Ctrl+/` toggling of
  `//` line comments.
- Per-file syntax diagnostics in the Problems panel and as wavy underlines.
  The extension runs the configured Frost CLI as
  `<executable> check --json --no-modules -` with the current buffer on
  standard input, checking only that buffer on open and after edits
  (debounced); saving does not trigger checks and imported modules are never
  read. Use `frost check FILE` for module-aware checking. It never edits the
  document.
- Module path expressions such as `./math` can be opened with Go to Definition
  (`F12` or Ctrl+click) to the resolved module file (`math.frost` or
  `math/math.frost`), using the same resolution rules as the CLI.
- `Frost: Run File` (the play button in the editor title, the editor context
  menu or the command palette) and `Frost: Run Selection` (editor context menu
  or command palette) run the current buffer or the selected text as
  `<executable> -`, stream output and standard error to the `Frost Run`
  output channel, and append the exit code on failure. The buffer is sent on
  standard input, so it does not need to be saved first. The working directory
  is the Frost file's directory (or the workspace folder for untitled
  documents), matching a file run's relative module resolution.
- `Frost: Stop Run` stops the active run and appends `[Frost stopped]` to the
  `Frost Run` channel; its editor actions only appear while a run is active.

## Requirements

Syntax diagnostics require a `frost` CLI whose `check` command supports
`--json` and `--no-modules`; the run commands require a CLI that reads a
program from standard input with `-`. A native CLI can be built from the Frost
repository:

```text
moon build cmd/main --target native --release
```

Tagged Frost releases also attach prebuilt native CLI archives
(`frost-<version>-linux-x64.tar.gz`, `frost-<version>-macos-arm64.tar.gz`,
`frost-<version>-windows-x64.zip`) and a VS Code extension package
(`frost-language-<version>.vsix`) on the
[Releases](https://github.com/amistozy/frost/releases) page.

## Testing

The extension tests use Node's built-in test runner and need no npm
dependencies. From the repository root:

```text
node --test editors/vscode/test/grammar.test.js editors/vscode/test/extension.test.js
```

The tests validate the TextMate grammar and exercise the check, Run File and
Run Selection command paths against fake VS Code and child-process objects.

## Configuration

- `frost.executable`: path or command name of the Frost CLI. The default is
  `frost`. Set it to the absolute path of the built native CLI (for example
  `_build/native/release/build/cmd/main/main.exe` on Windows).
- `frost.arguments`: extra arguments placed before
  `check --json --no-modules -` (diagnostics) or `-` (running). Leave this
  empty for the native CLI. When the workspace root is the Frost repository,
  `frost.executable` can be set to `moon` and `frost.arguments` to
  `["run", "cmd/main", "--"]`.

Use the Extensions view's `...` menu and `Install from VSIX...` to install a
downloaded extension package.
