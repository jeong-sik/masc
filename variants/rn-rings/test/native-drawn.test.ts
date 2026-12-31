// What a drawing is to a toolkit that knows no SVG: plain shapes in plain colours.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawnFrom } from '../src/native/drawn.ts'

test('the dashes of a ring begin where a browser begins them', () => {
  // Of a ring in four pieces only the first is drawn. It goes from the right to the lower edge, and on a rectangle from the upper edge to the right.
  const endsOf = (ring: string) => { const [piece] = drawnFrom(`<svg viewBox="0 0 40 40">${ring}</svg>`).shapes, at = piece!.path.match(/-?[\d.]+/g)!.map(n => Math.round(Number(n))); return [...at.slice(0, 2), ...at.slice(-2)] }, dashed = 'fill="none" stroke="#000" pathLength="4" stroke-dasharray="1 3"'
  assert.deepEqual(endsOf(`<circle cx="20" cy="20" r="10" ${dashed}/>`), [30, 20, 20, 30])
  assert.deepEqual(endsOf(`<ellipse cx="20" cy="20" rx="10" ry="10" ${dashed}/>`), [30, 20, 20, 30])
  assert.deepEqual(endsOf(`<rect x="10" y="10" width="20" height="20" rx="10" ${dashed}/>`), [20, 10, 30, 20])
})

test('a line that has not begun to draw itself is not a dot', () => {
  assert.deepEqual(drawnFrom('<svg viewBox="0 0 40 40"><circle cx="20" cy="20" r="10" fill="none" stroke="#000" stroke-linecap="round" pathLength="1" stroke-dasharray="1" stroke-dashoffset="1"/></svg>').shapes, [])
})
