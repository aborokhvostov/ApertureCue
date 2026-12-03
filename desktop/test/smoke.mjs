import assert from 'node:assert/strict';
import { copyFile, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';
import { setTimeout as delay } from 'node:timers/promises';
import { randomUUID } from 'node:crypto';
import { prepareMontages, sampleMontage } from '../src/montage-sampler.mjs';
import { verifyMontageExport, verifyShowExport } from './show-export.mjs';
import { verifyLiveShow } from './live-show.mjs';
import { verifySpoutLive } from './spout-live.mjs';

function png(reverse = false) {
  const crc = input => {
    let sum = 0xffffffff;
    for (const byte of input) {
      sum ^= byte;
      for (let bit = 0; bit < 8; bit++) sum = (sum >>> 1) ^ (0xedb88320 & -(sum & 1));
    }
    return (sum ^ 0xffffffff) >>> 0;
  };
  const chunk = (kind, data = Buffer.alloc(0)) => {
    const result = Buffer.alloc(data.length + 12);
    result.writeUInt32BE(data.length);
    result.write(kind, 4);
    data.copy(result, 8);
    result.writeUInt32BE(crc(result.subarray(4, 8 + data.length)), 8 + data.length);
    return result;
  };
  const header = Buffer.alloc(13);
  header.writeUInt32BE(16, 0); header.writeUInt32BE(16, 4); header[8] = 8; header[9] = 2;
  const pixels = Buffer.alloc(16 * 49);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) pixels[y * 49 + 1 + x * 3 + ((y < 8) !== reverse ? 0 : 2)] = 255;
  return Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]), chunk('IHDR', header), chunk('IDAT', deflateSync(pixels)), chunk('IEND')]);
}

