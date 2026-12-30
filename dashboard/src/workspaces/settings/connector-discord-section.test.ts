// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import type { GateConnectorRow, IMessageSelfChat } from '../../api/schemas/gate-connectors'
import type { GateConnectorNameMapping } from '../../api/gate-connectors-read'
import { bumpSessionEpoch } from '../../core/auth'
import { bindingReply } from '../runtime/connector-bindings.test-fixture'
import { html } from '../../lib/html'

interface MockDirectoryState {
  readonly status: 'idle' | 'loading' | 'ready' | 'error'
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly hasMore: boolean
  readonly error: string | null
  readonly loadMore: () => void
  readonly reload: () => void
}

interface MockAuditEntry {
  readonly timestamp: string
  readonly action: string
  readonly targetId: string
  readonly keeperName: string
  readonly actorName: string
  readonly previousKeeper: string
}

interface MockAuditState {
  readonly status: 'loading' | 'ready' | 'error'
  readonly entries: readonly MockAuditEntry[]
  readonly error: string | null
}

const mockLoadMoreChannel = vi.fn()
const mockReloadChannel = vi.fn()
const mockLoadMoreServer = vi.fn()
const mockReloadServer = vi.fn()

const mockDirectories: Record<'channel' | 'server', MockDirectoryState> = {
  channel: {
    status: 'ready',
    mappings: [
      { id: '1001', name: 'dev-masc' },
      { id: '1002', name: 'general' },
      { id: '1003', name: 'ops-alerts' },
    ],
    hasMore: true,
    error: null,
    loadMore: mockLoadMoreChannel,
    reload: mockReloadChannel,
  },
  server: {
    status: 'ready',
    mappings: [
      { id: '2001', name: 'MASC Lab' },
      { id: '2002', name: 'Staging Guild' },
    ],
    hasMore: false,
    error: null,
    loadMore: mockLoadMoreServer,
    reload: mockReloadServer,
  },
}

const mockAuditByConnector: Record<string, MockAuditState> = {
  discord: {
    status: 'ready',
    entries: [
      {
        timestamp: '2026-12-13T09:15:00Z',
        action: 'bind',
        targetId: '1001',
        keeperName: 'sangsu',
        actorName: 'admin',
        previousKeeper: '',
      },
      {
        timestamp: '2026-12-13T08:00:00Z',
        action: 'unbind',
        targetId: '2001',
        keeperName: 'luna',
        actorName: 'admin',
        previousKeeper: 'sol',
      },
    ],
    error: null,
  },
  telegram: {
    status: 'ready',
    entries: [
      {
        timestamp: '2026-12-13T09:30:00Z',
        action: 'bind',
        targetId: '-100999888',
        keeperName: 'sangsu',
        actorName: 'admin',
        previousKeeper: '',
      },
    ],
    error: null,
  },
  imessage: {
    status: 'ready',
    entries: [],
    error: null,
  },
}

function mockTriggerPolicyLabelKo(raw: string | null | undefined): string {
  const value = (raw ?? '').trim()
  if (value === 'mention_or_thread') return '@멘션 + 스레드'
  if (value === 'mention_only') return '@멘션만'
  if (value === 'all') return '모든 글'
  if (value.startsWith('user_only:')) return `지정 사용자만 (${value.slice('user_only:'.length)})`
  return value || '@멘션 + 스레드'
}

const mockCopyToClipboard = vi.fn<(text: string) => Promise<boolean>>()

vi.mock('../../components/common/copyable-code', () => ({
  copyToClipboard: (text: string) => mockCopyToClipboard(text),
}))

const useConnectorNameDirectorySpy = vi.fn(
  (
    _connectorId: string,
    scope: 'channel' | 'server',
    enabled: boolean,
    _refreshNonce?: number,
    _directoryRevision?: string,
  ): MockDirectoryState => {
    if (!enabled) {
      return {
        status: 'idle',
        mappings: [],
        hasMore: false,
        error: null,
        loadMore: vi.fn(),
        reload: vi.fn(),
      }
    }
    return mockDirectories[scope]
  },
)

const useConnectorAuditSpy = vi.fn(
  (connectorId: string, _refreshNonce: number): MockAuditState =>
    mockAuditByConnector[connectorId] ?? { status: 'ready', entries: [], error: null },
)

vi.mock('./connectors-shared', async (importOriginal) => ({
  ...(await importOriginal<typeof import('./connectors-shared')>()),
  triggerPolicyLabelKo: mockTriggerPolicyLabelKo,
  useConnectorAudit: (connectorId: string, refreshNonce: number) =>
    useConnectorAuditSpy(connectorId, refreshNonce),
  useConnectorNameDirectory: (
    connectorId: string,
    scope: 'channel' | 'server',
    enabled: boolean,
    refreshNonce?: number,
    directoryRevision?: string,
  ) => useConnectorNameDirectorySpy(connectorId, scope, enabled, refreshNonce, directoryRevision),
}))

vi.mock('./connector-policy-editor', () => ({
  ConnectorPolicyEditor: ({
    connector,
    currentPolicy,
    canAdmin,
  }: {
    readonly connector: 'slack' | 'discord'
    readonly currentPolicy: string
    readonly canAdmin: boolean
    readonly onSaved: () => void
  }) => html`
    <div
      data-testid="mock-policy-editor"
      data-connector=${connector}
      data-policy=${currentPolicy}
      data-can-admin=${String(canAdmin)}
    >
      policy-editor:${connector}:${currentPolicy}
    </div>
  `,
}))

vi.mock('./connector-previews', () => ({
  DiscordStancePreview: ({ stance }: { readonly stance: 'passive' | 'wake' | 'ignore' }) => html`
    <div data-testid="mock-discord-stance-preview" data-stance=${stance}>
      preview:${stance}
    </div>
  `,
}))

import {
  buildDiscordInviteUrl,
  DISCORD_AGENT_PERMISSIONS_INT,
  DiscordConnectorSection,
  isDiscordDisabled,
} from './connector-discord-section'
import {
  extractIMessageChatIdentifier,
  IMESSAGE_CHAT_LOOKUP_CMD,
  isSimpleConnectorDisabled,
  SimpleConnectorSection,
} from './connector-simple-section'

const originalFetch = globalThis.fetch

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function sampleDiscordRow(overrides: Partial<GateConnectorRow> = {}): GateConnectorRow {
  return {
    connector_id: 'discord',
    display_name: 'Discord',
    channel: 'discord',
    status: 'connected',
    error: '',
    enabled: true,
    bindings: {
      kind: 'read',
      rows: [],
    },
    targets: [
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
        keeper_name: 'luna',
        trigger: 'mention_only',
        unmentioned: 'wake',
      },
      {
        target_kind: 'channel',
        target_id: '9999',
        keeper_name: 'sol',
        trigger: 'user_only:555000',
        unmentioned: 'ignore',
      },
    ],
    gateway: {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'connected',
      bot_token_present: true,
      trigger_policy: 'mention_or_thread',
      directory: {
        bot_user_name: 'masc-bot',
        guild_count: 2,
        directory_state: 'complete',
        directory_authentication_failed: [],
        directory_permission_denied: [],
        directory_errors: [],
      },
      slackApps: null,
    },
    ...overrides,
  }
}

function sampleTelegramRow(overrides: Partial<GateConnectorRow> = {}): GateConnectorRow {
  return {
    connector_id: 'telegram',
    display_name: 'Telegram',
    channel: 'telegram',
    status: 'offline',
    error: 'TELEGRAM_BOT_TOKEN is not configured',
    enabled: true,
    bindings: {
      kind: 'read',
      rows: [{ channel_id: '-100999888', keeper_name: 'sangsu' }],
    },
    targets: null,
    gateway: null,
    ...overrides,
  }
}

function sampleIMessageRow(overrides: Partial<GateConnectorRow> = {}): GateConnectorRow {
  return {
    connector_id: 'imessage',
    display_name: 'iMessage',
    channel: 'imessage',
    status: 'offline',
    error: '',
    enabled: true,
    bindings: {
      kind: 'read',
      rows: [{ channel_id: '+821012345678', keeper_name: 'luna' }],
    },
    targets: null,
    gateway: null,
    imessage: null,
    ...overrides,
  }
}

