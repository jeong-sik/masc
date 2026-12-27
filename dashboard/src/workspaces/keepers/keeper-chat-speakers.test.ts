// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { render, fireEvent, waitFor } from '@testing-library/react'
import { authSession } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { decodeHistoryRow } from './chat-history-api'
import { decodeChatSurface, formatChatSurfaceLabel } from './chat-surface'
import { sanitizeConnectorLabel } from './connector-safe-text'
import { KeeperChatTab } from './keeper-chat-tab'
import { makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('who wrote a chat message, and where', () => {
  setUpKeeperScreens()

  it('attributes saved user messages to their recorded speakers', async () => {
    const messages = [
      { id: 'external', role: 'user', content: 'External message', ts: 1, speaker_name: ' Minsu ', speaker_id: 'U123', speaker_authority: 'external' },
      { id: 'peer', role: 'user', content: 'Keeper request', ts: 2, speaker_id: 'peer-keeper', speaker_authority: 'keeper' },
      { id: 'owner', role: 'user', content: 'Operator message', ts: 3, speaker_authority: 'owner' },
      { id: 'named', role: 'user', content: 'Named legacy message', ts: 4, speaker_name: 'Mina', speaker_id: 'stable-id' },
      { id: 'unattributed', role: 'user', content: 'Older message', ts: 5 },
      { id: 'agent', role: 'user', content: 'Agent session request', ts: 6, speaker_name: 'codex-session', speaker_id: 'codex-session', speaker_authority: 'agent_session' },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const speakers = Array.from(
        container.querySelectorAll('.kp-msg[data-role="user"] .kp-msg-head > span'),
        (heading) => heading.textContent?.trim(),
      )
      expect(speakers).toEqual([
        'Minsu (외부)',
        'Keeper · peer-keeper',
        'Operator',
        'Mina',
        '사용자',
        'codex-session (에이전트 세션)',
      ])
    })
  })

  it('labels a reply an operator sent on the Keeper\'s account', async () => {
    const messages = [
      { id: 'asked', role: 'user', content: '질문이요', ts: 1, speaker_name: 'Minsu', speaker_id: 'U1', speaker_authority: 'external' },
      { id: 'answer', role: 'assistant', content: '제가 대신 답해요', ts: 2, speaker_authority: 'owner',
        delivery_key: { kind: 'operator_reply', operation_id: 'discord-reply-1' }, transcript_slot: { kind: 'terminal_result' } },
      { id: 'own', role: 'assistant', content: 'Keeper 의 답', ts: 3 },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const keeper = makeRosterKeeper()
    const { container } = render(
      html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const speakers = Array.from(
        container.querySelectorAll('.kp-msg[data-role="assistant"] .kp-msg-head > span'),
        (heading) => heading.textContent?.trim(),
      )
      expect(speakers).toEqual([`Operator 답장 · ${keeper.name} 계정`, keeper.name])
    })
    const evidence = Array.from(container.querySelectorAll('.kp-msg[data-role="assistant"]'),
      (row) => row.querySelector('[data-testid="chat-reply-evidence"]') !== null)
    expect(evidence).toEqual([false, true])
  })

  it('decodes connector locations fail-closed, strips control chars, and renders Discord/Slack/Telegram headers gracefully', async () => {
    // 1. Direct unit checks: full, partial, absent, control-char, and malformed-type rejection
    expect(sanitizeConnectorLabel(' \u001b[31m연구실\u001b[0m \u001b]0;evil\u0007\u202E ops\r\n\u007f ')).toBe('연구실  ops')
    expect(sanitizeConnectorLabel('\u001b[31m\u0000\u001f\r\n\t \u202E')).toBeNull()

    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({
          kind: 'discord',
          guild_id: '100',
          channel_id: '200',
          server_name: '연구실',
          channel_name: 'general',
        })!,
      ),
    ).toBe('Discord · 연구실 · #general')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'discord', channel_id: '200', channel_name: 'general' })!,
      ),
    ).toBe('Discord · #general')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'discord', guild_id: '100', channel_id: '200', server_name: '연구실' })!,
      ),
    ).toBe('Discord · 연구실')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({
          kind: 'discord',
          channel_id: '200',
          server_name: null,
          channel_name: '\u001b[31m\u0000',
        })!,
      ),
    ).toBe('Discord')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'slack', team_id: 'T1', channel_id: 'C1', server_name: 'Acme', channel_name: 'ops' })!,
      ),
    ).toBe('Slack · Acme · #ops')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'slack', channel_id: 'C1', channel_name: 'ops' })!,
      ),
    ).toBe('Slack · #ops')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'gate', label: 'telegram', server_name: '운영팀 그룹' })!,
      ),
    ).toBe('Telegram · 운영팀 그룹')
    expect(
      formatChatSurfaceLabel(
        decodeChatSurface({ kind: 'gate', label: 'telegram' })!,
      ),
    ).toBe('Telegram')
    expect(formatChatSurfaceLabel(decodeChatSurface({ kind: 'dashboard' })!)).toBeNull()

    // Malformed types fail closed (return null, never coerced)
    expect(decodeChatSurface({ kind: 'discord', channel_id: '200', server_name: 123 })).toBeNull()
    expect(decodeChatSurface({ kind: 'discord', channel_id: '200', channel_name: ['general'] })).toBeNull()
    expect(decodeChatSurface({ kind: 'slack', channel_id: 'C1', server_name: { bad: true } })).toBeNull()
    expect(decodeChatSurface({ kind: 'gate', label: 'telegram', server_name: false })).toBeNull()
    expect(decodeChatSurface({ kind: 'gate', label: 99 })).toBeNull()
    expect(decodeChatSurface({ kind: 'pigeon' })).toBeNull()
    expect(decodeChatSurface('unknown-surface')).toBeNull()
    expect(decodeChatSurface(42)).toBeNull()
    expect(
      decodeHistoryRow({
        id: 'bad-row',
        role: 'user',
        content: 'hi',
        ts: 1,
        speaker_authority: 'external',
        external_message_id: '301',
        surface: { kind: 'discord', channel_id: '200', server_name: 123 },
      })?.surface,
    ).toBeNull()

    // 2. End-to-end KeeperChatTab header pills across full/partial/absent/sanitized rows
    const messages = [
      {
        id: 'd-full',
        role: 'user',
        content: 'Discord full',
        ts: 1,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', guild_id: '100', channel_id: '200', server_name: '연구실', channel_name: 'general' },
      },
      {
        id: 'd-chan',
        role: 'user',
        content: 'Discord channel only',
        ts: 2,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', channel_id: '201', channel_name: '\u001b[31mdev\r\n' },
      },
      {
        id: 'd-bare',
        role: 'user',
        content: 'Discord DM',
        ts: 3,
        speaker_name: 'Minsu',
        speaker_authority: 'external',
        surface: { kind: 'discord', channel_id: '202' },
      },
      {
        id: 's-full',
        role: 'user',
        content: 'Slack full',
        ts: 4,
        speaker_name: 'Alice',
        speaker_authority: 'external',
        surface: { kind: 'slack', team_id: 'T1', channel_id: 'C1', server_name: 'Acme', channel_name: 'ops' },
      },
      {
        id: 'tg-group',
        role: 'user',
        content: 'Telegram group',
        ts: 5,
        speaker_name: 'Bob',
        speaker_authority: 'external',
        surface: { kind: 'gate', label: 'telegram', server_name: '운영팀 그룹' },
      },
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const payload = String(input).includes('/chat/history/page')
        ? { messages, has_more: false, next_cursor: null }
        : queuedOperations()
      return new Response(JSON.stringify(payload), {
        headers: { 'Content-Type': 'application/json' },
      })
    }))

    const { container } = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      const pills = Array.from(
        container.querySelectorAll('.kp-msg[data-role="user"] .kp-msg-head .kp-pill[data-tone="info"]'),
        (el) => el.textContent?.trim(),
      )
      expect(pills).toEqual([
        'Discord · 연구실 · #general',
        'Discord · #dev',
        'Discord',
        'Slack · Acme · #ops',
        'Telegram · 운영팀 그룹',
      ])
    })
  })

  it('authorizes native Discord reply in the active Keeper chat from Admin session and shell paths', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acct-admin-1', role: 'admin', csrfToken: 'csrf-discord-admin' })
    const keeper = makeRosterKeeper()
    const history = [
      {
        id: 'discord-row', role: 'user', content: 'Discord source', ts: 1,
        speaker_authority: 'external', external_message_id: '301',
        surface: { kind: 'discord', guild_id: '100', channel_id: '200', parent_channel_id: '199', thread_id: '200' },
      },
      { id: 'place-unknown-row', role: 'user', content: 'Discord source without its channel', ts: 2,
        speaker_authority: 'external', surface: { kind: 'discord' } },
    ]
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input), 'http://localhost')
      if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'DashboardShellPathsQuery') {
        return Response.json({
          data: {
            dashboardShell: {
              paths: { effectiveBasePath: '/work', effectiveMascRoot: '/work/.masc' },
            },
          },
        })
      }
      if (url.pathname === '/api/v1/keepers/discord/reply') {
        const body = JSON.parse(init?.body as string)
        return Response.json({
          operation_id: body.operation_id, keeper_name: keeper.name, chat_id: 'discord-row',
          channel_id: '200', original_message_id: '301', state: 'delivered', message_id: '302',
        })
      }
      if (url.pathname.endsWith('/chat/history/page')) {
        return Response.json({ messages: history, has_more: false, next_cursor: null })
      }
      return Response.json(queuedOperations())
    })
    vi.stubGlobal('fetch', mockFetch)
    const chat = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    fireEvent.click(await chat.findByRole('button', { name: 'Discord 답장' }))
    fireEvent.input(await chat.findByRole('textbox', { name: 'Discord 답장 내용' }), { target: { value: '답장' } })
    await waitFor(() => expect(chat.getByRole('button', { name: 'Discord로 보내기' }).hasAttribute('disabled')).toBe(false))
    fireEvent.click(chat.getByRole('button', { name: 'Discord로 보내기' }))
    expect((await chat.findByRole('link', { name: '전송한 메시지 열기' })).getAttribute('href'))
      .toBe('https://discord.com/channels/100/200/302')
    expect(
      mockFetch.mock.calls.filter(([input]) => {
        const u = new URL(String(input), 'http://localhost')
        return u.pathname === '/graphql' && u.searchParams.get('operationName') === 'DashboardShellPathsQuery'
      }),
    ).toHaveLength(1)
    expect(mockFetch.mock.calls.some(([input]) => String(input).includes('/api/v1/dashboard/shell'))).toBe(false)
    const request = mockFetch.mock.calls.find(([input]) => String(input) === '/api/v1/keepers/discord/reply')?.[1]
    expect(new Headers(request?.headers).get('x-masc-csrf-token')).toBe('csrf-discord-admin')
    expect(new Headers(request?.headers).get('authorization')).toBeNull()
    expect(mockFetch.mock.calls.some(([input]) => String(input).includes('/health'))).toBe(false)
    expect(JSON.parse(request?.body as string)).toMatchObject({
      chat_id: 'discord-row', keeper_name: keeper.name, content: '답장',
      expected_workspace: { base_path: '/work', masc_root: '/work/.masc' },
    })
    sessionStorage.clear()
  })

  it('names the Keeper or outside person who wrote a chat message, and where', async () => {
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/chat/history/page')) {
        return json({
          has_more: false,
          next_cursor: null,
          messages: [
            { id: 'm-1', role: 'user', content: 'DM from peer', ts: 100, speaker_authority: 'keeper', speaker_name: 'sangsu', surface: { kind: 'agent' } },
            { id: 'm-2', role: 'user', content: 'Slack ping', ts: 101, speaker_authority: 'external', speaker_name: 'alice', surface: { kind: 'slack', channel_name: 'ops' } },
          ],
        })
      }
      if (url.includes('/chat/operations')) return json({ operations: [] })
      return json({})
    })

    const chat = render(
      html`<${KeeperChatTab} keeper=${makeRosterKeeper()} onInspect=${vi.fn()} onMutated=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(chat.container.textContent).toContain('Keeper · sangsu')
      expect(chat.container.textContent).toContain('alice (외부)')
      expect(chat.container.textContent).toContain('Slack · #ops')
      expect(chat.container.textContent).toContain('agent')
      expect(chat.container.textContent).not.toContain('Operator')
    })
  })
})
