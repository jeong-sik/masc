import { signal } from '@preact/signals-react'
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { makeAccount, makeExample, makeJob, makeKeeper, makeOffer, makeOrder, makeService, makeStep } from '../../test-support/model-settings'
import * as catalogue from './connect/listed-models'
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

/** Whether the last read failed. */
const isBehind = signal(false)
function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: isBehind.value, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const press = (button: HTMLElement) => act(async () => { fireEvent.click(button) })
const type = (field: HTMLElement, value: string) => act(async () => { fireEvent.change(field, { target: { value } }) })

beforeEach(async () => {
  modelsLine.clear()
  isBehind.value = false
  server.begin(at('r1'))
  render(html`<${Scene} />`)
})
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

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

const listing = (revision: string) => at(revision, { services: [
  makeService('codex', [makeAccount('a', 0)], { offers: ['sol', 'terra'].map((model) => makeOffer(model)) }),
  makeService('router', [makeAccount('r', 0, { listsModels: true })], { kind: 'API' }),
] })
const hold = (settings: ModelSettings) => act(async () => { server.held.value = server.now = settings })

/** Opens the form of a new order, with a model in it that only an account lists. */
async function orderOfListed() {
  vi.spyOn(catalogue, 'listModels').mockResolvedValue({ kind: 'listed', models: [
    { model: 'nova', window: 128_000, takesTools: true, takesImages: false, efforts: [], thinkingSwitch: false },
  ] })
  await hold(listing('r1'))
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  await press(form.getByRole('option', { name: /계정에서 더 찾기/ }))
  await press(await form.findByRole('option', { name: /^nova/ }))
  return { form, make: () => press(form.getByRole('button', { name: /^만들기/ })) }
}

it.each([
  ['sends it again while the settings stay', [], 2],
  ['does not send it after the settings were another file, though they are back', ['r2', 'r1'], 1],
] as const)('keeps a listed model of a form that was closed before its save was lost, and %s', async (_, revisions, sent) => {
  const { form, make } = await orderOfListed()
  const land = server.holds()
  await make()
  await press(form.getByRole('button', { name: '취소' }))
  expect(screen.queryByTestId('models-new-order')).toBeNull()
  await act(async () => { land({ kind: 'failed', message: 'timed out' }) })
  for (const revision of revisions) await hold(listing(revision))
  server.saves(listing('r3'))
  await press(within(screen.getByTestId('models-note')).getByRole('button', { name: '다시 저장' }))
  expect(server.sent).toHaveLength(sent)
})

it('keeps a listed model when the settings could not be read for a while and are the same file', async () => {
  const { form, make } = await orderOfListed()
  await act(async () => { isBehind.value = true })
  await act(async () => { isBehind.value = false })
  expect(form.queryByRole('alert')).toBeNull()
  server.saves(listing('r2'))
  await make()
  expect(server.sent.map(({ revision }) => revision)).toEqual(['r1'])
})

it('goes to the order that was made', async () => {
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  await press(form.getByRole('option', { name: /^terra/ }))
  server.saves(at('r2', { orders: [makeOrder('main', [sol]), makeOrder('terra', [terra])] }))
  await press(form.getByRole('button', { name: /^만들기/ }))
  const made = screen.getAllByTestId('models-order').find((card) => card.dataset.order === 'terra')
  expect(made?.contains(document.activeElement)).toBe(true)
})

