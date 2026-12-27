// What is said of a foundation that was read off something is short, whatever
// was read. What it leaves out is counted, and stands in the whole beside it.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { answerOf } from '../src/lift/account.ts'
import { tellAll, type Told } from '../src/lift/told.ts'
import { decided } from './decided.ts'

/** What one answer to a Keeper has room for, beside what it tells of the drawing. */
const ROOM = 8_000
const many = <T>(n: number, one: (i: number) => T): T[] => Array.from({ length: n }, (_, i) => one(i))
const SMALL = `foundation bread "a bakery"
colour
  paper = #f7f0e6  because the colour of flour
  ink   = #2a211b
space
  gap = 24px
keep contrast(ink, paper) >= 7
`
const HOUSE = `foundation house
colour
  paper = #ffffff | dark: #111111
  accent.ink = #ffffff
${many(9, hue => many(130, step => `  hue-${'abcdefghi'[hue]}.${step} = #${(hue * 4096 + step * 16).toString(16).padStart(6, '0')}  because it is told apart from the one beside it`).join('\n')).join('\n')}
space
  gap = 24px
  pad.small = 4px
`

test('a foundation that fits is said as it is written, and one of a whole system by what matters and by numbers', () => {
  const words = many(700, i => `--층-${i}-${'깊이'.repeat(i % 40)}`), told = [...tellAll(words, 'dropped', 'They have no place here.', 'custom properties'), ...many(200, i => tellAll([`.card-${i}`], 'approximated', `It wears ${i} of them.`)).flat()]
  const all: readonly (readonly [source: string, more: readonly Told[]])[] = [[SMALL, []], [SMALL, told], [HOUSE, []], [HOUSE, told]]
  for (const [source, more] of all) {
    const { read } = decided(source), { foundation = '', say, lost } = answerOf({ from: 'css', read, sheet: undefined, told: more }), text = say.join('\n')
    assert.ok(Buffer.byteLength(text) <= ROOM, `${Buffer.byteLength(text)} bytes`)
    assert.deepEqual(decided(foundation).read.definitions.map(d => d.because), read.definitions.map(d => d.because))
    assert.deepEqual(lost.map(l => l.what), more.map(({ kind, what }) => `${kind ? `${kind}: ` : ''}${what.join(', ')}`))
    // Every name is there with its value, or is counted.
    const shown = say.filter(line => /^ {2}[\w.-]+ += /.test(line)), counted = say.flatMap(line => { const [, names, begin] = /^ {2}\w+, (\d+): (.*)$/.exec(line) ?? []; return names && begin ? [{ names: Number(names), begin }] : [] })
    assert.equal(shown.length + counted.reduce((sum, { names }) => sum + names, 0), read.definitions.length, text)
    for (const { names, begin } of counted) assert.equal(begin.split(', ').reduce((sum, part) => sum + Number(/ (\d+)(?: others)?$/.exec(part)?.[1] ?? 1), 0), names, begin)
    if (source === SMALL) assert.ok(text.startsWith(SMALL.trimEnd()), text)
    else for (const name of ['paper', 'accent.ink', 'gap', 'pad.small']) assert.ok(shown.some(line => line.startsWith(`  ${name} `)), `${name} is not in\n${text}`)
  }
})
