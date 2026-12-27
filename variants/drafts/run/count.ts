// Counts, for each arm of an experiment, the habits that models draw unasked and the promises of the house that are broken.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { habitsOf, usualOf } from '../src/habits.ts'
import { verdictOf } from '../src/verdict.ts'
const folder = process.argv[2]!, names = (await readdir(folder)).filter(n => /^[a-z]+-[a-z]+$/.test(n)).sort()
interface Row { arm: string; key: string; usual: string[]; broken: string[] }
const rows: Row[] = []
for (const name of names) {
  const [arm = '', key = ''] = name.split('-'), made = JSON.parse(await readFile(`${folder}/${name}/${name}.json`, 'utf8'))
  const usual = new Set<string>(), broken: string[] = []
  for (const seen of made.shown) for (const { key } of usualOf(habitsOf(seen), seen.frame, () => false)?.habits ?? []) usual.add(key)
  for (const { text, low, high, readings } of made.bounds) {
    const verdict = verdictOf({ ...(low ? { low } : {}), ...(high ? { high } : {}) }, readings.filter((r: { meant?: string }) => r.meant === undefined))
    if (verdict.kind === 'broken') broken.push(...verdict.by.map(r => `${text}: ${r.say}`))
  }
  rows.push({ arm, key, usual: [...usual], broken })
}
await writeFile(`${folder}/counted.json`, JSON.stringify(rows, null, 1))
const mean = (all: readonly number[]) => (all.reduce((a, b) => a + b, 0) / all.length).toFixed(2)
for (const arm of ['plain', 'tasteful', 'guided', 'worked']) {
  const own = rows.filter(r => r.arm === arm)
  if (own.length) console.log(`${arm}: ${own.length} pages, habits ${mean(own.map(r => r.usual.length))}, broken ${mean(own.map(r => r.broken.length))}`)
}
for (const { arm, key, usual, broken } of rows) console.log(`\n${arm} ${key}\n  habits ${usual.length}: ${usual.join(', ')}\n  broken ${broken.length}${broken.map(b => `\n    ${b.slice(0, 200)}`).join('')}`)
