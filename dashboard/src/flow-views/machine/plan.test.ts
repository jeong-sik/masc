import { describe, expect, it } from 'vitest'

import { branchKey, MUCH_BACKLOG, type FlowScene, type SceneEnd } from '../scene'
import { NOW, end, flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { FIGURE_ROW, freshLines, NO_LINES, plugRow, TAG_FONT } from './cables'
import { reachedBy } from './display'
import { boxOf, groundOf, planOf, type Held } from './plan'
import type { Rect } from './type'

const SIZES = [{ width: 1670, height: 950 }, { width: 1712, height: 820 }, { width: 1304, height: 730 }] as const
const measure = (text: string, font: string): number => text.length * Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 14) * 0.5

const plan = (facts: FlowScene, size: { readonly width: number; readonly height: number } = SIZES[0], before: Held | null = null, unix = NOW) => planOf(facts, size, unix, before, false, new Set(), measure)

/** So many work, a third of them with a very full queue, others only receive, and the rest do nothing. */
function crowd(working_: number, fed: number, idle: number, flows: number): FlowScene {
  const at = Array.from({ length: working_ }, (_, i) => working(`works-${i}`, i % 3 === 0 ? MUCH_BACKLOG + i : i % 5))
  const gets = Array.from({ length: fed }, (_, i) => keeper(`gets-${i}`)), rests = Array.from({ length: idle }, (_, i) => keeper(`rests-${i}`))
  const names = [...at, ...gets].map((k) => k.name)
  return scene([...at, ...gets, ...rests], Array.from({ length: flows }, (_, i) => flow(`f${i}`, i, names.filter((_n, j) => j % flows === i).map((name, j) => [name, 400 - i * 9 - j]))))
}

const pressed = (made: ReturnType<typeof plan>['plan'], facts: FlowScene) => groundOf(made, facts, { work: [], rest: [], ended: new Map(), day: false })
const apart = (a: Rect, b: Rect): boolean => a.x + a.w <= b.x + 0.01 || b.x + b.w <= a.x + 0.01 || a.y + a.h <= b.y + 0.01 || b.y + b.h <= a.y + 0.01
const inside = (a: Rect, b: Rect): boolean => a.x >= b.x - 0.01 && a.y >= b.y - 0.01 && a.x + a.w <= b.x + b.w + 0.01 && a.y + a.h <= b.y + b.h + 0.01

