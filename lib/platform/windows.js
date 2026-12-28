import { spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

const script = fileURLToPath(new URL('./windows/helper.ps1', import.meta.url))

/** Talks to a PowerShell helper that owns the Windows audio sessions, tray icon and hotkey. */
export class WindowsAudio extends EventEmitter {
  scrcpyEnv = {}
  #helper = null
  #pending = new Map()
  #next = 1
  #onVoice = null

  constructor(command = ['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script]) {
    super()
    this.command = command
  }

  async start() {
    const [file, ...args] = this.command
    this.#helper = spawn(file, args, { stdio: ['pipe', 'pipe', 'inherit'], windowsHide: true })
    this.#helper.stdin.on('error', () => {})
    this.#helper.on('error', (error) => this.#fail(error))
    this.#helper.on('close', () => { this.#fail(new Error('Windows audio helper stopped')); this.emit('closed') })
    createInterface({ input: this.#helper.stdout }).on('line', (line) => this.#receive(line))
    await this.#send('ping', {}, 30_000)
  }

  #receive(line) {
    let message
    try { message = JSON.parse(line) } catch { return }
    if (message.event === 'voice') return void this.#onVoice?.(Buffer.from(message.data, 'base64'))
    if (message.event) return void this.emit(message.event)
    const call = this.#pending.get(message.id)
    if (!call) return
    this.#pending.delete(message.id)
    clearTimeout(call.timer)
    if (message.error) call.reject(new Error(message.error))
    else call.resolve(message.result)
  }

  #fail(error) {
    for (const call of this.#pending.values()) { clearTimeout(call.timer); call.reject(error) }
    this.#pending.clear()
  }

  #send(cmd, args = {}, timeout = 5000) {
    return new Promise((resolve, reject) => {
      const id = this.#next++
      const timer = setTimeout(() => { this.#pending.delete(id); reject(new Error(`${cmd} timed out`)) }, timeout)
      this.#pending.set(id, { resolve, reject, timer })
      this.#helper.stdin.write(`${JSON.stringify({ id, cmd, ...args })}\n`)
    })
  }

  listStreams() { return this.#send('list') }
  setMuted(stream, muted) { return this.#send('mute', { stream, muted }) }
  getVolume() { return this.#send('getVolume') }
  setVolume({ device, level }, factor) { return this.#send('setVolume', { device, level: level * factor }) }
  pauseMedia() { return this.#send('pause') }
  microphoneUsers() { return this.#send('microphone') }
  notify(text) { this.#send('notify', { text }).catch(() => {}) }
  showState(source, text, call = '') { this.#send('state', { source, text, call }).catch(() => {}) }
  showCall(text) { this.#send('showCall', { text }).catch(() => {}) }
  showInCall(text) { this.#send('showInCall', { text }).catch(() => {}) }
  hideCall() { this.#send('hideCall').catch(() => {}) }
  isCallStream(stream) { return stream.pid === this.#helper?.pid }

  /** Sends the microphone to `onVoice` and plays the caller, both as 16 kHz mono 16-bit PCM. */
  openCallAudio(onVoice) {
    this.#onVoice = onVoice
    this.#send('openCall').catch((error) => console.error(`call audio: ${error.message}`))
    return {
      // Audio skips the JSON requests: the helper plays any line that starts with "P ".
      play: (caller) => { if (this.#helper.stdin.writableLength < 16_000) this.#helper.stdin.write(`P ${caller.toString('base64')}\n`) },
      close: () => { this.#onVoice = null; this.#send('closeCall').catch(() => {}) },
    }
  }

  /** The helper ends the stream and lifts its mutes if this process dies without cleaning up. */
  guardStream(pid) {
    this.#send('guard', { pid }).catch(() => {})
    return () => this.#send('guard', { pid: 0 }).catch(() => {})
  }

  async close() { this.#helper?.stdin.end() }
}
