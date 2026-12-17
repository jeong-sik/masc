// @vitest-environment jsdom

// The roster and the header mark the channel connectors each Keeper is bound through, from one read of
// every connector (`Query.gateConnectors`).

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { extractObserverTopics, observerFrame, resetObserverStateForTests } from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import {
  KEEPER_CHANNEL_BINDINGS_KEY,
  decodeKeeperChannelBindings,
  loadKeeperChannelBindings,
  useKeeperChannelBindings,
  type KeeperChannel,
  type KeeperChannelBindings,
} from './keeper-channel-bindings'
import {
  keeperIdentityConnectionsKey,
  type IdentityConnection,
  type KeeperIdentityConnections,
} from './keeper-identity-connections'
import { KeeperHeader } from './keeper-header'
import { KeeperRoster } from './keeper-roster'
import { readKeeperRosterSources } from './keepers-api'
import type { KeeperRosterItem } from './types'

vi.mock(import('../../core/relay-environment'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchRelayQuery: vi.fn(),
}))

vi.mock(import('./keepers-api'), async (importOriginal) => ({
  ...(await importOriginal()),
  readKeeperRosterSources: vi.fn(),
}))

function keeper(name: string): KeeperRosterItem {
  return {
    name,
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'claude_code_ac22e641.claude-opus',
    sandbox_profile: 'microvm',
    group: 'code',
    context_ratio: 0.4,
    context_tokens: 80_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 3,
    candle_balance_milli: null,
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
  }
}

type TargetRow = { kind: string; keeperName: string }

/** A connector as `Query.gateConnectors` answers it, with bindings the server could read. */
function connector(
  connectorId: string,
  displayName: string,
  connection: string,
  targets: readonly TargetRow[],
  slackApps?: readonly { kind: string; keeperName: string | null; phase: string; connected: boolean }[],
) {
  return {
    connectorId,
    displayName,
    connection,
    bindings: { __typename: 'GateConnectorBindingsRead', targets },
    gateway: slackApps ? { slackApps: { apps: slackApps } } : null,
  }
}

function unreadableConnector(connectorId: string, displayName: string, reason: string) {
  return {
    connectorId,
    displayName,
    connection: 'CONNECTED',
    bindings: { __typename: 'GateConnectorBindingsUnreadable', reason },
  }
}

const channel = (keeperName: string): TargetRow => ({ kind: 'CHANNEL', keeperName })
const server = (keeperName: string): TargetRow => ({ kind: 'SERVER', keeperName })
const directMessages = (keeperName: string): TargetRow => ({ kind: 'DIRECT_MESSAGES', keeperName })

const FLEET = [
  connector('discord', 'Discord', 'CONNECTED', [server('alpha'), channel('alpha'), channel('alpha'), channel('beta')]),
  connector('slack', 'Slack', 'DISCONNECTED', [channel('alpha'), directMessages('alpha')]),
  connector('imessage', 'iMessage', 'OFFLINE', [channel('beta')]),
]

function answerWith(rows: readonly unknown[]): void {
  vi.mocked(fetchRelayQuery).mockResolvedValue(ok({ gateConnectors: rows }) as never)
}

/** The roster the service marks read their Keeper names from. */
function listKeepers(names: readonly string[]): void {
  vi.mocked(readKeeperRosterSources).mockReturnValue({
    roster: observedValue({ rows: names.map(keeper) }),
    turns: observedValue(new Map()),
  } as unknown as ReturnType<typeof readKeeperRosterSources>)
}

/** Puts a finished read of [rows] in the cache. */
async function primeBindings(rows: readonly unknown[]): Promise<void> {
  const bindings = decodeKeeperChannelBindings(rows as never)
  if (!bindings.ok) throw new Error(bindings.error)
  await resourceCache.fetch<KeeperChannelBindings>(KEEPER_CHANNEL_BINDINGS_KEY, async () => ok(bindings.value))
}

