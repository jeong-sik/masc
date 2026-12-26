// Writes every sheet as text, and looks for what no sheet may hold. No browser.
import { mkdirSync, writeFileSync } from 'node:fs'
import { unnamed } from '../src/names.ts'
import { factsOf } from './facts.ts'
import { hearth } from './hearth.ts'
import { letter } from './letter.ts'
import { givenAt } from './list.ts'
import { strata } from './strata.ts'

const designs = { strata, hearth, letter }, out = process.argv[2]!
mkdirSync(out, { recursive: true })
for (const given of givenAt(new URL('./foundations', import.meta.url).pathname)) for (const [name, make] of Object.entries(designs)) {
  const facts = factsOf(given.foundation, given.values), asked = { lang: 'ko', words: [] }, html = make(facts, asked)
  writeFileSync(`${out}/${name}-${given.name}.html`, html)
  const wrong = [...new Set([...html.matchAll(/undefined|NaN|Infinity|\[object/g)].map(m => m[0]))], lost = unnamed(html, given.foundation), again = make(facts, asked) === html
  console.log(name.padEnd(7), given.name.padEnd(12), `${given.foundation.definitions.length} names`, `${html.length} letters`, facts.areas.length, 'areas', wrong.join(' '), lost.length ? `no value: ${lost.join(' ')}` : '', again ? '' : 'NOT THE SAME TWICE')
}
