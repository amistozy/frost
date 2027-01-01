'use strict';

const vscode = require('vscode');
const cp = require('child_process');
const path = require('path');
const fs = require('fs');

const CHECK_TIMEOUT_MS = 5000;
const DEBOUNCE_MS = 200;

let diagnostics;
let output;
let activeRun;
let runGeneration = 0;
let openChecksTimer;
const timers = new Map();
const generations = new Map();
const children = new Map();
let warnedMissing = false;

function configuration() {
  return vscode.workspace.getConfiguration('frost');
}

function firstWorkspaceFolder() {
  const folders = vscode.workspace.workspaceFolders;
  return folders && folders.length > 0 ? folders[0] : undefined;
}

function expandVariables(value) {
  const folder = firstWorkspaceFolder();
  if (!folder) {
    return value;
  }
  return value.replace(/\$\{workspaceFolder\}/g, folder.uri.fsPath);
}

function stringArray(value) {
  if (!Array.isArray(value)) {
    return [];
  }
  return value.filter(item => typeof item === 'string');
}

function clearTimer(uri) {
  const key = uri.toString();
  const timer = timers.get(key);
  if (timer !== undefined) {
    clearTimeout(timer);
    timers.delete(key);
  }
}

function stopChild(key) {
  const child = children.get(key);
  if (child !== undefined) {
    children.delete(key);
    try {
      child.kill();
    } catch (error) {
      // The child may have exited just before the kill.
    }
  }
}

function clearDocument(uri) {
  const key = uri.toString();
  clearTimer(uri);
  stopChild(key);
  generations.set(key, (generations.get(key) || 0) + 1);
  if (diagnostics) {
    diagnostics.delete(uri);
  }
}

function showMissing(executable) {
  if (!warnedMissing) {
    warnedMissing = true;
    vscode.window.showWarningMessage(
      "Frost: cannot run '" +
        executable +
        "' to check syntax. Set 'frost.executable' to a built frost CLI (and 'frost.arguments' when launching through 'moon')."
    );
  }
}

function makeDiagnostic(document, payload) {
  const lineCount = document.lineCount;
  const lineIndex = Math.min(
    Math.max((Number(payload.line) || 1) - 1, 0),
    Math.max(lineCount - 1, 0)
  );
  const line = document.lineAt(lineIndex);
  let start = Math.max((Number(payload.column) || 1) - 1, 0);
  if (line.text.length > 0) {
    start = Math.min(start, line.text.length - 1);
  } else {
    start = 0;
  }
  const range = new vscode.Range(lineIndex, start, lineIndex, line.text.length);
  const message =
    typeof payload.message === 'string' && payload.message.length > 0
      ? payload.message
      : 'syntax error';
  const diagnostic = new vscode.Diagnostic(range, message, vscode.DiagnosticSeverity.Error);
  diagnostic.source = 'frost';
  if (typeof payload.kind === 'string') {
    diagnostic.code = payload.kind;
  }
  return diagnostic;
}

