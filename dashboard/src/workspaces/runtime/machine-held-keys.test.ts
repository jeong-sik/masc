import { expect, it } from 'vitest'
import { HeldKeys, type KeyMove } from './machine-held-keys'

// The keys of an [in turn] are spelled with a space between them.
type Edge = readonly [at: number, edge: 'down' | 'up' | 'in turn', key: string]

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
      else if (edge === 'up') keys.up('keyboard', key, at)
      else keys.inTurn(key.split(' '), at)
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

it.each([10, 80, 300])('a run that ends in a jump jumps in its direction, answers after %i ms', (answerMs) => {
  const { frames } = play([
    [0, 'down', 'right'], [500, 'down', 'space'], [540, 'up', 'right'], [640, 'up', 'space'],
  ], answerMs)
  expect(runs(frames).map(one => one[0])).toEqual(['right', 'right+space', 'space', ''])
})

it.each([10, 80, 300])('a quick turn goes through the diagonal, answers after %i ms', (answerMs) => {
  const { frames } = play([[0, 'down', 'right'], [500, 'down', 'up'], [540, 'up', 'right'], [900, 'up', 'up']], answerMs)
  expect(runs(frames).map(one => one[0])).toEqual(['right', 'right+up', 'up', ''])
})

it.each(['f1', 'esc'])('a control key and a space still overlap while a call is in flight (%s)', key => {
  const { frames } = play([
    [0, 'down', key], [100, 'down', 'space'], [120, 'up', key], [200, 'up', 'space'],
  ], 300)
  expect(runs(frames).map(one => one[0])).toEqual([key, key + '+space', 'space', ''])
})

it('keys held together for long enough to mean it go out together', () => {
  const { frames } = play([[0, 'down', 'up'], [60, 'down', 'right'], [260, 'up', 'up'], [320, 'up', 'right']], 300)
  expect(runs(frames).map(one => one[0])).toEqual(['up', 'up+right', 'right', ''])
})

it.each([
  [['1', '2', '3', '4', '5', '6', '7', '8'], 200],
  [['1', '2', '3', '4', '5', '6', '7', '8'], 500],
  [['g', 'o', 'space', 't', 'o', 'space', 'i', 't', 'return'], 200],
  [['g', 'o', 'space', 't', 'o', 'space', 'i', 't', 'return'], 500],
])('typing %j takes no more calls when each key goes down before the last is up, answers after %i ms', (typed, answerMs) => {
  const { frames, moves } = play(typed.flatMap((key, n): Edge[] => [
    [n * 100, 'down', key], [n * 100 + 120, 'up', key],
  ]).sort((a, b) => a[0] - b[0]), answerMs)
  expect(runs(frames).map(one => one[0]).filter(keys => keys !== '')).toEqual(typed)
  // One for each answer while the keys came, and the last ones together.
  expect(moves.length).toBeLessThanOrEqual(Math.ceil((typed.length * 100 + 20) / answerMs) + 2)
})

it('a sign the keyboard may not have goes out alone, so its refusal drops no key before it', () => {
  const { moves } = play([
    [0, 'down', 'a'], [50, 'up', 'a'], [100, 'down', 'b'], [150, 'up', 'b'],
    [200, 'down', 'c'], [250, 'up', 'c'], [300, 'down', '!'], [350, 'up', '!'],
  ], 600)
  expect(moves.slice(-2).map(move => move.keys)).toEqual([['b', 'c'], ['!']])
})

// The keys in the order they went down for the game, and the fewest frames one
// stayed down.
function presses(frames: readonly string[]) {
  const order: string[] = []
  const down = new Map<string, number>()
  let shortest = Infinity
  for (const keys of [...frames, '']) {
    const now = keys === '' ? [] : keys.split('+')
    for (const key of now) {
      if (!down.has(key)) order.push(key)
      down.set(key, (down.get(key) ?? 0) + 1)
    }
    for (const [key, held] of down) {
      if (now.includes(key)) continue
      shortest = Math.min(shortest, held)
      down.delete(key)
    }
  }
  return { order, shortest }
}

