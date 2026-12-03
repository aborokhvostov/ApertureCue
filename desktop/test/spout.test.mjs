import assert from 'node:assert/strict';
import { mkdtemp, rm, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { parseSpoutFrame } from '../src/spout-frame.mjs';
import { SpoutFeed } from '../src/spout.mjs';

function makeFrame() {
  const bytes = Buffer.alloc(48);
  bytes.write('ACFRAME1');
  bytes.fill(1, 8, 24);
  bytes.writeBigUInt64BE(1n, 24);
  bytes.writeUInt32BE(2, 32);
  bytes.writeUInt32BE(1, 36);
  bytes.set([15, 40, 210, 255, 200, 40, 15, 255], 40);
  return bytes;
}

test('Spout frames require a complete bounded BGRA record', () => {
  const valid = makeFrame();
  assert.deepEqual(parseSpoutFrame(valid)?.pixels, valid.subarray(40));
  assert.equal(parseSpoutFrame(valid.subarray(0, 47)), null);
  const invalid = Buffer.from(valid);
  invalid.writeUInt32BE(4096, 32);
  assert.equal(parseSpoutFrame(invalid), null);
  invalid.writeUInt32BE(2, 32);
  invalid.writeBigUInt64BE(0n, 24);
  assert.equal(parseSpoutFrame(invalid), null);
});

test('Spout token serves current frames, deduplicates them and expires stale input', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'aperturecue-test-spout-'));
  try {
    const path = join(directory, 'current.acframe'), bytes = makeFrame();
    await writeFile(path, bytes);
    const feed = new SpoutFeed();
    feed.session = { directory, token: 'local-token', name: 'test-sender', closed: false, errors: '' };
    const url = feed.url('test-sender');
    const response = await feed.serve(new Request(url), '/spout/local-token');
    assert.equal(response.status, 200);
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes);
    const tag = response.headers.get('ETag');
    assert.equal((await feed.serve(new Request(url, { headers: { 'If-None-Match': tag } }), '/spout/local-token')).status, 304);
    assert.equal((await feed.serve(new Request(url), '/spout/wrong-token')).status, 404);
    const stale = new Date(Date.now() - 5000);
    await utimes(path, stale, stale);
    assert.equal((await feed.serve(new Request(url), '/spout/local-token')).status, 204);
    feed.session.closed = true;
    assert.equal((await feed.serve(new Request(url), '/spout/local-token')).status, 503);
  } finally { await rm(directory, { recursive: true, force: true }); }
});
