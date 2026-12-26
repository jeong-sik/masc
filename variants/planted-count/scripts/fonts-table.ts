// Writes data/fonts.json: the families Google Fonts serves, with what each
// can draw and how tall its letters are. Run it again to take in new ones.
// The rows that are already there keep their measures.
//
//   node tools/design/scripts/fonts-table.ts
import { readFile, writeFile } from 'node:fs/promises'
import { CAPITAL, type Level, levelOf, SYLLABLES } from '../src/level.ts'
import { openFont } from '../src/sfnt.ts'

interface Listed {
  family: string; category: string; subsets: string[]
  fonts: Record<string, unknown>
  axes: { tag: string; min: number; max: number }[]
}
type Row = [family: string, category: string, korean: 0 | 1, italic: 0 | 1, weights: number[], axes: Record<string, [number, number]>, level: number[] | null]

const AT_ONCE = 8, REGULAR = 400, PATIENCE = 60_000
const TABLE = new URL('../data/fonts.json', import.meta.url)

const get = async (url: string): Promise<Response> => {
  const answer = await fetch(url, { signal: AbortSignal.timeout(PATIENCE) })
  if (!answer.ok) throw new Error(`${url} answered ${answer.status}`)
  return answer
}

/** Reads the sample letters alone, which the service sends to a plain client as TrueType. */
async function measure(family: string, weights: readonly number[], korean: boolean): Promise<Level | undefined> {
  const [weight] = weights.toSorted((a, b) => Math.abs(a - REGULAR) - Math.abs(b - REGULAR)), style = weight === undefined ? `ital,wght@1,${REGULAR}` : `wght@${weight}`
  const css = await (await get(`https://fonts.googleapis.com/css2?family=${encodeURIComponent(family)}:${style}&text=${encodeURIComponent((korean ? SYLLABLES : '') + CAPITAL)}`)).text()
  const url = /url\((https:[^)]+)\)/.exec(css)?.[1]
  if (!url) throw new Error('no font came')
  return levelOf(openFont(Buffer.from(await (await get(url)).arrayBuffer())))
}

const before = new Map((JSON.parse(await readFile(TABLE, 'utf8')) as Row[]).map(row => [row[0], row[6]]))
const { familyMetadataList } = JSON.parse((await (await get('https://fonts.google.com/metadata/fonts')).text()).replace(/^\)\]\}'\n?/, '')) as { familyMetadataList: Listed[] }
const rows = familyMetadataList.map(({ family, category, subsets, fonts, axes }): Row => {
  const cuts = Object.keys(fonts), upright = cuts.filter(c => !c.endsWith('i')), ranges = axes.filter(a => ['opsz', 'wdth', 'wght'].includes(a.tag))
  return [family, category.toLowerCase(), subsets.includes('korean') ? 1 : 0, cuts.some(c => c.endsWith('i')) ? 1 : 0,
    upright.map(Number), Object.fromEntries(ranges.map(a => [a.tag, [a.min, a.max]])), before.get(family) ?? null]
}).sort((a, b) => (a[0] < b[0] ? -1 : 1))

const write = () => writeFile(TABLE, `[\n${rows.map(r => JSON.stringify(r)).join(',\n')}\n]\n`)
const left = rows.filter(r => !r[6]).sort((a, b) => b[2] - a[2]), all = left.length
await Promise.all(Array.from({ length: AT_ONCE }, async () => {
  for (let row = left.shift(); row; row = left.shift()) {
    try {
      const level = await measure(row[0], row[4], !!row[2])
      row[6] = level ? [level.hangul, level.capital, level.middle] : null
    } catch (problem) { console.log(`${row[0]}: ${problem instanceof Error ? problem.message : String(problem)}`) }
    const done = all - left.length
    if (done % 200 === 0) { await write(); console.log(`${done} of ${all}`) }
  }
}))
await write()
console.log(`${rows.length} families, ${rows.filter(r => !r[6]).length} of them without a measure`)
