import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { makeOrder, makeSettings, makeStep } from '../../test-support/model-settings'
import { putStep, stepAt } from './chain-edits'
import { withEdits, type Entry } from './entries'
import type { ModelSettings, ModelStep } from './model-types'
import { ModelsContext, type ModelsView } from './models-view'
import { OrderCard } from './order-card'
import { readRefusals } from './refusals'
import { draftOf } from './step-draft'

afterEach(cleanup)

const steps = ['sol', 'opus', 'glm'].map((model) => makeStep('codex', model))
const withMain = (list: readonly ModelStep[]): ModelSettings => makeSettings({ orders: [makeOrder('main', list)] })

/** The second step of the order was given an effort, and that was refused for three reasons. */
function refused(): Entry {
  const at = stepAt(steps, 1)
  if (!at || !steps[1]) throw new Error('no step')
  const was = draftOf(withMain(steps), steps[1])
  const edit = putStep({ kind: 'order', name: 'main' }, at, was, { ...was, effort: 'max' })
  const sent = edit.draw(withMain(steps))
  if (!sent) throw new Error('not drawn')
  const refusals = readRefusals({
    refusals: [
      { code: 'request_refused', order: 'main', step: 1, service: 'codex', model: 'opus', detail: 'at the step' },
      { code: 'request_refused', order: 'review', step: 1, service: 'codex', model: 'opus', detail: 'of another order' },
      { code: 'a_reason_this_build_does_not_know' },
    ],
  }, 'as the server wrote it')
  return { id: 1, edit, state: { kind: 'refused', refusals, sent }, ground: {}, lost: null, seen: [] }
}

const luna = makeStep('codex', 'luna')
it.each<[string, readonly ModelStep[], readonly string[]]>([
  ['at the step it names', steps, ['sol', 'opus']],
  ['at the same step when somebody put another one before it', [luna, ...steps], ['luna', 'sol', 'opus']],
  ['under the order when that step is not there any more', steps.filter(({ model }) => model !== 'opus'), []],
])('says each reason of a refused save once, %s', (_, list, upToIt) => {
  const stored = withMain(list)
  const entry = refused()
  const shown = withEdits(stored, [entry])
  const view: ModelsView = { stored, shown, entries: [entry], now: 0, mayChange: true, editable: true, onNavigate: () => {} }
  render(html`<${ModelsContext.Provider} value=${view}><${OrderCard} order=${shown.orders[0]} onRenamed=${() => {}} /><//>`)

  const chips = screen.getAllByTestId('models-step').map((chip) => chip.textContent ?? '')
  const note = screen.getByTestId('models-entry-note').textContent ?? ''
  const whereIs = (reason: string) => [...chips.map((text) => text.includes(reason)), note.includes(reason)].indexOf(true)
  expect(whereIs('at the step')).toBe(upToIt.length > 0 ? upToIt.length - 1 : chips.length)
  expect([...chips, note].filter((text) => text.includes('at the step'))).toHaveLength(1)
  expect(whereIs('of another order')).toBe(chips.length)
  expect(whereIs('as the server wrote it')).toBe(chips.length)
})
