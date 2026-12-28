import { CallLink } from './call-link.js'
import { Fader } from './fader.js'
import { StreamMuter } from './muter.js'
import { PhoneLink } from './phone-link.js'
import { Switcher } from './switcher.js'

const MIC_CONFIRM_MS = 8000
const STATUS = {
  disconnected: 'Phone not connected',
  unauthorized: 'Unlock the phone and allow USB debugging',
  connecting: 'Connecting to phone',
  streaming: 'Phone connected over USB',
}
const CALLS = {
  off: '',
  waiting: 'Calls: connecting',
  ready: 'Calls: ready',
  unsupported: 'Calls: not supported by this phone',
}

/** Wires the phone link, muting and switching together. The same on every platform with an audio adapter. */
export class Service {
  #micWarnedAt = -Infinity
  #unguard = null
  #callPoll = null

  constructor({ audio, adb, scrcpy, muted = [], saveMuted }) {
    this.audio = audio
    const isPhone = (stream) => stream.pid === this.phone.pid || audio.isCallStream(stream) || /^scrcpy(\.exe)?$/i.test(stream.app)
    this.muter = new StreamMuter(audio, isPhone, new Set(muted), saveMuted)
    this.fader = new Fader(audio)
    this.phone = new PhoneLink({
      adb, scrcpy, env: audio.scrcpyEnv,
      hasStream: async () => (await audio.listStreams()).some((stream) => isPhone(stream) && !audio.isCallStream(stream)),
      pauseFirst: () => this.switcher.current === 'computer',
    })
    this.calls = new CallLink({
      adb, audio,
      serial: () => this.phone.serial,
      pausePhoneMusic: () => this.phone.pause(),
    })
    this.switcher = new Switcher({
      silence: (source) => this.muter.silence(source),
      pause: (source) => (source === 'phone' ? this.phone.pause() : audio.pauseMedia()),
      fadeOut: () => this.fader.out(),
      fadeIn: () => this.fader.in(),
      isPhoneReady: () => this.phone.state === 'streaming',
    })
  }

  get status() { return { source: this.switcher.current, phone: STATUS[this.phone.state], calls: CALLS[this.calls.state], call: this.#call } }

  get #call() {
    if (this.calls.isRinging) return 'ringing'
    if (this.calls.isInCall) return 'here'
    return this.calls.isCallOnPhone ? 'phone' : ''
  }

  async start() {
    await this.audio.start()
    this.audio.on('streams', () => this.muter.refresh().catch((error) => console.error(`mute: ${error.message}`)))
    this.phone.on('spawn', (pid) => { this.#unguard?.(); this.#unguard = this.audio.guardStream(pid) })
    this.phone.on('state', () => { console.log(STATUS[this.phone.state]); this.#show() })
    this.calls.on('change', () => this.#show())
    this.audio.on('allow', () => this.calls.answer())
    this.audio.on('reject', () => this.calls.hangUp())
    this.audio.on('hangup', () => this.calls.hangUp())
    this.audio.on('call-here', () => this.calls.moveHere())
    this.audio.on('call-phone', () => this.calls.moveToPhone())
    this.#callPoll = setInterval(() => this.calls.poll(), 2000)
    await this.muter.refresh()
    this.phone.start()
    this.#show()
  }

  /** Returns the message to show when the switch did not happen. */
  async select(target = this.switcher.other) {
    if (target === this.switcher.current) return null
    const refusal = await this.#refusal(target)
    if (refusal) {
      this.audio.notify(refusal)
      return refusal
    }
    await this.switcher.select(target)
    this.calls.select(this.switcher.current)
    console.log(`Now playing: ${this.switcher.current}`)
    this.#show()
    return null
  }

  async #refusal(target) {
    if (target !== 'phone') return null
    if (this.phone.state !== 'streaming') return STATUS[this.phone.state]
    const users = await this.audio.microphoneUsers()
    if (!users.length || Date.now() - this.#micWarnedAt < MIC_CONFIRM_MS) return null
    this.#micWarnedAt = Date.now()
    return `Your microphone is live in ${users.join(', ')}. You would stop hearing them, but they would still hear you. Switch again within 8 seconds to go ahead.`
  }

  async stop() {
    const attempt = (step) => step().catch((error) => console.error(`stop: ${error.message}`))
    clearInterval(this.#callPoll)
    await attempt(() => this.fader.out())
    const wasOnPhone = this.switcher.current === 'phone'
    this.calls.select('computer')
    if (wasOnPhone) await attempt(() => this.audio.pauseMedia())
    await attempt(() => this.phone.stop())
    this.#unguard?.()
    await attempt(() => this.muter.release())
    await attempt(() => this.fader.in())
    await attempt(() => this.audio.close())
  }

  #show() {
    const text = [STATUS[this.phone.state], CALLS[this.calls.state]].filter(Boolean).join('. ')
    this.audio.showState(this.switcher.current, text, this.#call)
  }
}
