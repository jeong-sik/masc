// held.mjs QUOTED SAID… : each line that a text quotes has to stand in what the engine said, letter for letter but for the room before and after it.
import { readFileSync } from 'node:fs'
const [quoted, ...said] = process.argv.slice(2), lines = path => readFileSync(path, 'utf8').split('\n').map(line => line.trim()).filter(Boolean)
const all = new Set(said.flatMap(lines)), missing = lines(quoted).filter(line => !all.has(line))
for (const line of missing) console.log(`NOT SAID: ${line}`)
console.log(`${lines(quoted).length - missing.length} of ${lines(quoted).length} quoted lines were said`)
process.exitCode = missing.length ? 1 : 0