export async function verifyDesktop({ window, call, openProject, show, send, current, startExport, memoryKB }) {
  const dir = await mkdtemp(join(tmpdir(), 'aperturecue-desktop-'));
  const js = (code, gesture = false) => window.webContents.executeJavaScript(code, gesture);
  async function until(predicate, context, limit = 6000) {
    const end = Date.now() + limit;
    while (Date.now() < end) {
      if (await predicate()) return;
      await delay(60);
    }
    throw new Error(`${context}. Status: ${await js("document.getElementById('status').textContent")}`);
  }
  async function rgb(x, y) {
    return js(`(() => {
      const canvas = document.getElementById('preview');
      const gl = canvas.getContext('webgl2');
      if (!gl) return [];
      const pixel = new Uint8Array(4);
      gl.readPixels(${x} * canvas.width | 0, ${(1 - y)} * canvas.height | 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
      return [...pixel.slice(0,3)];
    })()`);
  }
  function color(pixels, index) { return pixels[index] > 210 && pixels.every((value, i) => i === index || value < 40); }
  try {
    await until(() => js("document.getElementById('filename').textContent.length > 0"), 'The desktop renderer did not initialize', 20_000);
    const image = join(dir, 'Calibration café.png');
    await writeFile(image, png());
    let project = (await call({ action: 'new' })).project;
    const id = project.surfaces[0].id;
    project.surfaces[0].output = [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 1, y: 1 }, { x: 0, y: 1 }];
    project.surfaces[0].outputID = project.outputs[0].id;
    project = (await call({ action: 'addOutput', project })).project;
    project.outputs[1].edgeBlend.left = 0.1;
    project = (await call({ action: 'import', project, surfaceID: id, path: image })).project;
    const file = join(dir, 'Projection café.aperturecue.json');
    await call({ action: 'save', project, path: file });
    const saved = JSON.parse(await readFile(file, 'utf8'));
    assert.equal(saved.assets[0].path.normalize('NFC'), 'Calibration café.png');
    const invalid = [{ x: 0, y: 0 }, { x: 1, y: 1 }, { x: 1, y: 0 }, { x: 0, y: 1 }];
    await assert.rejects(call({ action: 'cage', project, surfaceID: id, points: invalid }), /concave|zero|invalid/i);
    send(await openProject(file));
    await until(async () => color(await rgb(0.5, 0.25), 0) && color(await rgb(0.5, 0.75), 2), 'PNG decoding or projection pixels did not match');
    console.log(`PASS ${process.platform}: real WebGL geometry, original PNG, non-ASCII project/media names and relative paths`);

    await js(`(() => {
      const control = document.getElementById('output');
      control.selectedIndex = 1; control.dispatchEvent(new Event('change'));
    })()`);
    await until(async () => (await rgb(0.5, 0.25)).join(',') === '0,0,0', 'The second output leaked routed pixels');
    await js("document.getElementById('present').click()");
    await until(() => js("document.getElementById('status').textContent.includes('uses edge blending')"), 'The UI did not refuse an unsupported output');
    assert.equal(current().presenting, false);
    await js(`(() => {
      const control = document.getElementById('output');
      control.selectedIndex = 0; control.dispatchEvent(new Event('change'));
      document.getElementById('input-view').click();
      const fields = document.querySelectorAll('#corners [data-axis="y"]');
      fields[0].value = '0.5'; fields[1].value = '0.5';
      document.getElementById('apply-mapping').click();
    })()`);
    await until(() => current().dirty, 'The UI did not commit the input crop');
    await js("document.getElementById('output-view').click()");
    await until(async () => color(await rgb(0.5, 0.25), 2), 'Input and output stages did not preserve the source crop');
    await js("document.getElementById('undo').click()");
    await until(async () => color(await rgb(0.5, 0.25), 0), 'Undo did not restore source coordinates');
    await js("document.getElementById('redo').click()");
    await until(async () => color(await rgb(0.5, 0.25), 2), 'Redo did not restore the crop');
    await js("document.getElementById('save').click()");
    await until(() => !current().dirty, 'Normal Save did not complete');
    const reopened = await call({ action: 'open', path: file });
    assert.equal(reopened.layers[0].input[0].y, 0.5);
    assert.deepEqual(reopened.layers[0].output, project.surfaces[0].output);
    console.log(`PASS ${process.platform}: output routing, distinct input crop, native editor Undo/Redo and atomic Save/reopen`);

    await js("document.getElementById('present').click()");
    await until(() => current().presenting && window.isFullScreen(), 'The native presentation window did not enter fullscreen');
    await js("aperture.request('leavePresentation')");
    await until(() => !current().presenting && !window.isFullScreen(), 'The native presentation window did not restore its size');
    console.log(`PASS ${process.platform}: native fullscreen presentation and window restoration`);

    await js(`(() => {
      const canvas = document.getElementById('preview');
      const loss = canvas.getContext('webgl2').getExtension('WEBGL_lose_context');
      canvas.addEventListener('webglcontextlost', () => setTimeout(() => loss.restoreContext(), 100), { once: true });
      loss.loseContext();
    })()`);
    await until(async () => await js("document.getElementById('status').textContent === 'Graphics preview restored.'") && color(await rgb(0.5, 0.25), 2),
      'A lost WebGL context did not restore the project and media', 15_000);
    console.log(`PASS ${process.platform}: forced loss and recovery of WebGL resources`);

    const maskProject = (await call({ action: 'new' })).project;
    const uuid = () => randomUUID().toUpperCase();
    const rectangle = (left, top, right, bottom) => [{ x: left, y: top }, { x: right, y: top }, { x: right, y: bottom }, { x: left, y: bottom }];
    const mask = (points, space, inverted = false, feather = 0) => ({ id: uuid(), name: 'Original mask', enabled: true,
      points, settings: { space, inverted, feather } });
    const transform = { a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0, px: 0, py: 0, pw: 1 };
    const outer = { id: uuid(), name: 'Translated group', transform: { ...transform, tx: 0.2 }, enabled: true, opacity: 0.5,
      masks: [mask(rectangle(0.07, 0, 0.46, 1), 'sourceUV')] };
    const hole = mask(rectangle(0.37, 0.4, 0.57, 0.6), 'outputCanvas', true);
    const handle = 0.0552285;
    hole.curve = { nodes: [[0.47, 0.4, 1, 0], [0.57, 0.5, 0, 1], [0.47, 0.6, -1, 0], [0.37, 0.5, 0, -1]].map(([x, y, dx, dy]) =>
      ({ anchor: { x, y }, incoming: { x: x - dx * handle, y: y - dy * handle }, outgoing: { x: x + dx * handle, y: y + dy * handle } })) };
    const inner = { id: uuid(), name: 'Cubic cutout', parentID: outer.id, transform, enabled: true, opacity: 1, masks: [hole] };
    Object.assign(maskProject.surfaces[0], { output: rectangle(0, 0, 1, 1), generator: 'solid', color: [1, 0, 0] });
    const front = { ...maskProject.surfaces[0], id: uuid(), name: 'Blue test card', color: [0, 0, 1], groupID: inner.id,
      masks: [mask(rectangle(0.1, 0, 1, 1), 'sourceUV', false, 0.12)], mask: rectangle(0, 0, 1, 0.8),
      maskSettings: { space: 'outputCanvas', inverted: false, feather: 0 } };
    maskProject.surfaces.push(front);
    maskProject.groups = [outer, inner];
    maskProject.globalMasks = [mask(rectangle(0.1, 0, 1, 1), 'outputCanvas')];
    const maskFile = join(dir, 'Original masks.aperturecue.json');
    await call({ action: 'save', project: maskProject, path: maskFile });
    send(await openProject(maskFile));
    await until(async () => {
      const [black, red, blended, soft, cutout, legacy] = await Promise.all([
        rgb(0.05, 0.2), rgb(0.24, 0.2), rgb(0.58, 0.24), rgb(0.33, 0.24), rgb(0.47, 0.5), rgb(0.58, 0.9)
      ]);
      return black.join(',') === '0,0,0' && [red, cutout, legacy].every(p => color(p, 0)) &&
        blended[0] >= 124 && blended[0] <= 131 && blended[2] >= 124 && blended[2] <= 131 && soft[2] > 5 && soft[2] < 55;
    }, 'Global, nested group, cubic inversion, UV feather or legacy-mask pixels did not match', 12_000);
    await js(`(() => {
      document.getElementById('open-masks').click();
      const scope = document.getElementById('mask-scope');
      scope.value = 'global:'; scope.dispatchEvent(new Event('change'));
      const item = document.getElementById('mask-item');
      item.value = ''; item.dispatchEvent(new Event('change'));
      document.getElementById('mask-name').value = 'Cut upper canvas';
      document.getElementById('mask-coordinates').value = '0 0.4\\n1 0.4\\n1 1\\n0 1';
      document.getElementById('mask-save').click();
    })()`);
    await until(async () => current().dirty && (await rgb(0.58, 0.24)).join(',') === '0,0,0', 'Dialog edit did not apply a second global mask');
    await js("document.getElementById('mask-close').click(); document.getElementById('save').click()");
    await until(() => !current().dirty, 'Mask edits did not save');
    const savedMasks = await call({ action: 'open', path: maskFile });
    assert.equal(savedMasks.project.globalMasks[1].name, 'Cut upper canvas');
    assert.deepEqual(savedMasks.project.groups[1].masks[0].curve, hole.curve);
    await js("document.getElementById('undo').click()");
    await until(async () => (await rgb(0.58, 0.24))[2] >= 124, 'Undo did not restore the mask composition');
    console.log(`PASS ${process.platform}: layer, nested group and output masks, cubic hole, feather, legacy mask, dialog edit and persistence`);

    const modelFile = join(dir, 'Depth test.obj');
    await writeFile(modelFile, `v -1 -0.85 0.5\nv 1 -0.85 0.5\nv 0 1 0.5\n` +
      `v -1.8 -1.4 0\nv 1.8 -1.4 0\nv 0 1.55 0\nvt 0.5 0.85\nvt 0.5 0.15\nvn 0 0 -1\nvn 0 0 1\n` +
      `f 1/1/1 2/1/1 3/1/1\nf 4/2/2 5/2/2 6/2/2\n`);
    const modelProject = structuredClone(reopened.project);
    modelProject.surfaces[0].enabled = false;
    modelProject.globalMasks = [mask(rectangle(0, 0, 0.7, 1), 'outputCanvas')];
    const model = await call({ action: 'importOBJ', project: modelProject, path: modelFile, outputID: project.outputs[0].id });
    const originalLighting = { enabled: true, direction: { x: 0, y: 0, z: 1 }, ambient: 0.25, diffuse: 0.75 };
    const config = { action: 'configureOBJ', project: model.project, assetID: reopened.project.assets[0].id,
      outputID: project.outputs[0].id, camera: { ...model.project.liveOBJScene.camera, position: { x: 0, y: 0, z: 3 },
        target: { x: 0, y: 0, z: 0 }, near: 0.1, far: 20 }, lighting: originalLighting };
    const lit = await call(config);
    await assert.rejects(call({ ...config, camera: { ...config.camera, near: 0 } }), /camera.*range/i);
    const sceneFile = join(dir, 'Original OBJ.aperturecue.json');
    await call({ action: 'save', project: lit.project, path: sceneFile });
    send(await openProject(sceneFile));
    await until(async () => {
      const [near, far, masked] = await Promise.all([rgb(0.5, 0.5), rgb(0.67, 0.64), rgb(0.72, 0.82)]);
      return near[0] >= 60 && near[0] <= 68 && near[2] < 10 && color(far, 2) && masked.join(',') === '0,0,0';
    }, 'OBJ clip, depth ordering, directional light, texture or global mask did not match');
    await js(`(() => {
      document.getElementById('open-obj').click();
      document.getElementById('obj-lighting').checked = false;
      document.getElementById('obj-save').click();
    })()`);
    await until(async () => current().dirty && color(await rgb(0.5, 0.5), 0), 'The OBJ inspector did not change lighting');
    await js("document.getElementById('obj-close').click()");
    console.log(`PASS ${process.platform}: imported and reopened live OBJ, depth beats face order, authored normals, texture, clipping, output mask and lighting controls`);

    const fixture = process.env.APERTURECUE_TEST_SHOW;
    const otherImage = join(dir, 'Blue calibration.png');
    await writeFile(otherImage, png(true));
    let montageProject = (await call({ action: 'new' })).project;
    Object.assign(montageProject.surfaces[0], { output: rectangle(0, 0, 1, 1), generator: 'solid', color: [0, 1, 0] });
    const top = { ...montageProject.surfaces[0], id: uuid(), name: 'Montage output', color: [1, 1, 1] };
    montageProject.surfaces.push(top);
    for (const path of [image, otherImage]) montageProject = (await call({ action: 'importMontageAsset', project: montageProject, path })).project;
    if (fixture) montageProject = (await call({ action: 'importMontageAsset', project: montageProject, path: join(fixture, 'audio.wav') })).project;
    const montageID = uuid();
    const take = (assetID, start, duration, crossfadeIn) => ({ id: uuid(), assetID, start, duration, sourceIn: 0, sourceOut: 1,
      rate: 1, loop: false, crossfadeIn });
    const first = take(montageProject.assets[0].id, 0, 0.7);
    const second = take(montageProject.assets[1].id, 0.5, 0.5, 0.2);
    const montage = { id: montageID, name: 'Original dissolve', duration: 3.2, gapMode: 'skip', loop: false, clips: [first, second] };
    if (fixture) montage.clips.push({ ...take(montageProject.assets[2].id, 0, 3), loop: true });
    montageProject = (await call({ action: 'saveMontage', project: montageProject, montage })).project;
    montageProject = (await call({ action: 'source', project: montageProject, surfaceID: top.id, assetID: montageID })).project;
    const plan = prepareMontages(montageProject.montages, montageProject.assets).get(montageID);
    for (const time of [0, 0.5, 0.6, 0.7, 0.9, 1, 1.25]) {
      const native = await call({ action: 'sampleMontage', project: montageProject, montageID, time });
      const web = sampleMontage(plan, time);
      for (const lane of ['visual', 'audio']) {
        assert.equal(web[lane].length, native[lane].length);
        for (const [index, leg] of web[lane].entries()) {
          const anchor = native[lane][index];
          assert.equal(leg.clip.id, anchor.id);
          assert.equal(leg.cycle, anchor.clipCycle);
          assert.ok(Math.abs(leg.at - anchor.time) < 1e-9 && Math.abs(leg.weight - anchor.weight) < 1e-9);
        }
      }
    }
    assert.ok(sampleMontage({ ...plan, loop: true }, 3.8).visual.length === 2);
    const montageFile = join(dir, 'Original montage.aperturecue.json');
    await call({ action: 'save', project: montageProject, path: montageFile });
    send(await openProject(montageFile));
    if (fixture) {
      const length = await js(`(async () => {
        const sound = (await aperture.request('state')).sources.find(asset => asset.kind === 'audio');
        const response = await fetch(sound.url, { signal: AbortSignal.timeout(5000) });
        return (await response.arrayBuffer()).byteLength;
      })()`);
      assert.equal(length, (await readFile(join(fixture, 'audio.wav'))).length, 'The local media protocol truncated a multi-chunk file');
    }
    const scrub = value => js(`(() => {
      const transport = document.getElementById('time'); transport.value = '${value}'; transport.dispatchEvent(new Event('input'));
    })()`);
    await until(async () => color(await rgb(0.5, 0.25), 0), 'The first clip was not mapped to the surface');
    await scrub(0.6);
    await until(async () => {
      const [r, g, b] = await rgb(0.5, 0.25);
      return r > 120 && r < 135 && b > 120 && b < 135 && g < 10;
    }, 'The overlapping clips did not dissolve at the midpoint');
    await scrub(0.8);
    await until(async () => color(await rgb(0.5, 0.25), 2), 'The incoming clip did not replace the outgoing clip');
    await scrub(1.1);
    await until(async () => color(await rgb(0.5, 0.25), 1), 'The skip gap did not expose the layer below');
    await js(`(() => {
      document.getElementById('open-montage').click();
      const choice = document.getElementById('montage-item');
      choice.value = '${montageID}'; choice.dispatchEvent(new Event('change'));
      document.getElementById('montage-gap').value = 'black';
      document.getElementById('montage-save').click();
    })()`);
    await until(async () => current().dirty && (await rgb(0.5, 0.25)).join(',') === '0,0,0', 'Montage dialog did not apply a black gap');
    await js("document.getElementById('montage-close').click()");
    if (fixture) {
      await scrub(0);
      await until(async () => await js("document.getElementById('clock').textContent === '0:00.000'") && color(await rgb(0.5, 0.25), 0),
        'The montage did not return to the first frame before starting audio');
      await js(`(async () => {
        const { MontageAudio } = await import('/montage-audio.mjs');
        const update = MontageAudio.prototype.update;
        window.montageSchedule = [];
        MontageAudio.prototype.update = function(legs, running) {
          update.call(this, legs, running);
          if (running && window.montageSchedule.length < 12 && (legs.length || window.montageSchedule.length < 2)) {
            window.montageSchedule.push({ clock: document.getElementById('clock').textContent, legs: legs.map(l => [l.at, l.audioEnd, l.weight]), nodes: this.nodes.size,
              cache: [...this.cache.values()].map(item => item.buffer?.duration ?? 0), decoding: this.decoding });
          }
        };
        const resume = AudioContext.prototype.resume;
        AudioContext.prototype.resume = function() {
          window.montageContext = this;
          return Promise.all([resume.call(this), new Promise(resolve => setTimeout(resolve, 500))]);
        };
        const start = AudioBufferSourceNode.prototype.start;
        AudioBufferSourceNode.prototype.start = function(...arguments_) {
          const peak = Math.max(...this.buffer.getChannelData(0).subarray(0, 512));
          window.montageSound = { context: this.context, started: this.context.currentTime, peak, channels: this.buffer.numberOfChannels };
          return start.apply(this, arguments_);
        };
      })()`);
      const point = await js(`(() => { const r = document.getElementById('play').getBoundingClientRect();
        return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
      const input = window.webContents.debugger;
      input.attach();
      await input.sendCommand('Input.dispatchMouseEvent', { type: 'mousePressed', button: 'left', clickCount: 1, ...point });
      await input.sendCommand('Input.dispatchMouseEvent', { type: 'mouseReleased', button: 'left', clickCount: 1, ...point });
      input.detach();
      assert.equal(await js("document.getElementById('play').textContent !== 'Starting…' || document.getElementById('clock').textContent === '0:00.000'"), true);
      try {
        await until(() => js(`(() => { const sound = window.montageSound;
          return sound?.channels === 2 && sound.peak > 0.12 && sound.context.currentTime - sound.started >= 0.08;
        })()`), 'The original stereo montage sound did not decode and advance the audio clock');
      } catch (error) {
        const trace = await js(`({ contextState: window.montageContext?.state, time: window.montageContext?.currentTime,
          start: window.montageSound?.started, peak: window.montageSound?.peak, channels: window.montageSound?.channels,
          schedule: window.montageSchedule,
          play: document.getElementById('play').textContent, active: navigator.userActivation.hasBeenActive })`);
        throw new Error(`${error.message} ${JSON.stringify(trace)}`);
      }
      await js("document.getElementById('play').click()");

      const withMovie = (await call({ action: 'importMontageAsset', project: montageProject, path: join(fixture, 'video.mp4') })).project;
      const movieTake = { ...second, assetID: withMovie.assets.at(-1).id, sourceIn: 0.5, sourceOut: 1 };
      const movieMontage = { ...montage, clips: [first, movieTake, ...montage.clips.slice(2)] };
      const mixed = await call({ action: 'saveMontage', project: withMovie, montage: movieMontage });
      const exportOutput = mixed.project.outputs[0];
      Object.assign(exportOutput, { width: 160, height: 96 });
      const mixedFile = join(dir, 'Original picture and movie.aperturecue.json');
      await call({ action: 'save', project: mixed.project, path: mixedFile });
      send(await openProject(mixedFile));
      await until(async () => color(await rgb(0.5, 0.25), 0), 'The still clip did not appear before the video transition');
      await scrub(0.6);
      await until(async () => {
        const [r, g, b] = await rgb(0.5, 0.25);
        return r > 120 && r < 135 && b > 120 && b < 135 && g < 10;
      }, 'The trimmed H.264 clip did not dissolve with the still frame', 15_000);
      if (process.env.APERTURECUE_TEST_EXPORT) {
        await verifyMontageExport({ destination: join(dir, 'Exported montage.mp4'), outputID: exportOutput.id, startExport });
      }
    }
    console.log(`PASS ${process.platform}: montage schedule matches MappingCore, clip dissolve, skip/black gaps, separate audio and editor settings`);

    await verifyShowExport({ directory: dir, call, openProject, send, js, until, rgb, startExport });

    if (fixture) {
      const clip = join(dir, 'Original show.mp4');
      await copyFile(join(fixture, 'video.mp4'), clip);
      const withVideo = await call({ action: 'import', project: reopened.project, surfaceID: id, path: clip });
      await call({ action: 'save', project: withVideo.project, path: file });
      send(await openProject(file));
      await until(async () => color(await rgb(0.5, 0.25), 0), 'The editor did not draw the original video as a WebGL texture', 15_000);
      await js(`(() => {
        const transport = document.getElementById('time');
        transport.value = '0.6'; transport.dispatchEvent(new Event('input'));
      })()`);
      await until(async () => color(await rgb(0.5, 0.25), 2), 'Scrubbing the editor did not update the mapped video frame');
      console.log(`PASS ${process.platform}: real video source projected through WebGL and scrubbed in the editor`);

      const diagnostics = [];
      const debuggerSession = window.webContents.debugger;
      debuggerSession.attach();
      debuggerSession.on('message', (_event, method, params) => {
        if (method.startsWith('Media.')) diagnostics.push([method, params]);
      });
      await debuggerSession.sendCommand('Media.enable');
      send(await show(fixture));
      await until(() => js("document.getElementById('movie').readyState >= 2 && document.getElementById('movie').videoWidth === 160 && !document.getElementById('simulation').hidden"),
        'The actual H.264 portable movie or the simulation tracks did not load', 15_000);
      const video = expression => js(`(() => { const video = document.getElementById('movie'); return ${expression}; })()`, true);
      await video('Promise.race([video.play().then(() => true), new Promise(resolve => setTimeout(() => resolve(false), 3000))])');
      try {
        await until(() => video('video.currentTime >= 0.16'), 'Portable show playback did not advance');
      } catch (error) {
        const details = await video('({ time: video.currentTime, duration: video.duration, ready: video.readyState, paused: video.paused, network: video.networkState, error: video.error?.message })');
        console.error(JSON.stringify(diagnostics.slice(-10)));
        throw new Error(`${error.message} ${JSON.stringify(details)}`);
      }
      debuggerSession.detach();
      await js("(() => { const video = document.getElementById('movie'); video.pause(); video.currentTime = 0.6; })()");
      await until(() => js(`(() => {
        const canvas = document.getElementById('tracks'), context = canvas.getContext('2d'), video = document.getElementById('movie');
        if (video.seeking || Math.abs(video.currentTime - 0.6) >= 0.04 ||
            context.getImageData(5 * 18 + 2, 3, 1, 1).data[0] <= 240 || context.getImageData(3 * 18 + 2, 3, 1, 1).data[0] >= 80) return false;
        const vector = context.getImageData(canvas.width * 0.6, 0, canvas.width * 0.4, canvas.height).data;
        for (let i = 0; i < vector.length; i += 4) if (vector[i] > 120 && vector[i + 1] > 120 && vector[i + 2] < 80) return true;
        return false;
      })()`), 'The simulated DMX and yellow ILDA stroke did not follow the portable movie seek');
      console.log(`PASS ${process.platform}: real H.264 show playback and paused seek drive the DMX/ILDA simulator`);
      const audio = await video('video.webkitAudioDecodedByteCount ?? null');
      if (audio !== null) {
        assert.ok(audio > 0, 'The original AAC sound did not decode');
        console.log(`PASS ${process.platform}: portable movie decoded ${audio} bytes of AAC audio`);
      }
      const soak = Number(process.env.APERTURECUE_TEST_SOAK_SECONDS ?? 0);
      assert.ok(Number.isInteger(soak) && soak >= 0 && soak <= 8 * 3600, 'Invalid portable playback soak duration');
      if (soak > 0) {
        await video('(() => { video.loop = true; video.muted = true; return video.play().then(() => true); })()');
        await video(`(() => {
          window.clockSamples = { count: 0, peak: 0 };
          const tick = (_now, metadata) => {
            const distance = Math.abs(metadata.mediaTime - video.currentTime);
            if (distance < video.duration / 2) {
              window.clockSamples.peak = Math.max(window.clockSamples.peak, distance);
              window.clockSamples.count++;
            }
            video.requestVideoFrameCallback(tick);
          };
          video.requestVideoFrameCallback(tick);
        })()`);
        const counters = () => video(`(() => { const quality = video.getVideoPlaybackQuality();
          return { frames: quality.totalVideoFrames, dropped: quality.droppedVideoFrames, error: video.error?.message }; })()`);
        const initial = await counters();
        let previous = initial;
        const memory = [];
        for (let elapsed = 0; elapsed < soak; elapsed += 5) {
          await delay(Math.min(5, soak - elapsed) * 1000);
          const latest = await counters();
          assert.ok(!latest.error && latest.frames > previous.frames && latest.frames > latest.dropped,
            `Portable playback stalled during soak at ${elapsed}s: ${JSON.stringify(latest)}`);
          previous = latest;
          memory.push(memoryKB());
        }
        await video('video.pause()');
        const clocks = await js('window.clockSamples');
        const warm = memory.at(Math.min(3, memory.length - 1));
        const driftMiB = (memory.at(-1) - warm) / 1024;
        const dropped = previous.dropped - initial.dropped;
        assert.ok(clocks.count > 0 && clocks.peak < 0.35, 'Video frame callbacks diverged from the media clock');
        assert.ok(driftMiB < 192 && dropped / (previous.frames - initial.frames) < 0.05, 'Sustained playback exceeded the resource budget');
        console.log(`PASS ${process.platform}: ${soak}s repeated playback, ${previous.frames - initial.frames} frames, ${dropped} dropped, ` +
          `RSS change ${driftMiB.toFixed(1)} MiB after warmup, peak RSS ${(Math.max(...memory)/1024).toFixed(1)} MiB, ` +
          `video/media clock peak ${(clocks.peak * 1000).toFixed(0)}ms (${clocks.count} frames)`);
      }
    } else console.log('SKIP portable movie fixture (APERTURECUE_TEST_SHOW is unset)');

    if (process.env.APERTURECUE_TEST_LIVE_SECONDS) {
      await verifyLiveShow({ directory: dir, call, openProject, send, js, until, rgb, memoryKB },
        Number(process.env.APERTURECUE_TEST_LIVE_SECONDS));
    }
    if (process.env.APERTURECUE_TEST_SPOUT_PROBE) {
      await verifySpoutLive({ directory: dir, call, openProject, send, js, until, rgb, current });
    }
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}
