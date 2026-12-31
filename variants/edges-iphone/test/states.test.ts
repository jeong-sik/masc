// What is told of a state by its rules, its pictures and its measures alone.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { waitedOn } from '../src/eyes/able.ts'
import type { Measured } from '../src/eyes/checks.ts'
import { noticed } from '../src/eyes/noticed.ts'
import type { Pixels } from '../src/eyes/png.ts'
import { anywhere, fresh, inPlace } from '../src/fresh.ts'

test('a rule says itself what it waits for a pointer on', () => {
  const waits: Readonly<Record<string, readonly string[]>> = {
    '.card:hover b, a:hover': ['.card', 'a'],
    '.nav > li:hover > ul': ['.nav > li'],
    ':is(.card:hover) b': ['.card'],
    ':is(:where(.group):hover *)': [':where(.group)'],
    ':is(a, button):hover': [':is(a, button)'],
    '[title="a,b"]:hover, .y': ['[title="a,b"]'],
    '.list:has(a:hover)': ['a'],
    '.a:hover .b:hover': ['.a', '.a .b'],
    '.hover, .a:hover-card': [],
  }
  for (const [selector, on] of Object.entries(waits)) assert.deepEqual(waitedOn([{ on: true, selector }], 'hover'), on, selector)
  assert.deepEqual(waitedOn([{ on: false, selector: 'a:active' }, { on: true, selector: 'button:active' }], 'pressed'), ['button'], 'a rule whose condition does not hold waits for nothing')
})

type Colour = readonly [red: number, green: number, blue: number]
const WIDE = 100, HIGH = 60, PAPER: Colour = [246, 241, 231], INK: Colour = [43, 35, 32], PALE: Colour = [233, 224, 208]
const picture = (colour: (x: number, y: number) => Colour): Pixels =>
  ({ width: WIDE, height: HIGH, channels: 3, data: Uint8Array.from(Array.from({ length: WIDE * HIGH }, (_, i) => colour(i % WIDE, Math.floor(i / WIDE))).flat()) })

test('a ring is as clear as its own points are, whatever else changes around it', () => {
  const rest = picture(() => PAPER), inset = (x: number, y: number) => Math.min(x, y, WIDE - 1 - x, HIGH - 1 - y)
  const seen = (colour: (x: number, y: number) => Colour) => noticed(rest, picture(colour), WIDE / 2)
  assert.equal(seen(() => PAPER).points, 0)
  assert.ok(seen((x, y) => (inset(x, y) === 5 ? PALE : PAPER)).contrast < 1.5)
  assert.ok(seen((x, y) => (inset(x, y) === 5 ? INK : PAPER)).contrast > 10)
  assert.ok(seen((x, y) => (inset(x, y) === 5 ? INK : inset(x, y) < 20 ? PALE : PAPER)).contrast > 10, 'a dark ring in a pale glow')
  assert.ok(seen((x, y) => (x < 4 && y === 0 ? INK : inset(x, y) < 20 ? PALE : PAPER)).contrast < 1.5, 'a few dark points in a pale glow')
})

test('what goes wrong only now is told, and what was wrong before is not told again', () => {
  const pale = (at: string, colours: string, meant?: string): Measured => ({ check: 'contrast', value: [2, 1], say: `${colours} at ${at}`, at, like: colours, ...(meant ? { meant } : {}) })
  const now = [
    pale('e1', '#888 on #fff'), pale('e2', '#888 on #fff'), pale('e2', '#888 on #fff'), pale('e1', '#aaa on #fff'), pale('e3', '#888 on #fff', 'it is spent'),
    { check: 'contrast', value: [7, 1], say: 'well at e4', at: 'e4' },
  ] as const
  const told = (same: typeof anywhere) => fresh([pale('e1', '#888 on #fff')], now, same).map(m => m.say)
  assert.deepEqual(told(inPlace), ['#888 on #fff at e2', '#aaa on #fff at e1'])
  assert.deepEqual(told(anywhere), ['#aaa on #fff at e1'], 'the colours are the same, whichever words speak for them')
})
