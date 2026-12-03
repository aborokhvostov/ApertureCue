import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdtemp, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { promisify } from 'node:util';

const run = promisify(execFile);
const id = () => randomUUID().toUpperCase();

function tone(hz) {
  const frames = 96_000, wav = Buffer.alloc(44 + frames * 4);
  wav.write('RIFF'); wav.writeUInt32LE(wav.length - 8, 4); wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(2, 22);
  wav.writeUInt32LE(48_000, 24); wav.writeUInt32LE(192_000, 28); wav.writeUInt16LE(4, 32); wav.writeUInt16LE(16, 34);
  wav.write('data', 36); wav.writeUInt32LE(frames * 4, 40);
  for (let frame = 0; frame < frames; frame++) {
    const value = Math.round(6000 * Math.sin(2 * Math.PI * hz * frame / 48_000));
    wav.writeInt16LE(value, 44 + frame * 4);
    wav.writeInt16LE(value, 46 + frame * 4);
  }
  return wav;
}

function spectralAmplitude(data, hz, time, duration = 0.08) {
  const first = Math.round(time * 48_000), count = Math.round(duration * 48_000);
  let real = 0, imaginary = 0;
  for (let i = first; i < first + count; i++) {
    const angle = 2 * Math.PI * hz * i / 48_000, sample = data.readFloatLE(i * 8);
    real += sample * Math.cos(angle);
    imaginary += sample * Math.sin(angle);
  }
  return Math.hypot(real, imaginary) * 2 / count;
}

export async function verifyShowExport({ directory, call, openProject, send, js, until, rgb, startExport }) {
  const root = directory;
  let project = (await call({ action: 'new' })).project;
  const square = [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 1, y: 1 }, { x: 0, y: 1 }];
  const output = project.outputs[0];
  Object.assign(output, { width: 160, height: 96 });
  const picture = project.surfaces[0];
  Object.assign(picture, { output: square, generator: 'solid', color: [1, 0, 0] });
  for (const hz of [330, 660]) {
    const path = join(root, `Original ${hz}.wav`);
    await writeFile(path, tone(hz));
    project = (await call({ action: 'importMontageAsset', project, path })).project;
  }
  const audio = { ...project.surfaces[0], id: id(), name: 'Stereo tone', mediaID: project.assets[0].id, opacity: 0 };
  project.surfaces.push(audio);
  const scene = id(), marker = id();
  project.cues = [{ id: scene, name: 'Blue second scene', duration: 0.4, curve: 'linear', scope: 'full', bindings: [],
    surfaces: [{ ...project.surfaces[0], color: [0, 0, 1] }, { ...audio, mediaID: project.assets[1].id }] }];
  project.timelineSettings = { duration: 1.2, loopEnabled: false, loopStart: 0, loopEnd: 1.2, stopAtEnd: true,
    markers: [{ id: marker, name: 'Blue second scene', action: 'cue', cueID: scene, time: 0.5 }] };
  const projectFile = join(root, 'Original timed scenes.aperturecue.json');
  await call({ action: 'save', project, path: projectFile });
  send(await openProject(projectFile));
  const scrub = time => js(`(() => { const field = document.getElementById('time'); field.value = '${time}'; field.dispatchEvent(new Event('input')); })()`);
  const center = () => rgb(0.5, 0.5);
  await until(async () => (await center())[0] > 240, 'Timeline did not start on the base scene');
  await scrub(0.7);
  await until(async () => { const [r, , b] = await center(); return r > 120 && r < 137 && b > 120 && b < 137; }, 'Scene transition midpoint was incorrect');
  await scrub(1);
  await until(async () => (await center())[2] > 240, 'Scene did not reach its destination');
  await scrub(0.15);
  await until(async () => { const [r, , b] = await center(); return r > 240 && b < 10; }, 'Backward seek did not restore the base scene');
  await js("document.getElementById('open-timeline').click(); document.getElementById('scene-name').value = 'Captured from timeline editor'; document.getElementById('capture-scene').click()");
  await until(() => js("Array.from(document.getElementById('scene-choice').options).some(item => item.text === 'Captured from timeline editor')"), 'The timeline editor did not capture a scene');
  await js("document.getElementById('timeline-close').click()");
  console.log(`PASS ${process.platform}: scheduled scenes, transition pixels, backward seek and scene capture`);

  if (!process.env.APERTURECUE_TEST_EXPORT) return;
  const options = { outputID: output.id, start: 0, duration: 1.2, fps: 20 };
  const destination = join(root, 'Exported timed show.mp4');
  const exported = await startExport(destination, options, () => {}).done;
  assert.equal(exported.frames, 24);
  assert.equal(exported.duration, 1.2);
  const encoder = process.env.APERTURECUE_FFMPEG || 'ffmpeg';
  const decode = async args => (await run(encoder, ['-v', 'error', '-i', destination, ...args, 'pipe:1'], { encoding: 'buffer', maxBuffer: 2_000_000 })).stdout;
  const pictureBytes = await decode(['-map', '0:v:0', '-vf', 'scale=2:2', '-pix_fmt', 'rgb24', '-f', 'rawvideo']);
  assert.equal(pictureBytes.length, 24 * 12);
  assert.ok(pictureBytes[0] > 235 && pictureBytes[2] < 20);
  assert.ok(pictureBytes[14 * 12] > 100 && pictureBytes[14 * 12] < 155 && pictureBytes[14 * 12 + 2] > 100 && pictureBytes[14 * 12 + 2] < 155);
  assert.ok(pictureBytes[20 * 12 + 2] > 235 && pictureBytes[20 * 12] < 20);
  const pcm = await decode(['-map', '0:a:0', '-ar', '48000', '-ac', '2', '-f', 'f32le']);
  assert.ok(pcm.length / 8 >= 57_600 && pcm.length / 8 < 58_624);
  for (const [time, expected, absent] of [[0.56, 330, 660], [0.76, 660, 330]]) {
    assert.ok(spectralAmplitude(pcm, expected, time) > 0.13 && spectralAmplitude(pcm, absent, time) < 0.03,
      `The soundtrack did not switch with the scene around ${time}s`);
  }
  const centers = Array.from({ length: 31 }, (_, i) => 0.625 + i * 0.005);
  const switchTime = centers.find(time => spectralAmplitude(pcm, 660, time - 0.01, 0.02) > spectralAmplitude(pcm, 330, time - 0.01, 0.02));
  const offsetMs = Math.round((switchTime - 0.7) * 1000);
  assert.ok(Number.isFinite(offsetMs) && Math.abs(offsetMs) <= 30, `Decoded A/V cue offset was ${offsetMs}ms`);
  const before = await readFile(destination);
  const cancelled = startExport(destination, { ...options, duration: 8 }, state => { if (state.completed === 12) cancelled.cancel(); });
  await assert.rejects(cancelled.done, /cancelled/i);
  assert.deepEqual(await readFile(destination), before);
  assert.equal((await readdir(root)).some(name => name.startsWith('.aperturecue-export-')), false);
  console.log(`PASS ${process.platform}: offline H.264/AAC MP4, 24 frames, decoded A/V cue offset ${offsetMs}ms and atomic cancel`);

  const incoming = join(root, 'Original 660.wav'), moved = join(root, 'Original 660 held.wav');
  await rename(incoming, moved);
  let rendered = 0;
  try {
    const missing = startExport(destination, options, state => { rendered = Math.max(rendered, state.completed); });
    await assert.rejects(missing.done, /No such file|not found/i);
    assert.ok(rendered >= 12, 'The missing asset was not exercised during an active export');
    assert.deepEqual(await readFile(destination), before);
    assert.equal((await readdir(root)).some(name => name.startsWith('.aperturecue-export-')), false);
  } finally { await rename(moved, incoming); }
  console.log(`PASS ${process.platform}: missing incoming media after ${rendered} frames preserves the existing MP4`);

  const disk = process.env.APERTURECUE_TEST_EXPORT_DISK;
  if (disk) {
    const folder = await mkdtemp(join(disk, 'aperturecue-'));
    try {
      const existing = join(folder, 'Original previous result.mp4');
      await writeFile(existing, before);
      const exhausted = startExport(existing, { ...options, duration: 8 }, () => {});
      await assert.rejects(exhausted.done, /ENOSPC|no space left/i);
      assert.deepEqual(await readFile(existing), before);
      assert.deepEqual(await readdir(folder), ['Original previous result.mp4']);
    } finally { await rm(folder, { recursive: true, force: true }); }
    console.log(`PASS ${process.platform}: full filesystem cancels encoding, preserves the previous MP4 and removes staging`);
  }
}

