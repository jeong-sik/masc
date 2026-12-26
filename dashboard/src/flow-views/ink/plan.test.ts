import { beforeAll, describe, expect, it, vi } from 'vitest'
import { flow, keeper, mixedQueues, NOW, scene, working } from '../kit/scenes.test-fixture'
import type { Measure } from '../kit/words'
import { FLOW_TINTS, type FlowScene } from '../scene'
import type { Area } from './easel'
import { countAtUnitHeight, numberWidth } from './figures'
import { timeAt } from './marks'
import { nearestLot, springsOf } from './shore'
import { moodOf } from './picture'
import { boxOf, groundOf, planOf, thingAt, type Held, type Plan } from './plan'

it('reserves space for every digit while a grouped counter changes', () => {
  const reserved = countAtUnitHeight(1_111).width
  for (let digit = 0; digit < 10; digit++) {
    const { width, text } = countAtUnitHeight(1_000 + digit * 111)
    expect(width).toBe(reserved)
    expect(width).toBeGreaterThanOrEqual(numberWidth(text, 1) - Number.EPSILON * 10)
  }
})

const wide = (text: string, font: string) => [...text].length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 12) * 0.55

it('keeps the requested row even across a wide canvas and falls back when it has no usable lot', () => {
  const lots = [
    { x: 4, row: 'mid', heavy: false },
    { x: 4, row: 'near', heavy: true },
    { x: 14_000, row: 'near', heavy: false },
    { x: 12_000, row: 'near', heavy: false },
  ] as const
  expect(nearestLot(lots, 4, 'near')).toBe(3)
  expect(nearestLot(lots, 4, null)).toBe(0)
  expect(nearestLot(lots.slice(0, 2), 4, 'near')).toBe(0)
  expect(nearestLot([lots[1]], 4, 'near')).toBeNull()
})

const measure: Measure = wide
beforeAll(() => {
  // The brush faces ask a canvas how wide they are.
  vi.stubGlobal('OffscreenCanvas', class { getContext() { return { font: '', scale() {}, measureText(text: string) { return { width: wide(text, this.font) } } } } })
})

/** Every `busy`th Keeper works, and every fifth has work waiting. */
function crowd(keepers: number, flows: number, busy = 3): FlowScene {
  const names = Array.from({ length: keepers }, (_, i) => `family-${i % 7}-keeper-${i}`)
  return scene(
    names.map((name, i) => i % busy === 0 ? working(name, i % 5 === 0 ? i : 0) : keeper(name, { backlog: i % 15 === 0 ? i * 7 : 0 })),
    Array.from({ length: keepers === 0 ? 0 : flows }, (_, i) => {
      const reached = new Set(Array.from({ length: 1 + i % 9 }, (_, k) => names[(i * 7 + k * 3) % keepers] ?? ''))
      return flow(`f${i}`, i % FLOW_TINTS, [...reached].map((name, k) => [name, i % 11 === 10 ? 0 : 900 / ((i + 1) * (k + 1)) | 0]))
    }),
    { asks: names.slice(0, 5).map((name, i) => ({ id: `a${i}`, keeper: name, askedAt: NOW - i * 90, text: 'Which of the two?', questionCount: 1, canAnswer: i !== 1 })) },
  )
}
const SIZES = [{ width: 1670, height: 950 }, { width: 1712, height: 820 }, { width: 1304, height: 730 }]
const plan = (of: FlowScene, size = { width: 1712, height: 820 }, held: Held | null = null, unix = NOW) => planOf(of, size, unix, held, () => null, () => 60, measure)
const overlap = (a: Area, b: Area) => a.x < b.x + b.w - 0.5 && b.x < a.x + a.w - 0.5 && a.y < b.y + b.h - 0.5 && b.y < a.y + a.h - 0.5
const pairs = (areas: readonly Area[]) => areas.flatMap((a, i) => areas.slice(i + 1).filter((b) => overlap(a, b)).map((b) => [a, b]))
const placeOf = (p: Plan, name: string) => { const lot = p.stands.get(name)?.lot; return lot === undefined ? null : [lot.row, Math.round(lot.x), Math.round(lot.foot)] }

