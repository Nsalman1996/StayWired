const WIDTH = 80, HEIGHT = 17
const PHASES = 4
export const FRAME_MS = 250

/** Colour names map to a hex value for the SVG and an ANSI code for the terminal. */
const COLORS = {
  text: ['#e6edf3', 0], dim: ['#6e7681', 90], phone: ['#58d6ff', 96], computer: ['#ffb454', 93],
  call: ['#7ee787', 92], alert: ['#ff7b72', 91], key: ['#f2cc60', 33],
}

class Canvas {
  cells = Array.from({ length: HEIGHT }, () => Array.from({ length: WIDTH }, () => [' ', 'text']))

  put(x, y, text, color = 'text') {
    for (const [i, char] of [...text].entries()) if (x + i < WIDTH) this.cells[y][x + i] = [char, color]
    return this
  }

  box(x, y, width, height, color) {
    this.put(x, y, `┌${'─'.repeat(width - 2)}┐`, color)
    for (let row = y + 1; row < y + height - 1; row++) this.put(x, row, `│${' '.repeat(width - 2)}│`, color)
    return this.put(x, y + height - 1, `└${'─'.repeat(width - 2)}┘`, color)
  }

  /** A wire from x1 to x2 with symbols moving along it, or a dim one when nothing flows. */
  wire(x1, x2, y, flow, color, phase) {
    for (let x = x1; x <= x2; x++) {
      const position = flow === '«' ? x + phase : x - phase + WIDTH
      this.put(x, y, flow && position % PHASES === 0 ? flow : '─', flow ? color : 'dim')
    }
    return this
  }
}

const TITLES = ['Computer mode', 'Press the key', 'Phone mode', 'A call comes in', 'On the call', 'Cable pulled', 'What you need']
const BARS = ['▂▅▇▃▆▂▅', '▅▇▃▆▂▅▂', '▇▃▆▂▅▂▅', '▃▆▂▅▂▅▇']

function heading(canvas, step) {
  canvas.put(2, 0, `${step + 1}/${TITLES.length}  ${TITLES[step].toUpperCase()}`, 'key')
  TITLES.forEach((_, i) => canvas.put(64 + i * 2, 0, i === step ? '●' : '○', i === step ? 'key' : 'dim'))
}

/**
 * Two lanes, phone and computer apps, meet at a switch. Only the lane the lever touches reaches the earphones.
 * `hear` is the live lane, or null while the volume is at zero.
 */
function scene({ step, hear, phase, volume = 5, music = false, call = null, cable = true, popup = false, notes, press = false }) {
  const c = new Canvas()
  heading(c, step)
  const onPhone = hear === 'phone', onComputer = hear === 'computer'
  const lane = call ? 'call' : 'phone'
  const flow = call ? '»' : '♪'
  const arriving = cable && (music || call)

  c.put(2, 2, 'PHONE', 'phone').put(21, 2, 'USB-C cable', 'dim').put(35, 2, 'COMPUTER', 'computer').put(69, 2, 'EARPHONES')
  c.box(2, 3, 16, 10, onPhone && cable ? 'phone' : 'dim').box(34, 3, 31, 10, onComputer ? 'computer' : 'dim')

  if (call) {
    c.put(4, 5, 'caller', 'call').put(4, 7, 'music paused', 'dim').put(4, 8, 'speaker off', 'dim').put(4, 9, 'mic off', 'dim').put(4, 11, 'your voice', 'call')
  } else {
    c.put(4, 5, music ? BARS[phase] : '.......', music ? 'phone' : 'dim').put(4, 6, music ? 'music' : 'music paused', music ? 'phone' : 'dim')
    if (popup) c.put(4, 9, phase % 2 ? 'RINGING' : 'ringing', 'call')
  }

  c.wire(18, 48, 5, arriving && onPhone ? flow : null, lane, phase)
  if (!cable) c.put(18, 5, '───x        x───', 'alert').put(20, 6, 'unplugged', 'alert')
  c.put(49, 5, 'o', onPhone && cable ? lane : 'dim')
  c.put(36, 8, BARS[phase], onComputer ? 'computer' : 'dim').put(36, 10, 'browser, meetings', 'dim')
  c.wire(36, 48, 9, onComputer ? '♪' : null, 'computer', phase).put(49, 9, 'o', onComputer ? 'computer' : 'dim')
  if (!onComputer) c.put(44, 8, 'MUTED', 'dim')
  if (!onPhone) c.put(40, 4, 'phone', 'dim')

  const live = onPhone ? arriving && lane : onComputer && 'computer'
  if (onPhone) c.put(50, 6, '\\', cable ? lane : 'dim')
  if (onComputer) c.put(50, 8, '/', 'computer')
  c.put(51, 7, 'o', live || 'dim').put(53, 6, 'SWITCH', press ? 'key' : 'dim')
  c.wire(52, 73, 7, live ? (onComputer ? '♪' : flow) : null, live || 'dim', phase)
  const ear = live || 'dim'
  c.put(71, 4, '(|    |)', ear).put(72, 5, '│    │', ear).put(72, 6, '└─┬──┘', ear).put(74, 7, '┘', ear)

  if (call) {
    c.put(73, 8, 'mic', 'call').put(74, 9, '│', 'call').put(74, 10, '│', 'call').put(74, 11, '┘', 'call')
    c.wire(18, 73, 11, '«', 'call', phase)
  }
  if (popup) {
    c.box(35, 6, 29, 5, 'call').put(38, 7, 'Incoming phone call')
    c.put(38, 9, '[ Allow ]', phase < 2 ? 'key' : 'call').put(50, 9, '[ Reject ]', 'alert')
  }
  if (press) c.put(35, 13, '[ Option + S ]', 'key')
  c.put(66, 13, 'volume ', 'dim').put(73, 13, '█'.repeat(volume) + '░'.repeat(5 - volume), volume ? 'text' : 'dim')
  notes.forEach((note, i) => c.put(2, 15 + i, note, i ? 'dim' : 'text'))
  return c
}

