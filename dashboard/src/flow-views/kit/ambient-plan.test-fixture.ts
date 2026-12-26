import { describe, expect, it } from 'vitest'
import { spreadOf, type Spacing } from './ambient-plan'
import { canvasGround, findRegion } from './canvas'
import { sample } from './scenes.test-fixture'
import { checkTargets } from './targets.test-fixture'

export function checkSpread(name: string, spacing: Spacing) {
  describe(name, () => {
    for (const [width, height, people, routes] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2]] as const) {
      it(`opens a question, flow and Keeper on entry, and every remaining target on scroll at ${width}×${height}`, () => {
        const s = sample(people, routes), view = { width, height }
        const page = spreadOf(s, view, spacing)
        checkTargets(s, view, page)
        const cut = page.regions.filter(r => r.y < height - 0.01 && r.y + r.height > height + 0.01)
        expect(cut).toEqual([])
        const hand = canvasGround(page, view, () => 0)
        for (const kind of ['keeper', 'flow', 'ask'] as const) {
          const r = page.regions.find(item => item.kind === kind)
          if (!r) throw new Error(kind)
          expect(hand.thingAt(r.x + r.width / 2, r.y + r.height / 2)?.kind).toBe(kind)
        }
        if (people === 4) expect(page.height).toBe(height)
        else expect(page.height).toBeGreaterThan(height)
      })
    }

    it('keeps the same person under the pointer as questions arrive and flow access is withdrawn', () => {
      const view = { width: 1040, height: 504 }
      const s = sample(4, 2)
      const r = findRegion(spreadOf(s, view, spacing), { kind: 'keeper', id: 'morning-editor' })
      if (!r || !s.asks?.[0]) throw new Error('missing person or question')
      const [ask] = s.asks
      const asks = Array.from({ length: 9 }, (_, i) => ({ ...ask, id: String(i) }))
      const larger = { ...s, asks }
      checkTargets(larger, view, spreadOf(larger, view, spacing))
      for (const scene of [larger, { ...s, asks: null, flows: null }, { ...s, asks: [], flows: [] }]) {
        const hand = canvasGround(spreadOf(scene, view, spacing), view, () => 0)
        expect(hand.keeperAt(r.x + r.width / 2, r.y + r.height / 2)).toBe('morning-editor')
      }
    })
  })
}
