// @vitest-environment jsdom
import { useEffect } from 'react'
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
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
import { createLoginRemovalGuard } from './kept-logins'
import { LoginRemoval } from './login-removal'

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
const folder = (client: string, id: string, account: object) => ({ client, account_id: id, modified_at: '2026-12-01T03:00:00Z', account })
const UNREAD = { state: 'not_read', cause: 'source_unavailable' }
const removedFolder = (kept_login: string) => ({ ok: true, removed: 'account_home', service: 'codex', kept_login })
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
  useEffect(() => session.close, [session])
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
    return json(removedFolder('k2'))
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

it('does not send a second removal after closing and reopening the connect window', async () => {
  let reply: ((response: Response) => void) | undefined
  const remove = vi.fn(() => new Promise<Response>(resolve => { reply = resolve }))
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) => {
    if (String(url).includes('/logins/remove')) return remove()
    return json({ accounts: [folder('codex', 'k2', UNREAD)] })
  }))
  const row = () => within(screen.getByTestId('connect-left'))
  const openRemoval = () => fireEvent.click(row().getByRole('button', { name: /^로그인 삭제/ }))

  const firstWindow = await open()
  await unfold()
  openRemoval()
  fireEvent.click(row().getByRole('button', { name: '삭제' }))
  await waitFor(() => expect(remove).toHaveBeenCalledTimes(1))
  firstWindow.unmount()

  await open()
  await unfold()
  openRemoval()
  const pending = row().getByRole('button', { name: '삭제하는 중' })
  expect(pending.getAttribute('aria-disabled')).toBe('true')
  fireEvent.click(pending)
  expect(remove).toHaveBeenCalledTimes(1)

  await act(async () => { reply?.(json({ ok: true })) })
  await row().findByText(/폴더가 삭제됐는지 확인할 수 없습니다/)
  fireEvent.click(row().getByRole('button', { name: '목록 새로고침' }))
  expect(await row().findByRole('button', { name: '삭제' })).toBeTruthy()
  expect(remove).toHaveBeenCalledTimes(1)
})

it('keeps deletion blocked across confirmation close and reopen until a successful read', async () => {
  const folders = { accounts: [folder('codex', 'k2', UNREAD)] }
  const failReads: (() => void)[] = []
  let holdRead = false
  const remove = vi.fn(async () => json({ ok: true }))
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL) => {
    if (String(url).includes('/logins/remove')) return remove()
    if (!holdRead) return json(folders)
    return new Promise<Response>(resolve => { failReads.push(() => resolve(json({ error: 'locked' }, 503))) })
  }))
  await open()
  await unfold()
  const row = () => within(screen.getByTestId('connect-left'))
  const openRemoval = () => fireEvent.click(row().getByRole('button', { name: /^로그인 삭제/ }))
  openRemoval()
  holdRead = true
  fireEvent.click(row().getByRole('button', { name: /^삭제/ }))
  await row().findByText(/폴더가 삭제됐는지 확인할 수 없습니다/)
  await waitFor(() => expect(failReads).toHaveLength(2))
  fireEvent.click(row().getByRole('button', { name: '닫기' }))
  openRemoval()
  expect(row().queryByRole('button', { name: /^삭제/ })).toBeNull()
  expect(remove).toHaveBeenCalledTimes(1)
  await act(async () => { for (const fail of failReads) fail() })
  const reload = await screen.findByRole('button', { name: '다시 불러오기' })
  expect(remove).toHaveBeenCalledTimes(1)
  holdRead = false
  fireEvent.click(reload)
  await screen.findByTestId('connect-left')
  openRemoval()
  expect(row().getByRole('button', { name: /^삭제/ })).toBeTruthy()
})

it('says that the folders could not be read, reads them again, and shows nothing where every one is offered above', async () => {
  const answer = vi.fn(async () => json({ error: 'locked' }, 503))
  vi.stubGlobal('fetch', answer)
  const { container } = await open()
  const alert = await screen.findByRole('alert')
  expect(alert.textContent).toContain('남은 로그인 폴더를 읽지 못했습니다.')
  const again = screen.getByRole('button', { name: '다시 불러오기' })
  expect(again.closest('[role="alert"]')).toBeNull()
  answer.mockImplementation(async () => json({ accounts: [folder('codex', 'k1', { state: 'read', email: 'ada@example.test', plan: [] })] }))
  fireEvent.click(again)
  await waitFor(() => { expect(screen.queryByRole('alert')).toBeNull() })
  expect(container.textContent).toBe('')
})

