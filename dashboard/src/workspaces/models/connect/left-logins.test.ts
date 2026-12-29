// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../../core/auth'
import { html } from '../../../lib/html'
import { ok } from '../../../lib/result'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { fakeLineServer } from '../../../test-support/model-line'
import { makeExample } from '../../../test-support/model-settings'
import { ModelsContext, useModelsView } from '../models-view'
import { createSaveLine } from '../save-line'
import { openConnectSession, type ConnectSession } from './connect-session'
import type { Connections, Found } from './connections-read'
import { LeftLogins } from './left-logins'
import { LoginRemoval } from './login-removal'

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
const folder = (client: string, id: string, account: object) => ({ client, account_id: id, modified_at: '2026-12-01T03:00:00Z', account })
const UNREAD = { state: 'not_read', cause: 'source_unavailable' }
const offered: Found = { service: 'codex', label: 'Codex', way: { kind: 'kept_login', id: 'k1' }, login: 'ada@example.test', sameLoginAs: [] }

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf' })
  Element.prototype.scrollIntoView = vi.fn()
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

function Scene({ session, query }: { readonly session: ConnectSession; readonly query: string }) {
  const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
  const { connections } = session.look.value
  return connections && html`<${ModelsContext.Provider} value=${view}><${LeftLogins} session=${session} connections=${connections} query=${query} /><//>`
}

async function open(query = '') {
  const settings = fakeLineServer(makeExample())
  const session = openConnectSession({
    stored: settings.stored, reread: settings.reread, save: settings.save, line: createSaveLine(settings),
    connect: vi.fn(), replaceKey: vi.fn(), say: vi.fn(), check: vi.fn(), signIn: vi.fn(),
  }, async () => ok<Connections>({ found: [offered], services: [], ownServer: null }))
  await session.lookAgain()
  return render(html`<${Scene} session=${session} query=${query} />`)
}
const unfold = async () => { fireEvent.click(await screen.findByRole('button', { name: /^쓰지 않는 로그인 폴더 \d+개 보기$/ })) }
const rows = () => screen.queryAllByTestId('connect-left').map((row) => row.textContent ?? '')

it('lists the login folders the window does not offer on demand, and removes one once it was asked', async () => {
  let folders = [folder('codex', 'k1', { state: 'read', email: 'ada@example.test', plan: [] }), folder('codex', 'k2', UNREAD), folder('claude', 'k3', { state: 'read', email: 'bo@example.test', plan: [] })]
  const removed: unknown[] = []
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    if (!String(url).includes('/logins/remove')) return json({ accounts: folders })
    removed.push(JSON.parse(String(init?.body)))
    folders = folders.filter(({ account_id: id }) => id !== 'k2')
    return json({ ok: true })
  }))
  await open()
  expect(await screen.findByRole('button', { name: '쓰지 않는 로그인 폴더 2개 보기' })).toBeTruthy()
  expect(rows()).toEqual([])
  await unfold()
  expect(rows()).toHaveLength(2)
  expect(rows()[0]).toContain('로그인한 사람을 알 수 없습니다')
  expect(rows()[1]).toContain('bo@example.test')

  const [row] = screen.getAllByTestId('connect-left')
  if (!row) throw new Error('no folder')
  fireEvent.click(within(row).getByRole('button', { name: /^로그인 삭제/ }))
  expect(row.textContent).toContain('이 컴퓨터에 남은 codex 로그인 폴더를 삭제합니다.')
  expect(removed).toEqual([])
  fireEvent.click(within(row).getByRole('button', { name: /^삭제/ }))
  await waitFor(() => { expect(rows()).toHaveLength(1) })
  expect(removed).toEqual([{ service: 'codex', kept_login: 'k2' }])
})

it('says that the folders could not be read, reads them again, and shows nothing where every one is offered above', async () => {
  const answer = vi.fn(async () => json({ error: 'locked' }, 503))
  vi.stubGlobal('fetch', answer)
  const { container } = await open()
  const again = async () => within(await screen.findByRole('alert')).getByRole('button', { name: '다시 불러오기' })
  await again()
  answer.mockImplementation(async () => json({ accounts: [folder('codex', 'k1', { state: 'read', email: 'ada@example.test', plan: [] })] }))
  fireEvent.click(await again())
  await waitFor(() => { expect(screen.queryByRole('alert')).toBeNull() })
  expect(container.textContent).toBe('')
})

it('blocks double-submit, disables keep while removing, prevents repeated Enter, and drops late replies after unmount in LoginRemoval', async () => {
  let finishRemove: (() => void) | null = null
  const removeCalls: unknown[] = []
  vi.stubGlobal('fetch', vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
    removeCalls.push(JSON.parse(String(init?.body)))
    return await new Promise<Response>((resolve) => {
      finishRemove = () => resolve(json({ ok: true }))
    })
  }))

  const onRemoved = vi.fn()
  const onLook = vi.fn()
  const onKeep = vi.fn()
  function Harness() {
    const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
    return html`<${ModelsContext.Provider} value=${view}>
      <${LoginRemoval} found=${offered} id="k2" onRemoved=${onRemoved} onLook=${onLook} onKeep=${onKeep} />
    <//>`
  }
  const rendered = render(html`<${Harness} />`)
  const removeBtn = screen.getByRole('button', { name: /^삭제/ })
  const keepBtn = screen.getByRole('button', { name: '그대로 두기' })

  const repeatEnter = new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true, cancelable: true })
  removeBtn.dispatchEvent(repeatEnter)
  expect(repeatEnter.defaultPrevented).toBe(true)

  // Two synchronous clicks fire only a single remove request and disable 그대로 두기.
  fireEvent.click(removeBtn)
  fireEvent.click(removeBtn)
  await waitFor(() => expect(finishRemove).not.toBeNull())
  expect(removeCalls).toHaveLength(1)
  expect(keepBtn.getAttribute('aria-disabled')).toBe('true')
  fireEvent.click(keepBtn)
  expect(onKeep).not.toHaveBeenCalled()

  // Unmounting mid-flight suppresses onRemoved/onLook when the late answer arrives.
  rendered.unmount()
  await act(async () => {
    finishRemove!()
    await Promise.resolve()
    await Promise.resolve()
  })
  expect(onRemoved).not.toHaveBeenCalled()
  expect(onLook).not.toHaveBeenCalled()
})
