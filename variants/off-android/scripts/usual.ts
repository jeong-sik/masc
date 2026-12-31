// Counts how usual each habit is, and writes data/usual.json. Models change, so
// a new sample is due every three months. Once this one is older than six, every
// drawing says so.
//
//   node scripts/usual.ts                   counts the pages of usual-pages.json
//   node scripts/usual.ts ai FOLDER...      reads the pages that models drew anew, and counts
//   node scripts/usual.ts human FOLDER...   the same with the pages that people made
//
// A folder holds what `cli.ts draw PAGE --frames 390,1440 --out FOLDER` leaves
// beside its pictures, one file for each page.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { PHONE } from '../src/frames.ts'
import { habitsOf, type Looked } from '../src/habits.ts'
import { counted, type Sample } from '../src/usual.ts'

const PAGES = new URL('usual-pages.json', import.meta.url), TABLE = new URL('../data/usual.json', import.meta.url)
const [which, ...folders] = process.argv.slice(2)
if (which !== undefined && ((which !== 'ai' && which !== 'human') || !folders.length)) throw new Error('write ai or human, and the folders of its drawings')

const files = (await Promise.all(folders.map(async folder => (await readdir(folder)).filter(file => file.endsWith('.json')).sort().map(file => join(folder, file))))).flat()
const read = await Promise.all(files.map(async file => {
  const { shown } = JSON.parse(await readFile(file, 'utf8')) as { readonly shown: readonly Looked[] }
  const at = (fits: (width: number) => boolean) => {
    const seen = shown.find(({ frame }) => fits(frame.width))
    if (!seen) throw new Error(`${file} was not drawn at both widths`)
    const { has, lacks } = habitsOf(seen)
    return { has: has.map(({ key }) => key), lacks }
  }
  return { page: basename(file, '.json'), narrow: at(width => width < PHONE), wide: at(width => width >= PHONE) }
}))

const before = JSON.parse(await readFile(PAGES, 'utf8')) as Sample
const sample: Sample = which === undefined ? before : { ...before, measured_at: new Date().toISOString().slice(0, 10), [which]: { ...before[which], not_read: [], pages: read } }
const onOneLine = (value: unknown): string => JSON.stringify(value, null, 1).replace(/\n\s*/g, ' ')
/** A page and a habit take one line each, so that a change shows which of them it is about. */
function inLines(value: unknown, indent = ''): string {
  if (typeof value !== 'object' || value === null) return JSON.stringify(value)
  if (Array.isArray(value)) return value.some(one => typeof one === 'object') ? `[\n${value.map(one => `${indent}  ${onOneLine(one)}`).join(',\n')}\n${indent}]` : onOneLine(value)
  return `{\n${Object.entries(value).map(([name, one]) => `${indent}  ${JSON.stringify(name)}: ${inLines(one, `${indent}  `)}`).join(',\n')}\n${indent}}`
}
await writeFile(PAGES, `${inLines(sample)}\n`)
await writeFile(TABLE, `${inLines(counted(sample))}\n`)
console.log(`${sample.ai.pages.length} pages that models drew, ${sample.human.pages.length} that people made`)
