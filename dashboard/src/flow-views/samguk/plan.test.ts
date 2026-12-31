import { describe, expect, it } from 'vitest'
import { canvasGround } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { atlasOf } from './plan'

describe('the province map', () => {
  it('measures by what could be read when no flow was read in full', () => {
    const flows = [flow('much', 0, [['a', 900], ['b', null]]), flow('little', 1, [['a', 9]])]
    const facts = scene([keeper('a'), keeper('b')], flows.map(f => ({ ...f, delivered: null })))
    expect(atlasOf(facts, { width: 1600, height: 900 }).peak).toBe(900)
  })

  for (const [width, height, keepers, flows] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2],
    [1040, 504, 91, 0], [1304, 730, 0, 0]] as const) {
    it(`reveals the roster and the gates with ${keepers} people at ${width} by ${height}`, () => {
      const s = sample(keepers, flows), view = { width, height }, page = atlasOf(s, view)
      checkTargets(s, view, page)
      expect(page.officers.map(r => r.keeper.name).sort()).toEqual(s.keepers.map(k => k.name).sort())
      for (const region of page.regions) if (region.kind === 'ask') {
        expect(region.y + region.height).toBeLessThanOrEqual(height)
        expect(region.y + region.height <= page.area.y || region.y >= page.area.y + page.area.height).toBe(true)
      }
    })
  }

  it('carries one extra receiver to a new road and preserves the real grip of every gate', () => {
    const view = { width: 1040, height: 504 }
    for (const seats of [4, 5, 8, 9, 99]) {
      const people = Array.from({ length: seats }, (_, i) => i % 3 ? keeper('keeper-' + i) : working('keeper-' + i, 21))
      const group = flow('whole', 0, people.map(k => [k.name, 7]))
      const s = scene(people, [group])
      const page = atlasOf(s, view)
      expect(page.provinces.flatMap(r => r.places.map(b => b.stop.keeper?.name))).toEqual(people.map(k => k.name))
      for (const province of page.provinces) {
        const hand = canvasGround(page, view, () => province.y)
        expect(province.x + province.width).toBeLessThanOrEqual(page.roll.x)
        for (const { port, stop, x, width, y, height } of province.places) {
          expect(hand.keeperAt(x + width / 2, y + height / 2 - province.y)).toBe(stop.keeper?.name)
          expect(hand.gripAt(port.x + 12, port.y + 12 - province.y)).toEqual({
            kind: 'end', flow: group.id, end: stop.receiver.end.key,
          })
        }
      }
    }
  })
})
