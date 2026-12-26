import { describe, expect, it } from 'vitest'
import { canvasGround, findRegion } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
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
})
