import { accessSync, constants, realpathSync } from 'node:fs'
import { posix, win32 } from 'node:path'

export const MIN_MACOS = '14.4'
export const MIN_SCRCPY = '3.0'

export function atLeast(version, minimum) {
  const a = version.split('.').map(Number)
  const b = minimum.split('.').map(Number)
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    const diff = (a[i] ?? 0) - (b[i] ?? 0)
    if (diff !== 0) return diff > 0
  }
  return true
}

export function parseScrcpyVersion(output) {
  return output.match(/^scrcpy v?(\d+(?:\.\d+)*)/m)?.[1] ?? null
}

/** Network and emulator devices are rejected so audio only ever travels over the cable. */
export function isCable(serial) {
  return !/:|\._tcp|^emulator-/.test(serial)
}

/** Summarises `adb devices` output, counting only phones on a cable. */
export function phoneStatus(output) {
  const states = output.split('\n').slice(1)
    .map((line) => line.trim().split(/\s+/))
    .filter(([serial, state]) => state && isCable(serial))
    .map(([, state]) => state)
  if (states.includes('device')) return 'ready'
  if (states.includes('unauthorized')) return 'unauthorized'
  return 'missing'
}

function isExecutable(path) {
  try {
    accessSync(path, constants.X_OK)
    return true
  } catch {
    return false
  }
}

function resolved(path) {
  try { return realpathSync(path) } catch { return path }
}

const SDK = {
  darwin: (env) => env.HOME && posix.join(env.HOME, 'Library/Android/sdk'),
  linux: (env) => env.HOME && posix.join(env.HOME, 'Android/Sdk'),
  win32: (env) => env.LOCALAPPDATA && win32.join(env.LOCALAPPDATA, 'Android\\Sdk'),
}
const EXTRA = { darwin: ['/opt/homebrew/bin', '/usr/local/bin'], linux: ['/usr/local/bin', '/snap/bin'], win32: [] }

export function findTool(name, env, check = isExecutable, platform = process.platform) {
  const path = platform === 'win32' ? win32 : posix
  const file = platform === 'win32' ? `${name}.exe` : name
  const searchPath = (env.PATH ?? env.Path ?? '').split(path.delimiter).filter((dir) => path.isAbsolute(dir))
  const sdks = [env.ANDROID_HOME, env.ANDROID_SDK_ROOT, SDK[platform]?.(env)].filter(Boolean)
  const dirs = [
    ...searchPath,
    ...(name === 'adb' ? sdks.map((sdk) => path.join(sdk, 'platform-tools')) : []),
    ...(EXTRA[platform] ?? []),
  ]
  const found = dirs.map((dir) => path.join(dir, file)).find(check)
  if (found || name !== 'adb' || platform !== 'win32') return found ?? null
  // scrcpy's Windows download ships its own adb beside it.
  const scrcpy = findTool('scrcpy', env, check, platform)
  const beside = scrcpy && path.join(path.dirname(resolved(scrcpy)), file)
  return beside && check(beside) ? beside : null
}
