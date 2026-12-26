import { describe, expect, it } from 'vitest'
import { canvasGround } from '../kit/canvas'
import { keeper, NOW, sample, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { crown, inlayOf } from './plan'

describe('the inlaid cabinet', () => {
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
        const content = [...layout.panels, ...layout.edge]
        expect(content.every(c => c.y + c.height <= r.y || c.y >= r.y + r.height)).toBe(true)
      }
    })
  }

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
