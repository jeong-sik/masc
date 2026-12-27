// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { bumpSessionEpoch, canManageWorkspaceContent } from '../../core/auth'
import { KEEPER_OAUTH_ATTEMPTS_DATASET, markingIdentityChange } from '../../core/keeper-oauth-flow'
import { extractObserverTopics, keeperRosterSources, observerFrame } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import { makeSignedInSession } from '../../test-support/auth-session'
import { loadKeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import type { KeeperRosterItem } from '../keepers/types'
import { decodeCatalogCheck } from './connector-catalog-check'
import { recentCalls } from './connector-health-calls'
import { ConnectorOAuthSummary } from './connector-oauth-summary'

const target = { keeper: 'haru', provider: 'googledrive', account: 'studio' }
const listing = {
  ...target, schema: 'masc.mcp_catalog_check.v1', checked_at: '2026-12-15T07:55:00Z',
  status: 'listed', stored: 3, live: 3, added: 1, removed: 1, protocol: '2026-07-28',
}
const okCall = {
  tool: 'googledrive_search_files', ts: 200, outcome: 'SUCCEEDED', failureClass: null, definitionSource: null,
} as const
const failedCall = {
  ...okCall, ts: 100, tool: 'googledrive_get_file_metadata', outcome: 'FAILED', failureClass: 'POLICY_REJECTION',
} as const

describe('MCP observations', () => {
  it('requires the complete account address and consistent name counts', () => {
    expect(decodeCatalogCheck(listing, target)).toMatchObject({ stored: 3, live: 3, added: 1, removed: 1 })
    expect(decodeCatalogCheck({ ...listing, live: 0, added: 0, removed: 3 }, target)).toMatchObject({ live: 0 })
    for (const change of [
      { schema: 'unknown' }, { keeper: 'luna' }, { provider: 'other' }, { account: undefined },
      { account: 'default' }, { checked_at: 'never' }, { status: 'toString' }, { status: 'unknown' },
      { protocol: 'raw provider detail' }, { removed: -1 }, { added: 0 }, { live: 1.1 },
      { live: undefined }, { added: 4, removed: 4 }, { stored: '3' },
    ]) expect(() => decodeCatalogCheck({ ...listing, ...change }, target)).toThrow()
    const denied = decodeCatalogCheck({ ...listing, status: 'unauthorized', detail: 'upstream message' }, target)
    expect(denied).toEqual({ status: 'unauthorized', date: new Date(listing.checked_at) })
  })

  it('uses the longest attached service id and only settled connector calls, regardless of order', () => {
    const attached = ['googledrive', 'googledrive_archive'].map(providerId =>
      ({ providerId, providerLabel: providerId, state: { kind: 'on' as const } }))
    const page = {
      keeper: target.keeper, health: 'coverage_gap',
      calls: [
        { ...okCall, ts: 1000, tool: 'googledrive_archive_read' },
        { ...okCall, ts: 400, definitionSource: 'local' },
        { ...okCall, ts: 300, outcome: 'DEFERRED' as const },
        { ...okCall, ts: 299, tool: 'googledrive_' },
        { ...failedCall, ts: 284, outcome: 'UNSETTLED' as const },
        { ...okCall, ts: 0 }, { ...okCall, ts: 97 }, failedCall, okCall,
      ],
    }
    expect(recentCalls(page, 'haru', 'googledrive', attached)).toEqual({
      stale: true, success: { at: new Date(200000), operation: '파일 검색' },
      failure: { at: new Date(100000), operation: '파일 정보', issue: '실행 정책에서 거부' },
    })
    expect(recentCalls(page, 'luna', 'googledrive', attached)).toBeNull()
    expect(recentCalls({ ...page, calls: [], health: 'empty' }, 'haru', 'googledrive', attached)).toEqual({ stale: false })
  })
})

const held = { account: 'studio', tool_count: 3, discovered_at: 1765700000 }
const other = { account: 'default', tool_count: 4, discovered_at: 1765700010 }
function attached(keeper: string) {
  return { keeper, providers: [{
    provider: 'googledrive', enabled: true, attached: keeper !== 'haru',
    accounts: keeper === 'haru' ? [held] : [other, { account: 'broken', problem: 'private diagnosis' }],
  }] }
}

function fixture(options: {
  accounts?: (keeper: string) => unknown
  post?: (body: unknown) => Promise<Response>
  /** The answer about the recorded calls, in place of the recorded calls. */
  noHistory?: () => Response | undefined
  visible?: () => string[]
  driveState?: (keeper: string) => 'ON' | 'OFF' | 'UNREADABLE'
  /** Runs before each answer about the services. What it returns is answered instead. */
  services?: () => Promise<Response | undefined>
} = {}) {
  const json = (body: unknown) => Response.json(body)
  const post = vi.fn(options.post ?? (async (body: unknown) => json({ ...listing, ...body as object })))
  const accounts = vi.fn(options.accounts ?? attached)
  const history = vi.fn()
  const services = vi.fn(options.services ?? (async () => undefined))
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    if (url.pathname === '/api/v1/keepers/oauth/attached-tools' && init?.method === 'GET') {
      const body = accounts(url.searchParams.get('keeper')!)
      return body instanceof Response ? body : json(body)
    }
    if (url.pathname === '/api/v1/keepers/oauth/check-tools' && init?.method === 'POST') {
      return post(JSON.parse(String(init.body)))
    }
    const query = url.searchParams.get('query') ?? String(init?.body ?? '')
    if (url.pathname === '/graphql' && query.includes('keeperIdentityConnections')) {
      const instead = await services()
      if (instead) return instead
      return json({ data: { keeperIdentityConnections: (options.visible?.() ?? ['haru', 'luna']).map(keeper => {
        const state = options.driveState?.(keeper) ?? (keeper === 'luna' ? 'UNREADABLE' : 'ON')
        return { keeper, connections: [
        { providerId: 'googledrive', providerLabel: 'Google Drive', state, detail: state === 'UNREADABLE' ? 'private diagnosis' : null },
        { providerId: 'github', providerLabel: 'GitHub', state: 'OFF', detail: null },
        { providerId: 'gmail', providerLabel: 'Gmail', state: 'UNREADABLE', detail: 'private diagnosis' },
        ] }
      }) } })
    }
    if (url.pathname === '/graphql' && query.includes('keeperToolCalls')) {
      const variables = JSON.parse(url.searchParams.get('variables') ?? 'null') ?? JSON.parse(String(init?.body)).variables
      history(variables, query)
      const instead = options.noHistory?.()
      if (instead) return instead
      return json({ data: { keeperToolCalls: { keeper: variables.keeper, health: 'ok',
        calls: variables.keeper === 'haru' ? [okCall, failedCall] : [] } } })
    }
    return Response.json({}, { status: 404 })
  }) as typeof fetch
  return { post, accounts, history, services }
}

