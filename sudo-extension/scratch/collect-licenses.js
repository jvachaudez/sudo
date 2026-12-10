const fs = require('fs');
const path = require('path');

const [source, output] = process.argv.slice(2);
if (!source || !output) throw new Error('Usage: node collect-licenses.js <scratch-source> <output>');
const seen = new Set();
const notices = [];

function visitModules(modules) {
  if (!fs.existsSync(modules)) return;
  for (const entry of fs.readdirSync(modules, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
    const location = path.join(modules, entry.name);
    if (entry.name.startsWith('@')) {
      visitModules(location);
      continue;
    }
    const manifest = path.join(location, 'package.json');
    if (fs.existsSync(manifest)) {
      const pkg = JSON.parse(fs.readFileSync(manifest, 'utf8'));
      const id = `${pkg.name}@${pkg.version}`;
      if (!seen.has(id)) {
        seen.add(id);
        const files = fs.readdirSync(location).filter(name => /^(?:licen[cs]e|copying|notice)(?:\..*)?$/i.test(name));
        const texts = files.filter(name => fs.statSync(path.join(location, name)).isFile())
          .map(name => `${name}:\n${fs.readFileSync(path.join(location, name), 'utf8')}`);
        notices.push(`===== ${id} (${typeof pkg.license === 'string' ? pkg.license : 'see package'}) =====\n${texts.join('\n\n') || 'See package metadata and source.'}\n`);
      }
    }
    visitModules(path.join(location, 'node_modules'));
  }
}

visitModules(path.join(source, 'node_modules'));
fs.writeFileSync(output, notices.sort().join('\n'), 'utf8');
