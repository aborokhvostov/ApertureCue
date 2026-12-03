import { ProjectRenderer } from './renderer.mjs';
import { readDMX, dmxAt, readVectors, drawTracks } from './tracks.mjs';
import { installMaskPanel } from './mask-panel.mjs';
import { installOBJPanel } from './obj-panel.mjs';
import { installMontagePanel } from './montage-panel.mjs';
import { prepareMontages, sampleMontage } from './montage-sampler.mjs';
import { MontageAudio } from './montage-audio.mjs';
import { installTimelinePanel } from './timeline-panel.mjs';
import { parseSpoutFrame } from './spout-frame.mjs';

const $ = id => document.getElementById(id);
const canvas = $('preview'), overlay = $('handles'), stroke = overlay.getContext('2d'), movie = $('movie');
const unit = [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 1, y: 1 }, { x: 0, y: 1 }];
const identity = [1, 0, 0, 0, 1, 0, 0, 0, 1];
const kinds = [['quad', 'Quad'], ['triangle', 'Triangle'], ['ellipse', 'Ellipse'], ['line', 'Line'], ['bezier', 'Bézier']];
const sources = new Map();
const clips = new Map();
let montagePlans = new Map(), montageFrames = new Map();
let state, renderer, selected, output, display, input = false, drag, dirtyRender = true;
let isPlaying = false, paused = 0, startTime = 0, showKey, lightTrack, vectorTrack;
let startingPlayback = false, playGeneration = 0;
let timelineFrame, framePending = false, sampleWanted;
let showGeneration = 0, showFrame = -1, busy = false;
let graphicsLost = false;
const montageAudio = new MontageAudio(track, message => status(message, true));

function status(message, failed = false) {
  $('status').textContent = message;
  $('status').classList.toggle('error', failed);
}

function options(element, entries, current) {
  element.replaceChildren(...entries.map(([value, title]) => new Option(title, value)));
  if (entries.some(([value]) => String(value) === String(current))) element.value = current;
}

function selectedLayer() { return state?.layers.find(layer => layer.id === selected); }
function geometry() { return drag?.points ?? (input ? selectedLayer()?.input : selectedLayer()?.output); }
function usesTimeline() { return !!state?.animated && ($('timeline-preview').checked || state.presenting); }
function time() {
  const raw = isPlaying ? paused + (performance.now() - startTime) / 1000 : paused;
  if (!usesTimeline()) return raw;
  const timeline = state.timeline;
  if (isPlaying && timeline.loopEnabled && raw >= timeline.loopEnd) {
    return timeline.loopStart + (raw - timeline.loopEnd) % (timeline.loopEnd - timeline.loopStart);
  }
  return timeline.stopAtEnd ? Math.min(raw, timeline.duration) : raw;
}

function renderLayers() { return usesTimeline() && timelineFrame?.owner === state ? timelineFrame.layers : state.layers; }

function sampleFrame(position) {
  if (!usesTimeline() || (input && !state.presenting)) return;
  const time = isPlaying ? Math.floor(position * 30) / 30 : position;
  if (framePending || (sampleWanted?.state === state && sampleWanted.time === time)) return;
  const owner = state;
  sampleWanted = { state, time };
  framePending = true;
  aperture.request('sampleTimeline', { time }).then(layers => {
    if (state !== owner || graphicsLost) return;
    const issue = layers.find(layer => layer.enabled && layer.unsupported && (!layer.outputID || layer.outputID === output));
    if (state.presenting && issue) {
      request('leavePresentation');
      throw new Error(`${issue.name} uses ${issue.unsupported}.`);
    }
    timelineFrame = { owner, layers };
    dirtyRender = true;
  }).catch(error => {
    if (state === owner) status(error.message, true);
  }).finally(() => { framePending = false; });
}

async function request(action, values = {}) {
  if (busy) return false;
  busy = true;
  try {
    apply(await aperture.request(action, values));
    if (action !== 'state') status(state.show ? `Playing ${state.show.name}` : `${state.layers.length} surfaces · ${state.outputs.length} outputs`);
    return true;
  } catch (error) { status(error.message, true); return false; }
  finally { busy = false; }
}

