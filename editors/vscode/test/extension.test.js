'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const Module = require('node:module');
const path = require('node:path');
const { test } = require('node:test');

let currentVscode;

const originalLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (request === 'vscode') {
    return currentVscode;
  }
  return originalLoad.call(this, request, parent, isMain);
};

const childProcess = require('child_process');
const originalSpawn = childProcess.spawn;

function makeUri(scheme, fsPath) {
  return {
    scheme,
    fsPath,
    toString() {
      return scheme + '://' + fsPath.replace(/\\/g, '/');
    },
  };
}

function makeDocument(options) {
  const text = options.text;
  const lines = text.split('\n');
  return {
    languageId: options.languageId || 'frost',
    uri: makeUri(options.scheme || 'file', options.fsPath || ''),
    lineCount: lines.length,
    lineAt(line) {
      return { text: lines[line] };
    },
    getText(selection) {
      if (selection && typeof selection.text === 'string') {
        return selection.text;
      }
      return text;
    },
  };
}

function createVscode(settings = {}) {
  const state = {
    diagnostics: new Map(),
    warnings: [],
    errors: [],
    information: [],
    statusBar: [],
    commands: new Map(),
    executed: [],
    config: new Map(Object.entries(settings)),
    workspaceFolders: undefined,
    textDocuments: [],
    activeTextEditor: undefined,
    onOpen: undefined,
    onClose: undefined,
    onConfig: undefined,
    outputLines: [],
    outputChunks: [],
    outputShown: undefined,
  };

  class Range {
    constructor(startLine, startCharacter, endLine, endCharacter) {
      this.start = { line: startLine, character: startCharacter };
      this.end = { line: endLine, character: endCharacter };
    }
  }

  class Diagnostic {
    constructor(range, message, severity) {
      this.range = range;
      this.message = message;
      this.severity = severity;
    }
  }

  const outputChannel = {
    lines: state.outputLines,
    chunks: state.outputChunks,
    clear() {
      state.outputLines.length = 0;
      state.outputChunks.length = 0;
    },
    show(preserveFocus) {
      state.outputShown = preserveFocus;
    },
    appendLine(text) {
      state.outputLines.push(text);
    },
    append(text) {
      state.outputChunks.push(text);
    },
    dispose() {},
  };

  const collection = {
    set(uri, list) {
      state.diagnostics.set(uri.toString(), { uri, list });
    },
    delete(uri) {
      state.diagnostics.delete(uri.toString());
    },
    dispose() {},
  };

  const disposable = () => ({ dispose() {} });

  const vscode = {
    Range,
    Diagnostic,
    DiagnosticSeverity: { Error: 0, Warning: 1, Information: 2, Hint: 3 },
    Uri: {
      file(fsPath) {
        return makeUri('file', fsPath);
      },
    },
    workspace: {
      get workspaceFolders() {
        return state.workspaceFolders;
      },
      set workspaceFolders(value) {
        state.workspaceFolders = value;
      },
      get textDocuments() {
        return state.textDocuments;
      },
      set textDocuments(value) {
        state.textDocuments = value;
      },
      getConfiguration() {
        return {
          get(key, defaultValue) {
            return state.config.has(key) ? state.config.get(key) : defaultValue;
          },
        };
      },
      onDidOpenTextDocument(fn) {
        state.onOpen = fn;
        return disposable();
      },
      onDidChangeTextDocument() {
        return disposable();
      },
      onDidCloseTextDocument(fn) {
        state.onClose = fn;
        return disposable();
      },
      onDidChangeConfiguration(fn) {
        state.onConfig = fn;
        return disposable();
      },
    },
    window: {
      get activeTextEditor() {
        return state.activeTextEditor;
      },
      set activeTextEditor(value) {
        state.activeTextEditor = value;
      },
      createOutputChannel() {
        return outputChannel;
      },
      showWarningMessage(message) {
        state.warnings.push(message);
      },
      showErrorMessage(message) {
        state.errors.push(message);
      },
      showInformationMessage(message) {
        state.information.push(message);
      },
      setStatusBarMessage(message) {
        state.statusBar.push(message);
      },
    },
    languages: {
      createDiagnosticCollection() {
        return collection;
      },
      registerDefinitionProvider() {
        return disposable();
      },
    },
    commands: {
      registerCommand(name, fn) {
        state.commands.set(name, fn);
        return disposable();
      },
      executeCommand(command, ...args) {
        state.executed.push([command, ...args]);
        return Promise.resolve();
      },
    },
  };

  return { vscode, state };
}