function renderRoster(items: readonly KeeperRosterItem[]) {
  return render(
    html`<${KeeperRoster} roster=${observedValue(items)} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
  )
}

function chipsOf(root: Element | null): readonly (readonly [string | null, string | null, string | null])[] {
  return [...(root?.querySelectorAll('.kp-channel-chip') ?? [])].map((chip) => [
    chip.getAttribute('data-connector'),
    chip.getAttribute('data-connection'),
    chip.getAttribute('title'),
  ] as const)
}

describe('Keeper channel bindings', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchRelayQuery).mockReset()
    vi.mocked(readKeeperRosterSources).mockReset()
    listKeepers([])
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
  })

  it('turns the connectors\' bindings around to each Keeper, and refuses a row it cannot read', () => {
    const read = decodeKeeperChannelBindings([
      ...FLEET,
      unreadableConnector('telegram', 'Telegram', 'bindings: not json'),
    ] as never)
    const discord = (channels: number, servers: number): KeeperChannel =>
      ({ connectorId: 'discord', displayName: 'Discord', connection: 'connected', channels, servers, directMessages: 0 })
    expect(read.ok && [...read.value.byKeeper.entries()]).toEqual([
      ['alpha', [
        discord(2, 1),
        { connectorId: 'slack', displayName: 'Slack', connection: 'disconnected', channels: 1, servers: 0, directMessages: 1 },
      ]],
      ['beta', [
        discord(1, 0),
        { connectorId: 'imessage', displayName: 'iMessage', connection: 'offline', channels: 1, servers: 0, directMessages: 0 },
      ]],
    ])
    expect(read.ok && read.value.unread).toEqual([
      { connectorId: 'telegram', displayName: 'Telegram', reason: 'bindings: not json' },
    ])

    // A shorter list would look like a Keeper bound to less, so one unknown row fails the read.
    expect(decodeKeeperChannelBindings([connector('discord', 'Discord', 'PAUSED', [])] as never).ok).toBe(false)
    expect(decodeKeeperChannelBindings([
      connector('discord', 'Discord', 'CONNECTED', [{ kind: 'THREAD', keeperName: 'alpha' }]),
    ] as never).ok).toBe(false)
    expect(decodeKeeperChannelBindings([
      { connectorId: 'discord', displayName: 'Discord', connection: 'CONNECTED', bindings: { __typename: '%other' } },
    ] as never).ok).toBe(false)
  })

  it('marks each roster row with the connectors that lead to its Keeper, and says what leads there', async () => {
    await primeBindings(FLEET)
    const view = renderRoster([keeper('alpha'), keeper('beta'), keeper('gamma')])

    const alpha = view.container.querySelector('[data-keeper="alpha"]')
    expect(chipsOf(alpha)).toEqual([
      ['discord', 'connected', 'Discord · 서버 1곳, 채널 2곳'],
      ['slack', 'disconnected', 'Slack · 채널 1곳, DM 1곳 · 연결 끊김'],
    ])
    expect(alpha?.querySelector('[data-testid="keeper-channel-chips"]')?.getAttribute('aria-label'))
      .toBe('묶인 채널: Discord · 서버 1곳, 채널 2곳; Slack · 채널 1곳, DM 1곳 · 연결 끊김')
    // A connector with a glyph is drawn as its mark, one without as the first letter of its name.
    expect(alpha?.querySelector('[data-connector="discord"] svg path')?.getAttribute('d')).toMatch(/^M/)
    expect(alpha?.querySelector('[data-connector="slack"] svg')).toBeNull()
    expect(alpha?.querySelector('[data-connector="slack"]')?.textContent?.trim()).toBe('S')

    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]'))).toEqual([
      ['discord', 'connected', 'Discord · 채널 1곳'],
      ['imessage', 'offline', 'iMessage · 채널 1곳 · 오프라인'],
    ])
    // A Keeper no connector leads to carries no marks, and no empty box for them.
    expect(chipsOf(view.container.querySelector('[data-keeper="gamma"]'))).toEqual([])
    expect(view.container.querySelector('[data-keeper="gamma"] .kp-roster-marks')).toBeNull()
    expect(view.container.querySelector('[data-testid="keeper-channels-unread"]')).toBeNull()
  })

  it('gives the channel marks their slots first and leaves the rest of the row to the services', async () => {
    const services: readonly IdentityConnection[] = ['atlassian', 'datadog', 'figma', 'github']
      .map((id) => ({ providerId: id, providerLabel: id, state: { kind: 'on' } }))
    listKeepers(['alpha', 'beta'])
    await resourceCache.fetch<KeeperIdentityConnections>(
      keeperIdentityConnectionsKey(['alpha', 'beta']),
      async () => ok({ byKeeper: new Map([['alpha', services], ['beta', services]]) }),
    )
    await primeBindings([FLEET[0], FLEET[1]])
    const view = renderRoster([keeper('alpha'), keeper('beta')])
    const services_of = (name: string) =>
      [...(view.container.querySelectorAll(`[data-keeper="${name}"] .kp-identity-chip`))].map((chip) => chip.getAttribute('data-provider'))
    const folded = (name: string) => view.container.querySelector(`[data-keeper="${name}"] .kp-identity-more`)?.textContent?.trim()

    // The narrow row places the marks as one box, so both strips sit in it, channels first.
    expect([...(view.container.querySelector('[data-keeper="alpha"] .kp-roster-marks')?.children ?? [])].map((strip) => strip.className))
      .toEqual(['kp-channels', 'kp-identity'])
    // alpha is bound through two connectors: two of the four slots are left, one of them for the count.
    expect(chipsOf(view.container.querySelector('[data-keeper="alpha"]'))).toHaveLength(2)
    expect(services_of('alpha')).toEqual(['atlassian'])
    expect(folded('alpha')).toBe('+3')
    // beta is bound through one: three slots are left.
    expect(services_of('beta')).toEqual(['atlassian', 'datadog'])
    expect(folded('beta')).toBe('+2')
  })

  it('marks the header of the open Keeper too', async () => {
    await primeBindings(FLEET)
    const view = render(
      html`<${KeeperHeader} keeper=${keeper('alpha')} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    const marks = view.getByTestId('keeper-channel-chips')
    expect(marks.getAttribute('data-size')).toBe('md')
    expect(chipsOf(marks).map(([connectorId, connection]) => [connectorId, connection])).toEqual([
      ['discord', 'connected'],
      ['slack', 'disconnected'],
    ])
  })

  it('says so on the roster when the read failed, or when one connector\'s bindings could not be read', async () => {
    answerWith([connector('discord', 'Discord', 'PAUSED', [channel('alpha')])])
    await loadKeeperChannelBindings('mount')
    const failed = renderRoster([keeper('alpha')])
    expect(failed.getByTestId('keeper-channels-unread').textContent)
      .toContain('묶인 채널 표시 읽기 실패: discord: unknown GateConnectorConnection PAUSED')
    expect(chipsOf(failed.container)).toEqual([])
    failed.unmount()

    resourceCache.clearAll()
    await primeBindings([FLEET[0], unreadableConnector('slack', 'Slack', 'bindings: not json')])
    const partial = renderRoster([keeper('alpha')])
    // The connectors that were read still mark their Keepers.
    expect(chipsOf(partial.container).map(([connectorId]) => connectorId)).toEqual(['discord'])
    expect(partial.getByTestId('keeper-channels-unread').textContent)
      .toContain('Slack 묶인 채널 읽기 실패: bindings: not json')
  })

  it('reads again when the server announces a connector change', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Marks = () => {
      useKeeperChannelBindings(true)
      return null
    }
    answerWith(FLEET)
    render(html`<${Marks} />`)
    await waitFor(() => expect(asked()).toBe(1))

    // The notice as the server sends it; the observer marks the names it carries stale.
    const announced = observerFrame(
      'message',
      JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'gate_connector', scope: 'workspace' }),
    )
    resourceCache.invalidateTopics(extractObserverTopics(announced))
    await waitFor(() => expect(asked()).toBe(2))

    // `gate_queue` is a Keeper's queue or an approval changing, as the server's dashboard observation
    // files it. Nothing a connector leads to changed, so the server is not asked.
    const queueChanged = observerFrame(
      'message',
      JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'gate_queue', scope: 'workspace' }),
    )
    expect(extractObserverTopics(queueChanged)).toContain('gate_queue')
    resourceCache.invalidateTopics(extractObserverTopics(queueChanged))
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(asked()).toBe(2)
  })

  it('keeps the marks through a refresh that fails, says so without asking again, and reads on request', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const discord = (connection: string) => [
      connector('discord', 'Discord', connection, [channel('alpha')]),
      unreadableConnector('slack', 'Slack', 'bindings: not json'),
    ]
    const Screen = () => {
      useKeeperChannelBindings(true)
      return html`<${KeeperRoster} roster=${observedValue([keeper('alpha')])} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`
    }
    answerWith(discord('CONNECTED'))
    const view = render(html`<${Screen} />`)
    const marks = () => chipsOf(view.container.querySelector('[data-keeper="alpha"]')).map(([connectorId, connection]) => `${connectorId}:${connection}`)
    const notice = () => view.container.querySelector('[data-testid="keeper-channels-unread"]')
    await waitFor(() => expect(marks()).toEqual(['discord:connected']))
    expect(notice()?.textContent).toContain('Slack 묶인 채널 읽기 실패: bindings: not json')

    // The read after a connector change meets a server that is down. A hook that followed the kept value
    // would ask without end, so past a few answers the server stops answering and the count below fails.
    const down = err({ kind: 'http', status: 502, code: 'bad_gateway', message: 'Bad Gateway', retryable: true })
    vi.mocked(fetchRelayQuery).mockImplementation(
      () => (asked() > 5 ? new Promise<never>(() => {}) : Promise.resolve(down as never)),
    )
    resourceCache.invalidateTopics(['gate_connector'])
    await waitFor(() => expect(notice()?.textContent).toContain('묶인 채널 표시 · 마지막 조회 · 갱신 실패: Bad Gateway'))
    // The kept answer still says which connector it could not read; the failure does not replace that.
    expect(notice()?.textContent).toContain('Slack 묶인 채널 읽기 실패: bindings: not json')
    expect(marks()).toEqual(['discord:connected'])
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(asked()).toBe(2)

    answerWith([connector('discord', 'Discord', 'STALE', [channel('alpha')])])
    const again = [...(notice()?.querySelectorAll('button') ?? [])].find((button) => button.getAttribute('data-label') === '다시 읽기')
    if (!again) throw new Error('the notice offers no manual read')
    fireEvent.click(again)
    await waitFor(() => expect(marks()).toEqual(['discord:stale']))
    expect(notice()).toBeNull()
    expect(asked()).toBe(3)
  })

  it('marks Keepers using their own Slack app on the roster and header', async () => {
    await primeBindings([
      connector('slack', 'Slack', 'CONNECTED', [channel('gamma')], [
        { kind: 'SHARED', keeperName: null, phase: 'NOT_CONFIGURED', connected: false },
        { kind: 'KEEPER', keeperName: 'alpha', phase: 'OPEN', connected: true },
        { kind: 'KEEPER', keeperName: 'beta', phase: 'CLOSED', connected: false },
        { kind: 'KEEPER', keeperName: 'gamma', phase: 'ROWS_REMAIN', connected: false },
      ]),
    ])
    const view = renderRoster([keeper('alpha'), keeper('beta'), keeper('gamma')])
    expect(chipsOf(view.container.querySelector('[data-keeper="alpha"]'))).toEqual([
      ['slack', 'connected', 'Slack · 전용 앱'],
    ])
    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]'))).toEqual([
      ['slack', 'unavailable', 'Slack · 전용 앱 · 사용 불가'],
    ])
    // ROWS_REMAIN stays on the shared route and inherits the SHARED app row's offline state,
    // never the connector-wide CONNECTED aggregate driven by alpha's own app.
    expect(chipsOf(view.container.querySelector('[data-keeper="gamma"]'))).toEqual([
      ['slack', 'offline', 'Slack · 채널 1곳 · 오프라인'],
    ])
  })

  it('uses the SHARED app row state for shared-route Keepers on a mixed Slack server', async () => {
    await primeBindings([
      connector('slack', 'Slack', 'CONNECTED', [channel('bob')], [
        { kind: 'SHARED', keeperName: null, phase: 'CLOSED', connected: false },
        { kind: 'KEEPER', keeperName: 'alice', phase: 'OPEN', connected: true },
      ]),
    ])
    const view = renderRoster([keeper('alice'), keeper('bob')])
    expect(chipsOf(view.container.querySelector('[data-keeper="alice"]'))).toEqual([
      ['slack', 'connected', 'Slack · 전용 앱'],
    ])
    expect(chipsOf(view.container.querySelector('[data-keeper="bob"]'))).toEqual([
      ['slack', 'unavailable', 'Slack · 채널 1곳 · 사용 불가'],
    ])
  })

  it('fails closed when a KEEPER Slack app row has no keeperName or SHARED has an invalid phase', () => {
    const missingName = decodeKeeperChannelBindings([
      connector('slack', 'Slack', 'CONNECTED', [], [
        { kind: 'SHARED', keeperName: null, phase: 'NOT_CONFIGURED', connected: false },
        { kind: 'KEEPER', keeperName: '  ', phase: 'OPEN', connected: true },
      ]),
    ] as never)
    expect(missingName.ok).toBe(false)

    const badShared = decodeKeeperChannelBindings([
      connector('slack', 'Slack', 'CONNECTED', [], [
        { kind: 'SHARED', keeperName: null, phase: 'ROWS_REMAIN', connected: false },
      ]),
    ] as never)
    expect(badShared.ok).toBe(false)
  })

  it('sends nothing for a session that is not a member', async () => {
    authSession.value = makePlayerSession()
    expect((await loadKeeperChannelBindings('mount')).kind).toBe('absent')
    expect(fetchRelayQuery).not.toHaveBeenCalled()
  })
})
