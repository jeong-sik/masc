import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { makeAccount, makeService, makeSettings } from '../../../test-support/model-settings'
import type { ModelSettings } from '../model-types'
import { ModelsContext, useModelsView } from '../models-view'
import { ConnectWindow } from './connect-window'
import type { ConnectableService, Connections } from './connections-read'
import { closeConnect, openConnect } from './opening'

const { server, computer } = await vi.hoisted(async () => {
  const { fakeLineServer } = await import('../../../test-support/model-line')
  const { makeSettings: makeFirst } = await import('../../../test-support/model-settings')
  return { server: fakeLineServer(makeFirst()), computer: { look: vi.fn() } }
})
vi.mock('../models-read', async () => {
  const { createSaveLine } = await import('../save-line')
  return { modelsLine: createSaveLine(server), modelsRead: { refresh: () => Promise.resolve() }, rereadSettings: server.reread, storedSettings: server.stored }
})
vi.mock('./connections-read', async (original) => ({ ...await original<typeof import('./connections-read')>(), fetchConnections: computer.look }))

beforeEach(() => {
  Element.prototype.scrollIntoView = vi.fn()
  vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ accounts: [] }), { headers: { 'Content-Type': 'application/json' } })))
})
afterEach(() => {
  cleanup()
  closeConnect()
  vi.unstubAllGlobals()
})

const at = (revision: string, over: Partial<ModelSettings> = {}): ModelSettings =>
  makeSettings({ revision, services: [makeService('claude-code', [makeAccount('home', 0)], { label: 'Claude Code' })], ...over })
const claude: ConnectableService = {
  service: 'claude-code', label: 'Claude Code', billing: 'SUBSCRIPTION', way: { kind: 'login' }, installed: true, misdirectedAccounts: [],
  page: 'https://example.test/install', connected: 1, takesAnother: true, suggested: null, offers: [],
}

function Scene() {
  const view = useModelsView({ stored: server.held.value, now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  return html`<${ModelsContext.Provider} value=${view}><${ConnectWindow} /><//>`
}

it('lets the account in again once the file with its corrected command is read in', async () => {
  server.begin(at('r1', { changedRevision: 'corrected' }))
  // The server goes by the file it has read, and not by the one on disk.
  computer.look.mockImplementation(async () => ok<Connections>({
    found: [], services: [{ ...claude, misdirectedAccounts: server.now.revision === 'r1' ? ['home'] : [] }], ownServer: null,
  }))
  openConnect('claude-code', 'home')
  render(html`<${Scene} />`)
  await screen.findByTestId('connect-misdirected')
  const signInAgain = () => screen.queryByRole('button', { name: '다시 로그인' })
  expect(signInAgain()).toBeNull()

  server.saves(at('r2'))
  const band = screen.getByRole('alert')
  const reload = screen.getByRole('button', { name: '다시 불러오기' })
  expect(band.contains(reload)).toBe(false)
  await act(async () => { fireEvent.click(reload) })
  await vi.waitFor(() => { expect(screen.queryByTestId('connect-misdirected')).toBeNull() })
  expect(signInAgain()).not.toBeNull()
  expect(server.sent).toEqual([{ revision: 'corrected', changes: [] }])
})
