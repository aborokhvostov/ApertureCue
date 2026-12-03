import { spawn } from 'node:child_process';
import { closeSync, openSync, readSync } from 'node:fs';
import { mkdtemp, open, rename, rm, stat } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { FrameSession } from './bridge.mjs';
import { prepareMontages, sampleMontage } from './montage-sampler.mjs';

const sampleRate = 48000;
const bytesPerSample = 8;

async function bounded(operation, message) {
  const timer = new AbortController();
  try {
    return await Promise.race([operation, delay(45_000, undefined, { signal: timer.signal }).then(() => { throw new Error(message); })]);
  } finally { timer.abort(); }
}

function ffmpeg(args, { signal, pipe = false } = {}) {
  signal?.throwIfAborted();
  const executable = process.env.APERTURECUE_FFMPEG || 'ffmpeg';
  const child = spawn(executable, ['-hide_banner', '-loglevel', 'error', '-nostdin', ...args], {
    windowsHide: true, signal, killSignal: 'SIGKILL', stdio: [pipe ? 'pipe' : 'ignore', 'ignore', 'pipe']
  });
  let diagnostic = '', failure;
  child.stderr.on('data', bytes => { if (diagnostic.length < 8192) diagnostic += bytes.toString().slice(0, 8192 - diagnostic.length); });
  child.on('error', error => { failure = error; });
  child.stdin?.on('error', error => { failure ??= error; });
  const done = new Promise((resolve, reject) => child.once('close', code => {
    if (signal?.aborted) reject(signal.reason);
    else if (code === 0) resolve();
    else reject(new Error(diagnostic.trim() || (failure?.code === 'ENOENT'
      ? 'Install FFmpeg with libx264 and AAC or set APERTURECUE_FFMPEG to its executable.'
      : failure?.message || `FFmpeg exited (${code}).`)));
  }));
  done.catch(() => {}); // Observed by the explicit wait, including cancellation.
  return { child, done };
}

class PCMSource {
  constructor(path, size) {
    this.file = openSync(path, 'r');
    this.count = Math.floor(size / bytesPerSample);
    this.duration = this.count / sampleRate;
    this.buffer = Buffer.allocUnsafe(bytesPerSample * 8193);
    this.start = -1;
  }

  add(position, gain, buffer, index) {
    const exact = position * sampleRate;
    const sample = Math.floor(exact);
    if (sample < 0 || sample >= this.count || gain === 0) return;
    if (this.start < 0 || sample < this.start || sample >= this.start + 8192) {
      this.start = Math.floor(sample / 8192) * 8192;
      const count = Math.min(8193, this.count - this.start) * bytesPerSample;
      let offset = 0;
      while (offset < count) {
        const read = readSync(this.file, this.buffer, offset, count - offset, this.start * bytesPerSample + offset);
        if (!read) throw new Error('A decoded soundtrack was truncated.');
        offset += read;
      }
    }
    const a = (sample - this.start) * bytesPerSample;
    const b = sample + 1 < this.count ? a + bytesPerSample : a;
    const t = exact - sample;
    for (let channel = 0; channel < 2; channel++) {
      const offset = channel * 4;
      const x = this.buffer.readFloatLE(a + offset), y = this.buffer.readFloatLE(b + offset);
      if (Number.isFinite(x) && Number.isFinite(y)) buffer[index + channel] += gain * (x + (y - x) * t);
    }
  }

  close() { closeSync(this.file); }
}

function directPosition(asset, time, duration) {
  const playback = asset.playback;
  const start = playback?.trimIn ?? 0, end = Math.min(duration, playback?.trimOut ?? duration), span = end - start;
  const distance = time * (playback?.rate ?? 1), loop = playback ? playback.mode === 'loop' : asset.loop;
  if (span <= 0 || (!loop && distance >= span)) return -1;
  return start + (loop ? distance % span : distance);
}

class Soundtrack {
  constructor(project, scratch, signal) {
    this.scratch = scratch;
    this.signal = signal;
    this.assets = new Map(project.assets.map(asset => [asset.id, asset]));
    this.montages = prepareMontages(project.montages, project.assets);
    this.pcm = new Map();
  }

  async load(asset) {
    if (this.pcm.has(asset.id)) return;
    const path = join(this.scratch, `${asset.id}.f32`);
    try {
      await ffmpeg(['-i', asset.path, '-map', '0:a:0', '-ar', String(sampleRate), '-ac', '2', '-c:a', 'pcm_f32le', '-f', 'f32le', path], this).done;
      const { size } = await stat(path);
      this.pcm.set(asset.id, size ? new PCMSource(path, size) : null);
    } catch (error) {
      if (!this.signal.aborted && asset.kind === 'video' && /matches no streams|does not contain any stream/i.test(error.message)) {
        this.pcm.set(asset.id, null);
      } else throw error;
    }
  }

  async frame(ids, start, end, origin) {
    const sources = [], montages = [];
    for (const id of ids) {
      const montage = this.montages.get(id);
      if (montage) {
        montages.push(montage);
      } else {
        const asset = this.assets.get(id);
        if (asset && ['audio', 'video'].includes(asset.kind)) {
          await this.load(asset);
          const decoded = this.pcm.get(id);
          if (decoded) sources.push({ asset, decoded });
        }
      }
    }
    const mix = new Float64Array((end - start) * 2);
    for (let sample = start; sample < end; sample++) {
      const time = origin + sample / sampleRate;
      const target = (sample - start) * 2;
      for (const { asset, decoded } of sources) decoded.add(directPosition(asset, time, decoded.duration), asset.volume, mix, target);
      for (const montage of montages) {
        for (const leg of sampleMontage(montage, time).audio) {
          const asset = leg.clip.asset;
          if (!this.pcm.has(asset.id)) await this.load(asset);
          this.pcm.get(asset.id)?.add(leg.at, leg.weight * asset.volume, mix, target);
        }
      }
    }
    const buffer = Buffer.allocUnsafe(mix.length * 4);
    for (let i = 0; i < mix.length; i++) buffer.writeFloatLE(Math.max(-1, Math.min(1, mix[i])), i * 4);
    return buffer;
  }