const CROWDS = [[0, 0, 3], [1, 1, 1], [4, 2, 3], [16, 16, 3], [59, 17, 3], [59, 17, 1], [140, 45, 4]] as const

describe.each(SIZES)('a painting of $width x $height', (size) => {
  it.each(CROWDS)('of %i Keepers and %i flows gives everything a place on the sheet that can be pressed', (keepers, flows, busy) => {
    const of = crowd(keepers, flows, busy), { plan: p } = plan(of, size)
    const things = [...of.keepers.map(({ name }) => ({ kind: 'keeper', id: name }) as const), ...(of.flows ?? []).map(({ id }) => ({ kind: 'flow', id }) as const), ...(of.asks ?? []).map(({ id }) => ({ kind: 'ask', id }) as const)]
    for (const thing of things) {
      const box = boxOf(p, thing)
      expect(box, `${thing.kind} ${thing.id}`).not.toBeNull()
      if (box === null) continue
      // The hand needs so much room, except where sleepers sit close together.
      if (thing.kind !== 'keeper') expect(Math.min(box.width, box.height), `${thing.kind} ${thing.id}`).toBeGreaterThanOrEqual(24)
      expect(box.x >= -1 && box.y >= -1 && box.x + box.width <= size.width + 1 && box.y + box.height <= size.height + 1, `${thing.kind} ${thing.id} ${JSON.stringify(box)}`).toBe(true)
      const found = Array.from({ length: 49 }, (_, i) => thingAt(p, box.x + (i % 7 + 0.5) / 7 * box.width, box.y + (Math.floor(i / 7) + 0.5) / 7 * box.height))
      expect(found.some((t) => t?.kind === thing.kind && t.id === thing.id), `${thing.kind} ${thing.id} is covered`).toBe(true)
    }
  })

  it.each(CROWDS)('of %i Keepers and %i flows keeps titles, scrolls and rows apart', (keepers, flows, busy) => {
    const { plan: p } = plan(crowd(keepers, flows, busy), size)
    expect(pairs([...p.titles.map((t) => t.area), ...p.scrolls.map((s) => s.area), p.head.area])).toEqual([])
    expect(pairs(p.marks.map((m) => m.area))).toEqual([])
    const written = p.titles.filter((t) => t.number !== null).sort((a, b) => (b.peak.flow.delivered ?? 0) - (a.peak.flow.delivered ?? 0))
    for (const [i, t] of written.entries()) if (i > 0) expect(t.high, t.peak.flow.name).toBeLessThanOrEqual((written[i - 1]?.high ?? 0) + 0.5)
    const ashore = [...p.stands.values()].filter((s) => s.lot.row !== 'boat')
    expect(pairs(ashore.map(({ lot }) => ({ x: lot.x - 17 * lot.u, y: lot.foot - 46 * lot.u, w: 34 * lot.u, h: 46 * lot.u })))).toEqual([])
    // The time over a flame stays under the names and counts of the row behind it.
    for (const s of ashore) if (s.keeper.activity === 'turning') expect(timeAt(s, NOW, p.candle) - 14, `${s.keeper.name} in ${s.lot.row}`).toBeGreaterThan(s.lot.sky - 4)
  })
})

