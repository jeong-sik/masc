import { describe, expect, it } from 'vitest'
import type { Box, Thing } from '../look'
import { flow, keeper, NOW, scene, working } from '../kit/scenes.test-fixture'
import type { Measure } from '../kit/words'
import { FLOW_TINTS, type LanesScene } from '../scene'
import { howMany } from './labels'
import { boxOf, groundOf, keeperAt, planOf, thingAt, type Held, type Plan } from './plan'

const measure: Measure = (text, font) => [...text].length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 12) * 0.55

/** Every third Keeper works and every fifth has work waiting. Flows reach one to nine of them. */
function crowd(keepers: number, flows: number): LanesScene {
  const names = Array.from({ length: keepers }, (_, i) => `keeper-${i}`)
  return scene(
    names.map((name, i) => i % 3 === 0 ? working(name, i % 5 === 0 ? i : 0) : keeper(name, { backlog: i % 5 === 0 ? i * 7 : 0 })),
    Array.from({ length: keepers === 0 ? 0 : flows }, (_, i) => {
      const reached = new Set(Array.from({ length: 1 + i % 9 }, (_, k) => names[(i * 7 + k * 3) % keepers] ?? 'keeper-0'))
      return flow(`f${i}`, i % FLOW_TINTS, [...reached].map((name, k) => [name, i % 11 === 10 ? 0 : 900 / ((i + 1) * (k + 1)) | 0]))
    }),
    { asks: names.slice(0, 5).map((name, i) => ({ id: `a${i}`, keeper: name, askedAt: NOW - i * 90, text: 'Which of the two shall it be, the first or the second?', questionCount: 1, canAnswer: i !== 1 })) },
  )
}

const SIZES = [{ width: 1670, height: 950 }, { width: 1712, height: 820 }, { width: 1304, height: 730 }]
const plan = (of: LanesScene, size = { width: 1304, height: 730 }, held: Held | null = null, unix = NOW) => planOf(of, size, unix, held, 320, measure)
const things = (of: LanesScene): Thing[] => [
  ...of.keepers.map(({ name }) => ({ kind: 'keeper', id: name }) as const),
  ...(of.flows ?? []).map(({ id }) => ({ kind: 'flow', id }) as const),
  ...(of.asks ?? []).map(({ id }) => ({ kind: 'ask', id }) as const),
]
const placeOf = (p: Plan, id: string): Box | null => boxOf(p, { kind: 'keeper', id })
const crossing = (a: { x: number; y: number; w: number; h: number }, b: { x: number; y: number; w: number; h: number }) =>
  a.x < b.x + b.w - 0.01 && b.x < a.x + a.w - 0.01 && a.y < b.y + b.h - 0.01 && b.y < a.y + a.h - 0.01

describe.each(SIZES)('a picture of $width x $height', (size) => {
  it.each([[0, 0], [1, 1], [4, 2], [16, 16], [59, 17], [140, 45]])('of %i Keepers and %i flows keeps rows and panes inside and apart', (keepers, flows) => {
    const { plan: p } = plan(crowd(keepers, flows), size)
    const { window: w } = p
    const parts = [...w.panes.map((pane) => ({ x: w.x, y: w.y + pane.y, w: w.w, h: pane.h })), ...p.rows, ...p.strip.letters]
    for (const [i, part] of parts.entries()) {
      expect(part.x >= 0 && part.y >= 0 && part.x + part.w <= size.width + 0.01 && part.y + part.h <= size.height + 0.01).toBe(true)
      expect(parts.slice(i + 1).some((other) => crossing(part, other))).toBe(false)
    }
  })

  it('gives each flow and each question a box, and the thing in its middle is the thing itself', () => {
    const of = crowd(59, 45), { plan: p } = plan(of, size)
    for (const thing of things(of).filter(({ kind }) => kind !== 'keeper')) {
      const at = boxOf(p, thing)
      if (at === null) throw new Error(`${thing.kind} ${thing.id} has no box`)
      expect(thingAt(p, at.x + at.width / 2, at.y + at.height / 2)).toEqual(thing)
    }
  })

  it('finds a Keeper with a row under its face', () => {
    const { plan: p } = plan(crowd(59, 17), size)
    for (const row of p.rows) {
      if (row.keeper !== null) expect(thingAt(p, row.x + row.face / 2, row.cy)).toEqual({ kind: 'keeper', id: row.keeper })
    }
  })
})

/** Where so many are, only those who work have a row. */
const OTHERS = Array.from({ length: 12 }, (_, i) => `other-${i}`)

