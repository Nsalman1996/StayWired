import { readFileSync, writeFileSync } from 'node:fs'
import { still, toSVG } from '../lib/animation.js'

const file = (path) => new URL(`../${path}`, import.meta.url)
writeFileSync(file('docs/how-it-works.svg'), toSVG())

const readme = readFileSync(file('README.md'), 'utf8')
const drawing = /(<!-- drawing -->\n```\n)[\s\S]*?(\n```\n<!-- \/drawing -->)/
if (!drawing.test(readme)) throw new Error('README.md has no drawing block')
writeFileSync(file('README.md'), readme.replace(drawing, (_, open, close) => `${open}${still.join('\n')}${close}`))
