import { expect, it } from 'vitest'
import { makeAccount, makeJob, makeKeeper, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelKeeper, ModelStep } from '../model-types'
import { amongOthers, planFor, type Callers } from './connect-plan'
import { canTakeOut, losesWith, takingOut } from './take-out'

const GLM = { service: 'glm', suggested: { model: 'glm-5.4', effort: 'high' }, offers: [] }
const OTHER = { model: 'glm-air', effort: null }

const called = (service: string, ...accounts: string[]): ModelStep =>
  makeStep(service, `${service}-model`, { calls: accounts.map((account) => ({ account, enabled: true, standing: null })) })

it('makes the first order only while no Keeper has a model from the old way', () => {
  const waiting = makeKeeper('writer', null, { followsDefault: true })
  const plan = (...keepers: ModelKeeper[]) => planFor(makeSettings({ defaultOrder: null, keepers }), GLM).kind

  expect([plan(), plan(waiting), plan(waiting, { ...waiting, outsideOrders: true })]).toEqual(['begin', 'begin', 'untouched'])
})

it('goes by the settings of the moment for the model and the place a person picked', () => {
  const plan = (orders: ReturnType<typeof makeOrder>[], order: string | null, defaultOrder = orders[0]?.name ?? null) =>
    planFor(makeSettings({ defaultOrder, orders }), GLM, { first: OTHER, order })
  const main = makeOrder('main', [called('codex', 'c')])

  expect(plan([], 'main')).toEqual({ kind: 'begin', first: OTHER })
  expect(plan([main], 'main')).toEqual({ kind: 'join', order: 'main', first: OTHER })
  expect(plan([{ ...main, name: 'renamed' }], 'main')).toEqual({ kind: 'join', order: 'renamed', first: OTHER })
  expect(plan([main], null)).toEqual({ kind: 'left_out' })
  expect(plan([makeOrder('main', [called('glm', 'g')])], null)).toEqual({ kind: 'called', orders: ['main'] })
})

it('says that an account takes its turn after others only where others are called before it', () => {
  const among = (service: ReturnType<typeof makeService>, account: string | null) => amongOthers(makeSettings({ services: [service] }), 'glm', account)
  const two = makeService('glm', [makeAccount('a', 0), makeAccount('b', 1)])
  const spread = { ...two, start: 'BY_KEEPER' } as const
  const later = among(two, 'b')

  expect(later).not.toBeNull()
  expect([among(two, null), among(two, 'a')]).toEqual([later, null])
  // One that is only used where it is named is not in the order a new account joins.
  expect(among(makeService('glm', [makeAccount('a', null)]), null)).toBeNull()
  expect(among(makeService('glm', [makeAccount('a', null), makeAccount('b', null)], { undecided: true }), null)).toEqual(later)
  // Where the Keepers are spread over the accounts, none of them comes after the others.
  expect(among(spread, null)).not.toEqual(later)
  expect([among(spread, 'a'), among(spread, 'b')]).toEqual([among(spread, null), among(spread, null)])
})

it('takes out the step that was put in with the account, and tells of every other that would go with it', () => {
  const put = { kind: 'join', order: 'main', first: { model: 'glm-model', effort: null } } as const
  const codex = called('codex', 'c')
  const alone = makeSettings({ orders: [makeOrder('main', [codex, called('glm', 'g')])] })
  const shared = makeSettings({ ...alone, jobs: [makeJob('librarian_exact', [called('glm', 'g')])] })
  const nothing: Callers = { orders: [], jobs: [], seats: [] }
  const withSteps = (settings: typeof alone, agreed = nothing) => takingOut(settings, 'g', put, agreed)

  expect(losesWith(alone, 'g', put)).toEqual(nothing)
  expect(withSteps(alone)).toEqual({ change: 'disconnect_account', account: 'g', with_steps: true })
  expect(losesWith(shared, 'g', put)).toEqual({ ...nothing, jobs: ['librarian_exact'] })
  expect(withSteps(shared)).toMatchObject({ with_steps: false })
  expect(withSteps(shared, losesWith(shared, 'g', put))).toMatchObject({ with_steps: true })
  // A step the order had before the account came is not the one that was put in.
  expect(losesWith(alone, 'g', null)).toEqual({ ...nothing, orders: ['main'] })
  expect(losesWith(makeSettings({ orders: [makeOrder('main', [called('codex', 'c', 'g')])] }), 'g', null)).toEqual(nothing)
})

it('leaves no order without a step', () => {
  const settings = makeSettings({ orders: [makeOrder('main', [called('codex', 'c'), called('glm', 'g')]), makeOrder('deep', [called('codex', 'c', 'd')])] })

  expect(['g', 'c'].map((account) => canTakeOut(settings, account))).toEqual([true, true])
  expect(canTakeOut(makeSettings({ orders: [makeOrder('main', [called('glm', 'g')])] }), 'g')).toBe(false)
})
