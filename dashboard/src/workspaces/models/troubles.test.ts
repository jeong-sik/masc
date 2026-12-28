import { expect, it } from 'vitest'
import { makeJob, makeKeeper, makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import type { ModelCall, ModelSettings } from './model-types'
import { allCanAnswer, troublesOf } from './troubles'

type State = NonNullable<ModelCall['standing']>['state']

/** One Keeper whose next turn calls one account in this state. */
function calling(state: State, over: Partial<ModelSettings> = {}): ModelSettings {
  const luna = makeStep('codex', 'luna', { calls: [{ account: 'a', enabled: true, standing: { state, cause: null, until: null } }] })
  return makeSettings({
    orders: [makeOrder('main', [luna])],
    keepers: [makeKeeper('planner', 'main', { next: { order: 'main', step: 0, account: 'a' } })],
    ...over,
  })
}

const aboutsOf = (settings: ModelSettings) => troublesOf(settings).map(({ about, tone }) => `${about} ${tone}`)

it('finds nothing wrong with an account nobody has called yet', () => {
  expect(troublesOf(calling('UNVERIFIED'))).toEqual([])
  expect(allCanAnswer(calling('UNVERIFIED'))).toBe(true)
})

it('tells a Keeper that may get no answer from one that has nobody to call', () => {
  expect(aboutsOf(calling('BLOCKED'))).toEqual(['keepers rest'])
  expect(aboutsOf(calling('VERIFIED', { keepers: [makeKeeper('planner', 'main')] }))).toEqual(['keepers bad'])
  expect(allCanAnswer(calling('BLOCKED'))).toBe(false)
})

it('tells the jobs that only wait for the default order from one with a reason of its own', () => {
  const luna = makeStep('codex', 'luna')
  const about = (answersNow: { step: number; account: string } | null) => aboutsOf(makeSettings({
    orders: [makeOrder('main', [luna], { answersNow })], jobs: [makeJob('follows', [luna], { followsDefault: true })],
  }))
  expect(about(null)).toEqual(['waiting rest'])
  // The order answers and the job does not: none of its accounts can do this job.
  expect(about({ step: 0, account: 'a' })).toEqual(['jobs rest'])
})

it('finds nothing wrong with a workspace that has no model yet', () => {
  const empty = makeSettings({ running: false, defaultOrder: null, keepers: [makeKeeper('planner', null)], jobs: [makeJob('new', [], { lacks: 'MODEL' })] })
  expect(aboutsOf(empty)).toEqual(['halt new'])
  expect(aboutsOf({ ...empty, changedRevision: 'by-hand' })).toEqual(['halt bad'])
})

it('blames the server alone while it runs no settings', () => {
  const luna = makeStep('codex', 'luna')
  const halted = calling('BLOCKED', { running: false, refusal: 'orders.main step 1', jobs: [makeJob('stuck', [luna])] })
  expect(aboutsOf(halted)).toEqual(['halt bad'])
  // The accounts are fine, and still nobody is answered.
  expect(allCanAnswer(calling('VERIFIED', { running: false }))).toBe(false)
})