function checkDocument(document) {
  if (!document || document.languageId !== 'frost' || !diagnostics) {
    return;
  }
  const key = document.uri.toString();
  const generation = (generations.get(key) || 0) + 1;
  generations.set(key, generation);
  clearTimer(document.uri);
  stopChild(key);

  const settings = configuration();
  const executable = expandVariables(String(settings.get('executable', 'frost')));
  const prefix = stringArray(settings.get('arguments', []));
  const cwd = documentDirectory(document);
  const options = { windowsHide: true };
  if (cwd) {
    options.cwd = cwd;
  }
  let child;
  try {
    child = cp.spawn(executable, prefix.concat(['check', '--json', '-']), options);
  } catch (error) {
    showMissing(executable);
    return;
  }

  children.set(key, child);
  let stdout = '';
  let stderr = '';
  let finished = false;
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    try {
      child.kill();
    } catch (error) {
      // The timeout still clears the stale diagnostic below.
    }
    finish(false);
  }, CHECK_TIMEOUT_MS);

  function finish(failure) {
    if (finished) {
      return;
    }
    finished = true;
    clearTimeout(timer);
    if (children.get(key) === child) {
      children.delete(key);
    }
    if (generations.get(key) !== generation) {
      return;
    }
    if (failure) {
      diagnostics.delete(document.uri);
      showMissing(executable);
      return;
    }
    if (timedOut) {
      diagnostics.delete(document.uri);
      return;
    }
    let payload;
    try {
      payload = JSON.parse(stdout.trim());
    } catch (error) {
      diagnostics.delete(document.uri);
      const message = stderr.trim();
      if (message.length > 0) {
        vscode.window.setStatusBarMessage(
          'Frost check failed: ' + message.split('\n')[0],
          5000
        );
      }
      return;
    }
    if (payload && payload.ok === true) {
      diagnostics.delete(document.uri);
    } else if (payload && payload.ok === false) {
      diagnostics.set(document.uri, [makeDiagnostic(document, payload)]);
    } else {
      diagnostics.delete(document.uri);
    }
  }

  child.on('error', () => finish(true));
  child.stdout.on('data', chunk => {
    stdout += chunk.toString();
  });
  child.stderr.on('data', chunk => {
    stderr += chunk.toString();
  });
  child.on('close', () => finish(false));
  child.stdin.on('error', () => {});
  child.stdin.end(document.getText());
}

function scheduleCheck(document) {
  if (!document || document.languageId !== 'frost') {
    return;
  }
  const key = document.uri.toString();
  clearTimer(document.uri);
  timers.set(key, setTimeout(() => {
    timers.delete(key);
    checkDocument(document);
  }, DEBOUNCE_MS));
}

function scheduleOpenChecks() {
  if (openChecksTimer !== undefined) {
    clearTimeout(openChecksTimer);
  }
  openChecksTimer = setTimeout(() => {
    openChecksTimer = undefined;
    for (const document of vscode.workspace.textDocuments) {
      if (document.languageId === 'frost') {
        checkDocument(document);
      }
    }
  }, DEBOUNCE_MS);
}

function stopActiveRun() {
  const child = activeRun;
  activeRun = undefined;
  if (child !== undefined) {
    try {
      child.kill();
    } catch (error) {
      // The child may have exited just before the kill.
    }
  }
}

function documentDirectory(document) {
  if (
    document.uri &&
    document.uri.scheme === 'file' &&
    typeof document.uri.fsPath === 'string' &&
    document.uri.fsPath.length > 0
  ) {
    const directory = path.dirname(document.uri.fsPath);
    if (directory && directory !== '.') {
      return directory;
    }
  }
  const folder = firstWorkspaceFolder();
  return folder ? folder.uri.fsPath : undefined;
}

function statFile(candidate) {
  try {
    return fs.statSync(candidate);
  } catch (error) {
    return undefined;
  }
}

function resolveModuleTarget(baseDir, spec) {
  const fileCandidate = path.resolve(baseDir, spec + '.frost');
  const fileStat = statFile(fileCandidate);
  if (fileStat) {
    return fileStat.isFile() ? fileCandidate : undefined;
  }
  const name = spec.slice(spec.lastIndexOf('/') + 1);
  const dirFile = path.resolve(baseDir, spec, name + '.frost');
  const dirStat = statFile(dirFile);
  if (dirStat && dirStat.isFile()) {
    return dirFile;
  }
  return undefined;
}

function isModulePathChar(code) {
  return (
    (code >= 48 && code <= 57) ||
    (code >= 65 && code <= 90) ||
    (code >= 97 && code <= 122) ||
    code === 95 ||
    code === 46 ||
    code === 47 ||
    code === 45
  );
}

