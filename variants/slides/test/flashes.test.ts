// What counts as flashing: light that comes and goes at one point more than
// three times a second, and on how much of what is seen at once (WCAG 2.3.1).
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Move } from '../src/eyes/opening.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { bursts, flashing, SMALL } from '../src/flashes.ts'

/** How light a point is, from 0 to 1, when so much of the second is over. */
type Light = (share: number, x: number, y: number) => number
const WIDE = 100, HIGH = 60, CELL = 8, PICTURES = 61
const second = (light: Light): Pixels[] => Array.from({ length: PICTURES }, (_, i) => {
  const data = new Uint8Array(WIDE * HIGH * 3)
  for (let y = 0; y < HIGH; y++) for (let x = 0; x < WIDE; x++) data.fill(Math.round(255 * light(i / (PICTURES - 1), x, y)), (y * WIDE + x) * 3, (y * WIDE + x + 1) * 3)
  return { width: WIDE, height: HIGH, channels: 3, data }
})
const blinks = (times: number, share: number) => (Math.floor(share * times * 2) % 2 ? 0 : 1)

test('light that comes and goes is counted, and measured where it is seen at once', () => {
  const seen = (light: Light) => { const flash = flashing(second(light), CELL); return flash && { times: flash.times, area: flash.area, allowed: flash.area <= SMALL } }
  assert.deepEqual(seen(share => blinks(5, share)), { times: 5, area: 88_064, allowed: false })
  assert.equal(seen(share => blinks(3, share)), undefined, 'three times')
  const isMark = (x: number, y: number) => x < 12 && y < 12, isOther = (x: number, y: number) => x >= 88 && y < 12
  assert.deepEqual(seen((share, x, y) => (isMark(x, y) ? blinks(5, share) : 1)), { times: 5, area: 9216, allowed: true })
  assert.equal(seen((share, x, y) => (isMark(x, y) || isOther(x, y) ? blinks(5, share) : 1))?.area, 9216, 'two that nobody sees at once')
  const where = flashing(second((share, x, y) => (isOther(x, y) ? blinks(5, share) : 1)), CELL)?.where ?? []
  assert.deepEqual([where.length, Math.min(...where.map(p => p.x)), Math.max(...where.map(p => p.y))], [144, 708, 92], 'and where that is')
  assert.equal(seen(share => 0.3 + 0.06 * blinks(5, share)), undefined, 'hardly lighter than before')
  assert.equal(seen(share => 0.93 + 0.07 * blinks(5, share)), undefined, 'never dark')
  assert.equal(seen(share => share), undefined, 'a page that fades in')
  assert.equal(seen((share, _, y) => (share * HIGH > y ? 1 : 0)), undefined, 'rows that come one after the other')
})

test('the second to look at is the one in which a thing goes to and fro most often', () => {
  const move = (more: Partial<Move>): Move => ({ at: 'e1', part: '', by: 'x', when: 'opening', changes: [], delay: 0, duration: 200, rounds: null, turns: false, curve: 'linear', stops: [0, 0.5, 1], jumps: false, ...more })
  const from = (...moves: Move[]) => bursts(moves)[0]?.from
  assert.equal(from(move({})), 0)
  assert.equal(from(move({ duration: 1000 })), undefined, 'once a second')
  assert.equal(from(move({ duration: 500, rounds: 1, delay: 300, stops: [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1] })), 300, 'one that shakes and stops')
  assert.equal(from(move({ duration: 10_000, stops: [0, 0.9, 0.91, 0.92, 0.93, 0.94, 0.95, 0.96, 0.97, 0.98, 1] })), 9000, 'one that waits for long')
  assert.equal(from(...['e1', 'e2', 'e3', 'e4', 'e5'].map((at, i) => move({ at, delay: i * 100, rounds: 1, stops: [0, 1] }))), undefined, 'a list that comes in')
  assert.equal(from(move({ when: 'scroll' })), undefined)
  const all = bursts([move({}), move({ at: 'e2', delay: 700 }), move({ at: 'e3', rounds: 8, duration: 100 })])
  assert.deepEqual(all.map(b => [b.what.at, b.from]), [['e3', 0], ['e1', 700], ['e2', 700]], 'what never ends is seen when all of it has begun')
})
