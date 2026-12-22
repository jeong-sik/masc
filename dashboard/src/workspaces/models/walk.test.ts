import { describe, expect, it } from 'vitest'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import type { ModelCall, ModelKeeper, ModelOrder, ModelStanding } from './model-types'
import { firstReady, mayNotAnswer, walkOf } from './walk'

const ready: ModelStanding = { state: 'VERIFIED', cause: null, until: null }
const failed: ModelStanding = { state: 'BLOCKED', cause: 'CONNECTION', until: null }
const spent: ModelStanding = { state: 'BLOCKED_ACCOUNT', cause: 'WINDOW', until: null }
const on = (account: string, standing: ModelStanding): ModelCall => ({ account, enabled: true, standing })
const step = (model: string, ...calls: readonly ModelCall[]) => makeStep('codex', model, { calls })

const keeper: ModelKeeper = {
  name: 'planner', order: 'main', followsDefault: true, next: { order: 'main', step: 0, account: 'a' }, resumesAt: null, skipped: [], lastAnswered: null,
}
const settings = (main: ModelOrder, spare: ModelOrder) => makeSettings({ spareOrder: 'spare', orders: [main, spare], keepers: [keeper] })

describe('the next turn of a Keeper', () => {
  it('may go unanswered when nobody it goes on to is ready', () => {
    const spare = makeOrder('spare', [step('large', on('b', failed))])
    expect(mayNotAnswer(settings(makeOrder('main', [step('sol', on('a', failed))]), spare), keeper)).toBe(true)
    // An allowance that is refused without a date is called in its turn, before one that is ready.
    expect(mayNotAnswer(settings(makeOrder('main', [step('sol', on('a', spent)), step('opus', on('b', ready))]), spare), keeper)).toBe(false)
  })

  it('does not go on to a spare step that takes less context, nor call anybody for the same model again', () => {
    const main = (spareUnreached: readonly number[]) => makeOrder('main', [step('sol', on('a', ready))], { spareUnreached })
    const spare = makeOrder('spare', [step('sol', on('a', ready)), step('small', on('b', ready))])
    const afterItsOwn = (unreached: readonly number[]) => firstReady(walkOf(settings(main(unreached), spare), keeper).slice(1))?.index
    expect(afterItsOwn([])).toBe(1)
    expect(afterItsOwn([1])).toBeUndefined()
  })
})
