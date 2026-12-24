import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeKeeper, makeOrder, makeService, makeSettings, makeStep, makeView } from '../../test-support/model-settings'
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

const CANNOT = '지금 답할 수 없습니다'

it('says why nobody is answered while the server refuses the settings, but not before anything is given a model', () => {
  const refused = { running: false, refusal: why }
  expect(headlineOf(refused)).toContain(why)
  expect(headlineOf(refused)).not.toContain(CANNOT)
  expect(headlineOf({ ...refused, orders: [], keepers: [makeKeeper('planner', null, { outsideOrders: true })] })).toContain(why)
  expect(headlineOf({ ...refused, orders: [], keepers: [makeKeeper('planner', null)] })).not.toContain(why)
})

it('blames no account while the server has not read a file that is fine', () => {
  const unread = headlineOf({ running: false, changedRevision: 'r2' })
  expect(unread).toContain('서버가 아직 읽지 않아서')
  expect(unread).not.toContain(CANNOT)
  expect(headlineOf({ changedRevision: 'r2' })).toContain(CANNOT)
})

it('neither promises nor denies an answer from outside the orders', () => {
  const outside = headlineOf({ keepers: [makeKeeper('planner', 'main', { outsideOrders: true })] })
  expect(outside).toContain('순서 밖의 모델')
  expect(outside).not.toContain(CANNOT)
  expect(outside).not.toContain('답할 수 있습니다')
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

it('names a program that is not on the computer, and neither promises an answer nor asks for a login', () => {
  const service = makeService('claude-code', [
    makeAccount('home', 0, { standing: { state: 'BLOCKED_ACCOUNT', cause: 'PROGRAM_MISSING', until: null } }),
  ], { label: 'Claude Code' })
  const said = headlineOf({ services: [service] })
  expect(said).toContain('Claude Code가 이 컴퓨터에 없습니다.')
  expect(said).toContain(CANNOT)
  expect(said).not.toContain('답할 수 있습니다')
  expect(said).not.toContain('로그인')
})
