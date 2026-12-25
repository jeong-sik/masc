// @vitest-environment jsdom

// The roster and the header mark each Keeper's attached outside services from one fleet read
// (`Query.keeperIdentityConnections`).

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import {
  disconnectKeeperOAuth,
  refreshKeeperIdentityTools,
  setKeeperIdentitySwitch,
} from '../../core/keeper-oauth-flow'
import { extractObserverTopics, observerFrame, resetObserverStateForTests } from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { apiMutate } from '../../core/transport'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import {
  decodeKeeperIdentityConnections,
  keeperIdentityConnectionsKey,
  loadKeeperIdentityConnections,
  readKeeperIdentityConnections,
  useKeeperIdentityConnections,
  useLastIdentityConnections,
  type IdentityConnection,
  type KeeperIdentityConnections,
} from './keeper-identity-connections'
import { KeeperHeader } from './keeper-header'
import { KeeperRoster } from './keeper-roster'
import { readKeeperRosterSources } from './keeper-roster-read'
import type { KeeperRosterItem } from './types'

vi.mock(import('../../core/relay-environment'), async (importOriginal) => ({
  ...(await importOriginal()),
  fetchRelayQuery: vi.fn(),
}))

vi.mock(import('../../core/transport'), async (importOriginal) => ({
  ...(await importOriginal()),
  apiMutate: vi.fn(),
}))

