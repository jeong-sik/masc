import { describe, expect, it } from 'vitest'
import { canvasGround } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { MUCH_BACKLOG } from '../scene'
import { piecesOf } from './pieces'
import { quiltOf } from './plan'

describe('the quilt', () => {
  for (const [width, height, people, spools] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2],
    [1040, 504, 90, 0], [1304, 730, 0, 0]] as const) {
    it(`opens each patch, spool and question at ${width} by ${height} with ${people} people`, () => {
      const facts = sample(people, spools), view = { width, height }
      checkTargets(facts, view, quiltOf(facts, view))
    })
  }

  it('keeps the same recipients as a queue grows and then becomes unreadable', () => {
    const view = { width: 1040, height: 504 }
    const line = flow('dispatch', 1, [['quiet', 99], ['loud', 1]])
    const render = (backlog: number | null, held: ReturnType<typeof quiltOf> | null = null) => {
      const facts = scene([keeper('quiet', { backlog }), working('loud')], [line])
      const quilt = quiltOf(facts, view, held)
      checkTargets(facts, view, quilt)
      expect(quilt.terminals?.map(t => t.end)).toEqual(line.receivers.map(r => r.end.key))
      return quilt
    }
    const room = (quilt: ReturnType<typeof quiltOf>) => quilt.vines[0]?.places.find(p => p.stop.keeper?.name === 'quiet')?.width ?? 0
    const empty = render(0)
    const busy = render(MUCH_BACKLOG, empty)
    const unread = render(null, busy)
    expect(room(busy)).toBeGreaterThan(room(empty))
    expect(room(unread)).toBe(room(empty))
  })

  it('carries the actual thread into every continuation, including read-only recipients', () => {
    const people = Array.from({ length: 53 }, (_, i) => working('weaver-' + i, i % 2 === 0 ? 80 : 2))
    const line = flow('large', 1, people.map(k => [k.name, 10]))
    const other = { ...flow('private', 0, [['weaver-0', null]]), owner: 'other' as const, canChange: false }
    const facts = scene([...people, keeper('spare')], [line, other])
    const view = { width: 1040, height: 504 }
    const quilt = quiltOf(facts, view)
    checkTargets(facts, view, quilt)
    expect(quilt.vines.filter(vine => vine.continued).length).toBeGreaterThan(1)
    expect(quilt.hem.map(r => r.keeper.name)).toEqual(['spare'])
    for (const { y, source, route, places } of quilt.vines) {
      // Some hoops stand higher than their bobbin.
      const hand = canvasGround(quilt, view, () => y)
      expect(hand.gripAt(source.x + 10, source.y - y + 40)).toEqual(route.flow.canChange ? { kind: 'flow', id: line.id } : null)
      for (const { port, stop } of places) {
        expect(hand.gripAt(port.x + 12, port.y - y + 12)).toEqual(route.flow.canChange
          ? { kind: 'end', flow: line.id, end: stop.receiver.end.key } : null)
      }
    }
  })

  it('covers the whole cloth with pieces and lays nothing on the bright ones', () => {
    const cloth = { x: 0, y: 80, width: 1000, height: 1400 }
    const things = [{ x: 40, y: 120, width: 210, height: 220 }, { x: 600, y: 300, width: 160, height: 150 }, { x: 300, y: 900, width: 400, height: 146 }]
    const pieces = piecesOf(cloth, things)
    const inside = (points: readonly { x: number; y: number }[], x: number, y: number) => {
      const sides = points.map((a, i) => {
        const b = points[(i + 1) % points.length] ?? a
        return Math.sign((b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x))
      })
      return !(sides.includes(1) && sides.includes(-1))
    }
    expect(pieces.some(piece => piece.open)).toBe(true)
    for (let x = 7; x < 1000; x += 31) for (let y = 87; y < 1480; y += 29) {
      const under = pieces.filter(piece => inside(piece.points, x, y))
      expect(under.length).toBeGreaterThan(0)
      const taken = things.some(t => x > t.x && x < t.x + t.width && y > t.y && y < t.y + t.height)
      if (taken) expect(under.every(piece => !piece.open)).toBe(true)
    }
  })
})
