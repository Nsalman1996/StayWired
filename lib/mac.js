import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const BUNDLE_ID = 'local.audio-switch'
const bundled = fileURLToPath(new URL('../build/Audio Switch.app', import.meta.url))
const installed = join(homedir(), 'Applications', 'Audio Switch.app')
const { version } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8' })
  return { ok: result.status === 0, out: (result.stdout ?? '').trim(), err: (result.stderr ?? '').trim() }
}

function must(command, args) {
  const result = run(command, args)
  if (!result.ok) throw new Error(result.err || `${command} failed`)
}

const plist = (key) => run('/usr/bin/plutil', ['-extract', key, 'raw', join(installed, 'Contents/Info.plist')]).out
const pids = () => run('/usr/bin/pgrep', ['-x', '-U', String(process.getuid()), 'AudioSwitch']).out.split('\n').filter(Boolean).map(Number)
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

function assertOurs() {
  if (existsSync(installed) && plist('CFBundleIdentifier') !== BUNDLE_ID) {
    throw new Error(`${installed} is a different app, so it was left alone.`)
  }
}

export async function start({ adb, scrcpy }) {
  assertOurs()
  if (plist('CFBundleShortVersionString') !== version) {
    if (!existsSync(bundled)) throw new Error('The app is missing from this package. Run ./build.sh first.')
    await stop()
    mkdirSync(join(homedir(), 'Applications'), { recursive: true })
    rmSync(installed, { recursive: true, force: true })
    must('/usr/bin/ditto', [bundled, installed])
    must('/usr/bin/codesign', ['--verify', '--strict', installed])
    console.log(`✓ Installed ${installed}`)
  }
  if (adb) must('/usr/bin/defaults', ['write', BUNDLE_ID, 'adbPath', '-string', adb])
  if (scrcpy) must('/usr/bin/defaults', ['write', BUNDLE_ID, 'scrcpyPath', '-string', scrcpy])
  must('/usr/bin/open', [installed])
  return `Running in the menu bar. Switch with ⌥S (Option + S).
For an iPhone, choose "Use an iPhone" in the menu and allow Camera and Microphone access.
If macOS asks for system audio access, allow it. It is used only for muting; nothing is recorded.`
}

export async function select() {
  const [pid] = pids()
  if (!pid) throw new Error('Not running. Start it with: usb-audio-switch')
  process.kill(pid, 'SIGUSR1')
}

export async function call() { throw new Error('On a Mac, use the call popup or the menu bar.') }

export async function stop() {
  const running = pids()
  for (const pid of running) process.kill(pid, 'SIGTERM')
  for (let i = 0; i < 50 && pids().length; i++) await sleep(200)
  if (pids().length) throw new Error('Audio Switch did not quit. Quit it from the menu bar and try again.')
  return running.length > 0
}

export async function uninstall() {
  assertOurs()
  await stop()
  rmSync(installed, { recursive: true, force: true })
  run('/usr/bin/defaults', ['delete', BUNDLE_ID])
}
