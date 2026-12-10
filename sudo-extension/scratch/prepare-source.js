const fs = require('fs');
const path = require('path');

const [source, bridge] = process.argv.slice(2);
if (!source || !bridge) throw new Error('Usage: node prepare-source.js <scratch-source> <bridge.js>');

function replaceOnce(file, before, after) {
  const contents = fs.readFileSync(file, 'utf8');
  if (!contents.includes(before) || contents.indexOf(before) !== contents.lastIndexOf(before)) {
    throw new Error(`Scratch source has changed: ${file}`);
  }
  fs.writeFileSync(file, contents.replace(before, after));
}

const playground = path.join(source, 'src', 'playground');
fs.copyFileSync(bridge, path.join(playground, 'sudo-bridge.js'));
replaceOnce(path.join(playground, 'index.jsx'), '// Polyfills\n', "import './sudo-bridge';\n\n// Polyfills\n");
replaceOnce(path.join(source, 'src', 'lib', 'vm-manager-hoc.jsx'),
  '                    this.props.onLoadedProject(this.props.loadingState, this.props.canSave);\n',
  '                    this.props.onLoadedProject(this.props.loadingState, this.props.canSave);\n' +
  '                    if (window.sudoScratchReady) window.sudoScratchReady(this.props.vm);\n');
