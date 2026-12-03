import { spawn } from 'node:child_process';

const limit = 64 * 1024 * 1024;

export function coreCall(executable, request) {
  return new Promise((resolve, reject) => {
    const input = JSON.stringify(request);
    if (Buffer.byteLength(input) > 32 * 1024 * 1024) {
      reject(new Error('Project data exceeds the desktop bridge limit.'));
      return;
    }
    const child = spawn(executable, [], { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'] });
    const output = [];
    let bytes = 0;
    let failure = '';
    const timer = setTimeout(() => {
      child.kill();
      reject(new Error('The project engine did not respond.'));
    }, 20_000);
    child.stdout.on('data', chunk => {
      bytes += chunk.length;
      if (bytes > limit) {
        child.kill();
        reject(new Error('The project engine returned too much data.'));
      } else output.push(chunk);
    });
    child.stderr.on('data', chunk => { if (failure.length < 8_192) failure += chunk.toString('utf8').slice(0, 8_192 - failure.length); });
    child.stdin.on('error', () => {});
    child.once('error', error => {
      clearTimeout(timer);
      reject(new Error(`Could not start the project engine: ${error.message}`));
    });
    child.once('close', code => {
      clearTimeout(timer);
      if (code !== 0) {
        reject(new Error(failure.trim() || `Project engine exited with code ${code}.`));
        return;
      }
      try { resolve(JSON.parse(Buffer.concat(output).toString('utf8'))); }
      catch { reject(new Error('The project engine returned an invalid response.')); }
    });
    child.stdin.end(input);
  });
}

export class FrameSession {
  constructor(executable, project, end = project.timelineSettings.duration + 0.000001) {
    const header = JSON.stringify({ project, end });
    if (Buffer.byteLength(header) > 32 * 1024 * 1024) throw new Error('Project data exceeds the desktop bridge limit.');
    this.child = spawn(executable, ['--frames'], { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'] });
    let chunks = [], bytes = 0, stderr = '';
    this.child.stderr.on('data', chunk => { if (stderr.length < 4096) stderr += chunk.toString().slice(0, 4096 - stderr.length); });
    this.child.stdin.on('error', error => this.close(error));
    this.child.on('error', error => this.close(error));
    this.child.on('close', code => this.close(new Error(stderr.trim() || `The timeline engine exited (${code}).`)));
    this.child.stdout.on('data', chunk => {
      const newline = chunk.indexOf(10);
      bytes += chunk.length;
      if (bytes > limit || (newline >= 0 && newline !== chunk.length - 1) || !this.waiting) {
        this.close(new Error('Invalid or oversized timeline response.'));
        return;
      }
      chunks.push(newline < 0 ? chunk : chunk.subarray(0, newline));
      if (newline < 0) return;
      const pending = this.waiting;
      this.waiting = null;
      clearTimeout(pending.timer);
      try {
        const reply = JSON.parse(Buffer.concat(chunks).toString());
        if (reply.error) pending.reject(new Error(reply.error));
        else pending.resolve(reply);
      } catch (error) { pending.reject(error); }
      chunks = []; bytes = 0;
    });
    this.child.stdin.write(`${header}\n`);
  }

  async frame(time) { return (await this.request({ time })).layers; }

  async audioSpans(audio) { return (await this.request({ audio })).audioSpans; }

  request(value) {
    if (this.closed) return Promise.reject(this.closed);
    if (this.waiting) return Promise.reject(new Error('A timeline frame is already in progress.'));
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => this.close(new Error('The timeline engine did not respond.')), 20_000);
      this.waiting = { resolve, reject, timer };
      this.child.stdin.write(`${JSON.stringify(value)}\n`);
    });
  }

  close(error = new Error('The timeline session was closed.')) {
    if (this.closed) return;
    this.closed = error;
    if (this.waiting) {
      clearTimeout(this.waiting.timer);
      this.waiting.reject(error);
      this.waiting = null;
    }
    this.child.kill();
  }
}
