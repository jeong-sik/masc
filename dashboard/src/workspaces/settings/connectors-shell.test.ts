// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { ROUTE, settingsConnectorsPath } from '../../routes/paths'
import { SETTINGS_PAGES } from './settings-catalog'
import {
  currentRoute,
  evaluateRouteAccess,
  navigate,
  resetRouterForTests,
  resolveRoute,
} from '../../routes/router'
import { buildPaletteCommands } from '../../shell/command-palette'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, makeSignedOutSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlGateConnectorNamesEnvelope,
  gqlGateConnectorsEnvelope,
  isGateConnectorNamesRead,
  isGateConnectorsRead,
} from '../../test-support/gate-connectors-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import {
  fetchConnectorAuditApi,
  fetchConnectorRosterApi,
  formatTriggerPolicy,
  isKnownTriggerPolicy,
  parseTriggerPolicy,
  triggerPolicyLabelKo,
  useConnectorNameDirectory,
} from './connectors-shared'
import { bumpSessionEpoch } from '../../core/auth'
import { decodeCheck } from './connector-check'
import { ConnectorsPanel } from './connectors-panel'
import { SettingsWorkspace } from './index'

const { saveTriggerPolicy } = vi.hoisted(() => ({
  saveTriggerPolicy: vi.fn<(connector: 'slack' | 'discord', policy: string) => Promise<void>>(),
}))

vi.mock('./connector-policy-save', () => ({ saveTriggerPolicy }))

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const SAMPLE_CONNECTORS = [
  {
    connector_id: 'slack',
    display_name: 'Slack',
    channel: 'slack',
    status: 'connected',
    connected: true,
    error: '',
    enabled: true,
    config_state: { state: 'enabled' },
    gateway_state: 'connected',
    trigger_policy: 'mention_or_thread',
    slack_apps: {
      apps: [
        {
          keeper_name: 'sangsu',
          phase: 'open',
          connected: true,
          gateway_state: 'connected',
          bot_user_id: 'U0987SANGSU',
          bot_name: null,
          workspace_id: 'T0123ABC',
          workspace_name: null,
          error: null,
          granted_scopes: null,
        },
        {
          keeper_name: 'luna',
          phase: 'closed',
          connected: false,
          gateway_state: 'disconnected',
          bot_user_id: null,
          bot_name: null,
          workspace_id: 'T0123ABC',
          workspace_name: null,
          error: null,
          granted_scopes: null,
        },
      ],
      stray_files: [],
      folder_error: null,
    },
  },
  {
    connector_id: 'discord',
    display_name: 'Discord',
    channel: 'discord',
    status: 'connected',
    connected: true,
    error: '',
    binding_store_read_ok: true,
    configured_bindings: [],
    configured_targets: [
      {
        target_kind: 'channel',
        target_id: '1001',
        keeper_name: 'sangsu',
        trigger: null,
        unmentioned: 'passive',
      },
      {
        target_kind: 'server',
        target_id: '2001',
        keeper_name: 'sol',
        trigger: 'mention_only',
        unmentioned: 'wake',
      },
    ],
    enabled: true,
    config_state: { state: 'enabled' },
    gateway_state: 'connected',
    bot_token_present: true,
    trigger_policy: 'mention_or_thread',
    bot_user_name: 'masc-bot',
    guild_count: 2,
    directory_state: 'complete',
    directory_authentication_failed: [],
    directory_permission_denied: [],
    directory_errors: [],
  },
  {
    connector_id: 'telegram',
    display_name: 'Telegram',
    channel: 'telegram',
    status: 'offline',
    connected: false,
    error: '',
    binding_store_read_ok: true,
    enabled: true,
    configured_bindings: [],
  },
  {
    connector_id: 'imessage',
    display_name: 'iMessage',
    channel: 'imessage',
    status: 'offline',
    connected: false,
    error: '',
    binding_store_read_ok: true,
    enabled: true,
    configured_bindings: [],
  },
]

