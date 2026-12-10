const vscode = require('vscode');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const MAX_PROJECT_BYTES = 50 * 1024 * 1024;
let active = null;

function html(panel, context) {
  const resource = vscode.Uri.joinPath(context.extensionUri, 'media', 'scratch');
  const script = panel.webview.asWebviewUri(vscode.Uri.joinPath(resource, 'gui.js'));
  const nonce = crypto.randomBytes(16).toString('base64');
  const origin = panel.webview.cspSource;
  return `<!doctype html><html lang="fr"><head><meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src ${origin} 'nonce-${nonce}' 'unsafe-eval' blob:; style-src ${origin} 'unsafe-inline'; img-src ${origin} https://assets.scratch.mit.edu data: blob:; font-src ${origin} data:; media-src ${origin} https://assets.scratch.mit.edu data: blob:; connect-src ${origin} https://assets.scratch.mit.edu; worker-src blob:;">
<style>html,body{margin:0;height:100%;overflow:auto}#sudo-toolbar{height:40px;display:flex;align-items:center;gap:12px;padding:4px 12px;background:var(--vscode-editor-background);color:var(--vscode-foreground);font-family:var(--vscode-font-family)}#sudo-toolbar button{padding:5px 12px;border:0;background:var(--vscode-button-background);color:var(--vscode-button-foreground);cursor:pointer}body>div:first-of-type{height:calc(100% - 40px)}</style>
<script nonce="${nonce}" defer src="${script}"></script></head><body>
<header id="sudo-toolbar"><button id="sudo-save">Enregistrer dans SUDO</button><span>Les modifications sont aussi enregistrées automatiquement.</span></header>
<script nonce="${nonce}">document.getElementById('sudo-save').addEventListener('click',()=>{if(window.sudoScratchSave)window.sudoScratchSave();});</script>
</body></html>`;
}

async function writeProject(file, data) {
  if (typeof data !== 'string' || data.length > Math.ceil(MAX_PROJECT_BYTES / 3) * 4 + 4 ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(data)) {
    throw new Error('Projet Scratch invalide ou trop volumineux.');
  }
  const bytes = Buffer.from(data, 'base64');
  if (bytes.length < 4 || bytes.length > MAX_PROJECT_BYTES || bytes[0] !== 0x50 || bytes[1] !== 0x4b) {
    throw new Error('Le projet Scratch enregistré est invalide.');
  }
  const temporary = path.join(path.dirname(file), `.sudo-scratch-${crypto.randomBytes(12).toString('hex')}.tmp`);
  try {
    await fs.promises.writeFile(temporary, bytes, { flag: 'wx' });
    await fs.promises.rename(temporary, file);
  } finally {
    await fs.promises.unlink(temporary).catch(() => {});
  }
}

