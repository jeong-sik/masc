// What a drawing is to a toolkit that knows no SVG: plain shapes in plain colours.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawnFrom } from '../src/native/drawn.ts'
import { drawnAgain } from '../src/native/react-native/again.ts'

test('the dashes of a ring begin where a browser begins them', () => {
  // Of a ring in four pieces only the first is drawn. It goes from the right to the lower edge, and on a rectangle from the upper edge to the right.
  const endsOf = (ring: string) => { const [piece] = drawnFrom(`<svg viewBox="0 0 40 40">${ring}</svg>`).shapes, at = piece!.path.match(/-?[\d.]+/g)!.map(n => Math.round(Number(n))); return [...at.slice(0, 2), ...at.slice(-2)] }, dashed = 'fill="none" stroke="#000" pathLength="4" stroke-dasharray="1 3"'
  assert.deepEqual(endsOf(`<circle cx="20" cy="20" r="10" ${dashed}/>`), [30, 20, 20, 30])
  assert.deepEqual(endsOf(`<ellipse cx="20" cy="20" rx="10" ry="10" ${dashed}/>`), [30, 20, 20, 30])
  assert.deepEqual(endsOf(`<rect x="10" y="10" width="20" height="20" rx="10" ${dashed}/>`), [20, 10, 30, 20])
})

test('a line that has not begun to draw itself is not a dot', () => {
  const left = (shape: string, long: number, more = '') => drawnFrom(`<svg viewBox="0 0 40 40"><${shape} fill="none" stroke="#000" stroke-linecap="round" stroke-dasharray="${long}" stroke-dashoffset="${long}" ${more}/></svg>`).shapes
  assert.deepEqual(left('circle cx="20" cy="20" r="10"', 1, 'pathLength="1"'), [])
  // As long as they are to four places: one is a little longer than that, and one a little shorter.
  assert.deepEqual([...left('path d="M4 12L9 17L20 6"', 22.6274), ...left('path d="M6 6L18 18"', 16.9706)], [])
})

test('stripes within a tile come as often as they do on the page, and end with the tile', () => {
  const stripes = { is: 'linear', angle: 90, every: 20, stops: [{ at: 0, colour: '#b06c34' }, { at: 0.5, colour: '#b06c34' }, { at: 0.5, colour: '#faf3e6' }, { at: 1, colour: '#faf3e6' }] } as const
  const drawnIn = (width: number) => [...drawnAgain({ is: 'tiles', of: stripes, size: { width: { is: 'fixed', px: width }, height: { is: 'fixed', px: 10 } }, x: 0, y: 0, across: false, down: true }, { w: 100, h: 30 }).svg.matchAll(/offset="([\d.]+)" stop-color="([^"]+)"/g)].map(([, at, colour]) => [Number(at) * width, colour])
  assert.deepEqual(drawnIn(40), [[0, '#b06c34'], [10, '#b06c34'], [10, '#faf3e6'], [20, '#faf3e6'], [20, '#b06c34'], [30, '#b06c34'], [30, '#faf3e6'], [40, '#faf3e6']])
  assert.deepEqual(drawnIn(25), [[0, '#b06c34'], [10, '#b06c34'], [10, '#faf3e6'], [20, '#faf3e6'], [20, '#b06c34'], [25, '#b06c34']])
})

test('a line of dots begins with one', () => {
  const [line] = drawnFrom('<svg viewBox="0 0 40 40"><path d="M5 20H25" fill="none" stroke="#000" stroke-linecap="round" stroke-dasharray="0 5"/></svg>').shapes
  assert.deepEqual([...line!.path.matchAll(/M([\d.]+)/g)].map(([, x]) => Number(x)), [5, 10, 15, 20])
})
