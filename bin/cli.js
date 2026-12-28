#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { MIN_MACOS, MIN_SCRCPY, atLeast, findTool, parseScrcpyVersion, phoneStatus } from '../lib/checks.js'

const { version } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))
const { platform } = process
const HELP = `usb-audio-switch ${version}
Hear your phone or your computer through one headset.

  usb-audio-switch            start it, installing the menu bar app on a Mac
  usb-audio-switch switch     switch between phone and computer
  usb-audio-switch answer     answer a ringing call here (Windows and Linux)
  usb-audio-switch reject     reject or end a call (Windows and Linux)
  usb-audio-switch call-phone move the call to the phone (Windows and Linux)
  usb-audio-switch call-here  move the call back here (Windows and Linux)
  usb-audio-switch stop       quit
  usb-audio-switch doctor     check what is installed and connected
  usb-audio-switch demo       show how it works
  usb-audio-switch uninstall  remove the app and its settings`

const SCRCPY_FIX = {
  darwin: 'brew install scrcpy',
  linux: `Install scrcpy ${MIN_SCRCPY} or later: https://github.com/Genymobile/scrcpy/blob/master/doc/linux.md`,
  win32: 'winget install --exact Genymobile.scrcpy',
}
const ADB_FIX = {
  darwin: 'brew install --cask android-platform-tools',
  linux: 'Install adb: sudo apt install adb, or your distribution\'s android-tools package',
  win32: 'winget install --exact Google.PlatformTools',
}

function run(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8', windowsHide: true, env: { ...process.env, LC_ALL: 'C' } })
  return { ok: result.status === 0, out: (result.stdout ?? '').trim() }
}

function doctor() {
  const problems = []
  const line = (ok, text, fix) => {
    console.log(`${ok ? '✓' : '✗'} ${text}`)
    if (!ok) problems.push(fix)
  }
  let macOnly = null
  if (platform === 'darwin') {
    const macos = run('/usr/bin/sw_vers', ['-productVersion']).out
    line(atLeast(macos, MIN_MACOS), `macOS ${macos}`, `Update macOS to ${MIN_MACOS} or later`)
    if (problems.length) macOnly = 'old'
  }
  if (platform === 'linux') {
    line(run('pactl', ['-f', 'json', 'info']).ok, 'PulseAudio or PipeWire, with pactl 16 or later', 'Install pactl: the pulseaudio-utils package (libpulse on Arch)')
    line(run('playerctl', ['--version']).ok, 'playerctl', 'Install the playerctl package')
  }
  const adb = findTool('adb', process.env)
  line(adb, adb ? `adb (${adb})` : 'adb not found', ADB_FIX[platform])

  const scrcpy = findTool('scrcpy', process.env)
  const found = scrcpy && parseScrcpyVersion(run(scrcpy, ['--version']).out)
  const recent = Boolean(found) && atLeast(found, MIN_SCRCPY)
  line(recent, scrcpy ? `scrcpy ${found ?? 'unknown version'} (${scrcpy})` : 'scrcpy not found',
    scrcpy ? `Update scrcpy to ${MIN_SCRCPY} or later. ${SCRCPY_FIX[platform]}` : SCRCPY_FIX[platform])

  // A Mac plays an iPhone without the Android tools.
  const canStart = problems.length === 0 || (platform === 'darwin' && !macOnly)
  return { adb, scrcpy, problems, canStart }
}

function phoneHint(adb) {
  const status = phoneStatus(run(adb, ['devices']).out)
  if (status === 'ready') return '✓ Android phone connected'
  if (status === 'unauthorized') return '! Unlock the phone and allow USB debugging for this computer'
  return '! No Android phone yet. Turn on USB debugging (Settings → Developer options) and plug in a USB-C data cable'
}

function printProblems(problems) {
  if (!problems.length) return
  console.log(`\n${platform === 'darwin' ? 'To use an Android phone' : 'To fix'}:\n${problems.map((fix) => `  ${fix}`).join('\n')}`)
}

const backend = () => import(platform === 'darwin' ? '../lib/mac.js' : '../lib/background.js')

const commands = {
  start: async () => {
    const { adb, scrcpy, problems, canStart } = doctor()
    printProblems(problems)
    if (!canStart) { process.exitCode = 1; return }
    const message = await (await backend()).start({ adb, scrcpy })
    if (adb) console.log(phoneHint(adb))
    console.log(`\n${message}`)
  },
  switch: async () => (await backend()).select(),
  ...Object.fromEntries(['answer', 'reject', 'call-here', 'call-phone'].map((name) => [name, async () => (await backend()).call(name)])),
  stop: async () => console.log((await (await backend()).stop()) ? 'Stopped' : 'Not running'),
  doctor: () => {
    const { adb, problems } = doctor()
    if (adb) console.log(phoneHint(adb))
    printProblems(problems)
    if (problems.length) process.exitCode = 1
  },
  demo: async () => (await import('../lib/animation.js')).play(),
  uninstall: async () => {
    await (await backend()).uninstall()
    console.log('Removed. You can also turn off USB debugging on the phone if you no longer need it.')
  },
  help: () => console.log(HELP),
}

const name = process.argv[2] ?? 'start'
try {
  if (!['darwin', 'linux', 'win32'].includes(platform)) throw new Error('usb-audio-switch works on macOS, Linux and Windows.')
  if (['-v', '--version'].includes(name)) console.log(version)
  else if (['-h', '--help'].includes(name)) commands.help()
  else if (Object.hasOwn(commands, name)) await commands[name]()
  else throw new Error(`Unknown command "${name}".\n\n${HELP}`)
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
