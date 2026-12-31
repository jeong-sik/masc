import { describe, expect, it } from 'vitest'
import type { FlowScene } from '../scene'
import { flow, keeper, NOW, scene, working } from '../kit/scenes.test-fixture'
import { floorOf, hallOf, type Held } from './hall'

const SIZE = { width: 1670, height: 950 }
const names = (count: number, from = 0) => Array.from({ length: count }, (_, i) => `k${String(from + i).padStart(3, '0')}`)
const hall = (at: FlowScene, held: Held | null = null, unix = NOW) => hallOf(at, SIZE, unix, held, text => [...text].length * 7)
const placeOf = (held: Held, name: string) => held.hall.seats[held.at.indexOf(name)]?.place

/** Three work, forty rest, and one flow feeds a few of both. */
const people = [...names(3).map((n) => working(n, 4)), ...names(40, 3).map((n) => keeper(n))]
const flows = [flow('big', 1, [['k000', 90], ['k005', 40], ['k006', 30]]), flow('small', 2, [['k001', 9]])]

describe('hallOf', () => {
  it('gives two equally long names room according to their rendered widths', () => {
    const sleepers = ['iiiiii', 'WWWWWW']
    const facts = scene([...names(25).map(name => working(name)), ...sleepers.map(name => keeper(name))], [])
    const layout = hallOf(facts, SIZE, NOW, null, text =>
      [...text].reduce((sum, letter) => sum + (letter === 'W' ? 14 : 4), 0))
    const [narrow, wide] = sleepers.map(name => layout.hall.crypt?.seats.find(s => s.sleeper === name))
    if (!narrow || !wide) throw new Error('expected both names in the lower row')
    expect(wide.w).toBeGreaterThan(narrow.w)
  })

  it('keeps wax narrower than the busiest moon on a day read in part', () => {
    const { vault } = hall(scene(people, flows.map(f => ({ ...f, delivered: null })))).hall
    const widths = [...vault.channels, ...vault.seats].map(({ w }) => w)
    expect(widths.length).toBeGreaterThan(0)
    expect(Math.max(...widths)).toBeLessThan(2 * vault.r)
  })

  it('gives everybody one seat, however many come', () => {
    for (const count of [1, 14, 60, 200]) {
      const held = hall(scene([...names(count).map((n, i) => i % 3 === 0 ? working(n, i) : keeper(n))], flows)), seated = held.at.filter((n) => n !== null)
      expect([...seated].sort()).toEqual(names(count))
    }
  })

  it('keeps the seats of all others when a turn ends or starts', () => {
    const first = hall(scene(people, flows)), ended = people.map((k) => k.name === 'k000' ? keeper('k000') : k)
    const after = hall(scene(ended, flows), first, NOW + 1)
    expect(after.at).toEqual(first.at)
    const woken = ended.map((k) => k.name === 'k020' ? working('k020', 1) : k), then = hall(scene(woken, flows), after, NOW + 2)
    expect(placeOf(then, 'k020')).toBe('floor')
    const others = (held: Held) => held.at.map((n) => n === 'k020' ? null : n)
    expect(others(then).filter((n, i) => n !== others(after)[i])).toEqual([])
  })

  it('lets those burn where they sleep who find no room on the floor', () => {
    const first = hall(scene(people, flows)), all = people.map((k) => working(k.name, 1)), after = hall(scene(all, flows), first, NOW + 1)
    expect([...after.at].filter((n) => n !== null).sort()).toEqual([...first.at].filter((n) => n !== null).sort())
    expect(new Set(after.at.filter((n) => n !== null)).size).toBe(people.length)
  })

  it('has room for a newcomer and frees the seat of one who left', () => {
    const first = hall(scene(people, flows)), without = people.filter((k) => k.name !== 'k030')
    const after = hall(scene([...without, keeper('zz')], flows), first, NOW + 1)
    expect(after.at).toContain('zz')
    expect(after.at).not.toContain('k030')
  })

  it('moves none of those on the floor when a flow comes or a question is answered', () => {
    const asked = { asks: [{ id: 'a', keeper: 'k001', askedAt: null, text: '?', questionCount: 1, canAnswer: true }] }
    const first = hall(scene(people, flows, asked)), onFloor = (held: Held) => held.at.slice(0, held.hall.floor)
    const more = hall(scene(people, [...flows, flow('new', 3, [['k002', 5]])], asked), first, NOW + 1)
    expect(onFloor(more)).toEqual(onFloor(first))
    const answered = hall(scene(people, flows), first, NOW + 1)
    expect(answered.at).toEqual(first.at)
    expect(answered.hall.lines.band).toBeLessThan(first.hall.lines.band)
  })

  it('moves nobody when a flow without a delivery today comes or goes', () => {
    const quiet = (id: string) => flow(id, 5, [['k012', 0]]), busy = [...flows, flow('third', 3, [['k002', 20], ['k007', 12]]), flow('fourth', 4, [['k008', 30]])], first = hall(scene(people, [...busy, quiet('old')]))
    const more = hall(scene(people, [...busy, quiet('old'), quiet('new')]), first, NOW + 1)
    expect(more.hall.crypt?.moons.map((m) => m.flow).sort()).toEqual(['new', 'old'])
    expect(more.at).toEqual(first.at)
    expect(more.hall.seats).toEqual(first.hall.seats)
    const fewer = hall(scene(people, [...busy, quiet('new')]), more, NOW + 2)
    expect(fewer.hall.crypt?.moons.map((m) => m.flow)).toEqual(['new'])
    expect(fewer.at).toEqual(first.at)
    const without = hall(scene(people, [...busy.filter((f) => f.id !== 'fourth'), quiet('old')]), first, NOW + 1)
    expect(without.hall.vault.moons.map((m) => m.flow)).not.toContain('fourth')
    expect(without.at).toEqual(first.at)
  })

  it('stands those whom wax reaches nearer to it than anybody else', () => {
    const crowd = names(18).map((n) => working(n, 1)), fed = [flow('big', 1, [['k017', 90], ['zz', 40]]), flow('small', 2, [['k003', 30]])]
    const held = hall(scene([...crowd, keeper('zz')], fed)), seats = floorOf(held.hall, held.wide, held.at)
    for (const { keeper: name, x } of held.hall.vault.channels) {
      const own = Math.abs((seats[held.at.indexOf(name)]?.x ?? Infinity) - x)
      expect(seats.filter((seat) => Math.abs(seat.x - x) < own)).toHaveLength(0)
    }
    expect(held.hall.vault.channels.length).toBe(2)
  })

  it('hangs no two moons over each other', () => {
    const many = Array.from({ length: 45 }, (_, i) => flow(`f${i}`, i % 16, [[`k${String(i % 40).padStart(3, '0')}`, 3000 / (i + 1)]])), { vault } = hall(scene(people, many)).hall
    const xs = vault.moons.map((m) => m.x).sort((a, b) => a - b)
    expect(xs.length).toBeGreaterThan(1)
    for (const [i, x] of xs.entries()) if (i > 0) expect(x - (xs[i - 1] ?? 0)).toBeGreaterThan(30)
  })
})