function createSession(context, file, title) {
  const gui = vscode.Uri.joinPath(context.extensionUri, 'media', 'scratch');
  if (!fs.existsSync(path.join(gui.fsPath, 'gui.js'))) {
    throw new Error('L’éditeur Scratch est absent. Reconstruisez SUDO avec le support Scratch.');
  }
  const panel = vscode.window.createWebviewPanel(
    'sudo.scratch', `Scratch · ${title}`, vscode.ViewColumn.One,
    { enableScripts: true, retainContextWhenHidden: true, localResourceRoots: [gui] }
  );
  const state = {
    panel, file, loaded: false, dirty: false, revision: 0, savedRevision: 0,
    disposed: false, pending: null, saveLoop: null, timer: null, nextId: 0
  };
  state.ready = new Promise((resolve, reject) => {
    state.resolveReady = resolve;
    state.rejectReady = reject;
    state.readyTimer = setTimeout(() => reject(new Error('Le chargement de l’éditeur Scratch a expiré.')), 120000);
  });
  context.subscriptions.push(panel);

  function report(error) {
    vscode.window.showErrorMessage(`SUDO Scratch : ${error.message || error}`);
  }

  function requestSave() {
    return new Promise((resolve, reject) => {
      if (state.disposed || !state.loaded) return reject(new Error('Le projet Scratch n’est pas prêt.'));
      const id = ++state.nextId;
      const timer = setTimeout(() => {
        if (state.pending && state.pending.id === id) state.pending = null;
        reject(new Error('La sauvegarde Scratch a expiré.'));
      }, 60000);
      state.pending = { id, timer, resolve, reject };
      Promise.resolve(panel.webview.postMessage({ command: 'save', id })).then(sent => {
        if (sent === false && state.pending && state.pending.id === id) {
          clearTimeout(timer);
          state.pending = null;
          reject(new Error('Impossible de contacter l’éditeur Scratch.'));
        }
      }, error => {
        if (state.pending && state.pending.id === id) {
          clearTimeout(timer);
          state.pending = null;
          reject(error);
        }
      });
    });
  }

  state.save = async (force = false) => {
    if (!state.loaded) throw new Error('Le projet Scratch n’est pas encore chargé.');
    clearTimeout(state.timer);
    if (state.saveLoop) await state.saveLoop;
    if (!force && !state.dirty) return;
    state.saveLoop = (async () => {
      do {
        const revision = state.revision;
        const data = await requestSave();
        await writeProject(state.file, data);
        state.savedRevision = revision;
        state.dirty = state.revision !== revision;
      } while (state.dirty && !state.disposed);
    })();
    try { await state.saveLoop; } finally { state.saveLoop = null; }
  };

  function scheduleSave() {
    clearTimeout(state.timer);
    state.timer = setTimeout(() => {
      state.save().catch(report);
    }, 1000);
  }

  panel.webview.onDidReceiveMessage(async message => {
    if (!message || state.disposed) return;
    try {
      if (message.command === 'ready') {
        const bytes = await fs.promises.readFile(state.file);
        if (bytes.length > MAX_PROJECT_BYTES) throw new Error('Le projet Scratch dépasse 50 Mo.');
        const sent = await panel.webview.postMessage({ command: 'load', data: bytes.toString('base64') });
        if (sent === false) throw new Error('Impossible de charger le projet Scratch.');
      } else if (message.command === 'loaded') {
        state.loaded = true;
        clearTimeout(state.readyTimer);
        state.resolveReady();
      } else if (message.command === 'dirty' && state.loaded) {
        state.revision++;
        state.dirty = true;
        scheduleSave();
      } else if (message.command === 'userSave') {
        await state.save(true);
        vscode.window.showInformationMessage('Projet Scratch enregistré dans MesSolutions.');
      } else if (message.command === 'saved' && state.pending && message.id === state.pending.id) {
        const pending = state.pending;
        state.pending = null;
        clearTimeout(pending.timer);
        pending.resolve(message.data);
      } else if (message.command === 'error') {
        if (state.pending && message.id === state.pending.id) {
          const pending = state.pending;
          state.pending = null;
          clearTimeout(pending.timer);
          pending.reject(new Error(message.message || 'Erreur Scratch.'));
        } else {
          throw new Error(message.message || 'Impossible de charger le projet Scratch.');
        }
      }
    } catch (error) {
      if (!state.loaded) {
        clearTimeout(state.readyTimer);
        state.rejectReady(error);
      } else report(error);
    }
  }, null, context.subscriptions);

  panel.onDidDispose(() => {
    state.disposed = true;
    clearTimeout(state.timer);
    clearTimeout(state.readyTimer);
    if (!state.loaded) state.rejectReady(new Error('L’éditeur Scratch a été fermé avant le chargement.'));
    if (state.pending) {
      clearTimeout(state.pending.timer);
      state.pending.reject(new Error('L’éditeur Scratch a été fermé avant la sauvegarde.'));
      state.pending = null;
    } else if (state.dirty) {
      report(new Error('Des modifications Scratch n’ont pas été enregistrées avant la fermeture.'));
    }
    if (active === state) active = null;
  }, null, context.subscriptions);
  panel.webview.html = html(panel, context);
  return state;
}

async function close() {
  if (!active) return true;
  const state = active;
  try {
    if (state.loaded && state.dirty) await state.save();
    else if (state.saveLoop) await state.saveLoop;
  } catch (error) {
    vscode.window.showErrorMessage(`Impossible d’enregistrer le projet Scratch : ${error.message}`);
    return false;
  }
  state.panel.dispose();
  if (active === state) active = null;
  return true;
}

async function open(context, file, title) {
  if (active && active.file === file && !active.disposed) {
    active.panel.reveal(vscode.ViewColumn.One);
    await active.ready;
    return true;
  }
  if (!await close()) return false;
  const state = createSession(context, file, title);
  active = state;
  try {
    await state.ready;
    return true;
  } catch (error) {
    state.panel.dispose();
    throw error;
  }
}

async function save() {
  if (!active) throw new Error('Aucun projet Scratch n’est ouvert.');
  await active.save(true);
}

module.exports = { open, close, save };
