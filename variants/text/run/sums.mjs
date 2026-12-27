// How often a change was told as somebody else's, over all kinds of pages that the model laid out.
//   node run/sums.mjs MODELLED.txt
import { readFileSync } from 'node:fs'
const text = readFileSync(process.argv[2], 'utf8'), sum = all => [...all].reduce((n, m) => n + Number(m[1]), 0)
const answers = sum(text.matchAll(/^(\d+) answers, \d+ refused, \d+ of the sheet/gm))
const told = (whose, as) => sum(text.matchAll(new RegExp(`${whose} told as ${as}:[^\\n]*?['"\`]: (\\d+)`, 'g')))
console.log(`two at once: ${answers} answers; ours told as theirs ${told('ours', 'theirs')}, theirs told as ours ${told('theirs', 'ours')}`)
