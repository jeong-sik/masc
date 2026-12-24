import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import * as transport from '../../core/transport'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { keeperIdentityChanges } from '../../core/keeper-oauth-flow'
import { resetObserverStateForTests } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SharedStoragePanel } from './shared-storage-panel'

const CALLBACK_URL = 'https://masc.example/api/v1/keepers/oauth/callback'

function selectGoogleApp(input: HTMLElement, data: unknown) {
  const text = typeof data === 'string' ? data : JSON.stringify(data)
  fireEvent.change(input, { target: { files: [new File([text], 'client.json', { type: 'application/json' })] } })
}
const GOOGLE_SETUP = {
  url: 'https://console.cloud.google.com/auth/overview/personal?clientType=web',
  steps: [
    { look: 'type_in', field: 'Authorized redirect URIs', button: '+ Add URI', value_from: 'callback_url', say: '붙여 넣으세요.' },
    { look: 'tick', field: 'Use this client for an AI-powered agent', say: '체크하세요.' },
    { look: 'copy_back', fields: ['Client ID', 'Client Secret'], say: '가져오세요.' },
  ],
  limits: ['만든 계정 하나만 로그인합니다.'],
}

function drivePreset(registeredName: string | null, defaultNameTaken = false) {
  return {
    presetId: 'google-drive-0123456789ab',
    provider: 'GOOGLE_DRIVE',
    accountLabel: 'me@example.com',
    defaultName: 'gdrive',
    targetPath: '/Users/me/Library/CloudStorage/GoogleDrive-me@example.com/My Drive/MASC',
    directoryExists: registeredName !== null,
    registeredName,
    defaultNameTaken,
  }
}

function sharedFolder(name: string, directoryVerified: boolean) {
  return {
    backend: 'LOCAL', s3: null, laneGrants: [], volume: null, name,
    path: `/Users/me/Library/CloudStorage/GoogleDrive-me@example.com/My Drive/MASC`,
    revision: `${name}-1`, directoryVerified, grants: [],
  }
}

function jsonReply(payload: unknown, status = 200) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

interface MockProviderRow {
  readonly provider: string
  readonly provider_label: string
  readonly attached: boolean
  readonly enabled?: boolean
  readonly tools?: readonly string[]
  readonly also_on?: readonly string[]
  readonly app_state?: { readonly kind: 'on_file' | 'none' | 'problem'; readonly problem?: string }
  readonly client_setup?: typeof GOOGLE_SETUP
  readonly callback?: { readonly kind: 'https' | 'loopback'; readonly url?: string; readonly problem?: string }
  readonly problem?: string
  readonly switch_problem?: string
  readonly apps?: ReadonlyArray<{ readonly account: string; readonly app_state: { readonly kind: 'on_file' | 'none' | 'problem'; readonly problem?: string } }>
  readonly apps_problem?: string
  readonly accounts?: ReadonlyArray<
    | { readonly account: string; readonly tool_count: number; readonly discovered_at: number }
    | { readonly account: string; readonly problem: string }
  >
  readonly accounts_problem?: string
}

