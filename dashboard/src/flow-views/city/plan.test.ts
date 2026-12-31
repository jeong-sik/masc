import { describe, expect, it } from 'vitest'
import { canvasGround, findRegion } from '../kit/canvas'
import { end, flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { depotFor, districtOf } from './plan'

describe('the city', () => {
  it('measures by what could be read when no flow was read in full', () => {
    const flows = [flow('much', 0, [['a', 900], ['b', null]]), flow('little', 1, [['a', 9]])]
    const facts = scene([keeper('a'), keeper('b')], flows.map(f => ({ ...f, delivered: null })))
    expect(districtOf(facts, { width: 1600, height: 900 }).peak).toBe(900)
  })

  it('uses the supplied source role, never the first member or a parsed address', () => {
    const individual = end('ada')
    const group = { ...individual, kind: 'group' as const }
    expect(depotFor([individual])).toEqual({ kind: 'portrait', name: 'ada' })
    expect(depotFor([group])).toEqual({ kind: 'building' })
    expect(depotFor([individual, group])).toEqual({ kind: 'building' })
    expect(depotFor([end('ada', [])])).toEqual({ kind: 'building' })
    expect(depotFor([])).toEqual({ kind: 'building' })
    expect(depotFor([{ ...individual, kind: 'other', keepers: [] }])).toEqual({ kind: 'antenna' })
  })

  for (const [width, height, people, routes] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2],
    [1040, 504, 122, 0], [1304, 730, 0, 0]] as const) {
    it(`opens the tower at each address with ${people} Keepers at ${width} by ${height}`, () => {
      const s = sample(people, routes), view = { width, height }
      const plan = districtOf(s, view)
      checkTargets(s, view, plan)
      const plots = [...plan.streets.flatMap(a => [a.source, ...a.places]), ...plan.edge]
      for (const [i, a] of plots.entries()) {
        expect(plots.slice(i + 1).some(b =>
          a.x + a.width > b.x + 0.01 && b.x + b.width > a.x + 0.01 &&
          a.y + a.height > b.y + 0.01 && b.y + b.height > a.y + 0.01)).toBe(false)
      }
    })
  }

  it('keeps the same addresses when lights go on, even over several rows', () => {
    const people = Array.from({ length: 43 }, (_, i) => keeper('writer-' + i))
    const main = flow('street', 2, people.map(k => [k.name, 4]))
    const side = flow('turn', 3, [['writer-39', 0]])
    const view = { width: 1040, height: 504 }
    const before = districtOf(scene(people, [main, side]), view)
    const s = scene(people.map(k => working(k.name, 12)), [{ ...side, delivered: 922 }, main])
    const after = districtOf(s, view, before)
    checkTargets(s, view, after)
    expect(after.streets.length).toBeGreaterThan(2)
    for (const k of people) {
      const target = { kind: 'keeper', id: k.name } as const
      const box = findRegion(before, target)
      expect(findRegion(after, target)).toMatchObject({ x: box?.x, y: box?.y })
    }
    const last = after.streets.at(-1)?.places.at(-1)
    if (!last) throw new Error('missing terminal')
    expect(last.stop.transfer).toBe(1)
    const hand = canvasGround(after, view, () => last.y)
    expect(hand.gripAt(last.port.x + 9, last.port.y + 9 - last.y))
      .toEqual({ kind: 'end', flow: 'turn', end: 'keeper:writer-39' })
  })
})
