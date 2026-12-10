#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
EXTENSION_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
PACKAGE_DIR="$EXTENSION_DIR/.package"
OUTPUT_FILE="${1:-$EXTENSION_DIR/dist/sudo-extension-0.4.0.vsix}"
MODE="${2:-python}"
OUTPUT_DIR="$(dirname -- "$OUTPUT_FILE")"

if command -v node >/dev/null 2>&1; then
  node --check "$EXTENSION_DIR/extension.js"
fi

if ! command -v zip >/dev/null 2>&1 && ! command -v 7z >/dev/null 2>&1; then
  echo "Erreur : la commande zip ou 7z est requise." >&2
  exit 1
fi

rm -rf -- "$PACKAGE_DIR"
mkdir -p "$PACKAGE_DIR/extension/media" "$OUTPUT_DIR"
cp "$EXTENSION_DIR/extension.js" "$PACKAGE_DIR/extension/"

json_transform() {
  if command -v node >/dev/null 2>&1 && node -e "process.exit(0)" >/dev/null 2>&1; then
    node - "$EXTENSION_DIR/package.json" "$PACKAGE_DIR/extension/package.json" "$MODE" <<'NODE'
const fs = require('fs');
const [src, dst, mode] = process.argv.slice(2);
const pkg = JSON.parse(fs.readFileSync(src, 'utf8'));
const isC = mode === 'c';
pkg.description = isC
  ? 'Exercices C avec ?nonc? et tests int?gr?s.'
  : 'Exercices Python avec ?nonc? et tests int?gr?s.';
pkg.contributes = pkg.contributes || {};
pkg.contributes.menus = pkg.contributes.menus || {};
pkg.contributes.menus['editor/title'] = [{ command: 'sudo.runTests', when: isC ? 'resourceExtname == .c' : 'resourceExtname == .py', group: 'navigation@1' }];
pkg.contributes.keybindings = [{ command: 'sudo.runTests', key: 'ctrl+shift+enter', mac: 'cmd+shift+enter', when: isC ? 'editorLangId == c' : 'editorLangId == python' }];
pkg.contributes.configuration = pkg.contributes.configuration || { title: 'SUDO', properties: {} };
pkg.contributes.configuration.properties = pkg.contributes.configuration.properties || {};
pkg.contributes.configuration.properties['sudo.mode'] = { type: 'string', enum: ['python', 'c'], default: isC ? 'c' : 'python', description: "Mode d'exercices actif (d?fini par la variante SUDO)." };
if (isC) {
  pkg.contributes.configuration.properties['sudo.gccPath'] = { type: 'string', default: '', description: 'Chemin optionnel du compilateur GCC.' };
  delete pkg.contributes.configuration.properties['sudo.pythonPath'];
} else {
  pkg.contributes.configuration.properties['sudo.pythonPath'] = { type: 'string', default: '', description: "Chemin optionnel de l'interpr?teur Python." };
  delete pkg.contributes.configuration.properties['sudo.gccPath'];
}
fs.writeFileSync(dst, JSON.stringify(pkg, null, 2) + '\n');
NODE
    return
  fi

  local py=()
  if command -v py >/dev/null 2>&1 && py -3 -c "import json" >/dev/null 2>&1; then py=(py -3);
  elif command -v python3 >/dev/null 2>&1 && python3 -c "import json" >/dev/null 2>&1; then py=(python3);
  elif command -v python >/dev/null 2>&1 && python -c "import json" >/dev/null 2>&1; then py=(python);
  fi
  if [[ ${#py[@]} -gt 0 ]]; then
    "${py[@]}" - "$EXTENSION_DIR/package.json" "$PACKAGE_DIR/extension/package.json" "$MODE" <<'PY'
import json, sys
src, dst, mode = sys.argv[1:4]
pkg = json.load(open(src, encoding='utf-8'))
is_c = mode == 'c'
pkg['description'] = 'Exercices C avec ?nonc? et tests int?gr?s.' if is_c else 'Exercices Python avec ?nonc? et tests int?gr?s.'
pkg.setdefault('contributes', {})
pkg['contributes'].setdefault('menus', {})['editor/title'] = [{'command': 'sudo.runTests', 'when': 'resourceExtname == .c' if is_c else 'resourceExtname == .py', 'group': 'navigation@1'}]
pkg['contributes']['keybindings'] = [{'command': 'sudo.runTests', 'key': 'ctrl+shift+enter', 'mac': 'cmd+shift+enter', 'when': 'editorLangId == c' if is_c else 'editorLangId == python'}]
props = pkg['contributes'].setdefault('configuration', {'title': 'SUDO', 'properties': {}}).setdefault('properties', {})
props['sudo.mode'] = {'type': 'string', 'enum': ['python', 'c'], 'default': 'c' if is_c else 'python', 'description': "Mode d'exercices actif (d?fini par la variante SUDO)."}
if is_c:
    props['sudo.gccPath'] = {'type': 'string', 'default': '', 'description': 'Chemin optionnel du compilateur GCC.'}
    props.pop('sudo.pythonPath', None)
else:
    props['sudo.pythonPath'] = {'type': 'string', 'default': '', 'description': "Chemin optionnel de l'interpr?teur Python."}
    props.pop('sudo.gccPath', None)
open(dst, 'w', encoding='utf-8').write(json.dumps(pkg, ensure_ascii=False, indent=2) + '\n')
PY
    return
  fi

  echo "Erreur : node ou python (fonctionnel) est requis pour generer le package.json de l'extension." >&2
  echo "Astuce : installez Node, ou assurez-vous que 'py -3' / 'python3' est disponible dans Git Bash." >&2
  exit 1
}

json_transform
[[ -f "$EXTENSION_DIR/media/mermaid.min.js" ]] || {
  echo "Erreur : media/mermaid.min.js est absent. Lancez le build principal." >&2
  exit 1
}
[[ -f "$EXTENSION_DIR/media/mermaid-LICENSE.txt" ]] || {
  echo "Erreur : media/mermaid-LICENSE.txt est absent. Lancez le build principal." >&2
  exit 1
}
cp \
  "$EXTENSION_DIR/media/mermaid.min.js" \
  "$EXTENSION_DIR/media/mermaid-LICENSE.txt" \
  "$EXTENSION_DIR/media/sudo.png" \
  "$PACKAGE_DIR/extension/media/"
cp "$EXTENSION_DIR/vsix/extension.vsixmanifest" "$PACKAGE_DIR/"
cp "$EXTENSION_DIR/vsix/[Content_Types].xml" "$PACKAGE_DIR/"

rm -f -- "$OUTPUT_FILE"
if command -v zip >/dev/null 2>&1; then
  (cd "$PACKAGE_DIR" && zip -q -r "$OUTPUT_FILE" '[Content_Types].xml' extension.vsixmanifest extension)
else
  (cd "$PACKAGE_DIR" && 7z a -tzip -mx=7 "$OUTPUT_FILE" '[Content_Types].xml' extension.vsixmanifest extension >/dev/null)
fi
rm -rf -- "$PACKAGE_DIR"
echo "$OUTPUT_FILE"
