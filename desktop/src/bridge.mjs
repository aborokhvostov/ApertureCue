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