it('no press is lost, doubled, cut short or out of order, however the keys overlap and the answers lag', () => {
  let seed = 1
  const random = (below: number) => {
    seed = (seed * 1_103_515_245 + 12_345) % 2_147_483_648
    return Math.floor(seed / 2_147_483_648 * below)
  }
  for (let round = 0; round < 300; round += 1) {
    const edges: Edge[] = []
    for (const key of ['a', 'b', 'right', '!'].slice(0, 1 + random(4))) {
      let at = random(300)
      for (let left = 1 + random(4); left > 0; left -= 1) {
        const up = at + 20 + random(random(3) === 0 ? 900 : 120)
        edges.push([at, 'down', key], [up, 'up', key])
        at = up + 20 + random(300)
      }
    }
    edges.sort((a, b) => a[0] - b[0])
    const answerMs = 5 + random(600)
    const { frames } = play(edges, answerMs)
    const seen = presses(frames)
    const pressed = edges.filter(one => one[1] === 'down').map(one => one[2])
    expect(seen.order, JSON.stringify({ edges, answerMs })).toEqual(pressed)
    expect(seen.shortest).toBeGreaterThanOrEqual(5)
    expect(frames.at(-1)).toBe('')
  }
})

it('forgets the keys that are down when it is cleared', () => {
  const keys = new HeldKeys()
  keys.down('keyboard', 'KeyA', 'a', 0)
  keys.clear()
  expect(keys.next(1000)).toEqual({ kind: 'idle' })
  expect(keys.up('keyboard', 'KeyA', 1000)).toBe(false)
  expect(keys.idle).toBe(true)
})

it.each([10, 80, 300])('keys that go down and up in one moment are one press, answers after %i ms', (answerMs) => {
  const fire: Edge[] = [[0, 'down', 'space'], [0, 'down', 'trigger_a'], [200, 'up', 'space'], [200, 'up', 'trigger_a']]
  expect(runs(play(fire, answerMs).frames).map(([keys]) => keys)).toEqual(['space+trigger_a', ''])
  // Turning a stick lets one direction go in the moment it takes the other.
  const turn: Edge[] = [[0, 'down', 'left'], [300, 'up', 'left'], [300, 'down', 'right'], [600, 'up', 'right']]
  expect(runs(play(turn, answerMs).frames).map(([keys]) => keys).filter(keys => keys !== '')).toEqual(['left', 'right'])
})

it.each([10, 80, 300])('keys in turn are a press each, and what is held stays down, answers after %i ms', (answerMs) => {
  const keysOf = (edges: readonly Edge[]) => {
    const seen = runs(play(edges, answerMs).frames)
    for (const [, frames] of seen) expect(frames).toBeGreaterThanOrEqual(5)
    return seen.map(([keys]) => keys)
  }
  expect(keysOf([[0, 'in turn', '0 return']])).toEqual(['0', '', 'return', ''])
  expect(keysOf([[0, 'in turn', 'down down']])).toEqual(['down', '', 'down', ''])
  expect(keysOf([[0, 'down', 'right'], [500, 'in turn', 'a a'], [1000, 'up', 'right']]))
    .toEqual(['right', 'right+a', 'right', 'right+a', 'right', ''])
  // The held key goes up in the same moment.
  expect(keysOf([[0, 'down', 'right'], [500, 'in turn', 'a'], [500, 'up', 'right']])).toEqual(['right', 'right+a', ''])
})

it.each([10, 80, 300])('a held key that is pressed in turn goes up and down again, answers after %i ms', (answerMs) => {
  const keysOf = (edges: readonly Edge[]) => {
    const seen = runs(play(edges, answerMs).frames)
    for (const [, frames] of seen) expect(frames).toBeGreaterThanOrEqual(5)
    return seen.map(([keys]) => keys)
  }
  expect(keysOf([[0, 'down', 'right'], [500, 'in turn', 'right a'], [1000, 'up', 'right']]))
    .toEqual(['right', '', 'right', 'right+a', 'right', ''])
  // The other held key stays down.
  expect(keysOf([[0, 'down', 'right'], [500, 'down', 'up'], [900, 'in turn', 'right'], [1400, 'up', 'right'], [1400, 'up', 'up']]))
    .toEqual(['right', 'right+up', 'up', 'right+up', ''])
  // It goes up in the same moment.
  expect(keysOf([[0, 'down', 'right'], [500, 'in turn', 'right'], [500, 'up', 'right']])).toEqual(['right', '', 'right', ''])
})

it('lets go of the keys of one hand only', () => {
  const keys = new HeldKeys()
  keys.down('keyboard', 'KeyA', 'a', 0)
  keys.down('button', 'right', 'right', 0)
  expect(keys.letGo(10, 'keyboard')).toBe(true)
  expect(keys.letGo(20, 'keyboard')).toBe(false)
  expect(keys.up('button', 'right', 30)).toBe(true)
})
