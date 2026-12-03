import { open, realpath, lstat } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { extname, join } from 'node:path';

const types = new Map(Object.entries({
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.bmp': 'image/bmp', '.webp': 'image/webp',
  '.tif': 'image/tiff', '.tiff': 'image/tiff', '.gif': 'image/gif',
  '.mp4': 'video/mp4', '.m4v': 'video/mp4', '.mov': 'video/quicktime', '.webm': 'video/webm',
  '.wav': 'audio/wav', '.mp3': 'audio/mpeg', '.flac': 'audio/flac', '.ogg': 'audio/ogg', '.m4a': 'audio/mp4',
  '.acdmx': 'application/octet-stream', '.ild': 'application/octet-stream'
}));

export function byteRange(value, size) {
  if (value === null) return { start: 0, end: size - 1, partial: false };
  const match = /^bytes=(\d*)-(\d*)$/.exec(value);
  if (!match || (!match[1] && !match[2]) || size < 1) return null;
  if (!match[1]) {
    const suffix = Number(match[2]);
    if (!Number.isSafeInteger(suffix) || suffix < 1) return null;
    return { start: Math.max(0, size - suffix), end: size - 1, partial: true };
  }
  const start = Number(match[1]);
  const end = match[2] ? Math.min(Number(match[2]), size - 1) : size - 1;
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start > end || start >= size) return null;
  return { start, end, partial: true };
}

function streamFile(handle, start, end) {
  let offset = start;
  const close = () => handle.close().catch(() => {});
  return new ReadableStream({
    async pull(controller) {
      try {
        const buffer = new Uint8Array(Math.min(32 * 1024, end - offset + 1));
        const { bytesRead } = await handle.read(buffer, 0, buffer.length, offset);
        if (!bytesRead) throw new Error('The local file changed during playback.');
        controller.enqueue(buffer.subarray(0, bytesRead));
        offset += bytesRead;
        if (offset > end) {
          controller.close();
          await close();
        }
      } catch (error) {
        await close();
        controller.error(error);
      }
    },
    cancel: close
  });
}

export class MediaRegistry {
  #active = new Map();
  #tokens = new Map();
  #scope = new Set();

  begin() { this.#scope.clear(); }

  finish() {
    for (const [key, entry] of this.#active) {
      if (this.#scope.has(key)) continue;
      this.#active.delete(key);
      this.#tokens.delete(entry.token);
    }
  }

  register(path, frames) {
    const key = JSON.stringify([path, frames ?? null]);
    this.#scope.add(key);
    let entry = this.#active.get(key);
    if (!entry) {
      entry = { token: randomUUID(), path, frames: frames ? new Set(frames) : null };
      this.#active.set(key, entry);
      this.#tokens.set(entry.token, entry);
    }
    return `apcue://desktop/media/${entry.token}`;
  }

  async serve(request, pathname) {
    const segments = pathname.split('/');
    if (segments.length < 3 || segments.length > 4) return new Response(null, { status: 404 });
    const entry = this.#tokens.get(segments[2]);
    if (!entry) return new Response(null, { status: 404 });
    if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 405 });
    let path = entry.path;
    let handle;
    try {
      if (entry.frames) {
        const leaf = decodeURIComponent(segments[3] ?? '');
        if (!entry.frames.has(leaf) || /[/\\:\0]/.test(leaf) || leaf === '.' || leaf === '..') return new Response(null, { status: 404 });
        path = join(await realpath(path), leaf);
        if (!(await lstat(path)).isFile()) return new Response(null, { status: 404 });
      } else if (segments.length !== 3) return new Response(null, { status: 404 });
      const type = types.get(extname(path).toLowerCase());
      if (!type) return new Response(null, { status: 415 });
      path = await realpath(path);
      if (!(await lstat(path)).isFile()) return new Response(null, { status: 404 });
      handle = await open(path, 'r');
      const stats = await handle.stat();
      if (!stats.isFile()) return new Response(null, { status: 404 });
      const range = byteRange(request.headers.get('Range'), stats.size);
      if (!range) return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${stats.size}` } });
      const headers = {
        'Content-Type': type,
        'X-Content-Type-Options': 'nosniff',
        'Accept-Ranges': 'bytes',
        'Cache-Control': 'no-store',
        'Content-Length': String(range.end - range.start + 1)
      };
      if (range.partial) headers['Content-Range'] = `bytes ${range.start}-${range.end}/${stats.size}`;
      const status = range.partial ? 206 : 200;
      if (request.method === 'HEAD' || stats.size === 0) return new Response(null, { status, headers });
      const stream = streamFile(handle, range.start, range.end);
      handle = undefined; // The stream owns the descriptor until close or cancellation.
      return new Response(stream, { status, headers });
    } catch {
      return new Response(null, { status: 404 });
    } finally {
      if (handle) await handle.close().catch(() => {});
    }
  }
}
