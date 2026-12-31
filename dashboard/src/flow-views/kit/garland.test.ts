import { describe, expect, it } from 'vitest'
import type { Box } from '../look'
import { alongTrail, garlandsIn, mostCarried, trafficOf, trailTo, type Measures } from './garland'
import { routesOf } from './routes'
import { flow, keeper, sample, scene, working } from './scenes.test-fixture'

const size: Measures = {
  source: () => ({ width: 160, above: 130, below: 40 }),
  place: { width: 126, tall: 140, aside: 12, down: 60, radius: 38 },
  wide: { width: 186, tall: 150, aside: 34, down: 66, radius: 46 },
  lane: 20, between: 24, apart: 4, swing: 30, length: 560,
}
const room = { x: 20, y: 100, width: 1000, height: 700 }
const touch = (a: Box, b: Box) => a.x < b.x + b.width - 0.01 && b.x < a.x + a.width - 0.01
  && a.y < b.y + b.height - 0.01 && b.y < a.y + a.height - 0.01

describe('flows along waving lines', () => {
  for (const [people, flows] of [[140, 45], [59, 17], [4, 2]] as const) {
    it(`lets nothing lie on anything else with ${people} people and ${flows} flows`, () => {
      const { regions, bottom } = garlandsIn(routesOf(sample(people, flows), null), room, size)
      for (const [i, a] of regions.entries()) {
        expect(regions.slice(i + 1).some(b => touch(a, b))).toBe(false)
        expect(a.x).toBeGreaterThanOrEqual(room.x - 0.01)
        expect(a.x + a.width).toBeLessThanOrEqual(room.x + room.width + 0.01)
        expect(a.y).toBeGreaterThanOrEqual(room.y - 0.01)
        expect(a.y + a.height).toBeLessThanOrEqual(bottom + 0.01)
      }
    })
  }

  it('goes on below with whoever finds no room on the line, and leaves nobody out', () => {
    const people = Array.from({ length: 60 }, (_, i) => keeper('writer-' + i))
    const { garlands } = garlandsIn(routesOf(scene(people, [flow('all', 0, people.map(k => [k.name, 3]))]), null), room, size)
    expect(garlands.length).toBeGreaterThan(1)
    expect(garlands.map(g => g.continued)).toEqual(garlands.map((_, i) => i > 0))
    expect(garlands.flatMap(g => g.places.map(place => place.stop.keeper?.name))).toEqual(people.map(k => k.name))
  })

  it('moves nobody when turns start and deliveries come', () => {
    const names = Array.from({ length: 9 }, (_, i) => 'writer-' + i)
    const at = (lines: ReturnType<typeof scene>) => garlandsIn(routesOf(lines, null), room, size).regions.map(({ x, y }) => ({ x, y }))
    const calm = scene(names.map(n => keeper(n)), [flow('a', 0, names.map(n => [n, 0]))])
    const busy = scene(names.map(n => working(n, 3)), [flow('a', 0, names.map(n => [n, 900]))])
    expect(at(busy)).toEqual(at(calm))
  })

  it('moves nobody while a long queue goes a little under its mark and back', () => {
    const names = Array.from({ length: 12 }, (_, i) => 'writer-' + i)
    const lines = (backlog: number) => routesOf(scene(names.map((n, i) => keeper(n, { backlog: i === 2 ? backlog : 1 })),
      [flow('a', 0, names.map(n => [n, 4]))]), null)
    const at = ({ regions }: ReturnType<typeof garlandsIn>) => regions.map(({ x, y }) => ({ x, y }))
    const long = garlandsIn(lines(20), room, size), shorter = garlandsIn(lines(19), room, size, long.garlands)
    expect(at(shorter)).toEqual(at(long))
    expect(at(garlandsIn(lines(20), room, size, shorter.garlands))).toEqual(at(long))
    const short = garlandsIn(lines(3), room, size)
    expect(at(garlandsIn(lines(3), room, size, shorter.garlands))).toEqual(at(short))
    expect(at(garlandsIn(lines(19), room, size, short.garlands))).toEqual(at(short))
  })

  it('measures ways by what could be read, also when no day is whole', () => {
    const flows = [flow('much', 0, [['a', 900], ['b', null]]), flow('little', 1, [['a', 9], ['b', null]])]
    expect(mostCarried(flows.map(f => ({ ...f, delivered: null })))).toBe(900)
    expect(mostCarried([])).toBe(1)
  })

  it('tells a way that carried something from one that did not, and from one nobody could read', () => {
    const line = flow('a', 0, [['some', 3], ['none', 0], ['unread', null]])
    const { garlands } = garlandsIn(routesOf(scene(['some', 'none', 'unread'].map(n => keeper(n)), [line]), null), room, size)
    const places = garlands.flatMap(g => g.places), [some, none, unread] = places
    if (!some || !none || !unread) throw new Error('a receiver has no place')
    expect([some, none, unread].map(place => trafficOf(line, [place]))).toEqual(['full', 'bare', 'broken'])
    expect(trafficOf(line, places)).toBe('full')
    expect(trafficOf(line, [none, unread])).toBe('broken')
    expect(trafficOf({ on: false }, [some])).toBe('broken')
  })

  it('leads each way from the source to the port a hand can take', () => {
    const { garlands } = garlandsIn(routesOf(sample(59, 17), null), room, size)
    for (const garland of garlands) for (const place of garland.places) {
      const way = trailTo(garland, place), end = alongTrail(way, 1)
      expect(alongTrail(way, 0)).toEqual(garland.heart)
      expect(end.x).toBeCloseTo(place.port.x + 12)
      expect(end.y).toBeCloseTo(place.port.y + 12)
    }
    const bent = [{ x: 0, y: 0 }, { x: 30, y: 0 }, { x: 30, y: 10 }]
    expect(alongTrail(bent, 0.5)).toEqual({ x: 20, y: 0 })
    expect(alongTrail(bent, 0.875)).toEqual({ x: 30, y: 5 })
  })
})
