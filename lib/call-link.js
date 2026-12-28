import { spawn } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'
import { CallFlow } from './call-flow.js'
import { exec } from './exec.js'

const JAR = fileURLToPath(new URL('../Resources/call-bridge.jar', import.meta.url))
const REMOTE_JAR = '/data/local/tmp/staywired-call.jar'
const RINGING = 'mode 1', PHONE_CALL = 'mode 2', APP_CALL = 'mode 3'
// Waits for the music app to resume after a call, then pauses it once.
const KEEP_PAUSED = 'for i in $(seq 1 15); do if dumpsys media_session | grep -q state=PLAYING; then cmd media_session dispatch pause; break; fi; sleep 0.2; done'
const MAX_QUEUED_BYTES = 8000
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/**
 * Brings the phone's calls to this computer's headset over the USB cable while in phone mode.
 * Callers are never identified and call audio is never stored.
 */
export class CallLink extends EventEmitter {
  state = 'off'
  #flow = new CallFlow()
  #watcher = null
  #bridge = null
  #prepared = null
  #audio = null
  #failures = 0

  constructor({ adb, audio, serial, pausePhoneMusic }) {
    super()
    Object.assign(this, { adb, audio, serial, pausePhoneMusic })
  }

  get isInCall() { return this.#flow.isAudioHere }
  get isCallOnPhone() { return this.#flow.isActive && !this.#flow.isAudioHere }
  get isRinging() { return this.#flow.isRinging }

  select(source) { this.#run(this.#flow.select(source)) }

  answer() {
    if (!this.#flow.isRinging) return false
    this.#key('KEYCODE_CALL')
    return true
  }

  /** Rejects a ringing call or ends the current one. Outside a call this key would turn the phone's screen off. */
  hangUp() {
    if (!this.#flow.isRinging && !this.#flow.isActive) return false
    this.#key('KEYCODE_ENDCALL')
    return true
  }

  moveHere() {
    this.#failures = 0
    this.#run(this.#flow.takeHere())
  }

  moveToPhone() {
    this.#flow.leaveOnPhone()
    this.#closeBridge()
  }

  /** Restarts the watcher after the phone reconnects. */
  async poll() {
    if (this.#flow.source !== 'phone' || this.#watcher || this.state === 'unsupported') return
    const serial = this.serial()
    this.#setState('waiting')
    if (!serial) return
    const claim = { kill() {} }
    this.#watcher = claim
    try {
      await exec(this.adb, ['-s', serial, 'push', JAR, REMOTE_JAR])
    } catch (error) {
      console.error(`calls: ${error.message}`)
      if (this.#watcher === claim) this.#watcher = null
      return
    }
    if (this.#watcher !== claim) return
    const watcher = this.#helper(serial, 'watch', ['pipe', 'pipe', 'ignore'])
    this.#watcher = watcher
    createInterface({ input: watcher.stdout }).on('line', (line) => { if (this.#watcher === watcher) this.#received(line.trim()) })
    watcher.on('error', (error) => console.error(`calls: ${error.message}`))
    watcher.on('close', () => {
      if (this.#watcher !== watcher) return
      this.#watcher = null
      this.#closeBridge()
      this.#discardPrepared()
      this.#run(this.#flow.linkLost())
      if (this.state !== 'unsupported') this.#setState('waiting')
    })
  }

  #helper(serial, mode, stdio) {
    const child = spawn(this.adb, ['-s', serial, 'shell', '-T',
      `CLASSPATH=${REMOTE_JAR} exec app_process / staywired.CallBridge ${mode}`], { stdio, windowsHide: true })
    child.stdin.on('error', () => {})
    return child
  }

  #key(name) {
    const serial = this.serial()
    if (serial) exec(this.adb, ['-s', serial, 'shell', 'input', 'keyevent', name]).catch((error) => console.error(`calls: ${error.message}`))
  }

  #received(line) {
    console.log(`calls: phone says ${line}`)
    if (line === 'supported true') {
      this.#setState('ready')
      this.#run(this.#flow.linked())
    } else if (line === 'supported false') {
      this.#setState('unsupported')
    } else if (line === RINGING) {
      this.#run(this.#flow.ringing(true))
    } else if (line === PHONE_CALL || line === APP_CALL) {
      this.#failures = 0
      this.#run([...this.#flow.ringing(false), ...this.#flow.active(true)])
    } else if (line.startsWith('mode ')) {
      this.#closeBridge()
      this.#discardPrepared()
      this.#run([...this.#flow.ringing(false), ...this.#flow.active(false)])
    }
    this.emit('change')
  }

  #openBridge() {
    const serial = this.serial()
    if (this.#bridge || !serial) return
    this.#prepare()
    const bridge = this.#prepared
    this.#prepared = null
    this.#bridge = bridge
    // Dropping late audio keeps the conversation from drifting behind.
    this.#audio = this.audio.openCallAudio((voice) => { if (bridge.stdin.writableLength < MAX_QUEUED_BYTES) bridge.stdin.write(voice) })
    bridge.stdout.on('data', (caller) => { if (this.#bridge === bridge) this.#audio.play(caller) })
    this.#run(this.#flow.audio(true))
  }

  /** Loads the phone side while it is still ringing, which saves seconds once the call connects. */
  #prepare() {
    const serial = this.serial()
    if (this.#prepared || this.#bridge || !serial) return
    const bridge = this.#helper(serial, 'bridge', ['pipe', 'pipe', 'pipe'])
    createInterface({ input: bridge.stderr }).on('line', (line) => console.log(`calls: ${line}`))
    bridge.on('error', (error) => console.error(`calls: ${error.message}`))
    bridge.on('close', () => {
      if (this.#prepared === bridge) this.#prepared = null
      this.#bridgeEnded(bridge)
    })
    this.#prepared = bridge
  }

  #discardPrepared() {
    this.#prepared?.kill()
    this.#prepared = null
  }

  #closeBridge() {
    if (!this.#bridge) return
    const bridge = this.#bridge
    this.#bridge = null
    this.#audio?.close()
    this.#audio = null
    bridge.kill()
    this.#run(this.#flow.audio(false))
    this.emit('change')
  }

  async #bridgeEnded(bridge) {
    if (this.#bridge !== bridge) return
    this.#closeBridge()
    this.#failures += 1
    await sleep(1000)
    if (this.#failures < 3) this.#run(this.#flow.moveHereIfNeeded())
    else console.error('calls: the call stays on the phone')
  }

  #setState(state) {
    if (state === this.state) return
    this.state = state
    this.emit('change')
  }

  #run(actions) {
    for (const action of actions) this.#perform[action]()
    if (actions.length) this.emit('change')
  }

  #perform = {
    connect: () => { this.poll() },
    disconnect: () => {
      this.#closeBridge()
      this.#discardPrepared()
      const watcher = this.#watcher
      this.#watcher = null
      watcher?.kill()
      this.#setState('off')
    },
    showPrompt: async () => {
      const users = await this.audio.microphoneUsers().catch(() => [])
      if (!this.#flow.isRinging) return
      this.audio.showCall(users.length
        ? `Your microphone is also live in ${users.join(', ')}. They would hear your call.`
        : 'Allow answers it on this computer and pauses the phone\'s music.')
    },
    showInCall: () => this.audio.showInCall('Talking through this computer.'),
    hidePrompt: () => this.audio.hideCall(),
    pausePhoneMusic: () => { this.pausePhoneMusic().catch(() => {}) },
    prepare: () => this.#prepare(),
    keepMusicPaused: () => {
      const serial = this.serial()
      if (serial) exec(this.adb, ['-s', serial, 'shell', KEEP_PAUSED], { timeout: 10_000 }).catch(() => {})
    },
    moveHere: () => this.#openBridge(),
  }
}