function resize() {
  if (!state) return;
  const route = state.outputs.find(item => item.id === output);
  const baseWidth = input && !state.presenting ? 1600 : route?.width ?? 1920;
  const baseHeight = input && !state.presenting ? 900 : route?.height ?? 1080;
  const bounds = $('stage').getBoundingClientRect();
  if (bounds.width === 0 || bounds.height === 0) return;
  const scale = Math.min(bounds.width / baseWidth, bounds.height / baseHeight, state.presenting ? 8 : 1);
  $('screen').style.width = `${Math.floor(baseWidth * scale)}px`;
  $('screen').style.height = `${Math.floor(baseHeight * scale)}px`;
  const textureScale = Math.min(1, 4096 / baseWidth, 4096 / baseHeight, Math.sqrt(8388608 / (baseWidth * baseHeight)));
  const width = Math.max(2, Math.round(baseWidth * textureScale));
  const height = Math.max(2, Math.round(baseHeight * textureScale));
  if (canvas.width !== width || canvas.height !== height) {
    canvas.width = overlay.width = width;
    canvas.height = overlay.height = height;
  }
  dirtyRender = true;
  drawHandles();
}

function apply(next) {
  if (!next) return;
  const geometryChanged = next.layers !== state?.layers;
  if (next.generation !== state?.generation) {
    clearMedia();
    togglePlay(false);
    paused = 0;
  }
  state = next;
  timelineFrame = null;
  sampleWanted = null;
  $('timeline-preview-label').hidden = !state.animated;
  montagePlans = prepareMontages(state.montages, state.sources);
  if (!state.layers.some(layer => layer.id === selected)) selected = state.layers.at(-1)?.id;
  if (!state.outputs.some(item => item.id === output)) output = state.outputs[0]?.id;
  if (!state.displays.some(item => item.id === display)) display = (state.displays.find(item => item.primary) ?? state.displays[0])?.id;
  document.body.classList.toggle('presenting', state.presenting);
  $('filename').textContent = `${state.file ?? state.name}${state.dirty ? ' *' : ''}`;
  $('undo').disabled = !state.undo;
  $('redo').disabled = !state.redo;
  $('save').disabled = !state.dirty && !!state.file;
  $('present').disabled = display == null || (!state.show && !output);
  options($('display'), state.displays.map(item => [item.id, `${item.name} · ${item.width}×${item.height}`]), display);
  options($('output'), state.outputs.map(item => [item.id, item.name]), output);
  if (geometryChanged && !graphicsLost) renderer.prepare(state.layers, state.groups, state.globalMasks, state.liveOBJ);
  $('editor').hidden = !!state.show;
  $('show').hidden = !state.show;
  applyShow(state.show);
  refreshSelection();
  resize();
}

function refreshSelection() {
  $('layers').replaceChildren(...state.layers.slice().reverse().map(layer => {
    const row = document.createElement('button');
    const dot = document.createElement('span'), name = document.createElement('span');
    dot.className = 'swatch';
    name.textContent = layer.name;
    row.dataset.id = layer.id;
    row.setAttribute('aria-pressed', selected === layer.id);
    row.classList.toggle('muted', !layer.enabled || !!layer.unsupported);
    row.append(dot, name);
    row.addEventListener('click', () => { selected = layer.id; refreshSelection(); });
    return row;
  }));
  const layer = selectedLayer();
  $('open-spout').hidden = !state.spout;
  $('open-spout').disabled = !layer;
  $('properties').hidden = !layer;
  $('no-selection').hidden = !!layer;
  $('input-view').disabled = !layer;
  $('output-view').setAttribute('aria-pressed', !input);
  $('input-view').setAttribute('aria-pressed', input);
  $('cage').hidden = !layer;
  if (layer) {
    $('name').value = layer.name;
    $('opacity').value = layer.opacity;
    $('enabled').checked = layer.enabled;
    $('color').value = `#${layer.color.map(value => Math.round(Math.max(0, Math.min(1, value)) * 255).toString(16).padStart(2, '0')).join('')}`;
    $('generator').value = layer.generator;
    $('generator').disabled = !!layer.assetID;
    options($('source'), [['', 'Generator'], ...state.sources.filter(source => source.url || source.id === layer.assetID).map(source => [source.id, source.name]),
      ...state.montages.map(montage => [montage.id, `Montage · ${montage.name}`])], layer.assetID ?? '');
    options($('route'), [['', 'All outputs'], ...state.outputs.map(item => [item.id, item.name])], layer.outputID ?? '');
    $('cage-label').textContent = input ? 'Input corners' : 'Output corners';
    $('corners').replaceChildren(...geometry().map((point, index) => {
      const row = document.createElement('div');
      const title = document.createElement('span');
      const cornerName = ['TL', 'TR', 'BR', 'BL'][index];
      title.textContent = cornerName;
      row.className = 'corner';
      row.append(title);
      for (const axis of ['x', 'y']) {
        const field = document.createElement('input');
        field.type = 'number'; field.step = 'any'; field.value = Number(point[axis].toFixed(6));
        field.dataset.axis = axis;
        field.disabled = !layer.editable;
        field.setAttribute('aria-label', `${cornerName} ${axis.toUpperCase()}`);
        row.append(field);
      }
      return row;
    }));
    $('apply-mapping').disabled = !layer.editable;
  }
  const unsupported = state.layers.filter(item => item.enabled && item.unsupported).map(item => `${item.name}: ${item.unsupported}`);
  const notices = [...state.warnings, ...unsupported];
  $('scope').replaceChildren(...notices.map(message => {
    const line = document.createElement('p');
    line.textContent = message;
    return line;
  }));
  dirtyRender = true;
  drawHandles();
}

