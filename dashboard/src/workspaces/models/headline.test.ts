import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeCall, makeJob, makeKeeper, makeOrder, makeService, makeSettings, makeStep, makeView } from '../../test-support/model-settings'
import { Headline } from './headline'
import type { ModelSettings } from './model-types'
import { ModelsContext } from './models-view'

afterEach(cleanup)

const why = 'orders.main step 1: luna takes low'

function headlineOf(over: Partial<ModelSettings>): string {
  const stored = makeSettings({
    orders: [makeOrder('main', [makeStep('codex', 'luna')], { answersNow: null })], keepers: [makeKeeper('planner', 'main')], ...over,
  })
  return render(html`<${ModelsContext.Provider} value=${makeView(stored)}><${Headline} /><//>`).container.textContent ?? ''
}

const CANNOT = '지금 응답할 수 없습니다'

it('says why nobody is answered while the server refuses the settings, whatever orders they hold', () => {
  const refused = { running: false, refusal: why }
  expect(headlineOf(refused)).toContain(why)
  expect(headlineOf(refused)).not.toContain(CANNOT)
  expect(headlineOf({ ...refused, orders: [], keepers: [makeKeeper('planner', null)] })).toContain(why)
})

it('blames no account while the server has not read a file that is fine', () => {
  const unread = headlineOf({ running: false, changedRevision: 'r2' })
  expect(unread).toContain('서버가 아직 읽지 않아서')
  expect(unread).not.toContain(CANNOT)
  expect(headlineOf({ changedRevision: 'r2' })).toContain(CANNOT)
})

it('counts the internal jobs that nobody does, and images that nobody reads', () => {
  const luna = makeStep('codex', 'luna')
  const jobs = [makeJob('stuck', [luna]), makeJob('well', [luna], { answersNow: { step: 0, account: 'a' } }), makeJob('off', [luna], { enabled: false })]
  const away = (seat: 'READS_IMAGES' | 'MAKES_IMAGES', picked: { model: string; effort: null; account: string } | null) => [{ seat, step: luna, answersNow: null, picked }]
  expect(headlineOf({ jobs, media: away('READS_IMAGES', null) })).toContain('내부 작업 2개')
  // Another model makes the images while the chosen one is away, when there is one.
  expect(headlineOf({ jobs, media: away('MAKES_IMAGES', { model: 'sol', effort: null, account: 'b' }) })).toContain('내부 작업 1개')
  expect(headlineOf({ jobs, media: away('MAKES_IMAGES', null) })).toContain('내부 작업 2개')
  expect(headlineOf({ jobs: jobs.slice(1) })).not.toContain('내부 작업')
  // What the first order brings a model is not said to want one.
  expect(headlineOf({ orders: [], jobs: [makeJob('new', [], { lacks: 'MODEL' })] })).not.toContain('내부 작업')
})

it('names the one account that waits for a person, as another service can have one of the same name', () => {
  const said = (cause: 'CREDENTIAL' | 'KEY_MISSING', ...waiting: readonly string[]) => headlineOf({
    services: ['Codex', 'Muse'].map((label) => makeService(label, [
      makeAccount(label, 0, { label: '팀 A', billing: 'API_KEY', standing: waiting.includes(label) ? { state: 'BLOCKED_ACCOUNT', cause, until: null } : null }),
    ], { label })),
  })
  expect(said('CREDENTIAL', 'Muse')).toContain('Muse 「팀 A」')
  expect(said('CREDENTIAL', 'Muse', 'Codex')).not.toContain('팀 A')
  // What a program goes by can be a token or the switch to a cloud: refused, it is not told as a key that is not there.
  expect(said('CREDENTIAL', 'Muse')).not.toContain('키')
  expect(said('KEY_MISSING', 'Muse')).toContain('키')
})

it('tells an account without a key from one whose key was refused', () => {
  const said = (cause: 'CREDENTIAL' | 'KEY_MISSING') => headlineOf({ services: [
    makeService('glm', [makeAccount('glm', 0, { billing: 'API_KEY', standing: { state: 'BLOCKED_ACCOUNT', cause, until: null } })], { kind: 'API' }),
  ] })
  expect(said('KEY_MISSING')).not.toBe(said('CREDENTIAL'))
})

it('names the order whose first model is passed over, and none that no Keeper waits for', () => {
  const [away, ready] = [makeCall('a', { state: 'DEFERRED', cause: 'RATE', until: null }), makeCall('b', { state: 'VERIFIED', cause: null, until: null })]
  const passing = (name: string) => makeOrder(name, [
    makeStep('codex', 'sol', { calls: [away] }), makeStep('codex', 'luna', { calls: [ready] }),
  ], { answersNow: { step: 1, account: 'b' } })
  const said = headlineOf({ orders: [passing('unused'), passing('main')] })
  expect(said).toContain('「main」')
  expect(said).not.toContain('unused')
  // Nobody is on this one, and the turn of a Keeper comes to it all the same.
  const comes = [makeKeeper('planner', 'main', { next: { order: 'review', step: 1, account: 'b' } })]
  expect(headlineOf({ orders: [makeOrder('main', [], { answersNow: null }), passing('review')], keepers: comes })).toContain('「review」')
  const orders = [passing('review'), passing('main')]
  const both = { orders, keepers: comes, defaultOrder: null }
  expect(headlineOf(both)).toContain('「review」, 「main」 순서')
  expect(headlineOf({ ...both, orders: [...orders].reverse() })).toContain('「main」, 「review」 순서')
  expect(headlineOf({ ...both, defaultOrder: 'main' })).toContain('「main」, 「review」 순서')
  expect(headlineOf({ ...both, spareOrder: 'review' })).toContain('「main」, 「review」 순서')
})

it('says how many places need a person, and nothing of it when none does', () => {
  const login = makeAccount('a', 0, { standing: { state: 'BLOCKED_ACCOUNT', cause: 'CREDENTIAL', until: null } })
  const luna = makeStep('codex', 'luna')
  const keepers = [makeKeeper('planner', 'main'), makeKeeper('writer', null), makeKeeper('triage', null)]
  const orders = [makeOrder('main', [luna, makeStep('codex', 'sol', { refusal: why })])]
  // The login, the card of the Keepers without a model, the job and the model that does not fit.
  expect(headlineOf({ services: [makeService('codex', [login])], keepers, orders, jobs: [makeJob('stuck', [luna])] })).toContain('조치할 곳 4')
  expect(headlineOf({ orders: [makeOrder('main', [luna])] })).not.toContain('조치할 곳')
  // A patch whose order is gone gets no answer. One that names an order there is does.
  const judging = (name: string, order: string) => ({ id: name, name, orders: [order], followsDefault: false })
  const patched = headlineOf({ orders: [makeOrder('main', [luna])], patches: [judging('fine', 'main'), judging('lost', 'gone')] })
  expect(patched).toContain('조치할 곳 1')
  expect(patched).toContain('「lost」')
})

it('names a program that is not on the computer, and neither promises an answer nor asks for a login', () => {
  const service = makeService('claude-code', [
    makeAccount('home', 0, { standing: { state: 'BLOCKED_ACCOUNT', cause: 'PROGRAM_MISSING', until: null } }),
  ], { label: 'Claude Code' })
  const said = headlineOf({ services: [service] })
  expect(said).toContain('이 컴퓨터에 Claude Code 프로그램이 없습니다.')
  expect(said).toContain(CANNOT)
  expect(said).not.toContain('응답할 수 있습니다')
  expect(said).not.toContain('로그인')
})
