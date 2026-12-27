// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { rereadMountedViews, resetObserverStateForTests } from '../../core/observer'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { ROUTE } from '../../routes/paths'
import { ACCOUNT_SUBROUTES, resolveRoute, ROUTE_MANIFEST, WORKSPACE_NAV } from '../../routes/router'
import { buildPaletteCommands } from '../../shell/command-palette'
import { AccountWorkspace } from './index'
import { allKindsPage, CHANGE_WIRE_BY_KIND, LOCAL_OPERATOR_AUTHOR, wireEntry, wirePage } from './changes.test-fixture'
import { LOCAL_OPERATOR_WORDS, formatUtcTime } from './words'

const AUTH_METHODS = { google: true, github: true, local_operator: false } as const

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function urlOf(input: RequestInfo | URL): string {
  return typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
}

const EMPTY_TEXT = '접근을 바꾼 기록이 아직 없습니다.'
const OLDER_TEXT = '이보다 오래된 기록은 서버의 authz.jsonl에 있습니다'

describe('Account → 접근 변경 tab', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    viewportWidth.value = 1280
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.restoreAllMocks()
  })

  function signIn(role: 'admin' | 'worker'): void {
    authSession.value = makeSignedInSession({
      accountId: role === 'admin' ? 'u-admin-1' : 'u-worker-1',
      displayName: role === 'admin' ? 'Admin One' : 'Worker One',
      role,
      csrfToken: 'csrf-changes',
      authMethods: AUTH_METHODS,
    })
  }

  async function mountTab(): Promise<void> {
    await act(async () => {
      render(routed(AccountWorkspace, { subroute: 'changes', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
  }

  const rowSeqs = () => Array.from(container.querySelectorAll('[data-change-seq]')).map((row) => row.getAttribute('data-change-seq'))
  const loadMoreButton = () => container.querySelector<HTMLButtonElement>('[data-action="load-more"]')
  const text = () => container.textContent ?? ''

  it('shows an Admin the changes newest first, with time, author and sentence, and reads the newest page with no query', async () => {
    signIn('admin')
    const urls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      urls.push(urlOf(input))
      return jsonResp(wirePage([
        wireEntry(30, { kind: 'person_disabled', user_id: 'u-member-0030' }),
        wireEntry(29, { kind: 'admin_granted', user_id: 'u-member-0029' }, LOCAL_OPERATOR_AUTHOR),
        wireEntry(28, { kind: 'recovery_recorded' }, { kind: 'system_cron' }),
      ]))
    })
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['30', '29', '28']))

    expect(urls).toEqual(['/api/v1/auth/changes'])
    expect(container.querySelector('[data-testid="account-changes-tab"]')).not.toBeNull()
    expect(container.querySelector('h2')?.textContent).toBe('접근 변경 (3)')

    const first = container.querySelector('[data-change-seq="30"]')!
    expect(first.textContent).toContain(formatUtcTime(1_790_000_000_000 - 30 * 60_000))
    expect(first.textContent).toContain('사용자')
    expect(first.textContent).toContain('비활성화했습니다')
    expect(first.textContent).toContain('구성원')
    expect(first.querySelector('code')?.getAttribute('title')).toBe('u-author-0001')
    const second = container.querySelector('[data-change-seq="29"]')!
    expect(second.textContent).toContain(LOCAL_OPERATOR_WORDS)
    expect(second.textContent).toContain('관리자로 올렸습니다')
    expect(container.querySelector('[data-change-seq="28"]')!.textContent).toContain('시스템(주기 작업)')

    expect(container.querySelector('[data-testid="account-changes-head"]')?.textContent).toBe('기록 머리 #30 · a1b2c3d4')
    expect(loadMoreButton()).toBeNull()
    expect(container.querySelector('[data-testid="account-changes-older"]')).toBeNull()
    expect(text()).not.toContain(EMPTY_TEXT)
  })

  it('keeps the whole ID of a subject reachable, not only its short form', async () => {
    signIn('admin')
    const whole = '8bde65590d1f3ac2ea13b73cc9346265ae90d2711f3fe5206ffcd1ff13231de9'
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () =>
      jsonResp(wirePage([wireEntry(2, { kind: 'person_enabled', user_id: whole })])),
    )
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['2']))
    const codes = Array.from(container.querySelectorAll('[data-change-seq="2"] code')).map((code) => code.getAttribute('title'))
    expect(codes).toContain(whole)
    expect(container.querySelector(`[data-change-seq="2"] button[aria-label="구성원 ID 복사: ${whole}"]`)).not.toBeNull()
  })

  it('draws a row for every kind on a page, one sentence each', async () => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp(allKindsPage()))
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toHaveLength(CHANGE_WIRE_BY_KIND.length))
    const kinds = Array.from(container.querySelectorAll('[data-change-seq]')).map((row) => row.getAttribute('data-change-kind'))
    expect(new Set(kinds).size).toBe(CHANGE_WIRE_BY_KIND.length)
    expect(kinds).not.toContain('unrecognised')
    expect(text()).not.toContain('알 수 없는 변경')
  })

  it('does not fetch for a Worker: the screen is locked before any read', async () => {
    signIn('worker')
    const fetchSpy = vi.spyOn(globalThis, 'fetch')
    await mountTab()
    expect(container.querySelector('[data-testid="account-admin-locked"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="account-changes-tab"]')).toBeNull()
    expect(fetchSpy).not.toHaveBeenCalled()
  })

  it('asks for the page below the last change shown, appends it, and drops a change it already shows', async () => {
    signIn('admin')
    const urls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = urlOf(input)
      urls.push(url)
      if (url === '/api/v1/auth/changes') {
        return jsonResp(wirePage([wireEntry(5), wireEntry(4), wireEntry(3)], { more: true, head: { seq: 5, hash: 'aaaaaaaa' } }))
      }
      if (url === '/api/v1/auth/changes?before=3') {
        // Seq 3 comes again on purpose: the screen shows a seq once.
        return jsonResp(wirePage([wireEntry(3), wireEntry(2), wireEntry(1)], { more: false, older: true, head: { seq: 6, hash: 'bbbbbbbb' } }))
      }
      return jsonResp({ error: `unexpected ${url}` }, 404)
    })
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['5', '4', '3']))
    expect(loadMoreButton()?.textContent?.trim()).toBe('더 보기')
    // More is true, so the ring still holds older changes and the file is not the place to look yet.
    expect(container.querySelector('[data-testid="account-changes-older"]')).toBeNull()

    await act(async () => { fireEvent.click(loadMoreButton()!) })
    await waitFor(() => expect(rowSeqs()).toEqual(['5', '4', '3', '2', '1']))

    expect(urls).toEqual(['/api/v1/auth/changes', '/api/v1/auth/changes?before=3'])
    expect(loadMoreButton()).toBeNull()
    expect(container.querySelector('[data-testid="account-changes-older"]')?.textContent).toBe(OLDER_TEXT)
    expect(container.querySelector('[data-testid="account-changes-head"]')?.textContent).toBe('기록 머리 #6 · bbbbbbbb')
    expect(container.querySelector('h2')?.textContent).toBe('접근 변경 (5)')
  })

  it('reads the newest page again when the screen is asked for again, and leaves the older page open', async () => {
    signIn('admin')
    let newest = [wireEntry(5), wireEntry(4), wireEntry(3)]
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => (
      urlOf(input) === '/api/v1/auth/changes'
        ? jsonResp(wirePage(newest, { more: true }))
        : jsonResp(wirePage([wireEntry(2), wireEntry(1)], { older: true }))
    ))
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['5', '4', '3']))
    await act(async () => { fireEvent.click(loadMoreButton()!) })
    await waitFor(() => expect(rowSeqs()).toEqual(['5', '4', '3', '2', '1']))

    newest = [wireEntry(6), wireEntry(5), wireEntry(4)]
    await act(async () => { rereadMountedViews() })
    await waitFor(() => expect(rowSeqs()).toEqual(['6', '5', '4', '3', '2', '1']))
    expect(loadMoreButton()).toBeNull()

    // So much has changed since that the newest page does not reach the rows shown: they would leave a gap.
    newest = [wireEntry(20), wireEntry(19), wireEntry(18)]
    await act(async () => { rereadMountedViews() })
    await waitFor(() => expect(rowSeqs()).toEqual(['20', '19', '18']))
    expect(loadMoreButton()).not.toBeNull()
  })

  it('shows the older notice only when the ring is spent: older without more', async () => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp(wirePage([wireEntry(9)], { older: true })))
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['9']))
    expect(container.querySelector('[data-testid="account-changes-older"]')?.textContent).toBe(OLDER_TEXT)
    expect(loadMoreButton()).toBeNull()

    await act(async () => { render(null, { container }) })
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp(wirePage([wireEntry(9)], { older: true, more: true })))
    await mountTab()
    await waitFor(() => expect(loadMoreButton()).not.toBeNull())
    expect(container.querySelector('[data-testid="account-changes-older"]')).toBeNull()
  })

  it('drops a page that arrives after a fresh read replaced the list', async () => {
    signIn('admin')
    const lateOlderPage: Array<(res: Response) => void> = []
    let newestReads = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = urlOf(input)
      if (url === '/api/v1/auth/changes') {
        newestReads += 1
        return newestReads === 1
          ? jsonResp(wirePage([wireEntry(5), wireEntry(4)], { more: true }))
          : jsonResp(wirePage([wireEntry(50), wireEntry(49)], { more: false }))
      }
      return new Promise<Response>((resolve) => { lateOlderPage.push(resolve) })
    })
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['5', '4']))

    await act(async () => { fireEvent.click(loadMoreButton()!) })
    await waitFor(() => expect(lateOlderPage).toHaveLength(1))

    const refresh = Array.from(container.querySelectorAll('button')).find((button) => button.textContent?.trim() === '새로고침')!
    await act(async () => { fireEvent.click(refresh) })
    await waitFor(() => expect(rowSeqs()).toEqual(['50', '49']))

    await act(async () => { lateOlderPage[0]!(jsonResp(wirePage([wireEntry(3), wireEntry(2)], { more: false, older: true }))) })
    expect(rowSeqs()).toEqual(['50', '49'])
    expect(container.querySelector('[data-testid="account-changes-older"]')).toBeNull()
    expect(container.querySelector('[data-testid="account-changes-head"]')?.textContent).toBe('기록 머리 #50 · a1b2c3d4')
  })

  it('says a page of nothing is empty, and only after the read finished without an error', async () => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp(wirePage([])))
    await mountTab()
    await waitFor(() => expect(text()).toContain(EMPTY_TEXT))
    expect(rowSeqs()).toEqual([])
    expect(loadMoreButton()).toBeNull()
  })

  it.each([
    [503, 'the access log cannot be shown now'],
    [403, 'admin only'],
  ])('shows a %i answer as an error and not as an empty log', async (status, message) => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      if (urlOf(input) === '/api/v1/auth/whoami') {
        return jsonResp({ principal: { kind: 'human', id: 'u-admin-1' }, role: 'admin' })
      }
      return jsonResp({ error: message }, status)
    })
    await mountTab()
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain(message))
    expect(text()).not.toContain(EMPTY_TEXT)
    expect(rowSeqs()).toEqual([])
    expect(loadMoreButton()).toBeNull()
  })

  it('keeps the rows it has when 더 보기 fails, and says why', async () => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) =>
      urlOf(input) === '/api/v1/auth/changes'
        ? jsonResp(wirePage([wireEntry(8), wireEntry(7)], { more: true }))
        : jsonResp({ error: 'the access log cannot be shown now' }, 503),
    )
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['8', '7']))
    await act(async () => { fireEvent.click(loadMoreButton()!) })
    await waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('cannot be shown now'))
    expect(rowSeqs()).toEqual(['8', '7'])
    expect(loadMoreButton()).not.toBeNull()
  })

  it('still draws a row for a change it does not know, a subject it does not know and an author it does not know', async () => {
    signIn('admin')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => jsonResp(wirePage([
      wireEntry(12, { kind: 'quota_changed', limit: 3 }, { kind: 'robot', robot_id: 'r-1' }),
      wireEntry(11, { kind: 'permission_revoked', subject: { kind: 'hologram', id: 'h-1' } }),
    ])))
    await mountTab()
    await waitFor(() => expect(rowSeqs()).toEqual(['12', '11']))
    const unknownChange = container.querySelector('[data-change-seq="12"]')!
    expect(unknownChange.getAttribute('data-change-kind')).toBe('unrecognised')
    expect(unknownChange.textContent).toContain('알 수 없는 변경')
    expect(unknownChange.textContent).toContain('알 수 없는 작성자')
    expect(container.querySelector('[data-change-seq="11"]')!.textContent).toContain('권한을 회수했습니다 (알 수 없는 대상)')
  })

  it('aborts the read in flight when the tab goes away', async () => {
    signIn('admin')
    let captured: AbortSignal | undefined
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (_input, init) => {
      captured = init?.signal ?? undefined
      return new Promise<Response>(() => {})
    })
    await mountTab()
    await waitFor(() => expect(captured).toBeDefined())
    expect(captured?.aborted).toBe(false)
    await act(async () => { render(null, { container }) })
    expect(captured?.aborted).toBe(true)
  })

  it('does not fetch account changes when a worker opens a restricted mobile link', async () => {
    signIn('worker')
    viewportWidth.value = 390
    const fetch = vi.spyOn(globalThis, 'fetch')
    await mountTab()
    expect(container.querySelector('[data-testid="account-admin-locked"]')).not.toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })
})

