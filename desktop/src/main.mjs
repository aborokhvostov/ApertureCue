import { app, BrowserWindow, dialog, ipcMain, Menu, protocol, screen, session } from 'electron';
import { readFile } from 'node:fs/promises';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { coreCall } from './bridge.mjs';
import { MediaRegistry } from './media.mjs';

const folder = dirname(fileURLToPath(import.meta.url));
const root = resolve(folder, '..');
const origin = 'apcue://desktop';
const page = `${origin}/index.html`;
const media = new MediaRegistry();
const suffix = process.platform === 'win32' ? '.exe' : '';
const executable = process.env.APERTURECUE_CORE || (app.isPackaged
  ? join(process.resourcesPath, 'bridge', `ApertureCueBridge${suffix}`)
  : resolve(root, '..', '.build', 'debug', `ApertureCueBridge${suffix}`));
const files = new Map(Object.entries({
  '/index.html': 'text/html', '/style.css': 'text/css', '/editor.mjs': 'text/javascript',
  '/renderer.mjs': 'text/javascript', '/tracks.mjs': 'text/javascript', '/mask-panel.mjs': 'text/javascript',
  '/obj-pass.mjs': 'text/javascript', '/gl-program.mjs': 'text/javascript', '/obj-panel.mjs': 'text/javascript',
  '/montage-sampler.mjs': 'text/javascript', '/montage-panel.mjs': 'text/javascript', '/montage-audio.mjs': 'text/javascript'
}));
const undo = [], redo = [];
let window, document, documentPath, baseline, openedShow, presentation;
let documentGeneration = 0;
let pending = Promise.resolve();
const test = process.argv.includes('--desktop-self-test');

protocol.registerSchemesAsPrivileged([{ scheme: 'apcue', privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true }}]);

function clean() { return !!document && JSON.stringify(document.project) === baseline; }

function current() {
  media.begin();
  const { project, layers, groups, globalMasks, liveOBJ, warnings, presentationIssues } = document;
  const maskScopes = [
    { kind: 'global', name: 'Entire output', masks: project.globalMasks },
    ...project.groups.map(({ id, name, masks }) => ({ kind: 'group', id, name, masks })),
    ...project.surfaces.map(({ id, name, masks }) => ({ kind: 'layer', id, name, masks,
      locked: project.geometryLockedSurfaceIDs.includes(id) }))
  ];
  const sources = project.assets.map(({ path, ...asset }) => {
    const local = ['image', 'video', 'audio', 'sequence'].includes(asset.kind);
    return { ...asset, url: local ? media.register(path, asset.sequence?.frames) : null };
  });
  const show = openedShow && {
    manifest: openedShow.contents.manifest,
    name: basename(openedShow.path),
    url: media.register(openedShow.contents.movie),
    lights: openedShow.contents.lights ? media.register(openedShow.contents.lights) : null,
    vectors: openedShow.contents.vectors ? media.register(openedShow.contents.vectors) : null
  };
  media.finish();
  const displays = screen.getAllDisplays().map(display => ({ id: display.id, name: display.label || `Display ${display.id}`,
    width: display.bounds.width, height: display.bounds.height, primary: display.id === screen.getPrimaryDisplay().id }));
  return { name: project.name, file: documentPath ? basename(documentPath) : null, outputs: project.outputs, layers,
    sources, montages: project.montages, groups, globalMasks, maskScopes, liveOBJ, warnings, presentationIssues, show, displays, presenting: !!presentation,
    dirty: !clean(), generation: documentGeneration, undo: undo.length > 0, redo: redo.length > 0 };
}

async function project(action, values = {}) {
  return coreCall(executable, { ...values, action, project: document?.project });
}

async function replace(action, path) {
  document = await project(action, { path });
  documentGeneration++;
  documentPath = path;
  baseline = JSON.stringify(document.project);
  openedShow = null;
  undo.length = 0;
  redo.length = 0;
  return current();
}

async function edit(action, values) {
  const next = await project(action, values);
  if (JSON.stringify(document.project) !== JSON.stringify(next.project)) {
    undo.push(document);
    if (undo.length > 32) undo.shift();
    redo.length = 0;
    document = next;
  }
  return current();
}

async function show(path) {
  const contents = await coreCall(executable, { action: 'show', path });
  openedShow = { path, contents };
  return current();
}