function scanModulePaths(text) {
  const tokens = [];
  let index = 0;
  while (index < text.length) {
    const character = text[index];
    if (character === '/' && text[index + 1] === '/') {
      index += 2;
      while (index < text.length && text[index] !== '\n') {
        index += 1;
      }
      continue;
    }
    if (character === '"') {
      index += 1;
      while (index < text.length) {
        const inner = text[index];
        if (inner === '\\') {
          index += 2;
          continue;
        }
        if (inner === '"') {
          index += 1;
          break;
        }
        if (inner === '\n') {
          break;
        }
        index += 1;
      }
      continue;
    }
    if (
      character === '.' &&
      (text[index + 1] === '/' ||
        (text[index + 1] === '.' && text[index + 2] === '/'))
    ) {
      const start = index;
      let end = index;
      while (end < text.length && isModulePathChar(text.charCodeAt(end))) {
        end += 1;
      }
      const spec = text.slice(start, end);
      const name = spec.slice(spec.lastIndexOf('/') + 1);
      if (
        !spec.endsWith('/') &&
        !spec.endsWith('.frost') &&
        name.length > 0 &&
        name !== '.' &&
        name !== '..'
      ) {
        tokens.push({ spec, start, end });
      }
      index = end;
      continue;
    }
    index += 1;
  }
  return tokens;
}

function offsetAtPosition(text, position) {
  let offset = 0;
  let line = 0;
  while (line < position.line && offset < text.length) {
    const next = text.indexOf('\n', offset);
    if (next < 0) {
      return text.length;
    }
    offset = next + 1;
    line += 1;
  }
  return Math.min(offset + position.character, text.length);
}

function positionAtOffset(text, offset) {
  let line = 0;
  let lineStart = 0;
  for (let index = 0; index < offset; index += 1) {
    if (text.charCodeAt(index) === 10) {
      line += 1;
      lineStart = index + 1;
    }
  }
  return { line, character: offset - lineStart };
}

function moduleDefinition(document, position) {
  if (!document || document.languageId !== 'frost') {
    return null;
  }
  const baseDir = documentDirectory(document);
  if (!baseDir) {
    return null;
  }
  const text = document.getText();
  const offset = offsetAtPosition(text, position);
  for (const token of scanModulePaths(text)) {
    if (offset < token.start || offset > token.end) {
      continue;
    }
    const target = resolveModuleTarget(baseDir, token.spec);
    if (!target) {
      return null;
    }
    const start = positionAtOffset(text, token.start);
    const end = positionAtOffset(text, token.end);
    const originSelectionRange = new vscode.Range(
      start.line,
      start.character,
      end.line,
      end.character
    );
    const targetRange = new vscode.Range(0, 0, 0, 0);
    return [
      {
        originSelectionRange,
        targetUri: vscode.Uri.file(target),
        targetRange,
        targetSelectionRange: targetRange,
      },
    ];
  }
  return null;
}

function spawnErrorMessage(executable, error) {
  return (
    "Frost: cannot run '" +
    executable +
    "': " +
    (error && error.message ? error.message : String(error)) +
    ". Set 'frost.executable' to a built frost CLI (and 'frost.arguments' when launching through 'moon')."
  );
}

function runText(document, source) {
  const settings = configuration();
  const executable = expandVariables(String(settings.get('executable', 'frost')));
  const prefix = stringArray(settings.get('arguments', []));
  stopActiveRun();
  const generation = ++runGeneration;
  const channel = output || (output = vscode.window.createOutputChannel('Frost Run'));
  channel.clear();
  channel.show(true);

  const options = { windowsHide: true };
  const cwd = documentDirectory(document);
  if (cwd) {
    options.cwd = cwd;
  }
  let child;
  try {
    child = cp.spawn(executable, prefix.concat(['-']), options);
  } catch (error) {
    const message = spawnErrorMessage(executable, error);
    channel.appendLine(message);
    vscode.window.showErrorMessage(message);
    return;
  }

  activeRun = child;
  let finished = false;
  const cleanup = () => {
    if (activeRun === child) {
      activeRun = undefined;
    }
  };
  const append = chunk => {
    if (generation === runGeneration && !finished) {
      channel.append(chunk.toString());
    }
  };
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  child.stdout.on('data', append);
  child.stderr.on('data', append);
  child.on('error', error => {
    if (finished) {
      return;
    }
    finished = true;
    cleanup();
    if (generation !== runGeneration) {
      return;
    }
    const message = spawnErrorMessage(executable, error);
    channel.appendLine(message);
    vscode.window.showErrorMessage(message);
  });
  child.on('close', (code, signal) => {
    if (finished) {
      return;
    }
    finished = true;
    cleanup();
    if (generation !== runGeneration) {
      return;
    }
    if (code === 0) {
      return;
    }
    if (code === null) {
      if (signal) {
        channel.appendLine('');
        channel.appendLine('[Frost terminated by signal ' + signal + ']');
      }
      return;
    }
    channel.appendLine('');
    channel.appendLine('[Frost exited with code ' + code + ']');
  });
  child.stdin.on('error', () => {});
  child.stdin.end(source);
}

