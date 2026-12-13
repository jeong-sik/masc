// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'

const {
  mockSetRuntimeParam,
  mockCopyToClipboard,
  mockPushShellToast,
  mockUseConnectorAudit,
  mockUseConnectorNameDirectory,
} = vi.hoisted(() => ({
  mockSetRuntimeParam: vi.fn<(key: string, value: unknown) => Promise<void>>(),
  mockCopyToClipboard: vi.fn<(text: string) => Promise<boolean>>(),
  mockPushShellToast: vi.fn<(message: string, tone?: string, durationMs?: number) => number>(),
  mockUseConnectorAudit: vi.fn(),
  mockUseConnectorNameDirectory: vi.fn(),
}))

vi.mock('../../api/dashboard-runtime', () => ({
  setRuntimeParam: mockSetRuntimeParam,
}))

vi.mock('../../components/common/copyable-code', () => ({
  copyToClipboard: mockCopyToClipboard,
}))

vi.mock('../../shell/shell-state', () => ({
  pushShellToast: mockPushShellToast,
}))

vi.mock('./connectors-shared', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./connectors-shared')>()
  return {
    ...actual,
    useConnectorAudit: mockUseConnectorAudit,
    useConnectorNameDirectory: mockUseConnectorNameDirectory,
  }
})

import {
  DiscordPolicyPreview,
  DiscordStancePreview,
  SlackModeVisual,
  SlackPolicyPreview,
} from './connector-previews'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { SLACK_AGENT_MANIFEST_JSON, SlackConnectorSection } from './connector-slack-section'

const originalFetch = globalThis.fetch

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function sampleSlackRow(overrides: Partial<GateConnectorRow> = {}): GateConnectorRow {
  return {
    connector_id: 'slack',
    display_name: 'Slack',
    channel: 'slack',
    status: 'connected',
    connected: true,
    error: '',
    binding_store_read_ok: true,
    bindings: {
      kind: 'read',
      rows: [
        { channel_id: 'C045OPS99', keeper_name: 'luna' },
      ],
    },
    targets: null,
    directMessages: {
      workspaceId: 'T0123ABC',
      rows: {
        kind: 'read',
        rows: [
          { team_id: 'T0123ABC', keeper_name: 'luna' },
        ],
      },
    },
    gateway: {
      gateway_state: 'connected',
      bot_token_present: true,
      app_token_present: true,
      trigger_policy: 'mention_or_thread',
      last_ready_at: '2026-12-13T10:00:00Z',
      directory: null,
      slackApps: {
        apps: [
          {
            kind: 'shared',
            keeper_name: null,
            phase: 'open',
            connected: true,
            gateway_state: 'connected',
            bot_user_id: 'USHARED',
            workspace_id: 'T0123ABC',
            error: null,
            remaining_channels: [],
            remaining_direct_messages: [],
          },
          {
            kind: 'keeper',
            keeper_name: 'sangsu',
            phase: 'open',
            connected: true,
            gateway_state: 'connected',
            bot_user_id: 'U0987SANGSU',
            workspace_id: 'T0123ABC',
            error: null,
            remaining_channels: [],
            remaining_direct_messages: [],
          },
          {
            kind: 'keeper',
            keeper_name: 'luna',
            phase: 'rows_remain',
            connected: false,
            gateway_state: 'disconnected',
            bot_user_id: null,
            workspace_id: null,
            error: 'shared-app binding rows still name this Keeper',
            remaining_channels: ['C045OPS99'],
            remaining_direct_messages: ['T0123ABC'],
          },
        ],
        stray_files: ['orphan.toml'],
        folder_error: null,
      },
    },
    ...overrides,
  }
}