function cards(preferred?: string) {
  return html`<${ConnectorOAuthSummary} keeperNames=${['haru', 'luna']} canAdmin=${true}
    canManage=${canManageWorkspaceContent(authSession.value)} preferred=${preferred} />`
}

const refresh = async (view: ReturnType<typeof render>) => { fireEvent.click(await view.findByRole('button', { name: '새로고침' }, { timeout: 5000 })) }

/** What the list says of Google Drive, Keeper by Keeper. */
const drives = (view: ReturnType<typeof render>) =>
  [...view.container.querySelectorAll('[data-oauth-service="googledrive"] .conn-oauth-keeper-chip')].map(chip => chip.getAttribute('data-state'))

/** Something changes a Keeper's services while the list is on screen. */
const changes = {
  'this session changes one': () => { markingIdentityChange(ok(null)) },
  'a login ends in another browser': () => {
    const data = { type: 'workspace_dataset_changed', dataset: KEEPER_OAUTH_ATTEMPTS_DATASET, keeper: 'luna', ts_unix: 1 }
    resourceCache.invalidateTopics(extractObserverTopics(observerFrame('message', JSON.stringify(data))))
  },
}

/** The Keepers on the roster, as the screen around the list reads them. The services are read for these. */
const listRows = (rows: readonly Pick<KeeperRosterItem, 'name' | 'ownership'>[]) =>
  resourceCache.fetch(keeperRosterSources.listing, async () => ok({ rows, observerInstance: null }), { reason: 'manual' })
