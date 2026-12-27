// Whose letters stand on a picture. Three pictures of a few pixels tell it, so
// no browser is needed.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { fromHex, toRgb } from '../src/colour.ts'
import { type Lettered, letters } from '../src/eyes/ink.ts'
import type { Line, Point } from '../src/eyes/page.ts'
import type { Pixels } from '../src/eyes/png.ts'

const WIDE = 60, HIGH = 8, LOUD = '#ff00ff'
// Upright strokes of one pixel, each three pixels from the next.
const STROKES: readonly Point[] = Array.from({ length: 15 * 6 }, (_, i): Point => [2 + 4 * Math.floor(i / 6), 1 + (i % 6)])
const LEFT = STROKES.filter(([x]) => x < WIDE / 3), REST = STROKES.filter(([x]) => x >= WIDE / 3)
const BETWEEN = STROKES.map(([x, y]): Point => [x + 2, y]).filter(([x]) => x < WIDE)

/** One colour, with others at some of its points. */
function picture(ground: string, ...inks: readonly (readonly [colour: string, at: readonly Point[]])[]): Pixels {
  const data = new Uint8Array(WIDE * HIGH * 3), put = (colour: string, [x, y]: Point) => data.set(toRgb(fromHex(colour)!).map(v => Math.round(v * 255)), (y * WIDE + x) * 3)
  for (let i = 0; i < WIDE * HIGH; i++) put(ground, [i % WIDE, Math.floor(i / WIDE)])
  for (const [colour, at] of inks) for (const point of at) put(colour, point)
  return { width: WIDE, height: HIGH, channels: 3, data }
}

/** What is read of words in this colour, when the picture shows them so. */
function read(colour: string, ground: string, shot: Pixels, painted = picture(ground, [LOUD, STROKES]), shade?: Pixels, more: Partial<Line> = {}): Lettered {
  const box = { x: 0, y: 0, w: WIDE, h: HIGH }
  const line: Line = {
    ...box, ink: box, view: box, block: 0, row: 0, at: 'e1', by: 'e1', chars: 15, text: 'fifteen letters', size: 8, weight: 400, family: 'Any', track: 0, upper: false,
    points: STROKES, mixed: [], blanks: [], area: STROKES.length, crossed: false, colour, tints: [{ colour, strength: 1 }], cast: !!shade, within: 1, lost: 0, out: null, past: [], space: 4,
    filled: false, drawn: false, idle: false, behind: false, rolls: false, cut: null, withdrawn: false, digits: null, ...more,
  }
  return letters(line, { shot, bare: picture(ground), shade, painted, loud: LOUD, scale: 1 })
}

/** Shares go on in millionths. A colour that is reckoned there and back comes out a ten-millionth beside itself. */
const isAbout = (share: number | null, wanted: number) => assert.ok(share !== null && Math.abs(share - wanted) < 1e-6, `${share} is not ${wanted}`)

test('letters of another colour that lie over a third of a line cover that third', () => {
  isAbout(read('#141414', '#ff7330', picture('#ff7330', ['#141414', REST], ['#f5f5f5', LEFT])).covered, LEFT.length / STROKES.length)
  // In the colour of the ground they change nothing, and hide as much.
  isAbout(read('#141414', '#f5f5f5', picture('#f5f5f5', ['#141414', REST])).covered, LEFT.length / STROKES.length)
})

test('tall letters that could not be set again cover the line below them, and stand between its letters too', () => {
  const tall = [...STROKES, ...BETWEEN].filter(([x]) => x < WIDE / 3), shot = picture('#ff7330', ['#141414', REST], ['#f5f5f5', tall]), painted = picture('#ff7330', [LOUD, [...STROKES, ...tall]])
  isAbout(read('#141414', '#ff7330', shot, painted, undefined, { blanks: BETWEEN, crossed: true }).covered, LEFT.length / STROKES.length)
})

test('nothing lies over letters that stand beside the places where they were looked for with all of their ink, and with less it stays open', () => {
  const painted = picture('#ff7330', [LOUD, BETWEEN]), on = (ink: readonly Point[]) => read('#141414', '#ff7330', picture('#ff7330', ['#141414', ink]), painted, undefined, { blanks: BETWEEN })
  const { covered, hidden } = on(BETWEEN)
  assert.ok(covered !== null && covered < 0.1 && hidden !== null && hidden < 0.3, `${covered}, ${hidden}`)
  assert.equal(on(BETWEEN.filter(([x]) => x >= WIDE / 3)).covered, null)
})

test('two letters that are hidden count however long their line is', () => {
  // The words are 8px high, so 16px of them are looked at together.
  const two = STROKES.filter(([x]) => x >= 26 && x < 42), others = STROKES.filter(s => !two.includes(s))
  assert.equal(read('#141414', '#ff7330', picture('#ff7330', ['#141414', others], ['#f5f5f5', two])).hidden, 1)
})

test('a line that comes out in another colour from end to end is not said to be free or covered', () => {
  assert.equal(read('#141414', '#ff7330', picture('#ff7330', ['#2040ff', STROKES])).covered, null)
})

test('letters that a filter turns into another colour are read in that one', () => {
  const { shows, under } = read('#111111', '#000000', picture('#000000', ['#eeeeee', STROKES]))
  assert.deepEqual({ shows, under }, { shows: '#eeeeee', under: '#000000' })
})

test('white letters on white are read against the dark shadow that they cast', () => {
  const { shows, under } = read('#ffffff', '#ffffff', picture('#404040', ['#ffffff', STROKES]), undefined, picture('#404040'))
  assert.deepEqual({ shows, under }, { shows: '#ffffff', under: '#404040' })
})

test('letters that no font has leave the picture as it is', () => {
  const nothing = { points: [], area: 0 }
  assert.equal(read('#141414', '#ff7330', picture('#ff7330'), picture('#ff7330'), undefined, nothing).absent, true)
  assert.equal(read('#141414', '#ff7330', picture('#ff7330', ['#141414', STROKES]), undefined, undefined, nothing).absent, false)
})

test('a veil weakens letters and covers none', () => {
  const { covered, veiled } = read('#141414', '#f5f5f5', picture('#f5f5f5', ['#c8c8c8', STROKES]), picture('#f5f5f5', ['#f7c4f7', STROKES]))
  assert.deepEqual({ covered, veiled }, { covered: 0, veiled: true })
})

test('nobody can tell what is left of a dot with less ink than a pixel', () => {
  const dot: readonly Point[] = [[20, 4], [20, 4], [20, 4]], more = { points: dot, area: 0.75 }
  const { covered, veiled } = read('#141414', '#f5f5f5', picture('#f5f5f5', ['#b1b1b1', dot]), picture('#f5f5f5', ['#f8abf8', dot]), undefined, more)
  assert.deepEqual({ covered, veiled }, { covered: null, veiled: false })
})