function drawHandles() {
  const { width, height } = overlay;
  stroke.clearRect(0, 0, width, height);
  const layer = selectedLayer(), points = geometry();
  if (!points || state.presenting || (!input && layer.outputID && layer.outputID !== output)) return;
  const radius = Math.max(4, width / (overlay.getBoundingClientRect().width || width) * 4);
  stroke.strokeStyle = layer.editable ? '#91edcb' : '#acb4bc';
  stroke.fillStyle = stroke.strokeStyle;
  stroke.lineWidth = radius / 2;
  stroke.beginPath();
  for (const point of points) stroke.lineTo(point.x * width, point.y * height);
  stroke.closePath();
  stroke.stroke();
  for (const point of points) stroke.fillRect(point.x * width - radius, point.y * height - radius, radius * 2, radius * 2);
}

function tokenFor(source, index) { return source.sequence ? `${source.url}/${encodeURIComponent(source.sequence.frames[index])}` : source.url; }

function position(source, now, duration) {
  const settings = source.playback;
  const low = settings?.trimIn ?? 0, high = Math.min(duration, settings?.trimOut ?? duration), rate = settings?.rate ?? 1;
  const span = high - low;
  if (!(span > 0)) return null;
  const distance = now * rate;
  const loop = settings ? settings.mode === 'loop' : source.loop;
  return { at: low + (loop ? distance % span : Math.min(distance, Math.max(0, span - 0.001))), rate, ended: !loop && distance >= span };
}

function acquire(source, pool = sources, key = source.id) {
  let entry = pool.get(key);
  if (entry?.url === source.url) return entry;
  if (entry) retire(entry);
  if (source.kind === 'external-video') {
    entry = { url: source.url, texture: renderer.texture(), uploaded: false, nextPoll: 0, active: new AbortController() };
    pool.set(key, entry);
    return entry;
  }
  const isPicture = ['image', 'sequence'].includes(source.kind);
  const element = isPicture ? new Image() : document.createElement(source.kind === 'audio' ? 'audio' : 'video');
  entry = { element, url: source.url, texture: source.kind !== 'audio' ? renderer.texture() : null,
    uploaded: false, isPicture, last: NaN, expected: null };
  const loaded = () => { entry.last = NaN; entry.videoDirty = true; dirtyRender = true; };
  for (const event of ['load', 'loadeddata', 'seeked']) element.addEventListener(event, loaded);
  element.addEventListener('error', () => {
    entry.uploaded = false;
    status(`Could not decode ${source.name}. Check the file and supported codecs.`, true);
    dirtyRender = true;
  });
  if (!isPicture) { element.preload = 'auto'; element.playsInline = true; }
  if (source.kind === 'video') {
    entry.lastVideoNotification = performance.now();
    function observeFrame() {
      entry.videoCallback = element.requestVideoFrameCallback(() => {
        entry.videoDirty = true;
        entry.lastVideoNotification = performance.now();
        observeFrame();
      });
    }
    observeFrame();
  }
  if (!source.sequence) element.src = source.url;
  pool.set(key, entry);
  return entry;
}

function retire(entry) {
  if (entry.active) {
    entry.active.abort();
    renderer.forget(entry.texture);
    return;
  }
  if (entry.videoCallback != null) entry.element.cancelVideoFrameCallback(entry.videoCallback);
  entry.element.pause?.();
  entry.element.removeAttribute('src');
  if (!entry.isPicture) entry.element.load();
  if (entry.texture) renderer.forget(entry.texture);
}

