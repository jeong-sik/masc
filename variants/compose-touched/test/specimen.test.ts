// A sheet for a foundation that has no page: what was decided stands on it, and
// it asks for nothing that no line decides.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Decided } from '../src/carry/decided.ts'
import { unnamed } from '../src/names.ts'
import { isJudged, pageFor } from '../src/specimen.ts'
import { crowdedIn } from '../src/specimen/crowded.ts'
import { decided } from './decided.ts'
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

test('colophon entries on one line share one row height across mixed scripts', () => {
  const { html } = pageFor(BLANK, kiln, 'en')
  assert.match(html, /\.facet p \{ display: flex; flex-wrap: wrap; gap: 0 1\.4em \}/)
  assert.doesNotMatch(html, /\.entry \{ display: inline-block/)
})

test('each text in a lead that is told gets the room that its own letters take, and one that has it keeps the lead', () => {
  const week = decided(`foundation week
type
  title.lead = 0.92
  text.lead  = 1.05
scale
  title.size = 80px
  text.size  = 28px`)
  // How far letters of Dongle reach from the middle of their line, in em. Of the second text one stroke touches another, which is not told.
  const texts = [
    { at: 'p:1', style: 's-text-size', size: 28, lead: 1.05, above: 0.58, below: 1.08, touches: 6 },
    { at: 'p:2', style: 's-in-title-face', size: 28, lead: 1.05, above: 0.49, below: 1.08, touches: 0.5 },
    { at: 'h2', style: 's-as-heading', size: 28, lead: 0.92, above: 0.58, below: 0.91, touches: 9 },
    { at: 'h1', style: 's-title-size', size: 80, lead: 0.92, above: 0.43, below: 0.39, touches: 0 },
  ]
  const lines = texts.flatMap(({ at, size, lead, above, below }, block) => [0, 1].map(row => {
    const y = 1000 * block + row * lead * size
    return { at, block, row, y, h: 1.2 * size, area: 1, ink: { x: 0, y: y + (0.6 - above) * size, w: 100, h: (above + below) * size } }
  }))
  const leads = crowdedIn({
    facts: { blocks: texts, lines, meetings: texts.flatMap(({ touches }, i) => (touches ? [{ upper: 2 * i, lower: 2 * i + 1 }] : [])) },
    worn: { looks: Object.fromEntries(texts.map(({ at, style }) => [at, { attributes: { class: style } }])) },
    measured: texts.map(({ at, touches }) => ({ check: 'tight', value: [touches * 10, 1000], like: at })),
  }, new Map(), week)
  for (const { style, above, below } of texts.slice(0, 3)) assert.ok((leads?.get(style)?.lead ?? 0) > above + below, style)
  assert.equal(leads?.has('s-title-size'), false)
})