async function discard() {
  if (!document || clean()) return true;
  const result = await dialog.showMessageBox(window, { message: 'Discard unsaved project edits?',
    buttons: ['Keep editing', 'Discard'], cancelId: 0, defaultId: 0, type: 'warning' });
  return result.response === 1;
}

async function pick(options) {
  const result = await dialog.showOpenDialog(window, options);
  return result.canceled ? null : result.filePaths[0];
}

function endPresentation() {
  if (!presentation) return;
  const saved = presentation.bounds;
  presentation = null;
  window.setFullScreen(false);
  window.setBounds(saved);
  window.webContents.send('desktop:state', current());
}

async function command(action, values) {
  switch (action) {
    case 'state': return current();
    case 'new': case 'demo':
      return await discard() ? replace(action) : current();
    case 'open': {
      if (!(await discard())) return current();
      const path = await pick({ title: 'Open ApertureCue Project', properties: ['openFile'], filters: [{ name: 'ApertureCue project', extensions: ['json'] }] });
      return path ? replace('open', path) : current();
    }
    case 'save': case 'saveAs': {
      let path = action === 'save' ? documentPath : undefined;
      if (!path) {
        const selection = await dialog.showSaveDialog(window, { title: 'Save ApertureCue Project',
          defaultPath: documentPath || 'Scene.aperturecue.json', filters: [{ name: 'ApertureCue project', extensions: ['json'] }] });
        if (selection.canceled) return current();
        path = selection.filePath;
      }
      if (!path.toLowerCase().endsWith('.aperturecue.json')) path = path.replace(/\.json$/i, '') + '.aperturecue.json';
      await project('save', { path });
      documentPath = path;
      baseline = JSON.stringify(document.project);
      return current();
    }
    case 'add': return edit(action, { shape: values.shape, outputID: values.outputID });
    case 'addOutput': return edit(action, {});
    case 'importOBJ': {
      const path = await pick({ title: 'Import a live OBJ model', properties: ['openFile'], filters: [{ name: 'Wavefront OBJ', extensions: ['obj'] }] });
      return path ? edit(action, { path, outputID: values.outputID }) : current();
    }
    case 'configureOBJ': return edit(action, { camera: values.camera, lighting: values.lighting, assetID: values.assetID, outputID: values.outputID });
    case 'removeOBJ': return edit(action, {});
    case 'saveMask': case 'removeMask':
      return edit(action, { maskScope: values.maskScope, surfaceID: values.surfaceID, groupID: values.groupID,
        maskID: values.maskID, mask: values.mask });
    case 'cage': return edit(action, { surfaceID: values.surfaceID, points: values.points, input: values.input });
    case 'edit': return edit(action, { surfaceID: values.surfaceID, name: values.name, opacity: values.opacity, color: values.color,
      generator: values.generator, enabled: values.enabled, clearOutput: values.clearOutput, outputID: values.outputID });
    case 'source': return edit(action, { surfaceID: values.surfaceID, assetID: values.assetID });
    case 'import': case 'importMontageAsset': {
      const path = await pick({ title: action === 'import' ? 'Import Media to Surface' : 'Import Montage Media', properties: ['openFile'],
        filters: [{ name: 'Media', extensions: ['png','jpg','jpeg','webp','bmp','webm','mp4','mov','m4v','wav','mp3','flac','ogg','m4a'] }] });
      return path ? edit(action, { surfaceID: values.surfaceID, path }) : current();
    }
    case 'saveMontage': return edit(action, { montage: values.montage });
    case 'removeMontage': return edit(action, { montageID: values.montageID });
    case 'undo': case 'redo': {
      const from = action === 'undo' ? undo : redo;
      const to = action === 'undo' ? redo : undo;
      if (from.length) {
        to.push(document);
        document = from.pop();
      }
      return current();
    }
    case 'openShow': {
      const path = await pick({ title: 'Open a .acshow folder', properties: ['openDirectory', 'treatPackageAsDirectory'] });
      return path ? show(path) : current();
    }
    case 'closeShow': openedShow = null; return current();
    case 'present': {
      const display = screen.getAllDisplays().find(item => item.id === values.display);
      if (!display) throw new Error('Choose a connected display.');
      if (!openedShow) {
        if (!document.project.outputs.some(item => item.id === values.output)) throw new Error('Choose a project output.');
        const issue = document.presentationIssues[values.output];
        if (issue) throw new Error(issue);
      }
      if (!presentation) {
        presentation = { display: display.id, bounds: window.getBounds() };
        window.setBounds(display.bounds);
        window.setFullScreen(true);
      }
      return current();
    }
    case 'leavePresentation': endPresentation(); return current();
    default: throw new Error('Unrecognized desktop request.');
  }
}

