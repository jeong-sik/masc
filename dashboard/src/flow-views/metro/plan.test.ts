import { describe, expect, it } from 'vitest'
import { canvasGround, findRegion } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { cornersOf, stretchesOf, widthsOf } from './map'
import { mapOf } from './plan'

describe('the route map', () => {
  for (const [width, height, count, routes] of [[1040, 504, 140, 45], [1670, 950, 59, 17], [1304, 730, 4, 2], [1040, 504, 0, 0]] as const) {
    it(`opens each station, notice and route after scrolling at ${width} by ${height}`, () => {
      const facts = sample(count, routes), view = { width, height }
      checkTargets(facts, view, mapOf(facts, view))
    })
  }

  it('keeps active and quiet stations in place when traffic changes', () => {
    const s = sample(59, 17), view = { width: 1040, height: 600 }
    const first = mapOf(s, view)
    const next = mapOf({ ...s, keepers: s.keepers.map(k => working(k.name, 21)),
      flows: s.flows && [...s.flows].reverse().map(f => ({ ...f, delivered: 72 })) }, view, first)
    for (const k of s.keepers) {
      const thing = { kind: 'keeper', id: k.name } as const
      const before = findRegion(first, thing)
      expect(findRegion(next, thing)).toMatchObject({ x: before?.x, y: before?.y })
    }
  })

  it('exposes the real endpoint of a line spanning several rows even at the turn', () => {
    const keepers = Array.from({ length: 49 }, (_, i) => keeper(`name-${i}`))
    const f = flow('one', 0, keepers.map(k => [k.name, 12]))
    const view = { width: 1040, height: 504 }
    const facts = scene(keepers, [f, flow('empty', 1, [])])
    const layout = mapOf(facts, view)
    checkTargets(facts, view, layout)
    for (const { stations, reverse } of layout.strips) {
      const port = stations[0]?.port
      if (!port || !reverse) continue
      const hand = canvasGround(layout, view, () => port.y)
      expect(hand.gripAt(port.x + 12, 12)).toEqual({ kind: 'end', flow: f.id, end: port.end })
    }
  })

  it('runs level or at 45 degrees, and joins a line that goes on below to where it goes on', () => {
    const facts = sample(140, 45), layout = mapOf(facts, { width: 1040, height: 504 })
    for (const strip of layout.strips) {
      const stops = [strip.start, ...strip.stations.map(s => s.point)], corners = cornersOf(stops)
      for (const stop of stops) expect(corners).toContainEqual(stop)
      for (const [n, to] of corners.entries()) {
        const from = corners[n - 1]
        if (!from || Math.abs(to.y - from.y) < 0.01) continue
        expect(Math.abs(to.x - from.x)).toBeCloseTo(Math.abs(to.y - from.y))
      }
    }
  })

  it('breaks a line only where nobody could read what came to all who are still ahead', () => {
    const names = Array.from({ length: 12 }, (_, i) => 'stop-' + i), view = { width: 1040, height: 504 }
    const seen = (counts: readonly (number | null)[], on = true) => {
      const line = { ...flow('one', 0, names.map((n, i) => [n, counts[i] ?? null])), on }
      const { strips } = mapOf(scene(names.map(n => keeper(n)), [line]), view)
      return strips.map(strip => ({ strip, stretches: stretchesOf(strip) }))
    }
    const most = names.map(() => 4), kinds = (rows: ReturnType<typeof seen>) => rows.map(row => row.stretches.map(s => s.traffic))
    const middle = seen(most.map((n, i) => i === 3 ? null : n))
    expect(middle.length).toBeGreaterThan(1)
    expect(kinds(middle)).toEqual(middle.map(() => ['full']))
    const last = seen(most.map((n, i) => i === 11 ? null : n)), end = last.at(-1)
    expect(kinds(last)).toEqual(last.map((_, i) => i === last.length - 1 ? ['full', 'broken'] : ['full']))
    expect(end?.stretches.at(-1)?.corners[0]).toEqual(end?.strip.stations.at(-2)?.point)
    expect(kinds(seen(names.map(() => 0)))).toEqual(middle.map(() => ['bare']))
    expect(kinds(seen(names.map(() => null)))).toEqual(middle.map(() => ['broken']))
    expect(kinds(seen(most, false))).toEqual(middle.map(() => ['broken']))
    // However it is cut, it is one line without a gap.
    for (const { strip, stretches } of last) {
      expect(stretches[0]?.corners[0]).toEqual(strip.start)
      for (const [i, { corners }] of stretches.entries()) if (i > 0) expect(corners[0]).toEqual(stretches[i - 1]?.corners.at(-1))
      expect(stretches.at(-1)?.corners.at(-1)).toEqual(strip.next ?? strip.stations.at(-1)?.point)
    }
  })

  it('measures lines by what could be read, also when no day is whole', () => {
    const flows = [flow('much', 0, [['a', 900], ['b', null]]), flow('little', 1, [['a', 9], ['b', null]]), flow('none', 2, [['a', 0]])]
    const unread = flows.map((f, i) => i < 2 ? { ...f, delivered: null } : f)
    expect(widthsOf(unread)).toEqual(widthsOf(flows))
    const [much = 0, little = 0, none = 0] = widthsOf(unread).values()
    expect(much).toBeGreaterThan(little)
    expect(little).toBeGreaterThan(none)
  })

  it('lays paper as far down as the timetable goes', () => {
    const flows = Array.from({ length: 40 }, (_, i) => flow('empty-' + i, 0, []))
    const layout = mapOf(scene([keeper('one')], flows), { width: 1670, height: 600 })
    expect(layout.legend.y + layout.legend.height).toBeGreaterThan(600)
    expect(layout.paper.y + layout.paper.height).toBe(layout.height)
  })

  it('goes straight down where a long line turns at the edge', () => {
    const people = Array.from({ length: 23 }, (_, i) => keeper(`name-${i}`))
    const facts = scene(people, [flow('long', 0, people.map(k => [k.name, 3])), flow('short', 1, [['name-0', 2]])])
    const parts = mapOf(facts, { width: 1040, height: 504 }).strips.filter(s => s.route.flow.id === 'long')
    expect(parts.length).toBeGreaterThan(2)
    for (const [i, part] of parts.entries()) {
      const after = parts[i + 1], end = part.stations.at(-1)?.point
      expect(part.next).toEqual(after?.start ?? null)
      if (!after || !end) continue
      expect(Math.abs(after.start.x - end.x)).toBeLessThan(Math.abs(end.x - (part.stations.at(-2)?.point.x ?? Infinity)))
    }
  })
})