it('makes an order of what was typed in one line, and has every Keeper use it in the same save', async () => {
  act(() => { server.held.value = server.now = at('r1', { orders: [makeOrder('main', [terra])], keepers: [makeKeeper('planner', 'main', { followsDefault: true }), makeKeeper('writer', 'main')] }) })
  await press(screen.getByRole('button', { name: '모든 Keeper의 모델 정하기' }))
  const form = within(screen.getByTestId('models-new-order'))
  const search = form.getByRole('combobox')
  const enter = async (typed: string) => {
    await type(search, typed)
    await act(async () => { fireEvent.keyDown(search, { key: 'Enter' }) })
  }
  await enter('sol high 128k')
  await enter('terra 96k')
  await enter('nova low 160k')
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  await act(async () => { fireEvent.keyDown(search, { key: 'ArrowDown' }) })
  await act(async () => { fireEvent.keyDown(search, { key: 'Enter' }) })
  server.saves(at('r2'))
  await press(form.getByRole('button', { name: '모든 Keeper에 적용' }))
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[
    { change: 'describe_model', service: 'codex', model: 'nova', max_context: 160_000 },
    { change: 'set_order', order: 'sol', max_context: 96_000, steps: [{ model: 'sol', effort: 'high' }, { model: 'terra' }, { service: 'codex', model: 'nova', effort: 'low' }] },
    { change: 'set_default', order: 'sol' },
    { change: 'assign', keepers: ['writer'], order: null },
  ]])
})

it('requires a service for an unlisted model even when one offers a similar name', async () => {
  const services = [
    makeService('alpha', [makeAccount('a', 0)], { offers: [makeOffer('alpha-one')] }),
    makeService('beta', [makeAccount('b', 0)], { offers: [makeOffer('nova-one')] }),
  ]
  const original = makeStep('beta', 'nova-one')
  act(() => { server.held.value = server.now = at('r1', { services, orders: [makeOrder('main', [original])], jobs: [] }) })
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  const search = form.getByRole('combobox')
  const key = async (key: string) => act(async () => { fireEvent.keyDown(search, { key }) })
  await type(search, 'nova')
  expect(form.getByRole('option', { name: /^nova-one/ })).toBeTruthy()
  await key('Enter')
  expect(form.queryByRole('button', { name: /nova-one 제거/ })).toBeNull()
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  await type(search, 'nova-new 160k')
  const similar = form.getByRole('option', { name: /beta/ })
  fireEvent.pointerMove(similar)
  await key('Enter')
  expect(form.queryByRole('button', { name: /nova-new/ })).toBeNull()
  expect(server.sent).toHaveLength(0)
  await key('ArrowDown')
  await type(search, 'nova-next 192k')
  await key('Enter')
  expect(form.queryByRole('button', { name: /nova-next/ })).toBeNull()
  await press(form.getByRole('option', { name: /alpha/ }))
  server.saves(at('r2', {
    services, jobs: [], orders: [makeOrder('main', [original]), makeOrder('nova-next', [makeStep('alpha', 'nova-next')])],
  }))
  await press(form.getByRole('button', { name: /^만들기/ }))
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[
    { change: 'describe_model', service: 'alpha', model: 'nova-next', max_context: 192_000 },
    { change: 'set_order', steps: [{ service: 'alpha', model: 'nova-next' }] },
  ]])
})

it('waits through a failed read and keeps a keyboard choice on the same route', async () => {
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  const search = form.getByRole('combobox')
  const key = (key: string) => act(async () => { fireEvent.keyDown(search, { key }) })
  await key('ArrowDown')
  const target = form.getByRole('option', { name: /^sol/ })
  expect(search.getAttribute('aria-activedescendant')).toBe(target.id)
  await act(async () => { isBehind.value = true })
  await key('Enter')
  await press(target)
  expect(form.queryByRole('button', { name: 'sol 제거' })).toBeNull()
  await hold(at('r1'))
  await act(async () => { isBehind.value = false })
  await key('Enter')
  expect(form.getByRole('button', { name: 'sol 제거' })).toBeTruthy()
})