function clearMedia() {
  for (const pool of [sources, clips]) {
    for (const entry of pool.values()) retire(entry);
    pool.clear();
  }
  montageFrames.clear();
  montageAudio.clear();
}

function updateMedia(now, layerIDs) {
  for (const [id, entry] of sources) {
    if (layerIDs.has(id)) continue;
    retire(entry);
    sources.delete(id);
  }
  let longest = 0;
  for (const source of state.sources) {
    if (!source.url || !layerIDs.has(source.id)) continue;
    const entry = acquire(source), element = entry.element;
    if (source.kind === 'external-video') { updateSpout(entry); continue; }
    if (entry.isPicture) {
      if (source.sequence) {
        const seq = source.sequence, duration = seq.frames.length / seq.fps;
        longest = Math.max(longest, duration);
        const sample = position(source, now, duration);
        const index = Math.min(seq.frames.length - 1, Math.floor((sample?.at ?? 0) * seq.fps));
        const url = tokenFor(source, index);
        if (entry.expected !== url) { entry.expected = url; entry.uploaded = false; entry.last = NaN; element.src = url; }
      }
      if (!Number.isFinite(entry.last) && element.complete && element.naturalWidth) upload(entry, 0);
      continue;
    }
    if (!Number.isFinite(element.duration) || element.duration <= 0) continue;
    longest = Math.max(longest, element.duration);
    const sample = position(source, now, element.duration);
    if (!sample) { element.pause(); continue; }
    element.volume = source.volume;
    element.muted = source.volume === 0;
    const playback = source.playback;
    const loop = playback ? playback.mode === 'loop' : source.loop;
    element.loop = loop && !(playback?.trimIn > 0) && !(playback?.trimOut < element.duration);
    if (element.playbackRate !== sample.rate) {
      try { element.playbackRate = sample.rate; }
      catch { status(`Unsupported playback speed for ${source.name}.`, true); element.pause(); continue; }
    }
    const shouldPlay = isPlaying && !sample.ended;
    // Present the frame that completed before starting another correction.
    if (entry.texture) uploadVideo(entry);
    const hostTime = performance.now();
    if (element.readyState >= 2 && !element.seeking && !entry.starting &&
        Math.abs(element.currentTime - sample.at) > (shouldPlay ? 0.18 : 0.012) &&
        (!shouldPlay || hostTime - (entry.lastCorrection ?? -Infinity) >= 750)) {
      entry.lastCorrection = hostTime;
      element.currentTime = sample.at;
    }
    if (shouldPlay && element.paused && !element.seeking && !entry.starting) {
      entry.starting = true;
      element.play().catch(() => {}).finally(() => { entry.starting = false; });
    } else if (!shouldPlay && !element.paused) element.pause();
  }
  return longest;
}

function updateSpout(entry) {
  const now = performance.now();
  if (entry.pending || now < entry.nextPoll) return;
  entry.nextPoll = now + 1000 / 30;
  entry.pending = true;
  const headers = entry.tag ? { 'If-None-Match': entry.tag } : {};
  function clear() {
    if (entry.uploaded) dirtyRender = true;
    entry.uploaded = false;
    entry.tag = undefined;
  }
  fetch(entry.url, { headers, signal: entry.active.signal }).then(async response => {
    if (entry.active.signal.aborted || response.status === 304) return;
    if (response.status === 503) throw new Error(await response.text());
    if (response.status !== 200) { clear(); return; }
    const frame = parseSpoutFrame(new Uint8ClampedArray(await response.arrayBuffer()));
    if (entry.active.signal.aborted) return;
    if (!frame) { clear(); return; }
    const { width, height, pixels } = frame;
    for (let i = 0; i < pixels.length; i += 4) {
      const blue = pixels[i];
      pixels[i] = pixels[i + 2];
      pixels[i + 2] = blue;
    }
    renderer.upload(entry.texture, new ImageData(pixels, width, height));
    entry.tag = response.headers.get('ETag');
    entry.uploaded = true;
    dirtyRender = true;
  }).catch(error => {
    if (entry.active.signal.aborted) return;
    clear();
    if (!entry.errorReported) { status(error.message, true); entry.errorReported = true; }
  }).finally(() => { entry.pending = false; });
}

