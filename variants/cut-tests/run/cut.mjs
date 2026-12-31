// Takes a piece of a file away, which has to be there once.
import { readFileSync, writeFileSync } from 'node:fs'
const [file, was, is = ''] = process.argv.slice(2), text = readFileSync(file, 'utf8'), times = text.split(was).length - 1
if (times !== 1) { console.log(`there ${times} times in ${file}: ${was}`); process.exit(3) }
writeFileSync(file, text.replace(was, () => is))