it('requires another choice if only the HTTP route changed under the same account', async () => {
  const settings = (revision: string, routeRevision: string) => at(revision, { services: [
    makeService('router', [makeAccount('r', 0, { routeRevision })], { kind: 'API', offers: [makeOffer('nova')] }),
  ], orders: [], jobs: [], defaultOrder: null, keepers: [] })
  await hold(settings('r1', 'original'))
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  const search = form.getByRole('combobox')
  const key = (key: string) => act(async () => { fireEvent.keyDown(search, { key }) })
  await key('ArrowDown')
  const target = () => form.getByRole('option', { name: /^nova/ })
  expect(search.getAttribute('aria-activedescendant')).toBe(target().id)
  await hold(settings('r2', 'original'))
  expect(search.getAttribute('aria-activedescendant')).toBe(target().id)
  await hold(settings('r3', 'moved'))
  await key('Enter')
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  expect(form.queryByRole('button', { name: 'nova 제거' })).toBeNull()
  await key('ArrowDown')
  await key('Enter')
  expect(form.getByRole('button', { name: 'nova 제거' })).toBeTruthy()
})

it('does not revive a manual choice after a matching offer appears and disappears', async () => {
  const before = at('r1')
  await hold(before)
  await press(screen.getByRole('button', { name: '새 순서' }))
  const form = within(screen.getByTestId('models-new-order'))
  const search = form.getByRole('combobox')
  const key = (key: string) => act(async () => { fireEvent.keyDown(search, { key }) })
  await type(search, 'nova 192k')
  await key('ArrowDown')
  expect(search.getAttribute('aria-activedescendant')).toBe(form.getByRole('option', { name: /codex/ }).id)
  await hold(at('r2', { services: before.services.map((service) => service.name === 'codex'
    ? { ...service, offers: [...service.offers, makeOffer('nova')] } : service) }))
  expect(form.getByRole('option', { name: /^nova/ })).toBeTruthy()
  await hold(before)
  await key('Enter')
  expect(form.queryByRole('button', { name: /nova 제거/ })).toBeNull()
  expect(search.hasAttribute('aria-activedescendant')).toBe(false)
  await key('ArrowDown')
  await key('Enter')
  expect(form.getByRole('button', { name: 'nova 제거' })).toBeTruthy()
})

/** Two Keepers, and `writer` on an order that is given. */
const withWriterOn = (revision: string, order: string, orders = ['main']) =>
  at(revision, { orders: orders.map((name) => makeOrder(name, [name === 'terra' ? terra : sol])), keepers: [makeKeeper('planner', 'main'), makeKeeper('writer', order)] })

/** Opens the form of an order for `writer` alone, with a model in it. */
async function orderForWriter() {
  act(() => { server.held.value = server.now = withWriterOn('r1', 'main', ['main', 'quick']) })
  await press(screen.getByRole('button', { name: /^writer/ }))
  await press(screen.getByRole('button', { name: '새 순서로 따로 정하기' }))
  const form = within(screen.getByTestId('models-new-order'))
  await press(form.getByRole('option', { name: /^terra/ }))
  return () => press(form.getByRole('button', { name: /^만들기/ }))
}

it('makes an order for one Keeper and moves the Keeper to it in one save', async () => {
  const make = await orderForWriter()
  server.saves(at('r2'))
  await make()
  expect(server.sent.map(({ changes }) => changes)).toMatchObject([[
    { change: 'set_order', order: 'terra', steps: [{ model: 'terra' }] },
    { change: 'assign', keepers: ['writer'], order: 'terra' },
  ]])
})

it('asks before it takes a Keeper off the order somebody else has moved it to meanwhile', async () => {
  const make = await orderForWriter()
  server.next(() => {
    server.now = withWriterOn('r2', 'quick', ['main', 'quick'])
    return { kind: 'moved_on' }
  })
  await make()
  expect(server.sent).toHaveLength(1)
  server.saves(withWriterOn('r3', 'terra', ['main', 'quick', 'terra']))
  await make()
  expect(server.sent.map(({ revision }) => revision)).toEqual(['r1', 'r2'])
})

