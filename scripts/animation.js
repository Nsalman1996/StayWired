import { writeFileSync } from 'node:fs'
import { toSVG } from '../lib/animation.js'

writeFileSync(new URL('../docs/how-it-works.svg', import.meta.url), toSVG())
