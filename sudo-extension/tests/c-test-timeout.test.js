const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

test('allows extra time for C compilation without extending test execution', async () => {
  const delays = [];
  const commands = [];
  const vscode = {
    workspace: { getConfiguration: () => ({ get: (_name, fallback) => fallback }) }
  };
  const childProcess = {
    spawn(command, args) {
      commands.push({ command, args });
      const child = new EventEmitter();
      child.stdout = new EventEmitter();
      child.stderr = new EventEmitter();
      child.kill = () => {};
      process.nextTick(() => {
        if (commands.length === 2) {
          child.stdout.emit('data', Buffer.from('{"passed":1,"failed":0,"tests":[]}'));
        }
        child.emit('close', 0);
      });
      return child;
    }
  };
  const file = path.join(__dirname, '..', 'extension.js');
  const sandbox = {
    module: { exports: {} },
    require: (name) => name === 'vscode' ? vscode : name === 'child_process' ? childProcess : require(name),
    process: { platform: process.platform, env: { SUDO_GCC: 'gcc' } },
    setTimeout: (_callback, delay) => { delays.push(delay); return {}; },
    clearTimeout() {},
    console
  };
  const source = fs.readFileSync(file, 'utf8') + '\nmodule.exports.testRunCTests = runCTests; module.exports.testSetCurrent = (value) => { current = value; };';
  vm.runInNewContext(source, sandbox, { filename: file });
  const directory = path.join(__dirname, 'sample');
  sandbox.module.exports.testSetCurrent({
    directory,
    solution: path.join(directory, 'solution.c'),
    config: { tests: 'tests.c' }
  });

  const result = await sandbox.module.exports.testRunCTests({ extensionPath: __dirname });
  assert.equal(result.passed, 1);
  assert.equal(result.failed, 0);
  assert.deepEqual(delays, [120000, 10000]);
  assert.equal(commands[0].command, 'gcc');
  assert.equal(commands[0].args[0], '-std=c11');
  assert.equal(commands.length, 2);
});
