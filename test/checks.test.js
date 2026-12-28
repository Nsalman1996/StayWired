import assert from 'node:assert/strict'
import test from 'node:test'
import { atLeast, findTool, parseScrcpyVersion, phoneStatus } from '../lib/checks.js'

test('compares versions numerically', () => {
  assert.ok(atLeast('14.10', '14.4'))
  assert.ok(atLeast('26.6', '14.4'))
  assert.ok(atLeast('3', '3.0'))
  assert.ok(!atLeast('14.3.1', '14.4'))
})

test('reads the scrcpy version', () => {
  assert.equal(parseScrcpyVersion('scrcpy 4.1 <https://github.com/Genymobile/scrcpy>\n'), '4.1')
  assert.equal(parseScrcpyVersion('nonsense'), null)
})

test('reports only phones on a cable', () => {
  const list = (...rows) => ['List of devices attached', ...rows, ''].join('\n')
  assert.equal(phoneStatus(list('ABC123\tdevice')), 'ready')
  assert.equal(phoneStatus(list('ABC123\tunauthorized')), 'unauthorized')
  assert.equal(phoneStatus(list('192.168.1.4:5555\tdevice', 'emulator-5554\tdevice')), 'missing')
  assert.equal(phoneStatus(list()), 'missing')
})

test('finds adb in the Android SDK when it is not on PATH', () => {
  const env = { HOME: '/Users/x', PATH: '/usr/bin:relative' }
  const sdkAdb = '/Users/x/Library/Android/sdk/platform-tools/adb'
  assert.equal(findTool('adb', env, (path) => path === sdkAdb, 'darwin'), sdkAdb)
  assert.equal(findTool('scrcpy', env, () => false, 'darwin'), null)
  assert.equal(findTool('scrcpy', env, (path) => path.startsWith('relative'), 'darwin'), null)
})
