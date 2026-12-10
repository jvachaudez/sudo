#!/usr/bin/env bash
set -Eeuo pipefail

# Build à exécuter dans Git Bash sous Windows.
# Il produit dist/SUDO.zip puis installe SUDO dans C:\Program Files\SUDO.

BUILD_SCRIPT_VERSION="0.6.0"

PROJECT_NAME="SUDO"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_FILE="$SCRIPT_DIR/$(basename -- "${BASH_SOURCE[0]}")"
BUILD_DIR="$SCRIPT_DIR/build"
DIST_DIR="$SCRIPT_DIR/dist"
APP_DIR="$BUILD_DIR/$PROJECT_NAME"
DOWNLOAD_DIR="$BUILD_DIR/downloads"
EXTENSION_SOURCE="$SCRIPT_DIR/sudo-extension"
INSTALL_PARENT="/c/Program Files"
INSTALL_DIR="$INSTALL_PARENT/$PROJECT_NAME"

INSTALL_AFTER_BUILD=true
CACHE_DIR=""
VARIANT=""
VARIANT_EXPLICIT=false

usage() {
  cat <<EOF
Usage : $(basename -- "$0") [--python|--c] [--no-install] [--cache-dir DIR]

Options :
  --python           Construire la variante Python (par defaut) : Python portable + paquets + tests Python.
  --c                Construire la variante C : MinGW-w64 (gcc) + tests C. Aucun Python embarque.
  --no-install       Construire l'archive/l'executable sans installer dans C:\Program Files\SUDO.
  --cache-dir DIR    Conserver/reutiliser les telechargements (VSCodium, Python/MinGW, Mermaid, paquets pip, VSIX)
                     dans DIR pour eviter de les retelecharger.
  -h, --help         Afficher cette aide.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --python)
      if [[ "$VARIANT_EXPLICIT" == true && "$VARIANT" != "python" ]]; then
        die "Options incompatibles : --python et --c sont mutuellement exclusives."
      fi
      VARIANT="python"
      VARIANT_EXPLICIT=true
      shift
      ;;
    --c|--clang)
      if [[ "$VARIANT_EXPLICIT" == true && "$VARIANT" != "c" ]]; then
        die "Options incompatibles : --python et --c sont mutuellement exclusives."
      fi
      VARIANT="c"
      VARIANT_EXPLICIT=true
      shift
      ;;
    --no-install)
      INSTALL_AFTER_BUILD=false
      shift
      ;;
    --cache-dir)
      [[ $# -ge 2 ]] || die "L'option --cache-dir attend un chemin."
      CACHE_DIR="$2"
      shift 2
      ;;
    --cache-dir=*)
      CACHE_DIR="${1#*=}"
      [[ -n "$CACHE_DIR" ]] || die "L'option --cache-dir attend un chemin."
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$VARIANT" ]]; then
  VARIANT="python"
fi

if [[ -n "$CACHE_DIR" ]]; then
  mkdir -p -- "$CACHE_DIR"
  CACHE_DIR="$(cd -- "$CACHE_DIR" && pwd)"
  DOWNLOAD_DIR="$CACHE_DIR/downloads"
  PIP_CACHE_DIR="$CACHE_DIR/pip"
  EXTENSIONS_CACHE_DIR="$CACHE_DIR/extensions"
  mkdir -p -- "$DOWNLOAD_DIR" "$PIP_CACHE_DIR" "$EXTENSIONS_CACHE_DIR"
fi

PYTHON_VERSION="${PYTHON_VERSION:-3.13.15}"
MERMAID_VERSION="${MERMAID_VERSION:-11.4.1}"
MINGW_VERSION="${MINGW_VERSION:-14.2.0}"
MINGW_RT="${MINGW_RT:-v12}"
MINGW_REV="${MINGW_REV:-rev2}"
MINGW_ARCHIVE_NAME="winlibs-x86_64-posix-seh-gcc-${MINGW_VERSION}-mingw-w64ucrt-${MINGW_VERSION}-${MINGW_RT}-${MINGW_REV}.zip"
MINGW_URL="${MINGW_URL:-https://github.com/brechtsanders/winlibs_mingw/releases/download/${MINGW_VERSION}posix-${MINGW_VERSION}-ucrt-r2/${MINGW_ARCHIVE_NAME}}"
PYTHON_PACKAGES=(
  numpy matplotlib pandas ipykernel
  scipy sympy pint openpyxl pytest control seaborn scikit-learn
  tensorflow opencv-python segno
)

case "$VARIANT" in
  python)
    ARTIFACT_BASENAME="SUDO-Python"
    EXTENSIONS=(
      ms-python.python@2026.4.0
      ms-python.vscode-python-envs@1.36.0
      ms-python.debugpy
      ms-toolsai.jupyter
      yzhang.markdown-all-in-one
      bierner.markdown-mermaid
    )
    ;;
  c)
    ARTIFACT_BASENAME="SUDO-C"
    EXTENSIONS=(
      ms-vscode.cpptools
      yzhang.markdown-all-in-one
      bierner.markdown-mermaid
    )
    ;;
  *)
    die "Variante inconnue : $VARIANT"
    ;;