describe('places', () => {
  const three = (names: readonly string[]) => scene(['a', 'b', 'c', 'd', 'e', ...OTHERS].map((n) => names.includes(n) ? working(n) : keeper(n)), [flow('f', 0, [['a', 90], ['b', 40], ['c', 10]])])

  it('stay for those who still work when somebody ends a turn', () => {
    const first = plan(three(['a', 'b', 'c', 'd']))
    const later = plan(three(['b', 'c', 'd']), undefined, first.held, NOW + 10)
    for (const name of ['b', 'c', 'd']) expect(placeOf(later.plan, name)).toEqual(placeOf(first.plan, name))
  })

  it('stay a while with a Keeper that rests, and are given up later', () => {
    const first = plan(three(['a', 'b']))
    const soon = plan(three(['b']), undefined, first.held, NOW + 10)
    expect(soon.plan.rows.some((r) => r.keeper === 'a')).toBe(true)
    const late = plan(three(['b']), undefined, soon.held, NOW + 600)
    expect(late.plan.rows.some((r) => r.keeper === 'a')).toBe(false)
  })

  it('stay beside the pane when another receiver of the flow starts to work', () => {
    const first = plan(three([]))
    const later = plan(three(['a']), undefined, first.held, NOW + 10)
    for (const name of ['b', 'c']) expect(placeOf(later.plan, name)).toEqual(placeOf(first.plan, name))
  })

  it('of panes stay while the amounts grow a little, and follow when one is clearly busier', () => {
    const of = (upper: number, lower: number) => scene([keeper('a')], [flow('x', 0, [['a', upper]]), flow('y', 1, [['a', lower]])])
    const first = plan(of(100, 98))
    const near = plan(of(100, 104), undefined, first.held)
    expect(near.plan.window.panes.map((p) => [p.flow.id, p.y, p.h])).toEqual(first.plan.window.panes.map((p) => [p.flow.id, p.y, p.h]))
    const far = plan(of(100, 300), undefined, near.held)
    expect(far.plan.window.panes[0]?.flow.id).toBe('y')
  })
})

describe('a hand', () => {
  const members = ['a', 'b', 'c', 'd', 'e', 'f', 'g']
  const base = flow('g', 0, [['x', 70]])
  const group = { ...base, receivers: base.receivers.map((r) => ({ ...r, end: { ...r.end, kind: 'group' as const, key: 'group', title: 'the-whole-group', keepers: members } })) }

  it('keeps the address and its queue on the group when everyone but one leaves', () => {
    const address = { ...group, receivers: group.receivers.map(r => ({
      ...r, end: { ...r.end, keepers: ['a'] }, waiting: { count: 7, oldestAt: NOW - 60, takenBy: [] },
    })) }
    const first = plan(scene(members.map(k => working(k)), [group]))
    const facts = scene([working('a', 1)], [address])
    const { plan: p } = plan(facts, undefined, first.held)
    const stand = p.light.sleepers.find(s => s.receiver.end.key === 'group')
    if (!stand) throw new Error('lost the group when it shrank')
    expect(p.light.left).toHaveLength(0)
    expect(keeperAt(p, stand.x + 4, stand.y)).toBe('a')
    const x = stand.x + stand.width - 5
    expect(keeperAt(p, x, stand.y)).toBeNull()
    expect(thingAt(p, x, stand.y)).toEqual({ kind: 'flow', id: 'g' })
    expect(groundOf(p, facts).gripAt(x, stand.y)).toEqual({ kind: 'end', flow: 'g', end: 'group' })
  })

  it('finds a member of a group under its face, and nobody under the name of the group', () => {
    const { plan: p } = plan(scene([...members, ...OTHERS].map((n) => keeper(n)), [group]), SIZES[1])
    const stand = p.light.sleepers[0]
    if (stand === undefined) throw new Error('the group has no place')
    expect(members).toContain(keeperAt(p, stand.x + 4, stand.y))
    for (const back of [4, 30, 80]) {
      const x = stand.x + stand.width - back
      expect(keeperAt(p, x, stand.y)).toBeNull()
      expect(thingAt(p, x, stand.y)).toEqual({ kind: 'flow', id: 'g' })
    }
  })

  it('takes no line from a flow that this person cannot change', () => {
    const of = scene([keeper('a')], [flow('mine', 0, [['a', 5]]), { ...flow('theirs', 1, [['a', 5]]), canChange: false }])
    const { plan: p } = plan(of), ground = groundOf(p, of)
    const gripOf = (id: string) => { const at = boxOf(p, { kind: 'flow', id }); return at === null ? undefined : ground.gripAt(at.x + at.width / 2, at.y + at.height / 2) }
    expect(gripOf('mine')).toEqual({ kind: 'flow', id: 'mine' })
    expect(gripOf('theirs')).toBeNull()
  })

  it('takes the end of a line by the words before its row, that of the flow whose row waits longest', () => {
    const leaving = (id: string, tint: number, oldestAt: number) => { const made = flow(id, tint, [['a', 5]]); return { ...made, receivers: made.receivers.map((r) => ({ ...r, waiting: { count: 2, oldestAt, takenBy: [] } })) } }
    const of = scene([working('a', 4)], [leaving('new', 0, NOW - 60), leaving('old', 1, NOW - 900)]), { plan: p } = plan(of)
    const words = p.light.left[0]?.at
    if (words == null) throw new Error('no words before the row')
    for (const back of [5, 45, 90]) {
      expect(groundOf(p, of).gripAt(words.x - back, words.y)).toEqual({ kind: 'end', flow: 'old', end: of.flows?.[1]?.receivers[0]?.end.key })
      expect(thingAt(p, words.x - back, words.y)).toEqual({ kind: 'flow', id: 'old' })
    }
  })

  it.each(SIZES)('finds every flow in a place of 24 pixels at least, at $width', (size) => {
    const of = crowd(59, 45), { plan: p } = plan(of, size)
    for (const { id } of of.flows ?? []) {
      const at = boxOf(p, { kind: 'flow', id })
      expect(Math.min(at?.width ?? 0, at?.height ?? 0)).toBeGreaterThanOrEqual(24)
    }
  })
})

