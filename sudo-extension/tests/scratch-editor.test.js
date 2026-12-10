const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function setup(t, saveResponse = { data: Buffer.from('PK\x03\x04saved').toString('base64') }) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'sudo-scratch-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 3 }));
  fs.mkdirSync(path.join(root, 'media', 'scratch'), { recursive: true });
  fs.writeFileSync(path.join(root, 'media', 'scratch', 'gui.js'), '');
  const solution = path.join(root, 'solution.sb3');
  fs.writeFileSync(solution, 'PK\x03\x04starter');
  const messages = [];
  const errors = [];
  let listener;
  let onDispose;
  let disposed = false;
  const panel = {
    webview: {
      cspSource: 'vscode-resource:',
      asWebviewUri: (uri) => uri.fsPath,
      onDidReceiveMessage: (callback) => { listener = callback; },
      postMessage: async (message) => {
        messages.push(message);
        if (message.command === 'save') {
          queueMicrotask(() => listener({ command: saveResponse.error ? 'error' : 'saved', id: message.id, ...saveResponse }));
        }
        return true;
      }
    },
    reveal() {},
    onDidDispose: (callback) => { onDispose = callback; },
    dispose() { disposed = true; onDispose(); }
  };
  const vscode = {
    Uri: { joinPath: (uri, ...parts) => ({ fsPath: path.join(uri.fsPath, ...parts) }) },
    ViewColumn: { One: 1 },
    window: {
      createWebviewPanel: () => panel,
      showInformationMessage() {},
      showErrorMessage: (message) => errors.push(message)
    }
  };
  const file = path.join(__dirname, '..', 'scratch-editor.js');
  const sandbox = {
    module: { exports: {} },
    require: (name) => name === 'vscode' ? vscode : require(name),
    Buffer, setTimeout, clearTimeout, console
  };
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), sandbox, { filename: file });
  const editor = sandbox.module.exports;
  const context = { extensionUri: { fsPath: root }, subscriptions: [] };
  return { editor, context, solution, messages, errors, panel, send: (message) => listener(message), get disposed() { return disposed; } };
}

test('loads the selected sb3 and saves edits before closing', async (t) => {
  const app = setup(t);
  const opening = app.editor.open(app.context, app.solution, 'Exercice');
  await Promise.resolve();
  await app.send({ command: 'ready' });
  assert.equal(Buffer.from(app.messages[0].data, 'base64').toString(), 'PK\x03\x04starter');
  await app.send({ command: 'loaded' });
  assert.equal(await opening, true);
  await app.send({ command: 'dirty' });
  assert.equal(await app.editor.close(), true);
  assert.equal(fs.readFileSync(app.solution, 'utf8'), 'PK\x03\x04saved');
  assert.equal(app.disposed, true);
  assert.deepEqual(app.errors, []);
});

test('automatically saves a modified project', async (t) => {
  const app = setup(t);
  const opening = app.editor.open(app.context, app.solution, 'Exercice');
  await Promise.resolve();
  await app.send({ command: 'ready' });
  await app.send({ command: 'loaded' });
  await opening;
  await app.send({ command: 'dirty' });
  for (let i = 0; i < 40 && fs.readFileSync(app.solution, 'utf8') !== 'PK\x03\x04saved'; i++) {
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.equal(fs.readFileSync(app.solution, 'utf8'), 'PK\x03\x04saved');
  assert.equal(await app.editor.close(), true);
  assert.deepEqual(app.errors, []);
});

test('does not overwrite or close on a failed save', async (t) => {
  const app = setup(t, { error: true, message: 'échec' });
  const opening = app.editor.open(app.context, app.solution, 'Exercice');
  await Promise.resolve();
  await app.send({ command: 'ready' });
  await app.send({ command: 'loaded' });
  await opening;
  await app.send({ command: 'dirty' });
  assert.equal(await app.editor.close(), false);
  assert.equal(fs.readFileSync(app.solution, 'utf8'), 'PK\x03\x04starter');
  assert.equal(app.disposed, false);
  assert.match(app.errors[0], /échec/);
  app.panel.dispose();
});

test('rejects invalid save data without overwriting the solution', async (t) => {
  const app = setup(t, { data: Buffer.from('not a project').toString('base64') });
  const opening = app.editor.open(app.context, app.solution, 'Exercice');
  await Promise.resolve();
  await app.send({ command: 'ready' });
  await app.send({ command: 'loaded' });
  await opening;
  await app.send({ command: 'dirty' });
  assert.equal(await app.editor.close(), false);
  assert.equal(fs.readFileSync(app.solution, 'utf8'), 'PK\x03\x04starter');
  assert.match(app.errors[0], /invalide/);
  app.panel.dispose();
});