function createFakeChild() {
  const child = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stdout.setEncoding = () => {};
  child.stderr = new EventEmitter();
  child.stderr.setEncoding = () => {};
  child.stdin = {
    data: undefined,
    ended: false,
    on() {},
    end(data) {
      this.data = data;
      this.ended = true;
    },
  };
  child.killed = false;
  child.kill = () => {
    child.killed = true;
  };
  return child;
}

function withSpawn(fn) {
  const calls = [];
  childProcess.spawn = (executable, args, options) => {
    const child = createFakeChild();
    calls.push({ executable, args, options, child });
    return child;
  };
  try {
    return fn(calls);
  } finally {
    childProcess.spawn = originalSpawn;
  }
}

function loadExtension(ctx) {
  currentVscode = ctx.vscode;
  const extensionPath = require.resolve('../extension.js');
  delete require.cache[extensionPath];
  const extension = require('../extension.js');
  const context = { subscriptions: [] };
  extension.activate(context);
  return extension;
}

function runningValues(state) {
  return state.executed
    .filter(call => call[0] === 'setContext' && call[1] === 'frost.running')
    .map(call => call[2]);
}

test('check uses configured command, stdin and document directory for diagnostics', () => {
  const workspace = path.resolve(__dirname, 'workspace');
  const documentDir = path.resolve(__dirname, 'app');
  const documentPath = path.join(documentDir, 'sample.frost');
  const document = makeDocument({
    fsPath: documentPath,
    text: 'if $x is 1 then 2 else 3',
  });
  const ctx = createVscode({
    executable: '${workspaceFolder}/bin/frost',
    arguments: ['run', 'cmd/main', '--'],
  });
  ctx.state.workspaceFolders = [{ uri: { fsPath: workspace } }];
  ctx.state.textDocuments = [document];

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      assert.equal(calls.length, 1);
      const call = calls[0];
      assert.equal(call.executable, workspace + '/bin/frost');
      assert.deepStrictEqual(call.args, [
        'run',
        'cmd/main',
        '--',
        'check',
        '--json',
        '--no-modules',
        '-',
      ]);
      assert.equal(call.options.cwd, documentDir);
      assert.equal(call.options.windowsHide, true);
      assert.equal(call.child.stdin.ended, true);
      assert.equal(call.child.stdin.data, document.getText());

      call.child.stdout.emit('data', Buffer.from('{"ok":true}\n'));
      call.child.emit('close', 0, null);
      assert.equal(ctx.state.diagnostics.size, 0);
    } finally {
      extension.deactivate();
    }
  });
});

test('check --json failures map to Frost diagnostics', () => {
  const documentPath = path.resolve(__dirname, 'app', 'broken.frost');
  const document = makeDocument({
    fsPath: documentPath,
    text: 'first line\nsecond line',
  });
  const ctx = createVscode();
  ctx.state.textDocuments = [document];

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      assert.equal(calls.length, 1);
      const call = calls[0];
      call.child.stdout.emit(
        'data',
        Buffer.from(
          JSON.stringify({
            ok: false,
            kind: 'syntax',
            line: 2,
            column: 3,
            message: 'expected an expression',
          }) + '\n'
        )
      );
      call.child.emit('close', 1, null);

      const entry = ctx.state.diagnostics.get(document.uri.toString());
      assert.ok(entry);
      assert.equal(entry.list.length, 1);
      const diagnostic = entry.list[0];
      assert.equal(diagnostic.message, 'expected an expression');
      assert.equal(diagnostic.source, 'frost');
      assert.equal(diagnostic.code, 'syntax');
      assert.equal(diagnostic.severity, 0);
      assert.deepStrictEqual(diagnostic.range.start, { line: 1, character: 2 });
      assert.deepStrictEqual(diagnostic.range.end, {
        line: 1,
        character: 'second line'.length,
      });

      ctx.state.onOpen(document);
      assert.equal(calls.length, 2);
      const second = calls[1];
      second.child.stdout.emit('data', Buffer.from('not json\n'));
      second.child.stderr.emit('data', Buffer.from('check crashed\n'));
      second.child.emit('close', 1, null);
      assert.equal(ctx.state.diagnostics.size, 0);
      assert.deepStrictEqual(ctx.state.statusBar, [
        'Frost check failed: check crashed',
      ]);
    } finally {
      extension.deactivate();
    }
  });
});