describe('settings/connectors shell, routing, RBAC & shared contracts', () => {
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    resetAuthStateForTests()
    resetRouterForTests('/lanes')
    resetShellStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
  })

  afterEach(() => {
    cleanup()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  const checkReply = { schema: 'masc.connector_check.v1', name: 'slack', keeper: 'sangsu',
    checked_at: '2026-12-15T02:53:10Z', status: 'verified' }

  it('refuses another account, a malformed time and a service-incompatible check', () => {
    const target = { name: 'slack', keeper: 'sangsu' } as const
    expect(decodeCheck(checkReply, target).verdict).toBe('verified')
    for (const change of [{ keeper: null }, { name: 'telegram' }, { status: 'unexpected' },
      { status: 'schema_ready' }, { checked_at: 'unknown' }, { schema: 'masc.connector_check.v2' }]) {
      expect(() => decodeCheck({ ...checkReply, ...change }, target)).toThrow()
    }
    const local = { name: 'imessage', keeper: null } as const
    expect(() => decodeCheck({ ...checkReply, ...local }, local)).toThrow()
  })

  function wireChecks(
    check: (body: unknown) => Promise<Response>,
    records: (path: string) => Response | Promise<Response>,
    connectors = () => jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS)),
    mutate?: (path: string, body: unknown) => Response,
  ) {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
      if (isGateConnectorsRead(url.pathname + url.search)) return connectors()
      if (url.pathname === '/api/v1/gate/connector/check') {
        expect(init?.method).toBe('POST')
        return check(JSON.parse(String(init?.body)))
      }
      if (mutate && init?.method === 'POST') return mutate(url.pathname + url.search, JSON.parse(String(init.body)))
      if (url.pathname.startsWith('/api/v1/external-activity')) return records(url.pathname)
      if (isKeepersRosterGqlUrl(url.pathname + url.search)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      if (url.pathname.endsWith('/status')) return jsonResponse({ recent_audit: [] })
      if (isGateConnectorNamesRead(url.pathname + url.search)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(gqlGateConnectorNamesEnvelope({
          connectorId: String(req?.vars.connector ?? 'slack'),
          scope: String(req?.vars.scope ?? 'CHANNEL'),
          mappings: [],
        }))
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
  }

  const latest = (entries: unknown[]) => jsonResponse({ schema: 'masc.external_activity.latest.v1', entries, next: null })
  const record = { id: 'a'.repeat(64), ts: 500, keeper: 'sangsu', service: 'discord', kind: 'ambient',
    state: 'received', label: 'room', installation: null, http_status: null, tenant_id: '341' }

  it('shows confirmed traffic separately from observations and attempts', async () => {
    authSession.value = makeSignedInSession()
    const records = vi.fn(() => latest([
      record,
      { ...record, id: 'b'.repeat(64), ts: 400, kind: 'reply', state: 'unconfirmed' },
      { ...record, id: 'c'.repeat(64), ts: 300, kind: 'post', state: 'confirmed' },
    ]))
    const check = vi.fn(async () => jsonResponse({}, 404))
    wireChecks(check, records)
    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    const panel = await view.findByRole('region', { name: 'Discord에서 주고받은 글' })
    await waitFor(() => expect(panel.querySelectorAll('time')).toHaveLength(3))
    expect(panel.querySelector('[data-slot="inbound"] time')).toBeNull()
    for (const [slot, ts] of [['outbound', 300], ['issue', 400], ['ambient', 500]] as const) {
      expect(panel.querySelector(`[data-slot="${slot}"] time`)?.getAttribute('datetime')).toBe(new Date(ts * 1000).toISOString())
    }
    expect(panel.querySelector('[data-slot="issue"] a')?.getAttribute('href')).toBe('#/keepers?view=connectors&receipt=' + 'b'.repeat(64))
    expect(records).toHaveBeenCalledWith('/api/v1/external-activity/latest')
    expect(view.getByRole('link', { name: /기기 연결/ }).getAttribute('href')).toContain('setup=add')
    expect(check).not.toHaveBeenCalled()
  })

  it('draws records only where there are some, and keeps them while they are read again', async () => {
    authSession.value = makeSignedInSession()
    let answer = () => {}
    const records = vi.fn((): Response | Promise<Response> => new Promise((resolve) => { answer = () => resolve(latest([])) }))
      .mockImplementationOnce(() => latest([record]))
    wireChecks(async () => jsonResponse({}, 404), records)
    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    const drawn = () => view.container.querySelector('[role=tabpanel] .conn-activity')
    await waitFor(() => expect(drawn()).not.toBeNull())
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await waitFor(() => expect(records).toHaveBeenCalledTimes(2))
    expect(drawn()).not.toBeNull()
    answer()
    await waitFor(() => expect(drawn()).toBeNull())
  })

  it('shows a missing supplemental file on the confirmed answer and its issue link', async () => {
    authSession.value = makeSignedInSession()
    const reply = { ...record, kind: 'reply', state: 'confirmed', uploads: [
      { count: 2, state: 'confirmed', required: true, remote_ids: ['598'] },
      { count: 1, state: 'not_sent', required: false },
    ] }
    const older = { ...record, id: 'b'.repeat(64), ts: 400, kind: 'post', state: 'not_sent' }
    wireChecks(async () => jsonResponse({}, 404), () => latest([reply, older]))
    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    const panel = await view.findByRole('region', { name: 'Discord에서 주고받은 글' })
    await waitFor(() => expect(panel.querySelectorAll('time')).toHaveLength(2))
    for (const slot of ['outbound', 'issue']) {
      const link = panel.querySelector(`[data-slot="${slot}"] a`)
      expect(link?.getAttribute('href')).toBe('#/keepers?view=connectors&receipt=' + reply.id)
      expect(link?.textContent).toContain('답변 확인 · 첨부 누락')
      expect(link?.getAttribute('aria-label')).toContain('첨부 누락')
    }
  })

  it('links a successful Slack post and an earlier reply with an unconfirmed file in personal history', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const slack = { ...record, service: 'slack', tenant_id: 'T0123ABC', state: 'confirmed' }
    const post = { ...slack, kind: 'post',
      uploads: [{ count: 1, state: 'confirmed', required: true, remote_ids: ['F123'] }] }
    const reply = { ...slack, id: 'b'.repeat(64), ts: 400, kind: 'reply',
      uploads: [{ count: 2, state: 'unconfirmed', required: false }] }
    const records = vi.fn(() => latest([post, reply]))
    wireChecks(async () => jsonResponse({}, 404), records)
    const view = render(html`<${ConnectorsPanel} connector="slack" />`)
    const panel = await view.findByRole('region', { name: 'Slack에서 주고받은 글' })
    await waitFor(() => expect(panel.querySelectorAll('time')).toHaveLength(2))
    expect(records).toHaveBeenCalledExactlyOnceWith('/api/v1/external-activity/mine/latest')
    expect(panel.querySelector('[data-slot="outbound"] a')?.getAttribute('href'))
      .toBe('#/keepers?view=connectors&receipt=' + post.id + '&scope=personal')
    const issue = panel.querySelector('[data-slot="issue"] a')
    expect(issue?.getAttribute('href')).toBe('#/keepers?view=connectors&receipt=' + reply.id + '&scope=personal')
    expect(issue?.textContent).toContain('답변 확인 · 첨부 미확인')
  })

  it('retries activity on refresh even when connector status remains unavailable', async () => {
    authSession.value = makeSignedInSession()
    const records = vi.fn(() => latest([record])).mockImplementationOnce(() => jsonResponse({}, 503))
    const failed = vi.fn(() => jsonResponse({}, 503))
    wireChecks(async () => jsonResponse({}, 404), records, failed)
    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    await view.findByTestId('connector-load-error-panel')
    await waitFor(() => expect(view.container.querySelector('[role=tabpanel] .conn-activity-pending')?.textContent)
      .toContain('불러오지 못했습니다'))
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await view.findByRole('link', { name: /채널 관찰 · sangsu/ })
    expect(records).toHaveBeenCalledTimes(2)
    expect(failed).toHaveBeenCalledTimes(2)
    expect(view.queryByTestId('connector-check')).toBeNull()
  })

  it('keeps the chosen Slack app on refresh and offers no Slack check once no Keeper app is left', async () => {
    authSession.value = makeSignedInSession()
    const slack = SAMPLE_CONNECTORS[0]!
    let removed = false
    const connectors = () => jsonResponse(gqlGateConnectorsEnvelope(removed
      ? [{ ...slack, slack_apps: { ...slack.slack_apps, apps: [] } }]
      : SAMPLE_CONNECTORS))
    const check = vi.fn(async () => jsonResponse(checkReply))
    wireChecks(check, () => latest([]), connectors)
    const view = render(html`<${ConnectorsPanel} keeper="sangsu" />`)
    const select = () => view.getByRole('combobox', { name: '점검할 Slack 앱' }) as HTMLSelectElement
    const refresh = () => fireEvent.click(view.getByRole('button', { name: /^새로고침/ }))
    await view.findByRole('button', { name: 'Slack 봇 계정 점검' })
    expect(select().value).toBe('sangsu')
    refresh()
    fireEvent.click(await view.findByRole('button', { name: 'Slack 봇 계정 점검' }))
    await waitFor(() => expect(check).toHaveBeenCalledWith({ name: 'slack', keeper: 'sangsu' }))
    expect(select().value).toBe('sangsu')
    removed = true
    refresh()
    await waitFor(() => expect(view.queryByRole('combobox', { name: '점검할 Slack 앱' })).toBeNull())
    expect(view.queryByRole('button', { name: 'Slack 봇 계정 점검' })).toBeNull()
    expect(check).toHaveBeenCalledTimes(1)
  })

  it('never checks Slack without naming a Keeper app, nor defaults to another Keeper’s app', async () => {
    authSession.value = makeSignedInSession()
    const check = vi.fn(async (body: unknown) => jsonResponse({ ...checkReply, keeper: (body as { keeper?: string }).keeper ?? null }))
    wireChecks(check, () => latest([]))
    const view = render(html`<${ConnectorsPanel} keeper="sol" />`)
    const select = await view.findByRole('combobox', { name: '점검할 Slack 앱' })
    expect(view.queryByRole('button', { name: 'Slack 봇 계정 점검' })).toBeNull()
    fireEvent.change(select, { target: { value: 'sangsu' } })
    fireEvent.click(view.getByRole('button', { name: 'Slack 봇 계정 점검' }))
    await waitFor(() => expect(check).toHaveBeenCalledExactlyOnceWith({ name: 'slack', keeper: 'sangsu' }))
  })

  it('checks only the chosen Slack app on demand and discards a late answer after a selection change', async () => {
    authSession.value = makeSignedInSession()
    let finish!: (response: Response) => void
    const check = vi.fn(async (body: unknown) => {
      if ((body as { keeper?: string }).keeper === 'sangsu') return new Promise<Response>(resolve => { finish = resolve })
      return jsonResponse({ ...checkReply, keeper: 'luna', status: 'unauthorized', error: 'private upstream detail' })
    })
    wireChecks(check, () => latest([]))
    const view = render(html`<${ConnectorsPanel} keeper="sangsu" />`)
    const select = await view.findByRole('combobox', { name: '점검할 Slack 앱' })
    const start = () => fireEvent.click(view.getByRole('button', { name: 'Slack 봇 계정 점검' }))
    start()
    await waitFor(() => expect(check).toHaveBeenCalledWith({ name: 'slack', keeper: 'sangsu' }))
    fireEvent.change(select, { target: { value: 'luna' } })
    start()
    await waitFor(() => expect(check).toHaveBeenCalledWith({ name: 'slack', keeper: 'luna' }))
    await view.findByText(/서비스에서 인증을 거부했습니다/)
    await act(async () => { finish(jsonResponse(checkReply)) })
    expect(view.queryByText(/봇 계정을 확인했습니다/)).toBeNull()
    expect(view.container.textContent).not.toContain('private upstream detail')
    expect(check).toHaveBeenCalledTimes(2)
  })

  it('opens the exact receipt in the member’s personal history without a Keeper or tenant in the URL', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    wireChecks(async () => jsonResponse({}, 404), () => latest([record]))
    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    expect((await view.findByRole('link', { name: /채널 관찰 · sangsu/ })).getAttribute('href'))
      .toBe('#/keepers?view=connectors&receipt=' + record.id + '&scope=personal')
  })

  it('drops operator receipts on a role change, keeps a failed read distinct from no traffic, and never probes as a worker', async () => {
    authSession.value = makeSignedInSession()
    const records = vi.fn((path: string) => path.endsWith('/mine/latest') ? jsonResponse({}, 503) : latest([record]))
    const check = vi.fn(async () => jsonResponse(checkReply))
    wireChecks(check, records)
    const renderPanel = () => html`<${ConnectorsPanel} connector="discord" />`
    const view = render(renderPanel())
    await view.findByRole('link', { name: /채널 관찰 · sangsu/ })
    act(() => {
      authSession.value = makeSignedInSession({ accountId: 'other', role: 'worker' })
      bumpSessionEpoch()
    })
    view.rerender(renderPanel())
    await waitFor(() => expect(records).toHaveBeenCalledWith('/api/v1/external-activity/mine/latest'))
    await waitFor(() => expect(view.container.querySelector('[role=tabpanel] .conn-activity-pending')?.textContent).toContain('불러오지 못했습니다'))
    expect(view.queryByRole('link', { name: /채널 관찰 · sangsu/ })).toBeNull()
    expect(view.queryByTestId('connector-check')).toBeNull()
    expect(view.queryByRole('link', { name: /기기 연결/ })).toBeNull()
    expect(check).not.toHaveBeenCalled()
  })

  it('resolves /settings, /settings/connectors and /connectors for members while keeping every other page admin-only', () => {
    expect(settingsConnectorsPath()).toBe('/settings/connectors')
    expect(settingsConnectorsPath({ connector: 'slack', keeper: 'sangsu' })).toBe(
      '/settings/connectors?connector=slack&keeper=sangsu',
    )
    expect(settingsConnectorsPath({ connector: '  ', keeper: '' })).toBe('/settings/connectors')

    expect(resolveRoute('/settings/connectors')).toMatchObject({
      path: ROUTE.settingsConnectors,
      workspace: 'settings',
      subroute: 'connectors',
      access: 'member',
      supportsTimeWindow: false,
      defaultProvenance: 'SYNCED',
    })
    expect(resolveRoute('#/connectors?connector=discord&keeper=sangsu')).toMatchObject({
      path: ROUTE.settingsConnectors,
      workspace: 'settings',
      subroute: 'connectors',
      query: { connector: 'discord', keeper: 'sangsu' },
      access: 'member',
    })
    expect(resolveRoute('#/settings?section=connectors&connector=slack')).toMatchObject({
      path: ROUTE.settingsConnectors,
      workspace: 'settings',
      subroute: 'connectors',
      query: { connector: 'slack' },
      access: 'member',
    })
    expect(resolveRoute('#/settings?section=connectors&connector=slack').query).not.toHaveProperty('section')
    expect(resolveRoute('/settings').access).toBe('member')
    expect(SETTINGS_PAGES.filter((page) => resolveRoute(`/settings?section=${page.id}`).access === 'member').map((page) => page.id))
      .toEqual(['connectors', 'repositories', 'prompts'])
    expect([...SETTINGS_PAGES.map((page) => page.id), 'toml', 'unknown'].filter((id) => resolveRoute(`/settings/${id}`).access === 'member'))
      .toEqual(['connectors', 'repositories', 'prompts'])
    expect(['toml', 'unknown'].map((id) => resolveRoute(`/settings?section=${id}`).access)).toEqual(['admin', 'admin'])

    const worker = makeSignedInSession({ role: 'worker' })
    const admin = makeSignedInSession({ role: 'admin' })
    const player = makePlayerSession()
    const signedOut = makeSignedOutSession({ google: true, github: false, local_operator: false })

    expect(evaluateRouteAccess(resolveRoute('/settings/connectors').access, worker)).toEqual({ allowed: true })
    expect(evaluateRouteAccess(resolveRoute('/connectors').access, worker)).toEqual({ allowed: true })
    expect(evaluateRouteAccess(resolveRoute('/settings').access, worker)).toEqual({ allowed: true })
    expect(evaluateRouteAccess(resolveRoute('/settings/storage').access, worker)).toEqual({ allowed: false, reason: 'admin_only' })
    expect(evaluateRouteAccess(resolveRoute('/settings/connectors').access, admin)).toEqual({ allowed: true })
    expect(evaluateRouteAccess(resolveRoute('/settings/connectors').access, player)).toEqual({ allowed: false, reason: 'role_restricted' })
    expect(evaluateRouteAccess(resolveRoute('/settings/connectors').access, signedOut)).toEqual({ allowed: false, reason: 'auth_required' })

    const workerPalette = buildPaletteCommands(worker)
    expect(workerPalette.find((cmd) => cmd.id === 'route:settings-connectors')?.locked).toBe(false)
    expect(workerPalette.find((cmd) => cmd.id === 'route:settings')?.locked).toBe(false)
    expect(workerPalette.find((cmd) => cmd.id === 'route:shared-storage')?.locked).toBe(true)
    expect(buildPaletteCommands(player).find((cmd) => cmd.id === 'route:settings-connectors')?.locked).toBe(true)
  })

  it('parses, validates, formats, and labels trigger policies without inventing wire values', () => {
    expect(isKnownTriggerPolicy('mention_or_thread')).toBe(true)
    expect(isKnownTriggerPolicy('mention_only')).toBe(true)
    expect(isKnownTriggerPolicy('all')).toBe(true)
    expect(isKnownTriggerPolicy('user_only:123456789012345678')).toBe(true)
    expect(isKnownTriggerPolicy('user_only:')).toBe(false)
    expect(isKnownTriggerPolicy('user_only:   ')).toBe(false)
    expect(isKnownTriggerPolicy('custom_policy')).toBe(false)
    expect(isKnownTriggerPolicy('')).toBe(false)
    expect(isKnownTriggerPolicy(null)).toBe(false)
    expect(isKnownTriggerPolicy(undefined)).toBe(false)

    expect(parseTriggerPolicy('mention_or_thread')).toEqual({ mode: 'mention_or_thread', userId: '' })
    expect(parseTriggerPolicy('mention_only')).toEqual({ mode: 'mention_only', userId: '' })
    expect(parseTriggerPolicy('all')).toEqual({ mode: 'all', userId: '' })
    expect(parseTriggerPolicy('user_only: 123456789012345678 ')).toEqual({ mode: 'user_only', userId: '123456789012345678' })
    expect(parseTriggerPolicy('unknown_policy')).toEqual({ mode: 'mention_or_thread', userId: '' })

    expect(formatTriggerPolicy('mention_or_thread', '')).toBe('mention_or_thread')
    expect(formatTriggerPolicy('mention_only', '')).toBe('mention_only')
    expect(formatTriggerPolicy('all', '')).toBe('all')
    expect(formatTriggerPolicy('user_only', ' 123456789012345678 ')).toBe('user_only:123456789012345678')
    expect(formatTriggerPolicy('user_only', '   ')).toBeNull()

    expect(triggerPolicyLabelKo('mention_or_thread')).toBe('@멘션 + 스레드')
    expect(triggerPolicyLabelKo('mention_only')).toBe('@멘션만')
    expect(triggerPolicyLabelKo('all')).toBe('모든 글')
    expect(triggerPolicyLabelKo('user_only:123456789012345678')).toBe('지정 사용자만 (123456789012345678)')
    expect(triggerPolicyLabelKo('custom_policy')).toBe('custom_policy')
    expect(triggerPolicyLabelKo(null)).toBe('미설정')
  })

  it('renders read-only Connectors view for non-admin members with zero config/schema fetches and only the pages a member may open in the menu', async () => {
    const requestedUrls: string[] = []
    authSession.value = makeSignedInSession({ role: 'worker' })
    resetRouterForTests('/settings/connectors')

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        const parsed = new URL(url, 'http://localhost')
        return jsonResponse({ channel: parsed.searchParams.get('name') ?? 'slack', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: String(req?.vars.connector ?? 'slack'),
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      return jsonResponse({ error: 'unexpected' }, 500)
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    expect(view.getByRole('heading', { level: 1 }).textContent).toBe('설정')
    expect(view.getByTestId('connectors-readonly-notice').textContent).toContain(
      '현재 읽기 전용 모드입니다. 연결 추가·변경은 관리자만 할 수 있습니다.',
    )

    await waitFor(() => {
      expect(view.getByTestId('connector-detail-slack')).toBeTruthy()
    })

    // Zero speculative 403 schema or admin-only fetches
    expect(requestedUrls.some(isGateConnectorsRead)).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/gate/connectors'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/config/effective'))).toBe(false)
    expect(requestedUrls.some((u) => isKeepersRosterGqlUrl(u) || u.includes('/api/v1/gate/keepers'))).toBe(false)
    // The learned-name list is the operator's: a member never asks for it.
    expect(requestedUrls.some(isGateConnectorNamesRead)).toBe(false)

    const nav = within(view.getByRole('navigation', { name: '설정 메뉴' }))
    expect(nav.getByRole('link', { name: '외부 연결' }).getAttribute('aria-current')).toBe('page')
    expect(nav.getAllByRole('link').map((link) => link.textContent)).toEqual(['한눈에 보기', '외부 연결', 'Git 저장소', '공유 프롬프트'])

    // A member changes no connection, so nothing here leads to the wizard.
    expect(view.queryByRole('link', { name: /기기 연결/ })).toBeNull()
  })

  it('renders admin view with connectorsTab above storageTab, switches all 4 messenger tabs, and syncs URL query', async () => {
    const requestedUrls: string[] = []
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings/connectors?keeper=sangsu')

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu', owner_kind: 'operator' }, { name: 'luna' }, { name: 'sol' }] }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        const parsed = new URL(url, 'http://localhost')
        return jsonResponse({ channel: parsed.searchParams.get('name') ?? 'slack', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: String(req?.vars.connector ?? 'slack'),
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      return jsonResponse({ error: 'unexpected' }, 404)
    }) as typeof fetch

    const onNavigate = vi.fn((path: string) => {
      navigate(path)
    })
    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('connector-detail-slack')).toBeTruthy()
    })
    expect(view.queryByTestId('connectors-readonly-notice')).toBeNull()
    // The values of the connections sit under the panel, for an administrator only.
    expect(requestedUrls.some((u) => u.includes('/api/v1/config/schema'))).toBe(true)
    expect(requestedUrls.some(isGateConnectorsRead)).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/gate/connectors'))).toBe(false)
    expect(requestedUrls.some((u) => isKeepersRosterGqlUrl(u))).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/gate/keepers'))).toBe(false)

    const current = within(view.getByRole('navigation', { name: '설정 메뉴' })).getByRole('link', { current: 'page' })
    expect([current.textContent?.trim(), current.getAttribute('href')]).toEqual(['외부 연결', '#/settings/connectors'])

    // 4-messenger tab strip shows live metadata
    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    const slackTab = tablist.getByRole('tab', { name: /Slack/ })
    const discordTab = tablist.getByRole('tab', { name: /Discord/ })
    const telegramTab = tablist.getByRole('tab', { name: /Telegram/ })
    const imessageTab = tablist.getByRole('tab', { name: /iMessage/ })

    expect(slackTab.getAttribute('aria-selected')).toBe('true')
    expect(slackTab.textContent).toContain('전용 봇 2개')
    expect(discordTab.textContent).toContain('서버 2곳 · 연결 2개')
    expect(telegramTab.textContent).toContain('봇 없음')
    expect(imessageTab.textContent).toContain('macOS 전용 · 오프라인')

    // The steps that set the connection up come first, and what it carried after them.
    const setup = view.getByTestId('connector-detail-slack')
    const records = view.getByRole('region', { name: 'Slack에서 주고받은 글' })
    expect(setup.compareDocumentPosition(records) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()

    // Switch to Discord -> updates active panel & preserves keeper query
    fireEvent.click(discordTab)
    expect(discordTab.getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('connector-detail-discord')).toBeTruthy()
    expect(onNavigate).toHaveBeenCalledWith('/settings/connectors?connector=discord&keeper=sangsu')

    // Switch to Telegram & iMessage
    fireEvent.click(telegramTab)
    expect(telegramTab.getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('connector-detail-telegram')).toBeTruthy()
    expect(onNavigate).toHaveBeenCalledWith('/settings/connectors?connector=telegram&keeper=sangsu')

    fireEvent.click(imessageTab)
    expect(imessageTab.getAttribute('aria-selected')).toBe('true')
    expect(view.getByTestId('connector-detail-imessage')).toBeTruthy()
    expect(onNavigate).toHaveBeenCalledWith('/settings/connectors?connector=imessage&keeper=sangsu')

    // Manual refresh triggers fresh connectors fetch
    const beforeRefresh = requestedUrls.filter(isGateConnectorsRead).length
    fireEvent.click(view.getByRole('button', { name: '새로고침' }))
    await waitFor(() => {
      expect(requestedUrls.filter(isGateConnectorsRead).length).toBe(beforeRefresh + 1)
    })
  })

  it('tells a Keeper list that could not be read from one with no Keeper', async () => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'server restarting' }, 503)) as typeof fetch
    expect(await fetchConnectorRosterApi(new AbortController().signal)).toBeNull()
  })

  it('shows "설정 오류" on Slack selector tile when config_state is invalid with no tokens or bindings', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings/connectors')

    const reason = 'slack.enabled must be a boolean'
    const invalidSlackConnectors = [
      {
        ...SAMPLE_CONNECTORS[0]!,
        status: 'offline',
        connected: false,
        error: reason,
        enabled: false,
        config_state: { state: 'invalid', reason },
        gateway_state: 'disconnected',
        slack_apps: { apps: [], stray_files: [], folder_error: null },
      },
      ...SAMPLE_CONNECTORS.slice(1),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(invalidSlackConnectors))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'slack', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'slack',
            scope: 'CHANNEL',
            mappings: [],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('slack-config-invalid-callout')).toBeTruthy()
    })

    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    const slackTab = tablist.getByRole('tab', { name: /Slack/ })
    expect(slackTab.textContent).toContain('설정 오류')
    expect(slackTab.textContent).not.toContain('꺼짐')
    expect(slackTab.textContent).not.toContain('앱 토큰 미설정')
    expect(slackTab.textContent).not.toContain('미설정')
  })

  it('shows "꺼짐" on Slack selector tile and accurate connected count when the gateway config_state is disabled', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings/connectors')

    const disabledSlackConnectors = [
      {
        ...SAMPLE_CONNECTORS[0]!,
        status: 'offline',
        connected: false,
        error: '',
        enabled: false,
        config_state: { state: 'disabled' },
        gateway_state: 'disconnected',
        slack_apps: { apps: [], stray_files: [], folder_error: null },
      },
      ...SAMPLE_CONNECTORS.slice(1),
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(disabledSlackConnectors))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'slack', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'slack',
            scope: 'CHANNEL',
            mappings: [],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('slack-disabled-callout')).toBeTruthy()
    })

    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    const slackTab = tablist.getByRole('tab', { name: /Slack/ })
    expect(slackTab.textContent).toContain('꺼짐')
    expect(slackTab.querySelector('.conn-dot.warn')).not.toBeNull()
    expect(view.getByTestId('settings-connectors-panel').textContent).toContain('연결됨 1/4')
  })

  it('displays warn dot and "꺼짐" uniformly across all 4 connector tiles when enabled is false', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings/connectors')

    const allDisabledConnectors = [
      {
        ...SAMPLE_CONNECTORS[0]!,
        status: 'offline',
        connected: false,
        error: '',
        enabled: false,
        config_state: { state: 'disabled' },
        gateway_state: 'disconnected',
        slack_apps: { apps: [], stray_files: [], folder_error: null },
      },
      {
        ...SAMPLE_CONNECTORS[1]!,
        status: 'offline',
        connected: false,
        error: '',
        enabled: false,
        config_state: { state: 'disabled' },
        gateway_state: 'disconnected',
        bot_token_present: false,
      },
      {
        ...SAMPLE_CONNECTORS[2]!,
        status: 'offline',
        connected: false,
        error: '',
        enabled: false,
        bot_token_present: false,
      },
      {
        ...SAMPLE_CONNECTORS[3]!,
        status: 'offline',
        connected: false,
        error: '',
        enabled: false,
      },
    ]

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(allDisabledConnectors))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'slack', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'slack',
            scope: 'CHANNEL',
            mappings: [],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('slack-disabled-callout')).toBeTruthy()
    })

    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    for (const label of [/Slack/, /Discord/, /Telegram/, /iMessage/]) {
      const tab = tablist.getByRole('tab', { name: label })
      expect(tab.textContent).toContain('꺼짐')
      expect(tab.querySelector('.conn-dot.warn')).not.toBeNull()
    }
    expect(view.getByTestId('settings-connectors-panel').textContent).toContain('연결됨 0/4')
  })

  it('supports /connectors slash command and moves focus to the connectors heading', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests(ROUTE.settings)

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/config/schema')) {
        return jsonResponse({
          schema_version: 1,
          instance_id: 'inst-1',
          generated_at_unix: 1_700_000_000,
          data: { target: 'runtime', file_exists: true, file_sha256: 'abc', categories: [] },
        })
      }
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      return jsonResponse({})
    }) as typeof fetch

    function RoutedSettings() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    const view = render(html`<${RoutedSettings} />`)
    const search = await view.findByRole('combobox', { name: '설정 찾기' })
    search.focus()
    fireEvent.input(search, { target: { value: '/connectors' } })
    fireEvent.keyDown(search, { key: 'Enter' })

    await waitFor(() => {
      expect(currentRoute.value.path).toBe(ROUTE.settingsConnectors)
      expect(view.getByTestId('settings-connectors-panel')).toBeTruthy()
    })
    expect(document.activeElement).toBe(view.getByRole('heading', { level: 2, name: '외부 연결' }))
  })

  it('resolves Discord audit names only for the exact target and distinguishes an unbound padded ID', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      if (isGateConnectorNamesRead(url)) {
        const scope = String(parseGraphqlRequest(input)?.vars.scope)
        return jsonResponse(gqlGateConnectorNamesEnvelope({
          connectorId: 'discord', scope,
          mappings: scope === 'CHANNEL' ? [{ id: '123', name: 'engineering' }] : [],
        }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({
          channel: 'discord',
          recent_audit: [
            { action: 'bind', channel_id: '123', guild_id: '', keeper_name: 'sol' },
            { action: 'unbind', channel_id: '123\u00a0', guild_id: '', keeper_name: 'sol' },
          ],
        })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    fireEvent.click(await view.findByTestId('discord-subtab-audit'))
    await waitFor(() => {
      const [bound, removed] = view.getAllByTestId('discord-audit-row')
      expect(bound?.textContent).toContain('#engineering')
      expect(removed?.textContent).not.toContain('#engineering')
      expect(removed?.textContent).toContain('123\\u00a0')
    })
  })

  it('decodes connector audit logs safely and paginates directory names with strict lexical ordering', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/api/v1/gate/connector/status') {
        return jsonResponse({
          channel: 'discord',
          recent_audit: [
            {
              timestamp: '2026-12-13T10:01:00Z',
              action: 'bind',
              guild_id: '',
              channel_id: '1001',
              keeper_name: 'sangsu',
              actor_id: 'admin',
              actor_name: 'admin',
              previous_keeper: '',
            },
            {
              timestamp: '2026-12-13T10:02:00Z',
              action: 'unbind',
              guild_id: '2001',
              channel_id: '',
              keeper_name: 'sol',
              actor_id: 'admin',
              actor_name: 'admin',
              previous_keeper: 'sol',
            },
            {
              timestamp: '2026-12-13T10:03:00Z',
              action: 'bind',
              team_id: 'T0123ABC',
              channel_id: '',
              keeper_name: 'luna',
              actor_id: 'op-1',
              actor_name: '',
              previous_keeper: '',
            },
          ],
        })
      }
      if (isGateConnectorNamesRead(String(input))) {
        const req = parseGraphqlRequest(input)
        const after = typeof req?.vars.afterId === 'string' ? req.vars.afterId : null
        if (after === null) {
          return jsonResponse(
            gqlGateConnectorNamesEnvelope({
              connectorId: 'discord',
              scope: 'CHANNEL',
              afterId: null,
              nextAfterId: '1001',
              hasMore: true,
              total: 2,
              mappings: [{ id: '1001', name: 'dev-masc' }],
            }),
          )
        }
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope: 'CHANNEL',
            afterId: after,
            nextAfterId: null,
            hasMore: false,
            total: 2,
            mappings: [{ id: '1002', name: 'general' }],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const audit = await fetchConnectorAuditApi('discord', new AbortController().signal, 10)
    expect(audit.ok).toBe(true)
    if (audit.ok) {
      expect(audit.value).toEqual([
        {
          timestamp: '2026-12-13T10:01:00Z',
          action: 'bind',
          targetId: '1001',
          keeperName: 'sangsu',
          actorName: 'admin',
          previousKeeper: '',
        },
        {
          timestamp: '2026-12-13T10:02:00Z',
          action: 'unbind',
          targetId: '2001',
          keeperName: 'sol',
          actorName: 'admin',
          previousKeeper: 'sol',
        },
        {
          timestamp: '2026-12-13T10:03:00Z',
          action: 'bind',
          targetId: 'T0123ABC',
          keeperName: 'luna',
          actorName: 'op-1',
          previousKeeper: '',
        },
      ])
    }

    function DirectoryHarness() {
      const dir = useConnectorNameDirectory('discord', 'channel', true)
      return html`
        <div>
          <span data-testid="dir-status">${dir.status}</span>
          <span data-testid="dir-names">${dir.mappings.map((m) => `${m.id}:${m.name}`).join(',')}</span>
          ${dir.hasMore && html`<button type="button" onClick=${dir.loadMore}>more</button>`}
          <button type="button" onClick=${dir.reload}>reload</button>
        </div>
      `
    }

    const dirView = render(html`<${DirectoryHarness} />`)
    await waitFor(() => {
      expect(dirView.getByTestId('dir-status').textContent).toBe('ready')
      expect(dirView.getByTestId('dir-names').textContent).toBe('1001:dev-masc')
    })

    fireEvent.click(dirView.getByRole('button', { name: 'more' }))
    await waitFor(() => {
      expect(dirView.getByTestId('dir-names').textContent).toBe('1001:dev-masc,1002:general')
    })
    expect(dirView.queryByRole('button', { name: 'more' })).toBeNull()
  })

  it('shows honest failure state instead of fake 0/4 or unregistered cards when initial fetch fails', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    resetRouterForTests('/settings/connectors')

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse({ error: 'gateway unreachable' }, 503)
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('connector-load-error-panel')).toBeTruthy()
    })
    expect(view.getByTestId('connectors-summary-pill').textContent?.trim()).toBe('조회 실패')
    expect(view.getByTestId('connectors-summary-pill').getAttribute('data-tone')).toBe('warn')
    expect(view.queryByTestId('connector-unregistered-slack')).toBeNull()
    const slackTab = view.getByRole('tab', { name: /Slack/ })
    expect(slackTab.textContent).toContain('상태 확인 불가')
  })

  it('resets selected connector back to default Slack when query param clears on browser back', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    resetRouterForTests('/settings/connectors?connector=discord')

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        const parsed = new URL(url, 'http://localhost')
        return jsonResponse({ channel: parsed.searchParams.get('name') ?? 'discord', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: String(req?.vars.connector ?? 'discord'),
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    function RoutedConnectors() {
      return html`<${RoutedScreen} screen=${SettingsWorkspace} subroute=${currentRoute.value.subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`
    }
    const view = render(html`<${RoutedConnectors} />`)

    await waitFor(() => {
      expect(view.getByTestId('connector-detail-discord')).toBeTruthy()
    })

    // Simulate Browser Back returning to bare /settings/connectors (no ?connector= query).
    navigate('/settings/connectors')
    await waitFor(() => {
      expect(view.getByTestId('connector-detail-slack')).toBeTruthy()
    })
  })

  it('re-fetches useConnectorNameDirectory automatically while preserving existing mappings during loading and transient errors', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let callCount = 0
    let resolveThird!: (res: Response) => void

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isGateConnectorNamesRead(String(input))) {
        callCount += 1
        if (callCount === 3) {
          return new Promise<Response>((resolve) => { resolveThird = resolve })
        }
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope: 'CHANNEL',
            mappings: callCount === 1 ? [] : [{ id: '1001', name: 'dev-masc' }],
          }),
        )
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    function Harness({ nonce, rev }: { readonly nonce: number; readonly rev: string }) {
      const dir = useConnectorNameDirectory('discord', 'channel', true, nonce, rev)
      return html`
        <span data-testid="dir-status">${dir.status}</span>
        <span data-testid="dir-list">${dir.mappings.map((m) => m.name).join(',')}</span>
      `
    }

    const view = render(html`<${Harness} nonce=${0} rev="not_started:0" />`)
    await waitFor(() => expect(callCount).toBe(1))
    expect(view.getByTestId('dir-list').textContent).toBe('')

    // Backend directory completes -> revision advances -> automatic re-fetch
    view.rerender(html`<${Harness} nonce=${0} rev="complete:2" />`)
    await waitFor(() => expect(view.getByTestId('dir-list').textContent).toBe('dev-masc'))

    // Background refresh keeps existing mappings visible while loading AND if the request fails.
    view.rerender(html`<${Harness} nonce=${1} rev="complete:2" />`)
    await waitFor(() => expect(callCount).toBe(3))
    expect(view.getByTestId('dir-status').textContent).toBe('loading')
    expect(view.getByTestId('dir-list').textContent).toBe('dev-masc')

    await act(async () => {
      resolveThird(jsonResponse({ error: 'transient gateway error' }, 503))
    })
    await waitFor(() => expect(view.getByTestId('dir-status').textContent).toBe('error'))
    expect(view.getByTestId('dir-list').textContent).toBe('dev-masc')
  })

  it('renders accurate tile summaries for Slack Connected_unavailable, Telegram disconnected, and iMessage unreadable/stale/disconnected', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    resetRouterForTests('/settings/connectors')

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([
            {
              connector_id: 'slack',
              display_name: 'Slack',
              channel: 'slack',
              status: 'offline',
              connected: true,
              error: '',
              enabled: true,
              config_state: { state: 'enabled' },
              gateway_state: 'connected',
              trigger_policy: 'mention_or_thread',
              slack_apps: {
                apps: [{ ...SAMPLE_CONNECTORS[0]!.slack_apps!.apps[0]!, connected: false, gateway_state: 'disconnected' }],
                stray_files: [],
                folder_error: null,
              },
            },
            {
              connector_id: 'telegram',
              display_name: 'Telegram',
              channel: 'telegram',
              status: 'disconnected',
              connected: false,
              error: '',
              binding_store_read_ok: true,
              enabled: true,
              configured_bindings: [],
            },
            {
              connector_id: 'imessage',
              display_name: 'iMessage',
              channel: 'imessage',
              status: 'stale',
              connected: true,
              error: '',
              binding_store_read_ok: true,
              enabled: true,
              configured_bindings: [],
            },
          ]),
        )
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'slack', recent_audit: [] })
      }
      return jsonResponse({})
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('connector-detail-slack')).toBeTruthy()
    })
    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    const slackTab = tablist.getByRole('tab', { name: /Slack/ })
    const telegramTab = tablist.getByRole('tab', { name: /Telegram/ })
    const imessageTab = tablist.getByRole('tab', { name: /iMessage/ })

    expect(slackTab.querySelector('.conn-dot.warn')).not.toBeNull()
    expect(slackTab.textContent).toContain('재연결 중')
    expect(telegramTab.querySelector('.conn-dot.warn')).not.toBeNull()
    expect(telegramTab.textContent).toContain('끊김')
    expect(imessageTab.querySelector('.conn-dot.warn')).not.toBeNull()
    expect(imessageTab.textContent).toContain('응답 지연')
  })

  it('keys SimpleConnectorSection across switches, flags Connected_unavailable tiles as warn, and invalidates resourceCache on mutation', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
    resetRouterForTests('/settings/connectors?connector=telegram')
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')
    let finishUnbind!: () => void
    let bound = true

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(
          gqlGateConnectorsEnvelope([
            {
              connector_id: 'telegram',
              display_name: 'Telegram',
              channel: 'telegram',
              status: 'connected',
              connected: true,
              error: '',
              binding_store_read_ok: true,
              enabled: true,
              configured_bindings: bound ? [{ channel_id: '-1001', keeper_name: 'sangsu' }] : [],
            },
            {
              connector_id: 'imessage',
              display_name: 'iMessage',
              channel: 'imessage',
              status: 'offline',
              connected: true,
              error: 'self-chat target unresolved',
              binding_store_read_ok: true,
              enabled: true,
              configured_bindings: [],
            },
          ]),
        )
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [{ name: 'sangsu' }] }))
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        const parsed = new URL(url, 'http://localhost')
        return jsonResponse({ channel: parsed.searchParams.get('name') ?? 'telegram', recent_audit: [] })
      }
      if (url.startsWith('/api/v1/gate/connector/unbind')) {
        return new Promise<Response>((resolve) => {
          finishUnbind = () => {
            bound = false
            resolve(jsonResponse({ ok: true }))
          }
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )

    await waitFor(() => {
      expect(view.getByTestId('connector-detail-telegram')).toBeTruthy()
    })
    const tablist = within(view.getByRole('tablist', { name: '메신저 선택' }))
    const imessageTab = tablist.getByRole('tab', { name: /iMessage/ })
    const telegramTab = tablist.getByRole('tab', { name: /Telegram/ })
    expect(imessageTab.textContent).toContain('확인 필요')
    expect(imessageTab.textContent).not.toContain('연결됨')

    // Open Telegram setup guide <details>, then switch to iMessage: keyed remount must not leak open state.
    const telegramGuide = view.getByTestId('simple-setup-guide')
    telegramGuide.setAttribute('open', '')
    expect(telegramGuide.hasAttribute('open')).toBe(true)

    fireEvent.click(imessageTab)
    await waitFor(() => {
      expect(view.getByTestId('connector-detail-imessage')).toBeTruthy()
    })
    expect(view.getByTestId('simple-setup-guide').hasAttribute('open')).toBe(false)

    // The write completes after a new Telegram editor has mounted: invalidates shared cache without clobbering draft.
    fireEvent.click(telegramTab)
    fireEvent.click(await view.findByTestId('simple-unbind-btn'))
    fireEvent.click(imessageTab)
    await view.findByTestId('connector-detail-imessage')
    fireEvent.click(telegramTab)
    const draft = await view.findByTestId('simple-channel-id-input')
    fireEvent.change(draft, { target: { value: '-100222' } })
    const notices = shellToasts.peek()
    await act(async () => { finishUnbind() })
    expect(invalidateSpy).toHaveBeenCalledWith(['gate_connector'])
    await waitFor(() => expect(view.queryByTestId('simple-unbind-btn')).toBeNull())
    expect((view.getByTestId('simple-channel-id-input') as HTMLInputElement).value).toBe('-100222')
    expect(shellToasts.peek()).toEqual(notices)
  })

  it.each([
    ['offline', false, '연결 목록 확인 필요'],
    ['connected', false, '연결 목록 확인 필요'],
    ['offline', true, '연결 확인 필요'],
    ['stale', true, '응답 지연'],
    ['connected', true, '연결 0개'],
  ] as const)('distinguishes Discord status %s and binding read %s from gateway connectivity', async (status, readable, summary) => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetRouterForTests('/settings/connectors?connector=discord')
    const connectors = SAMPLE_CONNECTORS.map((row) => row.connector_id === 'discord' ? {
      ...row,
      status,
      binding_store_read_ok: readable,
      binding_store_error: readable ? '' : 'unavailable',
      configured_targets: [],
    } : row)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) return jsonResponse(gqlGateConnectorsEnvelope(connectors))
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'discord', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      return jsonResponse({ keepers: [] })
    }) as typeof fetch
    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const gateway = await view.findByTestId('discord-gateway-pill')
    expect(gateway.getAttribute('data-tone')).toBe('ok')
    if (status !== 'connected') {
      const state = status === 'offline' ? 'unavailable' : 'stale'
      const detail = view.getByTestId('discord-step-status')
      expect(detail.querySelector(`[data-connection="${state}"]`)?.getAttribute('data-tone')).toBe('warn')
    }
    const tile = view.getByRole('tab', { name: /Discord/ })
    const healthy = readable && status === 'connected'
    expect(tile.querySelector('.conn-dot.ok') !== null).toBe(healthy)
    expect(tile.textContent).toContain(summary)
    if (!readable) expect(tile.textContent).not.toContain('0개')
  })

  it('unbinds only the selected stored Discord target when the same Keeper also owns its trimmed ID', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
    const stored = '123\u00a0'
    const targets = ['123', stored].map(target_id => ({
      target_kind: 'channel', target_id, keeper_name: 'sol', trigger: null, unmentioned: 'passive',
    }))
    const mutate = vi.fn(() => jsonResponse({ ok: true }))
    wireChecks(async () => jsonResponse({}, 404), () => latest([]), () => jsonResponse(gqlGateConnectorsEnvelope(
      SAMPLE_CONNECTORS.map(row => row.connector_id === 'discord' ? { ...row, configured_targets: targets } : row),
    )), mutate)

    const view = render(html`<${ConnectorsPanel} connector="discord" />`)
    const [canonical, padded] = await view.findAllByTestId('discord-unbind-btn')
    expect(canonical!.getAttribute('aria-label')).not.toEqual(padded!.getAttribute('aria-label'))
    fireEvent.click(padded!)
    await waitFor(() => expect(mutate).toHaveBeenCalledWith('/api/v1/gate/connector/unbind?name=discord', {
      target_kind: 'channel', target_id: stored, keeper_name: 'sol',
    }))
    expect(mutate).toHaveBeenCalledTimes(1)
  })

  it.each(['user_only:123 ', 'user_only:123\u00a0', 'user_only:   '])(
    'shows an invalid persisted Discord policy %j and writes a correction directly',
    async (stored) => {
      authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
      let policy = stored
      saveTriggerPolicy.mockReset().mockImplementation(async () => { policy = 'user_only:123' })
      wireChecks(async () => jsonResponse({}, 404), () => latest([]), () => jsonResponse(gqlGateConnectorsEnvelope(
        SAMPLE_CONNECTORS.map(row => row.connector_id === 'discord' ? { ...row, trigger_policy: policy } : row),
      )))

      const view = render(html`<${ConnectorsPanel} connector="discord" />`)
      await view.findByTestId('connector-policy-invalid-stored-user')
      const input = view.getByTestId('policy-operator-id-input') as HTMLInputElement
      const save = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
      expect(save.disabled).toBe(input.value === '')
      fireEvent.change(input, { target: { value: '123' } })
      expect(save.disabled).toBe(false)
      fireEvent.click(save)
      await waitFor(() => expect(saveTriggerPolicy).toHaveBeenCalledWith('discord', 'user_only:123'))
      await waitFor(() => expect(view.queryByTestId('connector-policy-invalid-stored-user')).toBeNull())
      expect(save.disabled).toBe(true)
      expect(saveTriggerPolicy).toHaveBeenCalledTimes(1)
    },
  )

  it('invalidates shared data without reloading a closed panel after Discord unbinds', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
    resetRouterForTests('/settings/connectors?connector=discord')
    const invalidateSpy = vi.spyOn(resourceCache, 'invalidateTopics')
    let finishUnbind!: (response: Response) => void
    let reads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        reads += 1
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (url === '/api/v1/gate/connector/unbind?name=discord') {
        return new Promise<Response>((resolve) => { finishUnbind = resolve })
      }
      if (url.startsWith('/api/v1/gate/connector/status')) {
        return jsonResponse({ channel: 'discord', recent_audit: [] })
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: 'discord',
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      }
      return jsonResponse({ keepers: [] })
    }) as typeof fetch

    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    fireEvent.click((await view.findAllByTestId('discord-unbind-btn'))[0]!)
    view.unmount()
    const previousReads = reads
    const notices = shellToasts.peek()
    await act(async () => { finishUnbind(jsonResponse({ ok: true })) })
    expect(invalidateSpy).toHaveBeenCalledWith(['gate_connector'])
    expect(reads).toBe(previousReads)
    expect(shellToasts.peek()).toEqual(notices)
  })

  it('includes only operator and personally owned Keepers in MCP settings', async () => {
    const admin = makeSignedInSession({ role: 'admin' })
    authSession.value = admin
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGateConnectorsRead(url)) {
        return jsonResponse(gqlGateConnectorsEnvelope(SAMPLE_CONNECTORS))
      }
      if (isKeepersRosterGqlUrl(url)) {
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [
          { name: 'jeongsik-docs', owner_kind: 'operator' },
          { name: 'sangsu', ownership: { kind: 'person', owner_account_id: admin.accountId } },
          { name: 'shared-owner', ownership: { kind: 'person', owner_account_id: 'other' } },
          { name: 'owner-unknown' },
        ] }))
      }
      if (isGateConnectorNamesRead(url)) {
        const req = parseGraphqlRequest(input, init)
        return jsonResponse(
          gqlGateConnectorNamesEnvelope({
            connectorId: String(req?.vars.connector ?? 'slack'),
            scope: String(req?.vars.scope ?? 'CHANNEL'),
            mappings: [],
          }),
        )
      }
      if (url.startsWith('/graphql')) {
        const parsed = new URL(url, 'http://localhost')
        const query = parsed.searchParams.get('query') ?? String(init?.body ?? '')
        if (query.includes('keeperIdentityConnections')) {
          return jsonResponse({
            data: {
              keeperIdentityConnections: [
                {
                  keeper: 'jeongsik-docs',
                  connections: [
                    { providerId: 'googledrive', providerLabel: 'Google Drive', state: 'ON', detail: null },
                    { providerId: 'googledocs', providerLabel: 'Google Docs', state: 'ON', detail: null },
                    { providerId: 'gmail', providerLabel: 'Gmail', state: 'OFF', detail: null },
                  ],
                },
                {
                  keeper: 'sangsu',
                  connections: [
                    { providerId: 'googledrive', providerLabel: 'Google Drive', state: 'ON', detail: null },
                    { providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null },
                  ],
                },
              ],
            },
          })
        }
        return jsonResponse({ data: {} })
      }
      return jsonResponse({ ok: true })
    }) as typeof fetch

    resetRouterForTests('/settings/connectors')
    const view = render(
      html`<${RoutedScreen} screen=${SettingsWorkspace} subroute="connectors" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const summary = await view.findByTestId('connector-oauth-summary')
    await waitFor(() => expect(summary.textContent).toContain('Google Workspace 3/9'))
    expect(summary.textContent).toContain('Google Drive')
    expect(summary.textContent).toContain('켜짐 2명')
    const identityRead = vi.mocked(globalThis.fetch).mock.calls
      .map(([request, init]) => parseGraphqlRequest(request, init))
      .find(item => item?.op === 'KeeperIdentityConnectionsQuery')
    expect(identityRead?.vars.keepers).toEqual(['jeongsik-docs', 'sangsu'])
    expect(summary.textContent).toContain('Google Docs')
    expect(summary.textContent).toContain('Gmail')
    expect(summary.textContent).toContain('일시 중지 1')
    expect(summary.textContent).toContain('GitHub')
  })
})
