import { execFile, spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { StringDecoder } from 'node:string_decoder'
import { isCable } from './checks.js'
import { exec } from './exec.js'

/** Decodes `adb track-devices`: a 4-digit hex length followed by that many bytes of device list. */
export class TrackParser {
  #buffer = Buffer.alloc(0)

  push(chunk) {
    this.#buffer = Buffer.concat([this.#buffer, chunk])
    const lists = []
    while (this.#buffer.length >= 4) {
      const length = Number.parseInt(this.#buffer.toString('latin1', 0, 4), 16)
      if (Number.isNaN(length)) { this.#buffer = Buffer.alloc(0); break }
      if (this.#buffer.length < 4 + length) break
      const body = new StringDecoder('utf8').end(this.#buffer.subarray(4, 4 + length))
      this.#buffer = this.#buffer.subarray(4 + length)
      lists.push(body.split(/\r?\n/).filter(Boolean).map((line) => {
        const [serial, state] = line.split('\t')
        return { serial, state }
      }))
    }
    return lists
  }
}

const PAUSE = 'cmd media_session dispatch pause'
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** Watches for a USB phone and keeps one audio-only scrcpy stream open to it. */
export class PhoneLink extends EventEmitter {
  state = 'disconnected'
  #serial = null
  #stream = null
  #tracker = null
  #guard = null
  #stopping = false

  constructor({ adb, scrcpy, env = {}, hasStream, pauseFirst }) {
    super()
    Object.assign(this, { adb, scrcpy, env, hasStream, pauseFirst })
  }

  get serial() { return this.#serial }
  get pid() { return this.#stream?.pid }

  start() {
    const tracker = spawn(this.adb, ['track-devices'], { stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true })
    this.#tracker = tracker
    const parser = new TrackParser()
    tracker.stdout.on('data', (chunk) => parser.push(chunk).forEach((list) => this.#update(list)))
    tracker.on('error', (error) => console.error(`adb: ${error.message}`))
    tracker.on('close', () => setTimeout(() => { if (!this.#stopping) this.start() }, 2000))
  }

  async pause() {
    if (!this.#serial) return
    await exec(this.adb, ['-s', this.#serial, 'shell', ...PAUSE.split(' ')], { timeout: 3000 })
  }

  async stop() {
    this.#stopping = true
    await this.pause().catch(() => {})
    this.#guard?.stdin.write('\n')
    this.#tracker?.kill()
    this.#kill()
    for (let i = 0; i < 20 && this.#stream; i++) await sleep(100)
  }

  #setState(state) {
    if (state === this.state) return
    this.state = state
    this.emit('state', state)
  }

  #kill() {
    const pid = this.#stream?.pid
    if (!pid) return
    // Package managers on Windows start scrcpy through a shim, so the whole tree has to go.
    if (process.platform === 'win32') execFile('taskkill', ['/T', '/F', '/PID', String(pid)], { windowsHide: true }, () => {})
    else this.#stream.kill()
  }

  #update(devices) {
    const usb = devices.filter((device) => isCable(device.serial))
    const ready = usb.filter((device) => device.state === 'device')
    const device = ready.find((d) => d.serial === this.#serial) ?? ready[0]
    if (!device) {
      this.#serial = null
      this.#kill()
      this.#setState(usb.some((d) => d.state === 'unauthorized') ? 'unauthorized' : 'disconnected')
      return
    }
    this.#serial = device.serial
    if (!this.#stream) this.#open(device.serial)
  }

  async #open(serial) {
    if (this.#stream || this.#stopping) return
    this.#stream = { kill() {} }
    this.#setState('connecting')
    if (this.pauseFirst()) await this.pause().catch(() => {})
    if (this.#stopping || this.#serial !== serial) { this.#stream = null; return }
    this.#startGuard(serial)

    const child = spawn(this.scrcpy, [
      `--serial=${serial}`, '--no-video', '--no-window', '--no-control', '--require-audio', '--audio-source=output',
    ], { stdio: 'ignore', windowsHide: true, env: { ...process.env, ADB: this.adb, ...this.env } })
    this.#stream = child
    child.once('error', (error) => { console.error(`scrcpy: ${error.message}`); this.#ended(child) })
    child.once('exit', () => this.#ended(child))
    if (child.pid) this.emit('spawn', child.pid)

    for (let i = 0; i < 150 && this.#stream === child; i++) {
      if (await this.hasStream().catch(() => false)) {
        if (this.#stream === child) this.#setState('streaming')
        return
      }
      await sleep(100)
    }
    if (this.#stream === child) this.#kill()
  }

  /** Runs on the phone, so it can still pause playback after the cable is pulled or this process dies. */
  #startGuard(serial) {
    if (this.#guard && this.#guard.exitCode === null && this.#guard.signalCode === null) return
    const guard = spawn(this.adb, ['-s', serial, 'shell', '-T', `trap '' HUP PIPE; read x || ${PAUSE}`],
      { stdio: ['pipe', 'ignore', 'ignore'], windowsHide: true })
    guard.on('error', (error) => console.error(`guard: ${error.message}`))
    guard.stdin.on('error', () => {})
    this.#guard = guard
  }

  async #ended(child) {
    if (this.#stream !== child) return
    this.#stream = null
    if (this.#stopping || !this.#serial) {
      if (this.state !== 'unauthorized') this.#setState('disconnected')
      return
    }
    // The phone falls back to its own speaker once the stream is gone.
    this.#setState('connecting')
    await this.pause().catch(() => {})
    await sleep(3000)
    if (this.#serial) this.#open(this.#serial)
  }
}
