// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { bumpSessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { SLACK_REQUIRED_BOT_SCOPES } from '../runtime/slack-agent-manifest'

const {
  mockSaveTriggerPolicy,
  mockCopyToClipboard,
  mockPushShellToast,
} = vi.hoisted(() => ({
  mockSaveTriggerPolicy: vi.fn<(connector: 'slack' | 'discord', policy: string) => Promise<void>>(),
  mockCopyToClipboard: vi.fn<(text: string) => Promise<boolean>>(),
  mockPushShellToast: vi.fn<(message: string, tone?: string, durationMs?: number) => number>(),
}))

vi.mock('./connector-policy-save', () => ({
  saveTriggerPolicy: mockSaveTriggerPolicy,
}))

vi.mock('../../components/common/copyable-code', () => ({
  copyToClipboard: mockCopyToClipboard,
}))

vi.mock('../../shell/shell-state', () => ({
  pushShellToast: mockPushShellToast,
}))

import { ConnectorPolicyEditor } from './connector-policy-editor'
import { isSlackDisabled, SlackConnectorSection } from './connector-slack-section'
import { keeperSlackBotPath } from '../../routes/paths'

const originalFetch = globalThis.fetch

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

// Slack as the server reports it: no binding rows and no bot socket of its
// own, one app per Keeper.
function sampleSlackRow(overrides: Partial<GateConnectorRow> = {}): GateConnectorRow {
  return {
    connector_id: 'slack',
    display_name: 'Slack',
    channel: 'slack',
    status: 'connected',
    error: '',
    enabled: true,
    bindings: null,
    targets: null,
    gateway: {
      enabled: true,
      config_state: { state: 'enabled' },
      gateway_state: 'connected',
      bot_token_present: null,
      trigger_policy: 'mention_or_thread',
      directory: null,
      slackApps: {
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
            workspace_id: null,
            workspace_name: null,
            error: 'Slack closed the socket',
            granted_scopes: null,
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
  mockSaveTriggerPolicy.mockReset().mockResolvedValue(undefined)
  mockCopyToClipboard.mockReset().mockResolvedValue(true)
  mockPushShellToast.mockReset().mockReturnValue(1)
})

afterEach(() => {
  cleanup()
  globalThis.fetch = originalFetch
})

describe('ConnectorPolicyEditor', () => {
  function expectShown(view: ReturnType<typeof render>, policy: string): void {
    const [mode, userId] = policy.split(':')
    expect((view.getByTestId(`policy-radio-${mode}`) as HTMLInputElement).checked).toBe(true)
    if (userId !== undefined) {
      expect((view.getByTestId('policy-operator-id-input') as HTMLInputElement).value).toBe(userId)
    }
  }

  it('requires a Discord snowflake before writing the user policy', async () => {
    const view = render(html`
      <${ConnectorPolicyEditor} connector="discord" currentPolicy="all" canAdmin=${true} onSaved=${vi.fn()} />
    `)
    fireEvent.click(view.getByTestId('policy-radio-user_only'))
    const input = view.getByTestId('policy-operator-id-input')
    const save = view.getByTestId('connector-policy-save-btn') as HTMLButtonElement
    expect(save.disabled).toBe(true)
    for (const value of ['0', 'U0123', '18446744073709551616']) {
      fireEvent.change(input, { target: { value } })
      expect(save.disabled).toBe(true)
      fireEvent.submit(view.getByTestId('connector-policy-editor-discord'))
      expect(mockSaveTriggerPolicy).not.toHaveBeenCalled()
    }
    fireEvent.change(input, { target: { value: ' 18446744073709551615 ' } })
    fireEvent.click(save)
    await waitFor(() => expect(mockSaveTriggerPolicy).toHaveBeenCalledWith('discord', 'user_only:18446744073709551615'))
  })

  it.each([
    ['slack', 'mention_or_thread'],
    ['discord', 'user_only:1234'],
  ] as const)('updates a clean %s policy and preview on refresh', (connector, later) => {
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
    view.rerender(editor(later))
    expectShown(view, later)
    expect(save.disabled).toBe(true)
    expect(mockSaveTriggerPolicy).not.toHaveBeenCalled()
  })

  it.each([
    ['slack', 'mention_or_thread'],
    ['discord', 'user_only:321'],
  ] as const)('keeps newer %s server values when save finishes late', async (connector, newer) => {
    let finish!: () => void
    mockSaveTriggerPolicy.mockImplementationOnce(() => new Promise<void>((resolve) => { finish = resolve }))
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
    view.rerender(editor(newer))
    await act(async () => { finish() })
    expect(onSaved).toHaveBeenCalledTimes(1)
    expectShown(view, newer)
    expect(save.disabled).toBe(true)
    view.rerender(editor('mention_only'))
    expectShown(view, 'mention_only')
  })

  it.each([
    ['slack', 'mention_or_thread'],
    ['discord', 'user_only:456'],
  ] as const)('reconciles %s readbacks without replacing new input', async (connector, draft) => {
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
    const [mode, userId] = draft.split(':')
    fireEvent.click(view.getByTestId(`policy-radio-${mode}`))
    if (userId !== undefined) {
      fireEvent.change(view.getByTestId('policy-operator-id-input'), { target: { value: userId } })
    }
    view.rerender(editor(2))
    expectShown(view, draft)
    expect(save.disabled).toBe(false)
  })

  it('saves mention_only and offers no Slack policy that names a person', async () => {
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
      expect(mockSaveTriggerPolicy).toHaveBeenCalledWith('slack', 'mention_only'),
    )
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(mockPushShellToast).toHaveBeenCalledTimes(1)

    expect(view.queryByTestId('policy-radio-user_only')).toBeNull()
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
    mockSaveTriggerPolicy.mockImplementation(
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
    mockSaveTriggerPolicy.mockImplementationOnce(
      () => new Promise<void>((resolve) => { resolveSave = resolve }),
    )
    fireEvent.click(view.getByTestId('connector-policy-save-btn'))
    await waitFor(() => expect(mockSaveTriggerPolicy).toHaveBeenCalledTimes(1))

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
  const orphan = { keeper_name: 'orphan', file_name: 'orphan.toml' }
  const orphanRemoved = {
    channel: 'slack', status: 'connected',
    slack_app_change: { keeper_name: 'orphan', result: 'orphan_removed' },
    slack_apps: { apps: [{ keeper_name: 'sangsu' }], stray_files: ['notes.toml'], folder_error: null },
  }
  const cleanupView = (onMutated: () => void, canAdmin = true, refreshNonce = 0, row = sampleSlackRow()) =>
    html`<${SlackConnectorSection} row=${row} canAdmin=${canAdmin} keeperNames=${['sangsu', 'luna']}
      refreshNonce=${refreshNonce} onMutated=${onMutated} />`
  const inspect = { name: '삭제 가능한 앱 설정 확인' }
  const remove = { name: 'orphan.toml 삭제' }
  const confirm = { name: '삭제 확인' }

  it('allows only an admin to confirm a server-verified orphan that matches a listed file', async () => {
    const onMutated = vi.fn()
    const base = sampleSlackRow()
    const row = sampleSlackRow({ gateway: { ...base.gateway!, slackApps: { ...base.gateway!.slackApps!,
      stray_files: ['orphan.toml', 'notes.toml', 'sangsu.toml', 'folder', 'README'] } } })
    const calls: { url: string; method: string; body: unknown }[] = []
    globalThis.fetch = vi.fn(async (url: RequestInfo | URL, opts?: RequestInit) => {
      calls.push({ url: String(url), method: opts?.method ?? 'GET', body: opts?.body && JSON.parse(String(opts.body)) })
      return opts?.method === 'DELETE' ? jsonResponse(orphanRemoved)
        : jsonResponse({ orphan_apps: [orphan, { file_name: 'sangsu.toml', keeper_name: 'sangsu' },
          { file_name: 'other.toml', keeper_name: 'other' }] })
    }) as typeof fetch
    const view = render(cleanupView(onMutated, false, 0, row))
    expect(view.queryByRole('button', inspect)).toBeNull()
    view.rerender(cleanupView(onMutated, true, 0, row))
    expect(view.queryByRole('button', remove)).toBeNull()
    expect(calls).toEqual([])
    fireEvent.click(view.getByRole('button', inspect))
    const candidate = await view.findByRole('button', remove)
    expect(view.getAllByRole('button', { name: /삭제$/ })).toEqual([candidate])
    fireEvent.click(candidate)
    const detail = view.getByRole('region', { name: 'orphan.toml 삭제 확인' })
    expect(detail.textContent).toContain('orphan.toml')
    expect(detail.textContent).toContain('토큰')
    fireEvent.click(view.getByRole('button', { name: '취소' }))
    expect(view.queryByRole('button', confirm)).toBeNull()
    const url = '/api/v1/gate/connector/slack/apps'
    expect(calls).toEqual([{ url, method: 'GET', body: undefined }])
    fireEvent.click(view.getByRole('button', remove))
    fireEvent.click(view.getByRole('button', confirm))
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(mockPushShellToast).toHaveBeenCalledWith(expect.stringContaining('orphan.toml'), 'success')
    expect(calls.slice(1)).toEqual([{ url, method: 'DELETE', body: { keeper_name: 'orphan', orphan_only: true } }])
    expect(view.queryByRole('button', remove)).toBeNull()
    expect(view.queryByRole('button', confirm)).toBeNull()
  })

  it('discards an orphan confirmation after a new read, session change or admin downgrade', async () => {
    const onMutated = vi.fn()
    globalThis.fetch = vi.fn(async () => jsonResponse({ orphan_apps: [orphan] })) as typeof fetch
    const view = render(cleanupView(onMutated))
    for (const reset of [
      () => view.rerender(cleanupView(onMutated, true, 1)),
      () => act(() => { bumpSessionEpoch() }),
      () => view.rerender(cleanupView(onMutated, false, 1)),
    ]) {
      fireEvent.click(view.getByRole('button', inspect))
      fireEvent.click(await view.findByRole('button', remove))
      expect(view.getByRole('button', confirm)).toBeTruthy()
      reset()
      await waitFor(() => expect(view.queryByRole('button', confirm)).toBeNull())
      expect(view.queryByRole('button', remove)).toBeNull()
    }
    expect(onMutated).not.toHaveBeenCalled()
  })

  it('requires a fresh check after an invalid read, a newly assigned Keeper or a missing receipt', async () => {
    const onMutated = vi.fn()
    const view = render(cleanupView(onMutated))
    globalThis.fetch = vi.fn(async () => jsonResponse({ orphan_apps: [{ file_name: 'orphan.toml' }] })) as typeof fetch
    fireEvent.click(view.getByRole('button', inspect))
    await view.findByRole('alert')
    expect(view.queryByRole('button', remove)).toBeNull()
    const uncertain = [
      jsonResponse({ channel: 'slack', status: 'connected' }),
      jsonResponse({ ...orphanRemoved, ok: false }),
      jsonResponse({ ...orphanRemoved, slack_app_change: { keeper_name: 'other', result: 'orphan_removed' } }),
      jsonResponse({ ...orphanRemoved, slack_app_change: { keeper_name: 'orphan', result: 'removed' } }),
      jsonResponse({ ...orphanRemoved, slack_apps: { apps: [], stray_files: ['orphan.toml'] } }),
      jsonResponse(orphanRemoved, 202), jsonResponse({}, 503),
    ]
    for (const failure of [jsonResponse({ error: 'Keeper assigned' }, 409), ...uncertain]) {
      globalThis.fetch = vi.fn(async (_url: RequestInfo | URL, opts?: RequestInit) =>
        opts?.method === 'DELETE' ? failure : jsonResponse({ orphan_apps: [orphan] })) as typeof fetch
      fireEvent.click(view.getByRole('button', inspect))
      fireEvent.click(await view.findByRole('button', remove))
      fireEvent.click(view.getByRole('button', confirm))
      expect((await view.findByRole('alert')).textContent).toContain('orphan.toml')
      expect(view.queryByRole('button', confirm)).toBeNull()
      expect(view.queryByRole('button', remove)).toBeNull()
    }
    expect(onMutated).toHaveBeenCalledTimes(uncertain.length)
    expect(mockPushShellToast.mock.calls.some(([, tone]) => tone === 'success')).toBe(false)
  })

  it('does not inspect an unreadable folder or offer a candidate for unrelated directory entries', async () => {
    const base = sampleSlackRow()
    const row = sampleSlackRow({ gateway: { ...base.gateway!, slackApps: { ...base.gateway!.slackApps!,
      folder_error: 'unavailable' } } })
    const onMutated = vi.fn()
    const view = render(cleanupView(onMutated, true, 0, row))
    expect(view.queryByRole('button', inspect)).toBeNull()
    globalThis.fetch = vi.fn(async () => jsonResponse({ orphan_apps: [] })) as typeof fetch
    view.rerender(cleanupView(onMutated))
    fireEvent.click(view.getByRole('button', inspect))
    await view.findByText('목록에 삭제 가능한 앱 설정이 없습니다.')
    expect(view.queryByRole('button', remove)).toBeNull()
    expect(onMutated).not.toHaveBeenCalled()
  })

  it.each([true, false])('only refreshes the original session after leaving during deletion (same session %s)', async (same) => {
    const onMutated = vi.fn()
    let finish!: (response: Response) => void
    globalThis.fetch = vi.fn(async (_url: RequestInfo | URL, opts?: RequestInit) => opts?.method === 'DELETE'
      ? new Promise<Response>(resolve => { finish = resolve })
      : jsonResponse({ orphan_apps: [orphan] })) as typeof fetch
    const view = render(cleanupView(onMutated))
    fireEvent.click(view.getByRole('button', inspect))
    fireEvent.click(await view.findByRole('button', remove))
    fireEvent.click(view.getByRole('button', confirm))
    const busy = view.getByRole('button', { name: '삭제 중…' }) as HTMLButtonElement
    expect(busy.disabled).toBe(true)
    fireEvent.click(busy)
    expect(globalThis.fetch).toHaveBeenCalledTimes(2)
    view.unmount()
    if (!same) bumpSessionEpoch()
    await act(async () => { finish(jsonResponse(orphanRemoved)) })
    expect(onMutated).toHaveBeenCalledTimes(same ? 1 : 0)
    expect(mockPushShellToast).not.toHaveBeenCalled()
  })

  it('copies only the chosen Slack access and pairs message reads with their events', async () => {
    const view = render(
      html`<${SlackConnectorSection}
        row=${sampleSlackRow()} canAdmin=${true} keeperNames=${['sangsu', 'luna', 'sol', 'rio']}
        refreshNonce=${0} onMutated=${vi.fn()} />`,
    )
    expect(view.getByTestId('slack-status-pill').textContent?.trim()).toBe('연결됨')
    expect(view.getByTestId('slack-sign-in-guide').textContent).toContain('/auth/slack/link/callback')
    fireEvent.click(view.getByTestId('slack-add-bot-open'))
    const picker = view.container.querySelector<HTMLSelectElement>('#slack-add-bot-keeper')!
    fireEvent.change(picker, { target: { value: 'sol' } })
    const toggle = (scope: string) => {
      fireEvent.click(view.container.querySelector<HTMLInputElement>(`input[type="checkbox"][value="${scope}"]`)!)
    }
    const copy = async () => {
      const next = mockCopyToClipboard.mock.calls.length
      fireEvent.click(view.container.querySelector('[data-action="copy-manifest"]')!)
      await waitFor(() => expect(mockCopyToClipboard).toHaveBeenCalledTimes(next + 1))
      const parsed = JSON.parse(mockCopyToClipboard.mock.calls[next]![0]) as {
        features: { agent_view: { agent_description: string }; app_home: { agent_tasks_enabled: boolean } }
        oauth_config: { scopes: { bot: string[] } }
        settings: { event_subscriptions: { bot_events: string[] } }
      }
      return {
        features: parsed.features, scopes: parsed.oauth_config.scopes.bot,
        events: parsed.settings.event_subscriptions.bot_events,
      }
    }
    const initial = await copy()
    expect(initial.features.agent_view.agent_description).toBeTruthy()
    expect(initial.features.app_home.agent_tasks_enabled).toBe(true)
    expect(initial.scopes).toEqual(expect.arrayContaining(['files:read', 'files:write', 'channels:history']))
    expect(initial.scopes.some(scope => scope.startsWith('groups:') || scope.startsWith('mpim:'))).toBe(false)
    expect(initial.scopes).not.toContain('usergroups:read')
    expect(initial.events).toContain('message.channels')
    for (const event of ['message.groups', 'message.mpim', 'reaction_added']) {
      expect(initial.events).not.toContain(event)
    }

    fireEvent.click(view.container.querySelector('.kp-slack-manifest summary')!)
    toggle('mpim:read')
    toggle('groups:read')
    toggle('usergroups:read')
    const names = await copy()
    expect(names.scopes).toEqual(expect.arrayContaining(['mpim:read', 'groups:read', 'usergroups:read']))
    expect(names.events).toEqual(initial.events)
    expect(names.scopes).not.toContain('mpim:history')
    expect(names.scopes).not.toContain('groups:history')

    toggle('groups:history')
    toggle('mpim:history')
    toggle('emoji:read')
    toggle('reactions:read')
    toggle('channels:history')
    const extra = await copy()
    expect(extra.scopes).toEqual(expect.arrayContaining(['groups:history', 'mpim:history', 'emoji:read', 'reactions:read']))
    expect(extra.events).toEqual(expect.arrayContaining(['message.groups', 'message.mpim', 'reaction_added']))
    expect(extra.scopes).not.toContain('channels:history')
    expect(extra.events).not.toContain('message.channels')
    expect(extra.events).toEqual(expect.arrayContaining(['message.im', 'app_mention']))
    const checked = view.container.querySelectorAll<HTMLInputElement>('.kp-slack-manifest input:checked')
    expect([...extra.scopes].sort()).toEqual([...SLACK_REQUIRED_BOT_SCOPES, ...Array.from(checked, input => input.value)].sort())

    // Changing the recipient should never give the next Keeper private history.
    fireEvent.change(picker, { target: { value: 'rio' } })
    expect((await copy()).scopes).toEqual(initial.scopes)
    fireEvent.click(view.container.querySelector('.kp-slack-manifest summary')!)
    for (const input of view.container.querySelectorAll<HTMLInputElement>('.kp-slack-manifest input:checked')) {
      fireEvent.click(input)
    }
    const minimal = await copy()
    expect(minimal.scopes).toEqual(SLACK_REQUIRED_BOT_SCOPES)
    expect(minimal.events).toEqual(expect.arrayContaining(['message.im', 'app_mention']))
    expect(minimal.events).not.toContain('message.channels')
  })

  it('lists each Keeper\'s own bot read-only, links it to that Keeper\'s settings, and offers no binding or token form', () => {
    const requests: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      requests.push(String(input))
      return jsonResponse({ ok: true })
    }) as typeof fetch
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

    // The token form lives in each Keeper's config tab; Slack keeps no binding rows to add or remove.
    expect(view.container.querySelector('input[type="password"]')).toBeNull()
    // The trigger-policy editor is the only form on the section.
    expect([...view.container.querySelectorAll('form')].map((form) => form.getAttribute('data-testid')))
      .toEqual(['connector-policy-editor-slack'])
    expect(view.container.querySelector('[data-testid^="slack-shared"], [data-testid^="slack-tab-"]')).toBeNull()
    expect(
      view.getAllByTestId('slack-app-keeper-link').map((link) => link.getAttribute('href')).sort(),
    ).toEqual([
      '#/keepers/luna/config?section=slack-bot',
      '#/keepers/sangsu/config?section=slack-bot',
    ])
    expect(requests).toEqual([])
  })

  it('reads Slack status from its Keeper apps, with no binding rows behind it', () => {
    const base = sampleSlackRow()
    const withApps = (apps: NonNullable<NonNullable<GateConnectorRow['gateway']>['slackApps']>['apps']) =>
      sampleSlackRow({ gateway: base.gateway && { ...base.gateway, slackApps: { apps, stray_files: [], folder_error: null } } })
    const toneOf = (row: GateConnectorRow) => {
      const view = render(
        html`<${SlackConnectorSection} row=${row} canAdmin=${false} keeperNames=${[]} refreshNonce=${0} onMutated=${vi.fn()} />`,
      )
      const tone = view.queryByTestId('slack-status-pill')?.getAttribute('data-tone')
      view.unmount()
      return tone
    }
    const apps = base.gateway?.slackApps?.apps ?? []

    expect(base.bindings).toBeNull()
    expect(toneOf(base)).toBe('ok')
    // An app that is open but not connected yet is a warning, whatever the connector-wide aggregate says.
    expect(toneOf(withApps(apps.map((app) => ({ ...app, connected: false }))))).toBe('warn')
    // With no Keeper app there is no bot whose state could be told.
    expect(toneOf(withApps([]))).toBeUndefined()
  })

  const withoutBots = (base: GateConnectorRow): GateConnectorRow => (
    { ...base, gateway: { ...base.gateway!, slackApps: { apps: [], stray_files: [], folder_error: null } } }
  )

  // The same dummy values used when issuing the first app here.
  const testAppToken = 'xapp-1-a'
  const testBotToken = 'xoxb-1-b'

  it('does not carry a refused draft to a different Keeper', async () => {
    const send = vi.fn(async () => jsonResponse({
      ok: false, token_check: { token: 'bot', outcome: 'refused', detail: 'invalid_auth' },
    }, 400))
    globalThis.fetch = send as typeof fetch
    const view = render(cleanupView(vi.fn(), true, 0, withoutBots(sampleSlackRow())))
    const picker = view.getByLabelText('봇을 붙일 Keeper')
    const app = view.getByTestId('keeper-slack-app-token') as HTMLInputElement
    const bot = view.getByTestId('keeper-slack-bot-token') as HTMLInputElement
    fireEvent.change(picker, { target: { value: 'sangsu' } })
    fireEvent.change(app, { target: { value: testAppToken } })
    fireEvent.change(bot, { target: { value: testBotToken } })
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    await view.findByTestId('keeper-slack-bot-form-error')
    expect(bot.value).not.toBe('')
    fireEvent.change(picker, { target: { value: 'luna' } })
    expect(app.value).toBe('')
    expect(bot.value).toBe('')
    expect(view.queryByTestId('keeper-slack-bot-form-error')).toBeNull()
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    expect(send).toHaveBeenCalledTimes(1)
  })

  it.each(['selection', 'roster', 'return'] as const)('a save outlives its original %s without changing the next form', async change => {
    let finish!: (response: Response) => void
    globalThis.fetch = vi.fn(() => new Promise<Response>(resolve => { finish = resolve })) as typeof fetch
    const onMutated = vi.fn()
    const section = (keeper: string, keeperNames = ['sangsu', 'luna']) => html`
      <${SlackConnectorSection} row=${withoutBots(sampleSlackRow())} canAdmin=${true} keeperNames=${keeperNames}
        preselectedKeeper=${keeper} refreshNonce=${0} onMutated=${onMutated} />`
    const view = render(section('sangsu'))
    const input = () => view.getByTestId('keeper-slack-app-token') as HTMLInputElement
    fireEvent.change(input(), { target: { value: testAppToken } })
    fireEvent.change(view.getByTestId('keeper-slack-bot-token'), { target: { value: testBotToken } })
    fireEvent.submit(view.getByTestId('keeper-slack-bot-form'))
    await waitFor(() => expect(globalThis.fetch).toHaveBeenCalledTimes(1))
    view.rerender(change === 'roster' ? section('sangsu', ['luna']) : section('luna'))
    if (change === 'return') view.rerender(section('sangsu'))
    expect(input().value).toBe('')
    expect(input().disabled).toBe(false)
    fireEvent.change(input(), { target: { value: 'xapp-1-next' } })
    await act(async () => { finish(jsonResponse({
      channel: 'slack', status: 'disconnected',
      slack_app_change: { keeper_name: 'sangsu', result: 'saved' },
      slack_apps: { apps: [{ keeper_name: 'sangsu' }], stray_files: [] },
    })) })
    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(view.queryByTestId('slack-bot-added')).toBeNull()
    expect(input().value).toBe('xapp-1-next')
    expect(globalThis.fetch).toHaveBeenCalledTimes(1)
  })

  it('gives a Keeper its bot from the two tokens typed here, then leads to who owns it', async () => {
    const posts: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') posts.push([String(input), JSON.parse(String(init.body))])
      return jsonResponse({
        channel: 'slack', status: 'disconnected',
        slack_app_change: { keeper_name: 'new one', result: 'saved' },
        slack_apps: { apps: [{ keeper_name: 'new one', phase: 'verifying', connected: false }], stray_files: [] },
      })
    }) as typeof fetch
    const onMutated = vi.fn()
    const view = render(html`
      <${SlackConnectorSection} row=${sampleSlackRow()} canAdmin=${true} keeperNames=${['sangsu', 'luna', 'new one']}
        refreshNonce=${0} onMutated=${onMutated} />
    `)

    fireEvent.click(view.getByTestId('slack-add-bot-open'))
    const picker = view.getByLabelText('봇을 붙일 Keeper') as HTMLSelectElement
    expect(document.activeElement).toBe(picker)
    // Only a Keeper without a bot can be given one.
    expect(Array.from(picker.options).map((o) => o.value)).toEqual(['', 'new one'])
    fireEvent.change(view.getByTestId('keeper-slack-app-token'), { target: { value: testAppToken } })
    fireEvent.change(view.getByTestId('keeper-slack-bot-token'), { target: { value: testBotToken } })
    const save = view.container.querySelector<HTMLButtonElement>('[data-action="save"]')!
    // Without a Keeper the press says what is missing and sends nothing.
    fireEvent.click(save)
    expect(view.getByTestId('keeper-slack-bot-form-error')).toBeTruthy()
    expect(posts).toEqual([])
    fireEvent.change(picker, { target: { value: 'new one' } })
    expect(view.queryByTestId('keeper-slack-bot-form-error')).toBeNull()
    fireEvent.click(save)
    // The answer is for this Keeper, so another cannot be picked under it.
    expect(picker.disabled).toBe(true)

    const added = await view.findByTestId('slack-bot-added')
    expect(document.activeElement).toBe(added)
    expect(posts).toEqual([[expect.stringContaining('/api/v1/gate/connector/slack/apps'),
      { keeper_name: 'new one', app_token: testAppToken, bot_token: testBotToken }]])
    expect(onMutated).toHaveBeenCalled()
    expect(added.querySelector('a')?.getAttribute('href')).toBe(`#${keeperSlackBotPath('new one')}`)
    expect(view.queryByTestId('slack-add-bot')).toBeNull()
  })

  it.each([[['sangsu', 'luna']], [['sangsu']]])('keeps the reason of a refused first save when the bot is listed after it, for Keepers %j', async (keeperNames) => {
    globalThis.fetch = vi.fn(async () => jsonResponse({ error: 'supervisor stopped' }, 503)) as typeof fetch
    const listed = sampleSlackRow()
    const apps = listed.gateway!.slackApps!
    const withFirstBot = { ...listed, gateway: { ...listed.gateway!, slackApps: { ...apps, apps: apps.apps.filter((app) => app.keeper_name === 'sangsu') } } }
    expect(withFirstBot.gateway.slackApps.apps).toHaveLength(1)
    const onMutated = vi.fn()
    const section = (row: GateConnectorRow) => html`
      <${SlackConnectorSection} row=${row} canAdmin=${true} keeperNames=${keeperNames} refreshNonce=${0} onMutated=${onMutated} />
    `
    const view = render(section(withoutBots(listed)))
    fireEvent.change(view.getByLabelText('봇을 붙일 Keeper'), { target: { value: 'sangsu' } })
    fireEvent.change(view.getByTestId('keeper-slack-app-token'), { target: { value: testAppToken } })
    fireEvent.change(view.getByTestId('keeper-slack-bot-token'), { target: { value: 'xoxb-' + '1-b' } })
    fireEvent.click(view.container.querySelector('[data-action="save"]')!)
    const reason = (await view.findByTestId('keeper-slack-bot-form-error')).textContent

    expect(onMutated).toHaveBeenCalledTimes(1)
    expect(view.queryByTestId('slack-bot-added')).toBeNull()
    view.rerender(section(withFirstBot))
    expect(view.getByTestId('slack-dedicated-app-row')).toBeTruthy()
    expect(view.getByTestId('keeper-slack-bot-form-error').textContent).toBe(reason)
    // A press must not trade the reason for a Keeper that is not there to pick.
    expect(view.container.querySelector<HTMLButtonElement>('[data-action="save"]')!.disabled).toBe(keeperNames.length === 1)
    // Now it has something to close to.
    fireEvent.click(view.container.querySelector('[data-action="close-form"]')!)
    expect(view.queryByTestId('slack-add-bot')).toBeNull()
  })

  it('keeps the form open while no Keeper has a bot, for an Admin and only when the server listed the bots', () => {
    const none = withoutBots(sampleSlackRow())
    const section = (row: GateConnectorRow, canAdmin = true) => html`
      <${SlackConnectorSection} row=${row} canAdmin=${canAdmin} keeperNames=${['sangsu', 'luna']} refreshNonce=${0} onMutated=${vi.fn()} />
    `
    const view = render(section(none))
    expect(view.getByTestId('slack-add-bot')).toBeTruthy()
    // It has nothing to close to.
    expect(view.container.querySelector('[data-action="close-form"]')).toBeNull()

    // The server lists no app while Slack is off or its folder is unreadable: that is not "no bot".
    const off = { ...none, enabled: false, gateway: { ...none.gateway!, enabled: false, config_state: { state: 'disabled' as const } } }
    const unread = { ...none, gateway: { ...none.gateway!, slackApps: { ...none.gateway!.slackApps!, folder_error: 'permission denied' } } }
    for (const shown of [section(none, false), section(off), section(unread)]) {
      view.rerender(shown)
      expect(view.queryByTestId('slack-add-bot')).toBeNull()
    }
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
    expect(view.queryByTestId('slack-disable-btn')).toBeNull()
    expect(view.queryByTestId('slack-enable-btn')).toBeNull()
    expect(view.getAllByTestId('slack-dedicated-app-row')).toHaveLength(2)
    expect(view.queryAllByTestId('slack-app-keeper-link')).toHaveLength(0)
  })

  it('only warns about missing core scopes on the affected app', () => {
    const base = sampleSlackRow()
    const apps = base.gateway?.slackApps?.apps ?? []
    const granted = SLACK_REQUIRED_BOT_SCOPES.filter((scope) => scope !== 'users:read')
    const row = sampleSlackRow({
      gateway: base.gateway && {
        ...base.gateway,
        slackApps: base.gateway.slackApps && {
          ...base.gateway.slackApps,
          apps: apps.map((app) => (app.keeper_name === 'sangsu' ? { ...app, granted_scopes: [...granted] } : app)),
        },
      },
    })
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${row}
          canAdmin=${false}
          keeperNames=${['sangsu', 'luna']}
          refreshNonce=${0}
          onMutated=${vi.fn()}
        />
      `,
    )

    const noteOf = (keeper: string) =>
      view
        .getAllByTestId('slack-dedicated-app-row')
        .find((el) => el.getAttribute('data-keeper') === keeper)
        ?.querySelector('[data-testid="slack-app-missing-scopes"]')?.textContent ?? null
    expect(noteOf('sangsu')).toContain('users:read')
    expect(noteOf('sangsu')).not.toContain('groups:read')
    const options = view.getByTestId('slack-app-optional-scopes')
    expect([...options.querySelectorAll('code')].map(node => node.textContent)).toContain('groups:read')
    expect(noteOf('luna')).toBeNull()
  })

  it('names the workspace and bot of a dedicated app, keeping the ids on hover, and shows ids when a name is blank', () => {
    const base = sampleSlackRow()
    const apps = base.gateway?.slackApps?.apps ?? []
    const named = apps.map((app) =>
      app.keeper_name === 'sangsu'
        ? { ...app, workspace_name: 'Acme Labs', bot_name: 'sangsu-bot' }
        : app,
    )
    const rowWith = (rowApps: typeof apps) =>
      sampleSlackRow({
        gateway: base.gateway && {
          ...base.gateway,
          slackApps: base.gateway.slackApps && { ...base.gateway.slackApps, apps: rowApps },
        },
      })
    const metaOf = (row: GateConnectorRow) => {
      const view = render(
        html`
          <${SlackConnectorSection}
            row=${row}
            canAdmin=${false}
            keeperNames=${['sangsu', 'luna']}
            refreshNonce=${0}
            onMutated=${vi.fn()}
          />
        `,
      )
      const sangsu = view
        .getAllByTestId('slack-dedicated-app-row')
        .find((el) => el.getAttribute('data-keeper') === 'sangsu')
      const meta = sangsu?.querySelector('[data-testid="slack-app-meta"]')
      const parts = Array.from(meta?.querySelectorAll('span') ?? []).map((span) => ({
        text: span.textContent,
        title: span.getAttribute('title'),
      }))
      view.unmount()
      return { text: meta?.textContent ?? null, parts }
    }

    expect(metaOf(rowWith(named))).toEqual({
      text: '팀 Acme Labs · 봇 sangsu-bot',
      parts: [
        { text: '팀 Acme Labs', title: 'T0123ABC' },
        { text: '봇 sangsu-bot', title: 'U0987SANGSU' },
      ],
    })
    const blank = apps.map((app) =>
      app.keeper_name === 'sangsu' ? { ...app, workspace_name: '\u3000', bot_name: ' ' } : app,
    )
    expect(metaOf(rowWith(blank))).toEqual({
      text: '팀 T0123ABC · 봇 U0987SANGSU',
      parts: [
        { text: '팀 T0123ABC', title: null },
        { text: '봇 U0987SANGSU', title: null },
      ],
    })
  })

  it('shows friendly disabled callout, hides raw disabled error, and enables Slack in 1 click', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return jsonResponse({ ok: true, enabled: true, reload_scope: 'hot_reload' }, 200)
    }) as typeof fetch

    const base = sampleSlackRow()
    const disabledRow: GateConnectorRow = {
      ...base,
      status: 'offline',
      enabled: false,
      error: '',
      gateway: {
        ...base.gateway!,
        enabled: false,
        config_state: { state: 'disabled' },
        gateway_state: 'disconnected',
        slackApps: { apps: [], stray_files: [], folder_error: null },
      },
    }

    expect(isSlackDisabled(disabledRow)).toBe(true)
    expect(isSlackDisabled({
      ...disabledRow,
      gateway: { ...disabledRow.gateway!, enabled: true, config_state: { state: 'enabled' } },
    })).toBe(false)
    expect(
      isSlackDisabled({
        ...disabledRow,
        gateway: {
          ...disabledRow.gateway!,
          enabled: false,
          config_state: { state: 'invalid', reason: 'slack.enabled must be a boolean' },
        },
      }),
    ).toBe(false)

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${disabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const statusPill = view.getByTestId('slack-status-pill')
    expect(statusPill.textContent?.trim()).toBe('꺼짐')
    expect(statusPill.getAttribute('data-tone')).toBe('warn')

    const callout = view.getByTestId('slack-disabled-callout')
    expect(callout.textContent).toContain('Slack 연결이 꺼져 있습니다')
    expect(view.queryByTestId('slack-connector-error')).toBeNull()
    expect(view.queryByTestId('slack-disable-btn')).toBeNull()
    expect(view.queryByTestId('slack-mode-visual')).toBeNull()

    // 1-click enable sends POST /api/v1/gate/connector/slack/enabled with { enabled: true }.
    const enableBtn = view.getByTestId('slack-enable-btn')
    expect(enableBtn.textContent?.trim()).toBe('Slack 켜기')
    fireEvent.click(enableBtn)

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/slack/enabled',
        method: 'POST',
        body: { enabled: true },
      },
    ])
    expect(mockPushShellToast).toHaveBeenCalledWith('Slack 연결을 켰습니다.', 'success')

    // Non-redundant errors are still surfaced even while disabled, including compound errors joined with "; ".
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${{ ...disabledRow, error: 'invalid [slack] table in runtime.toml' }}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('slack-connector-error').textContent).toContain('invalid [slack] table in runtime.toml')

    // Invalid configuration (server wire shape: enabled=false, config_state=invalid)
    // shows "설정 오류" + reason and keeps 1-click enable when enabled=false.
    const invalidReason = 'slack.enabled must be a boolean'
    const invalidConfigRow: GateConnectorRow = {
      ...base,
      status: 'offline',
      enabled: false,
      error: invalidReason,
      gateway: {
        ...base.gateway!,
        enabled: false,
        config_state: { state: 'invalid', reason: invalidReason },
        gateway_state: 'disconnected',
        slackApps: { apps: [], stray_files: [], folder_error: null },
      },
    }
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${invalidConfigRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.getByTestId('slack-status-pill').textContent?.trim()).toBe('설정 오류')
    expect(view.getByTestId('slack-status-pill').getAttribute('data-tone')).toBe('warn')
    expect(view.queryByTestId('slack-disabled-callout')).toBeNull()
    expect(view.queryByTestId('slack-disable-btn')).toBeNull()
    const invalidCallout = view.getByTestId('slack-config-invalid-callout')
    expect(invalidCallout.textContent).toContain('Slack 설정 오류')
    expect(invalidCallout.textContent).toContain(invalidReason)
    expect(view.getByTestId('slack-enable-btn').textContent?.trim()).toBe('Slack 켜기')

    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${{
            ...disabledRow,
            error: 'app folder unreadable',
          }}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    const compoundError = view.getByTestId('slack-connector-error')
    expect(compoundError.textContent?.trim()).toBe('app folder unreadable')

    // Non-admin sees read-only note and no toggle buttons when disabled.
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${disabledRow}
          canAdmin=${false}
          keeperNames=${[]}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.queryByTestId('slack-enable-btn')).toBeNull()
    expect(view.getByTestId('slack-disabled-readonly-note').textContent).toContain(
      '관리자가 이 화면에서 켤 수 있습니다.',
    )
  })

  it('surfaces inline error when enabling Slack fails and requires 2-step confirmation to disable Slack', async () => {
    const requests: { readonly url: string; readonly method: string; readonly body: unknown }[] = []
    let nextResponse: () => Response = () => jsonResponse({ ok: false, error: 'runtime.toml locked' }, 503)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      requests.push({
        url: String(input),
        method: init?.method ?? 'GET',
        body: init?.body ? JSON.parse(String(init.body)) : null,
      })
      return nextResponse()
    }) as typeof fetch

    const base = sampleSlackRow()
    const disabledRow: GateConnectorRow = {
      ...base,
      status: 'offline',
      error: '',
      gateway: { ...base.gateway!, enabled: false, config_state: { state: 'disabled' }, gateway_state: 'disconnected' },
    }
    const enabledRow: GateConnectorRow = {
      ...base,
      gateway: { ...base.gateway!, enabled: true },
    }

    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${disabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    fireEvent.click(view.getByTestId('slack-enable-btn'))
    const errAlert = await view.findByTestId('slack-toggle-error')
    expect(errAlert.getAttribute('role')).toBe('alert')
    expect(errAlert.textContent).toContain('Slack 켜기 실패: runtime.toml locked')
    expect(onMutated).not.toHaveBeenCalled()

    // Switch to enabled state -> verify 2-step disable confirmation flow.
    requests.length = 0
    nextResponse = () => jsonResponse({ ok: true, enabled: false, reload_scope: 'hot_reload' }, 200)
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${enabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    fireEvent.click(view.getByTestId('slack-disable-btn'))
    expect(requests).toHaveLength(0)
    expect(view.getByTestId('slack-disable-confirm-bar').textContent).toContain(
      '끄면 Slack 메시지를 받지도, 답하지도 않습니다.',
    )

    fireEvent.click(view.getByTestId('slack-disable-cancel-btn'))
    expect(view.queryByTestId('slack-disable-confirm-bar')).toBeNull()
    expect(requests).toHaveLength(0)

    // Re-open confirm bar and verify role downgrade clears it cleanly.
    fireEvent.click(view.getByTestId('slack-disable-btn'))
    expect(view.getByTestId('slack-disable-confirm-bar')).toBeTruthy()
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${enabledRow}
          canAdmin=${false}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.queryByTestId('slack-disable-confirm-bar')).toBeNull()

    // Re-enable admin, confirm disable -> sends POST { enabled: false }.
    view.rerender(
      html`
        <${SlackConnectorSection}
          row=${enabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )
    expect(view.queryByTestId('slack-disable-confirm-bar')).toBeNull()
    fireEvent.click(view.getByTestId('slack-disable-btn'))
    fireEvent.click(view.getByTestId('slack-disable-confirm-btn'))

    await waitFor(() => expect(onMutated).toHaveBeenCalledTimes(1))
    expect(requests).toEqual([
      {
        url: '/api/v1/gate/connector/slack/enabled',
        method: 'POST',
        body: { enabled: false },
      },
    ])
    expect(mockPushShellToast).toHaveBeenCalledWith('Slack 연결을 껐습니다.', 'success')
  })

  it.each([true, false])('refreshes the panel only for a successful Slack toggle after leaving its tab (ok=%s)', async (ok) => {
    let finish!: (res: Response) => void
    globalThis.fetch = vi.fn(() => new Promise<Response>((resolve) => { finish = resolve })) as typeof fetch
    const onMutated = vi.fn()
    const base = sampleSlackRow()
    const row: GateConnectorRow = {
      ...base, status: 'offline', gateway: { ...base.gateway!, enabled: false, config_state: { state: 'disabled' } },
    }
    const view = render(html`
      <${SlackConnectorSection}
        row=${row} canAdmin=${true} keeperNames=${['alpha']} refreshNonce=${0} onMutated=${onMutated}
      />
    `)
    fireEvent.click(view.getByTestId('slack-enable-btn'))
    view.unmount()
    await act(async () => { finish(jsonResponse({ ok, enabled: ok }, 200)) })
    expect(mockPushShellToast).not.toHaveBeenCalled()
    expect(onMutated).toHaveBeenCalledTimes(ok ? 1 : 0)
  })

  it('unlocks Slack toggle busy state and drops stale completion on sessionEpoch change', async () => {
    const pending: { resolve?: (res: Response) => void } = {}
    globalThis.fetch = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          pending.resolve = resolve
        }),
    ) as typeof fetch

    const base = sampleSlackRow()
    const disabledRow: GateConnectorRow = {
      ...base,
      status: 'offline',
      enabled: false,
      error: '',
      gateway: { ...base.gateway!, enabled: false, config_state: { state: 'disabled' }, gateway_state: 'disconnected' },
    }
    const onMutated = vi.fn()
    const view = render(
      html`
        <${SlackConnectorSection}
          row=${disabledRow}
          canAdmin=${true}
          keeperNames=${['alpha']}
          refreshNonce=${0}
          onMutated=${onMutated}
        />
      `,
    )

    const enableBtn = view.getByTestId('slack-enable-btn') as HTMLButtonElement
    fireEvent.click(enableBtn)
    await waitFor(() => expect(enableBtn.disabled).toBe(true))

    act(() => {
      bumpSessionEpoch()
    })

    await waitFor(() => expect(enableBtn.disabled).toBe(false))
    pending.resolve?.(jsonResponse({ ok: true, enabled: true, reload_scope: 'hot_reload' }, 200))
    await Promise.resolve()
    expect(onMutated).not.toHaveBeenCalled()
    expect(mockPushShellToast).not.toHaveBeenCalled()
  })
})