describe('DiscordConnectorSection', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockCopyToClipboard.mockResolvedValue(true)
  })

  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
  })

  it('rehearses one reply on a bound bot without changing a binding or sending a request', () => {
    const fetchSpy = vi.fn(async () => jsonResponse({ ok: true }, 200))
    globalThis.fetch = fetchSpy as typeof fetch
    const onMutated = vi.fn()
    const view = render(html`
      <${DiscordConnectorSection}
        row=${sampleDiscordRow()}
        canAdmin=${false}
        keeperNames=${['luna']}
        refreshNonce=${0}
        onMutated=${onMutated}
      />
    `)
    const practice = view.container.querySelector<HTMLDetailsElement>('.conn-model-practice')!
    fireEvent.click(practice.querySelector('summary')!)
    const command = () => practice.querySelector('[role="status"] code')?.textContent
    const options = practice.querySelectorAll<HTMLButtonElement>('button')
    expect(command()).toBe('/선택 1')
    fireEvent.click(options[2]!)
    expect(command()).toBe('/선택 3')
    expect(options[2]!.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(options[3]!)
    expect(command()).toBe('/선택 취소')
    expect(options[2]!.getAttribute('aria-pressed')).toBe('false')
    expect(fetchSpy).not.toHaveBeenCalled()
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('renders Step 1 status, directory warnings, checklist, Step 2 editor, and resolved bound targets', () => {
    const row = sampleDiscordRow({
      gateway: {
        enabled: true,
        config_state: { state: 'enabled' },
        gateway_state: 'connected',
        bot_token_present: true,
        trigger_policy: 'mention_only',
        directory: {
          bot_user_name: 'masc-bot',
          guild_count: 2,
          directory_state: 'partial',
          directory_authentication_failed: ['guild-auth-1'],
          directory_permission_denied: ['private-chan-2'],
          directory_errors: ['rate limited'],
        },
        slackApps: null,
      },
    })

    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${row}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          preselectedKeeper="sangsu"
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.getByTestId('discord-gateway-pill').textContent).toContain('연결됨 · @masc-bot')
    expect(view.getByTestId('discord-directory-pill').textContent).toContain('서버 2곳 · 일부만 읽음')

    const warnings = view.getAllByTestId('discord-directory-warning')
    expect(warnings).toHaveLength(3)
    expect(warnings[0]?.textContent).toContain('guild-auth-1')
    expect(warnings[1]?.textContent).toContain('private-chan-2')
    expect(warnings[2]?.textContent).toContain('rate limited')

    const checklistText = view.getByTestId('discord-setup-checklist').textContent ?? ''
    expect(checklistText).toContain('Message Content Intent')
    expect(checklistText).toContain('Server Members Intent')
    expect(checklistText).toContain('View Channels')
    expect(checklistText).toContain('Send Messages in Threads')
    expect(checklistText).toContain('Embed Links')
    expect(checklistText).toContain('Attach Files')
    expect(checklistText).toContain('Read Message History')
    expect(checklistText).toContain('Add Reactions')
    expect(checklistText).toContain(DISCORD_AGENT_PERMISSIONS_INT)
    expect(checklistText).toContain('비공개(Private)')
    expect(useConnectorNameDirectorySpy).toHaveBeenCalledWith('discord', 'channel', true, 0, 'partial:2')
    expect(useConnectorNameDirectorySpy).toHaveBeenCalledWith('discord', 'server', true, 0, 'partial:2')

    const editor = view.getByTestId('mock-policy-editor')
    expect(editor.getAttribute('data-connector')).toBe('discord')
    expect(editor.getAttribute('data-policy')).toBe('mention_only')
    expect(editor.getAttribute('data-can-admin')).toBe('true')

    const targetRows = view.getAllByTestId('discord-target-row')
    expect(targetRows).toHaveLength(3)

    // Channel 1001 resolves via channel directory to #dev-masc with mono ID and passive stance pill
    expect(targetRows[0]?.textContent).toContain('#dev-masc')
    expect(targetRows[0]?.textContent).toContain('1001')
    expect(targetRows[0]?.textContent).toContain('sangsu')
    expect(targetRows[0]?.textContent).toContain('조건에 맞지 않는 글은 맥락만 기억')
    expect(targetRows[0]?.textContent).toContain('응답 조건: 기본 설정 따름')

    // Server 2001 resolves via server directory to MASC Lab with wake stance pill & trigger override
    expect(targetRows[1]?.textContent).toContain('서버 전체')
    expect(targetRows[1]?.textContent).toContain('MASC Lab')
    expect(targetRows[1]?.textContent).toContain('2001')
    expect(targetRows[1]?.textContent).toContain('조건에 맞지 않는 글은 중요하면 스스로 깨어남')
    expect(targetRows[1]?.textContent).toContain('응답 조건: @멘션만')

    // Unresolved channel 9999 keeps numeric ID cleanly without duplicating it
    expect(targetRows[2]?.textContent).toContain('채널 9999')
    expect(targetRows[2]?.textContent).not.toContain('채널 99999999')
    expect(targetRows[2]?.textContent).toContain('조건에 맞지 않는 글은 무시하기')
    expect(targetRows[2]?.textContent).toContain('응답 조건: 지정 사용자만 (555000)')
  })

  it('filters directory targets by search, supports loadMore and manual ID fallback, and submits bind payloads', async () => {
    const calls: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      calls.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse(calls.length === 1
        ? bindingReply('discord', 'bind', { target_id: '1003', keeper_name: 'sangsu', unmentioned: 'wake', trigger: 'user_only:777888999' })
        : bindingReply('discord', 'bind', { target_kind: 'server', target_id: '888777666', keeper_name: 'sol', unmentioned: 'ignore', trigger: 'mention_only' }))
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ targets: [] })}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          preselectedKeeper="sangsu"
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    // Search filters client-side dropdown options
    const searchInput = view.getByTestId('discord-target-search') as HTMLInputElement
    const targetSelect = view.getByTestId('discord-target-select') as HTMLSelectElement
    expect(targetSelect.options).toHaveLength(4) // placeholder + 3 channels

    fireEvent.change(searchInput, { target: { value: 'ops' } })
    expect(targetSelect.options).toHaveLength(2) // placeholder + ops-alerts (1003)
    expect(targetSelect.options[1]?.textContent).toContain('ops-alerts (1003)')

    // Load more button invokes directory.loadMore()
    fireEvent.click(view.getByTestId('discord-dir-load-more'))
    expect(mockLoadMoreChannel).toHaveBeenCalledTimes(1)

    // Select channel 1003, wake stance, user_only trigger with user id
    fireEvent.change(targetSelect, { target: { value: '1003' } })
    fireEvent.change(view.getByTestId('discord-stance-select'), { target: { value: 'wake' } })
    fireEvent.change(view.getByTestId('discord-trigger-select'), { target: { value: 'user_only' } })

    const submitBtn = view.getByTestId('discord-bind-submit') as HTMLButtonElement
    // user_only without user ID keeps submit disabled
    expect(submitBtn.disabled).toBe(true)

    fireEvent.change(view.getByTestId('discord-trigger-user-id'), { target: { value: '0' } })
    expect(submitBtn.disabled).toBe(true)
    fireEvent.submit(view.getByTestId('discord-bind-form'))
    expect(calls).toHaveLength(0)

    fireEvent.change(view.getByTestId('discord-trigger-user-id'), { target: { value: '777888999' } })
    expect(submitBtn.disabled).toBe(false)

    fireEvent.submit(view.getByTestId('discord-bind-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))

    expect(calls[0]).toEqual({
      url: '/api/v1/gate/connector/bind?name=discord',
      method: 'POST',
      body: {
        target_kind: 'channel',
        target_id: '1003',
        keeper_name: 'sangsu',
        unmentioned: 'wake',
        trigger: 'user_only:777888999',
      },
    })
    // Trigger override resets back to inherit default after a successful bind
    expect((view.getByTestId('discord-trigger-select') as HTMLSelectElement).value).toBe('')

    // Switch scope to server + toggle manual ID fallback
    fireEvent.change(view.getByTestId('discord-scope-select'), { target: { value: 'server' } })
    fireEvent.click(view.getByTestId('discord-manual-toggle'))
    fireEvent.change(view.getByTestId('discord-target-id-input'), { target: { value: '18446744073709551616' } })
    expect(submitBtn.disabled).toBe(true)
    fireEvent.submit(view.getByTestId('discord-bind-form'))
    expect(calls).toHaveLength(1)
    fireEvent.change(view.getByTestId('discord-target-id-input'), { target: { value: '888777666' } })
    fireEvent.change(view.getByTestId('discord-keeper-select'), { target: { value: 'sol' } })
    fireEvent.change(view.getByTestId('discord-stance-select'), { target: { value: 'ignore' } })
    fireEvent.change(view.getByTestId('discord-trigger-select'), { target: { value: 'mention_only' } })

    fireEvent.submit(view.getByTestId('discord-bind-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))

    expect(calls[1]).toEqual({
      url: '/api/v1/gate/connector/bind?name=discord',
      method: 'POST',
      body: {
        target_kind: 'server',
        target_id: '888777666',
        keeper_name: 'sol',
        unmentioned: 'ignore',
        trigger: 'mention_only',
      },
    })
  })

  it('updates live DiscordStancePreview immediately when stance dropdown changes', () => {
    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow()}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    const preview = view.getByTestId('mock-discord-stance-preview')
    const stanceSelect = view.getByTestId('discord-stance-select') as HTMLSelectElement

    expect(preview.getAttribute('data-stance')).toBe('passive')

    fireEvent.change(stanceSelect, { target: { value: 'wake' } })
    expect(preview.getAttribute('data-stance')).toBe('wake')

    fireEvent.change(stanceSelect, { target: { value: 'ignore' } })
    expect(preview.getAttribute('data-stance')).toBe('ignore')
  })

  it('unbinds Discord targets via POST /api/v1/gate/connector/unbind?name=discord and hides admin controls for non-admin', async () => {
    const calls: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      calls.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse(bindingReply('discord', 'unbind', { target_kind: 'server', target_id: '2001', keeper_name: 'luna' }))
    }) as typeof fetch

    const onMutated = vi.fn()
    const adminView = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const unbindButtons = adminView.getAllByTestId('discord-unbind-btn')
    expect(unbindButtons).toHaveLength(3)

    fireEvent.click(unbindButtons[1]!) // server 2001 -> luna
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))

    expect(calls).toEqual([
      {
        url: '/api/v1/gate/connector/unbind?name=discord',
        method: 'POST',
        body: {
          target_kind: 'server',
          target_id: '2001',
          keeper_name: 'luna',
        },
      },
    ])
    cleanup()

    // Non-admin view is read-only: no bind form, no unbind buttons, but still resolves names & shows audit tab
    const readOnlyView = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow()}
          canAdmin=${false}
          keeperNames=${['sangsu']}
          refreshNonce=${2}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(readOnlyView.queryByTestId('discord-bind-form')).toBeNull()
    expect(readOnlyView.queryAllByTestId('discord-unbind-btn')).toHaveLength(0)
    expect(readOnlyView.getAllByTestId('discord-target-row')[0]?.textContent).toContain('#dev-masc')

    fireEvent.click(readOnlyView.getByTestId('discord-subtab-audit'))
    const auditRows = readOnlyView.getAllByTestId('discord-audit-row')
    expect(auditRows).toHaveLength(2)
    expect(auditRows[0]?.textContent).toContain('연결')
    expect(auditRows[0]?.textContent).toContain('#dev-masc')
    expect(auditRows[1]?.textContent).toContain('연결 해제')
    expect(auditRows[1]?.textContent).toContain('MASC Lab')
    expect(useConnectorAuditSpy).toHaveBeenCalledWith('discord', 2)
  })

  it('unlocks busy state and drops stale response when sessionEpoch changes mid-mutation', async () => {
    const pending: { resolve?: (res: Response) => void } = {}
    globalThis.fetch = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          pending.resolve = resolve
        }),
    ) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ targets: [] })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          preselectedKeeper="sangsu"
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const targetSelect = view.getByTestId('discord-target-select') as HTMLSelectElement
    fireEvent.change(targetSelect, { target: { value: '1001' } })
    fireEvent.submit(view.getByTestId('discord-bind-form'))

    await waitFor(() => expect(targetSelect.disabled).toBe(true))

    act(() => {
      bumpSessionEpoch()
    })

    await waitFor(() => expect(targetSelect.disabled).toBe(false))

    pending.resolve?.(jsonResponse({ ok: true }, 200))
    await Promise.resolve()
    expect(onMutated).not.toHaveBeenCalled()
  })
  it('builds & copies Agent 7-permission invite URL, blocks search Enter submit, reloads ready directory, and clears stale custom keeper', async () => {
    for (const id of ['', '0', '0123456789012345678', '12345x', '18446744073709551616', '9'.repeat(22)]) {
      expect(buildDiscordInviteUrl(id)).toBeNull()
    }
    for (const id of ['12345', '18446744073709551615']) {
      expect(buildDiscordInviteUrl(`  ${id}  `)).toContain(`client_id=${id}&`)
    }
    expect(buildDiscordInviteUrl('123456789012345678')).toBe(
      `https://discord.com/oauth2/authorize?client_id=123456789012345678&scope=bot&permissions=${DISCORD_AGENT_PERMISSIONS_INT}`,
    )

    const fetchSpy = vi.fn(async () => jsonResponse({ ok: true }, 200))
    globalThis.fetch = fetchSpy as typeof fetch

    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ targets: [] })}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          refreshNonce=${1}
          onMutated=${vi.fn()}
        />
      `,
    )

    // 1-click Agent invite URL builder
    const copyBtn = view.getByTestId('discord-copy-invite-url') as HTMLButtonElement
    expect(copyBtn.disabled).toBe(true)
    fireEvent.change(view.getByTestId('discord-invite-client-id'), {
      target: { value: '123456789012345678' },
    })
    expect(copyBtn.disabled).toBe(false)
    fireEvent.click(copyBtn)
    await waitFor(() =>
      expect(mockCopyToClipboard).toHaveBeenCalledWith(
        `https://discord.com/oauth2/authorize?client_id=123456789012345678&scope=bot&permissions=${DISCORD_AGENT_PERMISSIONS_INT}`,
      ),
    )

    // Ready-state directory reload button works
    fireEvent.click(view.getByTestId('discord-dir-reload'))
    expect(mockReloadChannel).toHaveBeenCalledTimes(1)

    // Pressing Enter inside search input does not submit the form
    const searchInput = view.getByTestId('discord-target-search')
    const enterEvent = new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })
    searchInput.dispatchEvent(enterEvent)
    expect(enterEvent.defaultPrevented).toBe(true)
    expect(fetchSpy).not.toHaveBeenCalled()

    // Toggling custom keeper back to select clears hidden stale keeperName
    fireEvent.change(view.getByTestId('discord-target-select'), { target: { value: '1001' } })
    fireEvent.click(view.getByTestId('discord-keeper-custom-toggle'))
    fireEvent.change(view.getByTestId('discord-keeper-input'), { target: { value: 'ghost-keeper' } })
    expect((view.getByTestId('discord-bind-submit') as HTMLButtonElement).disabled).toBe(false)
    fireEvent.click(view.getByTestId('discord-keeper-custom-toggle'))
    expect((view.getByTestId('discord-bind-submit') as HTMLButtonElement).disabled).toBe(true)
  })

  it('shows disabled callout, preserves co-occurring errors, enables in 1 click, and requires 2-step confirm to disable Discord', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const base = sampleDiscordRow()
    const disabledRow: GateConnectorRow = {
      ...base,
      enabled: false,
      status: 'offline',
      error: '',
      gateway: { ...base.gateway!, enabled: false, config_state: { state: 'disabled' }, gateway_state: 'disconnected' },
    }
    expect(isDiscordDisabled(disabledRow)).toBe(true)
    expect(isDiscordDisabled(base)).toBe(false)

    const onMutated = vi.fn()
    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${disabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('discord-gateway-pill').textContent?.trim()).toBe('꺼짐')
    expect(view.getByTestId('discord-gateway-pill').getAttribute('data-tone')).toBe('warn')
    expect(view.getByTestId('discord-disabled-callout').textContent).toContain('Discord 연결이 꺼져 있습니다')
    expect(view.queryByTestId('discord-status-error')).toBeNull()
    expect(view.queryByTestId('discord-disable-btn')).toBeNull()

    fireEvent.click(view.getByTestId('discord-enable-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/discord/enabled',
        method: 'POST',
        body: { enabled: true },
      },
    ])

    // Co-occurring real error remains visible even when the connector is disabled.
    view.rerender(
      html`
        <${DiscordConnectorSection}
          row=${{ ...disabledRow, error: 'binding store unreadable' }}
          canAdmin=${false}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('discord-status-error').textContent?.trim()).toBe('binding store unreadable')
    expect(view.queryByTestId('discord-enable-btn')).toBeNull()
    expect(view.getByTestId('discord-disabled-readonly-note')).toBeTruthy()

    // Enabled state -> 2-step disable confirmation.
    requests.length = 0
    view.rerender(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow()}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    fireEvent.click(view.getByTestId('discord-disable-btn'))
    expect(requests).toHaveLength(0)
    expect(view.getByTestId('discord-disable-confirm-bar')).toBeTruthy()
    fireEvent.click(view.getByTestId('discord-disable-cancel-btn'))
    expect(view.queryByTestId('discord-disable-confirm-bar')).toBeNull()

    fireEvent.click(view.getByTestId('discord-disable-btn'))
    fireEvent.click(view.getByTestId('discord-disable-confirm-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/discord/enabled',
        method: 'POST',
        body: { enabled: false },
      },
    ])
  })

  it('manages Discord bot token registration, rotation, 2-step file deletion, RBAC, and sessionEpoch wipe', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const base = sampleDiscordRow()
    const missingTokenRow: GateConnectorRow = {
      ...base,
      status: 'disconnected',
      credential_source: 'none',
      gateway: { ...base.gateway!, bot_token_present: false, gateway_state: 'disconnected' },
    }

    const onMutated = vi.fn()
    const view = render(
      html`
        <${DiscordConnectorSection}
          row=${missingTokenRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('discord-credential-pill').textContent?.trim()).toBe('봇 없음')
    expect(view.queryByTestId('discord-gateway-pill')).toBeNull()
    expect(view.queryByTestId('discord-directory-pill')).toBeNull()
    expect((view.getByTestId('discord-setup-checklist') as HTMLDetailsElement).open).toBe(true)
    const tokenInput = view.getByTestId('discord-bot-token-input') as HTMLInputElement
    expect(tokenInput.type).toBe('password')
    expect(tokenInput.getAttribute('autocomplete')).toBe('new-password')

    // Reject whitespace without echoing input
    fireEvent.change(tokenInput, { target: { value: 'bad token whitespace' } })
    fireEvent.submit(view.getByTestId('discord-token-form'))
    const errFeedback = await view.findByTestId('discord-token-feedback')
    expect(errFeedback.getAttribute('role')).toBe('alert')
    expect(errFeedback.textContent).not.toContain('bad token whitespace')
    expect(requests).toHaveLength(0)

    // Register valid token
    const syntheticToken = ['discord', 'synthetic', 'token', '001'].join('-')
    fireEvent.change(tokenInput, { target: { value: syntheticToken } })
    fireEvent.submit(view.getByTestId('discord-token-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/discord/credentials',
      method: 'POST',
      body: { bot_token: syntheticToken },
    })
    expect(tokenInput.value).toBe('')
    expect(view.container.textContent).not.toContain(syntheticToken)

    // File-backed token shows rotate toggle + 2-step delete
    view.rerender(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ credential_source: 'file' })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('discord-credential-pill').textContent?.trim()).toBe('토큰 설정됨 (파일)')
    expect(view.queryByTestId('discord-token-form')).toBeNull()

    // Open rotate form and verify sessionEpoch wipes entered token
    fireEvent.click(view.getByTestId('discord-token-rotate-toggle'))
    const rotateInput = view.getByTestId('discord-bot-token-input') as HTMLInputElement
    fireEvent.change(rotateInput, { target: { value: 'temp-rotate-token' } })
    act(() => {
      bumpSessionEpoch()
    })
    await waitFor(() => expect(view.queryByTestId('discord-token-form')).toBeNull())

    // 2-step delete saved file token
    requests.length = 0
    fireEvent.click(view.getByTestId('discord-token-delete-btn'))
    expect(requests).toHaveLength(0)
    expect(view.getByTestId('discord-token-delete-confirm-bar')).toBeTruthy()
    fireEvent.click(view.getByTestId('discord-token-delete-confirm'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/discord/credentials',
      method: 'DELETE',
      body: {},
    })

    // Env-backed token hides delete button; non-admin sees provenance pill only
    view.rerender(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ credential_source: 'env' })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('discord-credential-pill').textContent?.trim()).toBe('토큰 설정됨 (환경변수)')
    expect(view.queryByTestId('discord-token-delete-btn')).toBeNull()
    expect(view.getByTestId('discord-token-rotate-toggle')).toBeTruthy()

    view.rerender(
      html`
        <${DiscordConnectorSection}
          row=${sampleDiscordRow({ credential_source: 'env' })}
          canAdmin=${false}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('discord-credential-pill').textContent?.trim()).toBe('토큰 설정됨 (환경변수)')
    expect(view.queryByTestId('discord-credential-card')).toBeNull()
    expect(view.queryByTestId('discord-token-form')).toBeNull()
  })

  it('refreshes on DELETE 503, blocks Escape while deleting, restores focus on delete error, links input a11y, and wipes unsent token on pagehide', async () => {
    let deleteResolve!: (res: Response) => void
    let deleteMode: 'hang' | '503' = '503'
    let postStatus = 500
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'DELETE') {
        if (deleteMode === '503') {
          return jsonResponse({ ok: false, error: 'reload failed after delete' }, 503)
        }
        return new Promise<Response>((resolve) => {
          deleteResolve = resolve
        })
      }
      if (init?.method === 'POST') {
        return jsonResponse({ ok: false, error: 'backend unavailable' }, postStatus)
      }
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const parentKeyDown = vi.fn()
    const renderSection = (row: GateConnectorRow) => html`
      <div onKeyDown=${parentKeyDown}>
        <${DiscordConnectorSection}
          row=${row}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      </div>
    `
    const view = render(renderSection(sampleDiscordRow({ credential_source: 'file' })))

    // DELETE 503 (file deleted, reload failed) must call onMutated, close confirm bar, and surface alert;
    // when parent refreshes to credential_source='none', the newly mounted empty input must NOT carry
    // aria-invalid or aria-describedby pointing to the delete error (and missing delete btn is handled cleanly).
    fireEvent.click(view.getByTestId('discord-token-delete-btn'))
    fireEvent.click(view.getByTestId('discord-token-delete-confirm'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(view.queryByTestId('discord-token-delete-confirm-bar')).toBeNull()
    const alert503 = view.getByTestId('discord-token-feedback')
    expect(alert503.getAttribute('role')).toBe('alert')

    const base = sampleDiscordRow()
    view.rerender(renderSection({
      ...base,
      status: 'disconnected',
      credential_source: 'none',
      gateway: { ...base.gateway!, bot_token_present: false, gateway_state: 'disconnected' },
    }))
    expect(view.queryByTestId('discord-token-delete-btn')).toBeNull()
    const freshInput = view.getByTestId('discord-bot-token-input') as HTMLInputElement
    expect(freshInput.value).toBe('')
    expect(freshInput.getAttribute('aria-invalid')).toBeNull()
    expect(freshInput.getAttribute('aria-describedby')).toBeNull()

    // POST server error (500 / 503) links aria-describedby to the alert WITHOUT setting aria-invalid="true".
    fireEvent.change(freshInput, { target: { value: 'valid-discord-token-001' } })
    fireEvent.submit(view.getByTestId('discord-token-form'))
    const postErr = await view.findByTestId('discord-token-feedback')
    expect(postErr.getAttribute('role')).toBe('alert')
    expect(freshInput.getAttribute('aria-invalid')).toBeNull()
    expect(freshInput.getAttribute('aria-describedby')).toBe(postErr.id)

    // Restore file-backed state for busy Escape and failed DELETE focus restoration checks.
    view.rerender(renderSection(sampleDiscordRow({ credential_source: 'file' })))

    // Escape while DELETE is in flight stops propagation without closing the confirm bar;
    // failed DELETE closes confirm bar and restores focus to the delete button.
    deleteMode = 'hang'
    fireEvent.click(view.getByTestId('discord-token-delete-btn'))
    const confirmBar = view.getByTestId('discord-token-delete-confirm-bar')
    fireEvent.click(view.getByTestId('discord-token-delete-confirm'))
    fireEvent.keyDown(confirmBar, { key: 'Escape' })
    expect(parentKeyDown).not.toHaveBeenCalled()
    expect(view.getByTestId('discord-token-delete-confirm-bar')).toBeTruthy()

    await act(async () => {
      deleteResolve(jsonResponse({ ok: false, error: 'disk busy' }, 500))
    })
    await waitFor(() => expect(view.queryByTestId('discord-token-delete-confirm-bar')).toBeNull())
    expect(view.getByTestId('discord-token-feedback').getAttribute('role')).toBe('alert')
    expect(document.activeElement).toBe(view.getByTestId('discord-token-delete-btn'))
    expect(onMutated).toHaveBeenCalledTimes(1)

    // Local whitespace input error sets aria-invalid="true" + aria-describedby; typing clears prior alert; pagehide wipes unsent token.
    fireEvent.click(view.getByTestId('discord-token-rotate-toggle'))
    const input = view.getByTestId('discord-bot-token-input') as HTMLInputElement
    fireEvent.change(input, { target: { value: 'has space' } })
    fireEvent.submit(view.getByTestId('discord-token-form'))
    const errFeedback = await view.findByTestId('discord-token-feedback')
    expect(errFeedback.id).toBeTruthy()
    expect(input.getAttribute('aria-invalid')).toBe('true')
    expect(input.getAttribute('aria-describedby')).toBe(errFeedback.id)

    // POST 503 clears input + triggers onMutated, linking aria-describedby without aria-invalid="true".
    postStatus = 503
    fireEvent.change(input, { target: { value: 'valid-rotate-token' } })
    expect(view.queryByTestId('discord-token-feedback')).toBeNull()
    expect(input.getAttribute('aria-invalid')).toBeNull()
    expect(input.getAttribute('aria-describedby')).toBeNull()

    fireEvent.submit(view.getByTestId('discord-token-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    const post503Err = view.getByTestId('discord-token-feedback')
    expect(post503Err.getAttribute('role')).toBe('alert')
    expect(input.value).toBe('')
    expect(input.getAttribute('aria-invalid')).toBeNull()
    expect(input.getAttribute('aria-describedby')).toBe(post503Err.id)

    fireEvent.change(input, { target: { value: 'unsent-discord-token' } })
    expect(view.queryByTestId('discord-token-feedback')).toBeNull()
    act(() => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect(input.value).toBe('')
  })
})

describe('SimpleConnectorSection', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockCopyToClipboard.mockResolvedValue(true)
  })

  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
  })

  it('renders Telegram plain-Korean setup guide (@BotFather) and performs bind/unbind mutations', async () => {
    const calls: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      calls.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse(calls.length === 1
        ? bindingReply('telegram', 'unbind', { target_id: '-100999888', keeper_name: 'sangsu' })
        : bindingReply('telegram', 'bind', { target_id: '-100555666', keeper_name: 'sol' }))
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          preselectedKeeper="sol"
          refreshNonce=${1}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent).toBe('봇 없음')
    expect(view.getByTestId('simple-status-error').textContent).toContain('TELEGRAM_BOT_TOKEN')

    const guideText = view.getByTestId('simple-setup-guide').textContent ?? ''
    expect(guideText).toContain('@BotFather')
    expect(guideText).toContain('/newbot')
    expect((view.getByTestId('simple-setup-guide') as HTMLDetailsElement).open).toBe(true)
    expect(view.getByTestId('telegram-token-form')).toBeTruthy()

    // Unbind existing Telegram chat
    fireEvent.click(view.getByTestId('simple-unbind-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(calls[0]).toEqual({
      url: '/api/v1/gate/connector/unbind?name=telegram',
      method: 'POST',
      body: { channel_id: '-100999888', keeper_name: 'sangsu' },
    })

    // Bind new Telegram chat using preselected keeper 'sol'
    fireEvent.change(view.getByTestId('simple-channel-id-input'), { target: { value: '-100555666' } })
    fireEvent.submit(view.getByTestId('simple-bind-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(calls[1]).toEqual({
      url: '/api/v1/gate/connector/bind?name=telegram',
      method: 'POST',
      body: { channel_id: '-100555666', keeper_name: 'sol' },
    })

    // Audit subtab renders recent audit entries
    fireEvent.click(view.getByTestId('simple-subtab-audit'))
    const auditRows = view.getAllByTestId('simple-audit-row')
    expect(auditRows).toHaveLength(1)
    expect(auditRows[0]?.textContent).toContain('-100999888')
    expect(auditRows[0]?.textContent).toContain('연결')
    expect(useConnectorAuditSpy).toHaveBeenCalledWith('telegram', 1)
  })

  it('offers neither power action while the polling connector has invalid configuration', () => {
    for (const make of [sampleTelegramRow, sampleIMessageRow]) {
      const row = make({ enabled: false, error: '', config_state: { state: 'invalid', reason: 'invalid enabled' } })
      const view = render(html`<${SimpleConnectorSection} row=${row} canAdmin=${true} keeperNames=${['luna']}
        refreshNonce=${0} onMutated=${vi.fn()} />`)
      expect(view.getByTestId('simple-status-error').textContent).toContain('invalid enabled')
      expect(view.queryByTestId('simple-disabled-callout')).toBeNull()
      expect(view.queryByTestId('simple-enable-btn')).toBeNull()
      expect(view.queryByTestId('simple-disable-btn')).toBeNull()
      view.unmount()
    }
  })

  it('renders iMessage macOS setup guide (전체 디스크 접근 권한) and respects read-only mode for non-admin', () => {
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow()}
          canAdmin=${false}
          keeperNames=${['luna']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent).toBe('macOS 전용 · 오프라인')
    const guideText = view.getByTestId('simple-setup-guide').textContent ?? ''
    expect(guideText).toContain('전체 디스크 접근 권한')
    expect(guideText).toContain('메시지')
    expect(guideText).toContain('self-chat')
    expect(guideText).toContain('source-chat')

    expect(view.queryByTestId('simple-bind-form')).toBeNull()
    expect(view.queryAllByTestId('simple-unbind-btn')).toHaveLength(0)
    expect(view.getByTestId('simple-binding-row').textContent).toContain('+821012345678')
    expect(view.getByTestId('simple-binding-row').textContent).toContain('luna')
  })

  it('says apart that nobody looked for the chat with oneself, that there is none and that looking failed', () => {
    const noteFor = (self_chat: IMessageSelfChat, overrides: Partial<GateConnectorRow> = {}) => {
      const view = render(
        html`
          <${SimpleConnectorSection}
            row=${sampleIMessageRow({
              imessage: {
                poll_state: 'polling',
                reply_mode: 'self-chat',
                self_chat,
                cursor_rowid: 12,
                chat_db_readable: true,
              },
              ...overrides,
            })}
            canAdmin=${true}
            keeperNames=${['luna']}
            refreshNonce=${0}
            onMutated=${vi.fn()}
          />
        `,
      )
      const note = view.queryByTestId('imessage-selfchat-note')
      const shown = note && { role: note.getAttribute('role'), text: note.textContent }
      view.unmount()
      return shown
    }

    const notLookedUp = noteFor({ state: 'not_looked_up' })
    const absent = noteFor({ state: 'absent' })
    const unreadable = noteFor({ state: 'unreadable', reason: 'chat.db read failed: step: BUSY' })
    expect(notLookedUp?.role).toBe('status')
    expect(absent?.role).toBe('alert')
    expect(unreadable?.role).toBe('alert')
    expect(unreadable?.text).toContain('chat.db read failed: step: BUSY')
    expect(new Set([notLookedUp?.text, absent?.text, unreadable?.text]).size).toBe(3)

    expect(noteFor({ state: 'known' })).toBeNull()
    // Nobody looks for the chat while the connector is off, so an older answer says nothing now.
    expect(noteFor({ state: 'absent' }, { enabled: false, config_state: { state: 'disabled' } })).toBeNull()
  })

  it('guards against iMessage chat_guid pastes with 1-click chat_identifier extraction and copies safe lookup command', async () => {
    expect(extractIMessageChatIdentifier('iMessage;-;+821012345678')).toBe('+821012345678')
    expect(extractIMessageChatIdentifier('any;+;chat42')).toBe('chat42')
    expect(extractIMessageChatIdentifier('SMS;-;+821012345678')).toBe('+821012345678')
    expect(extractIMessageChatIdentifier('RCS;-;+821012345678')).toBe('+821012345678')
    expect(extractIMessageChatIdentifier('+821012345678')).toBeNull()

    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow({
            status: 'unavailable',
            imessage: {
              poll_state: 'polling',
              reply_mode: 'self-chat',
              self_chat: { state: 'absent' },
              cursor_rowid: 12,
              chat_db_readable: true,
            },
          })}
          canAdmin=${true}
          keeperNames=${['luna', 'sangsu']}
          preselectedKeeper="luna"
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent).toBe('응답 불가 · 확인 필요')
    expect(view.getByTestId('simple-status-pill').getAttribute('data-tone')).toBe('warn')

    // Safe read-only lookup command copy
    fireEvent.click(view.getByTestId('imessage-copy-lookup-cmd'))
    await waitFor(() => expect(mockCopyToClipboard).toHaveBeenCalledWith(IMESSAGE_CHAT_LOOKUP_CMD))

    // Placeholder uses chat_identifier (never iMessage;-; GUID)
    const input = view.getByTestId('simple-channel-id-input') as HTMLInputElement
    expect(input.placeholder).toContain('+821012345678')
    expect(input.placeholder).not.toContain('iMessage;-;')

    // Pasting a full chat_guid triggers inline warning + 1-click extraction
    fireEvent.change(input, { target: { value: 'iMessage;-;+821012345678' } })
    expect(view.getByTestId('imessage-guid-warning')).toBeTruthy()
    fireEvent.click(view.getByTestId('imessage-extract-identifier-btn'))
    expect(input.value).toBe('+821012345678')
    expect(view.queryByTestId('imessage-guid-warning')).toBeNull()
  })

  it('distinguishes Telegram binding-store error & stale status and clears stale custom keeper on toggle', () => {
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({
            status: 'offline',
            error: 'bindings.json permission denied',
            bindings: { kind: 'unreadable', error: 'bindings.json permission denied' },
          })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )
    expect(view.getByTestId('simple-status-pill').textContent).toBe('설정·저장소 확인 필요')
    expect(view.getByTestId('simple-subtab-bindings').textContent).toBe('연결 목록 (확인 필요)')

    // Stale status renders 응답 지연
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({ status: 'stale', error: '' })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )
    expect(view.getByTestId('simple-status-pill').textContent).toBe('응답 지연')

    // Toggling custom keeper back to select clears hidden stale keeperName
    fireEvent.change(view.getByTestId('simple-channel-id-input'), { target: { value: '-100123' } })
    fireEvent.click(view.getByTestId('simple-keeper-custom-toggle'))
    fireEvent.change(view.getByTestId('simple-keeper-input'), { target: { value: 'ghost' } })
    expect((view.getByTestId('simple-bind-submit') as HTMLButtonElement).disabled).toBe(false)
    fireEvent.click(view.getByTestId('simple-keeper-custom-toggle'))
    expect((view.getByTestId('simple-bind-submit') as HTMLButtonElement).disabled).toBe(true)
  })

  it('blocks same-tick double submit and guards A->B->A stale settlement on SimpleConnectorSection', async () => {
    let resolveFirst!: (res: Response) => void
    const calls: string[] = []
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      calls.push(String(input))
      if (calls.length === 1) {
        return new Promise<Response>((resolve) => { resolveFirst = resolve })
      }
      return Promise.resolve(jsonResponse({ ok: true }))
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({ status: 'connected', error: '' })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          preselectedKeeper="sangsu"
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    fireEvent.change(view.getByTestId('simple-channel-id-input'), { target: { value: '-100111' } })
    const form = view.getByTestId('simple-bind-form')
    fireEvent.submit(form)
    fireEvent.submit(form)
    expect(calls).toHaveLength(1)

    // Switch Telegram -> iMessage -> Telegram before Request #1 resolves, type new draft.
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow()}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({ status: 'connected', error: '' })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    fireEvent.change(view.getByTestId('simple-channel-id-input'), { target: { value: '-100222' } })
    await act(async () => {
      resolveFirst(jsonResponse(bindingReply('telegram', 'bind', { target_id: '-100111', keeper_name: 'sangsu' })))
    })
    expect(onMutated).toHaveBeenCalledTimes(1)
    expect((view.getByTestId('simple-channel-id-input') as HTMLInputElement).value).toBe('-100222')
  })

  it.each([
    { ok: true },
    bindingReply('telegram', 'bind', { target_id: '-1002', keeper_name: 'other' }),
    bindingReply('telegram', 'unbind', { target_id: '-1002', keeper_name: 'sangsu' }),
  ])('keeps an unconfirmed binding and rereads without resubmitting, %j', async reply => {
    const fetch = vi.fn(async () => jsonResponse(reply))
    globalThis.fetch = fetch as typeof globalThis.fetch
    const onMutated = vi.fn()
    const view = render(html`
      <${SimpleConnectorSection}
        row=${sampleTelegramRow({ status: 'connected', error: '' })} canAdmin=${true}
        keeperNames=${['sangsu']} preselectedKeeper="sangsu" refreshNonce=${0}
        onMutated=${onMutated} />
    `)
    const field = view.getByTestId('simple-channel-id-input') as HTMLInputElement
    fireEvent.change(field, { target: { value: '-1002' } })
    fireEvent.submit(view.getByTestId('simple-bind-form'))
    const notice = await view.findByTestId('simple-mutation-error')
    expect(notice.textContent).toContain('저장 여부')
    expect(field.value).toBe('-1002')
    expect(onMutated).toHaveBeenCalledTimes(1)
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('surfaces server errors honestly on bind failure without calling onMutated', async () => {
    globalThis.fetch = vi.fn(async () =>
      jsonResponse({ ok: false, error: 'channel already bound to another keeper' }, 409),
    ) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({ status: 'connected', error: '' })}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          preselectedKeeper="sangsu"
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent).toBe('연결됨')
    fireEvent.change(view.getByTestId('simple-channel-id-input'), { target: { value: 'chat-42' } })
    fireEvent.submit(view.getByTestId('simple-bind-form'))

    const alert = await view.findByTestId('simple-mutation-error')
    expect(alert.getAttribute('role')).toBe('alert')
    expect(alert.textContent).toContain('channel already bound to another keeper')
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('renders generic fallback setup guide and resets draft input when switching connectors', () => {
    const genericRow: GateConnectorRow = {
      connector_id: 'signal',
      display_name: 'Signal',
      channel: 'signal',
      status: 'disconnected',
      error: '',
      enabled: true,
      bindings: { kind: 'read', rows: [] },
      targets: null,
      gateway: null,
    }

    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow()}
          canAdmin=${true}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    const channelInput = view.getByTestId('simple-channel-id-input') as HTMLInputElement
    fireEvent.change(channelInput, { target: { value: 'draft-telegram-chat' } })
    expect(channelInput.value).toBe('draft-telegram-chat')
    // Falls back to custom keeper text input when keeperNames is empty
    expect(view.getByTestId('simple-keeper-input')).toBeTruthy()

    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${genericRow}
          canAdmin=${true}
          keeperNames=${['sangsu']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent).toBe('끊김')
    expect(view.getByTestId('simple-setup-guide').textContent).toContain('Signal 연결 안내')
    expect((view.getByTestId('simple-channel-id-input') as HTMLInputElement).value).toBe('')
  })

  it('handles Telegram enable/disable toggle and @BotFather credentials CRUD with provenance and RBAC', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const disabledTelegram = sampleTelegramRow({
      enabled: false,
      credential_source: 'none',
      bot_token_present: false,
      error: 'binding unreadable',
    })
    expect(isSimpleConnectorDisabled(disabledTelegram)).toBe(true)

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${disabledTelegram}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent?.trim()).toBe('꺼짐')
    expect(view.queryByTestId('telegram-credential-pill')).toBeNull()
    expect(view.getByTestId('simple-status-error').textContent?.trim()).toBe('binding unreadable')

    // 1-click enable Telegram
    fireEvent.click(view.getByTestId('simple-enable-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/telegram/enabled',
      method: 'POST',
      body: { enabled: true },
    })

    // Register Telegram bot token
    const syntheticTgToken = ['tg', 'synthetic', 'bot', 'token'].join('-')
    const tgInput = view.getByTestId('telegram-bot-token-input') as HTMLInputElement
    expect(tgInput.type).toBe('password')
    expect(tgInput.getAttribute('autocomplete')).toBe('new-password')
    fireEvent.change(tgInput, { target: { value: syntheticTgToken } })
    fireEvent.submit(view.getByTestId('telegram-token-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests[1]).toEqual({
      url: '/api/v1/gate/connector/telegram/credentials',
      method: 'POST',
      body: { bot_token: syntheticTgToken },
    })
    expect(tgInput.value).toBe('')
    expect(view.container.textContent).not.toContain(syntheticTgToken)

    // Enabled + file-backed -> 2-step disable and 2-step token delete
    requests.length = 0
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({
            enabled: true,
            status: 'connected',
            error: '',
            bot_token_present: true,
            credential_source: 'file',
          })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('telegram-credential-pill').textContent?.trim()).toBe('파일 저장됨')
    fireEvent.click(view.getByTestId('telegram-token-delete-btn'))
    fireEvent.click(view.getByTestId('telegram-token-delete-confirm'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(3))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/telegram/credentials',
      method: 'DELETE',
      body: {},
    })

    fireEvent.click(view.getByTestId('simple-disable-btn'))
    fireEvent.click(view.getByTestId('simple-disable-confirm-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(4))
    expect(requests[1]).toEqual({
      url: '/api/v1/gate/connector/telegram/enabled',
      method: 'POST',
      body: { enabled: false },
    })

    // Non-admin member sees env provenance pill only without mutation controls
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({ enabled: true, bot_token_present: true, credential_source: 'env', error: '' })}
          canAdmin=${false}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('telegram-credential-pill').textContent?.trim()).toBe('환경변수')
    expect(view.queryByTestId('telegram-credential-card')).toBeNull()
    expect(view.queryByTestId('telegram-token-form')).toBeNull()
    expect(view.queryByTestId('simple-disable-btn')).toBeNull()
  })

  it('handles Telegram DELETE 503 refresh, busy Escape, delete-error focus, input a11y, pagehide wipe, and gateway credential fallback', async () => {
    let deleteResolve!: (res: Response) => void
    let deleteMode: '503' | 'hang' = '503'
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'DELETE') {
        if (deleteMode === '503') {
          return jsonResponse({ ok: false, error: 'reload failed after delete' }, 503)
        }
        return new Promise<Response>((resolve) => {
          deleteResolve = resolve
        })
      }
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const parentKeyDown = vi.fn()
    const fileRow = sampleTelegramRow({
      enabled: true,
      status: 'connected',
      error: '',
      bot_token_present: true,
      credential_source: 'file',
    })
    const view = render(
      html`
        <div onKeyDown=${parentKeyDown}>
          <${SimpleConnectorSection}
            row=${fileRow}
            canAdmin=${true}
            keeperNames=${['alpha']}
            refreshNonce=${0}
            onMutated=${onMutated}
          />
        </div>
      `,
    )

    // DELETE 503 calls onMutated, closes confirm bar, and surfaces alert
    fireEvent.click(view.getByTestId('telegram-token-delete-btn'))
    fireEvent.click(view.getByTestId('telegram-token-delete-confirm'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(view.queryByTestId('telegram-token-delete-confirm-bar')).toBeNull()
    expect(view.getByTestId('telegram-token-feedback').getAttribute('role')).toBe('alert')

    // Escape while busy suppresses propagation without closing; failed DELETE restores focus to delete btn
    deleteMode = 'hang'
    fireEvent.click(view.getByTestId('telegram-token-delete-btn'))
    const confirmBar = view.getByTestId('telegram-token-delete-confirm-bar')
    fireEvent.click(view.getByTestId('telegram-token-delete-confirm'))
    fireEvent.keyDown(confirmBar, { key: 'Escape' })
    expect(parentKeyDown).not.toHaveBeenCalled()
    expect(view.getByTestId('telegram-token-delete-confirm-bar')).toBeTruthy()

    await act(async () => {
      deleteResolve(jsonResponse({ ok: false, error: 'io failure' }, 200))
    })
    await waitFor(() => expect(view.queryByTestId('telegram-token-delete-confirm-bar')).toBeNull())
    expect(view.getByTestId('telegram-token-feedback').getAttribute('role')).toBe('alert')
    expect(document.activeElement).toBe(view.getByTestId('telegram-token-delete-btn'))
    expect(onMutated).toHaveBeenCalledTimes(1)

    // Typing clears error banner + a11y attributes; pagehide wipes unsent token
    fireEvent.click(view.getByTestId('telegram-token-rotate-toggle'))
    const tgInput = view.getByTestId('telegram-bot-token-input') as HTMLInputElement
    fireEvent.change(tgInput, { target: { value: 'bad telegram token' } })
    fireEvent.submit(view.getByTestId('telegram-token-form'))
    const errFeedback = await view.findByTestId('telegram-token-feedback')
    expect(tgInput.getAttribute('aria-invalid')).toBe('true')
    expect(tgInput.getAttribute('aria-describedby')).toBe(errFeedback.id)

    fireEvent.change(tgInput, { target: { value: 'unsent-tg-secret' } })
    expect(view.queryByTestId('telegram-token-feedback')).toBeNull()
    expect(tgInput.getAttribute('aria-invalid')).toBeNull()
    expect(tgInput.getAttribute('aria-describedby')).toBeNull()

    act(() => {
      window.dispatchEvent(new Event('pagehide'))
    })
    expect(tgInput.value).toBe('')

    // When credential_source is omitted, badge follows row.gateway.bot_token_present
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleTelegramRow({
            enabled: true,
            status: 'connected',
            error: '',
            bot_token_present: false,
            credential_source: undefined,
            gateway: {
              enabled: true,
              config_state: { state: 'enabled' },
              gateway_state: 'connected',
              bot_token_present: true,
              trigger_policy: 'mention_or_thread',
              directory: null,
              slackApps: null,
            },
          })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    const pill = view.getByTestId('telegram-credential-pill')
    expect(pill.textContent?.trim()).toBe('토큰 설정됨')
    expect(pill.getAttribute('data-tone')).toBe('ok')
  })

  function imessageEditor(poll: number, onMutated: () => void, cursor = '', guid = '') {
    return html`
      <${SimpleConnectorSection}
        row=${sampleIMessageRow({
          imessage_config: {
            reply_mode: 'self-chat',
            poll_interval_sec: poll,
            chat_db_path: '',
            self_chat_guid: guid,
            cursor_path: cursor,
          },
        })}
        canAdmin=${true}
        keeperNames=${['fixture']}
        refreshNonce=${0}
        onMutated=${onMutated}
      />
    `
  }

  it('allows editing a reply mode with a fractional iMessage interval from the server', async () => {
    const onMutated = vi.fn()
    globalThis.fetch = vi.fn(async () => jsonResponse({ ok: true })) as typeof fetch
    const view = render(imessageEditor(1.25, onMutated))
    const poll = view.getByTestId('imessage-poll-interval-input') as HTMLInputElement
    expect(poll.validity.stepMismatch).toBe(false)
    fireEvent.change(view.getByTestId('imessage-reply-mode-select'), { target: { value: 'source-chat' } })
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledOnce())
  })

  it('preserves an iMessage draft while incorporating refreshed fields that were not edited', () => {
    const onMutated = vi.fn()
    const view = render(imessageEditor(2, onMutated))
    const poll = view.getByTestId('imessage-poll-interval-input') as HTMLInputElement
    const mode = view.getByTestId('imessage-reply-mode-select') as HTMLSelectElement
    fireEvent.change(mode, { target: { value: 'source-chat' } })
    view.rerender(imessageEditor(3, onMutated))
    expect(poll.value).toBe('3')
    expect(mode.value).toBe('source-chat')
  })

  it('updates only edited iMessage fields and preserves explicit clears', async () => {
    const writes: unknown[] = []
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      writes.push(JSON.parse(String(init?.body)))
      return jsonResponse({ ok: true })
    }) as typeof fetch
    const onMutated = vi.fn()
    const view = render(imessageEditor(2, onMutated, 'fixture.json'))
    fireEvent.change(view.getByTestId('imessage-cursor-path-input'), { target: { value: '' } })
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledOnce())
    expect(writes).toEqual([{ cursor_path: '' }])
  })

  it('never copies the iMessage address from a snapshot into an edit or a save', async () => {
    const writes: unknown[] = []
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      writes.push(JSON.parse(String(init?.body)))
      return jsonResponse({ ok: true })
    }) as typeof fetch
    const onMutated = vi.fn()
    const view = render(imessageEditor(2, onMutated, '', 'iMessage;-;fixture@example.invalid'))
    const input = view.getByTestId('imessage-self-chat-guid-input') as HTMLInputElement
    expect(input.value).toBe('')
    fireEvent.change(view.getByTestId('imessage-poll-interval-input'), { target: { value: '3' } })
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(writes).toEqual([{ poll_interval_sec: 3 }])
    view.rerender(imessageEditor(3, onMutated, '', 'iMessage;-;[redacted]'))
    expect(input.value).toBe('')
    fireEvent.change(input, { target: { value: 'iMessage;-;replacement' } })
    view.rerender(imessageEditor(3, onMutated, 'cursor', 'iMessage;-;[redacted]'))
    expect(input.value).toBe('iMessage;-;replacement')
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(writes[1]).toEqual({ self_chat_guid: 'iMessage;-;replacement' })
    expect(input.value).toBe('')
    fireEvent.click(view.getByTestId('imessage-self-chat-guid-clear'))
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(3))
    expect(writes[2]).toEqual({ self_chat_guid: '' })
  })

  it('keeps following untouched fields after a refresh races a successful iMessage save', async () => {
    let finish!: (response: Response) => void
    globalThis.fetch = vi.fn(() => new Promise<Response>(resolve => { finish = resolve })) as typeof fetch
    const onMutated = vi.fn()
    const view = render(imessageEditor(2, onMutated, 'initial'))
    fireEvent.change(view.getByTestId('imessage-poll-interval-input'), { target: { value: '3' } })
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    view.rerender(imessageEditor(2, onMutated, 'during-save'))
    const poll = view.getByTestId('imessage-poll-interval-input') as HTMLInputElement
    const cursor = view.getByTestId('imessage-cursor-path-input') as HTMLInputElement
    expect(poll.value).toBe('3')
    expect(cursor.value).toBe('during-save')
    finish(jsonResponse({ ok: true }))
    await waitFor(() => expect(onMutated).toHaveBeenCalledOnce())
    view.rerender(imessageEditor(4, onMutated, 'after-save'))
    expect(poll.value).toBe('4')
    expect(cursor.value).toBe('after-save')
  })

  it('tracks a normalized server interval after saving an equivalent decimal', async () => {
    const onMutated = vi.fn()
    globalThis.fetch = vi.fn(async () => jsonResponse({ ok: true })) as typeof fetch
    const view = render(imessageEditor(2, onMutated))
    const poll = view.getByTestId('imessage-poll-interval-input') as HTMLInputElement
    fireEvent.change(poll, { target: { value: '3.00' } })
    fireEvent.click(view.getByTestId('imessage-config-submit'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledOnce())
    view.rerender(imessageEditor(3, onMutated))
    view.rerender(imessageEditor(4, onMutated))
    expect(poll.value).toBe('4')
  })

  it('handles iMessage enable/disable toggle, runtime.toml config validation & submit, and read-only view', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const imessageRow = sampleIMessageRow({
      enabled: false,
      error: '',
      imessage_config: {
        reply_mode: 'self-chat',
        poll_interval_sec: 2,
        chat_db_path: '',
        self_chat_guid: '',
        cursor_path: '',
      },
    })

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SimpleConnectorSection}
          row=${imessageRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    expect(view.getByTestId('simple-status-pill').textContent?.trim()).toBe('꺼짐')
    expect(view.queryByTestId('simple-status-error')).toBeNull()

    // 1-click enable iMessage
    fireEvent.click(view.getByTestId('simple-enable-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/imessage/enabled',
      method: 'POST',
      body: { enabled: true },
    })

    // Verify backend-aligned reply_mode options (self-chat, source-chat) and poll_interval_sec bounds
    const replySelect = view.getByTestId('imessage-reply-mode-select') as HTMLSelectElement
    expect(Array.from(replySelect.options).map((opt) => opt.value)).toEqual(['', 'self-chat', 'source-chat'])

    const pollInput = view.getByTestId('imessage-poll-interval-input') as HTMLInputElement
    fireEvent.change(pollInput, { target: { value: '0.1' } })
    fireEvent.submit(view.getByTestId('imessage-config-form'))
    const rangeErr = await view.findByTestId('imessage-config-feedback')
    expect(rangeErr.getAttribute('role')).toBe('alert')
    expect(requests).toHaveLength(1)

    // Submit valid iMessage config with advanced paths
    fireEvent.change(replySelect, { target: { value: 'source-chat' } })
    fireEvent.change(pollInput, { target: { value: '3.5' } })
    fireEvent.change(view.getByTestId('imessage-chat-db-path-input'), { target: { value: '/custom/chat.db' } })
    fireEvent.change(view.getByTestId('imessage-self-chat-guid-input'), { target: { value: 'iMessage;-;self' } })
    fireEvent.change(view.getByTestId('imessage-cursor-path-input'), { target: { value: '/custom/cursor.json' } })
    fireEvent.submit(view.getByTestId('imessage-config-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests[1]).toEqual({
      url: '/api/v1/gate/connector/imessage/config',
      method: 'POST',
      body: {
        reply_mode: 'source-chat',
        poll_interval_sec: 3.5,
        chat_db_path: '/custom/chat.db',
        self_chat_guid: 'iMessage;-;self',
        cursor_path: '/custom/cursor.json',
      },
    })

    // Partial dirty submit: editing only poll_interval_sec must NOT overwrite untouched paths or self_chat_guid
    requests.length = 0
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow({
            enabled: true,
            status: 'connected',
            imessage_config: {
              reply_mode: 'source-chat',
              poll_interval_sec: 5,
              chat_db_path: '/env/chat.db',
              self_chat_guid: 'iMessage;-;***6789',
              self_chat_guid_configured: true,
              cursor_path: '/env/cursor.json',
            },
          })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect((view.getByTestId('imessage-self-chat-guid-input') as HTMLInputElement).value).toBe('')
    fireEvent.change(view.getByTestId('imessage-poll-interval-input'), { target: { value: '7.5' } })
    fireEvent.submit(view.getByTestId('imessage-config-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(3))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/imessage/config',
      method: 'POST',
      body: { poll_interval_sec: 7.5 },
    })

    // The server names no interval while it refuses the setting: the field is empty, and another field still saves.
    requests.length = 0
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow({
            enabled: true,
            imessage_config: {
              reply_mode: 'source-chat',
              poll_interval_sec: null,
              chat_db_path: '',
              self_chat_guid: '',
              cursor_path: '',
            },
          })}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    await waitFor(() =>
      expect((view.getByTestId('imessage-poll-interval-input') as HTMLInputElement).value).toBe(''))
    fireEvent.change(view.getByTestId('imessage-reply-mode-select'), { target: { value: 'self-chat' } })
    fireEvent.submit(view.getByTestId('imessage-config-form'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(4))
    expect(requests[0]?.body).toEqual({ reply_mode: 'self-chat' })

    // Non-admin renders read-only iMessage config summary without form and NEVER exposes raw self_chat_guid
    view.rerender(
      html`
        <${SimpleConnectorSection}
          row=${sampleIMessageRow({
            enabled: true,
            status: 'connected',
            imessage_config: {
              reply_mode: 'source-chat',
              poll_interval_sec: 5,
              chat_db_path: '/custom/chat.db',
              self_chat_guid: 'iMessage;-;+821098765432',
              self_chat_guid_configured: true,
              cursor_path: '',
            },
          })}
          canAdmin=${false}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.queryByTestId('imessage-config-form')).toBeNull()
    const readonlyBlock = view.getByTestId('imessage-config-readonly')
    expect(readonlyBlock.textContent).toContain('source-chat')
    expect(readonlyBlock.textContent).toContain('5초')
    expect(readonlyBlock.textContent).toContain('/custom/chat.db')
    expect(view.getByTestId('imessage-readonly-selfchat-pill').textContent?.trim()).toBe('설정됨')
    expect(readonlyBlock.textContent).not.toContain('+821098765432')
  })
})
