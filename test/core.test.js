import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import test from 'node:test'
import { frames, toSVG } from '../lib/animation.js'
import { CallFlow } from '../lib/call-flow.js'
import { findTool } from '../lib/checks.js'
import { Fader } from '../lib/fader.js'
import { StreamMuter } from '../lib/muter.js'
import { TrackParser } from '../lib/phone-link.js'
import { Service } from '../lib/service.js'
import { PhoneNotConnected, Switcher } from '../lib/switcher.js'

function makeSwitcher({ ready = true, failSilence = false } = {}) {
  const events = []
  const log = (name) => async (arg) => { events.push(arg ? `${name} ${arg}` : name) }
  const switcher = new Switcher({
    silence: failSilence ? async () => { throw new Error('no audio') } : log('silence'),
    pause: log('pause'), fadeOut: log('out'), fadeIn: log('in'), isPhoneReady: () => ready,
  })
  return { switcher, events }
}

test('the old source is silenced and paused before the new one fades in', async () => {
  const { switcher, events } = makeSwitcher()
  await switcher.select('phone')
  await switcher.select('computer')
  assert.deepEqual(events, ['out', 'silence computer', 'pause computer', 'in', 'out', 'silence phone', 'pause phone', 'in'])
})

test('the phone is refused when it is not connected', async () => {
  const { switcher, events } = makeSwitcher({ ready: false })
  await assert.rejects(switcher.select('phone'), PhoneNotConnected)
  assert.deepEqual(events, [])
})

test('a failed mute keeps the current source and restores the volume', async () => {
  const { switcher, events } = makeSwitcher({ failSilence: true })
  await assert.rejects(switcher.select('phone'), /no audio/)
  assert.equal(switcher.current, 'computer')
  assert.equal(switcher.switching, false)
  assert.deepEqual(events, ['out', 'in'])
})

test('overlapping switches are ignored', async () => {
  const { switcher, events } = makeSwitcher()
  await Promise.all([switcher.select('phone'), switcher.select('phone')])
  assert.equal(events.filter((event) => event === 'out').length, 1)
})

class FakeAudio extends EventEmitter {
  streams = [
    { id: 1, pid: 10, app: 'browser', muted: false },
    { id: 2, pid: 11, app: 'scrcpy', muted: false },
    { id: 3, pid: 12, app: 'game', muted: true },
  ]
  microphone = []
  notices = []
  async listStreams() { return this.streams.map((stream) => ({ ...stream })) }
  async setMuted(id, muted) { this.streams.find((stream) => stream.id === id).muted = muted }
  async microphoneUsers() { return this.microphone }
  notify(text) { this.notices.push(text) }
  showState() {}
  isCallStream() { return false }
  showCall() {}
  showInCall() {}
  hideCall() {}
  async getVolume() { return {} }
  async setVolume() {}
  async pauseMedia() {}
  get muted() { return this.streams.filter((stream) => stream.muted).map((stream) => stream.app) }
}
const isPhone = (stream) => stream.app === 'scrcpy'

test('mutes one side, catches new streams and leaves user mutes alone', async () => {
  const audio = new FakeAudio()
  const muter = new StreamMuter(audio, isPhone)
  await muter.silence('phone')
  assert.deepEqual(audio.muted, ['scrcpy', 'game'])
  await muter.silence('computer')
  assert.deepEqual(audio.muted, ['browser', 'game'])
  audio.streams.push({ id: 4, pid: 13, app: 'meeting', muted: false })
  await muter.refresh()
  assert.deepEqual(audio.muted, ['browser', 'game', 'meeting'])
  await muter.release()
  assert.deepEqual(audio.muted, ['game'])
})

test('an app that closed while muted is unmuted when it comes back, even after a restart', async () => {
  const audio = new FakeAudio()
  let saved = []
  const first = new StreamMuter(audio, isPhone, new Set(), (apps) => { saved = [...apps] })
  await first.silence('computer')
  audio.streams = []
  const second = new StreamMuter(audio, isPhone, new Set(saved))
  audio.streams = [{ id: 9, pid: 20, app: 'browser', muted: true }]
  await second.silence('phone')
  assert.deepEqual(audio.muted, [])
})

