// What a drawing is to a toolkit that knows no SVG: plain shapes, and an end.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawnFrom } from '../src/native/drawn.ts'
import { roomOf, type Step } from '../src/native/strokes.ts'

const drawn = (inside: string) => drawnFrom(`<svg viewBox="0 0 40 40" width="80" height="80">${inside}</svg>`)

test('a drawing comes to an end, however often it draws itself or something else again', () => {
  // Two that stand in each other: a browser draws neither within itself.
  const knot = drawn('<g id="one"><path d="M0 0h1"/><use href="#two"/><use href="#two"/></g><g id="two"><path d="M0 1h1"/><use href="#one"/></g>')
  assert.deepEqual([knot.shapes?.map(({ path }) => path), knot.lost], [['M0 0h1', 'M0 1h1', 'M0 1h1', 'M0 1h1', 'M0 0h1'], []])
  // Each of these draws the next one twice, so that the last is asked for a thousand million times.
  const many = Array.from({ length: 30 }, (_, i) => `<g id="g${i}"><use href="#g${i + 1}"/><use href="#g${i + 1}"/></g>`).join('')
  for (const large of [`${many}<path id="g30" d="M0 0h1"/>`, '<path d="M0 0h1"/>'.repeat(501), `<path d="M0 0${'h1'.repeat(40_000)}"/>`]) assert.equal(drawn(large).shapes, undefined)
})

test('a line of any length has its room and its dashes', () => {
  const far = 300_000, steps = Array.from({ length: far }, (_, i): Step => ({ is: i ? 'L' : 'M', points: [{ x: i, y: -i }] }))
  assert.deepEqual(roomOf(steps), { x: 0, y: 1 - far, w: far - 1, h: far - 1 })
  const pathsOf = (says: string) => { const { shapes, lost } = drawn(`<path d="M0 0H40" stroke="#000" fill="none" ${says}/>`); return [shapes?.map(({ path }) => path).join(' '), lost.length] }
  assert.deepEqual([pathsOf('stroke-dasharray="1" pathLength="4"'), pathsOf('stroke-dasharray="1" pathLength="1"')], [['M0 0L10 0M20 0L30 0', 0], ['M0 0L40 0', 0]])
  // A dash that nobody sees by itself leaves the line whole, and is told.
  for (const dash of ['.001', '1e-300']) assert.deepEqual(pathsOf(`stroke-dasharray="${dash}"`), ['M0 0H40', 1])
})

test('what a drawing says in shares, in views of its own and in names of colours is as in a browser', () => {
  const { shapes, lost } = drawn(`<symbol id="loaf" viewBox="0 0 4 4"><path d="M0 0H4" fill="White"/></symbol><use href="#loaf" x="10" y="20" width="8" height="8"/>
    <svg x="18" y="2" width="50%" height="12" viewBox="0 0 6 6"><path d="M0 0H6" fill="rgb(176, 108, 52)"/></svg><rect width="100%" height="25%" fill="rgba(0 0 0 / 50%)"/>`)
  assert.deepEqual(shapes?.map(({ path, fill }) => [path, fill?.is === 'colour' && fill.colour]), [['M10 20L18 20', '#ffffff'], ['M22 2L34 2', '#b06c34'], ['M0 0h40v10h-40z', '#00000080']])
  assert.deepEqual(lost, [])
})
