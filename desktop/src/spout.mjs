import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdtemp, open, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { parseSpoutFrame, spoutHeaderSize as headerSize } from './spout-frame.mjs';

const mediaPrefix = '/spout/';
const recordLimit = headerSize + 1280 * 720 * 4;

export class SpoutFeed {
  async start(helper, name, options = []) {
    if (!/^[A-Za-z0-9_-]{1,48}$/.test(name)) throw new Error('Use 1–48 letters, digits, hyphens or underscores for the sender name.');
    await this.stop();
    const directory = await mkdtemp(join(tmpdir(), 'aperturecue-spout-'));
    const child = spawn(helper, ['receive', name, directory, ...options], { windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'] });
    const session = { child, directory, name, token: randomUUID(), errors: '', closed: false };
    session.exit = new Promise(resolve => child.once('close', () => { session.closed = true; resolve(); }));
    child.stderr.on('data', bytes => {
      if (session.errors.length < 1024) session.errors += bytes.toString().slice(0, 1024 - session.errors.length);
    });
    try {
      await new Promise((resolve, reject) => {
        child.once('spawn', resolve);
        child.once('error', reject);
      });
    } catch (error) {
      await session.exit;
      await rm(directory, { recursive: true, force: true });
      throw error;
    }
    this.session = session;
  }

  url(name) {
    return this.session?.name === name ? `apcue://desktop${mediaPrefix}${this.session.token}` : null;
  }

  async serve(request, path) {
    const session = this.session;
    if (!session || request.method !== 'GET' || path !== `${mediaPrefix}${session.token}`) return new Response(null, { status: 404 });
    if (session.closed) return new Response(session.errors.trim() || 'The Spout receiver stopped.', { status: 503 });
    let file;
    try {
      file = await open(join(session.directory, 'current.acframe'), 'r');
      const { size, mtimeMs } = await file.stat();
      if (size <= headerSize || size > recordLimit || Math.abs(Date.now() - mtimeMs) > 1000) return new Response(null, { status: 204 });
      const bytes = Buffer.alloc(size);
      let offset = 0;
      while (offset < size) {
        const { bytesRead } = await file.read(bytes, offset, size - offset, offset);
        if (!bytesRead) return new Response(null, { status: 204 });
        offset += bytesRead;
      }
      const frame = parseSpoutFrame(bytes);
      if (!frame || session !== this.session) return new Response(null, { status: 204 });
      const tag = `"${frame.key}"`;
      if (request.headers.get('if-none-match') === tag) return new Response(null, { status: 304 });
      return new Response(bytes, { headers: { 'Content-Type': 'application/octet-stream', 'ETag': tag, 'Cache-Control': 'no-store' } });
    } catch {
      return new Response(null, { status: 204 });
    } finally { await file?.close(); }
  }

  async stop() {
    const session = this.session;
    this.session = null;
    if (!session) return;
    if (!session.closed) session.child.kill('SIGKILL');
    await session.exit;
    await rm(session.directory, { recursive: true, force: true, maxRetries: 4, retryDelay: 100 });
  }
}