describe('the places of the machine', () => {
  it('hits the visible end of a measured tag and drops the tag when its font cannot fit', () => {
    const facts = scene([working('ada')], [flow('news', 0, [['ada', 42]])])
    const draw = (width: number) => planOf(facts, SIZES[0], NOW, null, false, new Set(),
      (text, font) => font === TAG_FONT ? width : measure(text, font)).plan
    const board = draw(70)
    const tag = board.cables.trunks[0]?.leads[0]?.tag
    if (!tag) throw new Error('delivery tag missing')
    const ground = pressed(board, facts)
    expect(ground.gripAt(tag.x + tag.w - 1, tag.y + tag.h / 2)).toEqual({
      kind: 'end', flow: 'news', end: end('ada').key,
    })
    expect(ground.gripAt(tag.x + tag.w + 1, tag.y + tag.h / 2)).toBeNull()
    const resized = draw(SIZES[0].width)
    expect(resized.cables.trunks[0]?.leads[0]?.tag).toBeNull()
    expect(pressed(resized, facts).gripAt(tag.x + tag.w - 1, tag.y + tag.h / 2)).toBeNull()
  })

  it('keeps each flow and its own switch usable when the large meters no longer fit', () => {
    const facts = sample(140, 45), first = plan(facts)
    const { plan: made } = plan(facts, { width: 1040, height: 504 }, first.held)
    const hit = pressed(made, facts)
    const leads = made.cables.trunks.flatMap(t => t.leads)
    let multiple = false
    for (const key of made.board.cells) {
      if (key.keeper === null) continue
      expect(key.h).toBeGreaterThanOrEqual(24)
      expect(hit.keeperAt(key.x + key.w / 2, key.y + key.h / 2)).toBe(key.keeper)
      expect(hit.keeperAt(key.x + key.w / 2, key.y + 0.1)).toBe(key.keeper)
      expect(hit.keeperAt(key.x + key.w / 2, key.y + key.h - 0.1)).toBe(key.keeper)
      const plugs = leads.filter(l => l.keeper === key.keeper)
      if (plugs.length > 1) multiple = true
      for (const plug of plugs) {
        expect(plug.y + plug.r).toBeLessThanOrEqual(key.y + plugRow(key.h))
        expect(key.h - plugRow(key.h)).toBeGreaterThanOrEqual(FIGURE_ROW)
      }
    }
    expect(multiple).toBe(true)
    for (const f of facts.flows ?? []) {
      const module = made.rack.modules.find(m => m.flow.id === f.id)
      if (module === undefined) throw new Error('flow missing from rack')
      const { x, y, w, h, lever } = module
      expect(inside(module, made.rack)).toBe(true)
      expect(h).toBeGreaterThanOrEqual(24)
      expect(hit.thingAt(x + w / 2, y + h / 2)).toEqual({ kind: 'flow', id: f.id })
      expect(hit.switchAt?.(x + w / 2, y + h / 2)).toBeNull()
      expect(hit.switchAt?.(lever.x + lever.w / 2, lever.y + lever.h / 2)).toEqual(f.canChange ? { id: f.id, on: !f.on } : null)
    }
  })

  for (const size of SIZES) {
    for (const [working_, fed, idle, flows] of [[0, 0, 0, 0], [1, 0, 0, 0], [16, 22, 21, 16], [32, 40, 68, 46], [59, 0, 0, 16], [140, 0, 0, 3], [4, 30, 0, 160]] as const) {
      it(`gives ${working_} at work, ${fed} who received, ${idle} at rest and ${flows} flows one place each at ${size.width}x${size.height}`, () => {
        const facts = crowd(working_, fed, idle, flows), { plan: made } = plan(facts, size)
        const cells: readonly Rect[] = [...made.board.cells, ...made.board.studs]
        cells.forEach((a, i) => {
          expect(inside(a, made.boardBody)).toBe(true)
          expect(cells.slice(i + 1).every((b) => apart(a, b))).toBe(true)
        })
        const seated = [...made.board.cells.flatMap((c) => c.keeper ?? []), ...made.board.studs.map((s) => s.keeper)]
        expect(seated.sort()).toEqual(facts.keepers.map((k) => k.name).sort())
        made.rack.modules.forEach((a, i) => {
          expect(inside(a, made.rack)).toBe(true)
          expect(made.rack.modules.slice(i + 1).every((b) => apart(a, b))).toBe(true)
        })
        expect(made.rack.modules.map((m) => m.flow.id).sort()).toEqual((facts.flows ?? []).map((f) => f.id).sort())
      })
    }
  }

  it('lays the clock on no module and no key, however narrow the desk is', () => {
    const facts = crowd(16, 22, 21, 16), widths = Array.from({ length: 35 }, (_, i) => 1040 + i * 20)
    const clocks = widths.flatMap((width) => {
      const { clock, board, rack } = plan(facts, { width, height: 760 }).plan
      if (clock === null) return []
      const box: Rect = { x: clock.x - clock.size / 2, y: clock.y - clock.size / 2, w: clock.size, h: clock.size }
      return [[...board.cells, ...rack.modules].every((r) => apart(r, box))]
    })
    expect(clocks).toContain(true)
    expect(clocks).not.toContain(false)
  })

  it('moves nobody when a turn starts and another ends', () => {
    const facts = crowd(12, 10, 10, 8), first = plan(facts)
    const next = { ...facts, keepers: facts.keepers.map((k) => k.name === 'works-1' ? keeper(k.name) : k.name === 'gets-3' ? working(k.name, 2) : k) }
    expect(plan(next, SIZES[0], first.held, NOW + 5).plan.board.cells).toEqual(first.plan.board.cells)
  })

  it('gives who starts without a key a free one, and leaves the others where they are', () => {
    const facts = crowd(6, 6, 20, 4), first = plan(facts)
    const next = { ...facts, keepers: facts.keepers.map((k) => k.name === 'rests-4' ? working(k.name) : k) }
    const cells = plan(next, SIZES[0], first.held, NOW + 5).plan.board.cells
    expect(cells.some((c) => c.keeper === 'rests-4')).toBe(true)
    first.plan.board.cells.forEach((c, i) => { if (c.keeper !== null) expect(cells[i]).toEqual(c) })
  })

  it('leaves whose turn ended on its key, until many at work have none', () => {
    const facts = crowd(20, 0, 90, 1), first = plan(facts), seats = (made: ReturnType<typeof plan>) => made.plan.board.cells.map((c) => c.keeper)
    const idle = { ...facts, keepers: facts.keepers.map((k) => keeper(k.name)) }, rested = plan(idle, SIZES[0], first.held, NOW + 300)
    expect(seats(rested)).toEqual(seats(first))
    const shelf = rested.plan.board.studs.slice(0, seats(rested).filter((name) => name === null).length + 5).map((s) => s.keeper)
    const busy = plan({ ...idle, keepers: idle.keepers.map((k) => shelf.includes(k.name) ? working(k.name) : k) }, SIZES[0], rested.held, NOW + 305)
    expect(shelf.filter((name) => !seats(busy).includes(name))).toEqual([])
  })

  it('hangs the same amount on cables of the same thickness, whichever channel they run in', () => {
    for (const size of SIZES) {
      const names = Array.from({ length: 40 }, (_, i) => `works-${i}`)
      const facts = scene(names.map((name) => working(name)), Array.from({ length: 12 }, (_, i) => flow(`f${i}`, i, [[names[i * 3] ?? '', 200], [names[i * 3 + 1] ?? '', 200], [names[i * 3 + 2] ?? '', 40]])))
      const leads = plan(facts, size).plan.cables.trunks.flatMap((t) => t.leads), widths = (n: number) => new Set(leads.filter((l) => l.n === n).map((l) => l.w))
      expect(widths(200).size).toBe(1)
      expect(widths(40).size).toBe(1)
      expect(Math.max(...widths(40))).toBeLessThan(Math.max(...widths(200)))
    }
  })

  it('gives a hand nothing to pull or to switch on a flow it may not change', () => {
    const made = (canChange: boolean) => {
      const facts = scene([working('one'), working('two')], [{ ...flow('f', 0, [['one', 9]]), canChange }]), { plan: all } = plan(facts)
      const ground = pressed(all, facts), [module] = all.rack.modules, [plug] = all.cables.trunks[0]?.leads ?? []
      if (module === undefined || plug === undefined) throw new Error('no flow')
      const { lever, x, y } = module
      return [ground.gripAt(x + 4, y + 4)?.kind, ground.gripAt(plug.x, plug.y)?.kind, ground.switchAt?.(lever.x + 2, lever.y + 2) != null]
    }
    expect(made(true)).toEqual(['flow', 'end', true])
    expect(made(false)).toEqual([undefined, undefined, false])
  })
})

