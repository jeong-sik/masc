import { expect, it } from 'vitest'
import { makeAccount, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import type { ModelCall } from '../model-types'
import { stepToAsk } from './step-to-ask'

const call = (account: string): ModelCall => ({ account, enabled: true, standing: null })
const offer = (model: string, window: number | null, takesTools: boolean) => makeOffer(model, { window, takesTools })
const service = makeService('glm', [makeAccount('glm-2', 1)], { offers: [offer('plain', 100_000, false), offer('unknown', null, true), offer('glm-5.4', 200_000, true)] })

it('asks the first step that calls the account with all it sends, through that account alone', () => {
  const step = makeStep('glm', 'glm-5.4', { effort: 'high', ownAccounts: ['glm-1', 'glm-2'], request: [{ key: 'temperature', valueJson: '0.2' }], calls: [call('glm-1'), call('glm-2')] })
  const settings = makeSettings({ services: [service], orders: [makeOrder('main', [makeStep('glm', 'other', { calls: [call('glm-1')] }), step])] })

  expect(stepToAsk(settings, 'glm-2', { model: 'suggested', effort: null })).toEqual({
    firstAccount: 'glm-2',
    body: { service: 'glm', model: 'glm-5.4', effort: 'high', accounts: ['glm-2'], request: { temperature: 0.2 } },
    place: { kind: 'order', name: 'main', step: 1 },
  })
})

it('asks the model that goes first while nothing calls the account, or one a Keeper can use', () => {
  const settings = makeSettings({ services: [service] })
  const place = { kind: 'order', name: 'main', step: 0 } as const

  expect(stepToAsk(settings, 'glm-2', { model: 'suggested', effort: 'low' })).toEqual({ firstAccount: 'glm-2', body: { service: 'glm', model: 'suggested', effort: 'low', accounts: ['glm-2'] }, place })
  expect(stepToAsk(settings, 'glm-2', null)).toEqual({ firstAccount: 'glm-2', body: { service: 'glm', model: 'glm-5.4', accounts: ['glm-2'] }, place })
})

it('does not guess which models a server of this computer has', () => {
  const local = makeService('ollama', [makeAccount('ollama', 1, { billing: 'LOCAL' })], { offers: [offer('not-here', 200_000, true)] })
  expect(stepToAsk(makeSettings({ services: [local] }), 'ollama', null)).toBeNull()
})

it('has nothing to ask of an account whose service names no model a Keeper can use', () => {
  const bare = makeService('lab', [makeAccount('lab', 1)], { offers: [offer('plain', 100_000, false)] })
  expect(stepToAsk(makeSettings({ services: [bare] }), 'lab', null)).toBeNull()
})
