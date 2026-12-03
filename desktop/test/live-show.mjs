import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';

const run = promisify(execFile);
const id = () => randomUUID().toUpperCase();
const box = (x, y, w, h) => [{ x, y }, { x: x + w, y }, { x: x + w, y: y + h }, { x, y: y + h }];
const mask = (name, points, feather) => ({ id: id(), name, enabled: true, points,
  settings: { space: 'outputCanvas', inverted: false, feather } });

async function makeClip(destination, color, pitch) {
  const ffmpeg = process.env.APERTURECUE_FFMPEG || 'ffmpeg';
  await run(ffmpeg, ['-v', 'error', '-nostdin', '-f', 'lavfi', '-i', `color=c=${color}:s=1280x720:r=24`,
    '-f', 'lavfi', '-i', 'testsrc2=s=160x96:r=24',
    '-f', 'lavfi', '-i', `sine=frequency=${pitch}:sample_rate=48000`,
    '-filter_complex', '[0:v][1:v]overlay=40:40[video]', '-map', '[video]', '-map', '2:a', '-t', '4',
    '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-threads', '2',
    '-c:a', 'aac', '-ac', '2', '-movflags', '+faststart', destination], { timeout: 30_000, windowsHide: true });
}

export async function verifyLiveShow({ directory, call, openProject, send, js, until, rgb, memoryKB }, seconds) {
  assert.ok(Number.isInteger(seconds) && seconds >= 20 && seconds <= 3600, 'Invalid live show soak duration');
  const file = join(directory, 'Original 1080p live show.aperturecue.json');
  const clips = [join(directory, 'Pattern red.mp4'), join(directory, 'Pattern blue.mp4')];
  await makeClip(clips[0], 'red', 330);
  await makeClip(clips[1], 'blue', 660);
  let project = (await call({ action: 'new' })).project;
  for (const path of clips) project = (await call({ action: 'importMontageAsset', project, path })).project;
  for (const asset of project.assets) asset.volume = 0;
  const output = project.outputs[0];
  Object.assign(output, { width: 1920, height: 1080 });
  const base = project.surfaces[0];
  Object.assign(base, { output: box(0, 0, 1, 1), generator: 'solid', color: [0, 1, 0] });
  project.surfaces.push(
    { ...base, id: id(), name: 'Red movie', color: [1, 1, 1], mediaID: project.assets[0].id, output: box(0, 0, 0.45, 1),
      masks: [mask('Soft edge', box(0.03, 0.05, 0.38, 0.9), 0.025)] },
    { ...base, id: id(), name: 'Blue movie', color: [1, 1, 1], mediaID: project.assets[1].id, output: box(0.55, 0, 0.45, 1) });
  project.globalMasks = [mask('Output border', box(0.02, 0.02, 0.96, 0.96), 0)];
  const obj = join(directory, 'Original live triangle.obj');
  await writeFile(obj, 'v -0.4 -0.3 0\nv 0.4 -0.3 0\nv 0 0.4 0\nf 1 2 3\n');
  project = (await call({ action: 'importOBJ', project, path: obj, outputID: output.id })).project;
  project = (await call({ action: 'configureOBJ', project, outputID: output.id, camera: {
    ...project.liveOBJScene.camera, position: { x: 0, y: 0, z: 2.8 }, target: { x: 0, y: 0, z: 0 }, near: 0.1, far: 15
  }, lighting: { enabled: true, ambient: 0.55, diffuse: 0.4, direction: { x: 0, y: 0, z: 1 } } })).project;
  const scene = id();
  project.cues = [{ id: scene, name: 'Dim movies', duration: 1, curve: 'linear', scope: 'full', bindings: [],
    surfaces: project.surfaces.map((surface, index) => index === 0 ? surface : { ...surface, opacity: 0.5 }) }];
  project.timelineSettings = { duration: 4, loopEnabled: true, loopStart: 0, loopEnd: 4, stopAtEnd: true,
    markers: [{ id: id(), name: 'Fade movies', action: 'cue', cueID: scene, time: 1 }] };
  await call({ action: 'save', project, path: file });
  await js(`(async () => {
    const { ProjectRenderer } = await import('/renderer.mjs');
    const draw = ProjectRenderer.prototype.draw, upload = ProjectRenderer.prototype.upload;
    const videos = new Map(), samples = { draws: 0, fades: 0, wraps: 0, longestGap: 0, lastDraw: 0, time: 0 };
    let started = false;
    window.measureLiveShow = enable => {
      started = enable;
      if (!enable) { ProjectRenderer.prototype.draw = draw; ProjectRenderer.prototype.upload = upload; }
    };
    window.liveShowStats = () => ({ ...samples, videos: [...videos.values()].map(({ video, uploads, timingError }) => {
      const { totalVideoFrames, droppedVideoFrames } = video.getVideoPlaybackQuality();
      return { uploads, totalVideoFrames, droppedVideoFrames, timingError, paused: video.paused,
        seeking: video.seeking, readyState: video.readyState, time: video.currentTime, error: video.error?.message };
    }), error: document.querySelector('#status.error')?.textContent });
    ProjectRenderer.prototype.draw = function (layers, ...rest) {
      draw.call(this, layers, ...rest);
      if (!started) return;
      const now = performance.now(), time = Number(document.getElementById('time').value);
      if (samples.lastDraw) samples.longestGap = Math.max(samples.longestGap, now - samples.lastDraw);
      if (samples.time > 3 && time < 0.9) samples.wraps++;
      samples.time = time;
      samples.lastDraw = now;
      samples.draws++;
      if (layers.some(layer => layer.opacity > 0.51 && layer.opacity < 0.95)) samples.fades++;
    };
    ProjectRenderer.prototype.upload = function (texture, media) {
      upload.call(this, texture, media);
      if (!(media instanceof HTMLVideoElement)) return;
      if (!videos.has(media)) videos.set(media, { video: media, uploads: 0, timingError: 0 });
      if (!started) return;
      const stats = videos.get(media);
      const expected = Number(document.getElementById('time').value);
      const delta = Math.abs(media.currentTime - expected) % media.duration;
      // The range control is updated after media uploads and can still contain the previous loop position.
      stats.timingError = Math.max(stats.timingError, Math.min(delta, media.duration - delta));
      stats.uploads++;
    };
  })()`);
  send(await openProject(file));
  try {
    await until(async () => (await rgb(0.17, 0.35))[0] > 215 && (await rgb(0.85, 0.35))[2] > 215,
      'Both original movies must be visible at 1080p', 20_000);
    assert.deepEqual(await js("[document.getElementById('preview').width, document.getElementById('preview').height]"), [1920, 1080]);
    assert.deepEqual(await rgb(0.005, 0.25), [0, 0, 0]);
    const model = await rgb(0.5, 0.5);
    assert.ok(model[0] > 30 && model[2] > 30, `The live model did not cover the green background: ${model}`);
    await js("window.measureLiveShow(true); document.getElementById('play').click()", true);
    const baseline = await js('window.liveShowStats()');
    const started = performance.now();
    let previous = baseline;
    const memory = [];
    for (let elapsed = 0; elapsed < seconds; elapsed += 5) {
      await delay(Math.min(5, seconds - elapsed) * 1000);
      const latest = await js('window.liveShowStats()');
      assert.ok(!latest.error, latest.error);
      assert.ok(latest.draws > previous.draws, `Composition stalled at ${elapsed}s`);
      assert.equal(latest.videos.length, 2, 'The two persistent video sources must remain resident');
      assert.ok(latest.videos.every((video, i) => !video.error && video.uploads > previous.videos[i].uploads &&
        video.totalVideoFrames > previous.videos[i].totalVideoFrames), `No fresh video texture at ${elapsed}s: ${JSON.stringify(latest)}`);
      previous = latest;
      memory.push(memoryKB());
      if ((elapsed + 5) % 300 === 0) console.log(`Live show progress ${elapsed + 5}/${seconds}s, ${latest.draws} compositions`);
    }
    assert.ok(previous.wraps >= Math.floor(seconds / 5) && previous.fades > 0, 'Scene transitions and repeats must continue');
    assert.ok(previous.longestGap < 2500, `Composition gap reached ${Math.round(previous.longestGap)}ms`);
    const memoryChange = (memory.at(-1) - memory[Math.min(3, memory.length - 2)]) / 1024;
    assert.ok(memoryChange < 256, `Live show working-set growth was ${memoryChange.toFixed(1)} MiB`);
    const videos = previous.videos.map((video, i) => ({ uploads: video.uploads,
      reportedFrames: video.totalVideoFrames - baseline.videos[i].totalVideoFrames,
      reportedDrops: video.droppedVideoFrames - baseline.videos[i].droppedVideoFrames,
      sourceClockPeakMs: Math.round(video.timingError * 1000) }));
    const elapsedSeconds = (performance.now() - started) / 1000;
    const metrics = { elapsedSeconds: Number(elapsedSeconds.toFixed(1)), draws: previous.draws,
      fades: previous.fades, wraps: previous.wraps, peakDrawGapMs: Math.round(previous.longestGap), videos,
      rssChangeMiB: Number(memoryChange.toFixed(1)), peakRssMiB: Number((Math.max(...memory) / 1024).toFixed(1)),
      reachedEightUploadsPerSecond: videos.every(video => video.uploads / elapsedSeconds >= 8) };
    console.log(`PASS ${process.platform}: ${seconds}s live 1920x1080 continuity ${JSON.stringify(metrics)}`);
  } finally {
    await js("window.measureLiveShow(false); if (document.getElementById('play').textContent === 'Pause') document.getElementById('play').click()");
  }
}
