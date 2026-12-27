// A sheet for a foundation that has no page: what was decided stands on it, and
// it asks for nothing that no line decides.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Decided } from '../src/carry/decided.ts'
import { unnamed } from '../src/names.ts'
import { isJudged, pageFor } from '../src/specimen.ts'
import { door, kiln, lines, palette, quay } from './kiln.ts'

const BLANK = { html: ' \n' }
/** The names that a person does not find on a sheet. One can go on in a new line after each of its dots. */
function lacking(sheet: string, { read }: Decided): string[] {
  const words = new Set(sheet.replace(/<style>[^]*?<\/style>/, ' ').replaceAll('<wbr>', '').replace(/<[^>]*>/g, ' ').split(/\s+/))
  return [read.name, ...read.definitions.map(d => d.name)].filter(name => !words.has(name))
}

test('every name stands on the sheet, however little is decided', () => {
  for (const one of [kiln, quay, palette, lines, door]) {
    const { html } = pageFor(BLANK, one, 'en')
    assert.deepEqual(lacking(html, one), [], one.read.name)
    assert.deepEqual(unnamed(html, one.read), [], one.read.name)
  }
})

test('a specimen stands for a page as long as nobody has written one', () => {
  const written = { html: '<p>Bread</p>' }
  assert.equal(pageFor(BLANK, kiln, 'en').specimen, true)
  assert.equal(pageFor(written, kiln, 'en'), written)
  assert.equal(pageFor(BLANK, undefined, 'en'), BLANK)
})

test('a specimen is held to the promises that its colours can keep, and not to those of a page', () => {
  assert.deepEqual(kiln.read.promises.filter(isJudged).map(p => p.measure), ['contrast', 'area'])
})
