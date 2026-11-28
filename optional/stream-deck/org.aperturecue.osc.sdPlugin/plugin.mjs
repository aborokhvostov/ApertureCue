import { createSocket } from 'node:dgram'
import { pathToFileURL } from 'node:url'
import { action, readSettings } from './settings.mjs'

function oscString(value) {
  const length = Buffer.byteLength(value)
  const output = Buffer.alloc(Math.ceil((length + 1) / 4) * 4)
  output.write(value, 'ascii')
  return output
}

export function keyEvent(message) {
  if (message?.event !== 'keyDown' || message.action !== action ||
      typeof message.context !== 'string' || !message.context || message.context.length > 512) return null
  const settings = readSettings(message.payload?.settings)
  if (!settings) return {context: message.context}
  const {address, port, argument} = settings
  const parts = [oscString(address), oscString(argument === null ? ',' : ',i')]
  if (argument !== null) {
    const integer = Buffer.alloc(4)
    integer.writeInt32BE(argument)
    parts.push(integer)
  }
  return {context: message.context, port, datagram: Buffer.concat(parts)}
}

export function run(args) {
  const flag = name => {
    const index = args.indexOf(name)
    return index < 0 ? undefined : args[index + 1]
  }
  const port = flag('-port')
  const uuid = flag('-pluginUUID')
  const event = flag('-registerEvent')
  if (!/^\d{1,5}$/.test(port ?? '') || Number(port) < 1 || Number(port) > 65535 ||
      !uuid || uuid.length > 512 || event !== 'registerPlugin') throw new Error('Start this plugin from Stream Deck')
  const ws = new WebSocket(`ws://127.0.0.1:${port}`)
  const udp = createSocket('udp4')
  let active = true
  const stop = () => {
    if (!active) return
    active = false
    udp.close()
  }
  const alert = context => {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({event:'showAlert', context}))
  }
  ws.addEventListener('open', () => ws.send(JSON.stringify({event, uuid})))
  ws.addEventListener('close', stop)
  ws.addEventListener('error', stop)
  udp.on('error', () => ws.close())
  ws.addEventListener('message', ({data}) => {
    if (!active || typeof data !== 'string' || data.length > 16384) return
    let payload
    try { payload = keyEvent(JSON.parse(data)) } catch { return }
    if (!payload) return
    const {context, datagram, port} = payload
    if (!datagram) { alert(context); return }
    udp.send(datagram, port, '127.0.0.1', error => { if (error) alert(context) })
  })
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) run(process.argv.slice(2))
