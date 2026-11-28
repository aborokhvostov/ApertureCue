// Original local fixture. Only the injected key event stands in for Stream Deck.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import { createServer } from 'node:http'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { action, readSettings } from './org.aperturecue.osc.sdPlugin/settings.mjs'

function sendText(socket, object) {
  const body = Buffer.from(JSON.stringify(object))
  const header = body.length < 126 ? Buffer.from([0x81, body.length]) : Buffer.from([0x81, 126, body.length >> 8, body.length & 255])
  socket.write(Buffer.concat([header, body]))
}

async function readRegistration(socket) {
  let received = Buffer.alloc(0)
  for await (const chunk of socket.iterator({destroyOnReturn:false})) {
    received = Buffer.concat([received, chunk])
    if (received.length < 2) continue
    assert.equal(received[0], 0x81)
    assert.equal(received[1] & 0x80, 0x80)
    const length = received[1] & 0x7f
    assert.ok(length <= 125)
    if (received.length < 6 + length) continue
    const data = Buffer.from(received.subarray(6, 6 + length))
    for (let i = 0; i < length; i++) data[i] ^= received[2 + i % 4]
    return JSON.parse(data)
  }
  throw new Error('Fixture plugin closed before registration')
}

export async function press(settings) {
  assert.ok(readSettings(settings))
  const plugin = fileURLToPath(new URL('./org.aperturecue.osc.sdPlugin/plugin.mjs', import.meta.url))
  const server = createServer()
  let child, socket
  const timeout = AbortSignal.timeout(3500)
  const stopSocket = () => socket?.destroy()
  timeout.addEventListener('abort', stopSocket)
  try {
    server.listen(0, '127.0.0.1')
    await once(server, 'listening', {signal:timeout})
    const incoming = once(server, 'upgrade', {signal:timeout})
    child = spawn(process.execPath, [plugin, '-port', String(server.address().port), '-pluginUUID', 'fixture', '-registerEvent', 'registerPlugin'], {stdio:'inherit'})
    const [upgrade, client] = await incoming
    socket = client
    const key = upgrade.headers['sec-websocket-key']
    const accept = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64')
    socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ' + accept + '\r\n\r\n')
    assert.deepEqual(await readRegistration(socket), {event:'registerPlugin', uuid:'fixture'})
    sendText(socket, {event:'keyDown', action, context:'fixture-key', payload:{settings}})
    // WebSocket delivery and UDP dispatch finish on the child event loop.
    // Tests verify the UDP result at their receiving endpoint.
    await new Promise(resolve => setTimeout(resolve, 180))
  } finally {
    timeout.removeEventListener('abort', stopSocket)
    socket?.destroy()
    child?.kill()
    server.close()
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  assert.equal(process.argv.length, 3)
  await press({address:'/controller/toggle', port:process.argv[2]})
}
