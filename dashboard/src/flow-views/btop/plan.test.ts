import { describe, expect, it } from 'vitest'
import { flowOf } from '../kit/hand'
import { lightingOf } from '../kit/lighting'
import { flow, keeper, mixedQueues, NOW, scene, working } from '../kit/scenes.test-fixture'
import type { Measure } from '../kit/words'
import type { Thing } from '../look'
import { DAY_SLOTS, type FlowScene, type SceneKeeper } from '../scene'
import { fitCrew, type Crew } from './crew'
import { drawnAs, tornIn } from './net'
import { reachOf } from './reach'
import { boxOf, groundOf, planOf, thingAt, type Held, type Plan } from './plan'
import { skylineOf } from './skyline'
import { shapeOf, wallOf } from './wall'

const measure: Measure = (text, font) => [...text].length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 12) * 0.55
const SIZES = [{ width: 1670, height: 950 }, { width: 1712, height: 820 }, { width: 1304, height: 730 }]
const plan = (of: FlowScene, size = { width: 1670, height: 950 }, held: Held | null = null, unix = NOW) => planOf(of, size, unix, held, measure)

/** Every third Keeper works and every fifth has work waiting. Flows reach one to nine of them. */
function crowd(keepers: number, flows: number): FlowScene {
  const names = Array.from({ length: keepers }, (_, i) => `keeper-${i}`)
  return scene(
    names.map((name, i) => i % 3 === 0 ? working(name, i % 5 === 0 ? i : 0) : keeper(name, { backlog: i % 5 === 0 ? i * 7 : 0 })),
    Array.from({ length: keepers === 0 ? 0 : flows }, (_, i) => {
      const reached = new Set(Array.from({ length: 1 + i % 9 }, (_, k) => names[(i * 7 + k * 3) % keepers] ?? 'keeper-0'))
      return flow(`f${i}`, i % 16, [...reached].map((name, k) => [name, i % 11 === 10 ? 0 : 900 / ((i + 1) * (k + 1)) | 0]))
    }),
    { asks: names.slice(0, 5).map((name, i) => ({ id: `a${i}`, keeper: name, askedAt: NOW - i * 90, text: 'Which of the two shall it be?', questionCount: 1, canAnswer: true })) },
  )
}
const things = (of: FlowScene): Thing[] => [
  ...of.keepers.map(({ name }) => ({ kind: 'keeper', id: name }) as const),
  ...(of.flows ?? []).map(({ id }) => ({ kind: 'flow', id }) as const),
  ...(of.asks ?? []).map(({ id }) => ({ kind: 'ask', id }) as const),
]

describe.each(SIZES)('a picture of $width x $height', (size) => {
  it.each([[0, 0], [1, 0], [1, 1], [4, 2], [16, 16], [59, 17], [140, 45]])('of %i Keepers and %i flows has each thing once, inside, and under its own middle', (keepers, flows) => {
    const of = crowd(keepers, flows), { plan: p } = plan(of, size)
    expect(p.seats.map((s) => s.keeper).sort()).toEqual(of.keepers.map((k) => k.name).sort())
    for (const thing of things(of)) {
      const box = boxOf(p, thing)
      if (box === null) throw new Error(`${thing.kind} ${thing.id} has no box`)
      expect(box.x >= 0 && box.y >= 0 && box.x + box.width <= size.width + 0.01 && box.y + box.height <= size.height + 0.01, `${thing.kind} ${thing.id}`).toBe(true)
      expect(thingAt(p, box.x + box.width / 2, box.y + box.height / 2)).toEqual(thing)
    }
  })

  it('has a place for everybody when all 59 work', () => {
    const of = crowd(59, 17), all = { ...of, keepers: of.keepers.map((k) => working(k.name, 3)) }
    const seats = plan(all, size).plan.seats
    expect(seats.filter((s) => s.kind === 'bed')).toEqual([])
    expect(seats).toHaveLength(59)
  })
})

it('reserves the last place for work waiting, using delivery counts only to break a tie', () => {
  const crew: Crew = {
    first: ['older', 'waiting'], others: [], big: [], asleep: [],
    cells: { at: [], ended: new Map(), sortedAt: NOW },
  }
  const reach = reachOf([flow('news', 0, [['older', 2_000_000], ['waiting', 1]])])
  const fit = (waiting: number) => fitCrew(crew, [keeper('older'), keeper('waiting', { backlog: waiting })],
    reach, { first: 1, others: 0, cells: 0 })
  expect(fit(1)).toMatchObject({ first: ['waiting'], asleep: ['older'] })
  expect(fit(0)).toMatchObject({ first: ['older'], asleep: ['waiting'] })
})

