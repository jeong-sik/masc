import { describe, expect, it } from 'vitest'
import { makeAccount, makeCall, makeKeeper, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import type { ModelAccount, ModelService, ModelSettings, ModelStanding } from './model-types'
import { accountFor, accountWords, askedOf, outlookOf, stepState } from './standing-words'

const NOW = 1_000
const tone = (service: ReturnType<typeof makeService>, step: ReturnType<typeof makeStep>) =>
  stepState(makeSettings({ services: [service] }), step, NOW).tone

describe('a step that calls nobody', () => {
  it('is no fault when the steps before it already call its accounts', () => {
    const codex = makeService('codex', [makeAccount('a', 0), makeAccount('b', 1)])
    expect(tone(codex, makeStep('codex', 'sol'))).toBe('off')
    expect(tone(codex, makeStep('codex', 'sol', { ownAccounts: ['a'] }))).toBe('off')
  })

  it('waits for a person when it has no account that is on, or none in an order', () => {
    const codex = makeService('codex', [makeAccount('a', 0, { enabled: false }), makeAccount('b', null)])
    expect(tone(codex, makeStep('codex', 'sol'))).toBe('bad')
    expect(tone(makeService('codex', [makeAccount('a', null), makeAccount('b', null)], { undecided: true }), makeStep('codex', 'sol'))).toBe('bad')
    expect(tone(codex, makeStep('muse', 'ember'))).toBe('bad')
  })

  it('waits for a person when the server refuses its settings, whatever its accounts can do', () => {
    const codex = makeService('codex', [makeAccount('a', 0)])
    expect(tone(codex, makeStep('codex', 'sol', { calls: [makeCall('a', null)], refusal: 'as the server wrote it' }))).toBe('bad')
  })
})

const heldUntil = (at: number): ModelStanding => ({ state: 'DEFERRED', cause: 'WINDOW', until: { at, by: 'PROVIDER' } })
const lastUntil = (at: number): ModelStanding => ({ state: 'DEFERRED', cause: 'RATE', until: { at, by: 'MASC' } })
const failed: ModelStanding = { state: 'BLOCKED', cause: 'CONNECTION', until: null }
const spent: ModelStanding = { state: 'BLOCKED_ACCOUNT', cause: 'WINDOW', until: null }
const signedOut: ModelStanding = { state: 'BLOCKED_ACCOUNT', cause: 'CREDENTIAL', until: null }

describe('a step whose accounts do not answer', () => {
  const state = (...standings: readonly ModelStanding[]) => {
    const calls = standings.map((standing, index) => makeCall(`a${index}`, standing))
    return stepState(makeSettings(), makeStep('codex', 'sol', { calls }), NOW)
  }

  it('speaks for the one that is called soonest', () => {
    expect(state(heldUntil(NOW + 7200), heldUntil(NOW + 60))).toEqual(state(heldUntil(NOW + 60)))
    expect(state(heldUntil(NOW + 60), lastUntil(NOW + 7200))).toEqual(state(lastUntil(NOW + 7200)))
    expect(state(lastUntil(NOW + 60), failed)).toEqual(state(failed))
    expect(state(signedOut, heldUntil(NOW + 60))).toEqual(state(heldUntil(NOW + 60)))
  })

  it('asks for a person only when nobody is called again without one', () => {
    expect([state(signedOut).tone, state(signedOut, spent).tone, state(failed).tone]).toEqual(['bad', 'rest', 'rest'])
  })

  it('does not say who set the time it is called again when nobody here knows', () => {
    const { words } = state({ state: 'DEFERRED', cause: 'RATE', until: { at: NOW + 60, by: '%future added value' } })
    expect(words).not.toEqual(state(heldUntil(NOW + 60)).words)
    expect(words).not.toEqual(state(lastUntil(NOW + 60)).words)
  })
})

it('shows an account that fails for one model alone as failing there, and nowhere else', () => {
  const account = makeAccount('a', 0)
  const settings = makeSettings({
    services: [makeService('codex', [account])],
    orders: [makeOrder('main', [makeStep('codex', 'sol', { calls: [makeCall('a', failed)] }), makeStep('codex', 'luna', { calls: [makeCall('a', account.standing ?? null)] })])],
  })
  expect(accountFor(settings, { service: 'codex', model: 'sol' }, account).standing).toEqual(failed)
  expect(accountFor(settings, { service: 'codex', model: 'luna' }, account).standing).toEqual(account.standing)
  expect(accountFor(settings, { service: 'codex', model: 'never called' }, account)).toEqual(account)
})

it('promises an answer only of an account that is ready', () => {
  const called = (standing: ModelStanding) => outlookOf(makeCall('a', standing))
  expect([failed, spent, lastUntil(NOW + 60)].map(called)).toEqual(['retried', 'retried', 'retried'])
  expect(called({ state: 'VERIFIED', cause: null, until: null })).toBe('answers')
  expect(called({ state: 'UNVERIFIED', cause: null, until: null })).toBe('answers')
})

it('says that nothing calls an account unless the server has yet to read the settings that might', () => {
  const account = makeAccount('a', 0, { standing: null })
  const codex = makeService('codex', [account])
  const words = (file: Pick<ModelSettings, 'running' | 'changedRevision'>) =>
    accountWords(makeSettings({ ...file, services: [codex], keepers: [makeKeeper('planner', null)] }), codex, account, NOW).ko
  expect(words({ running: true, changedRevision: null })).toBe('호출하는 곳이 없습니다')
  expect(words({ running: false, changedRevision: 'r2' })).toBe('상태를 모릅니다')
  // No order is made yet.
  expect(words({ running: false, changedRevision: null })).toBe('호출하는 곳이 없습니다')
})

it('asks for a login only of a client on a subscription, and for a key elsewhere', () => {
  const asked = (kind: ModelService['kind'], billing: ModelAccount['billing'], cause: ModelStanding['cause'], enabled = true) =>
    askedOf(kind, { enabled, billing, standing: { state: 'BLOCKED_ACCOUNT', cause, until: null } })
  expect(asked('CLIENT', 'SUBSCRIPTION', 'CREDENTIAL')).toBe('login')
  expect([asked('CLIENT', 'API_KEY', 'CREDENTIAL'), asked('API', 'SUBSCRIPTION', 'CREDENTIAL'), asked('API', 'API_KEY', 'KEY_MISSING')])
    .toEqual(['key', 'key', 'key'])
  expect([asked('API', 'API_KEY', 'PAYMENT'), asked('CLIENT', 'SUBSCRIPTION', 'WINDOW'), asked('CLIENT', 'SUBSCRIPTION', 'CREDENTIAL', false)])
    .toEqual([null, null, null])
})