describe('who has a place', () => {
  const before = crowd(59, 17)
  it('keeps it when others start and end their turns', () => {
    const { plan: first, held } = plan(before), names = before.keepers.map((k) => k.name), woken = names[1] ?? '', done = names[3] ?? ''
    const after: FlowScene = { ...before, keepers: before.keepers.map((k) => k.name === woken ? { ...k, activity: 'turning', turnStartedAt: NOW } : k.name === done ? { ...k, activity: 'idle', turnStartedAt: null } : k) }
    const { plan: second } = plan(after, undefined, held, NOW + 5)
    for (const name of names) if (name !== woken) expect(placeOf(second, name), name).toEqual(placeOf(first, name))
    expect(second.stands.get(woken)?.lot.row).not.toBe('boat')
  })
  it('moves nobody else however many wake, and nobody is lost', () => {
    const quiet: FlowScene = { ...before, keepers: before.keepers.map((k) => ({ ...k, activity: 'idle', turnStartedAt: null, backlog: 0 })) }
    let { plan: last, held } = plan(quiet), now = quiet
    for (const [i, { name }] of quiet.keepers.entries()) {
      now = { ...now, keepers: now.keepers.map((k) => k.name === name ? { ...k, activity: 'turning', turnStartedAt: NOW + i, backlog: i } : k) }
      const next = plan(now, undefined, held, NOW + i)
      for (const other of quiet.keepers) if (other.name !== name) expect(placeOf(next.plan, other.name), `${other.name} when ${name} wakes`).toEqual(placeOf(last, other.name))
      expect(next.plan.stands.size).toBe(quiet.keepers.length)
      ;({ plan: last, held } = next)
    }
  })
  it('is still there when many fall asleep one after another', () => {
    for (const [size, count] of [[{ width: 1712, height: 820 }, 59], [{ width: 1040, height: 700 }, 40]] as const) {
      let now = crowd(count, 17, 1), { held } = plan(now, size)
      for (const [i, { name }] of now.keepers.entries()) {
        now = { ...now, keepers: now.keepers.map((k) => k.name === name ? { ...k, activity: 'idle', turnStartedAt: null, backlog: 0 } : k) }
        const next = plan(now, size, held, NOW + (i + 1) * 45)
        held = next.held
        expect(now.keepers.flatMap((k) => next.plan.stands.has(k.name) ? [] : [k.name]), `${size.width}x${size.height} when ${i + 1} of ${count} sleep`).toEqual([])
      }
    }
  })
  it('can still be pressed when flows come one by one', () => {
    for (const size of [{ width: 1180, height: 820 }, { width: 1366, height: 820 }]) {
      const all = crowd(20, 45), flows = all.flows ?? []
      let held: Held | null = null
      for (let n = 6; n <= flows.length; n += 3) {
        const next = plan({ ...all, asks: [], flows: flows.slice(0, n) }, size, held, NOW + n), { peaks, titles } = next.plan
        held = next.held
        // Along its own ridge, or on its name.
        const seen = (p: (typeof peaks)[number]) => titles.some((t) => t.peak.flow.id === p.flow.id) || Array.from({ length: 24 }, (_, i) => p.x + ((i + 0.5) / 24 - 0.5) * p.w).some((x) => { const thing = thingAt(next.plan, x, p.sky(x) + 1); return thing?.kind === 'flow' && thing.id === p.flow.id })
        expect(peaks.flatMap((p) => seen(p) ? [] : [p.flow.id]), `${size.width}x${size.height} with ${n}`).toEqual([])
      }
    }
  })
  it('keeps its mountain when a new flow comes', () => {
    const { plan: first, held } = plan(before), { plan: second } = plan({ ...before, flows: [...before.flows ?? [], flow('new', 9, [[before.keepers[0]?.name ?? '', 30]])] }, undefined, held)
    for (const p of first.peaks) expect(second.peaks.find((q) => q.flow.id === p.flow.id)?.x).toBe(p.x)
    expect(second.peaks.some((p) => p.flow.id === 'new')).toBe(true)
  })
})