describe('a wall that stays', () => {
  const of = crowd(59, 17), change = (name: string, to: (k: SceneKeeper) => SceneKeeper) => ({ ...of, keepers: of.keepers.map((k) => k.name === name ? to(k) : k) })
  const before = plan(of)
  const moved = (next: FlowScene) => {
    const after = plan(next, undefined, before.held, NOW + 5).plan, old = new Map(before.plan.seats.map((s) => [s.keeper, s]))
    return after.seats.filter((s) => { const was = old.get(s.keeper); return was === undefined || was.x !== s.x || was.y !== s.y }).map((s) => s.keeper)
  }
  const inKind = (kind: string) => before.plan.seats.find((s) => s.kind === kind)?.keeper ?? ''

  it.each(['rest', 'bed'])('moves nobody else when one of kind %s starts to work', (kind) => {
    const name = inKind(kind)
    expect(moved(change(name, () => working(name)))).toEqual([name])
  })

  it('keeps the place of one whose turn has just ended', () => {
    const name = inKind('cell')
    expect(moved(change(name, (k) => ({ ...k, activity: 'idle', turnStartedAt: null })))).toEqual([])
  })
})

describe('a wall with room to spare', () => {
  it('ends with its last resting Keeper inside', () => {
    const area = { x: 600, y: 180, w: 1040, h: 760 }, names = Array.from({ length: 8 }, (_, i) => `keeper-number-${i}`)
    const wants = { big: 0, cells: 0, first: names, others: [], asleep: 0 }, { first } = wallOf(area, area, wants, shapeOf(area, wants, measure), names, [], measure)
    expect(first).toHaveLength(names.length)
    expect(Math.max(...first.map((r) => r.x + r.w))).toBeLessThanOrEqual(area.x + area.w + 0.01)
  })

  it('takes in a second and a third large one', () => {
    const busy = (n: number) => scene(Array.from({ length: 20 }, (_, i) => i < n ? working(`keeper-${i}`, 40) : keeper(`keeper-${i}`)), [])
    let { held } = plan(busy(1))
    for (const n of [2, 3]) {
      const after = plan(busy(n), undefined, held, NOW + n), large = after.plan.seats.filter((s) => s.kind === 'big')
      held = after.held
      expect(large).toHaveLength(n)
      for (const s of large) expect(s.x >= 0 && s.x + s.w <= after.plan.width, `${s.keeper} of ${n}`).toBe(true)
    }
  })
})

describe('what lies before a Keeper', () => {
  it('is not folded away: who has the most of it has a place with a name', () => {
    const of = crowd(140, 45), heap = { ...of, keepers: of.keepers.map((k) => k.name === 'keeper-139' ? { ...k, activity: 'idle' as const, turnStartedAt: null, backlog: 900 } : k) }
    for (const size of SIZES) expect(plan(heap, size).plan.seats.find((s) => s.keeper === 'keeper-139')?.named).toBe(true)
  })

  it('comes to the front also on a wall that is held', () => {
    const of = crowd(59, 17), before = plan(of), last = before.plan.seats.find((s) => s.kind === 'bed')?.keeper ?? ''
    const after = plan({ ...of, keepers: of.keepers.map((k) => k.name === last ? { ...k, backlog: 900 } : k) }, undefined, before.held, NOW + 5).plan
    expect(after.seats.find((s) => s.keeper === last)?.named).toBe(true)
  })
})

describe('a line in the hand', () => {
  const of = crowd(16, 8), locked = { ...of, flows: of.flows?.map((f) => f.id === 'f0' ? { ...f, canChange: false } : f) ?? null }
  const grips = (p: Plan) => {
    const ground = groundOf(p, of.keepers), found = new Set<string | null>()
    const places = [...p.column.rows.map((r) => [r.x + r.w / 2, r.y + r.h / 2] as const), ...p.threads.flatMap(({ points }) => points.filter((_, i) => i % 24 === 3))]
    for (const [x, y] of places) { const grip = ground.gripAt(x, y); found.add(grip === null ? null : flowOf(grip)) }
    return found
  }

  it('comes out of every flow but the one that may not be changed', () => {
    expect(grips(plan(of).plan)).toContain('f0')
    const found = grips(plan(locked).plan)
    expect(found).not.toContain('f0')
    expect(found).toContain('f1')
  })

  it('has nobody under it where nobody is drawn', () => {
    const p = plan(of).plan, ground = groundOf(p, of.keepers)
    for (let x = 1; x < p.width; x += 9) for (let y = 1; y < p.height; y += 9) {
      const name = ground.keeperAt(x, y)
      if (name !== null) expect(p.seats.some((s) => s.keeper === name && x >= s.x && x < s.x + s.w && y >= s.y && y < s.y + s.h)).toBe(true)
    }
  })
})

