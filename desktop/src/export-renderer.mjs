import { ProjectRenderer } from './renderer.mjs';
import { prepareMontages, sampleMontage } from './montage-sampler.mjs';

const canvas = document.getElementById('frame');
const cache = new Map();
let renderer, project, assets, montages, output;

function waitUntil(element, event, accept, action) {
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => end(new Error('Media decoder timed out.')), 15_000);
    function failed() { end(new Error(element.error?.message || 'Could not decode local media.')); }
    function ready() { if (accept()) end(); }
    function end(error) {
      clearTimeout(timeout);
      element.removeEventListener(event, ready);
      element.removeEventListener('error', failed);
      if (error) reject(error); else resolve();
    }
    element.addEventListener(event, ready);
    element.addEventListener('error', failed);
    try { action?.(); ready(); } catch (error) { end(error); }
  });
}

function position(asset, now, duration) {
  const playback = asset.playback;
  const start = playback?.trimIn ?? 0, end = Math.min(duration, playback?.trimOut ?? duration);
  if (!(end > start)) throw new Error(`Invalid media trim for ${asset.name}.`);
  const elapsed = now * (playback?.rate ?? 1);
  const repeat = playback ? playback.mode === 'loop' : asset.loop;
  return start + (repeat ? elapsed % (end - start) : Math.min(elapsed, end - start));
}

async function surfaceFrame(asset, time, clip, active) {
  if (asset.kind === 'audio') return renderer.transparent;
  if (asset.kind === 'external-video') throw new Error('Live Spout inputs require a recorded clip for MP4 export.');
  if (!asset.url) throw new Error(`Local media is unavailable for ${asset.name}.`);
  const key = clip ?? asset.id;
  active.add(key);
  let entry = cache.get(key);
  if (!entry) {
    const image = asset.kind !== 'video';
    const element = image ? new Image() : document.createElement('video');
    if (!image) { element.preload = 'auto'; element.muted = true; element.playsInline = true; }
    entry = { image, element, texture: renderer.texture(), url: null, time: NaN };
    cache.set(key, entry);
  }
  const { image, element, texture } = entry;
  try {
    let url = asset.url;
    if (asset.sequence) {
      const { frames, fps } = asset.sequence;
      const sample = position(asset, time, frames.length / fps);
      url += `/${encodeURIComponent(frames[Math.min(frames.length - 1, Math.floor(sample * fps))])}`;
    }
    if (entry.url !== url) {
      await waitUntil(element, image ? 'load' : 'loadeddata', () => image ? element.complete && !!element.naturalWidth : element.readyState >= 2,
        () => { element.src = url; if (!image) element.load(); });
      entry.url = url;
      entry.time = NaN;
    }
    let sample = image ? 0 : clip ? time : position(asset, time, element.duration);
    if (!image) {
      if (!Number.isFinite(element.duration) || sample > element.duration + 0.005) throw new Error('The video ended before its requested trim.');
      sample = Math.min(sample, Math.max(0, element.duration - 0.0001));
      if (Math.abs(element.currentTime - sample) > 0.000001) {
        await waitUntil(element, 'seeked', () => !element.seeking && element.readyState >= 2, () => { element.currentTime = sample; });
      }
    }
    if (sample !== entry.time) {
      const width = image ? element.naturalWidth : element.videoWidth, height = image ? element.naturalHeight : element.videoHeight;
      if (width > 8192 || height > 8192 || width * height > 16777216) throw new Error('Media exceeds the texture budget.');
      renderer.upload(texture, element);
      entry.time = sample;
    }
    return texture;
  } catch (error) { throw new Error(`${asset.name}: ${error.message}`); }
}

window.configureExport = (state, mode) => {
  project = state;
  output = mode.outputID;
  canvas.width = mode.width;
  canvas.height = mode.height;
  renderer = new ProjectRenderer(canvas);
  renderer.prepare(state.layers, state.groups, state.globalMasks, state.liveOBJ);
  assets = new Map(state.sources.map(asset => [asset.id, asset]));
  montages = prepareMontages(state.montages, state.sources);
};

window.exportFrame = async ({ layers, time }) => {
  const visible = layers.filter(layer => layer.enabled && (!layer.outputID || layer.outputID === output));
  const issue = visible.find(layer => layer.unsupported);
  if (issue) throw new Error(`${issue.name} uses ${issue.unsupported}.`);
  const ids = new Set(visible.filter(layer => layer.opacity > 0 && layer.assetID).map(layer => layer.assetID));
  const model = project.liveOBJ?.scene;
  if (model?.mediaID && (!model.outputID || model.outputID === output)) ids.add(model.mediaID);
  const active = new Set(), textures = new Map();
  for (const id of ids) {
    if (montages.has(id)) {
      const montage = montages.get(id), { visual } = sampleMontage(montage, time);
      const blank = montage.gapMode === 'black' ? renderer.black : renderer.transparent;
      const parts = [];
      for (const leg of visual) parts.push(await surfaceFrame(leg.clip.asset, leg.at, leg.clip.id, active));
      textures.set(id, { first: parts[0] ?? blank, second: parts[1], weight: visual[1]?.weight ?? 0 });
    } else {
      const asset = assets.get(id);
      if (!asset) throw new Error('The frame refers to a missing media source.');
      textures.set(id, { first: await surfaceFrame(asset, time, null, active) });
    }
  }
  for (const [key, item] of cache) {
    if (active.has(key)) continue;
    item.element.removeAttribute('src');
    if (!item.image) item.element.load();
    renderer.forget(item.texture);
    cache.delete(key);
  }
  renderer.prepareLayers(visible);
  renderer.draw(visible, id => textures.get(id), project.groups, false, output);
  const gl = renderer.gl;
  if (gl.isContextLost()) throw new Error('The export lost its graphics context.');
  const rgba = new Uint8Array(canvas.width * canvas.height * 4);
  gl.readPixels(0, 0, canvas.width, canvas.height, gl.RGBA, gl.UNSIGNED_BYTE, rgba);
  return rgba;
};