function setupCloudOAuthHost() {
  const state = {
    keepers: ['sangsu', 'composer'],
    presets: [] as unknown[],
    folders: [] as unknown[],
    keepersFails: false,
    googleAppOnFile: false,
    googleDriveAttached: false,
    googleDriveEnabled: true as boolean | undefined,
    googleDriveOtherAccounts: [] as string[],
    googleDriveOtherAccountProblems: {} as Record<string, string>,
    googleDriveAlsoOn: ['composer'] as string[],
    googleFiledApps: [] as Array<{ readonly account: string; readonly app_state: { readonly kind: 'on_file' | 'none' | 'problem'; readonly problem?: string } }>,
    googleAppsProblem: undefined as string | undefined,
    googleDriveQuotaPayload: null as Record<string, unknown> | null,
    googleDriveQuotaByAccount: {} as Record<string, Record<string, unknown>>,
    googleDriveQuotaStatus: 200,
    googleDriveQuotaRequests: [] as string[],
    beforeQuota: undefined as ((url: URL, signal?: AbortSignal | null) => Promise<void>) | undefined,
    googleSuiteRows: [] as MockProviderRow[],
    dropboxAttached: false,
    dropboxEnabled: true as boolean | undefined,
    dropboxOtherAccounts: [] as string[],
    dropboxSwitchProblem: undefined as string | undefined,
    dropboxCallbackProblem: undefined as string | undefined,
    boxProblem: null as string | null,
    boxDeclProblem: undefined as string | undefined,
    attachedFails: false,
    beforeAttached: undefined as ((keeper: string) => Promise<void>) | undefined,
    clientPosts: [] as Array<Record<string, unknown>>,
    loginPosts: [] as Array<{ readonly keeper: string; readonly provider: string; readonly account?: string }>,
    switchPosts: [] as Array<{ readonly keeper: string; readonly provider: string; readonly enabled: boolean }>,
    disconnectPosts: [] as Array<{ readonly keeper: string; readonly provider: string; readonly account?: string }>,
  }

  const buildAttached = (): readonly MockProviderRow[] => [
    {
      provider: 'googledrive',
      provider_label: 'Google Drive',
      attached: state.googleDriveAttached,
      ...((state.googleDriveAttached || state.googleDriveOtherAccounts.length > 0)
        ? { enabled: state.googleDriveEnabled }
        : {}),
      ...(state.googleDriveAttached ? { tools: ['search_files', 'read_file_content'] } : {}),
      also_on: state.googleDriveAlsoOn,
      app_state: state.googleAppOnFile ? { kind: 'on_file' } : { kind: 'none' },
      apps: [
        { account: 'default', app_state: state.googleAppOnFile ? { kind: 'on_file' } : { kind: 'none' } },
        ...state.googleFiledApps,
      ],
      ...(state.googleAppsProblem ? { apps_problem: state.googleAppsProblem } : {}),
      accounts: [
        ...(state.googleDriveAttached ? [{ account: 'default', tool_count: 2, discovered_at: 1 }] : []),
        ...state.googleDriveOtherAccounts.map(account => state.googleDriveOtherAccountProblems[account]
          ? { account, problem: state.googleDriveOtherAccountProblems[account] }
          : { account, tool_count: 18, discovered_at: 1 }),
      ],
      client_setup: GOOGLE_SETUP,
    },
    ...state.googleSuiteRows,
    {
      provider: 'dropbox',
      provider_label: 'Dropbox',
      attached: state.dropboxAttached,
      ...(state.dropboxSwitchProblem
        ? { switch_problem: state.dropboxSwitchProblem }
        : { enabled: state.dropboxEnabled }),
      ...(state.dropboxCallbackProblem
        ? { callback: { kind: 'https', problem: state.dropboxCallbackProblem } }
        : {}),
      tools: state.dropboxAttached ? ['list_folder', 'get_metadata'] : [],
      also_on: [],
      app_state: { kind: 'none' },
      accounts: [
        ...(state.dropboxAttached ? [{ account: 'default', tool_count: 2, discovered_at: 1 }] : []),
        ...state.dropboxOtherAccounts.map(account => ({ account, tool_count: 1, discovered_at: 1 })),
      ],
    },
    state.boxDeclProblem
      ? {
          provider: 'box',
          provider_label: 'Box',
          attached: false,
          problem: state.boxDeclProblem,
        }
      : {
          provider: 'box',
          provider_label: 'Box',
          attached: false,
          also_on: [],
          app_state: state.boxProblem
            ? { kind: 'problem', problem: state.boxProblem }
            : { kind: 'none' },
        },
    {
      provider: 'github',
      provider_label: 'GitHub',
      attached: true,
      enabled: true,
      tools: ['list_prs'],
      also_on: [],
      app_state: { kind: 'on_file' },
    },
  ]

  vi.stubGlobal('fetch', async (request: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(request), 'http://localhost')
    const rawUrl = String(request)
    if (isKeepersRosterGqlUrl(rawUrl, init)) {
      if (state.keepersFails) return jsonReply({ error: 'roster unavailable' }, 503)
      return jsonReply(makeKeepersRosterGqlEnvelope({ keepers: state.keepers.map(name => ({ name })) }))
    }
    if (url.pathname === '/graphql') {
      return jsonReply({
        data: { sharedStorage: state.folders, sharedStorageAddons: [], sharedStoragePresets: state.presets },
      })
    }
    if (url.pathname === '/api/v1/keepers/oauth/providers') {
      return jsonReply({
        providers: [
          {
            id: 'googledrive',
            label: 'Google Drive',
            app_state: state.googleAppOnFile ? { kind: 'on_file' } : { kind: 'none' },
            client_setup: GOOGLE_SETUP,
          },
          { id: 'dropbox', label: 'Dropbox', app_state: { kind: 'none' } },
          {
            id: 'box',
            label: 'Box',
            app_state: state.boxProblem
              ? { kind: 'problem', problem: state.boxProblem }
              : { kind: 'none' },
          },
        ],
        callback: { url: CALLBACK_URL },
      })
    }
    if (url.pathname === '/api/v1/keepers/oauth/attached-tools') {
      if (state.beforeAttached) await state.beforeAttached(url.searchParams.get('keeper') ?? '')
      if (state.attachedFails) return jsonReply({ error: 'read failed' }, 500)
      return jsonReply({
        keeper: url.searchParams.get('keeper'),
        providers: buildAttached(),
        callback: { url: CALLBACK_URL },
      })
    }
    if (url.pathname === '/api/v1/keepers/oauth/google-drive-quota') {
      state.googleDriveQuotaRequests.push(url.pathname + url.search)
      if (state.beforeQuota) await state.beforeQuota(url, init?.signal)
      const acct = url.searchParams.get('account') ?? 'default'
      if (state.googleDriveQuotaByAccount[acct]) {
        return jsonReply(state.googleDriveQuotaByAccount[acct], state.googleDriveQuotaStatus)
      }
      if (state.googleDriveQuotaPayload !== null) {
        return jsonReply(state.googleDriveQuotaPayload, state.googleDriveQuotaStatus)
      }
      return jsonReply({ status: 'not_attached', keeper: url.searchParams.get('keeper'), account: acct })
    }
    if (url.pathname === '/api/v1/keepers/oauth/client' && init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as Record<string, unknown>
      state.clientPosts.push(body)
      if (body.provider === 'googledrive') {
        const acct = typeof body.account === 'string' && body.account !== 'default' ? body.account : null
        if (acct) {
          state.googleFiledApps = [
            ...state.googleFiledApps.filter(a => a.account !== acct),
            { account: acct, app_state: { kind: 'on_file' } },
          ]
        } else {
          state.googleAppOnFile = true
        }
      }
      return jsonReply({ ok: true })
    }
    if (url.pathname.endsWith('/oauth-login') && init?.method === 'POST') {
      const keeper = decodeURIComponent(url.pathname.split('/')[4] ?? '')
      const body = JSON.parse(String(init.body)) as { readonly provider: string; readonly account?: string }
      state.loginPosts.push({ keeper, provider: body.provider, ...(body.account ? { account: body.account } : {}) })
      return jsonReply({
        authorize_url: 'https://www.dropbox.com/oauth2/authorize?state=st-1',
        attempt_id: 'att-1',
        expires_in: 600,
      })
    }
    if (url.pathname === '/api/v1/keepers/oauth/attempt-status') {
      state.dropboxAttached = true
      return jsonReply({
        kind: 'completed',
        tool_discovery: { kind: 'discovered', count: 2 },
      })
    }
    if (url.pathname.endsWith('/identity-switch') && init?.method === 'POST') {
      const keeper = decodeURIComponent(url.pathname.split('/')[4] ?? '')
      const body = JSON.parse(String(init.body)) as { readonly provider: string; readonly enabled: boolean }
      state.switchPosts.push({ keeper, provider: body.provider, enabled: body.enabled })
      state.dropboxEnabled = body.enabled
      return jsonReply({ ok: true })
    }
    if (url.pathname === '/api/v1/keepers/oauth/disconnect' && init?.method === 'POST') {
      const body = JSON.parse(String(init.body)) as { readonly keeper: string; readonly provider: string; readonly account?: string }
      state.disconnectPosts.push(body)
      if (body.provider === 'googledrive') {
        if (body.account) {
          state.googleDriveOtherAccounts = state.googleDriveOtherAccounts.filter(a => a !== body.account)
        } else {
          state.googleDriveAttached = false
        }
      } else {
        state.dropboxAttached = false
      }
      return jsonReply({ ok: true })
    }
    return jsonReply({}, 404)
  })

  return state
}