it.each([
  [404, { error: 'missing' }], [503, { error: 'cleanup interrupted' }],
  [200, { ok: true }], [200, { ...removedFolder('k1'), ok: false }],
  [200, removedFolder('other')], [200, { ...removedFolder('k1'), service: 'claude-code' }],
  [200, { ...removedFolder('k1'), error: 'failed' }], [202, removedFolder('k1')],
] as const)('keeps the row until a matching deletion is confirmed (%s, %j)', async (status, reply) => {
  const remove = vi.fn(async () => json(reply, status))
  vi.stubGlobal('fetch', remove)
  const onRemoved = vi.fn()
  const onLook = vi.fn()
  function Harness() {
    const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
    return html`<${ModelsContext.Provider} value=${view}>
      <${LoginRemoval} found=${offered} guard=${createLoginRemovalGuard()} onRemoved=${onRemoved} onLook=${onLook} onKeep=${vi.fn()} />
    <//>`
  }
  render(html`<${Harness} />`)
  fireEvent.click(screen.getByRole('button', { name: /^삭제/ }))
  await waitFor(() => expect(onLook).toHaveBeenCalledTimes(1))
  expect(onRemoved).not.toHaveBeenCalled()
  expect(screen.queryByRole('button', { name: /^삭제/ })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: /목록 새로고침/ }))
  expect(onLook).toHaveBeenCalledTimes(2)
  expect(remove).toHaveBeenCalledTimes(1)
})

it('blocks double-submit, disables keep while removing, prevents repeated Enter, calls onLook after row unmount while epoch matches, and drops stale epoch replies', async () => {
  let finishRemove: (() => void) | null = null
  const removeCalls: unknown[] = []
  vi.stubGlobal('fetch', vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
    const written = JSON.parse(String(init?.body)) as { readonly kept_login: string }
    removeCalls.push(written)
    return await new Promise<Response>((resolve) => {
      finishRemove = () => resolve(json(removedFolder(written.kept_login)))
    })
  }))

  const onRemoved = vi.fn()
  const onLook = vi.fn()
  const onKeep = vi.fn()
  function Harness() {
    const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
    return html`<${ModelsContext.Provider} value=${view}>
      <${LoginRemoval} found=${{ ...offered, way: { kind: 'kept_login', id: 'k2' } }} guard=${createLoginRemovalGuard()} onRemoved=${onRemoved} onLook=${onLook} onKeep=${onKeep} />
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

  // Unmounting the row mid-flight still refreshes via onLook() on success in the same epoch,
  // while suppressing mounted-only onRemoved().
  rendered.unmount()
  await act(async () => {
    finishRemove!()
    await new Promise((r) => setTimeout(r, 0))
  })
  await waitFor(() => expect(onLook).toHaveBeenCalledTimes(1))
  expect(onRemoved).not.toHaveBeenCalled()

  // Advancing sessionEpoch before the reply arrives suppresses onLook() as well.
  finishRemove = null
  const onRemoved2 = vi.fn()
  const onLook2 = vi.fn()
  function Harness2() {
    const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
    return html`<${ModelsContext.Provider} value=${view}>
      <${LoginRemoval} found=${{ ...offered, way: { kind: 'kept_login', id: 'k3' } }} guard=${createLoginRemovalGuard()} onRemoved=${onRemoved2} onLook=${onLook2} onKeep=${vi.fn()} />
    <//>`
  }
  const rendered2 = render(html`<${Harness2} />`)
  fireEvent.click(screen.getByRole('button', { name: /^삭제/ }))
  await waitFor(() => expect(finishRemove).not.toBeNull())
  rendered2.unmount()
  bumpSessionEpoch()
  await act(async () => {
    finishRemove!()
    await new Promise((r) => setTimeout(r, 0))
  })
  expect(onRemoved2).not.toHaveBeenCalled()
  expect(onLook2).not.toHaveBeenCalled()
})