test('Run File pipes the buffer to CLI stdin with the file directory as cwd', () => {
  const documentDir = path.resolve(__dirname, 'app');
  const documentPath = path.join(documentDir, 'main.frost');
  const source = '> "hello"\n1';
  const document = makeDocument({ fsPath: documentPath, text: source });
  const ctx = createVscode({
    executable: 'frost-cli',
    arguments: ['--quiet'],
  });
  ctx.state.activeTextEditor = { document };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const runFile = ctx.state.commands.get('frost.runFile');
      assert.ok(runFile);
      runFile();

      assert.equal(calls.length, 1);
      const call = calls[0];
      assert.equal(call.executable, 'frost-cli');
      assert.deepStrictEqual(call.args, ['--quiet', '-']);
      assert.equal(call.options.cwd, documentDir);
      assert.equal(call.options.windowsHide, true);
      assert.equal(call.child.stdin.ended, true);
      assert.equal(call.child.stdin.data, source);
      assert.equal(ctx.state.outputShown, true);

      call.child.stdout.emit('data', 'out\n');
      call.child.stderr.emit('data', Buffer.from('err\n'));
      call.child.emit('close', 2, null);
      assert.equal(ctx.state.outputChunks.join(''), 'out\nerr\n');
      assert.ok(
        ctx.state.outputLines.includes('[Frost exited with code 2]')
      );
    } finally {
      extension.deactivate();
    }
  });
});

test('Run Selection sends only the selected text and falls back to workspace folder', () => {
  const workspace = path.resolve(__dirname, 'workspace');
  const selected = '$x = 41\n$x + 1';
  const document = makeDocument({
    scheme: 'untitled',
    fsPath: '',
    text: 'ignored\n' + selected,
  });
  const ctx = createVscode();
  ctx.state.workspaceFolders = [{ uri: { fsPath: workspace } }];
  ctx.state.activeTextEditor = {
    document,
    selection: { text: selected },
  };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const runSelection = ctx.state.commands.get('frost.runSelection');
      assert.ok(runSelection);
      runSelection();

      assert.equal(calls.length, 1);
      const call = calls[0];
      assert.deepStrictEqual(call.args, ['-']);
      assert.equal(call.options.cwd, workspace);
      assert.equal(call.child.stdin.data, selected);

      call.child.emit('close', 0, null);
      assert.equal(ctx.state.outputChunks.join(''), '');
      assert.equal(ctx.state.outputLines.length, 0);
    } finally {
      extension.deactivate();
    }
  });
});

test('Run Selection with no selected text warns and does not spawn', () => {
  const document = makeDocument({
    fsPath: path.resolve(__dirname, 'app', 'main.frost'),
    text: '1',
  });
  const ctx = createVscode();
  ctx.state.activeTextEditor = {
    document,
    selection: { text: '' },
  };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const runSelection = ctx.state.commands.get('frost.runSelection');
      assert.ok(runSelection);
      runSelection();
      assert.equal(calls.length, 0);
      assert.deepStrictEqual(ctx.state.information, [
        'Frost: select some code to run.',
      ]);
    } finally {
      extension.deactivate();
    }
  });
});

