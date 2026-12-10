#!/usr/bin/env bash
set -Eeuo pipefail

EXTENSION_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${1:?Usage: prepare-scratch.sh WORK_DIR}"
OUTPUT_DIR="$EXTENSION_DIR/media/scratch"
SCRATCH_COMMIT="dae2a97a5bb0cd8a7513fafd60f9e7488f2a89a4"
SCRATCH_SHA256="98291be7eb65229e5c3e5296edb0f69ece2b9bd9318e4a1a22540595f7671093"
NODE_SHA256="3c624e9fbe07e3217552ec52a0f84e2bdc2e6ffa7348f3fdfb9fbf8f42e23fcf"

for tool in curl unzip 7z sha256sum cygpath; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Commande requise absente : $tool" >&2; exit 1; }
done
if [[ -e "$OUTPUT_DIR" && ! -f "$OUTPUT_DIR/.sudo-scratch-generated" ]]; then
  echo "Refus de remplacer un dossier Scratch non généré par SUDO : $OUTPUT_DIR" >&2
  exit 1
fi
mkdir -p "$WORK_DIR" "$EXTENSION_DIR/media"
WORK_DIR="$(cd -- "$WORK_DIR" && pwd)"
DOWNLOADS="$WORK_DIR/downloads"
mkdir -p "$DOWNLOADS"

fetch_checked() {
  local url="$1" file="$2" sha="$3"
  if [[ ! -f "$file" ]] || ! printf '%s  %s\n' "$sha" "$file" | sha256sum --check --status; then
    rm -f -- "$file"
    curl --fail --location --retry 3 --retry-delay 2 --output "$file" "$url"
  fi
  printf '%s  %s\n' "$sha" "$file" | sha256sum --check --status || {
    echo "Empreinte incorrecte : $file" >&2; exit 1;
  }
}
fetch_checked "https://nodejs.org/dist/v22.21.1/node-v22.21.1-win-x64.zip" "$DOWNLOADS/node.zip" "$NODE_SHA256"
fetch_checked "https://github.com/scratchfoundation/scratch-gui/archive/$SCRATCH_COMMIT.zip" "$DOWNLOADS/scratch-source.zip" "$SCRATCH_SHA256"

unzip -q -o "$DOWNLOADS/node.zip" -d "$WORK_DIR"
unzip -q -o "$DOWNLOADS/scratch-source.zip" -d "$WORK_DIR"
NODE_DIR="$WORK_DIR/node-v22.21.1-win-x64"
SOURCE_DIR="$WORK_DIR/scratch-gui-$SCRATCH_COMMIT"
export PATH="$NODE_DIR:$PATH"
export CI=true
export NODE_OPTIONS="--max-old-space-size=6144"
(
  cd "$SOURCE_DIR"
  LOCK_HASH="$(sha256sum package-lock.json | cut -d ' ' -f 1)"
  if [[ ! -f node_modules/.sudo-lock-sha ]] || [[ "$(cat node_modules/.sudo-lock-sha)" != "$LOCK_HASH" ]]; then
    npm.cmd ci --ignore-scripts --no-audit --no-fund
    printf '%s\n' "$LOCK_HASH" > node_modules/.sudo-lock-sha
  fi
  node.exe "$(cygpath -w "$EXTENSION_DIR/scratch/prepare-source.js")" \
    "$(cygpath -w "$SOURCE_DIR")" "$(cygpath -w "$EXTENSION_DIR/scratch/bridge.js")"
  npm.cmd run prepublish
  npm.cmd run build
)

STAGING="$(mktemp -d "$EXTENSION_DIR/media/.scratch-staging-XXXXXX")"
trap 'rm -rf -- "$STAGING"' EXIT
cp "$SOURCE_DIR/build/gui.js" "$SOURCE_DIR/build/extension-worker.js" "$STAGING/"
cp -R "$SOURCE_DIR/build/static" "$SOURCE_DIR/build/chunks" "$STAGING/"
cp "$SOURCE_DIR/LICENSE" "$STAGING/SCRATCH-LICENSE.txt"
(
  cd "$SOURCE_DIR"
  7z a -t7z -mx=9 -mmt=2 -ms=on "$(cygpath -w "$STAGING/Scratch-source.7z")" '*' \
    '-xr!node_modules' '-xr!build' '-xr!dist' '-xr!.git' '-xr!coverage' '-xr!*.log' >/dev/null
)
cp "$EXTENSION_DIR/scratch/bridge.js" "$EXTENSION_DIR/scratch/prepare-source.js" \
  "$EXTENSION_DIR/scratch/SCRATCH-SOURCE.txt" "$STAGING/"
node.exe "$(cygpath -w "$EXTENSION_DIR/scratch/collect-licenses.js")" \
  "$(cygpath -w "$SOURCE_DIR")" "$(cygpath -w "$STAGING/THIRD-PARTY-NOTICES.txt")"
printf '%s\n' "$SCRATCH_COMMIT" > "$STAGING/.sudo-scratch-generated"
if [[ -e "$OUTPUT_DIR" ]]; then rm -rf -- "$OUTPUT_DIR"; fi
mv -- "$STAGING" "$OUTPUT_DIR"
trap - EXIT
printf 'Éditeur Scratch préparé : %s\n' "$OUTPUT_DIR"