async function expectHiddenAfterFailedRead(path: string) {
  const get = vi.spyOn(transport, 'apiGet')
  const view = render(html`<${SharedStoragePanel} />`)
  // Initially hidden is also the loading state. Await the actual error
  // response and let React apply it before asserting the panel stayed hidden.
  const index = await waitFor(() => {
    const i = get.mock.calls.findIndex(([url]) => url.startsWith(path) || url.includes(path))
    expect(i).toBeGreaterThanOrEqual(0)
    return i
  })
  await act(async () => {
    const result = await get.mock.results[index]!.value
    expect(result.ok).toBe(false)
  })
  expect(view.queryByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' })).toBeNull()
}

describe('Cloud Drive OAuth inside Settings -> Storage', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resetObserverStateForTests()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetAuthStateForTests()
  })

  it('shows that Dropbox needs a Keeper when the list is empty', async () => {
    const server = setupCloudOAuthHost()
    server.keepers = []
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    const card = section.getByText('Dropbox').closest('[data-oauth-provider]')
    expect(card?.textContent).toContain('대상 Keeper 필요')
    expect(card?.textContent).not.toContain('OAuth 바로 가능')
    expect(section.queryByRole('button', { name: 'Dropbox OAuth로 바로 연결' })).toBeNull()
    // It is a job of its own, after every way to connect a folder.
    const heading = view.getByRole('heading', { name: 'Keeper에 클라우드 계정 연결하기' })
    const lastWay = view.getByText('고급: 임의 경로·CLI로 폴더 등록·해제하기')
    expect(lastWay.compareDocumentPosition(heading) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  })

  it('shows the declared app-making page before any Keeper exists', async () => {
    const server = setupCloudOAuthHost()
    server.keepers = []
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    fireEvent.click(section.getByRole('button', { name: 'Google Drive OAuth 앱 설정' }))
    const form = within(section.getByRole('form', { name: 'Google Drive OAuth 앱 설정' }))
    const guide = within(form.getByRole('list', { name: 'Google Drive 앱 만드는 순서' }))
    expect(guide.getByRole('link', { name: /Google Drive 앱 만들기 페이지 열기/ }).getAttribute('href'))
      .toBe(GOOGLE_SETUP.url)
    // The callback step shows the server's address in place of a declared value.
    expect(guide.getByText(CALLBACK_URL)).toBeTruthy()
    fireEvent.click(form.getByRole('button', { name: '취소' }))
    // Dropbox declares no steps, so its form shows none.
    fireEvent.click(section.getByRole('button', { name: 'Dropbox OAuth 앱 설정' }))
    const dropboxForm = within(section.getByRole('form', { name: 'Dropbox OAuth 앱 설정' }))
    expect(dropboxForm.queryByRole('list', { name: 'Dropbox 앱 만드는 순서' })).toBeNull()
    expect(dropboxForm.getByText(CALLBACK_URL)).toBeTruthy()
    expect(dropboxForm.queryByLabelText('Google OAuth JSON 불러오기')).toBeNull()
  })

  it.each([
    ['missing', [], [], '내려받기 페이지 열기'],
    ['found', [drivePreset(null)], [], '바로 연결을 누르세요'],
    ['found', [drivePreset(null, true)], [], '다른 이름으로 연결하세요'],
    ['connected', [drivePreset('gdrive')], [sharedFolder('gdrive', true)], 'gdrive'],
    ['needs_check', [drivePreset('gdrive')], [sharedFolder('gdrive', false)], '경로를 확인해야 합니다'],
  ] as const)('offers the folder route by what the server found: %s', async (kind, presets, folders, shown) => {
    const server = setupCloudOAuthHost()
    server.presets = [...presets]
    server.folders = [...folders]
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    const route = await section.findByRole('region', { name: '길 1 · 폴더로 연결' })
    await waitFor(() => expect(route.getAttribute('data-drive-folder')).toBe(kind))
    expect(route.textContent).toContain(shown)
    expect(section.getByRole('region', { name: '길 2 · Google MCP 도구' })).toBeTruthy()
  })

  it('lists only cloud drive OAuth providers, configures Google Drive app once, and enables one-touch login', async () => {
    const server = setupCloudOAuthHost()
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))

    // The folder route draws the one-touch card, so the name appears twice in the Drive card.
    expect(view.container.querySelector('[data-oauth-provider="googledrive"]')).not.toBeNull()
    expect(section.getByText('Dropbox')).toBeTruthy()
    expect(section.getByText('Box')).toBeTruthy()
    // Non-storage providers like GitHub stay out of Storage OAuth cards.
    expect(section.queryByText('GitHub')).toBeNull()
    expect(section.getByText(/다른 연결 Keeper:/).textContent).toContain('composer')
    expect(section.getByRole('button', { name: 'Dropbox OAuth로 바로 연결' })).toBeTruthy()
    expect(section.queryByRole('button', { name: 'Google Drive OAuth로 바로 연결' })).toBeNull()

    fireEvent.click(section.getByRole('button', { name: 'Google Drive OAuth 앱 설정' }))
    const form = within(section.getByRole('form', { name: 'Google Drive OAuth 앱 설정' }))
    expect(form.getByText(CALLBACK_URL)).toBeTruthy()
    expect(form.getByRole('link', { name: /Google Drive 앱 만들기 페이지 열기/ }).getAttribute('href'))
      .toBe(GOOGLE_SETUP.url)
    fireEvent.input(form.getByRole('textbox', { name: 'Client ID' }), { target: { value: 'google-client-123' } })
    fireEvent.input(form.getByLabelText('Client Secret'), { target: { value: 'google-secret-456' } })
    fireEvent.click(form.getByRole('button', { name: '앱 저장' }))

    await section.findByText(/Google Drive OAuth 앱을 저장했습니다/)
    expect(server.clientPosts).toEqual([{
      provider: 'googledrive',
      client_id: 'google-client-123',
      client_secret: 'google-secret-456',
    }])
    expect(await section.findByRole('button', { name: 'Google Drive OAuth로 바로 연결' })).toBeTruthy()
  })

  it('previews only a matching Google web app locally, clears stale values, and saves just its credentials on submit', async () => {
    const server = setupCloudOAuthHost()
    const view = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await view.findByRole('button', { name: 'Google Drive OAuth 앱 설정' }))
    const form = within(view.getByRole('form', { name: 'Google Drive OAuth 앱 설정' }))
    const input = form.getByLabelText('Google OAuth JSON 불러오기')
    const id = form.getByLabelText<HTMLInputElement>('Client ID')
    const secret = form.getByLabelText<HTMLInputElement>('Client Secret')
    const web = { client_id: 'web-id', client_secret: 'web-secret', project_id: 'local-only', redirect_uris: [CALLBACK_URL] }
    let finish!: (data: string) => void
    const slow = new Promise<string>(resolve => { finish = resolve })
    fireEvent.change(input, { target: { files: [{ text: () => slow }] } })
    fireEvent.input(id, { target: { value: 'manual-id' } })
    await act(async () => { finish(JSON.stringify({ web })) })
    expect([id.value, secret.value]).toEqual(['manual-id', ''])
    for (const bad of [
      '{ "client_secret":"web-secret",',
      { installed: web },
      { type: 'service_account', private_key: 'web-secret' },
      { web: { ...web, client_secret: '  ' } },
      { web: { ...web, redirect_uris: [CALLBACK_URL + '/'] } },
    ]) {
      selectGoogleApp(input, { web })
      await waitFor(() => expect(secret.value).toBe(web.client_secret))
      selectGoogleApp(input, bad)
      expect((await form.findByRole('alert')).textContent).not.toContain('web-secret')
      expect([id.value, secret.value]).toEqual(['', ''])
    }
    selectGoogleApp(input, { web })
    await waitFor(() => expect([id.value, secret.value]).toEqual(['web-id', 'web-secret']))
    expect(form.queryByRole('alert')).toBeNull()
    expect(server.clientPosts).toEqual([])
    expect(server.loginPosts).toEqual([])
    fireEvent.click(form.getByRole('button', { name: '앱 저장' }))
    await waitFor(() => expect(server.clientPosts).toEqual([{
      provider: 'googledrive', client_id: 'web-id', client_secret: 'web-secret',
    }]))
  })

  it('completes one-click Dropbox OAuth popup flow, toggles switch, and disconnects with two-step confirm', async () => {
    const server = setupCloudOAuthHost()
    const fakePopup = {
      closed: false,
      location: { href: 'about:blank' },
      close: vi.fn(),
    } as unknown as Window
    vi.spyOn(window, 'open').mockReturnValue(fakePopup)

    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))

    fireEvent.click(section.getByRole('button', { name: 'Dropbox OAuth로 바로 연결' }))
    await section.findByText(/Dropbox 인증 창이 열렸습니다/)
    expect(server.loginPosts).toEqual([{ keeper: 'sangsu', provider: 'dropbox' }])

    // Simulate same-origin popup completion postMessage from OAuth callback page.
    window.dispatchEvent(new MessageEvent('message', {
      origin: window.location.origin,
      source: fakePopup,
      data: { type: 'masc:oauth-complete', ok: true, keeper: 'sangsu', provider: 'dropbox' },
    }))

    await section.findByText(/Dropbox 연결 완료 \(도구 2개 발견\)/)
    await section.findByText('연결됨 · 도구 2개')

    fireEvent.click(section.getByRole('button', { name: 'Dropbox 일시 중지' }))
    await section.findByText(/sangsu의 Dropbox 연결을 일시 중지했습니다/)
    expect(server.switchPosts).toEqual([{ keeper: 'sangsu', provider: 'dropbox', enabled: false }])

    fireEvent.click(section.getByRole('button', { name: 'Dropbox OAuth 해제' }))
    const confirmRegion = within(section.getByRole('region', { name: 'Dropbox OAuth 해제 확인' }))
    fireEvent.click(confirmRegion.getByRole('button', { name: '해제 확인' }))
    await section.findByText(/sangsu의 Dropbox OAuth 연결을 해제했습니다/)
    expect(server.disconnectPosts).toEqual([{ keeper: 'sangsu', provider: 'dropbox' }])
    await waitFor(() => expect(section.getByRole('button', { name: 'Dropbox OAuth로 바로 연결' })).toBeTruthy())
  })

  it.each(['attached', 'keepers'])('keeps the successful change when the %s refresh fails and retries only the read', async failed => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    const view = render(html`<${SharedStoragePanel} />`)
    const region = await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' })
    const section = within(region)
    server.attachedFails = failed === 'attached'
    server.keepersFails = failed === 'keepers'
    fireEvent.click(section.getByRole('button', { name: 'Dropbox 일시 중지' }))
    const retry = await view.findByRole('button', { name: '연결 상태 다시 불러오기' })
    expect(section.getByText(/sangsu의 Dropbox 연결을 일시 중지했습니다/)).toBeTruthy()
    expect(section.getByRole('alert').textContent).toContain('연결 상태')
    expect(section.queryByRole('button', { name: 'Dropbox 일시 중지' })).toBeNull()
    expect(section.queryByText(/등록된 Keeper가 아직 없습니다/)).toBeNull()
    server.attachedFails = false
    server.keepersFails = false
    fireEvent.click(retry)
    expect(await section.findByRole('button', { name: 'Dropbox 다시 켜기' })).toBeTruthy()
    expect(section.queryByRole('alert')).toBeNull()
    expect(server.switchPosts).toHaveLength(1)
  })

  it.each(['attached', 'keepers'])('keeps the new Keeper selectable and retries only the failed %s read', async failed => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    fireEvent.click(section.getByRole('button', { name: 'Dropbox 일시 중지' }))
    await section.findByText(/sangsu의 Dropbox 연결을 일시 중지했습니다/)
    await section.findByRole('button', { name: 'Dropbox 다시 켜기' })

    server.dropboxAttached = false
    server.attachedFails = failed === 'attached'
    server.keepersFails = failed === 'keepers'
    const selector = section.getByRole('combobox', { name: 'OAuth 대상 Keeper' })
    fireEvent.change(selector, { target: { value: 'composer' } })
    const retry = await view.findByRole('button', { name: '연결 상태 다시 불러오기' })
    expect(section.queryByText(/sangsu의 Dropbox/)).toBeNull()
    expect(section.queryByRole('button', { name: 'Dropbox 다시 켜기' })).toBeNull()
    expect(section.getByRole('combobox', { name: 'OAuth 대상 Keeper' })).toBe(selector)
    expect((selector as HTMLSelectElement).value).toBe('composer')
    expect(selector.hasAttribute('disabled')).toBe(false)

    server.attachedFails = false
    server.keepersFails = false
    fireEvent.click(retry)
    expect(await section.findByRole('button', { name: 'Dropbox OAuth로 바로 연결' })).toBeTruthy()
    expect(server.switchPosts).toEqual([{ keeper: 'sangsu', provider: 'dropbox', enabled: false }])
  })

  it('names a drive\'s other accounts, points to where they are managed, and says a detach reaches default alone', async () => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    server.dropboxOtherAccounts = ['work']
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    const note = (await section.findByText(/이 카드의 연결과 해제는 default 계정에만 닿고/)).closest('p')!
    expect(note.textContent).toContain('일시 중지는 모든 계정에 걸립니다')
    expect(note.textContent).toContain('work')
    expect(within(note).getByRole('link', { name: 'Keeper 설정' }).getAttribute('href'))
      .toBe('#/keepers/sangsu/config?section=oauth&provider=dropbox')
    fireEvent.click(section.getByRole('button', { name: 'Dropbox OAuth 해제' }))
    const confirm = within(section.getByRole('region', { name: 'Dropbox OAuth 해제 확인' }))
    expect(confirm.getByText(/default 계정만 해제합니다/).textContent).toContain('work')
  })

  it('blocks a repeat change until the latest overlapping refresh settles', async () => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    const pending: Array<() => void> = []
    server.beforeAttached = () => new Promise<void>(resolve => pending.push(resolve))
    fireEvent.click(section.getByRole('button', { name: 'Dropbox 일시 중지' }))
    await section.findByText(/sangsu의 Dropbox 연결을 일시 중지했습니다/)
    await waitFor(() => expect(pending.length).toBeGreaterThan(0))
    const previous = pending.length
    await act(async () => { keeperIdentityChanges.value += 1 })
    await waitFor(() => expect(pending.length).toBeGreaterThan(previous))
    await act(async () => { pending.slice(0, previous).forEach(finish => finish()) })

    server.beforeAttached = undefined
    server.attachedFails = true
    const stale = section.queryByRole('button', { name: 'Dropbox 일시 중지' })
    if (stale) fireEvent.click(stale)
    await act(async () => pending[previous]!())
    const retry = await section.findByRole('button', { name: '연결 상태 다시 불러오기' })
    server.attachedFails = false
    fireEvent.click(retry)
    expect(await section.findByRole('button', { name: 'Dropbox 다시 켜기' })).toBeTruthy()
    expect(server.switchPosts).toHaveLength(1)
  })

  it('keeps the newer refresh busy when switching the Keeper aborts a previous read', async () => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    const view = render(html`<${SharedStoragePanel} />`)
    const region = await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' })
    const selector = within(region).getByRole('combobox', { name: 'OAuth 대상 Keeper' })
    const pending = new Map<string, () => void>()
    server.beforeAttached = keeper => new Promise<void>(resolve => pending.set(keeper, resolve))
    fireEvent.change(selector, { target: { value: 'composer' } })
    expect(within(region).queryByRole('button', { name: 'Dropbox 일시 중지' })).toBeNull()
    expect(within(region).queryByRole('button', { name: 'Dropbox OAuth 해제' })).toBeNull()
    await waitFor(() => expect(pending.has('composer')).toBe(true))
    fireEvent.change(selector, { target: { value: 'sangsu' } })
    await waitFor(() => expect(pending.has('sangsu')).toBe(true))
    await act(async () => pending.get('composer')!())
    expect(region.getAttribute('aria-busy')).toBe('true')
    await act(async () => pending.get('sangsu')!())
    await waitFor(() => expect(region.getAttribute('aria-busy')).toBe('false'))
    expect((selector as HTMLSelectElement).value).toBe('sangsu')
    expect(within(region).queryByRole('alert')).toBeNull()
    expect(within(region).getByRole('button', { name: 'Dropbox 일시 중지' })).toBeTruthy()
  })

  it('refuses to overwrite unreadable app files and fails closed when attached-tools read fails', async () => {
    const server = setupCloudOAuthHost()
    server.boxProblem = 'cannot read box app file'
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    expect(section.getByText('cannot read box app file')).toBeTruthy()
    expect(section.queryByRole('button', { name: 'Box OAuth 앱 설정' })).toBeNull()
    expect(section.queryByRole('button', { name: 'Box OAuth로 바로 연결' })).toBeNull()
    view.unmount()

    server.attachedFails = true
    await expectHiddenAfterFailedRead('/api/v1/keepers/oauth/attached-tools?keeper=sangsu')
  })

  it('hides cloud drive OAuth for read-only admins, workers, keeper-filtered, and addon views', async () => {
    setupCloudOAuthHost()
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    const roView = render(html`<${SharedStoragePanel} />`)
    await roView.findByText(/아직 등록된 공유 폴더가 없습니다/)
    expect(roView.queryByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' })).toBeNull()
    roView.unmount()

    authSession.value = makeSignedInSession()
    const keeperView = render(html`<${SharedStoragePanel} keeper="sangsu" />`)
    await keeperView.findByText(/sangsu 이름으로 등록된 폴더/)
    expect(keeperView.queryByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' })).toBeNull()
  })

  it('fails closed on switch_problem, row callback problem, unreadable row problem, keeper roster failure, and resets state across session epoch', async () => {
    const server = setupCloudOAuthHost()
    server.dropboxAttached = true
    server.dropboxSwitchProblem = 'switch store unreadable'
    server.boxDeclProblem = 'box declaration unreadable'
    const view = render(html`<${SharedStoragePanel} />`)
    const section = within(await view.findByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))

    // Unreadable switch store must never render green '연결됨' or enable toggle.
    expect(section.getByText('스위치 확인 필요')).toBeTruthy()
    expect(section.queryByText(/연결됨/)).toBeNull()
    expect(section.getByRole('button', { name: 'Dropbox 다시 켜기' }).hasAttribute('disabled')).toBe(true)

    // Unreadable row declaration without app_state must never offer overwrite app form.
    expect(section.getByText('box declaration unreadable')).toBeTruthy()
    expect(section.queryByRole('button', { name: 'Box OAuth 앱 설정' })).toBeNull()

    // Open Google Drive app form, type secret, then bump session epoch -> state resets cleanly.
    fireEvent.click(section.getByRole('button', { name: 'Google Drive OAuth 앱 설정' }))
    const form = within(section.getByRole('form', { name: 'Google Drive OAuth 앱 설정' }))
    fireEvent.input(form.getByLabelText('Client Secret'), { target: { value: 'top-secret' } })
    server.dropboxAttached = false
    server.dropboxSwitchProblem = undefined
    server.dropboxCallbackProblem = 'requires https callback'
    bumpSessionEpoch()

    await waitFor(() => expect(view.queryByRole('form', { name: 'Google Drive OAuth 앱 설정' })).toBeNull())
    expect(await view.findByText('requires https callback')).toBeTruthy()
    const refreshed = within(view.getByRole('region', { name: 'Keeper에 클라우드 계정 연결하기' }))
    expect(refreshed.getByText('콜백 URL 확인 필요')).toBeTruthy()
    expect(refreshed.queryByRole('button', { name: 'Dropbox OAuth로 바로 연결' })).toBeNull()
    view.unmount()

    // Failing KeeperRosterNamesQuery must fail closed instead of drawing declaration-only rows.
    server.keepersFails = true
    await expectHiddenAfterFailedRead('KeeperRosterNamesQuery')
  })

  it('displays Google Drive quota, refresh, unlimited/error states and Google Workspace login actions', async () => {
    const server = setupCloudOAuthHost()
    server.googleAppOnFile = true
    server.googleDriveAttached = true
    server.googleDriveQuotaPayload = {
      status: 'ok',
      keeper: 'sangsu',
      account: 'default',
      email: 'yousleepwhen@gmail.com',
      display_name: 'You Sleep When',
      usage_bytes: '177533083345',
      limit_bytes: '32985348833280',
      usage_in_drive_bytes: '121591883199',
      usage_in_trash_bytes: '0',
      unlimited: false,
      observed_at: 1797266400,
    }
    server.googleSuiteRows = [
      {
        provider: 'googletasks',
        provider_label: 'Google Tasks',
        attached: false,
        app_state: { kind: 'on_file' },
      },
      {
        provider: 'googledocs',
        provider_label: 'Google Docs',
        attached: true,
        enabled: true,
        tools: ['read_doc', 'create_doc'],
        also_on: ['composer'],
        app_state: { kind: 'on_file' },
      },
      {
        provider: 'gmail',
        provider_label: 'Gmail',
        attached: false,
        also_on: [],
        app_state: { kind: 'on_file' },
      },
    ]

    const view = render(html`<${SharedStoragePanel} />`)
    const meter = await view.findByTestId('google-drive-quota-meter')
    expect(meter.textContent).toContain('165.3 GiB 사용 중')
    expect(meter.textContent).toContain('30.0 TiB 전체')
    expect(meter.textContent).toContain('사용률 0.5%')
    expect(meter.textContent).toContain('yousleepwhen@gmail.com')
    expect(meter.textContent).toContain('드라이브 113.2 GiB')

    // Manual refresh sends refresh=1 and reflects unlimited plan payload cleanly.
    server.googleDriveQuotaPayload = {
      status: 'ok',
      keeper: 'sangsu',
      account: 'default',
      email: 'corp@example.com',
      usage_bytes: '1073741824',
      limit_bytes: null,
      unlimited: true,
      observed_at: 1797266450,
    }
    fireEvent.click(within(meter).getByRole('button', { name: 'Google Drive 용량 새로고침' }))
    await waitFor(() => expect(server.googleDriveQuotaRequests.some(u => u.includes('refresh=1'))).toBe(true))
    expect(await view.findByText(/무제한 요금제/)).toBeTruthy()

    // Google Workspace suite strip lists sibling services with status, timeline link, and 1-click connect.
    const suite = view.getByTestId('google-workspace-suite')
    expect(suite.textContent).toContain('연결됨 · 도구 2개')
    expect(suite.textContent).toContain('Google Docs')
    expect(suite.textContent).toContain('Gmail')
    expect(within(suite).getByRole('button', { name: 'Gmail OAuth로 바로 연결' })).toBeTruthy()
    expect(within(suite).getByRole('button', { name: 'Google Tasks OAuth로 바로 연결' })).toBeTruthy()
    expect(within(suite).getByRole('link', { name: '활동' }).getAttribute('href')).toContain('service=googledocs')
    view.unmount()

    // Quota API error and malformed finite limit both render explicit alert without fabricating 0 B or unlimited.
    server.googleDriveQuotaPayload = {
      status: 'ok',
      keeper: 'sangsu',
      account: 'default',
      usage_bytes: '100',
      limit_bytes: 'not-a-number',
      unlimited: false,
    }
    const badLimitView = render(html`<${SharedStoragePanel} />`)
    expect(await badLimitView.findByText(/Google Drive 전체 용량 바이트 값을 해석하지 못했습니다/)).toBeTruthy()
    expect(badLimitView.queryByText(/무제한 요금제/)).toBeNull()
    badLimitView.unmount()

    server.googleDriveQuotaPayload = { status: 'error', keeper: 'sangsu', account: 'default', reason: 'HTTP 403' }
    const errView = render(html`<${SharedStoragePanel} />`)
    expect(await errView.findByText(/클라우드 용량을 불러오지 못했습니다: HTTP 403/)).toBeTruthy()
    expect(errView.queryByTestId('google-drive-quota-meter')).toBeNull()
  })

  it('shows the ready quota while another Drive account is still loading', async () => {
    const host = setupCloudOAuthHost()
    host.googleDriveAttached = true
    host.googleDriveOtherAccounts = ['work']
    host.googleDriveQuotaPayload = { status: 'ok', usage_bytes: '1', limit_bytes: '100', unlimited: false }
    let finish!: () => void
    const delayed = new Promise<void>(resolve => { finish = resolve })
    host.beforeQuota = async url => {
      if (url.searchParams.get('account') === 'work') await delayed
    }
    const view = render(html`<${SharedStoragePanel} />`)
    try {
      await waitFor(() => expect(host.googleDriveQuotaRequests).toHaveLength(2))
      await view.findByTestId('google-drive-quota-meter')
      expect(view.queryByTestId('google-drive-quota-meter-work')).toBeNull()
    } finally {
      await act(async () => { finish(); await delayed })
    }
    await view.findByTestId('google-drive-quota-meter-work')
  })

  it('finishes both Drive quota refreshes when the second account answers first', async () => {
    const host = setupCloudOAuthHost()
    host.googleDriveAttached = true
    host.googleDriveOtherAccounts = ['work']
    host.googleDriveQuotaPayload = { status: 'ok', usage_bytes: '1', limit_bytes: '100', unlimited: false }
    const view = render(html`<${SharedStoragePanel} />`)
    const first = within(await view.findByTestId('google-drive-quota-meter'))
    const other = within(await view.findByTestId('google-drive-quota-meter-work'))
    let finish!: () => void
    const delayed = new Promise<void>(resolve => { finish = resolve })
    host.beforeQuota = async url => {
      if (!url.searchParams.has('account')) await delayed
    }
    for (const account of ['default', 'work']) {
      host.googleDriveQuotaByAccount[account] = {
        status: 'ok', usage_bytes: '2', limit_bytes: '100', unlimited: false, email: account + '@example.com',
      }
    }
    const button = first.getByRole('button', { name: /용량 새로고침/ })
    try {
      fireEvent.click(button)
      await waitFor(() => expect(button.hasAttribute('disabled')).toBe(true))
      fireEvent.click(other.getByRole('button', { name: /용량 새로고침/ }))
      await other.findByText(/work@example.com/)
      expect(button.hasAttribute('disabled')).toBe(true)
    } finally {
      await act(async () => { finish(); await delayed })
    }
    await first.findByText(/default@example.com/)
    expect(button.hasAttribute('disabled')).toBe(false)
  })

  it('cancels the old Keeper’s in-flight Drive reads when selecting another Keeper', async () => {
    const host = setupCloudOAuthHost()
    host.googleDriveAttached = true
    host.googleDriveOtherAccounts = ['work']
    host.googleDriveQuotaPayload = { status: 'ok', usage_bytes: '1', limit_bytes: '100', unlimited: false }
    const signals: AbortSignal[] = []
    let finish!: () => void
    const delayed = new Promise<void>(resolve => { finish = resolve })
    host.beforeQuota = async (url, signal) => {
      if (url.searchParams.get('keeper') === 'sangsu') {
        if (signal) signals.push(signal)
        await delayed
      }
    }
    const view = render(html`<${SharedStoragePanel} />`)
    try {
      await waitFor(() => expect(signals).toHaveLength(2))
      fireEvent.change(view.getByRole('combobox', { name: 'OAuth 대상 Keeper' }), { target: { value: 'composer' } })
      await view.findByTestId('google-drive-quota-meter-work')
      expect(signals.every(signal => signal.aborted)).toBe(true)
      host.googleDriveQuotaPayload = { status: 'error', reason: 'expired response' }
    } finally {
      await act(async () => { finish(); await delayed })
    }
    expect(view.queryByText(/expired response/)).toBeNull()
    expect(view.getByTestId('google-drive-quota-meter')).toBeTruthy()
  })

  it('previews connected Google Drive quota when first Keeper is unattached and supports multi-account quota, app filing, and suite tabs', async () => {
    const server = setupCloudOAuthHost()
    server.googleAppOnFile = true
    // First Keeper (sangsu) is NOT attached, while composer (in also_on) has a 30 TiB Drive quota.
    server.googleDriveQuotaByAccount.default = {
      status: 'ok',
      keeper: 'composer',
      account: 'default',
      email: 'yousleepwhen@gmail.com',
      usage_bytes: '177533083345',
      limit_bytes: '32985348833280',
      unlimited: false,
    }
    const previewView = render(html`<${SharedStoragePanel} />`)
    const previewMeter = await previewView.findByTestId('google-drive-quota-meter')
    expect(previewMeter.textContent).toContain('composer 연결 계정 기준')
    expect(previewMeter.textContent).toContain('30.0 TiB 전체')
    fireEvent.click(within(previewMeter).getByRole('button', { name: 'composer 관리하기' }))
    const sel = previewView.getByRole('combobox', { name: 'OAuth 대상 Keeper' }) as HTMLSelectElement
    expect(sel.value).toBe('composer')
    previewView.unmount()

    // Multi-account mode: default + kidsnote both attached with separate quota bars, plus adding yhhjsjmk app.
    server.googleDriveAttached = true
    server.googleDriveOtherAccounts = ['kidsnote']
    server.googleFiledApps = [{ account: 'kidsnote', app_state: { kind: 'on_file' } }]
    server.googleDriveQuotaByAccount.kidsnote = {
      status: 'ok',
      keeper: 'sangsu',
      account: 'kidsnote',
      email: 'vincent.dev@kidsnote.com',
      usage_bytes: '10737418240',
      limit_bytes: '107374182400',
      unlimited: false,
    }
    server.googleSuiteRows = [
      {
        provider: 'gmail',
        provider_label: 'Gmail',
        attached: true,
        enabled: true,
        tools: ['list_messages'],
        also_on: [],
        app_state: { kind: 'on_file' },
        apps: [
          { account: 'default', app_state: { kind: 'on_file' } },
          { account: 'kidsnote', app_state: { kind: 'on_file' } },
        ],
        accounts: [{ account: 'default', tool_count: 30, discovered_at: 1 }],
      },
    ]

    const multiView = render(html`<${SharedStoragePanel} />`)
    const defaultMeter = await multiView.findByTestId('google-drive-quota-meter')
    const kidsnoteMeter = await multiView.findByTestId('google-drive-quota-meter-kidsnote')
    expect(defaultMeter.textContent).toContain('yousleepwhen@gmail.com')
    expect(defaultMeter.textContent).toContain('30.0 TiB 전체')
    expect(kidsnoteMeter.textContent).toContain('vincent.dev@kidsnote.com')
    expect(kidsnoteMeter.textContent).toContain('100.0 GiB 전체')

    // Switch Google Workspace suite tab to kidsnote -> Gmail shows 1-click connect for kidsnote.
    const suite = multiView.getByTestId('google-workspace-suite')
    fireEvent.click(within(suite).getByRole('tab', { name: 'kidsnote' }))
    expect(within(suite).getByRole('button', { name: 'Gmail (kidsnote) OAuth로 바로 연결' })).toBeTruthy()

    // Open "+ 다른 Google 계정 추가", reject invalid alias, then file yhhjsjmk Personal OAuth app.
    fireEvent.click(multiView.getByRole('button', { name: 'Google Drive 다른 계정 추가' }))
    const aliasInput = multiView.getByLabelText('Google 계정 별칭')
    fireEvent.input(aliasInput, { target: { value: 'default' } })
    expect(multiView.getByText(/default는 기본 계정 이름입니다/)).toBeTruthy()

    fireEvent.input(aliasInput, { target: { value: 'yhhjsjmk' } })
    const appForm = await multiView.findByRole('form', { name: 'yhhjsjmk Google OAuth 앱 설정' })
    selectGoogleApp(within(appForm).getByLabelText('Google OAuth JSON 불러오기'), {
      web: { client_id: 'cid-yhh', client_secret: 'sec-yhh', redirect_uris: [CALLBACK_URL] },
    })
    await waitFor(() => expect(within(appForm).getByLabelText<HTMLInputElement>('yhhjsjmk Client Secret').value).toBe('sec-yhh'))
    expect(server.clientPosts).toEqual([])
    fireEvent.submit(appForm)
    await waitFor(() => expect(server.clientPosts).toEqual([{
      provider: 'googledrive', account: 'yhhjsjmk', client_id: 'cid-yhh', client_secret: 'sec-yhh',
    }]))
    expect(await multiView.findByRole('button', { name: 'yhhjsjmk 계정 OAuth로 바로 연결' })).toBeTruthy()
    // Suite tab switches to the newly filed secondary account after snapshot reload.
    await waitFor(() => {
      const tab = within(multiView.getByTestId('google-workspace-suite')).getByRole('tab', { name: 'yhhjsjmk' })
      expect(tab.getAttribute('aria-selected')).toBe('true')
    })

    // Disconnect secondary Google Drive account with explicit account parameter.
    fireEvent.click(within(kidsnoteMeter).getByRole('button', { name: 'kidsnote Google Drive 해제' }))
    const disconnectRegion = await multiView.findByRole('region', { name: 'kidsnote Google Drive 해제 확인' })
    fireEvent.click(within(disconnectRegion).getByRole('button', { name: '해제 확인' }))
    await waitFor(() => {
      expect(server.disconnectPosts.some(p => p.provider === 'googledrive' && p.account === 'kidsnote')).toBe(true)
    })
    await waitFor(() => expect(multiView.queryByTestId('google-drive-quota-meter-kidsnote')).toBeNull())
  })

  it('fails closed on apps_problem, unreadable secondary catalogs, clears secrets, supports secondary-only Drive switch, and unsticks aborted quota refresh', async () => {
    const server = setupCloudOAuthHost()
    server.googleAppOnFile = true
    server.googleDriveAttached = false
    server.googleDriveEnabled = true
    server.googleDriveOtherAccounts = ['kidsnote', 'broken']
    server.googleDriveOtherAccountProblems = { broken: 'catalog corrupt' }
    server.googleDriveAlsoOn = ['composer', 'retired-keeper']
    server.googleDriveQuotaByAccount.kidsnote = {
      status: 'ok',
      keeper: 'sangsu',
      account: 'kidsnote',
      email: 'vincent.dev@kidsnote.com',
      usage_bytes: '1073741824',
      limit_bytes: '10737418240',
      unlimited: false,
    }
    server.googleSuiteRows = [
      {
        provider: 'gmail',
        provider_label: 'Gmail',
        attached: true,
        enabled: true,
        tools: ['list_messages'],
        also_on: [],
        app_state: { kind: 'problem', problem: 'default app corrupt' },
        apps: [
          { account: 'default', app_state: { kind: 'problem', problem: 'default app corrupt' } },
          { account: 'kidsnote', app_state: { kind: 'on_file' } },
          { account: 'broken', app_state: { kind: 'on_file' } },
        ],
        accounts: [
          { account: 'default', tool_count: 30, discovered_at: 1 },
          { account: 'broken', problem: 'broken gmail catalog' },
        ],
      },
    ]

    const view = render(html`<${SharedStoragePanel} />`)
    // Secondary-only Drive with 1 healthy + 1 broken account never inflates the connected count or renders green.
    const driveCard = await view.findByTestId('google-drive-quota-meter-kidsnote')
    expect(driveCard.textContent).toContain('vincent.dev@kidsnote.com')
    expect(view.getByText('계정 1개 연결 · 1개 확인 필요')).toBeTruthy()
    expect(view.getByRole('button', { name: 'Google Drive 일시 중지' })).toBeTruthy()
    expect(view.getByText(/\[broken\] 계정 카탈로그를 읽을 수 없습니다: catalog corrupt/)).toBeTruthy()

    // Non-roster also_on name is rendered as static text, not an interactive button.
    expect(view.getByRole('button', { name: 'composer' })).toBeTruthy()
    expect(view.queryByRole('button', { name: 'retired-keeper' })).toBeNull()
    expect(view.getByText('retired-keeper')).toBeTruthy()

    // Per-account suite status: default shows app error, kidsnote is healthy/connectable, broken shows 설정 확인 (never green).
    const suite = view.getByTestId('google-workspace-suite')
    expect(within(suite).getByText('앱 오류')).toBeTruthy()
    fireEvent.click(within(suite).getByRole('tab', { name: 'kidsnote' }))
    expect(within(suite).getByRole('button', { name: 'Gmail (kidsnote) OAuth로 바로 연결' })).toBeTruthy()
    expect(within(suite).queryByText('앱 오류')).toBeNull()
    fireEvent.click(within(suite).getByRole('tab', { name: 'broken' }))
    expect(within(suite).getByText('설정 확인')).toBeTruthy()
    expect(within(suite).queryByText(/연결됨/)).toBeNull()

    // Secret clearing on secondary form Cancel & alias switch.
    fireEvent.click(view.getByRole('button', { name: 'Google Drive 다른 계정 추가' }))
    const aliasInput = view.getByLabelText('Google 계정 별칭')
    fireEvent.input(aliasInput, { target: { value: 'temp1' } })
    const form1 = await view.findByRole('form', { name: 'temp1 Google OAuth 앱 설정' })
    fireEvent.input(within(form1).getByLabelText('temp1 Client Secret'), { target: { value: 'top-secret' } })
    fireEvent.input(aliasInput, { target: { value: 'temp2' } })
    const form2 = await view.findByRole('form', { name: 'temp2 Google OAuth 앱 설정' })
    expect((within(form2).getByLabelText('temp2 Client Secret') as HTMLInputElement).value).toBe('')
    fireEvent.click(within(form2).getByRole('button', { name: '취소' }))

    // Manual quota refresh aborted by identitySeq reload must NOT leave Refresh button stuck disabled.
    let releaseRefresh!: () => void
    server.beforeQuota = async (url, signal) => {
      if (url.searchParams.get('refresh') === '1') {
        await new Promise<void>(resolve => {
          releaseRefresh = resolve
          signal?.addEventListener('abort', () => resolve(), { once: true })
        })
      }
    }
    const refreshBtn = within(driveCard).getByRole('button', { name: 'kidsnote Google Drive 용량 새로고침' })
    fireEvent.click(refreshBtn)
    await waitFor(() => expect((refreshBtn as HTMLButtonElement).disabled).toBe(true))
    act(() => { keeperIdentityChanges.value += 1 })
    releaseRefresh?.()
    await waitFor(() => {
      const updated = within(view.getByTestId('google-drive-quota-meter-kidsnote')).getByRole('button', { name: 'kidsnote Google Drive 용량 새로고침' })
      expect((updated as HTMLButtonElement).disabled).toBe(false)
    })
    view.unmount()

    // When only broken secondary accounts exist, card header warns instead of showing green connected.
    server.beforeQuota = undefined
    server.googleDriveOtherAccounts = ['broken']
    const brokenOnlyView = render(html`<${SharedStoragePanel} />`)
    expect(await brokenOnlyView.findByText('계정 확인 필요')).toBeTruthy()
    expect(brokenOnlyView.queryByText(/연결됨/)).toBeNull()
    brokenOnlyView.unmount()

    // apps_problem blocks secondary app overwrite form fail-closed.
    server.googleDriveOtherAccounts = ['kidsnote', 'broken']
    server.googleAppsProblem = 'apps dir unreadable'
    const appsProbView = render(html`<${SharedStoragePanel} />`)
    fireEvent.click(await appsProbView.findByRole('button', { name: 'Google Drive 다른 계정 추가' }))
    expect(appsProbView.queryByLabelText('Google 계정 별칭')).toBeNull()
    expect(appsProbView.getAllByText(/apps dir unreadable/).length).toBeGreaterThan(0)
  })
})
