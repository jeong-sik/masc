// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { fetchGateConnectorsGql } from '../../api/gate-connectors-read'
import { resourceCache } from '../../core/resource-cache'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { openKeeperSettings, RoutedScreen } from '../../test-support/routed-screen'
import { KeeperConfigTab } from './keeper-config-tab'
import { KeeperMessengerCard } from './keeper-messenger-card'

vi.mock(import('../../core/relay-environment'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchRelayQuery: vi.fn(),
}))

// The Admin-only Slack bot section reads the full connector list.
vi.mock(import('../../api/gate-connectors-read'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchGateConnectorsGql: vi.fn(),
}))

type TargetRow = { readonly kind: string; readonly keeperName: string }
type SlackAppRow = { readonly keeperName: string; readonly phase: string; readonly connected: boolean }

function connector(connectorId: string, displayName: string, connection: string, targets: readonly TargetRow[]) {
  return {
    connectorId,
    displayName,
    connection,
    bindings: { __typename: 'GateConnectorBindingsRead', targets },
    gateway: null,
  }
}

/** Slack as the server answers it: no binding rows, one app per Keeper. */
function slackConnector(connection: string, apps: readonly SlackAppRow[]) {
  return { connectorId: 'slack', displayName: 'Slack', connection, bindings: null, gateway: { slackApps: { apps } } }
}

