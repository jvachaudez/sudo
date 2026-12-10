const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(__dirname, '.scratch-fixture-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  return root;
}

function write(root, name, content) {
  const file = path.join(root, name);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, content);
  return file;
}

function harness(root, folders = [root]) {
  const events = [];
  const messages = [];
  const opened = [];
  let closeResult = true;
  let closeError;
  let openError;
  let answer = 'Recommencer';
  let dispose;
  const panel = {
    webview: { cspSource: 'webview:', asWebviewUri: (uri) => uri.fsPath, onDidReceiveMessage() {} },
    onDidDispose(callback) { dispose = callback; },
    reveal() {},
    dispose() { events.push('dispose'); dispose(); }
  };
  const scratch = {
    async open(context, solution, title) {
      events.push(`open:${title}`);
      if (openError) throw openError;
      opened.push({ context, solution, title });
    },
    async close() {
      events.push('close');
      if (closeError) throw closeError;
      return closeResult;
    }
  };
  const vscode = {
    Uri: { joinPath: (uri, ...parts) => ({ fsPath: path.join(uri.fsPath, ...parts) }) },
    ViewColumn: { One: 1, Two: 2 },
    commands: { executeCommand: async (name) => { events.push(`command:${name}`); } },
    workspace: {
      workspaceFolders: folders.map((folder) => ({ uri: { fsPath: folder } })),
      openTextDocument: async (file) => ({ fileName: file }),
      saveAll: async () => { throw new Error('Scratch must not run Python/C tests'); }
    },
    window: {
      createWebviewPanel: () => panel,
      showTextDocument: async (document) => { events.push(`text:${document.fileName}`); },
      showOpenDialog: async () => [{ fsPath: root }],
      showWarningMessage: async () => answer,
      showInformationMessage: (message) => { messages.push(message); },
      showErrorMessage: (message) => { messages.push(message); }
    }
  };
  const file = path.join(__dirname, '..', 'extension.js');
  const sandbox = {
    module: { exports: {} }, console,
    require: (name) => name === 'vscode' ? vscode : name === './scratch-editor' ? scratch : require(name)
  };
  const source = fs.readFileSync(file, 'utf8') + '\nmodule.exports.test = { availableExercises, openExercise, openExercisesFolder, runTests, resetExercise, setStatus: () => { statusItem = { show() {} }; } };';
  vm.runInNewContext(source, sandbox, { filename: file });
  const api = sandbox.module.exports.test;
  api.setStatus();
  const context = { extensionUri: { fsPath: path.dirname(file) }, subscriptions: [] };
  return {
    api, context, events, messages, opened, panel,
    setClose(value) { closeResult = value; closeError = undefined; },
    setCloseError(error) { closeError = error; },
    setOpenError(error) { openError = error; },
    setAnswer(value) { answer = value; }
  };
}

function manifest(root, directory, config) {
  write(root, path.join(directory, 'exercise.json'), JSON.stringify(config));
}

test('rejects Scratch solution names that escape MesSolutions', async (t) => {
  const root = fixture(t);
  manifest(root, 'lesson', { language: 'scratch', title: 'Test', starter: 'starter.sb3', solution: '../../outside.sb3' });
  write(root, 'lesson/starter.sb3', 'project');
  const app = harness(root);
  await assert.rejects(() => app.api.openExercise(app.context, app.api.availableExercises()[0]), /nom de fichier/);
  assert.equal(fs.existsSync(path.join(root, 'outside.sb3')), false);
});

test('saves Scratch before opening another folder and cancels on failure', async (t) => {
  const root = fixture(t);
  write(root, 'first.sb3', 'project');
  const app = harness(root);
  await app.api.openExercise(app.context, app.api.availableExercises()[0]);
  app.setClose(false);
  await app.api.openExercisesFolder();
  assert.ok(!app.events.includes('command:vscode.openFolder'));
  app.setClose(true);
  await app.api.openExercisesFolder();
  assert.deepEqual(app.events.slice(-2), ['close', 'command:vscode.openFolder']);
});

test('discovers recursive Scratch projects and manifests without duplicates', (t) => {
  const root = fixture(t);
  write(root, 'a/b/c/d/e/f/g/h/project.sb3', 'deep');
  write(root, 'other/another.SB3', 'other');
  write(root, 'MesSolutions/ignored.sb3', 'ignored');
  write(root, '.hidden/ignored.sb3', 'ignored');
  manifest(root, 'course', { language: 'scratch', title: 'Cours', starter: 'data/start.sb3' });
  write(root, 'course/data/start.sb3', 'starter');
  write(root, 'course/extra.sb3', 'extra');
  manifest(root, 'python', { title: 'Python', language: 'python', statement: 'e.md', starter: 'start.py', tests: 'test.py' });
  manifest(root, 'invalid', { language: 'scratch', starter: 'start.py', statement: 'e.md', tests: 'test.py', title: 'Invalid' });
  const app = harness(root, [root, path.join(root, 'course')]);
  const exercises = app.api.availableExercises();
  assert.equal(exercises.length, 5);
  assert.equal(exercises.filter((e) => e.config.title === 'Cours').length, 1);
  assert.equal(exercises.filter((e) => e.config.title === 'Python').length, 1);
  assert.equal(exercises.filter((e) => e.standalone).length, 3);
  assert.ok(exercises.some((e) => e.relativePath.endsWith(path.join('h', 'project.sb3'))));
  assert.ok(!exercises.some((e) => e.config.title === 'start' || e.config.title === 'Invalid'));
});

