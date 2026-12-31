'use strict';

const vscode = require('vscode');
const cp = require('child_process');

const CHECK_TIMEOUT_MS = 5000;
const DEBOUNCE_MS = 200;

let diagnostics;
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
  const folder = firstWorkspaceFolder();
  const options = { windowsHide: true };
  if (folder) {
    options.cwd = folder.uri.fsPath;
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

function activate(context) {
  diagnostics = vscode.languages.createDiagnosticCollection('frost');
  context.subscriptions.push(diagnostics);

  context.subscriptions.push(
    vscode.workspace.onDidOpenTextDocument(document => checkDocument(document)),
    vscode.workspace.onDidChangeTextDocument(event => scheduleCheck(event.document)),
    vscode.workspace.onDidSaveTextDocument(document => checkDocument(document)),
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

  for (const document of vscode.workspace.textDocuments) {
    if (document.languageId === 'frost') {
      checkDocument(document);
    }
  }
}

function deactivate() {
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
  if (diagnostics) {
    diagnostics.dispose();
    diagnostics = undefined;
  }
}

module.exports = { activate, deactivate };
