import { expect, it } from 'vitest'
import { makeKeeper, makeOrder, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelKeeper, ModelStep } from '../model-types'
import { canTakeOut, planFor } from './connect-plan'

const GLM = { service: 'glm', suggested: { model: 'glm-5.4', effort: 'high' }, offers: [] }

const called = (service: string, ...accounts: string[]): ModelStep =>
  makeStep(service, `${service}-model`, { calls: accounts.map((account) => ({ account, enabled: true, standing: null })) })

it('makes the first order only while no Keeper has a model from the old way', () => {
  const waiting = makeKeeper('writer', null, { followsDefault: true })
  const plan = (...keepers: ModelKeeper[]) => planFor(makeSettings({ defaultOrder: null, keepers }), GLM).kind

  expect([plan(), plan(waiting), plan(waiting, { ...waiting, outsideOrders: true })]).toEqual(['begin', 'begin', 'untouched'])
})

it('offers to take an account out only where that leaves the steps that were there before it, and no order empty', () => {
  const settings = makeSettings({ orders: [makeOrder('main', [called('codex', 'c'), called('glm', 'g')]), makeOrder('deep', [called('codex', 'c', 'd')])] })

  expect(canTakeOut(settings, 'g', null)).toBe(false)
  expect(canTakeOut(settings, 'g', 'join')).toBe(true)
  expect(canTakeOut(settings, 'd', null)).toBe(true)
  expect(canTakeOut(makeSettings({ orders: [makeOrder('main', [called('glm', 'g')])] }), 'g', 'begin')).toBe(false)
})
