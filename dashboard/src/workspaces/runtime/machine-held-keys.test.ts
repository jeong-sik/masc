import { expect, it } from 'vitest'
import { HeldKeys, type KeyMove } from './machine-held-keys'

type Edge = readonly [at: number, edge: 'down' | 'up', key: string]

// The keys the game finds down in each frame it runs.
function framesOf(move: KeyMove): string[] {
  const together = (keys: string) => [
    ...Array<string>(move.hold_frames).fill(keys), ...Array<string>(move.frames - move.hold_frames).fill(''),
  ]
  return move.sequence ? move.keys.flatMap(together) : together(move.keys.join('+'))
}

// A person at the keys and a machine that answers each call after [answerMs].
// [lastUp] counts the frames that ran by the time the last key went up.
function play(edges: readonly Edge[], answerMs: number) {
  const keys = new HeldKeys()
  const moves: KeyMove[] = []
  const frames: string[] = []
  const end = edges.at(-1)?.[0] ?? 0
  let busyUntil = 0
  let left = [...edges]
  let lastUp = 0
  for (let at = 0; at <= end || !keys.idle; at += 1) {
    for (const [, edge, key] of left.filter(one => one[0] === at)) {
      if (edge === 'down') keys.down('keyboard', key, key, at)
      else keys.up('keyboard', key, at)
    }
    left = left.filter(one => one[0] > at)
    if (at === end) lastUp = frames.length
    if (at < busyUntil) continue
    const turn = keys.next(at)
    if (turn.kind !== 'move') continue
    moves.push(turn.move)
    frames.push(...framesOf(turn.move))
    busyUntil = at + answerMs
  }
  return { moves, frames, lastUp }
}

// What the game notices: each run of the same keys, and for how many frames.
function runs(frames: readonly string[]): Array<[keys: string, frames: number]> {
  const seen: Array<[string, number]> = []
  for (const keys of frames) {
    const last = seen.at(-1)
    if (last !== undefined && last[0] === keys) last[1] += 1
    else seen.push([keys, 1])
  }
  return seen
}

it.each([10, 60, 200])('a key held for two seconds stays down for two seconds of the game, answers after %i ms', (answerMs) => {
  const { frames } = play([[0, 'down', 'right'], [2000, 'up', 'right']], answerMs)
  const [held, after] = runs(frames)
  expect(held?.[0]).toBe('right')
  expect(held?.[1]).toBeGreaterThanOrEqual(115)
  expect(held?.[1]).toBeLessThanOrEqual(125)
  expect(after?.[0]).toBe('')
  expect(runs(frames)).toHaveLength(2)
})

it('a slow machine stops soon after the key goes up instead of catching up', () => {
  const { frames, lastUp } = play([[0, 'down', 'right'], [5000, 'up', 'right']], 1000)
  const held = frames.filter(keys => keys === 'right').length
  expect(held - lastUp).toBeLessThanOrEqual(15)
  expect(runs(frames).map(one => one[0])).toEqual(['right', ''])
})

it.each([10, 200, 1000])('every quick tap of one key is a press of its own, answers after %i ms', (answerMs) => {
  const taps = Array.from({ length: 8 }, (_, n): Edge[] => [[n * 110, 'down', 'space'], [n * 110 + 50, 'up', 'space']]).flat()
  const { frames, moves } = play(taps, answerMs)
  const seen = runs(frames)
  expect(seen.filter(one => one[0] === 'space')).toHaveLength(8)
  // Long enough, down and up, for a BIOS that reads the keys every third frame.
  expect(Math.min(...seen.map(one => one[1]))).toBeGreaterThanOrEqual(3)
  expect(Math.max(...moves.map(one => one.frames))).toBeLessThanOrEqual(300)
})

it('the taps made during one call go out in the next, in order', () => {
  const { frames, moves } = play([
    [0, 'down', 'down'], [50, 'up', 'down'],
    [150, 'down', 'down'], [200, 'up', 'down'],
    [300, 'down', '1'], [350, 'up', '1'],
    [450, 'down', 'return'], [500, 'up', 'return'],
  ], 600)
  expect(runs(frames).map(one => one[0]).filter(keys => keys !== '')).toEqual(['down', 'down', '1', 'return'])
  expect(moves.at(-1)?.keys).toEqual(['down', '1', 'return'])
})

it('a key pressed while another is held joins it, and the first one never goes up', () => {
  const { frames } = play([
    [0, 'down', 'right'], [500, 'down', 'space'], [600, 'up', 'space'], [1000, 'up', 'right'],
  ], 80)
  expect(runs(frames).map(one => one[0])).toEqual(['right', 'right+space', 'right', ''])
})

it('a key typed before the last one is up comes after it', () => {
  const { frames } = play([[0, 'down', '1'], [60, 'down', 'return'], [90, 'up', '1'], [140, 'up', 'return']], 300)
  const seen = runs(frames)
  expect(seen.map(one => one[0])).toEqual(['1', '1+return', 'return', ''])
  expect(seen[0]?.[1]).toBeGreaterThanOrEqual(5)
})

it('forgets the keys that are down when it is cleared', () => {
  const keys = new HeldKeys()
  keys.down('keyboard', 'KeyA', 'a', 0)
  keys.clear()
  expect(keys.next(1000)).toEqual({ kind: 'idle' })
  expect(keys.up('keyboard', 'KeyA', 1000)).toBe(false)
  expect(keys.idle).toBe(true)
})

it('lets go of the keys of one hand only', () => {
  const keys = new HeldKeys()
  keys.down('keyboard', 'KeyA', 'a', 0)
  keys.down('button', 'right', 'right', 0)
  expect(keys.letGo(10, 'keyboard')).toBe(true)
  expect(keys.letGo(20, 'keyboard')).toBe(false)
  expect(keys.up('button', 'right', 30)).toBe(true)
})