function updateClip(leg, active, audible, preload) {
  const { clip, at, cycle, audioEnd, weight } = leg;
  const source = clip.asset;
  if (!source.url) return null;
  active.add(clip.id);
  const entry = acquire(source, clips, clip.id), element = entry.element;
  if (entry.isPicture) {
    if (!entry.uploaded && element.complete && element.naturalWidth) upload(entry, 0);
    return entry.uploaded ? entry.texture : null;
  }
  element.muted = !audible;
  element.volume = Math.max(0, Math.min(1, source.volume * weight));
  if (!Number.isFinite(element.duration) || element.duration <= 0 || at > element.duration + 0.01) {
    element.pause();
    return null;
  }
  const safeTime = Math.max(0, Math.min(at, element.duration - 0.0001));
  const shouldPlay = !preload && isPlaying && clip.rate > 0 && (source.kind !== 'audio' || (audible && at < audioEnd));
  if (clip.rate > 0 && element.playbackRate !== clip.rate) element.playbackRate = clip.rate;
  // Seeking during metadata-only startup can prevent Chromium from ever
  // delivering the first decoded sample. Start buffering before syncing.
  if (element.readyState >= 2 && !entry.starting && !element.seeking &&
      (entry.cycle !== cycle || Math.abs(element.currentTime - safeTime) > (shouldPlay ? 0.12 : 0.008))) {
    entry.cycle = cycle;
    if (Math.abs(element.currentTime - safeTime) > 0.001) element.currentTime = safeTime;
  }
  if (shouldPlay && element.paused && !element.seeking && !entry.starting) {
    entry.starting = true;
    element.play().catch(() => {}).finally(() => { entry.starting = false; });
  } else if (!shouldPlay && !element.paused) element.pause();
  if (entry.texture) uploadVideo(entry);
  return entry.uploaded ? entry.texture : null;
}

function updateMontages(now, needed, mute) {
  const active = new Set(), frames = new Map();
  const sound = [];
  let longest = 0;
  for (const id of needed) {
    const plan = montagePlans.get(id);
    if (!plan) continue;
    longest = Math.max(longest, plan.duration);
    const { visual, audio, preload } = sampleMontage(plan, now);
    const audible = new Set(mute ? [] : audio.map(leg => leg.clip.id));
    const textures = visual.map(leg => updateClip(leg, active, audible.has(leg.clip.id), false));
    if (!mute) sound.push(...audio.filter(leg => leg.clip.asset.kind === 'audio'));
    if (preload) updateClip(preload, active, false, true);
    const blank = plan.gapMode === 'black' ? renderer.black : renderer.transparent;
    const frame = { first: textures[0] ?? blank, second: visual.length > 1 ? textures[1] ?? blank : null, weight: visual[1]?.weight ?? 0 };
    const old = montageFrames.get(id);
    if (old?.first !== frame.first || old?.second !== frame.second || old?.weight !== frame.weight) dirtyRender = true;
    frames.set(id, frame);
  }
  for (const [id, entry] of clips) {
    if (active.has(id)) continue;
    retire(entry); clips.delete(id);
  }
  if (frames.size !== montageFrames.size) dirtyRender = true;
  montageFrames = frames;
  if (!isPlaying) montageAudio.update(sound, false);
  return longest;
}

function advanceMontageAudio() {
  if (!isPlaying || !state || state.show || graphicsLost) return;
  if (input && !state.presenting) { montageAudio.update([], false); return; }
  const ids = new Set(renderLayers().filter(layer => layer.enabled && !layer.unsupported && (!layer.outputID || layer.outputID === output))
    .map(layer => layer.assetID));
  const model = state.liveOBJ?.scene;
  if (model?.mediaID && (!model.outputID || model.outputID === output)) ids.add(model.mediaID);
  const now = time(), legs = [];
  for (const id of ids) {
    const plan = montagePlans.get(id);
    if (plan) legs.push(...sampleMontage(plan, now).audio.filter(leg => leg.clip.asset.kind === 'audio'));
  }
  montageAudio.update(legs, true);
}

function upload(entry, time) {
  entry.last = time;
  const width = entry.element.videoWidth || entry.element.naturalWidth;
  const height = entry.element.videoHeight || entry.element.naturalHeight;
  if (width > 8192 || height > 8192 || width * height > 16777216) {
    status('Media dimensions exceed the 16-megapixel texture budget.', true);
    return;
  }
  renderer.upload(entry.texture, entry.element);
  entry.uploaded = true;
  dirtyRender = true;
}