describe('waiting work', () => {
  it('never leaves the largest heap among those without a row', () => {
    const heaps = Array.from({ length: 80 }, (_, i) => working(`k${i}`, i % 7))
    const of = scene([...heaps, working('last', 90)], [])
    expect(plan(of).plan.rows.some((r) => r.keeper === 'last')).toBe(true)
    // Nor when it grows while every row is taken.
    const before = plan(scene([...heaps, working('last', 0)], []))
    const { rows } = plan(of, undefined, before.held, NOW + 10).plan
    const seated = new Set(rows.map((r) => r.keeper)), least = Math.min(...of.keepers.filter((k) => seated.has(k.name)).map((k) => k.backlog ?? 0))
    expect(seated.has('last')).toBe(true)
    expect(Math.max(...of.keepers.filter((k) => !seated.has(k.name)).map((k) => k.backlog ?? 0))).toBeLessThanOrEqual(least / 0.8)
  })

  it('is longer wax the more there is, in every row', () => {
    const { wax } = plan(scene(Array.from({ length: 40 }, (_, i) => working(`k${i}`, i * 3)), [])).plan
    for (let n = 1; n < 120; n++) expect(wax.length(n + 1)).toBeGreaterThan(wax.length(n))
  })
})

it('gives everybody in a small workspace a row', () => {
  expect(plan(scene([keeper('a'), working('b')], [])).plan.rows.map((r) => r.keeper)).toEqual(expect.arrayContaining(['a', 'b']))
})

describe('light', () => {
  it('is as wide as what went along it, the same for every flow', () => {
    const counts = [2400, 900, 110, 110, 14, 3, 0]
    const { beams } = plan(scene(counts.map((_, i) => working(`k${i}`)), counts.map((n, i) => flow(`f${i}`, i, [[`k${i}`, n]])))).plan.light
    const wide = counts.map((_, i) => beams.find((b) => b.flow === `f${i}`)?.h0 ?? NaN)
    expect(wide[2]).toBe(wide[3])
    for (const i of [0, 1, 3, 4, 5]) expect(wide[i]).toBeGreaterThan(wide[i + 1] ?? NaN)
  })

  it('leads to a Keeper that rests and has received nothing yet', () => {
    const { beams } = plan(scene(['a', ...OTHERS].map((n) => keeper(n)), [flow('f', 0, [['a', 0]])])).plan.light
    expect(beams.filter((b) => b.flow === 'f' && b.keepers.includes('a') && b.x1 > b.x0)).toHaveLength(1)
  })

  it('goes to the receivers that work, and ends at the others beside the window', () => {
    const { light, rows } = plan(scene([working('a'), ...['b', ...OTHERS].map((n) => keeper(n))], [flow('f', 0, [['a', 9], ['b', 4]])])).plan
    expect(light.sleepers.map((s) => s.receiver.end.title)).toEqual(['b'])
    const beam = light.beams.find((b) => b.keepers.includes('a')), row = rows.find((r) => r.keeper === 'a')
    expect(beam?.y1).toBe(row?.cy)
  })

  it('shows an amount that is not known as not known', () => {
    const unknown = { ...flow('f', 0, [['a', null]]), delivered: null }
    const pane = plan(scene([keeper('a')], [unknown])).plan.window.panes[0]
    expect(pane?.number.text).not.toMatch(/\d/)
  })
})

describe('the number of those who work', () => {
  const unseen = (name: string) => keeper(name, { activity: 'unobserved' })

  it('is not known while no turn was read, whoever is paused', () => {
    expect(howMany(scene([unseen('a'), unseen('b')], []))).toBeNull()
    expect(howMany(scene([unseen('a'), keeper('b', { activity: 'down' })], []))).toBeNull()
  })

  it('is nought when everybody is known to rest', () => { expect(howMany(scene([keeper('a')], []))?.number).toBe('0') })
})
