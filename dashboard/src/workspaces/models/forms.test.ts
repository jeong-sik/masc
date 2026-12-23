import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeExample, makeJob, makeKeeper, makeOffer, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import type { ModelSettings } from './model-types'
import { Body } from './models-body'
import { modelsLine } from './models-read'
import { ModelsContext, useModelsView } from './models-view'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../test-support/model-line')
  const { makeExample: makeFirst } = await import('../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()) }
})
vi.mock('./models-read', async () => {
  const { createSaveLine } = await import('./save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => Promise.resolve() } }
})

const [sol, terra] = ['sol', 'terra'].map((model) => makeStep('codex', model))
if (!sol || !terra) throw new Error('no steps')
/** An order that calls one model, a job that calls another, and a service whose models nobody has described. */
const at = (revision: string, over: Partial<ModelSettings> = {}): ModelSettings => makeExample({
  revision,
  services: [
    makeService('codex', [makeAccount('a', 0)], { offers: ['sol', 'terra'].map((model) => makeOffer(model)) }),
    makeService('router', [makeAccount('r', 0)], { kind: 'API' }),
  ],
  orders: [makeOrder('main', [sol])],
  jobs: [makeJob('librarian_memory', [terra])],
  ...over,
})

function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const press = (button: HTMLElement) => act(async () => { fireEvent.click(button) })
const type = (field: HTMLElement, value: string) => act(async () => { fireEvent.change(field, { target: { value } }) })

beforeEach(async () => {
  modelsLine.clear()
  server.begin(at('r1'))
  render(html`<${Scene} />`)
})
afterEach(cleanup)

it('makes no second order when one that was left without a name is saved after all', async () => {
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  await press(form.getByRole('option', { name: /^sol/ }))
  server.next(() => ({ kind: 'failed', message: 'timed out' }))
  await press(form.getByRole('button', { name: /^만들기/ }))
  act(() => { server.held.value = server.now = at('r2', { orders: [makeOrder('main', [sol]), makeOrder('sol', [sol])] }) })
  await press(form.getByRole('button', { name: /^만들기/ }))
  expect(server.sent).toHaveLength(1)
})

it('makes an order for one Keeper and moves the Keeper to it in one save', async () => {
  act(() => { server.held.value = server.now = at('r1', { keepers: [makeKeeper('planner', 'main'), makeKeeper('writer', 'main')] }) })
  await press(screen.getByRole('button', { name: /^writer/ }))
  await press(screen.getByRole('button', { name: '새 순서로 따로 정하기' }))
  const form = within(screen.getByTestId('models-new-order'))
  await press(form.getByRole('option', { name: /^terra/ }))
  server.saves(at('r2'))
  await press(form.getByRole('button', { name: /^만들기/ }))
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[
    { change: 'set_order', order: 'terra', steps: [{ model: 'terra' }] },
    { change: 'assign', keepers: ['writer'], order: 'terra' },
  ]])
})

it.each([['folds', false], ['keeps', true]])('%s the form of the first order once there is one from elsewhere, when a person has begun on it: %s', async (_, hasBegun) => {
  cleanup()
  server.begin(at('r1', { orders: [] }))
  render(html`<${Scene} />`)
  if (hasBegun) await press(within(screen.getByTestId('models-new-order')).getByRole('option', { name: /^sol/ }))
  act(() => { server.held.value = server.now = at('r2') })
  expect(screen.queryByTestId('models-new-order') !== null).toBe(hasBegun)
})

/** Opens the form that replaces a model, with a model on the right that its service does not list. */
async function replaceWithNova() {
  await press(screen.getByRole('button', { name: '모델 바꾸기' }))
  const form = within(screen.getByRole('dialog'))
  const from = (model: string) => {
    const found = form.getAllByTestId('models-replace-from').find((entry) => entry.textContent?.startsWith(model))
    if (!found) throw new Error(`no model ${model}`)
    return press(found)
  }
  const pickNova = async () => {
    await type(form.getByRole('combobox'), 'nova')
    await press(form.getByRole('option', { name: /^router/ }))
    await type(form.getByLabelText(/^컨텍스트 크기/), '128k')
  }
  return { form, from, pickNova, save: () => form.getByRole('button', { name: /바꾸기$/ }) }
}

it('does not send the Keepers of an order to a model without tools, though that was right for the job chosen before it', async () => {
  const { form, from, pickNova, save } = await replaceWithNova()
  await from('terra')
  await pickNova()
  await press(form.getByRole('radio', { name: '아니요' }))
  await from('sol')
  server.saves(at('r2'))
  await press(save())
  expect(server.sent[0]?.changes).toMatchObject([{ change: 'describe_model', tools_support: true }, { change: 'replace_model', model: 'sol' }])
})

it('asks whether a model uses tools once only a job is to call it', async () => {
  const { form, from, pickNova, save } = await replaceWithNova()
  await pickNova()
  await from('terra')
  expect(save().hasAttribute('disabled')).toBe(true)
  await press(form.getByRole('radio', { name: '아니요' }))
  server.saves(at('r2'))
  await press(save())
  expect(server.sent[0]?.changes).toMatchObject([{ change: 'describe_model', max_context: 128_000, tools_support: false }, { change: 'replace_model' }])
})

it('leaves thinking off where it was, for a model that has a switch and takes no effort', async () => {
  const quiet = makeOffer('quiet', { efforts: [], thinkingSwitch: true })
  act(() => {
    server.held.value = server.now = at('r1', {
      services: [makeService('codex', [makeAccount('a', 0)], { offers: [makeOffer('sol'), quiet] })],
      orders: [makeOrder('main', [{ ...sol, effort: 'none' }])],
    })
  })
  const { form, from, save } = await replaceWithNova()
  await from('sol')
  await press(form.getByRole('option', { name: /^quiet/ }))
  server.saves(at('r2'))
  await press(save())
  const [change] = server.sent[0]?.changes ?? []
  expect(change).toMatchObject({ change: 'replace_model', with: { model: 'quiet' } })
  expect(JSON.stringify(change)).not.toContain('effort')
})