beforeEach(() => {
  mockSetRuntimeParam.mockReset().mockResolvedValue(undefined)
  mockCopyToClipboard.mockReset().mockResolvedValue(true)
  mockPushShellToast.mockReset().mockReturnValue(1)
  mockUseConnectorAudit.mockReset().mockReturnValue({
    status: 'ready',
    entries: [
      {
        timestamp: '2026-12-13T09:50:00Z',
        action: 'bind',
        targetId: 'C045OPS99',
        keeperName: 'luna',
        actorName: 'admin',
        previousKeeper: '',
      },
      {
        timestamp: '2026-12-13T09:40:00Z',
        action: 'unbind',
        targetId: 'C099OLD01',
        keeperName: 'sol',
        actorName: 'admin',
        previousKeeper: 'sangsu',
      },
    ],
    error: null,
  })
  mockUseConnectorNameDirectory.mockReset().mockReturnValue({
    status: 'ready',
    mappings: [
      { id: 'C045OPS99', name: 'ops-alerts' },
      { id: 'C012DEV01', name: 'dev-masc' },
    ],
    hasMore: false,
    error: null,
    loadMore: vi.fn(),
    reload: vi.fn(),
  })
})

afterEach(() => {
  cleanup()
  globalThis.fetch = originalFetch
})

describe('connector-previews', () => {
  it('switches SlackPolicyPreview cleanly across all 4 modes including user_only approval buttons', () => {
    const view = render(html`<${SlackPolicyPreview} policyMode="mention_or_thread" />`)
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('답장 안 함')
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('PR 목록 조회 완료 · 3건')
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('멘션 없이 이어서 응답')

    view.rerender(html`<${SlackPolicyPreview} policyMode="mention_only" />`)
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('답장 안 함 (@멘션 필요)')

    view.rerender(html`<${SlackPolicyPreview} policyMode="all" />`)
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('멘션 없이 바로 응답')

    view.rerender(html`<${SlackPolicyPreview} policyMode="user_only" operatorId="U0123ADMIN" />`)
    const userOnlyText = view.getByTestId('slack-policy-preview').textContent ?? ''
    expect(userOnlyText).toContain('무시됨 (지정 관리자 아님)')
    expect(userOnlyText).toContain('U0123ADMIN')
    expect(userOnlyText).toContain('도구 실행 승인 요청')
    expect(userOnlyText).toContain('✓ 승인')
    expect(userOnlyText).toContain('✕ 거절')
    expect(view.container.querySelector('.capprove-card')).not.toBeNull()
  })

  it('renders DiscordPolicyPreview with circular avatars, SlackModeVisual, and DiscordStancePreview', () => {
    const discordPolicy = render(html`<${DiscordPolicyPreview} policyMode="user_only" operatorId="998877" />`)
    expect(discordPolicy.container.querySelectorAll('.cmsg-av.discord').length).toBeGreaterThan(0)
    expect(discordPolicy.getByTestId('discord-policy-preview').textContent).toContain('998877')
    cleanup()

    const modeView = render(html`<${SlackModeVisual} mode="dedicated" />`)
    expect(modeView.getByTestId('slack-mode-visual').textContent).toContain('sangsu')
    expect(modeView.getByTestId('slack-mode-visual').textContent).toContain('luna')
    expect(modeView.container.querySelector('.ctool-card')).not.toBeNull()
    modeView.rerender(html`<${SlackModeVisual} mode="shared" />`)
    expect(modeView.getByTestId('slack-mode-visual').textContent).toContain('#ops-alerts → luna')
    expect(modeView.getByTestId('slack-mode-visual').textContent).toContain('MASC 공용 봇')
    cleanup()

    const stanceView = render(html`<${DiscordStancePreview} stance="passive" />`)
    expect(stanceView.getByTestId('discord-stance-preview').textContent).toContain('조용히 기억함 (답장 X)')
    expect(stanceView.getByTestId('discord-stance-preview').textContent).toContain('기억한 맥락으로 답변')

    stanceView.rerender(html`<${DiscordStancePreview} stance="wake" />`)
    expect(stanceView.getByTestId('discord-stance-preview').textContent).toContain('스스로 깨어나 응답')

    stanceView.rerender(html`<${DiscordStancePreview} stance="ignore" />`)
    expect(stanceView.getByTestId('discord-stance-preview').textContent).toContain('읽지 않음 (무시)')
    expect(stanceView.getByTestId('discord-stance-preview').textContent).toContain('@멘션에만 응답')
  })
})