test('a new run stops the previous run and ignores its late output', () => {
  const document = makeDocument({
    fsPath: path.resolve(__dirname, 'app', 'main.frost'),
    text: '1',
  });
  const ctx = createVscode();
  ctx.state.activeTextEditor = { document };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const runFile = ctx.state.commands.get('frost.runFile');
      assert.ok(runFile);
      runFile();
      assert.equal(calls.length, 1);
      const first = calls[0].child;

      runFile();
      assert.equal(calls.length, 2);
      assert.equal(first.killed, true);

      first.stdout.emit('data', 'stale');
      calls[1].child.stdout.emit('data', 'fresh');
      calls[1].child.emit('close', 0, null);
      assert.equal(ctx.state.outputChunks.join(''), 'fresh');
    } finally {
      extension.deactivate();
    }
  });
});
test('extension manifest wires Stop Run command and running context menus', () => {
  const pkg = require('../package.json');
  assert.ok(pkg.activationEvents.includes('onCommand:frost.stopRun'));
  const command = pkg.contributes.commands.find(
    item => item.command === 'frost.stopRun'
  );
  assert.ok(command);
  assert.equal(command.title, 'Stop Run');
  assert.equal(command.icon, '$(debug-stop)');
  assert.ok(
    pkg.contributes.menus['editor/title/run'].some(
      item => item.command === 'frost.stopRun' && item.when.includes('frost.running')
    )
  );
  assert.ok(
    pkg.contributes.menus['editor/context'].some(
      item => item.command === 'frost.stopRun' && item.when.includes('frost.running')
    )
  );
  assert.ok(
    pkg.contributes.menus.commandPalette.some(
      item => item.command === 'frost.stopRun' && item.when.includes('frost.running')
    )
  );
});

test('Stop Run stops the active process and ignores late output', () => {
  const document = makeDocument({
    fsPath: path.resolve(__dirname, 'app', 'main.frost'),
    text: '1',
  });
  const ctx = createVscode();
  ctx.state.activeTextEditor = { document };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      assert.deepStrictEqual(runningValues(ctx.state), [false]);
      const runFile = ctx.state.commands.get('frost.runFile');
      const stopRun = ctx.state.commands.get('frost.stopRun');
      assert.ok(runFile);
      assert.ok(stopRun);

      runFile();
      assert.equal(calls.length, 1);
      assert.deepStrictEqual(runningValues(ctx.state), [false, true]);
      const child = calls[0].child;

      stopRun();
      assert.equal(child.killed, true);
      assert.deepStrictEqual(runningValues(ctx.state), [false, true, false]);
      assert.deepStrictEqual(ctx.state.outputLines, ['', '[Frost stopped]']);

      child.stdout.emit('data', 'late');
      child.stderr.emit('data', 'late error');
      child.emit('close', null, 'SIGTERM');
      assert.deepStrictEqual(ctx.state.outputLines, ['', '[Frost stopped]']);
      assert.equal(ctx.state.outputChunks.join(''), '');
    } finally {
      extension.deactivate();
    }
  });
});

test('Stop Run with no active run reports it without spawning', () => {
  const ctx = createVscode();

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const stopRun = ctx.state.commands.get('frost.stopRun');
      assert.ok(stopRun);
      stopRun();
      assert.equal(calls.length, 0);
      assert.deepStrictEqual(ctx.state.information, [
        'Frost: no run in progress.',
      ]);
      assert.deepStrictEqual(runningValues(ctx.state), [false]);
    } finally {
      extension.deactivate();
    }
  });
});

test('a run after Stop Run starts fresh and restores running context', () => {
  const document = makeDocument({
    fsPath: path.resolve(__dirname, 'app', 'main.frost'),
    text: '1',
  });
  const ctx = createVscode();
  ctx.state.activeTextEditor = { document };

  withSpawn(calls => {
    const extension = loadExtension(ctx);
    try {
      const runFile = ctx.state.commands.get('frost.runFile');
      const stopRun = ctx.state.commands.get('frost.stopRun');
      assert.ok(runFile);
      assert.ok(stopRun);

      runFile();
      const first = calls[0].child;
      stopRun();
      assert.equal(first.killed, true);
      assert.deepStrictEqual(runningValues(ctx.state), [false, true, false]);

      runFile();
      assert.equal(calls.length, 2);
      assert.deepStrictEqual(runningValues(ctx.state), [
        false,
        true,
        false,
        true,
      ]);
      assert.deepStrictEqual(ctx.state.outputLines, []);

      calls[1].child.stdout.emit('data', 'fresh');
      calls[1].child.emit('close', 0, null);
      assert.equal(ctx.state.outputChunks.join(''), 'fresh');
      assert.deepStrictEqual(runningValues(ctx.state), [
        false,
        true,
        false,
        true,
        false,
      ]);
    } finally {
      extension.deactivate();
    }
  });
});