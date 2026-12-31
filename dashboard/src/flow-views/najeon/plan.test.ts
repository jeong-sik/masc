import { describe, expect, it } from 'vitest'
import { canvasGround } from '../kit/canvas'
import { flow, keeper, NOW, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { crown, inlayOf } from './plan'

describe('the inlaid cabinet', () => {
  it('measures by what could be read when no flow was read in full', () => {
    const flows = [flow('much', 0, [['a', 900], ['b', null]]), flow('little', 1, [['a', 9]])]
    const facts = scene([keeper('a'), keeper('b')], flows.map(f => ({ ...f, delivered: null })))
    expect(inlayOf(facts, { width: 1600, height: 900 }).peak).toBe(900)
  })

  for (const [width, height, keepers, flows] of [[1040, 504, 140, 45], [1600, 900, 59, 17],
    [1304, 730, 4, 2], [1040, 504, 56, 0], [1304, 730, 0, 0]] as const) {
    it(`opens each medallion and flower at ${width} by ${height} with ${keepers} people`, () => {
      const view = { width, height }, facts = sample(keepers, flows)
      const layout = inlayOf(facts, view)
      checkTargets(facts, view, layout)
      for (const r of layout.regions) if (r.kind === 'ask') {
        expect(r.y + r.height).toBeLessThanOrEqual(height)
        const hand = canvasGround(layout, view, () => 0)
        expect(hand.thingAt(r.x + 3, r.y + 14)).toEqual({ kind: 'ask', id: r.ask.id })
        expect(hand.gripAt(r.x + r.width - 3, r.y + r.height - 3)).toBeNull()
        const content = [...layout.sprays, ...layout.edge]
        expect(content.every(c => c.y + c.height <= r.y || c.y >= r.y + r.height)).toBe(true)
      }
    })
  }

  it('lets no medallion touch another where long and short queues take turns', () => {
    const people = Array.from({ length: 40 }, (_, i) => keeper('lamp-' + i, { backlog: i % 2 === 0 ? 40 : 1 }))
    const facts = scene(people, [flow('all', 0, people.map(k => [k.name, 3]))]), view = { width: 1600, height: 900 }
    const { sprays } = inlayOf(facts, view), places = sprays.flatMap(spray => spray.places)
    for (const [i, a] of places.entries()) for (const b of places.slice(i + 1)) {
      expect(a.x + a.width <= b.x + 0.01 || b.x + b.width <= a.x + 0.01 || a.y + a.height <= b.y + 0.01 || b.y + b.height <= a.y + 0.01).toBe(true)
    }
  })

  it('lengthens the crown only for the observed age of a running turn', () => {
    const lamp = working('one')
    const noTime = { ...lamp, turnStartedAt: null }
    expect(crown(keeper('two', { turnStartedAt: NOW - 80 }), NOW, 13)).toBe(0)
    expect(crown(noTime, NOW + 900, 13)).toBe(crown(noTime, NOW, 13))
    expect(crown(lamp, NOW, 13)).toBeGreaterThan(crown(noTime, NOW, 13))
    expect(crown(lamp, NOW + 900, 13)).toBeGreaterThan(crown(lamp, NOW, 13))
    expect(crown(lamp, NOW + 50000, 13)).toBeLessThanOrEqual(13)
  })
})