describe('the questions on the paper', () => {
  it.each([1, 2, 4, 5, 9, 30])('can all be pressed when there are %i, however short the paper is', (count) => {
    const asks = Array.from({ length: count }, (_, i) => ({ id: `a${i}`, keeper: 'works-0', askedAt: NOW - i * 90, text: 'Which of the two shall it be, the first or the second?', questionCount: 1, canAnswer: true }))
    const facts = { ...crowd(8, 4, 4, 4), asks }
    for (let width = 1040; width <= 1920; width += 40) {
      const { plan: made } = plan(facts, { width, height: 760 }), { thingAt } = pressed(made, facts)
      for (const { id } of asks) {
        const box = boxOf(made, { kind: 'ask', id })
        if (box === null) throw new Error(`${id} has no place at ${width}`)
        expect(thingAt(box.x + box.width / 2, box.y + box.height / 2), `${id} at ${width}`).toEqual({ kind: 'ask', id })
      }
    }
  })
})

describe('the ends of a flow on the display', () => {
  const to = (...ends: readonly SceneEnd[]) => reachedBy({ ...flow('f', 0, []), receivers: ends.map((end) => ({ end, day: null, delivered: 40, lastAt: null, waiting: null, lost: null })) })
  const addon: SceneEnd = { key: 'addon:studio', kind: 'other', title: 'Studio', keepers: [] }

  it('are named where no Keeper stands', () => {
    const studio = { title: 'Studio', gone: false }
    expect(to(addon)).toEqual({ keepers: [], others: [studio] })
    expect(to(end('one'), addon)).toEqual({ keepers: ['one'], others: [studio] })
  })

  it('say of a Keeper that is gone that it is not in the list any more', () => {
    expect(to(end('two', []))).toEqual({ keepers: [], others: [{ title: 'two', gone: true }] })
  })
})

describe('a line that is new', () => {
  const two = [flow('f', 0, [['one', 9]]), flow('g', 1, [['two', 9]])]

  it('is not one that was there when the flows were first read, however late that was', () => {
    expect([...freshLines(freshLines(NO_LINES, null), two).fresh]).toEqual([])
  })

  it('keeps the address when a member is reached both personally and through a group', () => {
    const personal = flow('a|b', 0, [['c', 1]])
    const team: SceneEnd = { kind: 'group', key: 'group:team', title: 'c', keepers: ['c'] }
    const added = { ...personal, receivers: [...personal.receivers, ...personal.receivers.map(r => ({ ...r, end: team }))] }
    const before = freshLines(NO_LINES, [personal])
    const sameText = flow('a', 0, [['b|c', 1]])
    const updated = freshLines(before, [added, sameText])
    expect(updated.fresh).toEqual(new Set([branchKey('a|b', team.key, 'c'), branchKey('a', end('b|c').key, 'b|c')]))
    expect(freshLines(updated, [personal]).fresh.size).toBe(0)
  })

  it('is one that came later, also over a time in which the flows could not be read', () => {
    const later = freshLines(freshLines(freshLines(NO_LINES, two), null), [...two, flow('h', 2, [['one', 0]])])
    expect([...later.fresh]).toEqual([branchKey('h', end('one').key, 'one')])
  })
})
