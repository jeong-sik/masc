import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeKeeper, makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { Headline } from './headline'
import type { ModelSettings } from './model-types'
import { ModelsContext, type ModelsView } from './models-view'

afterEach(cleanup)

const why = 'orders.main step 1: luna takes low'

function headlineOf(over: Partial<ModelSettings>): string {
  const stored = makeSettings({
    orders: [makeOrder('main', [makeStep('codex', 'luna')], { answersNow: null })], keepers: [makeKeeper('planner', 'main')], ...over,
  })
  const view: ModelsView = { stored, now: 0, isBehind: false, onNavigate: () => {} }
  return render(html`<${ModelsContext.Provider} value=${view}><${Headline} /><//>`).container.textContent ?? ''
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