const listKeepers = (...names: readonly string[]) => listRows(names.map(name => ({ name })))

describe('per-account diagnostics of the MCP services', () => {
  const original = globalThis.fetch
  beforeEach(async () => {
    window.localStorage.clear()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    await listKeepers('haru', 'luna')
  })
  afterEach(() => {
    cleanup()
    globalThis.fetch = original
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    vi.restoreAllMocks()
  })

  const open = async (preferred?: string) => {
    const view = render(cards(preferred))
    fireEvent.click(await view.findByRole('button', { name: 'Google Drive 계정별 점검' }))
    await view.findByRole('dialog', { name: 'Google Drive 연결 점검' })
    return view
  }

  it('does not automatically check accounts and keeps listing health separate from recorded failures', async () => {
    const { accounts, post, history } = fixture()
    const view = render(cards())
    await view.findByRole('button', { name: 'Google Drive 계정별 점검' })
    expect(view.queryByRole('button', { name: 'GitHub 계정별 점검' })).toBeNull()
    expect(view.getByRole('button', { name: 'Gmail 계정별 점검' })).toBeTruthy()
    expect(accounts).not.toHaveBeenCalled()
    expect(history).not.toHaveBeenCalled()
    const search = view.getByRole('searchbox')
    fireEvent.change(search, { target: { value: 'GitHub' } })
    expect(view.queryByText('Google Drive')).toBeNull()
    fireEvent.change(search, { target: { value: 'DRIVE' } })
    fireEvent.click(view.getByRole('button', { name: 'Google Drive 계정별 점검' }))
    const check = await view.findByRole('button', { name: 'studio 목록 점검' })
    await view.findByText('실행 정책에서 거부')
    expect(history).toHaveBeenCalledWith({ keeper: 'haru', limit: 50 }, expect.not.stringMatching(/inputJson|output|resultJson|executionId/))
    expect(accounts).toHaveBeenCalledWith('haru')
    expect(view.queryByText('기본 계정')).toBeNull()
    expect(post).not.toHaveBeenCalled()
    fireEvent.click(check)
    await view.findByText(/서버에만 1개 · 저장본에만 1개/)
    expect(post).toHaveBeenCalledExactlyOnceWith(target)
    expect(view.getByText(/MCP 2026-07-28/)).toBeTruthy()
    expect(view.getByRole('link', { name: '타임라인' }).getAttribute('href')).toContain('service=googledrive&keeper=haru')
    expect(view.getByText('파일 검색')).toBeTruthy()
    fireEvent.keyDown(view.getByRole('dialog'), { key: 'Escape' })
    expect(view.queryByRole('dialog')).toBeNull()
  })

  it('requires explicit default, keeps the preferred Keeper and never echoes a provider error', async () => {
    const { post } = fixture({ post: async () => Response.json({ ...listing, account: 'default', keeper: 'luna',
      status: 'unauthorized', detail: 'private diagnosis' }), noHistory: () => Response.json({ errors: [{ message: 'private diagnosis' }] }) })
    const view = await open('luna')
    const check = await view.findByRole('button', { name: '기본 계정 목록 점검' })
    await view.findByText('호출 기록을 읽지 못했습니다.')
    expect(view.queryByRole('button', { name: 'broken 목록 점검' })).toBeNull()
    fireEvent.click(check)
    await view.findByText(/서비스에서 인증을 거부/)
    expect(post).toHaveBeenCalledExactlyOnceWith({ ...target, keeper: 'luna', account: 'default' })
    expect(document.body.textContent).not.toContain('private diagnosis')
  })

  it.each([
    { keeper: 'other' }, { providers: [] },
    { providers: [{ ...attached('haru').providers[0], enabled: false }] },
    { providers: [{ ...attached('haru').providers[0], enabled: undefined }] },
    { providers: [{ ...attached('haru').providers[0], accounts_problem: 'private diagnosis' }] },
    { providers: [{ ...attached('haru').providers[0], accounts: [held, held] }] },
    { providers: [{ ...attached('haru').providers[0], switch_problem: 'private diagnosis' }] },
  ])('keeps history visible when the account snapshot cannot be used %#', async change => {
    const { post } = fixture({ accounts: keeper => ({ ...attached(keeper), ...change }) })
    const view = await open()
    await view.findByText('파일 검색')
    await waitFor(() => expect(view.getByRole('dialog').textContent).not.toContain('계정을 불러오는 중'))
    expect(view.queryByRole('button', { name: /목록 점검/ })).toBeNull()
    expect(post).not.toHaveBeenCalled()
  })

  it('drops a default account detached after enumeration and keeps the named account usable', async () => {
    const { post } = fixture({
      accounts: keeper => ({ keeper, providers: [{
        provider: 'googledrive', enabled: true, attached: false, accounts: [other, held],
      }] }),
    })
    const view = await open('haru')
    const check = await view.findByRole('button', { name: 'studio 목록 점검' })
    expect(view.queryByRole('button', { name: '기본 계정 목록 점검' })).toBeNull()
    fireEvent.click(check)
    await waitFor(() => expect(post).toHaveBeenCalledExactlyOnceWith(target))
  })

  it('can check a held named sibling even when the default catalog is unreadable', async () => {
    const { post } = fixture({
      driveState: () => 'UNREADABLE',
      accounts: keeper => ({ keeper, providers: [{
        provider: 'googledrive', enabled: true, problem: 'private diagnosis', accounts: [other, held],
      }] }),
    })
    const view = await open('haru')
    const button = await view.findByRole('button', { name: 'studio 목록 점검' })
    expect(view.getByText('기본 계정')).toBeTruthy()
    expect(view.queryByRole('button', { name: '기본 계정 목록 점검' })).toBeNull()
    expect(document.body.textContent).not.toContain('private diagnosis')
    fireEvent.click(button)
    await waitFor(() => expect(post).toHaveBeenCalledExactlyOnceWith(target))
  })

  it('only compares against the catalog at check time when a different tab refreshed it', async () => {
    fixture({ post: async () => Response.json({ ...listing, stored: 7, live: 7, added: 0, removed: 0 }) })
    const view = await open()
    fireEvent.click(await view.findByRole('button', { name: 'studio 목록 점검' }))
    await view.findByText(/점검 시 저장본 7개/)
    expect(view.getByText(/조회 시 저장본 3개/)).toBeTruthy()
    expect(view.getByText(/창을 다시 열어/)).toBeTruthy()
  })

  it('shows only the authorized subset and never falls back to another Keeper on loss of access', async () => {
    let visible = ['luna', 'haru']
    const { accounts, history } = fixture({ visible: () => visible })
    const view = render(cards('luna'))
    await view.findByText('Google Drive')
    visible = ['haru']
    await refresh(view)
    const picker = view.getByLabelText('MCP 서비스의 Keeper')
    await waitFor(() => expect(picker.textContent).not.toContain('luna'))
    expect(picker.textContent).toContain('haru')
    expect(view.queryByText('Google Drive')).toBeNull()
    expect(view.queryByRole('button', { name: /계정별 점검/ })).toBeNull()
    expect(accounts).not.toHaveBeenCalled()
    expect(history).not.toHaveBeenCalled()
    fireEvent.change(picker, { target: { value: 'haru' } })
    expect(view.getByText('Google Drive')).toBeTruthy()
    expect(view.getAllByRole('link', { name: '활동 보기' })[0]!.getAttribute('href')).toContain('keeper=haru')
    visible = []
    await refresh(view)
    await waitFor(() => expect(view.queryByText('Google Drive')).toBeNull())
    expect(view.queryByText('다시 불러오기')).toBeNull()
  })

  it('offers a Keeper as soon as this session may read it, though the roster listed it before', async () => {
    let visible = ['haru']
    fixture({ visible: () => visible })
    const view = render(cards())
    await view.findByText('Google Drive')
    const picker = view.getByLabelText('MCP 서비스의 Keeper')
    expect(picker.textContent).not.toContain('luna')
    visible = ['haru', 'luna']
    await act(async () => { await listRows([{ name: 'haru' }, { name: 'luna', ownership: { kind: 'operator' } }]) })
    await waitFor(() => expect(picker.textContent).toContain('luna'))
  })

  it('takes no answer from before a Keeper changed hands for the one about it', async () => {
    const { services } = fixture()
    let answer!: (response: Response) => void
    services.mockImplementationOnce(() => new Promise(resolve => { answer = resolve }))
    const view = render(cards())
    await waitFor(() => expect(services).toHaveBeenCalledTimes(1))
    await act(async () => { await listRows([{ name: 'haru' }, { name: 'luna', ownership: { kind: 'operator' } }]) })
    await act(async () => answer(Response.json({ data: { keeperIdentityConnections: [{ keeper: 'haru', connections: [] }] } })))
    await waitFor(() => expect(view.getByLabelText('MCP 서비스의 Keeper').textContent).toContain('luna'))
  })

  it('asks once when the last answer is an old one', async () => {
    const { services } = fixture()
    await loadKeeperIdentityConnections('mount')
    vi.spyOn(Date, 'now').mockReturnValue(Date.now() + 86_400_000)
    const view = render(cards())
    await waitFor(() => expect(services).toHaveBeenCalledTimes(2))
    await view.findByRole('button', { name: '새로고침' })
    expect(services).toHaveBeenCalledTimes(2)
  })

  it('asks when the list is opened, though the roster has just read the services', async () => {
    let state: 'ON' | 'OFF' = 'ON'
    fixture({ driveState: () => state })
    await loadKeeperIdentityConnections('mount')
    state = 'OFF'
    const view = render(cards())
    expect(drives(view)).toEqual(['on', 'on'])
    await waitFor(() => expect(drives(view)).toEqual(['off', 'off']))
  })

  it.each(Object.entries(changes))('keeps the list and an opened account while it reads again after %s', async (_, change) => {
    let state: 'ON' | 'OFF' = 'OFF'
    let answer!: () => void
    let complete!: (result: Response) => void
    let wait: Promise<void> | undefined
    const { services } = fixture({
      driveState: keeper => keeper === 'luna' ? state : 'ON',
      services: async () => { await wait; return undefined },
      post: () => new Promise<Response>(resolve => { complete = resolve }),
    })
    const view = await open()
    fireEvent.click(await view.findByRole('button', { name: 'studio 목록 점검' }))
    expect(drives(view)).toEqual(['on', 'off'])
    const before = services.mock.calls.length
    state = 'ON'
    wait = new Promise<void>(resolve => { answer = resolve })
    await act(async () => { change() })
    await waitFor(() => expect(services).toHaveBeenCalledTimes(before + 1))
    expect(view.container.querySelector('.refresh-btn')!.getAttribute('aria-busy')).toBe('true')
    expect(drives(view)).toEqual(['on', 'off'])
    expect(view.getByRole('dialog')).toBeTruthy()
    await act(async () => { answer() })
    await waitFor(() => expect(drives(view)).toEqual(['on', 'on']))
    // The check that was out belongs to the account that is still open.
    await act(async () => { complete(Response.json(listing)) })
    await view.findByText(/목록 응답/)
  })

  it('keeps the last list when a later read fails, and says so until one succeeds', async () => {
    let down = false
    let answer!: () => void
    let wait: Promise<void> | undefined
    const { services } = fixture({ services: async () => {
      await wait
      return down ? Response.json({ error: 'down for repair' }, { status: 503 }) : undefined
    } })
    const view = render(cards())
    await view.findByText('Google Drive')
    down = true
    await refresh(view)
    await view.findByText(/down for repair/)
    expect(view.getByText('Google Drive')).toBeTruthy()
    down = false
    wait = new Promise<void>(resolve => { answer = resolve })
    const before = services.mock.calls.length
    fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
    await waitFor(() => expect(services).toHaveBeenCalledTimes(before + 1))
    // The failure stays beside the kept list until the answer, so the button itself says that it was pressed.
    expect(view.getByRole('button', { name: /^다시 불러오기/ }).getAttribute('aria-busy')).toBe('true')
    expect(view.getByText('Google Drive')).toBeTruthy()
    await act(async () => { answer() })
    await waitFor(() => expect(view.queryByText(/down for repair/)).toBeNull())
    expect(view.getByText('Google Drive')).toBeTruthy()
  })

  // The cache takes a 404 for "there is none", which is no answer about anybody's services.
  it.each([403, 404])('says that the services could not be read when the server answers %i, and reads them on request', async status => {
    let refused = true
    fixture({ services: async () => refused ? Response.json({}, { status }) : undefined })
    const view = render(cards())
    await view.findByText(/등록된 서비스를 불러오지 못했습니다/)
    expect(view.queryByText(/표시할 서비스가 없습니다/)).toBeNull()
    refused = false
    fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
    await view.findByText('Google Drive')
    expect(view.queryByText(/등록된 서비스를 불러오지 못했습니다/)).toBeNull()
  })

  it('keeps the list, an opened account and its check while a changed roster is read, and when that fails', async () => {
    let down = false
    let answer!: () => void
    let wait: Promise<void> | undefined
    const { services } = fixture({ services: async () => {
      await wait
      return down ? Response.json({ error: 'down for repair' }, { status: 503 }) : undefined
    } })
    const view = await open()
    fireEvent.click(await view.findByRole('button', { name: 'studio 목록 점검' }))
    await view.findByText(/목록 응답/)
    const stays = () => {
      expect(drives(view)).toEqual(['on', 'warn'])
      expect(view.getByText(/목록 응답/)).toBeTruthy()
    }
    const before = services.mock.calls.length
    down = true
    wait = new Promise<void>(resolve => { answer = resolve })
    // Somebody else's Keeper joins. The list never offers it, and the services are asked about the new roster.
    await act(async () => { await listKeepers('haru', 'luna', 'newcomer') })
    await waitFor(() => expect(services).toHaveBeenCalledTimes(before + 1))
    expect(view.container.querySelector('.refresh-btn')!.getAttribute('aria-busy')).toBe('true')
    stays()
    await act(async () => { answer() })
    await view.findByText(/down for repair/)
    stays()
    down = false
    fireEvent.click(view.getByText('다시 불러오기'))
    await waitFor(() => expect(view.queryByText(/down for repair/)).toBeNull())
    stays()
  })

  it('keeps an opened account and its check when the accounts cannot be read again, until they are refused', async () => {
    let status = 200
    let complete!: (result: Response) => void
    const failure = () => Response.json({ error: 'private diagnosis' }, { status })
    const { accounts, history } = fixture({
      accounts: keeper => status === 200 ? attached(keeper) : failure(),
      post: () => new Promise<Response>(resolve => { complete = resolve }),
      noHistory: () => status === 200 ? undefined : failure(),
    })
    const view = await open()
    fireEvent.click(await view.findByRole('button', { name: 'studio 목록 점검' }))
    await view.findByText('파일 검색')
    const readAgain = async (next: number) => {
      status = next
      const before = [accounts.mock.calls.length, history.mock.calls.length]
      await act(async () => { changes['a login ends in another browser']() })
      await waitFor(() => expect([accounts.mock.calls.length, history.mock.calls.length]).toEqual(before.map(count => count + 1)))
    }
    await readAgain(503)
    await view.findByText(/계정을 다시 불러오지 못했습니다/)
    await view.findByText(/최신 기록이 일부 빠졌을 수 있습니다/)
    expect(view.getByText('파일 검색')).toBeTruthy()
    await act(async () => { complete(Response.json(listing)) })
    await view.findByText(/목록 응답/)

    await readAgain(200)
    await waitFor(() => expect(view.queryByText(/계정을 다시 불러오지 못했습니다|최신 기록이 일부/)).toBeNull())
    expect(view.getByText(/목록 응답/)).toBeTruthy()

    await readAgain(403)
    await view.findByText(/계정을 불러오지 못했습니다/)
    expect(view.queryByRole('button', { name: 'studio 목록 점검' })).toBeNull()
    await view.findByText('호출 기록을 읽지 못했습니다.')
    expect(view.queryByText('파일 검색')).toBeNull()
    expect(document.body.textContent).not.toContain('private diagnosis')
  })

  it('closes an account whose service is switched off, and leaves opening it again to the person', async () => {
    let state: 'ON' | 'OFF' = 'ON'
    fixture({ driveState: keeper => keeper === 'haru' ? state : 'ON' })
    const view = await open()
    const read = async (next: typeof state, shown: readonly string[]) => {
      state = next
      await act(async () => { markingIdentityChange(ok(null)) })
      await waitFor(() => expect(drives(view)).toEqual(shown))
    }
    await read('OFF', ['on', 'off'])
    expect(view.queryByRole('dialog')).toBeNull()
    await read('ON', ['on', 'on'])
    expect(view.queryByRole('dialog')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: 'Google Drive 계정별 점검' }))
    expect((view.getByLabelText('점검할 Keeper') as HTMLSelectElement).value).toBe('haru')
  })

  it('remembers an explicit Keeper per workspace without opening another account for an off service', async () => {
    const { accounts } = fixture({ driveState: keeper => keeper === 'luna' ? 'OFF' : 'ON' })
    const view = render(cards('haru'))
    const picker = await view.findByLabelText('MCP 서비스의 Keeper')
    fireEvent.change(picker, { target: { value: 'luna' } })
    expect(view.queryByRole('button', { name: 'Google Drive 계정별 점검' })).toBeNull()
    expect(accounts).not.toHaveBeenCalled()
    view.unmount()
    const again = render(cards())
    expect((await again.findByLabelText('MCP 서비스의 Keeper') as HTMLSelectElement).value).toBe('luna')
    again.unmount()
    authSession.value = makeSignedInSession({ workspaceId: 'different' })
    const otherView = render(cards())
    expect((await otherView.findByLabelText('MCP 서비스의 Keeper') as HTMLSelectElement).value).toBe('')
  })

  it.each(['keeper', 'session'])('drops an in-flight result on %s change', async cause => {
    let complete!: (result: Response) => void
    const { post } = fixture({ post: () => new Promise<Response>(resolve => { complete = resolve }) })
    const view = await open()
    const check = await view.findByRole('button', { name: 'studio 목록 점검' })
    fireEvent.click(check)
    fireEvent.click(check)
    await waitFor(() => expect(post).toHaveBeenCalledTimes(1))
    if (cause === 'keeper') {
      fireEvent.change(view.getByLabelText('점검할 Keeper'), { target: { value: 'luna' } })
      await view.findByRole('button', { name: '기본 계정 목록 점검' })
    } else await act(async () => { bumpSessionEpoch() })
    await act(async () => { complete(Response.json(listing)) })
    if (cause !== 'keeper') expect(view.queryByRole('dialog')).toBeNull()
    expect(view.queryByText(/목록 응답/)).toBeNull()
  })

  it('does not offer a check or read any account on a shared read-only server', async () => {
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const { post, accounts } = fixture()
    const view = render(cards())
    await view.findByText('Google Drive')
    expect(view.queryByRole('button', { name: /계정별 점검/ })).toBeNull()
    expect(accounts).not.toHaveBeenCalled()
    expect(post).not.toHaveBeenCalled()
  })
})
