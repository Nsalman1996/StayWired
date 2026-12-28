const wire = (live, step, length = 11) => Array.from({ length }, (_, i) => (live ? ((i - step + 99) % 3 === 0 ? '>' : '-') : ' -'[i % 2])).join('')
const pad = (text, width) => text + ' '.repeat(width - text.length)

function scene({ source, step, caption, key = false, cable = true, call = null }) {
  const phone = source === 'phone'
  const bars = (live) => (live ? ['|.:|:.', ':|.:|:', '.:|.:|'][step % 3] : '......')
  const label = (live, off) => pad(live ? 'playing' : off, 8)
  const twoWay = ['<-->--<-->--<-', '-<-->--<-->--<', '--<-->--<-->--'][step % 3]
  const usb = call === 'talking' ? twoWay : cable ? wire(phone, step, 14) : '----x    x----'
  const out = source ? wire(true, step) : wire(false, step)
  return [
    '                                                              ',
    '   .--------.              .----------------.                 ',
    `   | PHONE  |    USB-C     |    COMPUTER    |                 `,
    `   | ${bars(phone)} |${usb}| phone:    ${phone ? 'ON ' : 'off'}  |                 `,
    `   |${call ? pad(call, 8) : label(phone, 'paused')}|              | computer: ${source === 'computer' ? 'ON ' : 'off'}  |${out}  .-.   `,
    `   |   o    |              | ${bars(source === 'computer')}         |              d   b  `,
    `   '--------'              '----------------'             EARPHONE`,
    '                                                              ',
    `   ${key ? '[ SWITCH KEY ]' : call === 'ringing' ? '[Allow|Reject]' : '              '}  ${pad(caption, 45)}`,
  ].map((line) => pad(line.slice(0, 66), 66))
}

function repeat(count, options) {
  return Array.from({ length: count }, (_, step) => scene({ ...options, step }))
}

const NEEDS = [
  '',
  '   WHAT YOU NEED',
  '',
  '   [x] Wired earphones plugged into the computer',
  '   [x] A USB-C cable that carries data',
  '   [x] Android 11+ with USB debugging on, plus adb and scrcpy',
  '   [x] or an iPhone, with a Mac only',
  '   [x] macOS 14.4+, Windows 10/11 or Linux',
  '',
].map((line) => pad(line, 66))

export const FRAME_MS = 300
export const frames = [
  ...Array.from({ length: 12 }, () => NEEDS),
  ...repeat(9, { source: 'computer', caption: 'You hear the computer. The phone is quiet.' }),
  ...repeat(3, { source: null, key: true, caption: 'Press the key: the old source goes silent...' }),
  ...repeat(9, { source: 'phone', caption: '...then the phone fades in. No sudden noise.' }),
  ...repeat(6, { source: 'phone', call: 'ringing', caption: 'A call comes in. Allow it or reject it.' }),
  ...repeat(9, { source: 'phone', call: 'talking', caption: 'Talk through your earphones. Music is paused.' }),
  ...repeat(3, { source: null, key: true, caption: 'Press the key again...' }),
  ...repeat(6, { source: 'computer', caption: '...and you are back on the computer.' }),
  ...repeat(6, { source: 'computer', cable: false, caption: 'Cable pulled? An Android phone pauses itself.' }),
]

export const still = scene({ source: 'phone', step: 0, caption: 'The switch key picks which one you hear.' })

const escape = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

export function toSVG() {
  const unique = []
  for (const frame of frames) {
    const last = unique.at(-1)
    if (last && last.lines.join() === frame.join()) last.count++
    else unique.push({ lines: frame, count: 1 })
  }
  const total = frames.length
  let at = 0
  const css = [], groups = []
  unique.forEach(({ lines, count }, i) => {
    const from = ((at / total) * 100).toFixed(3), to = (((at + count) / total) * 100).toFixed(3)
    at += count
    const before = i === 0 ? '' : '0%{visibility:hidden}'
    const after = at === total ? '' : `${to}%{visibility:hidden}`
    css.push(`@keyframes k${i}{${before}${from}%{visibility:visible}${after}}#f${i}{animation-name:k${i}}`)
    const text = lines.map((line, y) => (line.trim() ? `<text x="16" y="${34 + y * 20}">${escape(line)}</text>` : '')).join('')
    groups.push(`<g id="f${i}" class="f">${text}</g>`)
  })
  const stillText = still.map((line, y) => `<text x="16" y="${34 + y * 20}">${escape(line)}</text>`).join('')
  return `<svg xml:space="preserve" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 590 224" role="img" aria-labelledby="t d">
<title id="t">How staywired works</title>
<desc id="d">Phone audio travels over USB-C to the computer and its headset. One key switches between phone and computer, silencing the old source before the new one fades in.</desc>
<style>text{font:14px ui-monospace,Menlo,Consolas,"DejaVu Sans Mono",monospace;fill:#7ee787;white-space:pre}.f{visibility:hidden;animation:${(total * FRAME_MS) / 1000}s step-end infinite}.s{display:none}${css.join('')}@media(prefers-reduced-motion:reduce){.f{display:none}.s{display:inline}}</style>
<rect width="590" height="224" rx="10" fill="#0d1117"/>
${groups.join('\n')}
<g class="s">${stillText}</g>
</svg>
`
}

export async function play(out = process.stdout) {
  if (!out.isTTY) {
    out.write(`${NEEDS.join('\n')}\n${still.join('\n')}\n`)
    return
  }
  const show = () => out.write('\x1b[?25h')
  process.once('SIGINT', () => { show(); process.exit(130) })
  out.write('\x1b[?25l')
  for (const [i, frame] of frames.entries()) {
    out.write(`${i ? `\x1b[${frame.length}A` : ''}${frame.join('\n')}\n`)
    await new Promise((resolve) => setTimeout(resolve, FRAME_MS))
  }
  show()
}
