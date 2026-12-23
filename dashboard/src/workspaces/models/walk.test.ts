import { describe, expect, it } from 'vitest'
import { makeCall, makeKeeper, makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { answersIn, isAwaited, type ModelCall, type ModelStanding } from './model-types'
import { outlookOfTurn, type Place } from './walk'

const ready: ModelStanding = { state: 'VERIFIED', cause: null, until: null }
const failed: ModelStanding = { state: 'BLOCKED', cause: 'CONNECTION', until: null }
const step = (model: string, ...calls: readonly ModelCall[]) => makeStep('codex', model, { calls })

describe('a turn that has come to the spare order', () => {
  const next = { order: 'spare', step: 1, account: 'b' }
  const spare = makeOrder('spare', [step('small', makeCall('a', ready)), step('large', makeCall('b', ready))], { answersNow: { step: 0, account: 'a' } })
  const spilled = makeSettings({
    spareOrder: 'spare', orders: [makeOrder('main', [], { answersNow: null }), spare], keepers: [makeKeeper('planner', 'main', { next })],
  })

  it('makes it an order that somebody waits for, as its own still is', () => {
    expect(['main', 'spare', 'other'].map((order) => isAwaited(spilled, order))).toEqual([true, true, false])
  })

  it('is answered where the turn comes to, which is past the steps that are too narrow for it', () => {
    expect(answersIn(spilled, spare)?.step).toBe(1)
    const own = makeKeeper('night-shift', 'spare', { next: { order: 'spare', step: 0, account: 'a' } })
    expect(answersIn({ ...spilled, keepers: [...spilled.keepers, own] }, spare)?.step).toBe(0)
  })
})

it('promises an answer only where an account that is known to be ready is called', () => {
  const newer = { ...ready, state: 'a state of a later server' as ModelStanding['state'] }
  const settings = makeSettings({
    orders: [makeOrder('main', [
      step('sol', makeCall('a', failed)), step('opus', makeCall('b', failed)), step('glm', makeCall('c', ready)), step('flash', makeCall('d', newer)),
    ])],
  })
  const at = (index: number, account: string): Place => ({ order: 'main', step: index, account })
  const outlook = (next: Place, ...nextAfter: readonly Place[]) => outlookOfTurn(settings, makeKeeper('planner', 'main', { next, nextAfter }))
  expect(outlook(at(0, 'a'), at(1, 'b'))).toBe('retried')
  expect(outlook(at(0, 'a'), at(1, 'b'), at(2, 'c'))).toBe('answers')
  expect(outlook(at(3, 'd'), at(0, 'a'))).toBe('unknown')
  expect(outlook(at(0, 'a'), at(3, 'd'))).toBe('unknown')
  const outside = (next: Place | null) => outlookOfTurn(settings, makeKeeper('planner', 'main', { next, outsideOrders: true }))
  expect([outside(at(2, 'c')), outside(at(0, 'a')), outside(null)]).toEqual(['answers', 'outside', 'outside'])
})
