// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { App } from './app'
import { authSession, resetAuthStateForTests } from './core/auth'
import { resetObserverStateForTests } from './core/observer'
import { html } from './lib/html'
import { ROUTE } from './routes/paths'
import { resetRouterForTests } from './routes/router'
import {
  dismissShellToast,
  historicalIncidents,
  openInspectDrawer,
  pendingAsks,
  resetShellStateForTests,
  shellToasts,
  toggleNotificationsOverlay,
} from './shell/shell-state'
import { makePendingAsk } from './test-support/pending-ask'
import { makeSignedInSession } from './test-support/auth-session'
import { closeDocumentPageViewer, openDocumentPageViewer } from './workspaces/knowledge/document-page-viewer-state'
import { resetWorkspaceRegistryForTests, WORKSPACE_LOADERS } from './workspaces/registry'

// A page that stays open while a newer dashboard comes in asks for files that are gone.
const { gone } = vi.hoisted(() => ({ gone: () => { throw new TypeError('Failed to fetch dynamically imported module') } }))
vi.mock('./shell/command-palette', gone)
vi.mock('./shell/shortcut-help-modal', gone)
vi.mock('./shell/fast-approval-strip', gone)
vi.mock('./components/primitives/quick-peek-drawer', gone)
vi.mock('./workspaces/knowledge/document-page-viewer', gone)

let isServerAway: boolean

beforeEach(() => {
  resetAuthStateForTests()
  resetObserverStateForTests()
  resetRouterForTests(ROUTE.account)
  resetShellStateForTests()
  resetWorkspaceRegistryForTests()
  isServerAway = false
  window.location.hash = `#${ROUTE.account}`
  vi.spyOn(console, 'error').mockImplementation(() => {})
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
    if (isServerAway && String(input).endsWith('/health/ready')) throw new TypeError('Failed to fetch')
    return Response.json({ ready: true, account_mode: 'Multi_account' })
  })
  vi.spyOn(WORKSPACE_LOADERS.account, 'load').mockResolvedValue({ default: () => html`<textarea></textarea>` })
})

afterEach(() => {
  cleanup()
  closeDocumentPageViewer()
  resetShellStateForTests()
  vi.restoreAllMocks()
})

const press = (key: string, ctrlKey = false) => { fireEvent.keyDown(document, { key, ctrlKey }) }
const openPart = async (open: () => void) => {
  render(html`<${App} />`)
  const box = await screen.findByRole<HTMLTextAreaElement>('textbox')
  box.value = 'half a sentence'
  await act(async () => open())
  await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
  return box
}

const PARTS: readonly (readonly [string, () => void])[] = [
  ['the palette', () => press('k', true)],
  ['the shortcuts', () => press('?')],
  ['the queue', () => {
    // Only a member can request the lazy queue drawer whose load fails here.
    authSession.value = makeSignedInSession({ role: 'worker' })
    press('t', true)
  }],
  ['the incidents', () => press('i')],
  ['the notifications', toggleNotificationsOverlay],
  ['a record', () => openInspectDrawer({ title: 'record', kind: 'record', data: {} })],
  ['a document', () => openDocumentPageViewer({
    id: 'att', attachment_id: 'att', sha256: 'att', url: '/att', mime_type: 'application/pdf', kind: 'document', bytes: 1,
  })],
  ['the strip of what waits', () => { pendingAsks.value = [makePendingAsk()] }],
]

it.each(PARTS)('keeps the screen, and what is written there, when %s cannot be loaded', async (_part, open) => {
  const reload = vi.spyOn(window.location, 'reload').mockImplementation(() => {})
  const box = await openPart(open)
  expect(box.isConnected).toBe(true)
  expect(box.value).toBe('half a sentence')

  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  expect(reload).toHaveBeenCalledTimes(1)
})

it('says it once, however many parts are tried', async () => {
  await openPart(() => press('k', true))
  await act(async () => press('?'))
  await act(async () => press('i'))
  expect(shellToasts.value).toHaveLength(1)
})

it('tries the strip again when something else waits', async () => {
  const ask = makePendingAsk()
  await openPart(() => { pendingAsks.value = [ask] })
  dismissShellToast(shellToasts.value[0]!.id)
  await act(async () => { pendingAsks.value = [ask, makePendingAsk({ askId: 'another' })] })
  await vi.waitFor(() => expect(shellToasts.value).toHaveLength(1))
})

it('keeps the title of a record out of the incidents, which the next account can read', async () => {
  await openPart(() => openInspectDrawer({ title: 'the plan of A', kind: 'record', data: {} }))
  expect(JSON.stringify(historicalIncidents.value)).not.toContain('the plan of A')
})

it('offers no reload while the server is away', async () => {
  isServerAway = true
  await openPart(() => press('k', true))
  expect(screen.queryByRole('button', { name: '새로고침' })).toBeNull()
})
