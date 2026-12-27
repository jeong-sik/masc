import { describe, expect, it } from 'vitest'
import { outJack } from '../../../lib/patchbay-address'
import type { PatchbayCable } from '../../../patchbay/patchbay-model'
import { DESK, desk, DRAFT, FILED, flow, inbox, line } from './lane-desk.test-fixture'
import { eventLabel } from './event-name'
import { flowEvents } from './lane-events'

const REST = `${DESK}.out.night_shift`
const DONE = 'domain:tasks.out.task_done'
const brought = (deliveredCount: number, lastFiredAt: number): Partial<PatchbayCable> =>
  ({ lastFiredAt, recentDeliveries: [{ startsAt: 0, deliveredCount }] })

describe('the name of an event', () => {
  it('renders Add-on identifiers verbatim, including names shared with built-in ports', () => {
    expect(eventLabel(REST)).toBe('night_shift')
    expect(eventLabel(outJack(DESK, 'desk-fm-calendar'))).toBe('desk-fm-calendar')
    expect(eventLabel(outJack(DESK, 'action_completed:send_mail'))).toBe('send_mail 완료')
    expect(eventLabel(outJack(DESK, 'task_done'))).toBe('task_done')
    expect(eventLabel(DONE)).not.toBe('task_done')
    expect(eventLabel(outJack(DESK, '새 글-모음'))).toBe('새 글-모음')
    expect(eventLabel(outJack(DESK, '__'))).toBe('__')
  })
})

describe('the events that are offered', () => {
  const offered = (patches: Parameters<typeof desk>[0], start: 'flow' | 'sender') => {
    const { moves, optionIds } = desk(patches)
    moves.connect(start === 'flow' ? { kind: 'flow', id: 'a' } : { kind: 'sender', key: DESK }, 'kim')
    return { ids: optionIds(), options: moves.question.peek()?.options ?? [] }
  }

  it('uses saved output reports first and falls back to the offered ports for unsaved cables', () => {
    const current = flow('a', [
      line('one', DRAFT, inbox('lee'), { fromJackProduced: false }),
      line('two', FILED, inbox('lee'), { fromJackProduced: true }),
      line('three', REST, inbox('lee')),
    ])
    expect(flowEvents(current, [{ jack: DRAFT, produced: true }, { jack: FILED, produced: false }, { jack: REST, produced: false }])).toEqual([FILED])
  })

  it('begin with what delivered most, then with what delivered last', () => {
    const { ids } = offered([flow('a', [
      line('one', DRAFT, inbox('lee'), brought(0, 10)), line('two', FILED, inbox('lee'), brought(0, 20)), line('three', REST, inbox('lee'), brought(4, 5)),
    ])], 'flow')
    expect(ids).toEqual([REST, FILED, DRAFT])
  })

  it('begin with what a flow carries when they are asked of a sender', () => {
    expect(offered([flow('a', [line('one', FILED, inbox('lee'), brought(0, 0))])], 'sender').ids).toEqual([FILED, DRAFT])
  })

  it('does not rank a missing day as a measured zero with a later timestamp', () => {
    const { ids } = offered([flow('a', [
      line('one', DRAFT, inbox('lee'), { lastFiredAt: 40 }), line('two', FILED, inbox('lee'), brought(0, 10)),
    ])], 'flow')
    expect(ids).toEqual([FILED, DRAFT])
  })

  it('stand together by sender, and the sender of the likeliest is first', () => {
    const { ids, options } = offered([flow('a', [
      line('one', DRAFT, inbox('lee'), brought(3, 1)), line('two', DONE, inbox('lee'), brought(9, 1)), line('three', FILED, inbox('lee'), brought(20, 1)),
    ])], 'flow')
    expect(ids).toEqual([FILED, DRAFT, DONE])
    expect(new Set(options.map(({ group }) => group)).size).toBe(2)
    expect(options[0]?.group).toBe(options[1]?.group)
  })
})

describe('the events of a flow without a receiver', () => {
  it('come out behind the gate, the switch or the walk they go into', () => {
    const utility = (kind: 'GATE' | 'SWITCH') => ({ id: 'pass', kind, gate: 'approval_clear', branches: ['task=has_ref:task'], outJacks: [] })
    const into = (to: string, utilities: ReturnType<typeof utility>[] = []) => flowEvents(flow('a', [line('one', DRAFT, to)], { utilities }), [])
    expect(into('utility:pass.in.trigger', [utility('GATE')])).toEqual(['utility:pass.out.fire'])
    expect(into('utility:pass.in.trigger', [utility('SWITCH')])).toEqual(['utility:pass.out.branch:task'])
    expect(into('walk:read.in.run')).toEqual(['walk:read.out.answered'])
    expect(into('addon:shelf/one.in.refresh')).toEqual([DRAFT])
  })
})
