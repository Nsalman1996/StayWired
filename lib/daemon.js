import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { join } from 'node:path'
import { send } from './ipc.js'
import { paths } from './paths.js'
import { Service } from './service.js'

const [adb, scrcpy, version] = process.argv.slice(2)
const { state, socket } = paths()
const mutedFile = join(state, 'muted.json')
mkdirSync(state, { recursive: true, mode: 0o700 })

if (await send('status').catch(() => null)) process.exit(0)

function readMuted() {
  try { return JSON.parse(readFileSync(mutedFile, 'utf8')) } catch { return [] }
}

const audio = process.platform === 'win32'
  ? new (await import('./platform/windows.js')).WindowsAudio()
  : new (await import('./platform/linux.js')).LinuxAudio()
const service = new Service({
  audio, adb, scrcpy, muted: readMuted(),
  saveMuted: (apps) => writeFileSync(mutedFile, JSON.stringify([...apps])),
})

let stopping = null
function quit() {
  stopping ??= service.stop().finally(() => {
    server.close()
    setTimeout(() => process.exit(0), 100)
  })
  return stopping
}

const commands = {
  status: () => ({ ...service.status, version }),
  switch: async () => ({ refused: await service.select(), ...service.status }),
  phone: async () => ({ refused: await service.select('phone'), ...service.status }),
  computer: async () => ({ refused: await service.select('computer'), ...service.status }),
  answer: () => ({ refused: service.calls.answer() ? null : 'No call is ringing in phone mode' }),
  reject: () => ({ refused: service.calls.hangUp() ? null : 'There is no call in phone mode' }),
  'call-here': () => { service.calls.moveHere(); return {} },
  'call-phone': () => { service.calls.moveToPhone(); return {} },
  stop: async () => { await quit(); return {} },
}

const server = createServer((connection) => {
  connection.setEncoding('utf8')
  connection.on('error', () => {})
  connection.once('data', async (data) => {
    const name = data.trim()
    let reply
    try {
      if (!Object.hasOwn(commands, name)) throw new Error('Unknown command')
      reply = await commands[name]()
    } catch (error) { reply = { error: error.message } }
    connection.end(`${JSON.stringify(reply)}\n`)
  })
})

const select = (target) => () => service.select(target).catch((error) => console.error(error.message))
audio.on('toggle', select())
audio.on('phone', select('phone'))
audio.on('computer', select('computer'))
audio.on('quit', quit)
audio.on('closed', () => { if (!stopping) { console.error('Audio helper stopped'); quit() } })
for (const signal of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(signal, quit)

await service.start()
// No live service answered above, so a socket file here is left over from a crash.
if (process.platform !== 'win32' && existsSync(socket)) rmSync(socket)
server.listen(socket)