function uploadVideo(entry) {
  const video = entry.element;
  if (video.seeking || video.readyState < 2) return;
  if (!entry.videoDirty) {
    // Off-DOM video can advance under a software compositor without frame callbacks.
    const now = performance.now();
    if (now - entry.lastVideoNotification < 200 || now - (entry.lastUploadHost ?? 0) < 1000 / 30 ||
        entry.last === video.currentTime) return;
  }
  entry.videoDirty = false;
  entry.lastUploadHost = performance.now();
  upload(entry, video.currentTime);
}

function editableView(layers) {
  const layer = selectedLayer();
  if (!input || state.presenting || !layer) return layers;
  return [{ ...layer, output: unit, outputInverse: identity, source: identity, shape: 'quad', color: [1, 1, 1],
    enabled: true, opacity: 1, brightness: 1, gamma: 1, feather: 0, unsupported: null }];
}

function draw() {
  if (state && !state.show && !graphicsLost) {
    const position = time();
    sampleFrame(position);
    if (isPlaying && usesTimeline() && !state.timeline.loopEnabled && state.timeline.stopAtEnd && position >= state.timeline.duration) togglePlay(false);
    const layers = editableView(renderLayers().filter(layer => !layer.outputID || layer.outputID === output));
    const needed = new Set(layers.filter(layer => layer.enabled && !layer.unsupported).map(layer => layer.assetID).filter(Boolean));
    const model = state.liveOBJ?.scene;
    if (model?.mediaID && (!input || state.presenting) && (!model.outputID || model.outputID === output)) needed.add(model.mediaID);
    const longest = Math.max(updateMedia(position, needed), updateMontages(position, needed, input && !state.presenting));
    const transportDuration = usesTimeline() ? state.timeline.duration : Math.max(10, longest);
    if (Number($('time').max) !== transportDuration) $('time').max = transportDuration;
    $('time').value = Math.min(position, transportDuration);
    const seconds = position % 60;
    $('clock').textContent = `${Math.floor(position / 60)}:${seconds.toFixed(3).padStart(6, '0')}`;
    if (dirtyRender) {
      try {
        renderer.prepareLayers(input && !state.presenting ? state.layers : renderLayers());
        renderer.draw(layers, id => montageFrames.get(id) ?? (sources.get(id)?.uploaded ? { first: sources.get(id).texture } : null),
          state.groups, input && !state.presenting, output);
      } catch (error) { status(error.message, true); }
      dirtyRender = false;
    }
  } else if (state?.show) updateShowTracks();
  requestAnimationFrame(draw);
}

async function track(url, limit) {
  const response = await fetch(url);
  const size = Number(response.headers.get('content-length'));
  if (!response.ok || !size || size > limit) throw new Error('Could not read the portable show track.');
  const bytes = await response.arrayBuffer();
  if (bytes.byteLength !== size) throw new Error('The portable show track size changed.');
  return bytes;
}

function applyShow(show) {
  if (showKey === show?.url) return;
  showKey = show?.url;
  const generation = ++showGeneration;
  movie.pause();
  lightTrack = vectorTrack = undefined;
  showFrame = -1;
  $('simulation').hidden = true;
  if (!show) { movie.removeAttribute('src'); movie.load(); return; }
  clearMedia();
  togglePlay(false);
  $('show-name').textContent = show.name;
  movie.src = show.url;
  Promise.all([
    show.lights ? track(show.lights, 64 * 1024 * 1024).then(readDMX) : null,
    show.vectors ? track(show.vectors, 32 * 1024 * 1024).then(data => readVectors(data, show.manifest.frameCount)) : null
  ]).then(([lights, vectors]) => {
    if (generation !== showGeneration) return;
    lightTrack = lights; vectorTrack = vectors;
    $('simulation').hidden = !(lights || vectors);
    $('universe-label').hidden = !lights;
    options($('universe'), (lights?.universes ?? []).map(id => [id, `Universe ${id}`]));
    updateShowTracks(true);
  }).catch(error => { if (generation === showGeneration) status(error.message, true); });
}

function updateShowTracks(force = false) {
  if (!lightTrack && !vectorTrack) return;
  const { fps, frameCount } = state.show.manifest;
  const time = movie.currentTime;
  const frame = Number.isFinite(time) && time >= 0 && time < frameCount / fps ? Math.floor(time * fps + 1e-8) : -1;
  if (!force && frame === showFrame) return;
  const levels = lightTrack && frame >= 0 ? dmxAt(lightTrack, Math.round(frame * 1e6 / fps), Number($('universe').value)) : null;
  drawTracks($('tracks'), levels, vectorTrack, frame, !!lightTrack);
  showFrame = frame;
}