describe('a wall of few', () => {
  it.each(SIZES)('has its Keepers apart at $width x $height', (size) => {
    for (let n = 1; n <= 9; n++) {
      const { seats } = plan(crowd(n, 2), size).plan
      for (const a of seats) for (const b of seats) if (a !== b) expect(a.x + a.w <= b.x || b.x + b.w <= a.x || a.y + a.h <= b.y || b.y + b.h <= a.y, `${a.keeper} and ${b.keeper} of ${n}`).toBe(true)
    }
  })

  it('leaves everybody at their place when one starts to work', () => {
    const of = crowd(6, 2), before = plan(of), after = plan({ ...of, keepers: of.keepers.map((k) => k.name === 'keeper-4' ? working(k.name, 9) : k) }, undefined, before.held, NOW + 90)
    const places = (p: Plan) => Object.fromEntries(p.seats.map((s) => [s.keeper, [s.x, s.y]]))
    expect(places(after.plan)).toEqual(places(before.plan))
  })
})

describe('the skyline', () => {
  const dayOf = (at: Readonly<Record<number, number>>) => Array.from({ length: DAY_SLOTS }, (_, slot) => at[slot] ?? 0)
  const withDay = (id: string, day: readonly (number | null)[]) => ({ ...flow(id, 1, [['a', 1]]), day })
  const room = Array.from({ length: DAY_SLOTS }, () => 40)
  const dotsAt = (sky: ReturnType<typeof skylineOf>, slot: number) => sky.runs.filter((r) => r.slot === slot).reduce((sum, r) => sum + r.dots, 0)

  it('says the number of a half hour that has more than its room, and lets the others keep theirs', () => {
    const usual = Object.fromEntries(Array.from({ length: 20 }, (_, i) => [i, 50])), sky = skylineOf([withDay('f', dayOf({ ...usual, 30: 5000 }))], 11, room, null)
    expect(sky.slots.flatMap(({ cut }, i) => cut ? [i] : [])).toEqual([30])
    expect(sky.slots[30]?.count).toEqual({ n: 5000, least: false })
    expect(dotsAt(sky, 30)).toBeGreaterThan(dotsAt(sky, 3))
    expect(sky.runs.every((r) => r.from + r.dots <= 40)).toBe(true)
  })

  it('does not cut the one busy half hour of a day with little in it', () => {
    expect(skylineOf([withDay('f', dayOf({ 4: 1, 9: 1, 30: 22 }))], 11, room, null).slots.some(s => s.cut)).toBe(false)
  })

  it('keeps a half hour that nobody counted apart from one without deliveries', () => {
    const sky = skylineOf([withDay('f', dayOf({ 4: 3 }).map((n, slot) => slot === 7 ? null : n))], 11, room, null)
    expect(sky.slots[7]?.count).toBeNull()
    expect(sky.slots[8]?.count).toEqual({ n: 0, least: false })
  })

  it('keeps the missing part of a slot when another flow reported zero, and of a peak when another day is missing', () => {
    const counted = withDay('counted', dayOf({ 30: 5000 }))
    const late = withDay('late', dayOf({}).map((n, i) => i === 7 ? null : n))
    const sky = skylineOf([counted, late], 11, room, null)
    expect(sky.slots[7]?.count).toEqual({ n: 0, least: true })
    expect(sky.slots[8]?.count).toEqual({ n: 0, least: false })
    const missing = { ...late, day: null, delivered: null }
    const usual = Object.fromEntries(Array.from({ length: 20 }, (_, i) => [i, 50]))
    const partial = skylineOf([withDay('high', dayOf({ ...usual, 30: 5000 })), missing], 11, room, null)
    expect(partial.slots[30]).toEqual({ count: { n: 5000, least: true }, cut: true })
  })

  it('never expands a group into its members or assigns a daily count to the selected slot', () => {
    const base = withDay('base', dayOf({ 1: 16, 2: 16 }))
    const reported = flow('desk', 2, [['group', 8], ['ada', 4]])
    const receivers = reported.receivers.map(r => r.end.title === 'group' ? {
      ...r, day: dayOf({ 1: 4, 2: 4 }),
      end: { ...r.end, key: 'group:desk', kind: 'group' as const, keepers: ['ada', 'bo', 'cy'] },
    } : r)
    const width = (sky: ReturnType<typeof skylineOf>) =>
      sky.runs.filter(r => r.flow === reported.id && r.slot === 1).length
    const onlyGroup = { ...reported, day: dayOf({ 1: 4, 2: 8 }), receivers }
    expect(width(skylineOf([base, onlyGroup], 11, room, null))).toBe(3)
    const both = { ...reported, day: dayOf({ 1: 8, 2: 4 }),
      receivers: receivers.map(r => r.day === null ? { ...r, day: dayOf({ 1: 4 }) } : r) }
    expect(width(skylineOf([base, both], 11, room, null))).toBe(5)
  })

  it('gives even one delivery a dot', () => {
    expect(dotsAt(skylineOf([withDay('much', dayOf({ 5: 9000 })), withDay('one', dayOf({ 6: 1 }))], 11, room, null), 6)).toBeGreaterThan(0)
  })
})