function enqueue(action, values = {}) {
  const job = pending.then(() => command(action, values ?? {}));
  pending = job.catch(() => {});
  return job;
}

async function createWindow() {
  protocol.handle('apcue', async request => {
    const url = new URL(request.url);
    if (url.host !== 'desktop') return new Response(null, { status: 404 });
    if (url.pathname.startsWith('/media/')) return media.serve(request, url.pathname);
    const type = files.get(url.pathname);
    if (!type || request.method !== 'GET') return new Response(null, { status: 404 });
    return new Response(await readFile(join(folder, url.pathname.slice(1))), { headers: { 'Content-Type': type,
      'X-Content-Type-Options': 'nosniff', 'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; media-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" } });
  });
  session.defaultSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  session.defaultSession.setPermissionCheckHandler(() => false);
  window = new BrowserWindow({ width: 1320, height: 840, minWidth: 880, minHeight: 610,
    backgroundColor: '#16191d', title: 'ApertureCue', webPreferences: {
      preload: join(folder, 'preload.cjs'), nodeIntegration: false, contextIsolation: true, sandbox: true,
      backgroundThrottling: false, webSecurity: true
    }});
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', event => event.preventDefault());
  window.webContents.on('will-attach-webview', event => event.preventDefault());
  window.webContents.on('before-input-event', (event, input) => {
    if (input.type === 'keyDown' && input.key === 'Escape' && presentation) {
      event.preventDefault();
      endPresentation();
    }
  });
  window.on('leave-full-screen', () => { if (presentation) endPresentation(); });
  let closing = false;
  window.on('close', event => {
    if (closing || !document || clean() || test) return;
    event.preventDefault();
    discard().then(confirmed => { if (confirmed) { closing = true; window.close(); } }).catch(() => {});
  });
  function displaysChanged() {
    if (presentation && !screen.getAllDisplays().some(display => display.id === presentation.display)) endPresentation();
    else if (!window.isDestroyed()) window.webContents.send('desktop:state', current());
  }
  screen.on('display-added', displaysChanged);
  screen.on('display-removed', displaysChanged);
  ipcMain.handle('desktop:request', (event, action, values) => {
    if (event.sender !== window.webContents || event.senderFrame !== window.webContents.mainFrame || event.senderFrame.url !== page) {
      throw new Error('Untrusted window request.');
    }
    return enqueue(action, values);
  });
  function item(label, action, accelerator) {
    return { label, accelerator, click: () => enqueue(action).then(state => window.webContents.send('desktop:state', state))
      .catch(error => dialog.showErrorBox('ApertureCue', error.message)) };
  }
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: 'File', submenu: [item('New Project', 'new', 'CmdOrCtrl+N'), item('Open Project…', 'open', 'CmdOrCtrl+O'),
      item('Save', 'save', 'CmdOrCtrl+S'), item('Save As…', 'saveAs', 'CmdOrCtrl+Shift+S'), { type: 'separator' },
      item('Open Demonstration', 'demo'), item('Play Portable Show…', 'openShow'), { type: 'separator' }, { role: 'quit' }] },
    { label: 'Edit', submenu: [item('Undo', 'undo', 'CmdOrCtrl+Z'), item('Redo', 'redo', 'CmdOrCtrl+Shift+Z'), { type: 'separator' },
      { role: 'cut' }, { role: 'copy' }, { role: 'paste' }] }
  ]));
  await replace('demo');
  await window.loadURL(page);
}

app.on('window-all-closed', () => app.quit());
app.whenReady().then(async () => {
  await createWindow();
  if (test) {
    const { verifyDesktop } = await import('../test/smoke.mjs');
    await verifyDesktop({ window, call: request => coreCall(executable, request), openProject: path => replace('open', path), show,
      send: state => window.webContents.send('desktop:state', state), current });
    app.exit(0);
  }
}).catch(error => {
  if (test) console.error(error);
  else dialog.showErrorBox('Could not start ApertureCue', error.message);
  app.exit(1);
});
