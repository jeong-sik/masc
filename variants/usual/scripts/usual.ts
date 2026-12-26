// Writes data/usual.json: what pages have in common that models drew when
// nobody said anything about their looks. It reads the facts that
// `cli.ts draw PAGE --frames 390,1440 --out FOLDER` leaves beside its pictures,
// one file for each page.
//
//   node scripts/usual.ts FOLDER "four Claude models in December 2026"
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { habitsOf, type Looked, type Usual } from '../src/habits.ts'

const [folder, pages] = process.argv.slice(2)
if (!folder || !pages) throw new Error('name the folder of the drawings, and say whose pages they are and when they were made')

const FRAMES = { narrow: 390, wide: 1440 }
const drawings = await Promise.all((await readdir(folder)).filter(file => file.endsWith('.json')).sort().map(async file => {
  const { shown } = JSON.parse(await readFile(join(folder, file), 'utf8')) as { readonly shown: readonly Looked[] }
  return (width: number) => { const seen = shown.find(s => s.frame.width === width); if (!seen) throw new Error(`${file} was not drawn at ${width}`); return habitsOf(seen).map(h => h.key) }
}))
const table: Usual = { pages, narrow: drawings.map(at => at(FRAMES.narrow)), wide: drawings.map(at => at(FRAMES.wide)) }
const rows = (list: Usual['wide']) => list.map(row => `    ${JSON.stringify(row)}`).join(',\n')
await writeFile(new URL('../data/usual.json', import.meta.url), `{\n  "pages": ${JSON.stringify(pages)},\n  "narrow": [\n${rows(table.narrow)}\n  ],\n  "wide": [\n${rows(table.wide)}\n  ]\n}\n`)
console.log(`${drawings.length} pages`)