test('a live microphone needs a second press', async () => {
  const audio = new FakeAudio()
  audio.microphone = ['meeting']
  const service = new Service({ audio, adb: 'adb', scrcpy: 'scrcpy' })
  assert.match(await service.select('phone'), /not connected/)
  service.phone.state = 'streaming'
  service.phone.pause = async () => {}
  assert.match(await service.select('phone'), /microphone is live in meeting/)
  assert.equal(service.status.source, 'computer')
  assert.equal(await service.select('phone'), null)
  assert.equal(service.status.source, 'phone')
})

test('phone mode takes calls here and pauses music', () => {
  const flow = new CallFlow()
  assert.deepEqual(flow.select('phone'), ['connect'])
  assert.deepEqual(flow.linked(), [])
  assert.deepEqual(flow.ringing(true), ['showPrompt', 'prepare'])
  assert.deepEqual([...flow.ringing(false), ...flow.active(true)], ['hidePrompt', 'moveHere'])
  assert.deepEqual(flow.audio(true), ['showInCall', 'pausePhoneMusic'])
  assert.deepEqual(flow.audio(false), ['hidePrompt'])
  assert.deepEqual(flow.active(false), ['keepMusicPaused'])
  assert.deepEqual(flow.select('computer'), ['hidePrompt', 'disconnect'])
})

test('computer mode leaves calls on the phone', () => {
  const flow = new CallFlow()
  assert.deepEqual(flow.ringing(true), [])
  assert.deepEqual(flow.active(true), [])
})

test('a call already in progress moves here, unless it was left on the phone', () => {
  const flow = new CallFlow()
  flow.select('phone')
  flow.active(true)
  assert.deepEqual(flow.linked(), ['moveHere'])
  flow.leaveOnPhone()
  assert.deepEqual(flow.moveHereIfNeeded(), [])
  assert.deepEqual(flow.takeHere(), ['moveHere'])
})

test('the fader ends at the original volume', async () => {
  const levels = []
  const fader = new Fader({ getVolume: async () => 'v', setVolume: async (_, factor) => { levels.push(factor) } })
  await fader.out()
  assert.equal(levels.at(-1), 0)
  await fader.in()
  assert.equal(levels.at(-1), 1)
})

test('parses split and back-to-back device frames', () => {
  const frame = (text) => Buffer.from(text.length.toString(16).padStart(4, '0') + text)
  const data = Buffer.concat([frame('ABC\tdevice\n'), frame('')])
  const parser = new TrackParser()
  assert.deepEqual(parser.push(data.subarray(0, 6)), [])
  assert.deepEqual(parser.push(data.subarray(6)), [[{ serial: 'ABC', state: 'device' }], []])
})

test('finds tools on Windows and Linux', () => {
  const windows = { Path: 'C:\\Tools;relative', LOCALAPPDATA: 'C:\\Local' }
  assert.equal(findTool('scrcpy', windows, (p) => p === 'C:\\Tools\\scrcpy.exe', 'win32'), 'C:\\Tools\\scrcpy.exe')
  assert.equal(findTool('adb', windows, (p) => /^C:\\Tools\\(adb|scrcpy)\.exe$/.test(p), 'win32'), 'C:\\Tools\\adb.exe')
  assert.equal(findTool('adb', { HOME: '/h', PATH: '' }, (p) => p === '/h/Android/Sdk/platform-tools/adb', 'linux'), '/h/Android/Sdk/platform-tools/adb')
})

test('animation frames line up', () => {
  for (const frame of frames) {
    assert.equal(frame.length, frames[0].length)
    for (const line of frame) assert.equal([...line].length, 80)
  }
  assert.match(toSVG(), /^<svg /)
})