function unreadableConnector(connectorId: string, displayName: string, reason: string) {
  return {
    connectorId,
    displayName,
    connection: 'CONNECTED',
    bindings: { __typename: 'GateConnectorBindingsUnreadable', reason },
    gateway: null,
  }
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function answerConnectors(rows: readonly unknown[]): void {
  vi.mocked(fetchRelayQuery).mockResolvedValue(ok({ gateConnectors: rows }) as never)
}

describe('KeeperMessengerCard', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchRelayQuery).mockReset()
    vi.mocked(fetchGateConnectorsGql).mockReset().mockResolvedValue(ok([]))
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('renders connected Slack own-app and channel summaries with exact connector deep links', async () => {
    answerConnectors([
      slackConnector('CONNECTED', [{ keeperName: 'sangsu', phase: 'OPEN', connected: true }]),
      connector('discord', 'Discord', 'CONNECTED', [
        { kind: 'CHANNEL', keeperName: 'sangsu' },
        { kind: 'CHANNEL', keeperName: 'sangsu' },
        { kind: 'SERVER', keeperName: 'sangsu' },
      ]),
      connector('telegram', 'Telegram', 'DISCONNECTED', [
        { kind: 'CHANNEL', keeperName: 'sangsu' },
      ]),
      connector('imessage', 'iMessage', 'OFFLINE', [
        { kind: 'CHANNEL', keeperName: 'sangsu' },
      ]),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByText('연결됨 2/4').getAttribute('data-tone')).toBe('ok')
    })

    const slackRow = within(card).getByRole('group', { name: 'Slack' })
    expect(within(slackRow).getByText('연결됨').getAttribute('data-tone')).toBe('ok')
    expect(slackRow.textContent).toContain('전용 봇 연결됨 · DM·스레드 스트리밍 지원')
    expect(within(slackRow).getByRole('link', { name: '관리 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=slack&keeper=sangsu')

    const discordRow = within(card).getByRole('group', { name: 'Discord' })
    expect(within(discordRow).getByText('연결됨').getAttribute('data-tone')).toBe('ok')
    expect(discordRow.textContent).toContain('채널 2곳 · 서버 전체 1곳')
    expect(within(discordRow).getByRole('link', { name: '관리 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=discord&keeper=sangsu')

    const telegramRow = within(card).getByRole('group', { name: 'Telegram' })
    expect(within(telegramRow).getByText('연결 끊김').getAttribute('data-tone')).toBe('warn')
    expect(telegramRow.textContent).toContain('채널 1곳')
    expect(within(telegramRow).getByRole('link', { name: '관리 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=telegram&keeper=sangsu')

    const imessageRow = within(card).getByRole('group', { name: 'iMessage' })
    expect(within(imessageRow).getByText('오프라인').getAttribute('data-tone')).toBeNull()
    expect(imessageRow.textContent).toContain('채널 1곳')
    expect(within(imessageRow).getByRole('link', { name: '관리 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=imessage&keeper=sangsu')

    expect(within(card).getAllByRole('link')[0]!.getAttribute('href'))
      .toBe('#/settings/connectors?keeper=sangsu')

    // Re-mounting within cache TTL reuses the cached bindings with zero duplicate requests.
    view.unmount()
    const remount = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    expect(remount.getByText('연결됨 2/4')).toBeTruthy()
    expect(vi.mocked(fetchRelayQuery)).toHaveBeenCalledTimes(1)
  })

  it('never displays green connected header pill when zero bound connectors are live connected', async () => {
    answerConnectors([
      connector('telegram', 'Telegram', 'DISCONNECTED', [{ kind: 'CHANNEL', keeperName: 'sangsu' }]),
      connector('imessage', 'iMessage', 'OFFLINE', [{ kind: 'CHANNEL', keeperName: 'sangsu' }]),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByText('확인 필요 · 등록 2').getAttribute('data-tone')).toBe('warn')
    })
    expect(within(card).queryByText(/^연결됨/)).toBeNull()
    view.unmount()

    resourceCache.clearAll()
    answerConnectors([
      connector('imessage', 'iMessage', 'OFFLINE', [{ kind: 'CHANNEL', keeperName: 'sangsu' }]),
    ])
    const offlineView = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const offlineCard = offlineView.getByTestId('keeper-messenger-card')
    await waitFor(() => {
      expect(within(offlineCard).getByText('오프라인 · 등록 1').getAttribute('data-tone')).toBeNull()
    })
  })

  it('updates summary when keeperName prop changes', async () => {
    answerConnectors([
      slackConnector('CONNECTED', [{ keeperName: 'sangsu', phase: 'OPEN', connected: true }]),
      connector('discord', 'Discord', 'CONNECTED', [{ kind: 'CHANNEL', keeperName: 'luna' }]),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByRole('group', { name: 'Slack' })).toBeTruthy()
    })
    expect(within(card).getByText('연결됨 1').getAttribute('data-tone')).toBe('ok')
    expect(within(card).queryByRole('group', { name: 'Discord' })).toBeNull()

    view.rerender(html`<${KeeperMessengerCard} keeperName="luna" />`)
    expect(within(card).getByRole('group', { name: 'Discord' })).toBeTruthy()
    expect(within(card).queryByRole('group', { name: 'Slack' })).toBeNull()
    expect(within(card).getByRole('link', { name: '관리 →' }).getAttribute('href'))
      .toBe('#/settings/connectors?connector=discord&keeper=luna')

    // Switching to a Keeper with no bindings shows empty guidance.
    view.rerender(html`<${KeeperMessengerCard} keeperName="sol" />`)
    await waitFor(() => {
      expect(within(card).getByTestId('keeper-messenger-empty')).toBeTruthy()
    })
    expect(within(card).getAllByRole('link').map((link) => link.getAttribute('href')))
      .toEqual(['#/settings/connectors?keeper=sol'])
  })

  it('sends no gateConnectors requests and shows admin-only notice for worker sessions', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker' })

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    expect(within(card).getByTestId('keeper-messenger-admin-only')).toBeTruthy()
    expect(within(card).queryByRole('link', { name: '관리 →' })).toBeNull()
    expect(within(card).getAllByRole('link').map((link) => link.getAttribute('href')))
      .toEqual(['#/settings/connectors?keeper=sangsu'])
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(vi.mocked(fetchRelayQuery)).not.toHaveBeenCalled()
    expect(vi.mocked(fetchGateConnectorsGql)).not.toHaveBeenCalled()
  })

  it('retains last successful bindings alongside a warning notice when a manual refresh fails', async () => {
    answerConnectors([
      connector('discord', 'Discord', 'CONNECTED', [{ kind: 'CHANNEL', keeperName: 'sangsu' }]),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByRole('group', { name: 'Discord' })).toBeTruthy()
    })

    // Trigger a failed refresh directly via cache refresh path after initial load.
    vi.mocked(fetchRelayQuery).mockResolvedValueOnce(
      err({ kind: 'server', status: 502, code: 'bad_gateway', message: 'upstream timeout', retryable: true }) as never,
    )
    const { loadKeeperChannelBindings } = await import('./keeper-channel-bindings')
    await loadKeeperChannelBindings('manual')

    await waitFor(() => {
      expect(within(card).getByTestId('keeper-messenger-notice').textContent).toContain('upstream timeout')
    })
    // Previously loaded Discord row stays visible instead of vanishing.
    expect(within(card).getByRole('group', { name: 'Discord' })).toBeTruthy()
  })

  it('shows friendly empty guidance and CTA link when Keeper has no messenger connections', async () => {
    answerConnectors([
      connector('discord', 'Discord', 'CONNECTED', [{ kind: 'CHANNEL', keeperName: 'other-keeper' }]),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sol" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByTestId('keeper-messenger-empty')).toBeTruthy()
    })

    // The sentence says it, so no mark beside the heading says it again.
    expect(card.querySelector('.kp-pill')).toBeNull()
    // One way to the page that connects a messenger.
    expect(within(card).getAllByRole('link').map((link) => link.getAttribute('href')))
      .toEqual(['#/settings/connectors?keeper=sol'])
  })

  it('shows honest failure and unreadable connector notices with manual retry', async () => {
    vi.mocked(fetchRelayQuery).mockResolvedValueOnce(
      err({ kind: 'server', status: 503, code: 'unavailable', message: 'gateway down', retryable: true }) as never,
    )

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByTestId('keeper-messenger-notice').textContent)
        .toContain('메신저 연결 조회 실패: gateway down')
    })
    const notice = within(card).getByTestId('keeper-messenger-notice')
    expect(notice.getAttribute('role')).toBeNull()
    const noticeAlert = within(notice).getByRole('alert')
    const retryBtn = within(notice).getByRole('button', { name: '메신저 연결 다시 시도' })
    expect(noticeAlert.textContent).toContain('메신저 연결 조회 실패: gateway down')
    expect(noticeAlert.contains(retryBtn)).toBe(false)
    expect(within(card).getByText('조회 실패').getAttribute('data-tone')).toBe('warn')
    expect(within(card).queryByTestId('keeper-messenger-empty')).toBeNull()

    // Retry yields an unreadable Slack connector alongside a readable Discord binding.
    answerConnectors([
      unreadableConnector('slack', 'Slack', 'bindings: invalid json'),
      connector('discord', 'Discord', 'CONNECTED', [{ kind: 'CHANNEL', keeperName: 'sangsu' }]),
    ])

    fireEvent.click(within(card).getByRole('button', { name: '메신저 연결 다시 시도' }))

    await waitFor(() => {
      expect(within(card).getByRole('group', { name: 'Discord' })).toBeTruthy()
    })
    expect(within(card).getByText('연결됨 1').getAttribute('data-tone')).toBe('ok')
    expect(within(card).getByTestId('keeper-messenger-notice').textContent)
      .toContain('Slack 연결 읽기 실패: bindings: invalid json')
    expect(vi.mocked(fetchRelayQuery)).toHaveBeenCalledTimes(2)
  })

  it('does not claim zero connections when a connector is unreadable', async () => {
    answerConnectors([
      unreadableConnector('slack', 'Slack', 'permission denied'),
    ])

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    const card = view.getByTestId('keeper-messenger-card')

    await waitFor(() => {
      expect(within(card).getByTestId('keeper-messenger-notice').textContent)
        .toContain('Slack 연결 읽기 실패: permission denied')
    })
    expect(within(card).getByText('확인 필요').getAttribute('data-tone')).toBe('warn')
    expect(within(card).queryByTestId('keeper-messenger-empty')).toBeNull()
  })

  it('sends no requests for non-member sessions', async () => {
    authSession.value = makePlayerSession()

    const view = render(html`<${KeeperMessengerCard} keeperName="sangsu" />`)
    expect(view.getByTestId('keeper-messenger-signed-out')).toBeTruthy()
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(vi.mocked(fetchRelayQuery)).not.toHaveBeenCalled()
  })

  it('holds the Slack bot in place of its row on the Keeper page, beside the services the Keeper uses', async () => {
    answerConnectors([
      slackConnector('CONNECTED', [{ keeperName: 'sangsu', phase: 'OPEN', connected: true }]),
    ])

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/config/schema')) {
        return json({
          schema_version: 1,
          instance_id: 'i1',
          generated_at_unix: 1,
          data: {
            target: 'keeper:sangsu',
            keeper: 'sangsu',
            file_exists: true,
            file_sha256: 'sha-1',
            categories: [],
          },
        })
      }
      if (url.includes('/api/v1/keepers/oauth/attached-tools')) {
        return json({
          providers: [{ provider: 'github', provider_label: 'GitHub', attached: true, enabled: true, tools: ['gh_pr'] }],
        })
      }
      if (url.includes('/scheduled-automation')) {
        return json({ status: 'ok', requests: [], request_count: 0 })
      }
      if (url.endsWith('/webhooks')) {
        return json({ keeper: 'sangsu', complete: true, connections: [] })
      }
      return json({})
    }))

    const view = render(
      html`<${RoutedScreen} screen=${KeeperConfigTab} keeperName="sangsu" ownership=${{ kind: 'operator' }} onMutated=${vi.fn()} />`,
    )
    openKeeperSettings('sangsu', 'connections')

    const connections = view.container.querySelector('.kp-grid-2.kp-config-connections')
    expect(connections).not.toBeNull()

    const messengerCard = within(connections as HTMLElement).getByTestId('keeper-messenger-card')
    const oauthCard = within(connections as HTMLElement).getByRole('region', { name: '서비스 로그인' })

    await waitFor(() => {
      expect(within(messengerCard).getByTestId('keeper-slack-bot-card')).toBeTruthy()
      expect(within(oauthCard).getByText('연결됨 1')).toBeTruthy()
    })

    // Exact heading name preserved for focus recovery tests in keeper-config-tab.test.ts.
    expect(within(oauthCard).getByRole('heading', { name: '서비스 로그인' })).toBeTruthy()
    expect(within(oauthCard).getByRole('link', { name: '도구 호출 기록' }).getAttribute('href'))
      .toBe('#/keepers?view=connectors&tools=sangsu')
    expect(within(messengerCard).queryByRole('group', { name: 'Slack' })).toBeNull()
    // The two sides say who calls this Keeper and what it uses, so the cards do not explain it again.
    const inbound = within(connections as HTMLElement).getByRole('region', { name: '이 Keeper를 부르는 곳' })
    const outbound = within(connections as HTMLElement).getByRole('region', { name: '이 Keeper가 쓰는 서비스' })
    expect(inbound.contains(messengerCard) && outbound.contains(oauthCard)).toBe(true)
  })
})
