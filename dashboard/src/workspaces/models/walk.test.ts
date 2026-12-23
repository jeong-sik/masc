import { describe, expect, it } from 'vitest'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { answersIn, isAwaited, type ModelCall, type ModelKeeper, type ModelOrder, type ModelStanding } from './model-types'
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

describe('a turn that has come to the spare order', () => {
  const next = { order: 'spare', step: 1, account: 'b' }
  const spare = makeOrder('spare', [step('small', on('a', ready)), step('large', on('b', ready))], { answersNow: { step: 0, account: 'a' } })
  const spilled = makeSettings({ spareOrder: 'spare', orders: [makeOrder('main', [], { answersNow: null }), spare], keepers: [{ ...keeper, next }] })

  it('makes it an order that somebody waits for, as its own still is', () => {
    expect(['main', 'spare', 'other'].map((order) => isAwaited(spilled, order))).toEqual([true, true, false])
  })

  it('is answered where the turn comes to, which is past the steps that are too narrow for it', () => {
    expect(answersIn(spilled, spare)?.step).toBe(1)
    const own: ModelKeeper = { ...keeper, name: 'night-shift', order: 'spare', next: { order: 'spare', step: 0, account: 'a' } }
    expect(answersIn({ ...spilled, keepers: [...spilled.keepers, own] }, spare)?.step).toBe(0)
  })
})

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
