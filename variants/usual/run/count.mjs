import { readFileSync } from 'node:fs'
const [one, other] = process.argv.slice(2).map(f => JSON.parse(readFileSync(f, 'utf8')))
for (const at of ['narrow', 'wide']) {
  const keys = [...new Set([...one[at], ...other[at]].flat())], n = (t, k) => t[at].filter(row => row.includes(k)).length
  console.log(`== ${at}: of ${one[at].length} pages that nobody asked to look like anything, and of ${other[at].length} that were asked to be distinctive`)
  for (const k of keys.sort((a, b) => n(one, b) - n(one, a))) console.log(String(n(one, k)).padStart(3), String(n(other, k)).padStart(3), k)
}
