const encodedLimit = 32 * 1024 * 1024;
const decodedLimit = 128 * 1024 * 1024;

export class MontageAudio {
  constructor(read, report) {
    this.read = read;
    this.report = report;
    this.cache = new Map();
    this.nodes = new Map();
    this.decoding = false;
  }

  resume() {
    this.context ??= new AudioContext();
    this.context.resume().catch(error => this.report(error.message));
  }

  cached(asset) {
    const entry = this.cache.get(asset.url);
    if (entry) {
      this.cache.delete(asset.url);
      this.cache.set(asset.url, entry);
      return entry.buffer;
    }
    if (this.decoding) return null;
    const pending = {};
    this.decoding = true;
    this.cache.set(asset.url, pending);
    this.decoder ??= new OfflineAudioContext(2, 1, 48000);
    this.read(asset.url, encodedLimit).then(bytes => this.decoder.decodeAudioData(bytes)).then(buffer => {
      if (this.cache.get(asset.url) !== pending) return;
      pending.bytes = buffer.length * buffer.numberOfChannels * 4;
      if (pending.bytes > decodedLimit) throw new Error('decoded audio exceeds the 128 MiB budget');
      pending.buffer = buffer;
      let total = [...this.cache.values()].reduce((sum, item) => sum + (item.buffer ? item.bytes : 0), 0);
      for (const [key, item] of this.cache) {
        if (total <= decodedLimit && this.cache.size <= 24) break;
        if (item === pending || [...this.nodes.values()].some(node => node.url === key)) continue;
        total -= item.buffer ? item.bytes : 0;
        this.cache.delete(key);
      }
      if (total > decodedLimit) {
        delete pending.buffer;
        throw new Error('active audio clips exceed the 128 MiB buffer budget');
      }
    }).catch(error => {
      if (this.cache.get(asset.url) === pending) this.report(`Could not load ${asset.name}: ${error.message}`);
    }).finally(() => { this.decoding = false; });
    return null;
  }

  stop(id, node) {
    node.voice.stop();
    node.voice.disconnect();
    node.gain.disconnect();
    this.nodes.delete(id);
  }

  clear() {
    for (const [id, node] of this.nodes) this.stop(id, node);
    this.cache.clear();
  }

  update(legs, running) {
    const context = this.context;
    const active = new Set();
    for (const { clip, at, audioEnd, cycle, weight } of legs) {
      if (!clip.asset.url) continue;
      const buffer = this.cached(clip.asset);
      if (!buffer || !running || context?.state !== 'running' || weight <= 0) continue;
      const remaining = Math.min(buffer.duration, audioEnd) - at;
      if (remaining <= 0) continue;
      const now = context.currentTime, level = clip.asset.volume * weight;
      let node = this.nodes.get(clip.id);
      const expected = node ? node.at + (now - node.started) * node.rate : NaN;
      if (node && (node.url !== clip.asset.url || node.cycle !== cycle || node.rate !== clip.rate ||
          Math.abs(expected - at) > 0.09 || node.end !== audioEnd)) {
        this.stop(clip.id, node);
        node = null;
      }
      if (!node) {
        const voice = context.createBufferSource(), gain = context.createGain();
        voice.buffer = buffer;
        voice.playbackRate.value = clip.rate;
        gain.gain.value = level;
        voice.connect(gain).connect(context.destination);
        voice.start(now, at, remaining);
        node = { voice, gain, url: clip.asset.url, cycle, at, started: now, rate: clip.rate, end: audioEnd };
        this.nodes.set(clip.id, node);
      } else {
        node.gain.gain.setTargetAtTime(level, now, 0.004);
      }
      active.add(clip.id);
    }
    for (const [id, node] of this.nodes) if (!active.has(id)) this.stop(id, node);
  }
}
