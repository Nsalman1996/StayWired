import { spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { createInterface } from 'node:readline'
import { exec } from '../exec.js'

const env = { LC_ALL: 'C' }
const pactl = (...args) => exec('pactl', args, { env })
const list = async (kind) => JSON.parse((await pactl('-f', 'json', 'list', kind)) || '[]')
const appOf = (properties = {}) => properties['application.process.binary'] ?? properties['application.name'] ?? 'unknown'

/** PulseAudio, or PipeWire through its PulseAudio interface. */
export class LinuxAudio extends EventEmitter {
  scrcpyEnv = { SDL_AUDIODRIVER: 'pulseaudio', SDL_AUDIO_DRIVER: 'pulseaudio' }
  #events = null
  #closed = false
  #callPids = new Set()
  #prompt = null

  async start() {
    await pactl('info')
    this.#subscribe()
  }

  #subscribe() {
    this.#events = spawn('pactl', ['subscribe'], { stdio: ['ignore', 'pipe', 'ignore'], env: { ...process.env, ...env } })
    const unguard = this.#events.pid ? this.guardProcess(this.#events.pid) : () => {}
    this.#events.on('error', (error) => console.error(`pactl: ${error.message}`))
    this.#events.on('close', unguard)
    this.#events.on('close', () => setTimeout(() => { if (!this.#closed) { this.#subscribe(); this.emit('streams') } }, 1000))
    createInterface({ input: this.#events.stdout }).on('line', (line) => {
      if (/'(new|change)' on sink-input /.test(line)) this.emit('streams')
    })
  }

  async listStreams() {
    return (await list('sink-inputs')).map((input) => ({
      id: input.index,
      pid: Number(input.properties?.['application.process.id']) || null,
      app: appOf(input.properties),
      muted: input.mute,
    }))
  }

  async setMuted(id, muted) {
    // The stream may have ended since it was listed.
    await pactl('set-sink-input-mute', String(id), muted ? '1' : '0').catch(async (error) => {
      if ((await this.listStreams()).some((stream) => stream.id === id)) throw error
    })
  }

  async getVolume() {
    const name = (await pactl('get-default-sink')).trim()
    const sink = (await list('sinks')).find((candidate) => candidate.name === name)
    return sink ? { name, channels: Object.values(sink.volume).map((channel) => channel.value) } : null
  }

  async setVolume({ name, channels }, factor) {
    await pactl('set-sink-volume', name, ...channels.map((value) => String(Math.round(value * factor))))
  }

  async pauseMedia() {
    await exec('playerctl', ['--all-players', 'pause']).catch((error) => {
      // playerctl also fails when there is simply no player open.
      if (error.code === 'ENOENT') throw error
    })
  }

  isCallStream(stream) { return this.#callPids.has(stream.pid) }

  /** Sends the microphone to `onVoice` and plays the caller, both as 16 kHz mono 16-bit PCM. */
  openCallAudio(onVoice) {
    const format = ['--raw', '--format=s16le', '--rate=16000', '--channels=1', '--client-name=StayWired call']
    const options = { env: { ...process.env, ...env } }
    const player = spawn('pacat', ['--playback', '--latency-msec=60', ...format], { ...options, stdio: ['pipe', 'ignore', 'ignore'] })
    const recorder = spawn('pacat', ['--record', '--latency-msec=20', ...format], { ...options, stdio: ['ignore', 'pipe', 'ignore'] })
    const children = [player, recorder]
    for (const child of children) {
      child.on('error', (error) => console.error(`call audio: ${error.message}`))
      if (child.pid) this.#callPids.add(child.pid)
    }
    player.stdin.on('error', () => {})
    recorder.stdout.on('data', onVoice)
    return {
      play: (caller) => { if (player.stdin.writableLength < 8000) player.stdin.write(caller) },
      close: () => { for (const child of children) { child.kill(); this.#callPids.delete(child.pid) } },
    }
  }

  showCall(text) {
    this.#ask('Incoming phone call', text, { allow: 'Allow', reject: 'Reject' },
      'Incoming phone call. Run: staywired answer, or: staywired reject')
  }

  showInCall(text) {
    this.#ask('You are on a call', text, { hangup: 'End call', 'call-phone': 'Move to phone' }, 'You are on a call. To end it, run: staywired reject')
  }

  /** Shows a notification with buttons, or how to do the same from a terminal when buttons are not supported. */
  #ask(title, text, actions, fallback) {
    this.hideCall()
    const prompt = spawn('notify-send', ['--app-name=StayWired', '--urgency=critical', '--wait',
      ...Object.entries(actions).map(([name, label]) => `--action=${name}=${label}`), title, text], { stdio: ['ignore', 'pipe', 'ignore'] })
    this.#prompt = prompt
    let choice = ''
    prompt.stdout.on('data', (data) => { choice += data })
    prompt.on('error', () => console.error('Install notify-send (libnotify) to see calls'))
    prompt.on('close', (code) => {
      if (this.#prompt !== prompt) return
      this.#prompt = null
      if (Object.hasOwn(actions, choice.trim())) this.emit(choice.trim())
      else if (code) this.notify(fallback)
    })
  }

  hideCall() {
    const prompt = this.#prompt
    this.#prompt = null
    prompt?.kill('SIGINT')
  }

  async microphoneUsers() {
    const [outputs, sources] = await Promise.all([list('source-outputs'), list('sources')])
    const monitors = new Set(sources.filter((source) => source.name.endsWith('.monitor')).map((source) => source.index))
    return [...new Set(outputs.filter((output) => !output.corked && !this.#callPids.has(Number(output.properties?.['application.process.id'])) && !monitors.has(output.source)).map((output) => appOf(output.properties)))]
  }

  notify(text) { exec('notify-send', ['--app-name=StayWired', 'StayWired', text]).catch(() => {}) }

  /** Ends another process if this process dies without cleaning up. */
  guardProcess(pid) {
    const guard = spawn('/bin/sh', ['-c', 'read x; kill "$1" 2>/dev/null', 'sh', String(pid)], { stdio: ['pipe', 'ignore', 'ignore'] })
    guard.stdin.on('error', () => {})
    return () => guard.kill()
  }

  guardStream(pid) { return this.guardProcess(pid) }

  showState() {}

  async close() {
    this.#closed = true
    this.hideCall()
    this.#events?.kill()
  }
}
