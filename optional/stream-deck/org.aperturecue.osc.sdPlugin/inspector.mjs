import { readSettings } from './settings.mjs'

const form = document.querySelector('form')
const submit = document.querySelector('button')
const status = document.querySelector('[role=status]')

function load(settings) {
  form.elements.address.value = settings?.address ?? ''
  form.elements.port.value = settings?.port ?? 9000
  form.elements.argument.value = settings?.argument ?? ''
}

window.connectElgatoStreamDeckSocket = (port, uuid, registerEvent, _info, actionInfo) => {
  const original = JSON.parse(actionInfo)
  load(original.payload?.settings)
  const ws = new WebSocket(`ws://127.0.0.1:${Number(port)}`)
  const send = (event, payload) => ws.send(JSON.stringify({event, context:uuid, payload}))
  ws.addEventListener('open', () => {
    ws.send(JSON.stringify({event:registerEvent, uuid}))
    submit.disabled = false
  })
  ws.addEventListener('close', () => { submit.disabled = true })
  form.addEventListener('submit', ev => {
    ev.preventDefault()
    const settings = readSettings(Object.fromEntries(new FormData(form)))
    if (!settings) { status.textContent = 'Enter a concrete OSC address, a local port, and an optional integer.'; return }
    if (ws.readyState !== WebSocket.OPEN) return
    send('setSettings', settings)
    status.textContent = 'Key settings sent to Stream Deck.'
  })
}
