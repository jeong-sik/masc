import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { putStep, stepAt } from './chain-edits'
import type { Entry } from './edit-line'
import { ModelsContext, type ModelsView } from './models-view'
import { OrderCard } from './order-card'
import { readRefusals } from './refusals'
import { draftOf } from './step-draft'

afterEach(cleanup)

it('says each reason of a refused save once: at the step it names, or under the order', () => {
  const steps = ['sol', 'opus', 'glm'].map((model) => makeStep('codex', model))
  const order = makeOrder('main', steps)
  const settings = makeSettings({ orders: [order] })
  const at = stepAt(steps, 1)
  if (!at || !steps[1]) throw new Error('no step')
  const refusals = readRefusals({
    refusals: [
      { code: 'request_refused', order: 'main', step: 1, service: 'codex', model: 'opus', detail: 'at the step' },
      { code: 'request_refused', order: 'review', step: 1, service: 'codex', model: 'opus', detail: 'of another order' },
      { code: 'a_reason_this_build_does_not_know' },
    ],
  }, 'as the server wrote it')
  const entry: Entry = { id: 1, edit: putStep({ kind: 'order', name: 'main' }, at, draftOf(settings, steps[1])), state: { kind: 'refused', refusals }, ground: null }
  const view: ModelsView = { stored: settings, shown: settings, entries: [entry], now: 0, editable: true, onNavigate: () => {} }
  render(html`<${ModelsContext.Provider} value=${view}><${OrderCard} order=${order} /><//>`)

  const places = [...screen.getAllByTestId('models-step'), screen.getByTestId('models-entry-note')].map((place) => place.textContent ?? '')
  const whereIs = (reason: string) => places.map((text) => text.includes(reason))
  expect(whereIs('at the step')).toEqual([false, true, false, false])
  expect(whereIs('of another order')).toEqual([false, false, false, true])
  expect(whereIs('as the server wrote it')).toEqual([false, false, false, true])
})
