// A sheet for a foundation that has no page: what was decided and what was
// handed over stand on it, and it asks for nothing that no line decides.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Decided } from '../src/carry/decided.ts'
import { cssName, cssValue } from '../src/css.ts'
import { unnamed } from '../src/names.ts'
import { beside, DESIGNS, isJudged, pageFor, specimen } from '../src/specimen.ts'
import { screenOf } from '../src/values.ts'
import { door, kiln, lines, loft, palette, quay } from './kiln.ts'

const WORDS = ['Three teams are still out', 'Dolly walks the ridge since four'], asked = { lang: 'en', words: WORDS }
/** What a person reads of a sheet. A name can go on in a new line after each of its dots. */
const readOn = (sheet: string) => sheet.replace(/<style>[^]*?<\/style>/, ' ').replaceAll('<wbr>', '').replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ')
const lacking = (sheet: string, { read }: Decided) => { const said = readOn(sheet), words = new Set(said.split(' ')); return [...[read.name, ...read.definitions.map(d => d.name)].filter(name => !words.has(name)), ...WORDS.filter(w => !said.includes(w))] }

test('every name and every handed word stands on the sheet, however little is decided', () => {
  for (const one of [kiln, quay, loft, palette, lines, door]) for (const design of DESIGNS) {
    const sheet = specimen(one, asked, design), at = `${one.read.name}, ${design}`
    assert.deepEqual(lacking(sheet, one), [], at)
    assert.deepEqual(unnamed(sheet, one.read), [], at)
  }
})

test('foundations beside each other keep their own values', () => {
  const some = [kiln, quay, loft], sheet = beside(some, asked)
  for (const one of some) assert.deepEqual(lacking(sheet, one), [], one.read.name)
  // It is drawn without a foundation, since it has several.
  assert.deepEqual(unnamed(sheet, undefined), [])
  const rules = sheet.split(/^\.w\d \{$/m).slice(1)
  assert.equal(rules.length, some.length)
  for (const [i, { read, values }] of some.entries()) for (const [name, { light }] of values) {
    assert.ok(rules[i]?.includes(`${cssName(name)}: ${cssValue(light, screenOf(values))};`), `${name} of ${read.name}`)
  }
})

test('a specimen stands for a page as long as nobody has written one', () => {
  const written = { html: '<p>Bread</p>' }, blank = { html: ' \n' }, { html, specimen: isNone } = pageFor(blank, kiln, 'en')
  assert.deepEqual([isNone, lacking(html, kiln)], [true, WORDS])
  assert.equal(pageFor(written, kiln, 'en'), written)
  assert.equal(pageFor(blank, undefined, 'en'), blank)
})

test('a specimen is held to the promises that its colours can keep, and not to those of a page', () => {
  assert.deepEqual(kiln.read.promises.filter(isJudged).map(p => p.measure), ['contrast', 'area'])
})
