import assert from 'node:assert/strict'
import { createSocket } from 'node:dgram'
import { once } from 'node:events'
import { test } from 'node:test'
import { press } from './fixture.mjs'
import { action } from './org.aperturecue.osc.sdPlugin/settings.mjs'
import { keyEvent } from './org.aperturecue.osc.sdPlugin/plugin.mjs'

test('matches button event, OSC padding, signed value and settings bounds', () => {
  const value = (settings, event = 'keyDown') => keyEvent({event, action, context:'button', payload:{settings}})
  assert.equal(value({address:'/rq/play'}).datagram.toString('hex'), '2f72712f706c6179000000002c000000')
  assert.equal(value({address:'/rq', argument:-2}).datagram.toString('hex'), '2f7271002c690000fffffffe')
  assert.equal(value({address:'/rq', port:0}).datagram, undefined)
  assert.equal(value({address:'/invalid/*'}).datagram, undefined)
  assert.equal(value({address:'/rq', argument:2147483648}).datagram, undefined)
  assert.equal(value({address:'/rq'}, 'keyUp'), null)
})

test('a separate plugin process registers over WebSocket and sends loopback UDP on keyDown', {timeout:5000}, async t => {
  const udp = createSocket('udp4')
  t.after(() => udp.close())
  udp.bind(0, '127.0.0.1')
  await once(udp, 'listening')
  const received = once(udp, 'message')
  await press({address:'/aperturecue/blackout', port:udp.address().port, argument:1})
  const [datagram, peer] = await received
  assert.equal(peer.address, '127.0.0.1')
  assert.equal(datagram.toString('hex'), '2f61706572747572656375652f626c61636b6f75740000002c69000000000001')
})