function activeFrostEditor() {
  const editor = vscode.window.activeTextEditor;
  if (!editor || !editor.document || editor.document.languageId !== 'frost') {
    vscode.window.showWarningMessage('Frost: open a Frost file to run.');
    return undefined;
  }
  return editor;
}

function runEditorFile() {
  const editor = activeFrostEditor();
  if (!editor) {
    return;
  }
  runText(editor.document, editor.document.getText());
}

function runEditorSelection() {
  const editor = activeFrostEditor();
  if (!editor) {
    return;
  }
  const selection = editor.selection;
  const source = selection ? editor.document.getText(selection) : '';
  if (source.length === 0) {
    vscode.window.showInformationMessage('Frost: select some code to run.');
    return;
  }
  runText(editor.document, source);
}

function activate(context) {
  diagnostics = vscode.languages.createDiagnosticCollection('frost');
  context.subscriptions.push(diagnostics);
  output = vscode.window.createOutputChannel('Frost Run');
  context.subscriptions.push(output);
  context.subscriptions.push(
    vscode.commands.registerCommand('frost.runFile', runEditorFile),
    vscode.commands.registerCommand('frost.runSelection', runEditorSelection)
  );
  context.subscriptions.push(
    vscode.languages.registerDefinitionProvider(
      { language: 'frost' },
      {
        provideDefinition: (document, position) =>
          moduleDefinition(document, position),
      }
    )
  );

  context.subscriptions.push(
    vscode.workspace.onDidOpenTextDocument(document => checkDocument(document)),
    vscode.workspace.onDidChangeTextDocument(event => scheduleCheck(event.document)),
    vscode.workspace.onDidSaveTextDocument(document => {
      if (document.languageId === 'frost') {
        scheduleOpenChecks();
      }
    }),
    vscode.workspace.onDidCloseTextDocument(document => clearDocument(document.uri)),
    vscode.workspace.onDidChangeConfiguration(event => {
      if (event.affectsConfiguration('frost')) {
        warnedMissing = false;
        for (const document of vscode.workspace.textDocuments) {
          if (document.languageId === 'frost') {
            checkDocument(document);
          }
        }
      }
    })
  );

  const watcher = vscode.workspace.createFileSystemWatcher('**/*.frost');
  context.subscriptions.push(watcher);
  context.subscriptions.push(
    watcher.onDidCreate(() => scheduleOpenChecks()),
    watcher.onDidChange(() => scheduleOpenChecks()),
    watcher.onDidDelete(() => scheduleOpenChecks())
  );

  for (const document of vscode.workspace.textDocuments) {
    if (document.languageId === 'frost') {
      checkDocument(document);
    }
  }
}

function deactivate() {
  runGeneration += 1;
  stopActiveRun();
  if (openChecksTimer !== undefined) {
    clearTimeout(openChecksTimer);
    openChecksTimer = undefined;
  }
  for (const timer of timers.values()) {
    clearTimeout(timer);
  }
  timers.clear();
  for (const child of children.values()) {
    try {
      child.kill();
    } catch (error) {
      // Best effort while the extension host shuts down.
    }
  }
  children.clear();
  if (output) {
    output.dispose();
    output = undefined;
  }
  if (diagnostics) {
    diagnostics.dispose();
    diagnostics = undefined;
  }
}

module.exports = { activate, deactivate };
