import { describe, expect, it } from 'vitest'
import { canvasGround } from '../kit/canvas'
import { flow, keeper, sample, scene, working } from '../kit/scenes.test-fixture'
import { checkTargets } from '../kit/targets.test-fixture'
import { MUCH_BACKLOG } from '../scene'
import { quiltOf } from './plan'

describe('the quilt', () => {
  for (const [width, height, people, spools] of [[1040, 504, 140, 45], [1600, 900, 59, 17], [1304, 730, 4, 2],
    [1040, 504, 90, 0], [1304, 730, 0, 0]] as const) {
    it(`opens each patch, spool and question at ${width} by ${height} with ${people} people`, () => {
      const facts = sample(people, spools), view = { width, height }
      checkTargets(facts, view, quiltOf(facts, view))
    })
  }

  it('opens the same recipients as a queue grows and then becomes unreadable', () => {
    const view = { width: 1040, height: 504 }
    const line = flow('dispatch', 1, [['quiet', 99], ['loud', 1]])
    const render = (backlog: number | null, held: ReturnType<typeof quiltOf> | null = null) => {
      const facts = scene([keeper('quiet', { backlog }), working('loud')], [line])
      const quilt = quiltOf(facts, view, held)
      checkTargets(facts, view, quilt)
      expect(quilt.terminals?.map(t => t.end)).toEqual(line.receivers.map(r => r.end.key))
      return quilt
    }
    const columns = (quilt: ReturnType<typeof quiltOf>) => new Set(quilt.panels.flatMap(p => p.cards.map(card => card.x))).size
    const empty = render(0)
    const busy = render(MUCH_BACKLOG, empty)
    const unread = render(null, busy)
    expect(columns(empty)).toBe(1)
    expect(columns(busy)).toBe(2)
    expect(columns(unread)).toBe(1)
  })

  it('carries the actual thread into every continuation, including read-only recipients', () => {
    const people = Array.from({ length: 53 }, (_, i) => working('weaver-' + i, i % 2 === 0 ? 80 : 2))
    const line = flow('large', 1, people.map(k => [k.name, 10]))
    const other = { ...flow('private', 0, [['weaver-0', null]]), owner: 'other' as const, canChange: false }
    const facts = scene([...people, keeper('spare')], [line, other])
    const view = { width: 1040, height: 504 }
    const quilt = quiltOf(facts, view)
    checkTargets(facts, view, quilt)
    expect(quilt.panels.filter(panel => panel.continued).length).toBeGreaterThan(1)
    expect(quilt.hem.map(r => r.keeper.name)).toEqual(['spare'])
    for (const panel of quilt.panels) {
      const hand = canvasGround(quilt, view, () => panel.y)
      expect(hand.gripAt(panel.source.x + 10, 40)).toEqual(panel.route.flow.canChange ? { kind: 'flow', id: line.id } : null)
      for (const { port, stop } of panel.cards) {
        expect(hand.gripAt(port.x + 12, port.y + 12 - panel.y)).toEqual(panel.route.flow.canChange
          ? { kind: 'end', flow: line.id, end: stop.receiver.end.key } : null)
      }
    }
  })
})