function needs() {
  const c = new Canvas()
  heading(c, 6)
  const rows = [
    ['Wired earphones', 'in the computer. No charging, no pairing.'],
    ['A USB-C data cable', 'from the phone to the computer.'],
    ['A computer', 'macOS 14.4+, Windows 10/11, or Linux.'],
    ['Android 11 or later', 'with USB debugging on, plus adb and scrcpy.'],
    ['or an iPhone', 'music only, on a Mac.'],
  ]
  rows.forEach(([what, why], i) => c.put(4, 3 + i * 2, '[x]', 'call').put(9, 3 + i * 2, what).put(33, 3 + i * 2, why, 'dim'))
  return c.put(4, 14, 'npm install -g staywired', 'key').put(4, 15, 'staywired', 'key')
}

const SWITCH_NOTE = ['The volume fades out, the switch flips, and the other side fades in.', 'The side you leave is paused and muted first, so nothing is suddenly loud.']

/** Each scene has PHASES drawings that repeat for `frames` frames. */
const SCENES = [
  { frames: 16, draw: (phase) => scene({ step: 0, hear: 'computer', phase, notes: ['You hear the computer.', "The phone's music is paused, and its calls stay on the phone."] }) },
  { frames: 4, draw: (phase) => scene({ step: 1, hear: 'computer', phase, volume: [4, 2, 1, 0][phase], press: true, notes: SWITCH_NOTE }) },
  { frames: 4, draw: (phase) => scene({ step: 1, hear: null, phase, volume: 0, press: true, notes: SWITCH_NOTE }) },
  { frames: 8, draw: (phase) => scene({ step: 1, hear: 'phone', phase, volume: 3, press: true, notes: SWITCH_NOTE }) },
  { frames: 16, draw: (phase) => scene({ step: 2, hear: 'phone', phase, music: true, notes: ['Press play on the phone. Its music comes over the cable to your earphones.', 'Everything on the computer is muted, even apps you open later.'] }) },
  { frames: 16, draw: (phase) => scene({ step: 3, hear: 'phone', phase, music: true, popup: true, notes: ['The phone rings, and a popup appears on the computer.', 'Allow answers it here. Reject declines it.'] }) },
  { frames: 20, draw: (phase) => scene({ step: 4, hear: 'phone', phase, call: true, notes: ["The caller's voice comes in, and your voice goes back over the same cable.", "The music is paused, and the phone's own speaker and mic are off."] }) },
  { frames: 16, draw: (phase) => scene({ step: 5, hear: 'phone', phase, cable: false, notes: ['An Android phone notices the lost cable and pauses itself.', 'Your music does not start playing out loud.'] }) },
  { frames: 24, draw: needs },
]

const plain = (canvas) => canvas.cells.map((row) => row.map(([char]) => char).join(''))
const phasesOf = ({ draw }) => Array.from({ length: PHASES }, (_, phase) => draw(phase))

export const frames = SCENES.flatMap((s) => {
  const phases = phasesOf(s).map(plain)
  return Array.from({ length: s.frames }, (_, i) => phases[i % PHASES])
})
export const still = plain(SCENES[4].draw(0)).slice(2, 13).map((line) => line.trimEnd())

/** Splits a row into same-coloured pieces, each placed on the grid so a substituted font cannot shift the rest. */
function pieces(row) {
  const found = []
  row.forEach(([char, color], x) => {
    const last = found.at(-1)
    const isSymbol = char.charCodeAt(0) > 0x7f && !'─│'.includes(char)
    if (char === ' ' && !(last && last.color === color && !last.isSymbol)) return
    if (last && last.color === color && last.x + [...last.text].length === x && !isSymbol && !last.isSymbol) last.text += char
    else if (char !== ' ') found.push({ x, text: char, color, isSymbol })
  })
  return found.map((piece) => ({ ...piece, text: piece.text.trimEnd() }))
}

