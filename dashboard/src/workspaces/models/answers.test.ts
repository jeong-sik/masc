import { expect, it } from 'vitest'
import { makeAccount, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { verdictAt } from './answers'
import type { CheckedStep, CheckEnd, Silence, StepAnswer } from './connect/check-steps'

const settings = makeSettings({
  services: [makeService('codex', [makeAccount('work', 0)]), makeService('glm', [makeAccount('coding', 0)], { kind: 'API' })],
})
const steps = [makeStep('codex', 'sol'), makeStep('glm', 'glm')].map(({ service, model }, step): CheckedStep => (
  { firstAccount: step === 0 ? 'work' : 'coding', body: { service, model }, place: { kind: 'order', name: 'main', step } }
))
const answered: StepAnswer = { kind: 'answered', account: 'work', model: null, seconds: 1.8 }
const silentFor = (why: Silence): StepAnswer => ({ kind: 'silent', account: 'coding', why, message: '', detail: null })

it('does not say of an answer that never arrived that the model failed, or that it was not asked', () => {
  const said = (end: CheckEnd | null, answers: ReadonlyMap<number, StepAnswer>, at: number) => verdictAt(settings, { steps, answers, end }, at)
  const heard = new Map([[0, answered]])
  expect(said({ kind: 'cut_off' }, heard, 0)?.tone).toBe('ok')
  const cut = said({ kind: 'cut_off' }, heard, 1)
  expect(cut?.tone).toBe('off')
  expect(cut?.short).not.toEqual(said(null, new Map([[1, silentFor('timed_out')]]), 1)?.short)
  expect(cut?.short).not.toEqual(said({ kind: 'not_asked', message: '' }, new Map(), 1)?.short)
})

it('offers another key to an account that was refused, and none to one whose server was not reached', () => {
  const offers = (why: Silence) => verdictAt(settings, { steps, answers: new Map([[1, silentFor(why)]]), end: { kind: 'over' } }, 1)?.mayGetIn
  expect(offers('key_refused')).toBe(true)
  expect(offers('provider_unreachable')).toBe(false)
})
