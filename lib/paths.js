import { userInfo } from 'node:os'
import { join } from 'node:path'

export function paths(env = process.env, platform = process.platform) {
  if (platform === 'win32') {
    const state = join(env.LOCALAPPDATA, 'staywired')
    return { state, socket: `\\\\.\\pipe\\staywired-${userInfo().username}` }
  }
  const state = join(env.XDG_STATE_HOME || join(env.HOME, '.local/state'), 'staywired')
  return { state, socket: join(state, 'control.sock') }
}
