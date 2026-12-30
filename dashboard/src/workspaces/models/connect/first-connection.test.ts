import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { makeAccount, makeExample, makeOffer, makeOrder, makeService, makeSettings, makeStep } from '../../../test-support/model-settings'
import { Body } from '../models-body'
import { modelsLine } from '../models-read'
import { ModelsContext, useModelsView } from '../models-view'
import type { Connections } from './connections-read'
import * as catalogue from './listed-models'

const { server } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../../test-support/model-line')
  const { makeSettings: makeFirst } = await import('../../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()) }
})
vi.mock('../models-read', async () => {
  const { createSaveLine } = await import('../save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => server.reread() }, rereadSettings: server.reread, storedSettings: server.stored }
})
vi.mock('./connections-read', async (original) => ({
  ...await original<typeof import('./connections-read')>(),
  fetchConnections: async () => ok<Connections>({ found: [], services: [], ownServer: { label: 'My server', connected: 0 } }),
}))

beforeEach(() => {
  modelsLine.clear()
  Element.prototype.scrollIntoView = vi.fn()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const { pathname } = new URL(input instanceof Request ? input.url : input, document.baseURI)
    switch (pathname) {
      case '/api/v1/setup/host-accounts/unused': return Response.json({ accounts: [] })
      case '/api/v1/runtime/models/listed': {
        const { account, listing_id, expected_revision } = JSON.parse(String(init?.body))
        return Response.json({ ok: true, account, listing_id, source_revision: expected_revision, models: [] })
      }
      default: throw new Error(`Unexpected request to ${pathname}`)
    }
  }))
})
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const withoutModel = makeSettings({ running: false, defaultOrder: null })

function Scene({ mayChange = true }: { readonly mayChange?: boolean }) {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange, isBehind: false, onNavigate: () => {} })
  return html`<section className="mdl"><${ModelsContext.Provider} value=${view}><${Body} /><//></section>`
}
const orders = () => screen.queryByRole('heading', { name: '모델 순서' })

it('has what there is to connect on the page of a workspace without a model, until the person puts it away', async () => {
  server.begin(withoutModel)
  render(html`<${Scene} />`)
  const list = screen.getByTestId('models-first-connection')
  await within(list).findByRole('button', { name: /내 서버/ })
  const done = () => within(list).queryByRole('button', { name: '완료' })
  expect([orders(), done()]).toEqual([null, null])

  // What came of the first connection is said there, so it stays once there is a model.
  act(() => { server.held.value = server.now = makeExample({ revision: 'r2' }) })
  expect(orders()).not.toBeNull()
  const button = done()
  if (!button) throw new Error('nothing puts it away')
  fireEvent.click(button)
  expect(screen.queryByTestId('models-first-connection')).toBeNull()
  expect(document.activeElement).toBe(screen.getByRole('button', { name: '모델 계정 연결' }))
})

const own = makeService('desk', [makeAccount('desk', 0, { billing: 'LOCAL', listsModels: true })], { kind: 'API' })

async function openOwnServer(service = own) {
  server.begin({ ...withoutModel, services: [service] })
  await act(async () => { render(html`<${Scene} />`) })
  return within(screen.getByTestId('models-new-order'))
}

it('asks the account on demand, then saves the first order after a failed lookup and a retry', async () => {
  const list = vi.spyOn(catalogue, 'listModels')
    .mockResolvedValueOnce({ kind: 'failed', message: 'server busy' })
    .mockResolvedValueOnce({ kind: 'listed', models: [
      { model: 'nova', window: 128_000, takesTools: true, takesImages: false, efforts: [], thinkingSwitch: false },
    ] })
  const form = await openOwnServer()
  const more = () => form.getByRole('option', { name: /계정에서 더 찾기/ })
  const noMatch = () => form.queryByText('맞는 모델이 없습니다.')
  expect(list).not.toHaveBeenCalled()
  expect(noMatch()).toBeNull()
  fireEvent.click(more())
  expect(list).toHaveBeenCalledWith('desk', withoutModel.revision, expect.any(AbortSignal))
  expect(noMatch()).toBeNull()
  await within(form.getByRole('listbox')).findByText('server busy')
  expect(noMatch()).toBeNull()
  expect(server.sent).toHaveLength(0)

  fireEvent.click(more())
  fireEvent.click(await form.findByRole('option', { name: /^nova/ }))
  expect(list).toHaveBeenCalledTimes(2)
  await saveFirstOrder(own)
})

