import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeCall, makeExample, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import type { ModelSettings } from './model-types'
import { Body } from './models-body'
import { modelsLine } from './models-read'
import { ModelsContext, useModelsView } from './models-view'
import type { SaveAnswer } from './save'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeExample: makeFirst } = await import('../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()) }
})
vi.mock('./models-read', async () => {
  const { createSaveLine } = await import('./save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => Promise.resolve() } }
})

const sol = makeStep('codex', 'sol', { calls: [makeCall('work', null)] })
const glm = makeStep('glm', 'glm', { calls: [makeCall('coding', null)] })
/** An account that alone answers the first step of `main`. */
const at = (revision: string, over: Partial<ModelSettings> = {}): ModelSettings => makeExample({
  revision,
  services: [makeService('codex', [makeAccount('work', 0)]), makeService('glm', [makeAccount('coding', 0)], { kind: 'API' })],
  orders: [makeOrder('main', [sol, glm])],
  ...over,
})

function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const press = (button: HTMLElement) => act(async () => { fireEvent.click(button) })

beforeEach(async () => {
  modelsLine.clear()
  server.begin(at('r1'))
  render(html`<${Scene} />`)
})
afterEach(cleanup)

/** Opens the question at the account, and lets the server name the step only it answers. */
async function askedForItsStep() {
  const row = screen.getAllByTestId('models-account').find((entry) => entry.dataset.account === 'work')
  if (!row) throw new Error('no row')
  await press(within(row).getByRole('button', { name: /계정 고치기/ }))
  await press(screen.getByRole('menuitem', { name: /^연결 끊기/ }))
  const form = within(screen.getByTestId('models-account-removal'))
  server.next((): SaveAnswer => ({ kind: 'refused', refusals: [{ code: 'nobody_answers', place: { kind: 'order', name: 'main', step: 0 } }] }))
  await press(form.getByRole('button', { name: /^연결 끊기/ }))
  return form
}
const withSteps = () => server.sent.flatMap(({ changes }) => changes)

it('takes the steps that go with an account only once the person has seen which they are', async () => {
  const form = await askedForItsStep()
  expect(within(form.getByTestId('models-account-lost')).getAllByRole('listitem')).toHaveLength(1)
  server.saves(at('r2', { services: [], orders: [makeOrder('main', [glm])] }))
  await press(form.getByRole('button', { name: /^칸도 같이 빼기/ }))
  expect(withSteps()).toEqual([
    { change: 'disconnect_account', account: 'work', with_steps: false },
    { change: 'disconnect_account', account: 'work', with_steps: true },
  ])
})

it('takes no step that somebody added after the person has seen which ones go', async () => {
  const form = await askedForItsStep()
  server.next((): SaveAnswer => {
    server.now = at('r2', { orders: [makeOrder('main', [sol, glm]), makeOrder('review', [sol, glm])] })
    return { kind: 'moved_on' }
  })
  await press(form.getByRole('button', { name: /^칸도 같이 빼기/ }))
  // It was sent on the settings the person saw, and on no others.
  expect(server.sent.map(({ revision }) => revision)).toEqual(['r1', 'r1'])
  expect(form.queryByTestId('models-account-lost')).toBeNull()
  // The next press asks anew.
  server.next((): SaveAnswer => ({ kind: 'refused', refusals: [] }))
  await press(form.getByRole('button', { name: /^연결 끊기/ }))
  expect(withSteps().at(-1)).toEqual({ change: 'disconnect_account', account: 'work', with_steps: false })
})
