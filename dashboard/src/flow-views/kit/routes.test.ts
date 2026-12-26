import { describe, expect, it } from 'vitest'
import { routesOf } from './routes'
import { flow, keeper, scene, working } from './scenes.test-fixture'

describe('the real ends of a flow', () => {
  it('retains both addresses at a transfer but assigns the Keeper only one waiting count', () => {
    const a = flow('a', 0, [['one', 7]]), b = flow('b', 0, [['one', 3]])
    const before = routesOf(scene([working('one', 19)], [a, b]), null)
    const moved = routesOf(scene([keeper('one')], [{ ...b, delivered: 51 }, a]), before)
    expect(moved.lines[0]?.stops[0]?.keeper?.name).toBe('one')
    expect(moved.lines[1]?.stops[0]?.transfer).toBe(moved.lines[0]?.number)
    expect(moved.lines[1]?.stops[0]?.keeper).toBeNull()
    expect(moved.lines.map(line => line.flow.id)).toEqual(['a', 'b'])
    expect(moved.lines[1]?.flow.delivered).toBe(51)
    expect(routesOf(scene([keeper('one')], [b]), moved).lines[0]?.stops[0]?.keeper?.name).toBe('one')
  })

  it('leaves group deliveries on the group even when only one person belongs to it', () => {
    const base = flow('g', 4, [['team', 17]])
    const f = { ...base, receivers: base.receivers.map(r => ({ ...r, end: {
      key: 'group:team', kind: 'group' as const, title: 'Team', keepers: ['ada'],
    } })) }
    const graph = routesOf(scene([keeper('ada', { backlog: null })], [f]), null)
    const stop = graph.lines[0]?.stops[0]
    expect(stop?.keeper).toBeNull()
    expect(stop?.receiver.end.key).toBe('group:team')
    expect(stop?.receiver.delivered).toBe(17)
    expect(graph.others[0]?.backlog).toBeNull()
    expect(graph.incoming.get('ada')?.has(1)).toBe(true)
  })
})