it('takes back the order of one Keeper together with the move, and does not say then that the Keeper is on it', async () => {
  const make = await orderForWriter()
  const undo = [{ change: 'assign', keepers: ['writer'], order: null }, { change: 'remove_order', order: 'terra' }]
  server.saves(withWriterOn('r2', 'terra', ['main', 'quick', 'terra']), undo)
  await make()
  const saved = screen.getByTestId('models-undo').querySelector('p')?.textContent
  if (!saved) throw new Error('the save was not told')
  server.saves(withWriterOn('r3', 'main', ['main', 'quick']))
  await press(within(screen.getByTestId('models-undo')).getByRole('button', { name: /^되돌리기/ }))
  expect(server.sent[1]?.changes).toEqual(undo)
  expect(screen.getByTestId('models-undo').textContent).not.toContain(saved)
})

it('offers no order for one Keeper before there is a default one, which the server asks for', async () => {
  act(() => { server.held.value = server.now = at('r1', { orders: [], defaultOrder: null, keepers: [makeKeeper('writer', null)] }) })
  await press(screen.getByRole('button', { name: /^writer/ }))
  expect(screen.queryByRole('button', { name: '새 순서로 따로 정하기' })).toBeNull()
})

/** Opens the form that replaces a model, with a model on the right that its service does not list. */
async function replaceWithNova() {
  await press(screen.getByRole('button', { name: '모든 곳에서 모델 바꾸기' }))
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
  expect(save().hasAttribute('disabled')).toBe(true)
  await press(save())
  expect(server.sent).toHaveLength(0)
  await press(form.getByRole('radio', { name: '네' }))
  server.saves(at('r2'))
  await press(save())
  expect(server.sent[0]?.changes).toMatchObject([{ change: 'describe_model', tools_support: true }, { change: 'replace_model', model: 'sol' }])
})

it('previews the exact unverified allowance and sends it with a replacement', async () => {
  const { form, from, pickNova, save } = await replaceWithNova()
  await from('terra')
  await pickNova()
  await press(form.getByRole('radio', { name: '네' }))
  await press(form.getByRole('radio', { name: 'high' }))
  expect(form.getByTestId('models-effort-declaration').textContent).toContain('high')
  server.saves(at('r2'))
  await press(save())
  expect(server.sent[0]?.changes).toMatchObject([
    { change: 'describe_model', efforts: ['high'] },
    { change: 'replace_model', with: { effort: 'high' } },
  ])
})

it('adds a kept effort to a local allowance in the replacement form', async () => {
  const router = makeService('router', [makeAccount('r', 0)], {
    kind: 'API', offers: [makeOffer('nova', { described: true, efforts: ['high'], unverifiedEfforts: ['high'] })],
  })
  const stored = at('r2', { services: [router], orders: [makeOrder('main', [makeStep('router', 'old', { effort: 'medium' })])], jobs: [] })
  act(() => { server.held.value = server.now = stored })
  const { form, from, save } = await replaceWithNova()
  await from('old')
  await type(form.getByRole('combobox'), 'nova')
  await press(form.getByRole('option', { name: /nova/ }))
  expect(save().hasAttribute('disabled')).toBe(false)
  expect(form.getByTestId('models-effort-declaration').textContent).toContain('medium, high')
  server.saves(at('r3'))
  await press(save())
  expect(server.sent[0]?.changes).toMatchObject([
    { change: 'describe_model', efforts: ['medium', 'high'] }, { change: 'replace_model' },
  ])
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

it('says what a save took from an order, as one who saves while writing the size has not read it', async () => {
  act(() => { server.held.value = server.now = at('r1', { orders: [makeOrder('main', [sol], { window: 400_000 })] }) })
  const { form, from, pickNova, save } = await replaceWithNova()
  await from('sol')
  await pickNova()
  expect(save().hasAttribute('disabled')).toBe(true)
  await press(form.getByRole('radio', { name: '네' }))
  server.saves(at('r2'))
  await press(save())
  const said = screen.getByTestId('models-undo').textContent
  expect(said).toContain('400k')
  expect(said).toContain('128k')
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
