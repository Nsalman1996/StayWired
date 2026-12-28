import { spawn } from 'node:child_process'
import { mkdirSync, openSync, readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { send } from './ipc.js'
import { paths } from './paths.js'

const daemon = fileURLToPath(new URL('./daemon.js', import.meta.url))
const { version } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'))
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const status = () => send('status').catch(() => null)
const NOT_RUNNING = new Set(['ENOENT', 'ECONNREFUSED'])

export async function start({ adb, scrcpy }) {
  const running = await status()
  if (running && running.version !== version) await stop()
  if (running?.version !== version) {
    const { state } = paths()
    mkdirSync(state, { recursive: true, mode: 0o700 })
    const logFile = join(state, 'service.log')
    const log = openSync(logFile, 'w')
    const child = spawn(process.execPath, [daemon, adb, scrcpy, version], { detached: true, windowsHide: true, stdio: ['ignore', log, log] })
    child.unref()
    let up = null
    for (let i = 0; i < 150 && !up && child.exitCode === null; i++) { await sleep(200); up = await status() }
    if (!up) throw new Error(`The background service did not start:\n${readFileSync(logFile, 'utf8').trim() || 'no output'}\nLog: ${logFile}`)
  }
  return process.platform === 'win32'
    ? 'Running in the system tray. Switch with Alt+Q.'
    : 'Running in the background. Bind a keyboard shortcut in your desktop settings to: usb-audio-switch switch'
}

async function ask(command) {
  let reply
  try { reply = await send(command) } catch (error) {
    throw NOT_RUNNING.has(error.code) ? new Error('Not running. Start it with: usb-audio-switch') : error
  }
  if (reply.refused) throw new Error(reply.refused)
  return reply
}

export async function select() { console.log(`Now playing: ${(await ask('switch')).source}`) }
export async function call(action) { await ask(action) }

export async function stop() {
  if (!(await status())) return false
  await send('stop')
  for (let i = 0; i < 50 && (await status()); i++) await sleep(100)
  return true
}

export async function uninstall() {
  await stop()
  rmSync(paths().state, { recursive: true, force: true })
}
