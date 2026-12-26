// Keeps of a drawing what its habits are read from.
import { readFileSync, writeFileSync } from 'node:fs'
const [from, to] = process.argv.slice(2), { shown, fonts, usual, habits } = JSON.parse(readFileSync(from, 'utf8'))
writeFileSync(to, JSON.stringify({ fonts, usual, habits, shown: shown.map(({ frame, whole, facts, palette, counts, worn }) => ({ frame, whole, facts, palette, counts, worn: { dresses: worn.dresses, looks: Object.fromEntries(Object.entries(worn.looks).map(([at, { dress }]) => [at, { dress }])) } })) }))
