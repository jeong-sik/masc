import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { KeeperReason } from './keeper-reason'
import type { ModelKeeper } from './model-types'
import { ModelsContext, type ModelsView } from './models-view'

afterEach(cleanup)

const refusal = 'as the server wrote it'
const on = { account: 'a', enabled: true, standing: null }

/** The steps the reason names, for a Keeper whose first step rests. */
function passedOver(next: ModelKeeper['next']): readonly string[] {
  const keeper: ModelKeeper = {
    name: 'planner', order: 'main', followsDefault: true, next, resumesAt: null, lastAnswered: null,
    skipped: [{ order: 'main', step: 0, account: 'a', standing: { state: 'DEFERRED', cause: 'WINDOW', until: { at: 60, by: 'PROVIDER' } } }],
  }
  const settings = makeSettings({
    spareOrder: 'spare',
    orders: [
      makeOrder(
        'main',
        [makeStep('codex', 'resting', { calls: [on] }), makeStep('codex', 'unfit', { refusal }), makeStep('codex', 'turned off', { calls: [{ ...on, enabled: false }] }), makeStep('codex', 'called', { calls: [on] }), makeStep('codex', 'later', { refusal })],
        { spareUnreached: [1] },
      ),
      makeOrder('spare', [makeStep('codex', 'spare unfit', { refusal }), makeStep('codex', 'spare narrow')]),
    ],
    keepers: [keeper],
  })
  const view: ModelsView = { stored: settings, now: 0, isBehind: false, onNavigate: () => {} }
  const { container } = render(html`<${ModelsContext.Provider} value=${view}><${KeeperReason} name="planner" /><//>`)
  return [...container.querySelectorAll('.mdl-why-skip b')].map((name) => name.textContent ?? '')
}

it('names every step before the next call, with the ones the server lists nowhere: their settings do not fit, or their accounts are off', () => {
  expect(passedOver({ order: 'main', step: 3, account: 'a' })).toEqual(['resting', 'unfit', 'turned off'])
})

it('names those of the spare order too when nobody answers, with the ones that take too little context', () => {
  expect(passedOver(null)).toEqual(['resting', 'unfit', 'turned off', 'later', 'spare unfit', 'spare narrow'])
})
