// What a drawing is to a toolkit that knows no SVG: plain shapes in plain colours.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawnFrom } from '../src/native/drawn.ts'

const drawn = (inside: string) => drawnFrom(`<svg viewBox="0 0 40 40" width="80" height="80">${inside}</svg>`)

test('the dashes of a ring begin where a browser begins them', () => {
  // Of a ring in four pieces only the first is drawn. It goes from the right to the lower edge.
  const endsOf = (ring: string) => { const [piece] = drawn(ring).shapes, at = piece!.path.match(/-?[\d.]+/g)!.map(n => Math.round(Number(n))); return [...at.slice(0, 2), ...at.slice(-2)] }
  assert.deepEqual(['<circle r="10"', '<ellipse rx="10" ry="10"', '<rect x="10" y="10" width="20" height="20" rx="10"'].map(ring => endsOf(`${ring} ${ring.includes('rect') ? '' : 'cx="20" cy="20"'} fill="none" stroke="#000" pathLength="4" stroke-dasharray="1 3"/>`)), [[30, 20, 20, 30], [30, 20, 20, 30], [20, 10, 30, 20]])
})

test('what a drawing says in shares, in views of its own and in names of colours is as in a browser', () => {
  const { shapes, lost } = drawn(`<symbol id="loaf" viewBox="0 0 4 4"><path d="M0 0H4" fill="White"/></symbol><use href="#loaf" x="10" y="20" width="8" height="8"/>
    <svg x="18" y="2" width="50%" height="12" viewBox="0 0 6 6"><path d="M0 0H6" fill="rgb(176, 108, 52)"/></svg><rect width="100%" height="25%" fill="rgba(0 0 0 / 50%)"/>`)
  assert.deepEqual(shapes.map(({ path, fill }) => [path, fill?.is === 'colour' && fill.colour]), [['M10 20L18 20', '#ffffff'], ['M22 2L34 2', '#b06c34'], ['M0 0L40 0L40 10L0 10Z', '#00000080']])
  assert.deepEqual(lost, [])
})