export async function verifyMontageExport({ destination, outputID, startExport }) {
  const { frames } = await startExport(destination, { outputID, start: 0, duration: 1.2, fps: 20 }, () => {}).done;
  assert.equal(frames, 24);
  const encoder = process.env.APERTURECUE_FFMPEG || 'ffmpeg';
  const decode = async args => (await run(encoder, ['-v', 'error', '-i', destination, ...args, 'pipe:1'],
    { encoding: 'buffer', maxBuffer: 2_000_000 })).stdout;
  const picture = await decode(['-map', '0:v:0', '-vf', 'scale=2:4', '-pix_fmt', 'rgb24', '-f', 'rawvideo']);
  assert.equal(picture.length, 24 * 24);
  const pixel = frame => [...picture.subarray(frame * 24 + 6, frame * 24 + 9)];
  for (const [frame, color] of [[0, 0], [16, 2], [22, 1]]) {
    const channels = pixel(frame);
    assert.ok(channels[color] > 200 && channels.every((value, i) => i === color || value < 45),
      `Incorrect montage color at frame ${frame + 1}: ${channels}`);
  }
  const [red, green, blue] = pixel(12);
  assert.ok(red > 95 && red < 160 && blue > 95 && blue < 160 && green < 35, `Incorrect montage dissolve: ${pixel(12)}`);
  const pcm = await decode(['-map', '0:a:0', '-ar', '48000', '-ac', '2', '-f', 'f32le']);
  let peak = 0;
  for (let i = 0; i < pcm.length; i += 4) peak = Math.max(peak, Math.abs(pcm.readFloatLE(i)));
  assert.ok(peak > 0.12 && peak < 0.95, `Incorrect exported montage audio peak: ${peak}`);
  console.log(`PASS ${process.platform}: exported still/H.264 montage, dissolve, transparent gap and separate AAC audio`);
}