test('opens standalone and manifest projects, preserving solutions and statements', async (t) => {
  const root = fixture(t);
  write(root, 'solo/project.sb3', 'original');
  manifest(root, 'lesson', { language: 'scratch', title: 'Leçon', starter: 'starter.sb3', statement: 'exercise.md' });
  write(root, 'lesson/starter.sb3', 'starter');
  write(root, 'lesson/exercise.md', '# Énoncé Scratch');
  const app = harness(root);
  const exercises = app.api.availableExercises();
  const solo = exercises.find((e) => e.standalone);
  const lesson = exercises.find((e) => !e.standalone);
  await app.api.openExercise(app.context, lesson);
  assert.equal(app.opened[0].context, app.context);
  assert.equal(app.opened[0].title, 'Leçon');
  assert.match(app.panel.webview.html, /Énoncé Scratch/);
  assert.equal(fs.readFileSync(app.opened[0].solution, 'utf8'), 'starter');
  fs.writeFileSync(app.opened[0].solution, 'student work');
  await app.api.openExercise(app.context, solo);
  assert.deepEqual(app.events.slice(-3), ['close', 'dispose', 'open:project']);
  assert.equal(app.opened[1].solution, path.join(root, 'MesSolutions', 'solo', 'project.sb3'));
  await app.api.openExercise(app.context, lesson);
  assert.equal(fs.readFileSync(app.opened[2].solution, 'utf8'), 'student work');
});

test('tests and reset handle Scratch without executing Python/C; close cancellation preserves work', async (t) => {
  const root = fixture(t);
  manifest(root, 'lesson', { language: 'scratch', title: 'Leçon', starter: 'starter.sb3', tests: 'tests.py', statement: 'e.md' });
  write(root, 'lesson/starter.sb3', 'original');
  write(root, 'lesson/e.md', '# Énoncé');
  const app = harness(root);
  const lesson = app.api.availableExercises()[0];
  await app.api.openExercise(app.context, lesson);
  const solution = app.opened[0].solution;
  fs.writeFileSync(solution, 'student work');
  await app.api.runTests(app.context);
  assert.match(app.messages[0], /tests automatiques.*Scratch/i);
  assert.match(app.panel.webview.html, /tests automatiques.*Scratch/i);
  app.setAnswer(undefined);
  await app.api.resetExercise(app.context);
  assert.equal(fs.readFileSync(solution, 'utf8'), 'student work');
  app.setAnswer('Recommencer');
  app.setClose(false);
  await app.api.resetExercise(app.context);
  assert.equal(fs.readFileSync(solution, 'utf8'), 'student work');
  app.setClose(true);
  await app.api.resetExercise(app.context);
  assert.equal(fs.readFileSync(solution, 'utf8'), 'original');
  assert.equal(app.opened.length, 2);
});

test('closing Scratch gates transitions to Python and handles errors', async (t) => {
  const root = fixture(t);
  write(root, 'project.sb3', 'scratch');
  manifest(root, 'python', { title: 'Python', language: 'python', starter: 'starter.py', statement: 'e.md', tests: 'tests.py' });
  write(root, 'python/starter.py', 'python');
  write(root, 'python/e.md', '# Python');
  const app = harness(root);
  const exercises = app.api.availableExercises();
  const scratch = exercises.find((e) => e.standalone);
  const python = exercises.find((e) => e.config.language === 'python');
  await app.api.openExercise(app.context, scratch);
  fs.writeFileSync(app.opened[0].solution, 'student work');
  app.setClose(false);
  await app.api.openExercise(app.context, python);
  assert.equal(fs.existsSync(path.join(root, 'MesSolutions', 'python')), false);
  app.setCloseError(new Error('save failed'));
  await app.api.openExercise(app.context, python);
  assert.match(app.messages.at(-1), /save failed/);
  assert.equal(fs.readFileSync(app.opened[0].solution, 'utf8'), 'student work');
  app.setClose(true);
  await app.api.openExercise(app.context, python);
  assert.ok(app.events.some((event) => event.startsWith('text:')));
  assert.match(app.panel.webview.html, /Python/);
});

test('cancelled Scratch transitions and failed resets preserve saved work', async (t) => {
  const root = fixture(t);
  const starter = write(root, 'a.sb3', 'starter');
  write(root, 'b.sb3', 'other');
  const app = harness(root);
  const [first, second] = app.api.availableExercises();
  await app.api.openExercise(app.context, first);
  const solution = app.opened[0].solution;
  fs.writeFileSync(solution, 'student work');
  await app.api.runTests(app.context);
  assert.match(app.messages[0], /tests automatiques.*Scratch/i);
  app.setClose(false);
  await app.api.openExercise(app.context, second);
  assert.equal(app.opened.length, 1);
  assert.equal(fs.existsSync(path.join(root, 'MesSolutions', 'b.sb3')), false);
  app.setClose(true);
  fs.unlinkSync(starter);
  await app.api.resetExercise(app.context);
  assert.equal(fs.readFileSync(solution, 'utf8'), 'student work');
  assert.match(app.messages.at(-1), /impossible de recommencer/);
  assert.equal(app.opened.length, 2);
});

test('editor open failures are reported without overwriting an existing solution', async (t) => {
  const root = fixture(t);
  write(root, 'project.sb3', 'starter');
  const solution = write(root, 'MesSolutions/project.sb3', 'student work');
  const app = harness(root);
  app.setOpenError(new Error('editor failed'));
  await app.api.openExercise(app.context, app.api.availableExercises()[0]);
  assert.match(app.messages[0], /editor failed/);
  assert.equal(fs.readFileSync(solution, 'utf8'), 'student work');
});
