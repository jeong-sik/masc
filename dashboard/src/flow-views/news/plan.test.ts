import { describe, expect, it } from 'vitest'
import { canvasGround, findRegion } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { DAY_SLOTS } from '../scene'
import { pageOf } from './plan'

describe('the newspaper', () => {
  for (const [width, height, count, routes] of [[1040, 504, 140, 45], [1670, 950, 59, 17], [1220, 660, 4, 2], [1312, 710, 0, 0]] as const) {
    it(`opens each article, photograph, folded item and face at ${width} by ${height}`, () => {
      const s = sample(count, routes), view = { width, height }
      const page = pageOf(s, view)
      checkTargets(s, view, page)
      const first = s.asks?.[0]
      if (first) expect(canvasGround(page, view, () => 0).thingAt(page.mast.x + 40, page.mast.y + 36))
        .toEqual({ kind: 'ask', id: first.id })
    })
  }

  it('keeps a missing interval blank beside a measured zero and scales the bars from the observations', () => {
    const day = [null, 0, 4, 8, ...Array.from({ length: DAY_SLOTS - 4 }, () => 0)]
    const read = { ...flow('known', 1, [['one', 12]]), day }
    const unknown = { ...flow('unknown', 2, []), delivered: null }
    const off = { ...read, id: 'off', on: false }
    const s = scene([working('one', 8), keeper('none', { backlog: null })], [unknown, off, read])
    const view = { width: 1200, height: 700 }
    const page = pageOf(s, view)
    const columns = page.bands.find(b => b.flow === read)?.columns
    expect(columns?.[0]).toBeNull()
    expect(columns?.[1]?.height).toBe(0)
    expect(columns?.[2]?.height).toBeGreaterThan(0)
    expect(columns?.[3]?.height).toBe(2 * (columns?.[2]?.height ?? 0))
    expect(page.bands.some(b => b.flow === unknown || b.flow === off)).toBe(false)
    expect(page.photos.has('none')).toBe(false)
    checkTargets(s, view, page)
  })

  it('preserves the order of turns still underway when one ends and another begins', () => {
    const s = scene(['one', 'two', 'three'].map(n => working(n)), [])
    const view = { width: 1600, height: 900 }
    const first = pageOf(s, view)
    const changed = scene([working('three'), working('four'), working('one'), keeper('two')], [])
    const next = pageOf(changed, view, first)
    for (const id of ['one', 'three']) {
      const place = { kind: 'keeper', id } as const
      expect(findRegion(next, place)?.y).toBe(findRegion(first, place)?.y)
    }
    checkTargets(changed, view, next)
  })
})