vi.mock(import('./keeper-roster-read'), async (importOriginal) => ({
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

const on = (providerId: string, providerLabel: string): IdentityConnection =>
  ({ providerId, providerLabel, state: { kind: 'on' } })

const ALPHA: readonly IdentityConnection[] = [
  { providerId: 'atlassian', providerLabel: 'Atlassian', state: { kind: 'off' } },
  on('github', 'GitHub'),
  { providerId: 'slack', providerLabel: 'Slack', state: { kind: 'unreadable', detail: 'catalog: not json' } },
]

/** Lists [names] on the roster and puts a finished read about them in the cache. */
async function primeConnections(
  names: readonly string[],
  byKeeper: ReadonlyMap<string, readonly IdentityConnection[]>,
): Promise<void> {
  listKeepers(names)
  await resourceCache.fetch<KeeperIdentityConnections>(
    keeperIdentityConnectionsKey(names),
    async () => ok({ byKeeper }),
  )
}

function renderRoster(items: readonly KeeperRosterItem[]) {
  return render(
    html`<${KeeperRoster} roster=${observedValue(items)} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
  )
}

function chipsOf(root: Element | null): readonly (readonly [string | null, string | null, string | null])[] {
  return [...(root?.querySelectorAll('.kp-identity-mark') ?? [])].map((chip) => [
    chip.getAttribute('data-provider'),
    chip.getAttribute('data-state'),
    chip.getAttribute('title'),
  ] as const)
}

/** The roster the loader reads its Keeper names from. */
function listKeepers(names: readonly string[], observerInstance: string | null = null): void {
  vi.mocked(readKeeperRosterSources).mockReturnValue({
    roster: observedValue({ rows: names.map(keeper), observerInstance }),
    turns: observedValue(new Map()),
  } as unknown as ReturnType<typeof readKeeperRosterSources>)
}

function answerWith(rows: readonly unknown[]): void {
  vi.mocked(fetchRelayQuery).mockResolvedValue(ok({ keeperIdentityConnections: rows }) as never)
}

describe('Keeper identity connections', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchRelayQuery).mockReset()
    vi.mocked(readKeeperRosterSources).mockReset()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
  })

  it('cancels all pending Relay subscriptions for a replaced instance, even after intervening roster changes', async () => {
    const pending: { signal: AbortSignal | undefined; finish: () => void }[] = []
    vi.mocked(fetchRelayQuery).mockImplementation((_query, _vars, opts) => new Promise(resolve => {
      pending.push({ signal: opts?.signal, finish: () => resolve(ok({ keeperIdentityConnections: [] }) as never) })
    }))
    listKeepers(['alpha'], 'first')
    const one = loadKeeperIdentityConnections('mount')
    listKeepers(['alpha', 'beta'], 'first')
    const two = loadKeeperIdentityConnections('mount')
    listKeepers(['alpha'], 'second')
    const three = loadKeeperIdentityConnections('mount')
    expect(pending.map(call => call.signal?.aborted)).toEqual([true, true, false])
    for (const call of pending.reverse()) call.finish()
    await Promise.all([one, two, three])
    expect(readKeeperIdentityConnections().kind).toBe('value')
  })

  it('is loading, not absent, while the roster read is out', () => {
    vi.mocked(readKeeperRosterSources).mockReturnValue({
      roster: { kind: 'loading' },
      turns: { kind: 'loading' },
    } as unknown as ReturnType<typeof readKeeperRosterSources>)
    expect(readKeeperIdentityConnections().kind).toBe('loading')
    vi.mocked(readKeeperRosterSources).mockReturnValue({
      roster: { kind: 'failed', retryable: true, error: { kind: 'server', status: 503, code: null, message: 'down', retryable: true } },
      turns: { kind: 'loading' },
    } as unknown as ReturnType<typeof readKeeperRosterSources>)
    expect(readKeeperIdentityConnections().kind).toBe('absent')
  })

  it('does not reuse connections from a previous observer with identical Keeper names', async () => {
    listKeepers(['alpha'], 'first')
    answerWith([{ keeper: 'alpha', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }] }])
    const first = await loadKeeperIdentityConnections('mount')
    expect(first.kind).toBe('value')
    listKeepers(['alpha'], 'second')
    expect(readKeeperIdentityConnections().kind).not.toBe('value')
    answerWith([{ keeper: 'alpha', connections: [] }])
    const second = await loadKeeperIdentityConnections('mount')
    expect(second.kind === 'value' && second.data.byKeeper.get('alpha')).toEqual([])
    expect(fetchRelayQuery).toHaveBeenCalledTimes(2)
  })

  it('reads on, off and unreadable, and refuses a row it cannot read', () => {
    const read = decodeKeeperIdentityConnections([
      {
        keeper: 'alpha',
        connections: [
          { providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null },
          { providerId: 'gmail', providerLabel: 'Gmail', state: 'OFF', detail: null },
          { providerId: 'figma', providerLabel: 'Figma', state: 'UNREADABLE', detail: 'switch list: not json' },
        ],
      },
      { keeper: 'beta', connections: [] },
    ])
    expect(read.ok && [...read.value.entries()]).toEqual([
      ['alpha', [
        { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } },
        { providerId: 'gmail', providerLabel: 'Gmail', state: { kind: 'off' } },
        { providerId: 'figma', providerLabel: 'Figma', state: { kind: 'unreadable', detail: 'switch list: not json' } },
      ]],
      ['beta', []],
    ])

    const row = (state: string, detail: string | null) =>
      decodeKeeperIdentityConnections([
        { keeper: 'alpha', connections: [{ providerId: 'github', providerLabel: 'GitHub', state, detail }] },
      ] as never)
    expect(row('UNREADABLE', null).ok).toBe(false)
    expect(row('ON', 'a reason nobody asked for').ok).toBe(false)
    expect(row('PAUSED', null).ok).toBe(false)
  })

  it('marks each roster row with its own Keeper\'s services and their state', async () => {
    await primeConnections(['alpha', 'beta', 'gamma'], new Map([['alpha', ALPHA], ['beta', []]]))
    const view = renderRoster([keeper('alpha'), keeper('beta'), keeper('gamma')])

    const alpha = view.container.querySelector('[data-keeper="alpha"]')
    expect(chipsOf(alpha)).toEqual([
      ['atlassian', 'off', 'Atlassian · 비활성화'],
      ['github', 'on', 'GitHub · 연결됨'],
      ['slack', 'unreadable', 'Slack · ⚠ catalog: not json'],
    ])
    // A provider with a glyph is drawn as its mark, one without as the first letter of its label.
    expect(alpha?.querySelector('[data-provider="github"] svg path')?.getAttribute('d')).toMatch(/^M/)
    expect(alpha?.querySelector('[data-provider="slack"] svg')).toBeNull()
    expect(alpha?.querySelector('[data-provider="slack"]')?.textContent?.trim()).toBe('S')
    // A Keeper with no attachment, and one the read does not name, carry no marks.
    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]'))).toEqual([])
    expect(chipsOf(view.container.querySelector('[data-keeper="gamma"]'))).toEqual([])
  })

  it('folds the services that do not fit a row into a count that names them', async () => {
    const six = ['atlassian', 'datadog', 'figma', 'github', 'gmail', 'notion'].map((id) => on(id, id))
    const hidden: readonly IdentityConnection[] = [
      ...six.slice(0, 5),
      { providerId: 'notion', providerLabel: 'notion', state: { kind: 'unreadable', detail: 'switch list: not json' } },
    ]
    await primeConnections(['alpha', 'beta'], new Map([['alpha', six], ['beta', hidden]]))
    const view = renderRoster([keeper('alpha'), keeper('beta')])

    const alpha = view.container.querySelector('[data-keeper="alpha"]')
    expect(chipsOf(alpha).map(([provider]) => provider)).toEqual(['atlassian', 'datadog', 'figma'])
    const more = alpha?.querySelector('.kp-identity-more')
    expect(more?.textContent?.trim()).toBe('+3')
    expect(more?.getAttribute('title')).toBe('github · 연결됨\ngmail · 연결됨\nnotion · 연결됨')
    expect(more?.getAttribute('data-unreadable')).toBe('false')
    // An unreadable service the count hides gives the count the warning tone.
    const betaMore = view.container.querySelector('[data-keeper="beta"] .kp-identity-more')
    expect(betaMore?.getAttribute('data-unreadable')).toBe('true')
  })

  it('marks the header of the open Keeper too', async () => {
    await primeConnections(['alpha'], new Map([['alpha', ALPHA]]))
    const view = render(
      html`<${KeeperHeader} keeper=${keeper('alpha')} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
    )
    expect(chipsOf(view.getByTestId('keeper-identity-chips')).map(([provider, state]) => [provider, state])).toEqual([
      ['atlassian', 'off'],
      ['github', 'on'],
      ['slack', 'unreadable'],
    ])
    const link = view.getByRole('link', { name: /^외부 연결 설정 열기/ })
    expect(link.getAttribute('href')).toBe('#/keepers/alpha/config?section=oauth')
  })

  it('says so on the roster when the read failed', async () => {
    listKeepers(['alpha'])
    answerWith([{ keeper: 'alpha', connections: [{ providerId: 'github', providerLabel: 'GitHub', state: 'PAUSED', detail: null }] }])
    await loadKeeperIdentityConnections('mount')
    const view = renderRoster([keeper('alpha')])

    expect(view.getByTestId('keeper-identity-unread').textContent).toContain('Unknown KeeperIdentityConnectionState: PAUSED')
    expect(chipsOf(view.container)).toEqual([])
  })

  it('asks for the listed Keepers, and again only when they change or on a manual read', async () => {
    answerWith([{ keeper: 'alpha', connections: [] }])
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.map((call) => (call[1] as { keepers: string[] }).keepers)

    listKeepers(['beta', 'alpha'])
    await loadKeeperIdentityConnections('mount')
    // The same Keepers in another order are the same question.
    listKeepers(['alpha', 'beta'])
    await loadKeeperIdentityConnections('mount')
    expect(asked()).toEqual([['beta', 'alpha']])

    listKeepers(['alpha', 'beta', 'gamma'])
    await loadKeeperIdentityConnections('mount')
    expect(asked()).toEqual([['beta', 'alpha'], ['alpha', 'beta', 'gamma']])

    await loadKeeperIdentityConnections('manual')
    expect(asked()).toHaveLength(3)
  })

  it('asks about a roster that changed while the first read was still out', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.map((call) => (call[1] as { keepers: string[] }).keepers)
    const answers: ((rows: readonly unknown[]) => void)[] = []
    vi.mocked(fetchRelayQuery).mockImplementation(() => new Promise((resolve) => {
      answers.push((rows) => resolve(ok({ keeperIdentityConnections: rows }) as never))
    }))

    listKeepers(['alpha'])
    const first = loadKeeperIdentityConnections('mount')
    listKeepers(['alpha', 'beta'])
    const second = loadKeeperIdentityConnections('mount')
    expect(asked()).toEqual([['alpha'], ['alpha', 'beta']])

    const github = { providerId: 'github', providerLabel: 'GitHub', state: 'ON', detail: null }
    answers[0]?.([{ keeper: 'alpha', connections: [] }])
    answers[1]?.([{ keeper: 'alpha', connections: [] }, { keeper: 'beta', connections: [github] }])
    await Promise.all([first, second])
    // The roster lists both now, so the answer about both is the one drawn.
    const view = renderRoster([keeper('alpha'), keeper('beta')])
    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]')).map(([provider]) => provider)).toEqual(['github'])
  })

  it('gives a list on screen the last answer of the same server until a changed roster has one of its own', async () => {
    let answer!: (result: unknown) => void
    vi.mocked(fetchRelayQuery).mockImplementation(() => new Promise((resolve) => { answer = resolve as typeof answer }))
    const rows = (...names: string[]) =>
      ok({ keeperIdentityConnections: names.map((name) => ({ keeper: name, connections: [] })) })
    const List = (_: { turn: number }) => {
      useKeeperIdentityConnections(true)
      const read = useLastIdentityConnections(readKeeperIdentityConnections())
      return html`<p>${read.kind === 'value'
        ? [...read.data.byKeeper.keys(), read.stale && 'stale', read.refreshError?.message].filter(Boolean).join(' ')
        : read.kind}</p>`
    }
    listKeepers(['alpha'], 'first')
    let turn = 0
    const view = render(html`<${List} turn=${turn} />`)
    const drawn = () => view.container.textContent
    // The roster is a stand-in here that announces nothing, so the list is drawn again by hand.
    const listChanged = (names: readonly string[], instance: string) => {
      listKeepers(names, instance)
      turn += 1
      view.rerender(html`<${List} turn=${turn} />`)
    }
    const ends = async (result: unknown, shown: string) => {
      answer(result)
      await waitFor(() => expect(drawn()).toBe(shown))
    }
    expect(drawn()).toBe('loading')
    await ends(rows('alpha'), 'alpha')

    listChanged(['alpha', 'beta'], 'first')
    expect(drawn()).toBe('alpha stale')
    await ends(err({ kind: 'server', status: 503, code: null, message: 'down', retryable: true }), 'alpha stale down')
    void loadKeeperIdentityConnections('manual')
    await ends(rows('alpha', 'beta'), 'alpha beta')

    // The Keepers of the first answer are listed again. That answer is the older one by now.
    listChanged(['alpha'], 'first')
    expect(drawn()).toBe('alpha beta stale')
    await ends(rows('alpha'), 'alpha')

    // A refusal ends what was drawn, and asking again does not bring it back.
    listChanged(['beta'], 'first')
    expect(drawn()).toBe('alpha stale')
    await ends(err({ kind: 'forbidden', status: 403, code: null, message: 'refused', retryable: false }), 'failed')
    void loadKeeperIdentityConnections('manual')
    await waitFor(() => expect(drawn()).toBe('loading'))
    await ends(rows('beta'), 'beta')

    // Another server instance has other Keepers behind its names.
    listChanged(['beta', 'gamma'], 'second')
    expect(drawn()).toBe('loading')
  })

  it('reads again after this session changes a Keeper\'s attachments, wherever the call is made', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Marks = () => {
      useKeeperIdentityConnections(true)
      return null
    }
    listKeepers(['alpha'])
    answerWith([{ keeper: 'alpha', connections: [] }])
    render(html`<${Marks} />`)
    await waitFor(() => expect(asked()).toBe(1))

    // No component of the Config tab is mounted: the call itself marks the read.
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    await setKeeperIdentitySwitch('alpha', 'github', false)
    await waitFor(() => expect(asked()).toBe(2))
    await refreshKeeperIdentityTools('alpha', 'github')
    await waitFor(() => expect(asked()).toBe(3))
    await disconnectKeeperOAuth('alpha', 'github')
    await waitFor(() => expect(asked()).toBe(4))
    const read = resourceCache.peek<KeeperIdentityConnections>(keeperIdentityConnectionsKey(['alpha']))
    await waitFor(() => expect(read?.kind === 'value' && read.stale).toBe(false))

    // A call the server refused changed nothing, so nothing is read again.
    vi.mocked(apiMutate).mockResolvedValue(
      err({ kind: 'http', status: 409, code: 'refused', message: 'refused', retryable: false }) as never,
    )
    await setKeeperIdentitySwitch('alpha', 'github', true)
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(asked()).toBe(4)
  })

  it('reads again when a change lands while the read it outdates is still out', async () => {
    const answers: (() => void)[] = []
    vi.mocked(fetchRelayQuery).mockImplementation(() => new Promise((resolve) => {
      answers.push(() => resolve(ok({ keeperIdentityConnections: [{ keeper: 'alpha', connections: [] }] }) as never))
    }))
    const Marks = () => {
      useKeeperIdentityConnections(true)
      return null
    }
    listKeepers(['alpha'])
    render(html`<${Marks} />`)
    await waitFor(() => expect(answers).toHaveLength(1))
    answers[0]?.()
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    await setKeeperIdentitySwitch('alpha', 'github', false)
    await waitFor(() => expect(answers).toHaveLength(2))
    // A second change while the second read is out: its answer is already outdated when it lands.
    await setKeeperIdentitySwitch('alpha', 'github', true)
    answers[1]?.()
    await waitFor(() => expect(answers).toHaveLength(3))
    answers[2]?.()
    await waitFor(() => {
      const read = resourceCache.peek<KeeperIdentityConnections>(keeperIdentityConnectionsKey(['alpha']))
      expect(read?.kind === 'value' && !read.stale).toBe(true)
    })
    expect(answers).toHaveLength(3)
  })

  it('keeps the marks through a refresh that fails, says so without asking again, and reads on request', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const github = (state: string) => [{ keeper: 'alpha', connections: [{ providerId: 'github', providerLabel: 'GitHub', state, detail: null }] }]
    const Screen = () => {
      useKeeperIdentityConnections(true)
      return html`<${KeeperRoster} roster=${observedValue([keeper('alpha')])} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`
    }
    listKeepers(['alpha'])
    answerWith(github('ON'))
    const view = render(html`<${Screen} />`)
    const marks = () => chipsOf(view.container.querySelector('[data-keeper="alpha"]')).map(([provider, state]) => `${provider}:${state}`)
    const notice = () => view.container.querySelector('[data-testid="keeper-identity-unread"]')
    await waitFor(() => expect(marks()).toEqual(['github:on']))
    expect(notice()).toBeNull()

    // The read after a switch meets a server that is down. A hook that followed the kept value would ask
    // without end, so past a few answers the server stops answering and the count below fails instead.
    const down = err({ kind: 'http', status: 502, code: 'bad_gateway', message: 'Bad Gateway', retryable: true })
    vi.mocked(fetchRelayQuery).mockImplementation(
      () => (asked() > 5 ? new Promise<never>(() => {}) : Promise.resolve(down as never)),
    )
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    await setKeeperIdentitySwitch('alpha', 'github', false)
    await waitFor(() => expect(notice()?.textContent).toContain('연결된 서비스 표시 · 마지막 조회 · 갱신 실패: Bad Gateway'))
    expect(marks()).toEqual(['github:on'])
    // The kept value is stale, and following it would ask the failing server without end.
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(asked()).toBe(2)

    answerWith(github('OFF'))
    const again = [...(notice()?.querySelectorAll('button') ?? [])].find((button) => button.getAttribute('data-label') === '다시 불러오기')
    if (!again) throw new Error('the notice offers no manual read')
    fireEvent.click(again)
    await waitFor(() => expect(marks()).toEqual(['github:off']))
    expect(notice()).toBeNull()
    expect(asked()).toBe(3)
  })

  it('reads again after a change when the last read failed with nothing to keep', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Marks = () => {
      useKeeperIdentityConnections(true)
      return null
    }
    listKeepers(['alpha'])
    vi.mocked(fetchRelayQuery).mockResolvedValue(
      err({ kind: 'http', status: 502, code: 'bad_gateway', message: 'Bad Gateway', retryable: true }) as never,
    )
    render(html`<${Marks} />`)
    const read = () => resourceCache.peek<KeeperIdentityConnections>(keeperIdentityConnectionsKey(['alpha']))
    await waitFor(() => expect(read()?.kind).toBe('failed'))
    expect(asked()).toBe(1)

    answerWith([{ keeper: 'alpha', connections: [] }])
    vi.mocked(apiMutate).mockResolvedValue(ok({}) as never)
    await setKeeperIdentitySwitch('alpha', 'github', false)
    await waitFor(() => expect(read()?.kind).toBe('value'))
    expect(asked()).toBe(2)
  })

  it('reads again when the server announces an OAuth attempt of a Keeper', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Marks = () => {
      useKeeperIdentityConnections(true)
      return null
    }
    listKeepers(['alpha'])
    answerWith([{ keeper: 'alpha', connections: [] }])
    render(html`<${Marks} />`)
    await waitFor(() => expect(asked()).toBe(1))

    // The frame as the server sends it; the observer marks the topics it names stale.
    const announced = observerFrame(
      'message',
      JSON.stringify({ type: 'workspace_dataset_changed', dataset: 'keeper_oauth_attempts', keeper: 'alpha', ts_unix: 1 }),
    )
    resourceCache.invalidateTopics(extractObserverTopics(announced))
    await waitFor(() => expect(asked()).toBe(2))
  })

  it('sends nothing for a session that is not a member, or before the roster is read', async () => {
    listKeepers([])
    expect((await loadKeeperIdentityConnections('mount')).kind).toBe('absent')
    listKeepers(['alpha'])
    authSession.value = makePlayerSession()
    expect((await loadKeeperIdentityConnections('mount')).kind).toBe('absent')
    expect(fetchRelayQuery).not.toHaveBeenCalled()
  })
})