const CELL = 9, LINE = 19, LEFT = 20, TOP = 62
const escape = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

function rowSVG(row, y, name = '') {
  const spans = pieces(row).map(({ x, text, color }) => {
    const width = [...text].length * CELL
    return `<tspan x="${LEFT + x * CELL}" class="${color}"${text.length > 1 ? ` textLength="${width}"` : ''}>${escape(text)}</tspan>`
  }).join('')
  return spans && `<text y="${TOP + y * LINE}"${name && ` class="${name}"`}>${spans}</text>`
}

function sceneSVG(s) {
  const phases = phasesOf(s)
  return phases[0].cells.map((row, y) => {
    const drawings = phases.map((canvas) => rowSVG(canvas.cells[y], y))
    if (new Set(drawings).size === 1) return drawings[0]
    return phases.map((canvas, phase) => rowSVG(canvas.cells[y], y, `p p${phase}`)).join('')
  }).join('')
}

export function toSVG() {
  const width = LEFT * 2 + WIDTH * CELL, height = TOP + HEIGHT * LINE
  const total = frames.length
  const seconds = (count) => (count * FRAME_MS) / 1000
  let at = 0
  const css = [], groups = []
  SCENES.forEach((s, i) => {
    const from = ((at / total) * 100).toFixed(3), to = (((at + s.frames) / total) * 100).toFixed(3)
    at += s.frames
    css.push(`@keyframes s${i}{${i ? '0%{visibility:hidden}' : ''}${from}%{visibility:visible}${at < total ? `${to}%{visibility:hidden}` : ''}}#s${i}{animation-name:s${i}}`)
    groups.push(`<g id="s${i}" class="s">${sceneSVG(s)}</g>`)
  })
  // Phases are shown by opacity, because a visible child would ignore a hidden scene.
  for (let phase = 0; phase < PHASES; phase++) css.push(`.p${phase}{animation-delay:${-seconds(PHASES - phase) % seconds(PHASES)}s}`)
  const colors = Object.entries(COLORS).map(([name, [hex]]) => `.${name}{fill:${hex}}`).join('')
  const resting = SCENES[4].draw(0).cells.map((row, y) => rowSVG(row, y)).join('')
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" role="img" aria-labelledby="t d">
<title id="t">How StayWired works</title>
<desc id="d">A phone is connected to a computer by a USB-C cable, and wired earphones are plugged into the computer. A switch inside the computer lets either the computer's sound or the phone's sound reach the earphones. One key flips it. In phone mode, an incoming call can be allowed or rejected, and both voices travel over the cable. If the cable is pulled, the phone pauses.</desc>
<style>text{font:15px ui-monospace,SFMono-Regular,Menlo,Consolas,"DejaVu Sans Mono",monospace;white-space:pre}${colors}.key{font-weight:700}.s{visibility:hidden;animation:${seconds(total)}s step-end infinite}.p{opacity:0;animation:p ${seconds(PHASES)}s step-end infinite}@keyframes p{0%{opacity:1}${100 / PHASES}%{opacity:0}}.r{display:none}${css.join('')}@media(prefers-reduced-motion:reduce){.s{display:none}.r{display:inline}}</style>
<rect width="${width}" height="${height}" rx="12" fill="#0d1117"/><rect x=".5" y=".5" width="${width - 1}" height="${height - 1}" rx="11.5" fill="none" stroke="#30363d"/>
<circle cx="22" cy="20" r="6" fill="#ff5f57"/><circle cx="42" cy="20" r="6" fill="#febc2e"/><circle cx="62" cy="20" r="6" fill="#28c840"/><text x="${width / 2}" y="25" text-anchor="middle" class="dim">staywired</text>
${groups.join('\n')}
<g class="r">${resting}</g>
</svg>
`
}

function ansi(canvas) {
  return canvas.cells.map((row) => {
    let line = '', current = null
    for (const [char, color] of row) {
      if (color !== current) { line += `\x1b[${COLORS[color][1]}m`; current = color }
      line += char
    }
    return `${line}\x1b[0m`
  })
}

export async function play(out = process.stdout) {
  if (!out.isTTY || out.columns < WIDTH) {
    out.write(`${still.join('\n')}\n\n${plain(needs()).map((line) => line.trimEnd()).join('\n')}\n`)
    return
  }
  const showCursor = () => out.write('\x1b[?25h')
  process.once('SIGINT', () => { showCursor(); process.exit(130) })
  out.write('\x1b[?25l')
  let first = true
  for (const s of SCENES) {
    const phases = phasesOf(s).map(ansi)
    for (let i = 0; i < s.frames; i++) {
      out.write(`${first ? '' : `\x1b[${HEIGHT}A`}${phases[i % PHASES].join('\n')}\n`)
      first = false
      await new Promise((resolve) => setTimeout(resolve, FRAME_MS))
    }
  }
  showCursor()
}