describe('Account → 접근 변경 registration', () => {
  it('is an Admin-only tab at /account/changes, in the routes, the navigation and the command palette', () => {
    expect(ROUTE.accountChanges).toBe('/account/changes')
    const resolved = resolveRoute(ROUTE.accountChanges)
    expect(resolved.workspace).toBe('account')
    expect(resolved.subroute).toBe('changes')
    expect(resolved.access).toBe('admin')

    const account = WORKSPACE_NAV.find((workspace) => workspace.id === 'account')!
    expect(ACCOUNT_SUBROUTES.find((tab) => tab.id === 'changes')).toMatchObject({
      labelCopy: { ko: '접근 변경' },
      path: '/account/changes',
      access: 'admin',
    })
    expect(account.subtabs.find((tab) => tab.id === 'members')?.activeSubroutes).toContain('changes')
    expect(ROUTE_MANIFEST.find((entry) => entry.id === 'account-changes')).toMatchObject({
      workspace: 'account',
      subroute: 'changes',
      path: '/account/changes',
      access: 'admin',
    })

    const admin = makeSignedInSession({ accountId: 'u-admin-1', role: 'admin', authMethods: AUTH_METHODS })
    const adminCommand = buildPaletteCommands(admin).find((command) => command.id === 'account:changes')!
    expect(Boolean(adminCommand.locked)).toBe(false)
    expect(adminCommand.destination).toBe('/account/changes')

    for (const session of [makeSignedInSession({ accountId: 'u-worker-1', role: 'worker', authMethods: AUTH_METHODS }), makePlayerSession()]) {
      const command = buildPaletteCommands(session).find((entry) => entry.id === 'account:changes')!
      expect(command.locked).toBe(true)
      expect(command.destination).toBe('/account/changes')
    }
  })
})