esac

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$1"; }
ok() { printf '\033[1;32mOK\033[0m %s\n' "$1"; }
die() { printf '\033[1;31mErreur :\033[0m %s\n' "$1" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || die "Commande requise absente : $1"; }

download() {
  local url="$1" output="$2" force="${3:-}"
  if [[ "$force" != "--force" && -s "$output" ]]; then
    printf 'Cache : %s\n' "$output"
    return 0
  fi
  mkdir -p -- "$(dirname -- "$output")"
  local tmp="$output.part"
  curl --fail --location --retry 3 --retry-delay 2 --output "$tmp" "$url"
  mv -f -- "$tmp" "$output"
}

safe_clean() {
  local target="$1"
  [[ -n "$target" && "$target" == "$SCRIPT_DIR"/* && "$target" != "$SCRIPT_DIR" ]] \
    || die "Refus de nettoyer un chemin non sûr : $target"
  rm -rf -- "$target"
}

safe_clean_install() {
  local target="$1"
  [[ "$target" == "/c/Program Files/SUDO" && "$target" == "$INSTALL_DIR" ]] \
    || die "Refus de supprimer un répertoire d'installation non autorisé : $target"
  rm -rf -- "$target"
}

log "Verification de la machine de build"
printf 'Script de build SUDO : version %s\n' "$BUILD_SCRIPT_VERSION"
printf 'Script execute : %s\n' "$SCRIPT_FILE"
printf 'Variante : %s\n' "$VARIANT"
for tool in curl jq unzip 7z cygpath sha256sum; do require "$tool"; done
CSC="$(cygpath -u "$WINDIR")/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
[[ -f "$CSC" ]] || die "Compilateur .NET Framework introuvable : $CSC"
[[ -f "$SCRIPT_DIR/sudo-launcher.cs" ]] || die "Source du lanceur portable introuvable."
if [[ "$VARIANT" == "python" ]]; then
  for file in pet.exe LICENSE.txt ThirdPartyNotices.html; do
    [[ -f "$SCRIPT_DIR/assets/python-env-tools/$file" ]] || die "Composant PET absent : $file"
  done
fi
[[ -d "$EXTENSION_SOURCE" ]] || die "Dossier absent : $EXTENSION_SOURCE"
if [[ "$INSTALL_AFTER_BUILD" == true ]]; then
  if [[ "$VARIANT" != "python" ]]; then
    die "L'installation automatique est supportee uniquement pour la variante --python (chemin fixe C:\\Program Files\\SUDO). Utilisez --c --no-install pour la variante C."
  fi
  require powershell.exe
  [[ -d "$INSTALL_PARENT" ]] || die "Repertoire Windows introuvable : C:\\Program Files"
  ADMIN_STATUS="$({
    powershell.exe -NoProfile -NonInteractive -Command \
      '$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent()); $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
  } 2>/dev/null | tr -d '\r\n')"
  [[ "$ADMIN_STATUS" == "True" ]] \
    || die "Lancez Git Bash en tant qu'administrateur pour installer dans C:\\Program Files\\SUDO."
fi
ok "Prerequis disponibles"

INSTALL_AFTER_BUILD=true
CACHE_DIR=""
VARIANT="python"

usage() {
  cat <<EOF
Usage : $(basename -- "$0") [--python|--c] [--no-install] [--cache-dir DIR]

Options :
  --python           Construire la variante Python (par d?faut) : Python portable + paquets + tests Python.
  --c                Construire la variante C : MinGW-w64 (gcc) + tests C. Aucun Python embarqu?.
  --no-install       Construire l'archive/l'ex?cutable sans installer dans C:\Program Files\SUDO.
  --cache-dir DIR    Conserver/r?utiliser les t?l?chargements (VSCodium, Python/MinGW, Mermaid, paquets pip, VSIX)
                     dans DIR pour ?viter de les ret?l?charger.
  -h, --help         Afficher cette aide.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --python)
      VARIANT="python"
      shift
      ;;
    --c)
      VARIANT="c"
      shift
      ;;
    --no-install)
      INSTALL_AFTER_BUILD=false
      shift
      ;;
    --cache-dir)
      [[ $# -ge 2 ]] || die "L'option --cache-dir attend un chemin."
      CACHE_DIR="$2"
      shift 2
      ;;
    --cache-dir=*)
      CACHE_DIR="${1#*=}"
      [[ -n "$CACHE_DIR" ]] || die "L'option --cache-dir attend un chemin."
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -n "$CACHE_DIR" ]]; then
  mkdir -p -- "$CACHE_DIR"
  CACHE_DIR="$(cd -- "$CACHE_DIR" && pwd)"
  DOWNLOAD_DIR="$CACHE_DIR/downloads"
  PIP_CACHE_DIR="$CACHE_DIR/pip"
  EXTENSIONS_CACHE_DIR="$CACHE_DIR/extensions"
  mkdir -p -- "$DOWNLOAD_DIR" "$PIP_CACHE_DIR" "$EXTENSIONS_CACHE_DIR"
fi

PYTHON_VERSION="${PYTHON_VERSION:-3.13.15}"
MERMAID_VERSION="${MERMAID_VERSION:-11.4.1}"
MINGW_VERSION="${MINGW_VERSION:-14.2.0}"
MINGW_RT="${MINGW_RT:-v12}"
MINGW_REV="${MINGW_REV:-rev2}"
MINGW_ARCHIVE_NAME="winlibs-x86_64-posix-seh-gcc-${MINGW_VERSION}-mingw-w64ucrt-${MINGW_VERSION}-${MINGW_RT}-${MINGW_REV}.zip"
MINGW_URL="${MINGW_URL:-https://github.com/brechtsanders/winlibs_mingw/releases/download/${MINGW_VERSION}posix-${MINGW_VERSION}-ucrt-r2/${MINGW_ARCHIVE_NAME}}"
PYTHON_PACKAGES=(
  numpy matplotlib pandas ipykernel
  scipy sympy pint openpyxl pytest control seaborn scikit-learn
  tensorflow opencv-python segno
)

case "$VARIANT" in
  python)
    ARTIFACT_BASENAME="SUDO-Python"
    EXTENSIONS=(
      ms-python.python@2026.4.0
      ms-python.vscode-python-envs@1.36.0
      ms-python.debugpy
      ms-toolsai.jupyter
      yzhang.markdown-all-in-one
      bierner.markdown-mermaid
    )
    ;;
  c)
    ARTIFACT_BASENAME="SUDO-C"
    EXTENSIONS=(
      ms-vscode.cpptools
      yzhang.markdown-all-in-one
      bierner.markdown-mermaid
    )
    ;;
  *)
    die "Variante inconnue : $VARIANT"
    ;;
esac

log() { printf '\n\033[1;34m==>\033[0m %s\n' "$1"; }
ok() { printf '\033[1;32mOK\033[0m %s\n' "$1"; }
die() { printf '\033[1;31mErreur :\033[0m %s\n' "$1" >&2; exit 1; }
require() { command -v "$1" >/dev/null 2>&1 || die "Commande requise absente : $1"; }

download() {
  local url="$1" output="$2" force="${3:-}"
  if [[ "$force" != "--force" && -s "$output" ]]; then
    printf 'Cache : %s\n' "$output"
    return 0
  fi
  mkdir -p -- "$(dirname -- "$output")"
  local tmp="$output.part"
  curl --fail --location --retry 3 --retry-delay 2 --output "$tmp" "$url"
  mv -f -- "$tmp" "$output"
}

safe_clean() {
  local target="$1"
  [[ -n "$target" && "$target" == "$SCRIPT_DIR"/* && "$target" != "$SCRIPT_DIR" ]] \
    || die "Refus de nettoyer un chemin non sûr : $target"
  rm -rf -- "$target"
}

safe_clean_install() {
  local target="$1"
  [[ "$target" == "/c/Program Files/SUDO" && "$target" == "$INSTALL_DIR" ]] \
    || die "Refus de supprimer un répertoire d'installation non autorisé : $target"
  rm -rf -- "$target"
}

log "Verification de la machine de build"
printf 'Script de build SUDO : version %s\n' "$BUILD_SCRIPT_VERSION"
printf 'Script execute : %s\n' "$SCRIPT_FILE"
printf 'Variante : %s\n' "$VARIANT"
for tool in curl jq unzip 7z cygpath sha256sum; do require "$tool"; done
CSC="$(cygpath -u "$WINDIR")/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
[[ -f "$CSC" ]] || die "Compilateur .NET Framework introuvable : $CSC"
[[ -f "$SCRIPT_DIR/sudo-launcher.cs" ]] || die "Source du lanceur portable introuvable."
if [[ "$VARIANT" == "python" ]]; then
  for file in pet.exe LICENSE.txt ThirdPartyNotices.html; do
    [[ -f "$SCRIPT_DIR/assets/python-env-tools/$file" ]] || die "Composant PET absent : $file"
  done
fi
[[ -d "$EXTENSION_SOURCE" ]] || die "Dossier absent : $EXTENSION_SOURCE"
if [[ "$INSTALL_AFTER_BUILD" == true ]]; then
  if [[ "$VARIANT" != "python" ]]; then
    die "L'installation automatique est supportee uniquement pour la variante --python (chemin fixe C:\\Program Files\\SUDO). Utilisez --c --no-install."
  fi
  require powershell.exe
  [[ -d "$INSTALL_PARENT" ]] || die "Repertoire Windows introuvable : C:\\Program Files"
  ADMIN_STATUS="$({
    powershell.exe -NoProfile -NonInteractive -Command \
      '$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent()); $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
  } 2>/dev/null | tr -d '\r\n')"
  [[ "$ADMIN_STATUS" == "True" ]] \
    || die "Lancez Git Bash en tant qu'administrateur pour installer dans C:\\Program Files\\SUDO."
fi
ok "Prérequis disponibles"

log "Nettoyage des anciens builds"
safe_clean "$BUILD_DIR"
safe_clean "$DIST_DIR"
mkdir -p "$APP_DIR" "$DOWNLOAD_DIR" "$DIST_DIR"
ok "Build propre initialisé"

if [[ -n "$CACHE_DIR" ]]; then
  printf 'Cache des t?l?chargements : %s\n' "$CACHE_DIR"
fi

log "Téléchargement du moteur Mermaid $MERMAID_VERSION"
mkdir -p "$EXTENSION_SOURCE/media"
download \
  "https://cdn.jsdelivr.net/npm/mermaid@$MERMAID_VERSION/dist/mermaid.min.js" \
  "$EXTENSION_SOURCE/media/mermaid.min.js"
download \
  "https://cdn.jsdelivr.net/npm/mermaid@$MERMAID_VERSION/LICENSE" \
  "$EXTENSION_SOURCE/media/mermaid-LICENSE.txt"
ok "Mermaid sera intégré au VSIX pour une utilisation hors ligne"

log "Téléchargement de VSCodium"
VSCODIUM_JSON="$DOWNLOAD_DIR/vscodium.json"
if [[ -n "$CACHE_DIR" && -s "$DOWNLOAD_DIR/vscodium-version.txt" && -s "$DOWNLOAD_DIR/VSCodium-win32-x64-$(cat "$DOWNLOAD_DIR/vscodium-version.txt").zip" ]]; then
  VSCODIUM_VERSION="$(cat "$DOWNLOAD_DIR/vscodium-version.txt")"
  printf 'Cache : VSCodium %s\n' "$VSCODIUM_VERSION"
else
  download "https://api.github.com/repos/VSCodium/vscodium/releases/latest" "$VSCODIUM_JSON" --force
  VSCODIUM_VERSION="$(jq -er '.tag_name' "$VSCODIUM_JSON")"
  printf '%s\n' "$VSCODIUM_VERSION" > "$DOWNLOAD_DIR/vscodium-version.txt"
fi
VSCODIUM_URL="https://github.com/VSCodium/vscodium/releases/download/${VSCODIUM_VERSION}/VSCodium-win32-x64-${VSCODIUM_VERSION}.zip"
VSCODIUM_ARCHIVE="$DOWNLOAD_DIR/VSCodium-win32-x64-${VSCODIUM_VERSION}.zip"
download "$VSCODIUM_URL" "$VSCODIUM_ARCHIVE"
unzip -q "$VSCODIUM_ARCHIVE" -d "$APP_DIR"
mkdir -p "$APP_DIR/data/extensions" "$APP_DIR/data/user-data/User"
[[ -f "$APP_DIR/VSCodium.exe" ]] || die "VSCodium.exe absent après extraction."
ok "VSCodium $VSCODIUM_VERSION installé en mode portable"

if [[ "$VARIANT" == "python" ]]; then
  log "Installation de Python portable $PYTHON_VERSION"
  PYTHON_DIR="$APP_DIR/tools/python"
  mkdir -p "$PYTHON_DIR"
  PYTHON_ARCHIVE="$DOWNLOAD_DIR/python-$PYTHON_VERSION-embed-amd64.zip"
  download "https://www.python.org/ftp/python/$PYTHON_VERSION/python-$PYTHON_VERSION-embed-amd64.zip" "$PYTHON_ARCHIVE"
  unzip -q "$PYTHON_ARCHIVE" -d "$PYTHON_DIR"
  [[ -f "$PYTHON_DIR/python.exe" ]] || die "python.exe absent apres extraction."
  printf 'Python executable : %s\n' "$PYTHON_DIR/python.exe"
  PTH_FILE="$(find "$PYTHON_DIR" -maxdepth 1 -name 'python*._pth' -print -quit)"
  [[ -n "$PTH_FILE" ]] || die "Fichier python*._pth introuvable."
  sed -i 's/^#import site/import site/' "$PTH_FILE"
  grep -qxF 'Lib/site-packages' "$PTH_FILE" || printf '\nLib/site-packages\n' >> "$PTH_FILE"
  mkdir -p "$PYTHON_DIR/Lib/site-packages"
  download "https://bootstrap.pypa.io/get-pip.py" "$DOWNLOAD_DIR/get-pip.py"
  "$PYTHON_DIR/python.exe" --version
  "$PYTHON_DIR/python.exe" "$DOWNLOAD_DIR/get-pip.py"
  printf '  - %s\n' "${PYTHON_PACKAGES[@]}"
  PIP_ARGS=(
    --disable-pip-version-check
    --no-warn-script-location
  )
  if [[ -n "${PIP_CACHE_DIR:-}" ]]; then
    PIP_ARGS+=(--cache-dir "$PIP_CACHE_DIR")
  fi
  "$PYTHON_DIR/python.exe" -m pip install "${PIP_ARGS[@]}" "${PYTHON_PACKAGES[@]}"
  ok "Python et packages installes"
else
  log "Installation de MinGW-w64 (GCC) $MINGW_VERSION"
  MINGW_DIR="$APP_DIR/tools/mingw64"
  mkdir -p "$APP_DIR/tools"
  MINGW_ARCHIVE="$DOWNLOAD_DIR/$MINGW_ARCHIVE_NAME"
  download "$MINGW_URL" "$MINGW_ARCHIVE"
  rm -rf -- "$BUILD_DIR/mingw-extract"
  mkdir -p "$BUILD_DIR/mingw-extract"
  unzip -q "$MINGW_ARCHIVE" -d "$BUILD_DIR/mingw-extract"
  EXTRACTED_MINGW="$(find "$BUILD_DIR/mingw-extract" -maxdepth 2 -type d -name mingw64 -print -quit)"
  [[ -n "$EXTRACTED_MINGW" ]] || die "Dossier mingw64 introuvable dans l'archive MinGW."
  rm -rf -- "$MINGW_DIR"
  cp -R "$EXTRACTED_MINGW" "$MINGW_DIR"
  [[ -f "$MINGW_DIR/bin/gcc.exe" ]] || die "gcc.exe absent apres extraction de MinGW."
  "$MINGW_DIR/bin/gcc.exe" --version | sed -n '1p'
  ok "MinGW-w64 installe"
fi

log "Construction de l'extension SUDO"
SUDO_VSIX="$DIST_DIR/sudo-extension-0.4.0.vsix"
bash "$EXTENSION_SOURCE/scripts/package-vsix.sh" "$SUDO_VSIX" "$VARIANT"
[[ -f "$SUDO_VSIX" ]] || die "VSIX SUDO introuvable : $SUDO_VSIX"
ok "Extension SUDO empaquetee (mode $VARIANT)"

log "Installation des extensions VSCodium"
CODIUM_CMD="$APP_DIR/bin/codium.cmd"
[[ -f "$CODIUM_CMD" ]] || die "Commande VSCodium absente : $CODIUM_CMD"

install_extension() {
  local ext="$1"
  local optional="${2:-false}"
  if [[ -n "${EXTENSIONS_CACHE_DIR:-}" && "$ext" == *@* ]]; then
    local name="${ext%@*}"
    local version="${ext#*@}"
    local publisher="${name%%.*}"
    local pkg="${name#*.}"
    local vsix="$EXTENSIONS_CACHE_DIR/${name}-${version}.vsix"
    if [[ -s "$vsix" ]]; then
      printf '  - %s (cache)\n' "$ext"
      "$CODIUM_CMD" --install-extension "$vsix" --force && return 0
      if [[ "$optional" == true ]]; then
        printf '    Avertissement : extension optionnelle non installee : %s\n' "$ext"
        return 0
      fi
      return 1
    fi
    printf '  - %s\n' "$ext"
    if curl --fail --location --retry 3 --retry-delay 2 --output "$vsix.part" \
      "https://open-vsx.org/api/${publisher}/${pkg}/${version}/file/${name}-${version}.vsix"; then
      mv -f -- "$vsix.part" "$vsix"
      "$CODIUM_CMD" --install-extension "$vsix" --force && return 0
    else
      rm -f -- "$vsix.part"
      printf '    Avertissement : telechargement Open VSX impossible pour %s.\n' "$ext"
    fi
  else
    printf '  - %s\n' "$ext"
  fi
  if "$CODIUM_CMD" --install-extension "$ext" --force; then
    return 0
  fi
  if [[ "$optional" == true ]]; then
    printf '    Avertissement : extension optionnelle non installee : %s\n' "$ext"
    return 0
  fi
  die "Impossible d'installer l'extension : $ext"
}

for extension in "${EXTENSIONS[@]}"; do
  if [[ "$VARIANT" == "c" && "$extension" == "ms-vscode.cpptools" ]]; then
    install_extension "$extension" true
  else
    install_extension "$extension"
  fi
done
printf '  - sudo-extension (locale)\n'
"$CODIUM_CMD" --install-extension "$SUDO_VSIX" --force

log "Installation et vérification de Python Environment Tools"
ENV_EXTENSION_DIR="$(find "$APP_DIR/data/extensions" -maxdepth 1 -type d -name 'ms-python.vscode-python-envs-1.36.0*' -print -quit)"
[[ -n "$ENV_EXTENSION_DIR" ]] || die "Extension Python Environments 1.36.0 introuvable."
mkdir -p "$ENV_EXTENSION_DIR/python-env-tools/bin"
cp "$SCRIPT_DIR/assets/python-env-tools/"* "$ENV_EXTENSION_DIR/python-env-tools/bin/"
"$ENV_EXTENSION_DIR/python-env-tools/bin/pet.exe" resolve "$(cygpath -w "$PYTHON_DIR/python.exe")" --json \
  --cache-directory "$(cygpath -w "$BUILD_DIR/pet-cache")" > "$BUILD_DIR/pet-validation.json"
jq -e '.error == null and .version != null' "$BUILD_DIR/pet-validation.json" >/dev/null \
  || die "PET ne peut pas identifier le Python embarqué."
ok "Extensions installées et interpréteur Python détecté"

log "Création de la configuration SUDO"
mkdir -p "$APP_DIR/branding"
cp "$SCRIPT_DIR/assets/sudo.png" "$APP_DIR/branding/sudo.png"
cp "$SCRIPT_DIR/assets/sudo.ico" "$APP_DIR/branding/sudo.ico"

if [[ "$VARIANT" == "python" ]]; then
  cat > "$APP_DIR/data/user-data/User/settings.json" <<'JSON'
{
  "workbench.startupEditor": "none",
  "telemetry.telemetryLevel": "off",
  "files.autoSave": "afterDelay",
  "files.autoSaveDelay": 750,
  "editor.fontSize": 14,
  "editor.tabSize": 4,
  "python.defaultInterpreterPath": "${env:SUDO_PYTHON}",
  "sudo.autoOpen": true,
  "workbench.secondarySideBar.defaultVisibility": "visible",
  "security.workspace.trust.enabled": false
}
JSON
else
  cat > "$APP_DIR/data/user-data/User/settings.json" <<'JSON'
{
  "workbench.startupEditor": "none",
  "telemetry.telemetryLevel": "off",
  "files.autoSave": "afterDelay",
  "files.autoSaveDelay": 750,
  "editor.fontSize": 14,
  "editor.tabSize": 4,
  "sudo.autoOpen": true,
  "workbench.secondarySideBar.defaultVisibility": "visible",
  "security.workspace.trust.enabled": false,
  "C_Cpp.default.compilerPath": "${env:SUDO_GCC}"
}
JSON
fi

# Le dossier data sert uniquement pendant le build portable. Dans Program Files,
# les données modifiables doivent vivre dans le profil de chaque étudiant.
mv "$APP_DIR/data" "$APP_DIR/defaults"
ok "Configuration créée ; les données utilisateur seront placées dans LocalAppData"

log "Création des lanceurs Windows"
if [[ "$VARIANT" == "python" ]]; then
  cat > "$APP_DIR/Lancer-SUDO.bat" <<'BAT'
@echo off
setlocal
cd /d "%~dp0"
set "ROOT=%~dp0"
set "SUDO_MODE=python"
set "PYTHONHOME=%ROOT%tools\python"
set "PYTHONPATH=%ROOT%tools\python\Lib\site-packages"
set "SUDO_PYTHON=%ROOT%tools\python\python.exe"
set "PATH=%ROOT%tools\python;%ROOT%tools\python\Scripts;%SystemRoot%;%SystemRoot%\System32;%SystemRoot%\System32\WindowsPowerShell\v1.0;%SystemRoot%\System32\wbem"
set "SUDO_HOME=%LOCALAPPDATA%\SUDO-Python"

robocopy "%ROOT%defaults\extensions" "%SUDO_HOME%\extensions" /E /XO /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 exit /b 1

if not exist "%SUDO_HOME%\user-data\User\settings.json" (
    robocopy "%ROOT%defaults\user-data" "%SUDO_HOME%\user-data" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 exit /b 1
)

if /I "%~1"=="--wait" (
    start "" /wait "%ROOT%VSCodium.exe" --user-data-dir "%SUDO_HOME%\user-data" --extensions-dir "%SUDO_HOME%\extensions"
) else (
    start "" "%ROOT%VSCodium.exe" --user-data-dir "%SUDO_HOME%\user-data" --extensions-dir "%SUDO_HOME%\extensions"
)
endlocal
BAT

  cat > "$APP_DIR/Test-Environnement.bat" <<'BAT'
@echo off
setlocal
cd /d "%~dp0"
set "PATH=%~dp0tools\python;%~dp0tools\python\Scripts;%PATH%"
echo [Python]
"%~dp0tools\python\python.exe" --version || goto error
echo [Packages]
"%~dp0tools\python\python.exe" -c "import numpy, matplotlib, pandas, ipykernel, scipy, sympy, pint, openpyxl, pytest, control, seaborn, sklearn, tensorflow, cv2, segno; print('OK')" || goto error
echo Tout semble fonctionner.
pause
exit /b 0
:error
echo Une erreur a ete detectee.
pause
exit /b 1
BAT
else
  cat > "$APP_DIR/Lancer-SUDO.bat" <<'BAT'
@echo off
setlocal
cd /d "%~dp0"
set "ROOT=%~dp0"
set "SUDO_MODE=c"
set "SUDO_GCC=%ROOT%tools\mingw64\bin\gcc.exe"
set "PATH=%ROOT%tools\mingw64\bin;%SystemRoot%;%SystemRoot%\System32;%SystemRoot%\System32\WindowsPowerShell\v1.0;%SystemRoot%\System32\wbem"
set "SUDO_HOME=%LOCALAPPDATA%\SUDO-C"

robocopy "%ROOT%defaults\extensions" "%SUDO_HOME%\extensions" /E /XO /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 exit /b 1

if not exist "%SUDO_HOME%\user-data\User\settings.json" (
    robocopy "%ROOT%defaults\user-data" "%SUDO_HOME%\user-data" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 exit /b 1
)

if /I "%~1"=="--wait" (
    start "" /wait "%ROOT%VSCodium.exe" --user-data-dir "%SUDO_HOME%\user-data" --extensions-dir "%SUDO_HOME%\extensions"
) else (
    start "" "%ROOT%VSCodium.exe" --user-data-dir "%SUDO_HOME%\user-data" --extensions-dir "%SUDO_HOME%\extensions"
)
endlocal
BAT

  cat > "$APP_DIR/Test-Environnement.bat" <<'BAT'
@echo off
setlocal
cd /d "%~dp0"
set "PATH=%~dp0tools\mingw64\bin;%PATH%"
echo [GCC]
"%~dp0tools\mingw64\bin\gcc.exe" --version || goto error
echo [Compilation test]
echo int main(void){return 0;} > "%TEMP%\sudo_c_test.c"
"%~dp0tools\mingw64\bin\gcc.exe" "%TEMP%\sudo_c_test.c" -o "%TEMP%\sudo_c_test.exe" || goto error
"%TEMP%\sudo_c_test.exe" || goto error
del /q "%TEMP%\sudo_c_test.c" "%TEMP%\sudo_c_test.exe" >nul 2>nul
echo Tout semble fonctionner.
pause
exit /b 0
:error
echo Une erreur a ete detectee.
pause
exit /b 1
BAT
fi

if [[ "$VARIANT" == "python" ]]; then
  cat > "$APP_DIR/README.txt" <<EOF
$PROJECT_NAME (Python)
============================================================

Application installable dans C:\Program Files\SUDO.
Les donnees modifiables sont conservees dans %LOCALAPPDATA%\SUDO-Python.

1. Telecharger separement l'archive SUDO-Exercises et la decompresser dans Documents.
2. Double-cliquer sur C:\Program Files\SUDO\Lancer-SUDO.bat (ou SUDO-Python.exe).
3. Cliquer sur "SUDO : ouvrir Exercises" en bas a gauche.
4. Choisir le dossier Exercises complet ou un dossier de cours.
5. Choisir un exercice ; son code s'ouvre a gauche et son enonce a droite.

Les solutions sont conservees dans le dossier MesSolutions du dossier ouvert.
Pour verifier l'installation, lancer Test-Environnement.bat.

Versions du build :
- VSCodium $VSCODIUM_VERSION
- Python $PYTHON_VERSION
- SUDO 0.6.0 (variante Python)
EOF

  cat > "$APP_DIR/BUILD-INFO.txt" <<EOF
Date UTC : $(date -u '+%Y-%m-%dT%H:%M:%SZ')
Variante : python
VSCodium : $VSCODIUM_VERSION
Python : $PYTHON_VERSION
Plateforme : Windows x86-64
EOF
else
  cat > "$APP_DIR/README.txt" <<EOF
$PROJECT_NAME (C)
============================================================

Application installable dans C:\Program Files\SUDO.
Les donnees modifiables sont conservees dans %LOCALAPPDATA%\SUDO-C.

1. Telecharger separement l'archive SUDO-Exercises et la decompresser dans Documents.
2. Double-cliquer sur C:\Program Files\SUDO\Lancer-SUDO.bat (ou SUDO-C.exe).
3. Cliquer sur "SUDO : ouvrir Exercises" en bas a gauche.
4. Choisir le dossier Exercises complet ou un dossier de cours.
5. Choisir un exercice ; son code (starter.c) s'ouvre a gauche et son enonce a droite.

Les solutions sont conservees dans le dossier MesSolutions du dossier ouvert.
Pour verifier l'installation, lancer Test-Environnement.bat.

Versions du build :
- VSCodium $VSCODIUM_VERSION
- MinGW-w64 GCC : $MINGW_VERSION
- SUDO 0.6.0 (variante C)
EOF

  cat > "$APP_DIR/BUILD-INFO.txt" <<EOF
Date UTC : $(date -u '+%Y-%m-%dT%H:%M:%SZ')
Variante : c
VSCodium : $VSCODIUM_VERSION
MinGW-w64 GCC : $MINGW_VERSION
Plateforme : Windows x86-64
EOF
fi

log "Nettoyage des caches et creation de l'archive"
if [[ "$VARIANT" == "python" ]]; then
  find "$PYTHON_DIR" -type d -name __pycache__ -prune -exec rm -rf -- {} + 2>/dev/null || true
  find "$PYTHON_DIR" -type f \( -name '*.pyc' -o -name '*.pyo' \) -delete 2>/dev/null || true
fi
OUTPUT_ZIP="$DIST_DIR/${ARTIFACT_BASENAME}.zip"
(cd "$BUILD_DIR" && 7z a -tzip -mx=1 "$OUTPUT_ZIP" "$PROJECT_NAME")

log "Creation de l'executable portable"
LAUNCHER_STUB="$BUILD_DIR/sudo-launcher.exe"
OUTPUT_EXE="$DIST_DIR/${ARTIFACT_BASENAME}.exe"
MSYS_NO_PATHCONV=1 "$CSC" /nologo /target:winexe \
  /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll \
  /r:System.Windows.Forms.dll /r:System.Drawing.dll \
  "/win32icon:$(cygpath -w "$SCRIPT_DIR/assets/sudo.ico")" \
  "/out:$(cygpath -w "$LAUNCHER_STUB")" "$(cygpath -w "$SCRIPT_DIR/sudo-launcher.cs")"

STUB_WIN="$(cygpath -w "$LAUNCHER_STUB")"
ZIP_WIN="$(cygpath -w "$OUTPUT_ZIP")"
EXE_WIN="$(cygpath -w "$OUTPUT_EXE")"
powershell.exe -NoProfile -NonInteractive -Command "
  \$ErrorActionPreference = 'Stop'
  \$out = [System.IO.File]::Open('$EXE_WIN', [System.IO.FileMode]::Create)
  try {
    foreach (\$path in @('$STUB_WIN', '$ZIP_WIN')) {
      \$inp = [System.IO.File]::OpenRead(\$path)
      try { \$inp.CopyTo(\$out) } finally { \$inp.Dispose() }
    }
    \$zipLen = (Get-Item -LiteralPath '$ZIP_WIN').Length
    \$size = [BitConverter]::GetBytes([Int64]\$zipLen)
    \$out.Write(\$size, 0, 8)
    \$magic = [System.Text.Encoding]::ASCII.GetBytes('SUDO-SFX-1')
    \$out.Write(\$magic, 0, \$magic.Length)
  } finally { \$out.Dispose() }
"
ok "Build termine ($VARIANT)"
printf '\nDossier : %s\nArchive : %s\nExecutable portable : %s\n' "$APP_DIR" "$OUTPUT_ZIP" "$OUTPUT_EXE"

if [[ "$INSTALL_AFTER_BUILD" == true ]]; then
  if [[ "$VARIANT" != "python" ]]; then
    die "L'installation automatique est supportee uniquement pour la variante --python (chemin fixe C:\\Program Files\\SUDO). Utilisez --c --no-install pour la variante C."
  fi
  log "Installation dans $INSTALL_DIR"
  safe_clean_install "$INSTALL_DIR"
  mkdir -p "$INSTALL_PARENT"
  cp -R "$APP_DIR" "$INSTALL_PARENT/"

  SHORTCUT_PATH="$PUBLIC/Desktop/SUDO.lnk"
  INSTALL_DIR_WIN="$(cygpath -w "$INSTALL_DIR")"
  SHORTCUT_WIN="$(cygpath -w "$SHORTCUT_PATH")"
  ICON_WIN="$(cygpath -w "$INSTALL_DIR/branding/sudo.ico")"

  powershell.exe -NoProfile -NonInteractive -Command "\
    \$ErrorActionPreference = 'Stop'; \
    \$ws = New-Object -ComObject WScript.Shell; \
    \$shortcut = \$ws.CreateShortcut('$SHORTCUT_WIN'); \
    \$shortcut.TargetPath = '$INSTALL_DIR_WIN\\Lancer-SUDO.bat'; \
    \$shortcut.WorkingDirectory = '$INSTALL_DIR_WIN'; \
    \$shortcut.WindowStyle = 7; \
    \$shortcut.IconLocation = '$ICON_WIN,0'; \
    \$shortcut.Description = 'Lancer SUDO'; \
    \$shortcut.Save()"

  ok "Installation terminee"
  printf 'Dossier installe : %s\nRaccourci cree : %s\n' "$INSTALL_DIR" "$SHORTCUT_PATH"
else
  log "Installation ignoree (--no-install)"
fi