describe('ConnectorPolicyEditor', () => {
  it.each(['slack', 'discord'] as const)('updates a clean %s policy and preview on refresh', (connector) => {
    const onSaved = vi.fn()
    const editor = (policy: string) => html`
      <${ConnectorPolicyEditor} connector=${connector} currentPolicy=${policy} canAdmin=${true} onSaved=${onSaved} />
    `
    const view = render(editor('mention_or_thread'))
    const save = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
    view.rerender(editor('mention_only'))
    expect((view.getByTestId('policy-radio-mention_only') as HTMLInputElement).checked).toBe(true)
    expect(view.getByTestId(`${connector}-policy-preview`).getAttribute('data-policy-mode')).toBe('mention_only')
    expect(save.disabled).toBe(true)

    // The next refresh may acknowledge a draft, freeing the editor to follow later updates.
    fireEvent.click(view.getByTestId('policy-radio-all'))
    expect(save.disabled).toBe(false)
    view.rerender(editor('all'))
    expect(save.disabled).toBe(true)
    view.rerender(editor('user_only:1234'))
    expect((view.getByTestId('policy-operator-id-input') as HTMLInputElement).value).toBe('1234')
    expect(save.disabled).toBe(true)
    expect(mockSetRuntimeParam).not.toHaveBeenCalled()
  })

  it.each(['slack', 'discord'] as const)('keeps newer %s server values when save finishes late', async (connector) => {
    let finish!: () => void
    mockSetRuntimeParam.mockImplementationOnce(() => new Promise<void>((resolve) => { finish = resolve }))
    const onSaved = vi.fn()
    const editor = (policy: string) => html`
      <${ConnectorPolicyEditor} connector=${connector} currentPolicy=${policy} canAdmin=${true} onSaved=${onSaved} />
    `
    const view = render(editor('mention_only'))
    const save = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
    fireEvent.click(view.getByTestId('policy-radio-all'))
    fireEvent.click(save)

    // The stream echoes the write, then reports another change before the HTTP response.
    view.rerender(editor('all'))
    view.rerender(editor('user_only:321'))
    await act(async () => { finish() })
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect((view.getByTestId('policy-operator-id-input') as HTMLInputElement).value).toBe('321')
    expect(save.disabled).toBe(true)
    view.rerender(editor('mention_or_thread'))
    expect((view.getByTestId('policy-radio-mention_or_thread') as HTMLInputElement).checked).toBe(true)
  })

  it.each(['slack', 'discord'] as const)('reconciles %s readbacks without replacing new input', async (connector) => {
    const onSaved = vi.fn()
    const editor = (refreshNonce: number) => html`
      <${ConnectorPolicyEditor}
        connector=${connector} currentPolicy="mention_only" refreshNonce=${refreshNonce}
        canAdmin=${true} onSaved=${onSaved}
      />
    `
    const view = render(editor(0))
    const save = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
    fireEvent.click(view.getByTestId('policy-radio-all'))
    fireEvent.click(save)
    await waitFor(() => expect(onSaved).toHaveBeenCalledTimes(1))
    expect(save.disabled).toBe(true)

    // A render alone is not a new read. A completed refresh can report the old value again.
    view.rerender(editor(0))
    expect((view.getByTestId('policy-radio-all') as HTMLInputElement).checked).toBe(true)
    view.rerender(editor(1))
    expect((view.getByTestId('policy-radio-mention_only') as HTMLInputElement).checked).toBe(true)
    fireEvent.click(view.getByTestId('policy-radio-user_only'))
    const input = view.getByTestId('policy-operator-id-input') as HTMLInputElement
    fireEvent.change(input, { target: { value: '456' } })
    view.rerender(editor(2))
    expect((view.getByTestId('policy-operator-id-input') as HTMLInputElement).value).toBe('456')
    expect(save.disabled).toBe(false)
  })

  it('saves mention_only and user_only:U0123 via setRuntimeParam and rejects empty user ID', async () => {
    const onSaved = vi.fn()
    const view = render(
      html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy="mention_or_thread"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )

    const saveBtn = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
    expect(saveBtn.disabled).toBe(true)

    // Clicking mention_only immediately updates live preview and enables save.
    fireEvent.click(view.getByTestId('policy-radio-mention_only'))
    expect(view.getByTestId('slack-policy-preview').getAttribute('data-policy-mode')).toBe('mention_only')
    expect(saveBtn.disabled).toBe(false)

    fireEvent.click(saveBtn)
    await waitFor(() =>
      expect(mockSetRuntimeParam).toHaveBeenCalledWith('slack.trigger_policy', 'mention_only'),
    )
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(mockPushShellToast).toHaveBeenCalledTimes(1)

    // Selecting user_only without an ID must fail validation without calling setRuntimeParam.
    mockSetRuntimeParam.mockClear()
    fireEvent.click(view.getByTestId('policy-radio-user_only'))
    expect(view.getByTestId('slack-policy-preview').getAttribute('data-policy-mode')).toBe('user_only')
    expect(view.getByTestId('policy-user-only-box')).not.toBeNull()

    fireEvent.submit(view.getByTestId('connector-policy-editor-slack'))
    const alert = await view.findByTestId('connector-policy-error')
    expect(alert.getAttribute('role')).toBe('alert')
    expect(mockSetRuntimeParam).not.toHaveBeenCalled()

    // Filling U0123 sends exact wire value `user_only:U0123`.
    fireEvent.change(view.getByTestId('policy-operator-id-input'), { target: { value: ' U0123 ' } })
    expect(view.getByTestId('slack-policy-preview').textContent).toContain('U0123')
    fireEvent.click(view.getByTestId('connector-policy-save-btn'))

    await waitFor(() =>
      expect(mockSetRuntimeParam).toHaveBeenCalledWith('slack.trigger_policy', 'user_only:U0123'),
    )
    expect(onSaved).toHaveBeenCalledTimes(2)
  })

  it('hides save button and disables controls for non-admin sessions', () => {
    const view = render(
      html`
        <${ConnectorPolicyEditor}
          connector="discord"
          currentPolicy="mention_or_thread"
          canAdmin=${false}
          onSaved=${vi.fn()}
        />
      `,
    )
    expect(view.queryByTestId('connector-policy-save-btn')).toBeNull()
    expect((view.getByTestId('policy-radio-all') as HTMLInputElement).disabled).toBe(true)
    expect(view.getByTestId('discord-policy-preview')).not.toBeNull()
  })

  it('unlocks saving state and drops stale completion on sessionEpoch transition', async () => {
    let resolveSave: (() => void) | undefined
    mockSetRuntimeParam.mockImplementation(
      () =>
        new Promise<void>((resolve) => {
          resolveSave = resolve
        }),
    )
    const onSaved = vi.fn()
    const view = render(
      html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy="mention_or_thread"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )

    fireEvent.click(view.getByTestId('policy-radio-all'))
    fireEvent.click(view.getByTestId('connector-policy-save-btn'))
    await waitFor(() => expect((view.getByTestId('policy-radio-all') as HTMLInputElement).disabled).toBe(true))

    act(() => {
      bumpSessionEpoch()
    })

    await waitFor(() => expect((view.getByTestId('policy-radio-all') as HTMLInputElement).disabled).toBe(false))
    resolveSave?.()
    await Promise.resolve()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('syncs clean editor to background SSE updates, preserves dirty drafts, and invalidates via onSaved on connector switch', async () => {
    const onSaved = vi.fn()
    const view = render(
      html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy="mention_or_thread"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )

    // Clean editor MUST synchronize to incoming background SSE policy updates immediately.
    view.rerender(
      html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy="mention_only"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )
    expect((view.getByTestId('policy-radio-mention_only') as HTMLInputElement).checked).toBe(true)
    expect((view.getByTestId('connector-policy-save-btn') as HTMLButtonElement).disabled).toBe(true)

    // Admin selects 'all' (unsaved dirty draft) -> background SSE must NOT clobber local edit.
    fireEvent.click(view.getByTestId('policy-radio-all'))
    expect((view.getByTestId('policy-radio-all') as HTMLInputElement).checked).toBe(true)
    view.rerender(
      html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy="mention_or_thread"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )
    expect((view.getByTestId('policy-radio-all') as HTMLInputElement).checked).toBe(true)

    // Switching connector mid-save notifies parent via onSaved (to invalidate caches) while
    // dropping the stale toast and resetting the new connector's draft cleanly.
    let resolveSave: (() => void) | undefined
    mockSetRuntimeParam.mockImplementationOnce(
      () => new Promise<void>((resolve) => { resolveSave = resolve }),
    )
    fireEvent.click(view.getByTestId('connector-policy-save-btn'))
    await waitFor(() => expect(mockSetRuntimeParam).toHaveBeenCalledTimes(1))

    view.rerender(
      html`
        <${ConnectorPolicyEditor}
          connector="discord"
          currentPolicy="mention_or_thread"
          canAdmin=${true}
          onSaved=${onSaved}
        />
      `,
    )
    mockPushShellToast.mockClear()
    resolveSave?.()
    await Promise.resolve()
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(mockPushShellToast).not.toHaveBeenCalled()
    expect((view.getByTestId('policy-radio-mention_or_thread') as HTMLInputElement).checked).toBe(true)
  })
})

describe('SlackConnectorSection', () => {
  it('copies Slack Agent Manifest JSON with agent_view, agent_tasks_enabled, and file scopes', async () => {
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.getByTestId('slack-status-pill').textContent?.trim()).toBe('연결됨')
    expect(view.getByTestId('slack-setup-guide').textContent).toContain('Slack Agent 앱(agent_view) 3단계 만들기 가이드')
    const agentNote = view.getByTestId('slack-agent-features-note').textContent ?? ''
    expect(agentNote).toContain('chat.startStream')
    expect(agentNote).toContain('plan')
    expect(agentNote).toContain('agent_session_stopped')
    expect(agentNote).toContain('app_context_changed')
    expect(agentNote).toContain('files:read/write')

    fireEvent.click(view.getByTestId('slack-copy-manifest-btn'))
    await waitFor(() => expect(mockCopyToClipboard).toHaveBeenCalledWith(SLACK_AGENT_MANIFEST_JSON))

    const parsed = JSON.parse(SLACK_AGENT_MANIFEST_JSON) as {
      readonly features: {
        readonly agent_view: { readonly agent_description: string }
        readonly app_home: { readonly agent_tasks_enabled: boolean }
      }
      readonly oauth_config: { readonly scopes: { readonly bot: readonly string[] } }
    }
    expect(parsed.features.agent_view.agent_description).toBeTruthy()
    expect(parsed.features.app_home.agent_tasks_enabled).toBe(true)
    expect(parsed.oauth_config.scopes.bot).toContain('files:read')
    expect(parsed.oauth_config.scopes.bot).toContain('files:write')
  })

  it('registers a dedicated Slack bot, validates prefixes, clears tokens on switch/submit, and never leaks tokens', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ channel: 'slack', status: 'connected' }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          preselectedKeeper="sol"
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    expect(keeperSelect.value).toBe('sol')
    expect(appInput.type).toBe('password')
    expect(botInput.type).toBe('password')

    const syntheticAppToken = ['xapp', '1', 'synthetic-secret'].join('-')
    const syntheticBotToken = ['xoxb', 'synthetic-secret'].join('-')

    // Bad prefix rejected before network call and never echoed.
    fireEvent.change(appInput, { target: { value: 'invalid-secret-prefix' } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))
    const errBanner = await view.findByTestId('slack-app-feedback')
    expect(errBanner.getAttribute('role')).toBe('alert')
    expect(errBanner.textContent).not.toContain('invalid-secret-prefix')
    expect(requests).toHaveLength(0)

    // Switching keeper clears tokens immediately.
    fireEvent.change(keeperSelect, { target: { value: 'luna' } })
    expect(appInput.value).toBe('')
    expect(botInput.value).toBe('')

    // Submitting valid tokens sends POST /api/v1/gate/connector/slack/apps and wipes inputs.
    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: syntheticAppToken } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/slack/apps',
        method: 'POST',
        body: {
          keeper_name: 'sol',
          app_token: syntheticAppToken,
          bot_token: syntheticBotToken,
          unbind_shared: true,
        },
      },
    ])
    expect(appInput.value).toBe('')
    expect(botInput.value).toBe('')
    expect(view.container.textContent).not.toContain(syntheticAppToken)
    expect(view.container.textContent).not.toContain(syntheticBotToken)
  })

  it('requires 2-step confirmation before deleting a dedicated app and resolves rows_remain overlaps in 1 click', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    // 2-step delete confirmation for sangsu
    const deleteButtons = view.getAllByTestId('slack-app-delete-btn')
    fireEvent.click(deleteButtons[0]!)
    expect(requests).toHaveLength(0)

    fireEvent.click(view.getByTestId('slack-app-delete-cancel'))
    expect(view.queryByTestId('slack-app-delete-confirm')).toBeNull()

    fireEvent.click(view.getAllByTestId('slack-app-delete-btn')[0]!)
    fireEvent.click(view.getByTestId('slack-app-delete-confirm'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/slack/apps',
      method: 'DELETE',
      body: { keeper_name: 'sangsu' },
    })

    // 1-click overlap resolution for luna (rows_remain: 1 channel + 1 DM)
    requests.length = 0
    const overlapBtn = view.getByTestId('slack-app-resolve-overlap-btn')
    expect(overlapBtn.textContent).toBe('겹치는 공용 연결 해제')
    fireEvent.click(overlapBtn)
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/unbind?name=slack',
        method: 'POST',
        body: { channel_id: 'C045OPS99', keeper_name: 'luna' },
      },
      {
        url: '/api/v1/gate/connector/unbind?name=slack',
        method: 'POST',
        body: { target_kind: 'direct_messages', target_id: 'T0123ABC', keeper_name: 'luna' },
      },
    ])
  })

  it('tolerates 404 on already-unbound overlap rows, wipes tokens on sub-tab switch, rejects bare prefixes, and hides redundant unbind previousKeeper', async () => {
    let callIdx = 0
    const requests: { readonly url: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      callIdx += 1
      requests.push({
        url: String(input),
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      // First unbind returns 404 (already unbound); loop MUST continue to the second DM row.
      if (callIdx === 1) {
        return jsonResponse({ ok: false, error: 'binding not found' }, 404)
      }
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    mockUseConnectorAudit.mockReturnValue({
      status: 'ready',
      entries: [
        {
          timestamp: '2026-12-13T09:40:00Z',
          action: 'unbind',
          targetId: 'C045OPS99',
          keeperName: 'luna',
          actorName: 'admin',
          previousKeeper: 'luna',
        },
      ],
      error: null,
    })

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    // 404 tolerance on rows_remain overlap loop
    fireEvent.click(view.getByTestId('slack-app-resolve-overlap-btn'))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests).toHaveLength(2)
    expect(requests[1]?.body).toEqual({
      target_kind: 'direct_messages',
      target_id: 'T0123ABC',
      keeper_name: 'luna',
    })

    // Bare prefixes (`xapp-` / `xoxb-`) and spaces are rejected without hitting the network.
    requests.length = 0
    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: 'xapp-' } })
    fireEvent.change(botInput, { target: { value: 'xoxb-valid' } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))
    await view.findByTestId('slack-app-feedback')
    expect(requests).toHaveLength(0)

    // Switching away to Shared tab and back wipes entered raw tokens (secret hygiene).
    fireEvent.change(appInput, { target: { value: 'xapp-1-secret' } })
    fireEvent.change(botInput, { target: { value: 'xoxb-secret' } })
    fireEvent.click(view.getByTestId('slack-tab-shared'))
    fireEvent.click(view.getByTestId('slack-tab-apps'))
    expect((view.getByTestId('slack-app-token-input') as HTMLInputElement).value).toBe('')
    expect((view.getByTestId('slack-bot-token-input') as HTMLInputElement).value).toBe('')

    // When live shared bindings are already cleared, rows_remain button offers honest re-apply guidance.
    const clearedRow = sampleSlackRow({
      bindings: { kind: 'read', rows: [] },
      directMessages: { workspaceId: 'T0123ABC', rows: { kind: 'read', rows: [] } },
    })
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${clearedRow}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          refreshNonce=${1}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('slack-app-resolve-overlap-btn').textContent).toBe('토큰 다시 적용해 지금 시작')

    // Audit row hides redundant `(이전: luna)` when previousKeeper === keeperName.
    fireEvent.click(view.getByTestId('slack-tab-audit'))
    const auditRow = view.getByTestId('slack-audit-row')
    expect(auditRow.textContent).toContain('luna')
    expect(auditRow.textContent).not.toContain('이전: luna')
  })

  it('flags Slack Connected_unavailable as warn and invalidates cache when unmounted during overlap resolution', async () => {
    const unavailableRow = sampleSlackRow({
      status: 'offline',
      connected: true,
      binding_store_read_ok: false,
      bindings: { kind: 'unreadable', error: 'store locked' },
      gateway: {
        gateway_state: 'connected',
        bot_token_present: true,
        app_token_present: true,
        trigger_policy: 'mention_or_thread',
        last_ready_at: '2026-12-13T10:00:00Z',
        directory: null,
        slackApps: null,
      },
    })
    const statusView = render(
      html`
        <${SlackConnectorSection}
          row=${unavailableRow}
          canAdmin=${true}
          keeperNames=${['luna']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )
    expect(statusView.getByTestId('slack-status-pill').textContent?.trim()).toBe('확인 필요')
    expect(statusView.getByTestId('slack-status-pill').getAttribute('data-tone')).toBe('warn')
    statusView.unmount()

    let resolveFirst!: (res: Response) => void
    globalThis.fetch = vi.fn(
      () => new Promise<Response>((resolve) => { resolveFirst = resolve }),
    ) as typeof fetch
    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['luna']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    fireEvent.click(view.getByTestId('slack-app-resolve-overlap-btn'))
    view.unmount()
    await act(async () => {
      resolveFirst(jsonResponse({ ok: true }, 200))
    })
    expect(onMutated).toHaveBeenCalledTimes(1)
  })

  it('binds/unbinds shared channels & DMs with directory name lookup and displays audit history', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'luna', 'sol']}
          refreshNonce=${2}
          onMutated=${onMutated}
        />
      `,
    )

    // Switch to Shared Bindings tab
    fireEvent.click(view.getByTestId('slack-tab-shared'))
    const sharedRows = view.getAllByTestId('slack-shared-binding-row')
    expect(sharedRows[0]?.textContent).toContain('#ops-alerts')
    expect(sharedRows[0]?.textContent).toContain('C045OPS99')

    // Bind a channel selected from directory
    fireEvent.change(view.getByTestId('slack-shared-channel-select'), { target: { value: 'C012DEV01' } })
    fireEvent.change(view.getByTestId('slack-shared-keeper-select'), { target: { value: 'sol' } })
    fireEvent.submit(view.getByTestId('slack-shared-bind-form'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/bind?name=slack',
      method: 'POST',
      body: { channel_id: 'C012DEV01', keeper_name: 'sol' },
    })

    // Unbind existing channel binding
    fireEvent.click(view.getAllByTestId('slack-shared-unbind-btn')[0]!)
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests[1]).toEqual({
      url: '/api/v1/gate/connector/unbind?name=slack',
      method: 'POST',
      body: { channel_id: 'C045OPS99', keeper_name: 'luna' },
    })

    // Switch to Audit tab
    fireEvent.click(view.getByTestId('slack-tab-audit'))
    const auditRows = view.getAllByTestId('slack-audit-row')
    expect(auditRows).toHaveLength(2)
    expect(auditRows[0]?.textContent).toContain('연결')
    expect(auditRows[0]?.textContent).toContain('#ops-alerts')
    expect(auditRows[0]?.textContent).toContain('admin')
    expect(auditRows[1]?.textContent).toContain('연결 해제')
    expect(auditRows[1]?.textContent).toContain('이전: sangsu')
    expect(mockUseConnectorAudit).toHaveBeenCalledWith('slack', 2)
  })

  it('renders a strictly read-only view for non-admin members', () => {
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${false}
          keeperNames=${['sangsu', 'luna']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    expect(view.queryByTestId('connector-policy-save-btn')).toBeNull()
    expect(view.queryByTestId('slack-app-upsert-form')).toBeNull()
    expect(view.queryAllByTestId('slack-app-delete-btn')).toHaveLength(0)
    expect(view.queryAllByTestId('slack-app-rotate-btn')).toHaveLength(0)
    expect(view.queryByTestId('slack-app-resolve-overlap-btn')).toBeNull()

    fireEvent.click(view.getByTestId('slack-tab-shared'))
    expect(view.queryByTestId('slack-shared-bind-form')).toBeNull()
    expect(view.queryAllByTestId('slack-shared-unbind-btn')).toHaveLength(0)
  })

  it('wipes tokens and unlocks busy state when sessionEpoch changes mid-flight on SlackConnectorSection', async () => {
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
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const keeperSelect = view.getByTestId('slack-app-keeper-select') as HTMLSelectElement
    const appInput = view.getByTestId('slack-app-token-input') as HTMLInputElement
    const botInput = view.getByTestId('slack-bot-token-input') as HTMLInputElement
    const syntheticAppToken = ['xapp', '1', 'inflight-epoch'].join('-')
    const syntheticBotToken = ['xoxb', 'inflight-epoch'].join('-')

    fireEvent.change(keeperSelect, { target: { value: 'sol' } })
    fireEvent.change(appInput, { target: { value: syntheticAppToken } })
    fireEvent.change(botInput, { target: { value: syntheticBotToken } })
    fireEvent.submit(view.getByTestId('slack-app-upsert-form'))

    await waitFor(() => expect(appInput.disabled).toBe(true))

    act(() => {
      bumpSessionEpoch()
    })

    await waitFor(() => {
      expect(appInput.disabled).toBe(false)
      expect(appInput.value).toBe('')
      expect(botInput.value).toBe('')
      expect(keeperSelect.value).toBe('')
    })

    pending.resolve?.(jsonResponse({ ok: true }, 200))
    await Promise.resolve()
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('supports manual channel ID fallback and workspace direct_messages bind/unbind on shared tab', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true }, 200)
    }) as typeof fetch

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${sampleSlackRow()}
          canAdmin=${true}
          keeperNames=${['sangsu', 'sol']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    fireEvent.click(view.getByTestId('slack-tab-shared'))

    // Toggle to manual channel ID input and submit
    fireEvent.click(view.getByTestId('slack-shared-channel-mode-toggle'))
    fireEvent.change(view.getByTestId('slack-shared-target-input'), { target: { value: 'C999MANUAL' } })
    fireEvent.change(view.getByTestId('slack-shared-keeper-select'), { target: { value: 'sol' } })
    fireEvent.submit(view.getByTestId('slack-shared-bind-form'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests[0]).toEqual({
      url: '/api/v1/gate/connector/bind?name=slack',
      method: 'POST',
      body: { channel_id: 'C999MANUAL', keeper_name: 'sol' },
    })

    // Switch kind to direct_messages (auto-fills workspaceId T0123ABC) and submit
    fireEvent.change(view.getByTestId('slack-shared-kind-select'), { target: { value: 'direct_messages' } })
    expect((view.getByTestId('slack-shared-target-input') as HTMLInputElement).value).toBe('T0123ABC')
    fireEvent.submit(view.getByTestId('slack-shared-bind-form'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(2))
    expect(requests[1]).toEqual({
      url: '/api/v1/gate/connector/bind?name=slack',
      method: 'POST',
      body: { target_kind: 'direct_messages', target_id: 'T0123ABC', keeper_name: 'sol' },
    })

    // Unbind existing DM row (second unbind button on shared tab)
    fireEvent.click(view.getAllByTestId('slack-shared-unbind-btn')[1]!)
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(3))
    expect(requests[2]).toEqual({
      url: '/api/v1/gate/connector/unbind?name=slack',
      method: 'POST',
      body: { target_kind: 'direct_messages', target_id: 'T0123ABC', keeper_name: 'luna' },
    })
  })
})
