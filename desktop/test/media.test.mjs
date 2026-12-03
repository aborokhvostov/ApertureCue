import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { byteRange, MediaRegistry } from '../src/media.mjs';

test('ordinary, open-ended and suffix ranges', () => {
  assert.deepEqual(byteRange(null, 10), { start: 0, end: 9, partial: false });
  assert.deepEqual(byteRange('bytes=2-4', 10), { start: 2, end: 4, partial: true });
  assert.deepEqual(byteRange('bytes=5-', 10), { start: 5, end: 9, partial: true });
  assert.deepEqual(byteRange('bytes=-2', 10), { start: 8, end: 9, partial: true });
  for (const value of ['bytes=10-', 'bytes=-0', 'bytes=3-1', 'bytes=,', 'bytes=2-3,5-6']) assert.equal(byteRange(value, 10), null);
});

test('asset URL streams data and retires with the document', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'ac-media-'));
  try {
    const file = join(dir, 'Тест.png');
    await writeFile(file, Buffer.from('0123456789'));
    const registry = new MediaRegistry();
    registry.begin();
    const link = registry.register(file);
    registry.finish();
    const path = new URL(link).pathname;
    const result = await registry.serve(new Request('https://fixture.invalid/', { headers: { Range: 'bytes=2-4' } }), path);
    assert.equal(result.status, 206);
    assert.equal(result.headers.get('content-range'), 'bytes 2-4/10');
    assert.equal(await result.text(), '234');
    const large = Buffer.alloc(150_000);
    for (let i = 0; i < large.length; i++) large[i] = i % 251;
    await writeFile(file, large);
    const multiChunk = await registry.serve(new Request('https://fixture.invalid/', { headers: { Range: 'bytes=18000-139999' } }), path);
    assert.equal(multiChunk.status, 206);
    assert.deepEqual(Buffer.from(await multiChunk.arrayBuffer()), large.subarray(18000, 140000));
    registry.begin(); registry.finish();
    assert.equal((await registry.serve(new Request('https://fixture.invalid/'), path)).status, 404);
  } finally { await rm(dir, { recursive: true, force: true }); }
});
