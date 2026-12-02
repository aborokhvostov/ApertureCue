import { cp, mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const require = createRequire(import.meta.url);
const suffix = process.platform === 'win32' ? '.exe' : '';
if (!['win32', 'linux'].includes(process.platform) || !process.argv[2] || !process.argv[3]) {
  console.error('Usage on Windows or Linux: node scripts/package.mjs PATH_TO_SWIFT_BRIDGE NEW_OUTPUT_DIRECTORY');
  process.exit(2);
}
const bridge = resolve(process.argv[2]);
const output = resolve(process.argv[3]);
const executable = require('electron');
await mkdir(output); // Do not replace an existing package.
await cp(dirname(executable), output, { recursive: true });
await rename(join(output, basename(executable)), join(output, `ApertureCue${suffix}`));
const app = join(output, 'resources', 'app');
const platform = join(output, 'resources', 'bridge');
await mkdir(app, { recursive: true });
await mkdir(platform, { recursive: true });
await cp(join(root, 'src'), join(app, 'src'), { recursive: true });
await cp(join(root, 'test'), join(app, 'test'), { recursive: true });
const original = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
await writeFile(join(app, 'package.json'), JSON.stringify({ name: original.name, productName: 'ApertureCue',
  version: original.version, license: original.license, type: original.type, main: original.main }, null, 2));
await cp(bridge, join(platform, `ApertureCueBridge${suffix}`));
await cp(join(root, '..', 'LICENSE'), join(output, 'LICENSE-ApertureCue.txt'));
await cp(join(root, '..', 'THIRD_PARTY_NOTICES.md'), join(output, 'THIRD_PARTY_NOTICES.md'));
await cp(join(root, '..', 'docs', 'desktop-port.md'), join(output, 'START-HERE.md'));
console.log(output);
