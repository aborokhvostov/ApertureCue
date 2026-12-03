import { app, BrowserWindow, dialog, ipcMain, Menu, protocol, screen, session } from 'electron';
import { readFile } from 'node:fs/promises';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { coreCall, FrameSession } from './bridge.mjs';
import { MediaRegistry } from './media.mjs';
import { exportMP4, exportSettings } from './export-mp4.mjs';
import { SpoutFeed } from './spout.mjs';

const folder = dirname(fileURLToPath(import.meta.url));
const root = resolve(folder, '..');
const origin = 'apcue://desktop';
const page = `${origin}/index.html`;
const exportPage = `${origin}/export.html`;
const media = new MediaRegistry();
const spout = new SpoutFeed();
const suffix = process.platform === 'win32' ? '.exe' : '';
const executable = process.env.APERTURECUE_CORE || (app.isPackaged
  ? join(process.resourcesPath, 'bridge', `ApertureCueBridge${suffix}`)
  : resolve(root, '..', '.build', 'debug', `ApertureCueBridge${suffix}`));
const files = new Map(Object.entries({
  '/index.html': 'text/html', '/style.css': 'text/css', '/editor.mjs': 'text/javascript',
  '/renderer.mjs': 'text/javascript', '/tracks.mjs': 'text/javascript', '/mask-panel.mjs': 'text/javascript',
  '/obj-pass.mjs': 'text/javascript', '/gl-program.mjs': 'text/javascript', '/obj-panel.mjs': 'text/javascript',
  '/montage-sampler.mjs': 'text/javascript', '/montage-panel.mjs': 'text/javascript', '/montage-audio.mjs': 'text/javascript',
  '/spout-frame.mjs': 'text/javascript',
  '/timeline-panel.mjs': 'text/javascript', '/export.html': 'text/html', '/export-renderer.mjs': 'text/javascript'
}));
const undo = [], redo = [];
let window, document, documentPath, baseline, openedShow, presentation;
let timelineSession, timelineDocument;
let exportJob;
let documentGeneration = 0;
let pending = Promise.resolve();
const test = process.argv.includes('--desktop-self-test');
if (test && process.env.APERTURECUE_TEST_PROFILE) app.setPath('userData', process.env.APERTURECUE_TEST_PROFILE);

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
    if (asset.kind === 'external-video') return { ...asset, sender: path, url: spout.url(path) };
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
    timeline: project.timelineSettings, animated: project.timeline.length > 0 || project.timelineSettings.markers.some(marker => marker.action === 'cue'),
    scenes: project.cues.map(({ id, name, duration }) => ({ id, name, duration })),
    dirty: !clean(), generation: documentGeneration, undo: undo.length > 0, redo: redo.length > 0,
    spout: process.platform === 'win32' ? { sender: spout.session?.name } : null };
}

async function project(action, values = {}) {
  return coreCall(executable, { ...values, action, project: document?.project });
}

async function replace(action, path) {
  const next = await project(action, { path });
  await spout.stop();
  document = next;
  documentGeneration++;
  documentPath = path;
  baseline = JSON.stringify(document.project);
  openedShow = null;
  undo.length = 0;
  redo.length = 0;
  return current();
}

async function edit(action, values) {
  return applyEdit(await project(action, values));
}