describe('what a flow did not do', () => {
  const lost = { at: NOW - 60, what: 'keeper', why: 'gone' }
  const line = (of: Plan, name: string) => of.streams.find((s) => s.keepers.includes(name))
  it('reaches somebody who got nothing yet with a line that brought nothing', () => {
    const { plan: p } = plan(scene([working('one', 4), keeper('two'), keeper('three')], [flow('a', 1, [['one', 9], ['two', 0]])]))
    expect(line(p, 'one')?.dry).toBe(false)
    expect(line(p, 'two')?.dry).toBe(true)
    expect(line(p, 'three')).toBeUndefined()
  })
  it('tears the line that lost something, also of a flow that delivered nothing and of one whose Keeper is gone', () => {
    const torn = { ...flow('a', 1, [['one', 0]]), lost }, [receiver] = torn.receivers
    if (receiver === undefined) throw new Error('no receiver')
    const { plan: known } = plan(scene([working('one')], [{ ...torn, receivers: [{ ...receiver, lost }] }]))
    expect(line(known, 'one')?.tear).not.toBeNull()
    const { plan: gone } = plan(scene([keeper('two')], [torn]))
    expect(gone.streams.filter((s) => s.tear !== null)).toHaveLength(1)
  })
  it('says what nobody came for before what a running turn took', () => {
    const waits = (id: string, count: number, takenBy: string[]) => { const f = flow(id, 1, [['one', 9]]); return { ...f, receivers: f.receivers.map((r) => ({ ...r, waiting: { count, oldestAt: NOW - 90, takenBy } })) } }
    const left = (...flows: ReturnType<typeof waits>[]) => plan(scene([working('one', 4)], flows)).plan.left.map(({ count, taken }) => ({ count, taken }))
    expect(left(waits('a', 3, ['one']))).toEqual([{ count: 3, taken: true }])
    expect(left(waits('a', 3, ['one']), waits('b', 2, []))).toEqual([{ count: 2, taken: false }])
    expect(left(waits('b', 2, []), waits('a', 3, ['one']))).toEqual([{ count: 2, taken: false }])
  })
  it('gives no hand a line out of a flow that is not theirs to change', () => {
    const mine = scene([keeper('one')], [flow('a', 1, [['one', 9]])])
    const grip = (of: FlowScene) => { const { plan: made } = plan(of), at = made.peaks[0]; return at === undefined ? null : groundOf(made, of).gripAt(at.x, made.room.foot - at.h * 0.4) }
    expect(grip(mine)).toEqual({ kind: 'flow', id: 'a' })
    expect(grip({ ...mine, flows: mine.flows?.map((f) => ({ ...f, canChange: false })) ?? null })).toBeNull()
  })
})

it('paints one that has stopped otherwise than one nobody could read', () => {
  expect(moodOf(keeper('one', { activity: 'down' }))).not.toBe(moodOf(keeper('one', { activity: 'unobserved' })))
})

it('does not count who works while no turn could be read', () => {
  const works = (...activities: ('unobserved' | 'down' | 'idle' | 'turning')[]) => plan(scene(activities.map((activity, i) => keeper(`k${i}`, { activity })), [])).plan.head.works
  expect(works('unobserved', 'down')).toBe('?')
  expect(works('unobserved', 'idle')).toBe('?')
  expect(works('unobserved', 'turning')).toBe('1+')
  expect(works('idle', 'turning')).toBe('1')
  expect(works('idle', 'down')).toBe('0')
})

it.each([
  { members: ['ada'], sent: 2000 },
  { members: ['ada', 'bo'], sent: 2000 },
  { members: ['ada', 'bo'], sent: 0 },
])('uses the nearest member only for drawing water, never as the group queue owner (%j)', ({ members, sent }) => {
  const of = mixedQueues(members, sent)
  const { plan: p } = plan(of)
  expect(p.streams.find(s => s.end === 'group:team')).toMatchObject({ waiting: null, keepers: members })
  expect(p.left).toMatchObject([{ keeper: 'ada', count: 1, oldestAt: NOW - 30 }])
  const springs = springsOf(of.flows ?? [], p.peaks)
  expect(springs.get('ada')?.n).toBe(1)
  if (members.length > 1 && sent > 0) expect(springs.get('bo')?.n).toBeNull()
})