  close() { for (const decoded of this.pcm.values()) decoded?.close(); }
}

export function exportSettings(project, values) {
  const route = project.outputs.find(item => item.id === values.outputID);
  const { start, duration, fps } = values;
  const count = Math.ceil(duration * fps - 1e-9);
  if (!route || route.width % 2 || route.height % 2 || route.width > 4096 || route.height > 4096 || route.width * route.height > 8388608) {
    throw new Error('Select an output with even dimensions within the 4K export budget.');
  }
  if (!Number.isFinite(start) || start < 0 || !Number.isFinite(duration) || duration <= 0 ||
      !Number.isInteger(fps) || fps < 1 || fps > 60 || count < 1 || count > 216000 || start + duration > 31_536_000) {
    throw new Error('Enter a valid start, duration and whole-number frame rate (1–60).');
  }
  return { outputID: route.id, width: route.width, height: route.height, start, duration: count / fps, fps, count };
}

export async function exportMP4({ executable, project, state, settings, destination, worker, signal, progress }) {
  const scratch = await mkdtemp(join(dirname(destination), '.aperturecue-export-'));
  const video = join(scratch, 'video.mp4'), audio = join(scratch, 'audio.f32'), finished = join(scratch, 'show.mp4');
  let encoder, file, sequences, soundtrack;
  const cancel = () => { sequences?.close(signal.reason); worker.destroy(); };
  signal.addEventListener('abort', cancel, { once: true });
  try {
    signal.throwIfAborted();
    soundtrack = new Soundtrack(project, scratch, signal);
    sequences = new FrameSession(executable, project, settings.start + settings.duration);
    progress({ phase: 'Preparing export', completed: 0, count: settings.count });
    const model = state.liveOBJ?.scene;
    const objMediaID = model && (!model.outputID || model.outputID === settings.outputID) ? model.mediaID : undefined;
    const sampleAt = frame => Math.round(frame * sampleRate / settings.fps);
    const spans = await sequences.audioSpans({ start: settings.start, sampleRate, sampleCount: sampleAt(settings.count),
      outputID: settings.outputID, objMediaID });
    let spanIndex = 0;
    await bounded(worker.configure(state, settings), 'The export renderer did not initialize.');
    file = await open(audio, 'wx');
    encoder = ffmpeg(['-f', 'rawvideo', '-pixel_format', 'rgba', '-video_size', `${settings.width}x${settings.height}`,
      '-framerate', String(settings.fps), '-i', 'pipe:0', '-an', '-vf', 'vflip', '-c:v', 'libx264', '-preset', 'fast',
      '-pix_fmt', 'yuv420p', video], { signal, pipe: true });
    for (let frame = 0; frame < settings.count; frame++) {
      signal.throwIfAborted();
      const time = settings.start + frame / settings.fps;
      const layers = state.animated ? await sequences.frame(time) : state.layers;
      const pixels = await bounded(worker.frame({ layers, time }), `The export renderer timed out on frame ${frame + 1}.`);
      if (pixels.byteLength !== settings.width * settings.height * 4) throw new Error('The renderer returned an incomplete frame.');
      const write = new Promise((resolve, reject) => encoder.child.stdin.write(Buffer.from(pixels), error => error ? reject(error) : resolve()));
      await bounded(write, `FFmpeg stopped accepting video at frame ${frame + 1}.`);
      const end = sampleAt(frame + 1);
      for (let start = sampleAt(frame); start < end;) {
        if (spans[spanIndex + 1]?.startSample === start) spanIndex++;
        const next = Math.min(end, spans[spanIndex + 1]?.startSample ?? end);
        const pcm = await soundtrack.frame(spans[spanIndex].sourceIDs, start, next, settings.start);
        let written = 0;
        while (written < pcm.length) {
          const { bytesWritten } = await file.write(pcm, written, pcm.length - written);
          if (!bytesWritten) throw new Error('Could not write the export soundtrack.');
          written += bytesWritten;
        }
        start = next;
      }
      progress({ phase: 'Rendering frames and mixing sound', completed: frame + 1, count: settings.count });
    }
    encoder.child.stdin.end();
    await bounded(encoder.done, 'FFmpeg did not finish encoding the video.');
    await file.close(); file = undefined;
    progress({ phase: 'Finalizing MP4', completed: settings.count, count: settings.count });
    await ffmpeg(['-i', video, '-f', 'f32le', '-ar', String(sampleRate), '-ac', '2', '-i', audio,
      '-c:v', 'copy', '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', finished], { signal }).done;
    signal.throwIfAborted();
    await rename(finished, destination);
    return { duration: settings.duration, frames: settings.count };
  } catch (error) {
    encoder?.child.stdin.destroy();
    if (encoder && encoder.child.exitCode === null) encoder.child.kill('SIGKILL');
    await encoder?.done.catch(() => {});
    throw signal.aborted ? signal.reason : error;
  } finally {
    signal.removeEventListener('abort', cancel);
    sequences?.close();
    worker.destroy();
    soundtrack?.close();
    await file?.close();
    await rm(scratch, { recursive: true, force: true, maxRetries: 4, retryDelay: 100 });
  }
}
