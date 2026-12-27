// Fills in data/open-fonts.json: families that everybody may use, cut down and
// hand on, and that Google Fonts does not list. A family is entered by hand,
// with its names and its addresses, once its licence has been read there. This
// script reads the files and writes what they are: their hashes, their weights
// and how tall their letters are. The engine refuses a file with another hash.
//
// Three of them stood in that list once. Pages are still written with their
// names, and Google still serves the old files for them. What the list has
// instead are other fonts: at weight 400 Source Serif 4 is 12% wider at 8px and
// 9% narrower at 60px, and capitals of Big Shoulders are 17% wider at 10px and
// 11% at 40px. Source Sans 3 stands 0.04em higher in its line.
//
//   node tools/design/scripts/open-fonts-table.ts
import { createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { levelOf } from '../src/level.ts'
import { type Font, glyphOf, openFont, weightRangeOf } from '../src/sfnt.ts'

const TABLE = new URL('../data/open-fonts.json', import.meta.url), PATIENCE = 300_000, REGULAR = 400
const HUNDREDS = [100, 200, 300, 400, 500, 600, 700, 800, 900, 1000]
/** Of one commit. A branch and the newest release have another file one day. */
const STAYS = /^https:\/\/raw\.githubusercontent\.com\/[^/]+\/[^/]+\/[0-9a-f]{40}\//

interface Entered {
  family: string; also?: string[]; category: string
  /** Of a font that stands at another weight until it varies, `regular` is the file to measure. */
  open: { files: { from: string }[]; regular?: string; licence: { from: string }[] }
}

async function read(from: string): Promise<Buffer> {
  if (!STAYS.test(from)) throw new Error(`${from} is not the address of a commit, so what lies there can change`)
  const answer = await fetch(from, { signal: AbortSignal.timeout(PATIENCE) })
  if (!answer.ok) throw new Error(`${from} answered ${answer.status}`)
  return Buffer.from(await answer.arrayBuffer())
}
const hash = (data: Buffer) => createHash('sha256').update(data).digest('hex')
const weightAtRest = ({ bytes, tables }: Font) => bytes.readUInt16BE(tables.get('OS/2')! + 4)
/** The first bit of what a font says of its style. */
const leans = ({ bytes, tables }: Font) => (bytes.readUInt16BE(tables.get('OS/2')! + 62) & 1) === 1

const entered = JSON.parse(await readFile(TABLE, 'utf8')) as Entered[]
const rows = await Promise.all(entered.map(async ({ family, also, category, open: { files, regular, licence } }) => {
  const fonts = await Promise.all(files.map(async ({ from }) => { const data = await read(from); return { from, data, font: openFont(data) } }))
  const ranges = fonts.map(({ font }) => weightRangeOf(font).split(' ').map(Number)), [first] = fonts, varies = ranges.find(range => range.length > 1)
  const measured = regular ? openFont(await read(regular)) : fonts.map(f => f.font).find(font => weightAtRest(font) === REGULAR && !leans(font))
  if (!first || !measured) throw new Error(`${family} has no file that stands at ${REGULAR}, so its letters cannot be measured. Name one as "regular"`)
  return {
    family, also, category, korean: glyphOf(first.font, '가') > 0, italic: fonts.some(({ font }) => leans(font)),
    weights: HUNDREDS.filter(w => ranges.some(([low, high = low]) => low! <= w && w <= high!)), axes: varies ? { wght: varies } : {}, level: levelOf(measured),
    open: {
      files: fonts.map(({ from, data, font }, i) => ({ weight: ranges[i]!.join(' '), italic: leans(font) || undefined, from, sha256: hash(data) })), regular,
      licence: await Promise.all(licence.map(async ({ from }) => ({ from, sha256: hash(await read(from)) }))),
    },
  }
}))
// What holds nothing further stands on one line.
await writeFile(TABLE, `${JSON.stringify(rows, null, 2).replace(/[[{][^[\]{}]+[\]}]/g, inner => inner.replace(/\s+/g, ' '))}\n`)
console.log(`${rows.length} families, ${rows.flatMap(r => r.open.files).length} files`)
