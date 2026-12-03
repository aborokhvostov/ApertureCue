import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';

export async function verifySpoutLive({ directory, call, openProject, send, js, until, rgb, current }) {
  const probe = process.env.APERTURECUE_TEST_SPOUT_PROBE;
  const senderName = `ApertureCue-${randomUUID().replaceAll('-', '')}`;
  const { project } = await call({ action: 'new' });
  const surface = project.surfaces[0];
  surface.output = [{ x: 0, y: 0 }, { x: 1, y: 0 }, { x: 1, y: 1 }, { x: 0, y: 1 }];
  surface.color = [1, 1, 1];
  const file = join(directory, 'Original Spout test.aperturecue.json');
  await call({ action: 'save', project, path: file });
  send(await openProject(file));

  let sender;
  function startSender() {
    sender = spawn(probe, ['send', senderName, 'warp'], { windowsHide: true, stdio: 'ignore' });
    return new Promise((resolve, reject) => { sender.once('spawn', resolve); sender.once('error', reject); });
  }
  async function stopSender() {
    if (!sender || sender.exitCode !== null || sender.signalCode !== null) return;
    const stopped = new Promise(resolve => sender.once('exit', resolve));
    sender.kill();
    await stopped;
  }
  async function verifyPixels() {
    const [top, bottom] = await Promise.all([rgb(0.5, 0.2), rgb(0.5, 0.8)]);
    return top[0] > 30 && top[0] < 95 && bottom[0] > top[0] + 70 &&
      Math.max(...top) - Math.min(...top) < 5 && Math.max(...bottom) - Math.min(...bottom) < 5;
  }

  try {
    await startSender();
    await until(() => js("!document.getElementById('open-spout').disabled"), 'The Spout control did not become available');
    await js(`(() => {
      document.getElementById('open-spout').click();
      document.getElementById('spout-sender').value = ${JSON.stringify(senderName)};
      document.getElementById('spout-form').requestSubmit();
    })()`);
    await until(() => current().spout?.sender === senderName, 'The named Spout receiver did not start', 12_000);
    await until(verifyPixels, 'The production editor did not draw the Spout pattern', 10_000);
    const asset = current().sources.find(source => source.sender === senderName);
    assert.equal(current().layers[0].assetID, asset.id);
    await stopSender();
    await until(async () => (await rgb(0.5, 0.8)).every(channel => channel === 0), 'The stale Spout picture did not turn black', 6000);
    await startSender();
    await until(verifyPixels, 'The production editor did not recover the named sender', 10_000);
    await js("document.getElementById('save').click()");
    await until(() => !current().dirty, 'The Spout binding did not save');
    const reopened = await openProject(file);
    send(reopened);
    assert.equal(reopened.sources.find(source => source.id === asset.id).sender, senderName);
    assert.equal(reopened.spout.sender, undefined);
    console.log('PASS win32: Spout texture through the WARP editor, stale blackout, sender recovery and saved binding');
  } finally {
    await js("aperture.request('stopSpout')");
    await stopSender();
  }
}
