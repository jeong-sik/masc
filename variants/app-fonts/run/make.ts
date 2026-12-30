// The files for apps of many families: which of them cannot be made, how long each takes, and all that were made for whoever checks them.
import { mkdirSync, writeFileSync } from 'node:fs'
import { families, type Family } from '../src/faces.ts'
import { openFetcher } from '../src/fetch.ts'
import { openFonts, withCustomFound } from '../src/fonts.ts'
import type { Screen } from '../src/native/screen.ts'
import { dressed } from '../src/native/typeface.ts'

const [, , fontsAt = '', made = '', out = ''] = process.argv
mkdirSync(made, { recursive: true })
const all = [...new Set(families.values())], chosen = all.filter((f, i) => f.korean || f.open || f.axes.opsz || (f.axes.wdth && i % 4 === 0) || i % 20 === 0)
console.log(`${all.length} families, ${chosen.length} of them here: ${chosen.filter(f => f.korean).length} Korean, ${chosen.filter(f => f.axes.opsz).length} drawn for sizes, ${chosen.filter(f => f.axes.wdth).length} with widths, ${chosen.filter(f => !Object.keys(f.axes).length).length} that do not vary`)
const folder = openFonts(fontsAt), fetcher = openFetcher(folder), finder = withCustomFound(folder, [])
const each = async <T>(some: readonly T[], most: number, does: (one: T) => Promise<void>) => { const left = [...some]; await Promise.all(Array.from({ length: most }, async () => { for (let one = left.shift(); one !== undefined; one = left.shift()) await does(one) })) }
const missing: string[] = [], failed: string[] = [], times: { family: string; ms: number; mb: number }[] = [], list: unknown[] = []
await each(chosen, 8, async ({ family }) => { for (const { why } of await fetcher.bring({ stacks: [[family]], letters: new Set(['A']), weights: [400, 700], italic: false } as never)) missing.push(`${family}: ${why}`) })
console.log(`missing ${missing.length}`, missing.slice(0, 12))
const TEXT = '아침 여덟 시 Bread 4,500'
const screenOf = ({ family }: Family, weight: number): Screen => ({
  frame: { width: 390, height: 844, dark: false }, lang: 'ko', ground: '#ffffff', over: [], under: [],
  body: { is: 'words', over: [], under: [], runs: [{ text: TEXT, type: { families: [family], size: 16, weight, stretch: 1, italic: false, lead: 24, tracking: 0, ink: '#000000', lined: undefined, even: false } }] },
}) as unknown as Screen
// One after the other in one program, as the add-on has it for days.
for (const one of chosen.filter(({ family }) => !missing.some(m => m.startsWith(`${family}:`)))) for (const weight of [400, 700]) {
  const from = performance.now()
  try {
    const { faces, lost } = await dressed(screenOf(one, weight), finder)
    for (const face of faces.values()) {
      writeFileSync(`${made}/${face.file}`, face.font.bytes)
      list.push({ family: one.family, weight, file: face.file, postscript: face.postscript, tall: face.tall, made: face.isMade })
      times.push({ family: `${one.family} ${weight}`, ms: Math.round(performance.now() - from), mb: Math.round(face.font.bytes.length / 1e5) / 10 })
    }
    if (!faces.size) failed.push(`${one.family} ${weight}: no file, ${JSON.stringify(lost)}`)
  } catch (problem) { failed.push(`${one.family} ${weight}: ${problem instanceof Error ? problem.stack?.split('\n').slice(0, 3).join(' | ') : problem}`) }
}
writeFileSync(`${out}/list.json`, JSON.stringify(list))
console.log(`made ${list.length}, failed ${failed.length}`); for (const one of failed.slice(0, 40)) console.log('  ', one)
const slow = times.toSorted((a, b) => b.ms - a.ms); console.log('slowest', JSON.stringify(slow.slice(0, 12))); console.log('largest', JSON.stringify(times.toSorted((a, b) => b.mb - a.mb).slice(0, 12)))
console.log(`half of them within ${slow[slow.length >> 1]?.ms}ms; the program holds ${Math.round(process.memoryUsage().rss / 1e6)} MB`)