async function togglePlay(next) {
  const generation = ++playGeneration;
  paused = time();
  startingPlayback = false;
  isPlaying = false;
  $('play').textContent = 'Play';
  if (!next) { montageAudio.update([], false); return; }
  if (paused >= Number($('time').max)) paused = 0;
  if (montagePlans.size) {
    startingPlayback = true;
    $('play').textContent = 'Starting…';
    try { await montageAudio.resume(); }
    catch (error) { if (generation === playGeneration) status(error.message, true); }
    if (generation !== playGeneration) return;
  }
  startingPlayback = false;
  startTime = performance.now();
  isPlaying = true;
  advanceMontageAudio();
  $('play').textContent = 'Pause';
}

function canvasPoint(event) {
  const rect = overlay.getBoundingClientRect();
  return { x: (event.clientX - rect.left) / rect.width, y: (event.clientY - rect.top) / rect.height };
}

function editLayer(values) { if (selected) request('edit', { surfaceID: selected, ...values }); }

try {
  renderer = new ProjectRenderer(canvas);
  canvas.addEventListener('webglcontextlost', event => {
    event.preventDefault();
    graphicsLost = true;
    clearMedia();
    status('The graphics context was lost. Waiting for it to recover.', true);
  });
  canvas.addEventListener('webglcontextrestored', () => {
    try {
      renderer = new ProjectRenderer(canvas);
      if (state) renderer.prepare(state.layers, state.groups, state.globalMasks, state.liveOBJ);
      graphicsLost = false;
      dirtyRender = true;
      status('Graphics preview restored.');
    } catch (error) { status(error.message, true); }
  });
  options($('new-shape'), kinds, 'quad');
  installMaskPanel({ state: () => state, selected: () => selected, request });
  installOBJPanel({ state: () => state, output: () => output, request });
  installMontagePanel({ state: () => state, selected: () => selected, request });
  installTimelinePanel({ state: () => state, time, request });
  $('open-spout').addEventListener('click', () => {
    $('spout-sender').value = state.sources.find(source => source.id === selectedLayer()?.assetID)?.sender ?? state.spout?.sender ?? '';
    $('stop-spout').disabled = !state.spout?.sender;
    $('spout-error').hidden = true;
    $('spout-panel').showModal();
  });
  $('spout-close').addEventListener('click', () => $('spout-panel').close());
  $('stop-spout').addEventListener('click', async () => {
    if (await request('stopSpout')) $('spout-panel').close();
  });
  $('spout-form').addEventListener('submit', async event => {
    event.preventDefault();
    const ok = await request('connectSpout', { surfaceID: selected, sender: $('spout-sender').value.trim() });
    if (ok) $('spout-panel').close();
    else {
      $('spout-error').textContent = $('status').textContent;
      $('spout-error').hidden = false;
    }
  });
  $('timeline-preview').addEventListener('change', () => { sampleWanted = null; timelineFrame = null; dirtyRender = true; });
  const exportPanel = $('export-panel');
  function exportProgress(info) {
    const running = !info.done;
    $('export-status').textContent = info.file ? `${info.phase} · ${info.file}` : info.phase;
    $('export-fields').disabled = $('export-save').disabled = $('export-close').disabled = running;
    $('export-cancel').hidden = !running;
    $('export-progress').hidden = !running;
    $('export-progress').max = info.count || 1;
    $('export-progress').value = info.completed ?? 0;
  }
  aperture.onOpenExport(() => {
    options($('export-output'), state.outputs.map(item => [item.id, item.name]), output);
    $('export-duration').value = state.timeline.duration;
    exportProgress({ phase: '', done: true });
    if (!exportPanel.open) exportPanel.showModal();
  });
  aperture.onExportStatus(exportProgress);
  exportPanel.addEventListener('cancel', event => { if (!$('export-cancel').hidden) { event.preventDefault(); aperture.request('cancelExport'); } });
  $('export-close').addEventListener('click', () => exportPanel.close());
  $('export-cancel').addEventListener('click', () => aperture.request('cancelExport'));
  $('export-form').addEventListener('submit', async event => {
    event.preventDefault();
    togglePlay(false);
    exportProgress({ phase: 'Choose the destination', count: 1 });
    try {
      await aperture.request('exportMP4', { outputID: $('export-output').value, start: $('export-start').valueAsNumber,
        duration: $('export-duration').valueAsNumber, fps: $('export-fps').valueAsNumber });
    } catch (error) { exportProgress({ phase: error.message, done: true }); }
  });
  options($('generator'), [['checker', 'Checker'], ['gradient', 'Gradient'], ['solid', 'Solid'], ['grid', 'Grid']], 'checker');
  for (const [button, action] of Object.entries({ open: 'open', save: 'save', 'open-show': 'openShow', 'close-show': 'closeShow',
    undo: 'undo', redo: 'redo', 'add-output': 'addOutput' })) $(button).addEventListener('click', () => request(action));
  $('present').addEventListener('click', () => request('present', { display, output }));
  $('display').addEventListener('change', event => { display = Number(event.target.value); });
  $('output').addEventListener('change', event => { output = event.target.value; resize(); });
  $('add').addEventListener('click', () => request('add', { outputID: output, shape: $('new-shape').value }));
  $('name').addEventListener('change', event => editLayer({ name: event.target.value }));
  $('opacity').addEventListener('change', event => { if (event.target.validity.valid) editLayer({ opacity: event.target.valueAsNumber }); });
  $('enabled').addEventListener('change', event => editLayer({ enabled: event.target.checked }));
  $('generator').addEventListener('change', event => editLayer({ generator: event.target.value }));
  $('route').addEventListener('change', event => editLayer({ outputID: event.target.value || undefined, clearOutput: !event.target.value }));
  $('color').addEventListener('change', event => editLayer({ color: event.target.value.slice(1).match(/../g).map(component => parseInt(component, 16) / 255) }));
  $('source').addEventListener('change', event => request('source', { surfaceID: selected, assetID: event.target.value || undefined }));
  $('import').addEventListener('click', () => request('import', { surfaceID: selected }));
  for (const [button, isInput] of [['input-view', true], ['output-view', false]]) $(button).addEventListener('click', () => {
    input = isInput; refreshSelection(); resize();
  });
  $('cage').addEventListener('submit', event => {
    event.preventDefault();
    const points = [...$('corners').children].map(row => Object.fromEntries([...row.querySelectorAll('input')].map(field => [field.dataset.axis, field.valueAsNumber])));
    request('cage', { surfaceID: selected, input, points });
  });
  $('play').addEventListener('click', () => togglePlay(!isPlaying && !startingPlayback));
  $('time').addEventListener('input', event => { paused = Number(event.target.value); startTime = performance.now(); });
  $('universe').addEventListener('change', () => updateShowTracks(true));
  movie.addEventListener('error', () => { if (state?.show) status('This media runtime could not decode the show MP4.', true); });
  movie.addEventListener('loadedmetadata', () => {
    const manifest = state?.show?.manifest;
    if (manifest && (movie.videoWidth !== manifest.width || movie.videoHeight !== manifest.height ||
        !Number.isFinite(movie.duration) || Math.abs(movie.duration - manifest.frameCount / manifest.fps) > 0.005)) {
      movie.removeAttribute('src'); movie.load(); status('The show MP4 dimensions or duration differ from its manifest.', true);
    }
  });
  overlay.addEventListener('pointerdown', event => {
    const layer = selectedLayer();
    if (!layer?.editable || busy || (!input && layer.outputID && layer.outputID !== output)) return;
    const point = canvasPoint(event), rect = overlay.getBoundingClientRect();
    const points = geometry().map(corner => ({ ...corner }));
    const index = points.findIndex(corner => Math.hypot((corner.x - point.x) * rect.width, (corner.y - point.y) * rect.height) <= 12);
    if (index < 0) return;
    drag = { index, points, pointer: event.pointerId };
    overlay.setPointerCapture(event.pointerId);
  });
  overlay.addEventListener('pointermove', event => {
    if (drag?.pointer !== event.pointerId) return;
    drag.points[drag.index] = canvasPoint(event);
    drawHandles();
  });
  overlay.addEventListener('pointerup', event => {
    if (drag?.pointer !== event.pointerId) return;
    const points = drag.points;
    drag = null;
    drawHandles();
    request('cage', { surfaceID: selected, input, points });
  });
  overlay.addEventListener('pointercancel', () => { drag = null; drawHandles(); });
  new ResizeObserver(resize).observe($('stage'));
  aperture.onState(apply);
  await request('state');
  setInterval(advanceMontageAudio, 20);
  requestAnimationFrame(draw);
} catch (error) { status(error.message, true); }