it.each([false, true])('requires a new choice after changing settings (restored %s)', async (restored) => {
  const offer = { model: 'nova', window: 8192, takesTools: true, takesImages: false, efforts: [], thinkingSwitch: false }
  vi.spyOn(catalogue, 'listModels')
    .mockResolvedValueOnce({ kind: 'listed', models: [offer] })
    .mockResolvedValueOnce({ kind: 'listed', models: [{ ...offer, window: 128_000 }] })
  const form = await openOwnServer()
  const choose = async () => {
    fireEvent.click(form.getByRole('option', { name: /계정에서 더 찾기/ }))
    fireEvent.click(await form.findByRole('option', { name: /^nova/ }))
  }
  await choose()
  await act(async () => {
    server.held.value = server.now = { ...withoutModel, services: [own], revision: 'new' }
  })
  expect(form.getByRole('alert')).toBeTruthy()
  await act(async () => { fireEvent.submit(form.getByTestId('models-step-editor')) })
  expect(server.sent).toHaveLength(0)
  if (restored) {
    await act(async () => { server.held.value = server.now = { ...withoutModel, services: [own] } })
    await act(async () => { fireEvent.submit(form.getByTestId('models-step-editor')) })
    expect(server.sent).toHaveLength(0)
  }
  fireEvent.click(form.getByRole('button', { name: /nova 제거/ }))
  await choose()
  await saveFirstOrder(own)
  expect(server.sent[0]?.revision).toBe(restored ? withoutModel.revision : 'new')
})

async function saveFirstOrder(service: typeof own) {
  const form = within(screen.getByTestId('models-new-order'))
  const nova = makeOffer('nova', { window: 128_000, takesImages: false, efforts: [], described: true })
  server.saves(makeSettings({
    revision: 'r2',
    services: [{ ...service, offers: [nova] }],
    orders: [makeOrder('main', [makeStep('desk', 'nova', { window: nova.window })], { answersNow: { step: 0, account: 'desk' } })],
  }))
  await act(async () => { fireEvent.click(form.getByRole('button', { name: /^만들기/ })) })
  expect(server.sent).toMatchObject([{ changes: [
    { change: 'describe_model', service: 'desk', model: 'nova', max_context: 128_000, tools_support: true },
    { change: 'set_order', order: 'main', steps: [{ service: 'desk', model: 'nova' }] },
    { change: 'set_default', order: 'main' },
  ] }])
}

it('shows an empty list only when the account returns one and still accepts a typed model', async () => {
  const form = await openOwnServer()
  fireEvent.click(form.getByRole('option', { name: /계정에서 더 찾기/ }))
  await within(form.getByRole('listbox')).findByText('이 계정에서 받은 모델 목록이 비어 있습니다.')
  expect(form.queryByText('맞는 모델이 없습니다.')).toBeNull()
  expect(form.queryAllByRole('option')).toHaveLength(0)
  fireEvent.change(form.getByRole('combobox'), { target: { value: 'nova' } })
  expect(form.getByRole('option', { name: /desk/ })).toBeTruthy()
  expect(server.sent).toHaveLength(0)
})

it('saves a typed name and context without asking a server that has no catalogue', async () => {
  const list = vi.spyOn(catalogue, 'listModels')
  const manual = makeService('desk', [
    makeAccount('desk', 0, { billing: 'LOCAL', listsModels: false }),
  ], { kind: 'API' })
  const form = await openOwnServer(manual)
  expect(form.queryAllByRole('option')).toHaveLength(0)
  expect(form.queryByText('맞는 모델이 없습니다.')).toBeNull()
  const input = form.getByRole('combobox')
  fireEvent.change(input, { target: { value: 'nova' } })
  expect(form.getByRole('option', { name: /desk/ })).toBeTruthy()
  fireEvent.change(input, { target: { value: '' } })
  expect(form.queryAllByRole('option')).toHaveLength(0)
  expect(server.sent).toHaveLength(0)
  fireEvent.change(input, { target: { value: 'nova 128k' } })
  fireEvent.click(form.getByRole('option', { name: /desk/ }))
  const tools = within(form.getByRole('radiogroup', { name: '도구를 사용하는 모델입니까?' }))
  const attempt = () => fireEvent.click(form.getByRole('button', { name: /^만들기/ }))
  attempt()
  expect(server.sent).toHaveLength(0)
  fireEvent.click(tools.getByRole('radio', { name: '아니요' }))
  attempt()
  expect(server.sent).toHaveLength(0)
  fireEvent.click(tools.getByRole('radio', { name: '네' }))
  await saveFirstOrder(manual)
  expect(list).not.toHaveBeenCalled()
})

it('offers nothing to connect to somebody who may not change anything', () => {
  server.begin(withoutModel)
  render(html`<${Scene} mayChange=${false} />`)
  expect(screen.queryByTestId('models-first-connection')).toBeNull()
})