it('tells a line nobody could read from one that carried something and one that did not', () => {
  const { plan: p } = plan(scene(['ada', 'bo', 'cy'].map(name => working(name)), [flow('mail', 0, [['ada', 5], ['bo', null], ['cy', 0]])]))
  const drawn = new Map(p.threads.map(({ keeper: name, shows, traffic }) => [name, { shows, traffic }]))
  expect(drawn.get('ada')).toEqual({ shows: 'light', traffic: 'full' })
  expect(drawn.get('bo')).toEqual({ shows: 'light', traffic: 'broken' })
  expect(drawn.get('cy')).toEqual({ shows: 'dots', traffic: 'bare' })
})

it('says the same of a line that comes out only when it is pointed at', () => {
  const names = Array.from({ length: 60 }, (_, i) => 'keeper-' + i), counts = [5, null, 0]
  const { plan: p } = plan(scene(names.map(name => working(name)), names.map((name, i) => flow(name, 0, [[name, counts[i % 3] ?? null]]))))
  const hidden = p.threads.filter(t => t.shows === 'nothing')
  const seen = (traffic: string, lit: boolean, whole: boolean) => [...new Set(hidden.filter(t => t.traffic === traffic).map(t => drawnAs(t, lit, whole)))]
  expect(['full', 'broken', 'bare'].map(traffic => seen(traffic, true, false))).toEqual([['light'], ['light'], ['dots']])
  expect(['full', 'broken', 'bare'].map(traffic => seen(traffic, false, false))).toEqual([['nothing'], ['nothing'], ['nothing']])
  expect(['full', 'broken', 'bare'].map(traffic => seen(traffic, true, true))).toEqual([['nothing'], ['nothing'], ['nothing']])
})

it('tears a flow in one place, also while a line that does not show comes out', () => {
  const pairs = Array.from({ length: 30 }, (_, i) => ({ id: 'f' + i, near: 'near-' + i, asleep: 'asleep-' + i }))
  const keepers = pairs.flatMap(({ near, asleep }) => [keeper(near), keeper(asleep)])
  const before = plan(scene(keepers, pairs.map(({ id, near }) => flow(id, 0, [[near, 100]]))))
  // Whoever sleeps goes on sleeping when a flow comes to them. The newest event did not get there.
  const lost = { at: NOW - 60, what: 'mail', why: 'gone' }
  const facts = scene(keepers, pairs.map(({ id, near, asleep }) => {
    const made = flow(id, 0, [[near, 100], [asleep, 1]])
    return { ...made, lost, receivers: made.receivers.map(r => r.end.title === asleep ? { ...r, lost } : r) }
  }))
  const { plan: p } = plan(facts, undefined, before.held, NOW + 5)
  const line = p.threads.find(t => t.shows === 'nothing' && t.breaksAt !== null && p.lost.some(l => l.flow === t.flow))
  if (line === undefined) throw new Error('A flow with a row must lead to somebody who sleeps')
  const other = p.lost.find(l => l.flow !== line.flow), pair = pairs.find(({ id }) => id === line.flow)
  if (other === undefined || pair === undefined) throw new Error('Another flow must be lost, and this one must reach two')
  const torn = (lit: Thing | null) => {
    const { spills, stubs } = tornIn(p, lightingOf(facts, lit, null)), own = (one: { flow: string }) => one.flow === line.flow
    return { spills: spills.filter(own).length, stubs: stubs.filter(own).length }
  }
  expect(torn(null)).toEqual({ spills: 1, stubs: 1 })
  expect(torn({ kind: 'flow', id: line.flow })).toEqual({ spills: 1, stubs: 0 })
  expect(torn({ kind: 'keeper', id: line.keeper })).toEqual({ spills: 1, stubs: 0 })
  // Neither another flow nor the other Keeper of this one brings that line out.
  expect(torn({ kind: 'flow', id: other.flow })).toEqual({ spills: 1, stubs: 1 })
  expect(torn({ kind: 'keeper', id: pair.near })).toEqual({ spills: 1, stubs: 1 })
})

it('keeps a group connection visible without assigning its volume to any member', () => {
  const { plan: p } = plan(mixedQueues(['ada', 'bo'], 2000))
  const group = p.threads.filter(t => t.end === 'group:team')
  expect(group.map(t => t.keeper).sort()).toEqual(['ada', 'bo'])
  for (const t of group) expect(t).toMatchObject({ load: null, waiting: 0, shows: 'light' })
  expect(p.threads.find(t => t.end === 'keeper:ada')).toMatchObject({ load: 1, waiting: 1 })
})
