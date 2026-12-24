import { expect, it } from 'vitest'
import { makeAccount, makeJob, makeKeeper, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelStep } from '../model-types'
import { placesOnlyOf } from '../only-steps'
import { planFor, planWords, toSend, turnOf, type Put } from './connect-plan'
import { stepNumber } from './place-words'
import { canTakeOut, losesMore, staysBehind, takingOut } from './take-out'

const GLM = { service: 'glm', suggested: { model: 'glm-5.4', effort: 'high' }, offers: [] }
const OTHER = { model: 'glm-air', effort: null }

const called = (service: string, ...accounts: string[]): ModelStep =>
  makeStep(service, `${service}-model`, { calls: accounts.map((account) => ({ account, enabled: true, standing: null })) })
/** Settings with these orders, and with every account that their steps call. */
const inOrders = (...orders: ReturnType<typeof makeOrder>[]) => {
  const steps = orders.flatMap((order) => order.steps)
  const accountsOf = (service: string) => [...new Set(steps.flatMap((step) => (step.service === service ? step.calls.map(({ account }) => account) : [])))]
  return makeSettings({ orders, services: [...new Set(steps.map(({ service }) => service))].map((service) => makeService(service, accountsOf(service).map((name, place) => makeAccount(name, place)))) })
}

it('sends the default with the first account of a file that names an order it does not have', () => {
  const settings = makeSettings({
    running: false, refusal: 'no order is called "main"', orders: [], defaultOrder: null, services: [],
    keepers: [makeKeeper('planner', null, { followsDefault: true }), makeKeeper('reviewer', null, { followsDefault: false })],
  })
  expect(toSend(settings, { service: 'glm', with: { key: 'k' } }, planFor(settings, GLM)).changes).toMatchObject([
    { change: 'set_order', order: 'main', steps: [{ service: 'glm', ...GLM.suggested }] },
    { change: 'set_default', order: 'main' },
    { change: 'assign', keepers: ['reviewer'], order: null },
  ])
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

it('says that an account alone cannot be connected to a file without an order', () => {
  const words = (...orders: ReturnType<typeof makeOrder>[]) => planWords(makeSettings({ orders }), { kind: 'left_out' }).en
  expect(words()).toContain('Make a new order first')
  expect(words(makeOrder('main', [called('codex', 'c')]))).toContain('only connected')
})

it('gives an account the number it is called at, and none where no other comes before it', () => {
  const turn = (service: ReturnType<typeof makeService>, account: string | null) => turnOf(makeSettings({ services: [service] }), 'glm', account)
  const two = makeService('glm', [makeAccount('a', 0), makeAccount('b', 1), makeAccount('named', null)])
  const spread = { ...two, start: 'BY_KEEPER' } as const

  expect([turn(two, 'a'), turn(two, 'b'), turn(two, null)]).toEqual([null, 2, 3])
  // One that is only used where it is named is not in the order a new account joins.
  expect([turn(two, 'named'), turn(makeService('glm', [makeAccount('a', null)]), null)]).toEqual([null, null])
  expect(turn(makeService('glm', [makeAccount('a', null), makeAccount('b', null)], { undecided: true }), null)).toBe(3)
  // Where the Keepers are spread over the accounts, none of them comes after the others.
  expect([turn(spread, 'a'), turn(spread, 'b'), turn(spread, null)]).toEqual(['spread', 'spread', 'spread'])
})

it('finds the step that was put in with the account where the order has it now', () => {
  const put = { kind: 'join', order: 'main', first: { model: 'glm-model', effort: null }, beside: [] } as const
  const [codex, glm] = [called('codex', 'c'), called('glm', 'g')]
  const number = (...steps: ModelStep[]) => stepNumber(makeSettings({ orders: [makeOrder('main', steps)] }), 'g', put)

  expect([number(codex, glm), number(codex, codex, glm), number(glm, codex), number(codex)]).toEqual([2, 3, null, null])
  expect(stepNumber(makeSettings({ orders: [makeOrder('main', [codex, glm])] }), 'g', null)).toBeNull()
})

it('asks before a step goes that was there before the account, and takes no step that was not agreed to', () => {
  const put = { kind: 'join', order: 'main', first: { model: 'glm-model', effort: null }, beside: [] } as const
  const codex = called('codex', 'c')
  const alone = inOrders(makeOrder('main', [codex, called('glm', 'g')]))
  const shared = makeSettings({ ...alone, jobs: [makeJob('librarian_exact', [called('glm', 'g')])] })
  const [mine, more] = [{ order: 'main', step: 1 }, { job: 'librarian_exact', step: 0 }]
  const taken = (settings: typeof alone, seen = settings) => takingOut(settings, 'g', put, placesOnlyOf(seen, 'g'))

  expect([alone, shared].map((settings) => losesMore(settings, 'g', put))).toEqual([false, true])
  expect(taken(alone)).toEqual([{ change: 'disconnect_account', account: 'g', with_steps: [mine] }])
  expect(taken(shared)).toMatchObject([{ with_steps: [mine, more] }])
  // What came after the person had looked is left out, and so is a step where another stands by now. The server names them then.
  expect(taken(shared, alone)).toMatchObject([{ with_steps: [mine] }])
  expect(taken(inOrders(makeOrder('main', [codex, called('glm', 'g'), called('glm', 'g')])), inOrders(makeOrder('main', [codex, codex, called('glm', 'g')])))).toMatchObject([{ with_steps: [{ order: 'main', step: 2 }] }])
  // A step the order had before the account came is not the one that was put in.
  expect(losesMore(alone, 'g', null)).toBe(true)
  expect(losesMore(inOrders(makeOrder('main', [called('codex', 'c', 'g')])), 'g', null)).toBe(false)
})

it('leaves no order without a step', () => {
  const settings = inOrders(makeOrder('main', [called('codex', 'c'), called('glm', 'g')]), makeOrder('deep', [called('codex', 'c', 'd')]))

  expect(['g', 'c'].map((account) => canTakeOut(settings, account, null))).toEqual([true, true])
  expect(canTakeOut(inOrders(makeOrder('main', [called('glm', 'g')])), 'g', null)).toBe(false)
})

it('takes the step out as well when an account that no order called before answers it too', () => {
  const put = { kind: 'join', order: 'main', first: { model: 'glm-model', effort: null }, beside: ['idle'] } as const
  const [codex, glm] = [called('codex', 'c'), called('glm', 'idle', 'g')]
  const out = (steps: ModelStep[], how: Put = put) => takingOut(inOrders(makeOrder('main', steps)), 'g', how, [])
  const accountOnly = { change: 'disconnect_account', account: 'g', with_steps: [] }

  expect(out([codex, glm])).toEqual([
    { change: 'set_order', order: 'main', steps: [{ service: 'codex', model: 'codex-model' }], max_context: null },
    accountOnly,
  ])
  // An account that came later is there to be called by this step, and a step that was not put in here is not touched.
  expect(out([codex, called('glm', 'idle', 'g', 'later')])).toEqual([accountOnly])
  expect(out([codex, glm], null)).toEqual([accountOnly])
})

it('does not offer to take back what the only step of an order came with, whoever else answers it', () => {
  const put = { kind: 'begin', first: { model: 'glm-model', effort: null }, beside: ['idle'] } as const
  const can = (...steps: ModelStep[]) => canTakeOut(inOrders(makeOrder('main', steps)), 'g', put)

  expect([can(called('glm', 'idle', 'g')), can(called('glm', 'idle', 'g'), called('codex', 'c'))]).toEqual([false, true])
})

it('names the order that stays with the only step it came with, and none where the step goes or the account cannot', () => {
  const put = { kind: 'begin', first: { model: 'glm-model', effort: null }, beside: ['idle'] } as const
  const stays = (...steps: ModelStep[]) => staysBehind(inOrders(makeOrder('main', steps)), 'g', put)
  const mine = called('glm', 'idle', 'g')

  // The second can be taken out again, and nobody else answers the third.
  expect([stays(mine), stays(mine, called('codex', 'c')), stays(called('glm', 'g'))]).toEqual(['main', null, null])
})
