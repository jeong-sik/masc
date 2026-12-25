// Writes data/fonts.json: the families Google Fonts serves, with what each
// can draw. Run it again to take in new ones.
//
//   node tools/design/scripts/fonts-table.ts
import { writeFile } from 'node:fs/promises'

interface Family {
  family: string; category: string; subsets: string[]
  fonts: Record<string, unknown>
  axes: { tag: string; min: number; max: number }[]
}

const answer = await fetch('https://fonts.google.com/metadata/fonts')
if (!answer.ok) throw new Error(`the list of fonts answered ${answer.status}`)
const { familyMetadataList } = JSON.parse((await answer.text()).replace(/^\)\]\}'\n?/, '')) as { familyMetadataList: Family[] }
const rows = familyMetadataList.map(({ family, category, subsets, fonts, axes }) => {
  const cuts = Object.keys(fonts), upright = cuts.filter(c => !c.endsWith('i')), ranges = axes.filter(a => ['opsz', 'wdth', 'wght'].includes(a.tag))
  return [family, category.toLowerCase(), subsets.includes('korean') ? 1 : 0, cuts.some(c => c.endsWith('i')) ? 1 : 0,
    upright.map(Number), Object.fromEntries(ranges.map(a => [a.tag, [a.min, a.max]]))]
}).sort((a, b) => (String(a[0]) < String(b[0]) ? -1 : 1))
await writeFile(new URL('../data/fonts.json', import.meta.url), `[\n${rows.map(r => JSON.stringify(r)).join(',\n')}\n]\n`)
console.log(`${rows.length} families`)