it('refreshes LeftLogins after row collapse unmount, and avoids zombie fetches after LeftLogins unmount and session close while still rereading settings', async () => {
  let folders = [
    folder('codex', 'k1', { state: 'read', email: 'ada@example.test', plan: [] }),
    folder('codex', 'k2', UNREAD),
    folder('claude', 'k3', { state: 'read', email: 'bo@example.test', plan: [] }),
  ]
  let unusedReads = 0
  let finishRemove: (() => void) | null = null
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
    if (!String(url).includes('/logins/remove')) {
      unusedReads += 1
      return json({ accounts: folders })
    }
    const body = JSON.parse(String(init?.body)) as { readonly kept_login: string }
    return await new Promise<Response>((resolve) => {
      finishRemove = () => {
        folders = folders.filter(({ account_id: id }) => id !== body.kept_login)
        resolve(json(removedFolder(body.kept_login)))
      }
    })
  }))

  const settings = fakeLineServer(makeExample())
  const reread = vi.fn(settings.reread)
  const fetchConnectionsMock = vi.fn(async () => ok<Connections>({ found: [offered], services: [], ownServer: null }))
  const session = openConnectSession({
    stored: settings.stored, reread, save: settings.save, line: createSaveLine(settings),
    connect: vi.fn(), replaceKey: vi.fn(), say: vi.fn(), check: vi.fn(), signIn: vi.fn(),
  }, fetchConnectionsMock)
  await session.lookAgain()
  const rendered = render(html`<${Scene} session=${session} query="" />`)

  // Part 1: Collapse LeftLogins while k2 removal is in flight -> row unmounts, list still refreshes on settle.
  expect(await screen.findByRole('button', { name: '쓰지 않는 로그인 폴더 2개 보기' })).toBeTruthy()
  await unfold()
  const [firstRow] = screen.getAllByTestId('connect-left')
  fireEvent.click(within(firstRow!).getByRole('button', { name: /^로그인 삭제/ }))
  fireEvent.click(within(firstRow!).getByRole('button', { name: /^삭제/ }))
  await waitFor(() => expect(finishRemove).not.toBeNull())
  fireEvent.click(screen.getByRole('button', { name: '쓰지 않는 로그인 폴더 접기' }))
  expect(rows()).toEqual([])
  await act(async () => { finishRemove!() })
  expect(await screen.findByRole('button', { name: '쓰지 않는 로그인 폴더 1개 보기' })).toBeTruthy()

  // Part 2: Unmount LeftLogins + close ConnectSession while k3 removal is in flight ->
  // server.reread() still runs behind the closed modal, but no zombie LeftLogins or ConnectSession fetches start.
  finishRemove = null
  await unfold()
  const [remainingRow] = screen.getAllByTestId('connect-left')
  fireEvent.click(within(remainingRow!).getByRole('button', { name: /^로그인 삭제/ }))
  fireEvent.click(within(remainingRow!).getByRole('button', { name: /^삭제/ }))
  await waitFor(() => expect(finishRemove).not.toBeNull())

  rendered.unmount()
  session.close()
  const unusedBefore = unusedReads
  const connBefore = fetchConnectionsMock.mock.calls.length
  const rereadBefore = reread.mock.calls.length
  await act(async () => {
    finishRemove!()
    await new Promise((r) => setTimeout(r, 0))
  })
  await waitFor(() => expect(reread.mock.calls.length).toBe(rereadBefore + 1))
  expect(unusedReads).toBe(unusedBefore)
  expect(fetchConnectionsMock.mock.calls.length).toBe(connBefore)
})

it('calls onLook after row unmount for in_use and unheard, and skips onLook for failed or stale epoch', async () => {
  type Settle = { readonly ok: true; readonly response: Response } | { readonly ok: false; readonly error: Error }
  const cases: readonly { readonly label: string; readonly outcome: Settle; readonly bumpEpoch?: boolean; readonly expectsLook: boolean }[] = [
    { label: '409 in_use', outcome: { ok: true, response: json({ error: 'in use' }, 409) }, expectsLook: true },
    { label: 'network unheard', outcome: { ok: false, error: new TypeError('Failed to fetch') }, expectsLook: true },
    { label: '403 failed', outcome: { ok: true, response: json({ error: 'forbidden' }, 403) }, expectsLook: false },
    { label: '409 in_use after epoch bump', outcome: { ok: true, response: json({ error: 'in use' }, 409) }, bumpEpoch: true, expectsLook: false },
  ]

  for (const testCase of cases) {
    let settle: ((outcome: Settle) => void) | null = null
    vi.stubGlobal('fetch', vi.fn(async () => await new Promise<Response>((resolve, reject) => {
      settle = (outcome) => (outcome.ok ? resolve(outcome.response) : reject(outcome.error))
    })))
    const onRemoved = vi.fn()
    const onLook = vi.fn()
    function CaseHarness() {
      const view = useModelsView({ stored: makeExample(), now: 0, mayChange: true, isBehind: false, onNavigate: () => {} })
      return html`<${ModelsContext.Provider} value=${view}>
        <${LoginRemoval} found=${offered} guard=${createLoginRemovalGuard()} onRemoved=${onRemoved} onLook=${onLook} onKeep=${vi.fn()} />
      <//>`
    }
    const rendered = render(html`<${CaseHarness} />`)
    fireEvent.click(screen.getByRole('button', { name: /^삭제/ }))
    await waitFor(() => expect(settle).not.toBeNull())
    rendered.unmount()
    if (testCase.bumpEpoch) bumpSessionEpoch()
    await act(async () => {
      settle!(testCase.outcome)
      await new Promise((r) => setTimeout(r, 0))
    })
    if (testCase.expectsLook) {
      await waitFor(() => expect(onLook).toHaveBeenCalledTimes(1))
    } else {
      expect(onLook).not.toHaveBeenCalled()
    }
    expect(onRemoved).not.toHaveBeenCalled()
  }
})
