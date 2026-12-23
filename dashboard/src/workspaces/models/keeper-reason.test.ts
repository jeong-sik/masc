import { cleanup, render } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeCall, makeKeeper, makeOrder, makeSettings, makeStep, makeView } from '../../test-support/model-settings'
import { Chain } from './chain'
import { KeeperReason } from './keeper-reason'
import type { ModelKeeper } from './model-types'
import { ModelsContext } from './models-view'

afterEach(cleanup)

const refusal = 'as the server wrote it'
const on = makeCall('a', null)

/** The steps the reason names, for a Keeper whose first step rests. */
function passedOver(next: ModelKeeper['next']): readonly string[] {
  const keeper = makeKeeper('planner', 'main', {
    next, skipped: [{ order: 'main', step: 0, account: 'a', standing: { state: 'DEFERRED', cause: 'WINDOW', until: { at: 60, by: 'PROVIDER' } } }],
  })
  const settings = makeSettings({
    spareOrder: 'spare',
    orders: [
      makeOrder(
        'main',
        [makeStep('codex', 'resting', { calls: [on] }), makeStep('codex', 'unfit', { refusal }), makeStep('codex', 'turned off', { calls: [makeCall('a', null, false)] }), makeStep('codex', 'called', { calls: [on] }), makeStep('codex', 'later', { refusal })],
        { spareUnreached: [1] },
      ),
      makeOrder('spare', [makeStep('codex', 'spare unfit', { refusal }), makeStep('codex', 'spare narrow')]),
    ],
    keepers: [keeper],
  })
  const { container } = render(html`<${ModelsContext.Provider} value=${makeView(settings)}><${KeeperReason} name="planner" /><//>`)
  return [...container.querySelectorAll('.mdl-why-skip b')].map((name) => name.textContent ?? '')
}

it('names every step before the next call, with the ones the server lists nowhere: their settings do not fit, or their accounts are off', () => {
  expect(passedOver({ order: 'main', step: 3, account: 'a' })).toEqual(['resting', 'unfit', 'turned off'])
})

it('says what puts a step right that the server goes past for its settings, on its card too', () => {
  const settings = makeSettings({
    orders: [makeOrder('main', [makeStep('codex', 'unfit', { refusal }), makeStep('codex', 'called', { calls: [on] })])],
    keepers: [makeKeeper('planner', 'main', { next: { order: 'main', step: 1, account: 'a' } })],
  })
  const shown = (part: unknown) => render(html`<${ModelsContext.Provider} value=${makeView(settings)}>${part}<//>`).container.textContent
  expect(shown(html`<${KeeperReason} name="planner" />`)).toContain(refusal)
  expect(shown(html`<${Chain} chain=${{ kind: 'order', name: 'main' }} answersNow=${null} isAwaited=${true} />`)).toContain(`1번: ${refusal}`)
})

it('does not say that nobody answers a Keeper that calls something outside the orders', () => {
  const settings = makeSettings({
    orders: [makeOrder('main', [makeStep('codex', 'resting', { calls: [on] })])], keepers: [makeKeeper('planner', 'main', { outsideOrders: true })],
  })
  const { container } = render(html`<${ModelsContext.Provider} value=${makeView(settings)}><${KeeperReason} name="planner" /><//>`)
  expect(container.textContent).toContain('순서 밖의 모델을 먼저 부릅니다')
  expect(container.querySelector('[data-tone="bad"]')).toBeNull()
})

it('names those of the spare order too when nobody answers, with the ones that take too little context', () => {
  expect(passedOver(null)).toEqual(['resting', 'unfit', 'turned off', 'later', 'spare unfit', 'spare narrow'])
})

it('says that a turn goes on to the spare order only where the server does, whether anybody there can answer, and not once its turn is told', () => {
  const said = (goesOnToSpare: boolean, ...nextAfter: ModelKeeper['nextAfter']) => {
    const settings = makeSettings({
      spareOrder: 'last-resort',
      orders: [
        makeOrder('main', [makeStep('codex', 'called', { calls: [on] }), makeStep('codex', 'later', { calls: [on] })], { goesOnToSpare }),
        makeOrder('last-resort', [makeStep('codex', 'spare', { calls: [on] })]),
      ],
      keepers: [makeKeeper('planner', 'main', { next: { order: 'main', step: 0, account: 'a' }, nextAfter })],
    })
    const { container, unmount } = render(html`<${ModelsContext.Provider} value=${makeView(settings)}><${KeeperReason} name="planner" /><//>`)
    const text = container.textContent ?? ''
    unmount()
    return text
  }
  const later = { order: 'main', step: 1, account: 'a' }
  const spare = { order: 'last-resort', step: 0, account: 'a' }
  const [resting, ready] = [said(true, later), said(true, later, spare)]
  expect(resting).not.toBe(ready)
  expect([said(false, later), resting, ready, said(true), said(true, spare)].map((text) => text.split('「last-resort」').length - 1)).toEqual([0, 1, 1, 1, 1])
})