function applyEdit(next) {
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
  if (exportJob && action !== 'state') throw new Error('Cancel or finish the current export first.');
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
    case 'openExport':
      if (!openedShow && !presentation) window.webContents.send('desktop:open-export');
      return current();
    case 'exportMP4': {
      if (openedShow || presentation) throw new Error('Return to the project editor before exporting.');
      const selection = await dialog.showSaveDialog(window, { title: 'Export an MP4', defaultPath: 'Show.mp4',
        filters: [{ name: 'MP4 video', extensions: ['mp4'] }] });
      if (!selection.canceled) {
        const path = selection.filePath.toLowerCase().endsWith('.mp4') ? selection.filePath : `${selection.filePath}.mp4`;
        const job = startExport(path, values);
        job.done.then(result => exportStatus({ phase: 'Export complete', file: basename(path), ...result, done: true }),
          error => exportStatus({ phase: job.cancelled ? 'Export cancelled' : error.message, error: !job.cancelled, done: true }));
      } else exportStatus({ phase: 'Export cancelled', done: true });
      return current();
    }
    case 'captureScene': return edit(action, { name: values.name, cueDuration: values.cueDuration, cueCurve: values.cueCurve });
    case 'saveSceneMarker': return edit(action, { cueID: values.cueID, markerID: values.markerID, time: values.time });
    case 'removeSceneMarker': return edit(action, { markerID: values.markerID });
    case 'setTimelineDuration': return edit(action, { timelineDuration: values.timelineDuration });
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
    case 'connectSpout': {
      if (process.platform !== 'win32') throw new Error('Spout requires Windows.');
      const next = await project('bindSpout', { surfaceID: values.surfaceID, name: values.sender });
      const helper = process.env.APERTURECUE_SPOUT_HELPER || await pick({ title: 'Choose the ApertureCue Spout receiver',
        properties: ['openFile'], filters: [{ name: 'Spout receiver', extensions: ['exe'] }] });
      if (!helper) return current();
      const options = test && process.env.APERTURECUE_TEST_SPOUT_PROBE ? ['--warp'] : [];
      await spout.start(helper, values.sender, options);
      return applyEdit(next);
    }
    case 'stopSpout': await spout.stop(); return current();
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

function exportStatus(state) {
  if (window && !window.isDestroyed()) window.webContents.send('desktop:export-status', state);
}

function startExport(destination, values, onProgress = exportStatus) {
  if (exportJob) throw new Error('An export is already in progress.');
  const snapshot = current(), project = document.project;
  const settings = exportSettings(project, values);
  const issue = snapshot.presentationIssues[settings.outputID];
  if (issue) throw new Error(issue);
  const controller = new AbortController();
  let browser;
  const destroy = () => { if (browser && !browser.isDestroyed()) browser.destroy(); };
  function execute(script) { return browser.webContents.executeJavaScript(script); }
  const worker = {
    async configure(state, mode) {
      browser = new BrowserWindow({ show: false, webPreferences: {
        nodeIntegration: false, sandbox: true, contextIsolation: true, backgroundThrottling: false, webSecurity: true
      } });
      browser.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
      browser.webContents.on('will-navigate', event => event.preventDefault());
      await browser.loadURL(exportPage);
      await execute(`new Promise((resolve,reject) => {
        const end = performance.now() + 12000;
        const ready = () => typeof window.configureExport === 'function' ? resolve(true) :
          performance.now() >= end ? reject(new Error('The export renderer did not initialize.')) : setTimeout(ready,25);
        ready();
      })`);
      await execute(`window.configureExport(${JSON.stringify(state)},${JSON.stringify(mode)})`);
    },
    frame(value) { return execute(`window.exportFrame(${JSON.stringify(value)})`); },
    destroy
  };
  const job = {
    cancel() { this.cancelled = true; controller.abort(new Error('Export cancelled.')); },
    done: exportMP4({ executable, project, state: snapshot, settings, destination, worker,
      signal: controller.signal, progress: onProgress }).finally(() => { exportJob = null; })
  };
  exportJob = job;
  return job;
}

async function sampleTimeline(time) {
  if (!Number.isFinite(time) || time < 0 || time > 31_536_000) throw new Error('Invalid timeline position.');
  if (timelineDocument !== document || timelineSession?.closed) {
    timelineSession?.close();
    timelineSession = new FrameSession(executable, document.project);
    timelineDocument = document;
  }
  return timelineSession.frame(time);
}

async function createWindow() {
  protocol.handle('apcue', async request => {
    const url = new URL(request.url);
    if (url.host !== 'desktop') return new Response(null, { status: 404 });
    if (url.pathname.startsWith('/media/')) return media.serve(request, url.pathname);
    if (url.pathname.startsWith('/spout/')) return spout.serve(request, url.pathname);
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
    if (action === 'sampleTimeline') return sampleTimeline(values?.time);
    if (action === 'cancelExport') { exportJob?.cancel(); return current(); }
    return enqueue(action, values);
  });
  function item(label, action, accelerator) {
    return { label, accelerator, click: () => enqueue(action).then(state => window.webContents.send('desktop:state', state))
      .catch(error => dialog.showErrorBox('ApertureCue', error.message)) };
  }
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: 'File', submenu: [item('New Project', 'new', 'CmdOrCtrl+N'), item('Open Project…', 'open', 'CmdOrCtrl+O'),
      item('Save', 'save', 'CmdOrCtrl+S'), item('Save As…', 'saveAs', 'CmdOrCtrl+Shift+S'), item('Export MP4…', 'openExport'), { type: 'separator' },
      item('Open Demonstration', 'demo'), item('Play Portable Show…', 'openShow'), { type: 'separator' }, { role: 'quit' }] },
    { label: 'Edit', submenu: [item('Undo', 'undo', 'CmdOrCtrl+Z'), item('Redo', 'redo', 'CmdOrCtrl+Shift+Z'), { type: 'separator' },
      { role: 'cut' }, { role: 'copy' }, { role: 'paste' }] }
  ]));
  await replace('demo');
  await window.loadURL(page);
}

app.on('window-all-closed', () => app.quit());
app.on('before-quit', () => timelineSession?.close());
app.on('before-quit', event => {
  if (!exportJob && !spout.session) return;
  event.preventDefault();
  exportJob?.cancel();
  Promise.allSettled([exportJob?.done, spout.stop()]).then(() => app.quit());
});
app.whenReady().then(async () => {
  await createWindow();
  if (test) {
    const { verifyDesktop } = await import('../test/smoke.mjs');
    await verifyDesktop({ window, call: request => coreCall(executable, request), openProject: path => replace('open', path), show, startExport,
      memoryKB: () => app.getAppMetrics().reduce((sum, process) => sum + process.memory.workingSetSize, 0),
      send: state => window.webContents.send('desktop:state', state), current });
    app.exit(0);
  }
}).catch(error => {
  if (test) console.error(error);
  else dialog.showErrorBox('Could not start ApertureCue', error.message);
  app.exit(1);
});
