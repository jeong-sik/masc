// Writes the first half of data/usual.json: what pages have in common that
// models drew. It reads the facts that `cli.ts draw PAGE --frames 390,1440
// --out FOLDER` leaves beside its pictures, one file for each page.
//
//   node scripts/usual.ts FOLDER...
//
// The pages of December 2026 are 64: eight briefs, four Claude models, half of
// them asked to be distinctive.
//
// The other half, of pages that people made, is kept as it is. It was read once,
// at 390 and 1280, from 60 pages of 2014 to 2026: essays, shops, prices, tools,
// museums, 17 of them Korean. A serif in a face that no table names and what is
// set at a tilt were counted by eye. Dashed lines and pictures beside a title
// were not read, so they are not there and nothing is told of them.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import table from '../data/usual.json' with { type: 'json' }
import { habitsOf, type Looked, type Usual } from '../src/habits.ts'

const folders = process.argv.slice(2), FRAMES = { narrow: 390, wide: 1440 }
if (!folders.length) throw new Error('name the folders of the drawings')

const files = (await Promise.all(folders.map(async folder => (await readdir(folder)).filter(file => file.endsWith('.json')).sort().map(file => join(folder, file))))).flat()
const drawings = await Promise.all(files.map(async file => {
  const { shown } = JSON.parse(await readFile(file, 'utf8')) as { readonly shown: readonly Looked[] }
  return (width: number) => { const seen = shown.find(s => s.frame.width === width); if (!seen) throw new Error(`${file} was not drawn at ${width}`); return habitsOf(seen).map(h => h.key) }
}))
const rows = (width: number) => drawings.map(at => `      ${JSON.stringify(at(width))}`).join(',\n'), { people }: Usual = table
await writeFile(new URL('../data/usual.json', import.meta.url), `{
  "models": {
    "narrow": [
${rows(FRAMES.narrow)}
    ],
    "wide": [
${rows(FRAMES.wide)}
    ]
  },
  "people": {
    "of": ${people.of},
    "narrow": ${JSON.stringify(people.narrow)},
    "wide": ${JSON.stringify(people.wide)}
  }
}
`)
console.log(`${drawings.length} pages`)
