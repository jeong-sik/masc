import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { makeAccount, makeExample, makeService, makeSettings } from '../../../test-support/model-settings'
import { Body } from '../models-body'
import { ModelsContext, useModelsView } from '../models-view'
import type { Connections } from './connections-read'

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
  Element.prototype.scrollIntoView = vi.fn()
  vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ models: [] }), { headers: { 'Content-Type': 'application/json' } })))
})
afterEach(() => {
  cleanup()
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

it('opens the form of the first order where only the connected server knows its models', () => {
  const own = makeService('desk', [makeAccount('desk', 0, { billing: 'LOCAL', listsModels: true })], { kind: 'API' })
  server.begin({ ...withoutModel, services: [own] })
  render(html`<${Scene} />`)
  expect(screen.getByTestId('models-new-order')).toBeTruthy()
})

it('offers nothing to connect to somebody who may not change anything', () => {
  server.begin(withoutModel)
  render(html`<${Scene} mayChange=${false} />`)
  expect(screen.queryByTestId('models-first-connection')).toBeNull()
})
