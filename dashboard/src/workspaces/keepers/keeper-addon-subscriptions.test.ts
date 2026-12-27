// @vitest-environment jsdom

// The roster and the header mark the Add-ons each Keeper has saved subscriptions to, from one read of
// them (`Query.keeperAddonSubscriptions`), named and drawn from the shared Add-on list. A mark states
// what is saved and what the Add-on's declaration states, and nothing of what the Keeper's turn finds.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { fetchRelayQuery } from '../../core/relay-environment'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { readLaneAddons } from '../runtime/addon-address'
import {
  KEEPER_ADDON_SUBSCRIPTIONS_KEY,
  LANE_ADDONS_CACHE_KEY,
  LANE_ADDONS_CACHE_OPTIONS,
  type LaneAddonDeclaration,
  type LaneAddonInstanceRow,
  type LaneAddonsPayload,
} from '../runtime/types'
import {
  groupKeeperAddonSubscriptions,
  loadKeeperAddonSubscriptions,
  useKeeperAddonSubscriptions,
  type KeeperAddonSubscriptions,
} from './keeper-addon-subscriptions'
import {
  KEEPER_CHANNEL_BINDINGS_KEY,
  decodeKeeperChannelBindings,
  type KeeperChannelBindings,
} from './keeper-channel-bindings'
import {
  keeperIdentityConnectionsKey,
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

vi.mock(import('./keeper-roster-read'), async (importOriginal) => ({
  ...(await importOriginal()),
  readKeeperRosterSources: vi.fn(),
}))

vi.mock(import('../runtime/addon-address'), async (importOriginal) => ({
  ...(await importOriginal()),
  readLaneAddons: vi.fn(),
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

type Row = { keeperName: string; installationId: string; runId: string; outputId: string; wake: boolean }

const row = (keeperName: string, installationId: string, runId: string, outputId: string, wake = false): Row =>
  ({ keeperName, installationId, runId, outputId, wake })

/** The rows as `Query.keeperAddonSubscriptions` answers them: one per Keeper, run and output. */
const SAVED: readonly Row[] = [
  row('alpha', 'msx', 'run-a', 'screen'),
  row('alpha', 'msx', 'run-a', 'audio', true),
  // The same Add-on in another run: one mark, and the runs are named.
  row('alpha', 'msx', 'run-b', 'screen'),
  row('alpha', 'browser-main', 'run-a', 'page'),
  row('beta', 'recorder', 'run-a', 'clips', true),
  row('alpha', 'gone', 'run-a', 'events'),
]

const declaration = (overrides: Partial<LaneAddonDeclaration>): LaneAddonDeclaration => ({
  id: 'decl',
  source_path: '/x/lane.toml',
  enabled: true,
  instance_id: null,
  source_revision: 'src',
  desired_revision: 'rev',
  title: 'Add-on',
  ui_category: null,
  application: { kind: 'applied', instance_id: 'inst' },
  ...overrides,
})

/** A worker record of [installationId] as the Add-on list carries it. */
const worker = (
  installationId: string,
  instanceId: string,
  overrides: Partial<LaneAddonInstanceRow> = {},
): LaneAddonInstanceRow => ({
  instance_id: instanceId,
  addon_id: installationId,
  title: installationId,
  revision: 'rev',
  incarnation: instanceId,
  run_id: 'run-a',
  runtime_presence: 'live',
  phase: { kind: 'observing' },
  observation_seq: 1,
  rows_count: 0,
  action_schema: null,
  configuration: { id: installationId, source_path: '/x/lane.toml', revision: 'rev' },
  visibility: { kind: 'shared' },
  ...overrides,
})

interface AddonList {
  readonly declarations: readonly LaneAddonDeclaration[]
  readonly instances: readonly LaneAddonInstanceRow[]
  /** False when the server could not read every declaration of the folder. */
  readonly complete?: boolean
}

/** The Add-on list: MSX and Recorder are switched on, Browser is switched off. `gone` is not in it. */
const LISTED: AddonList = {
  declarations: [
    declaration({ id: 'msx', title: 'MSX', ui_category: 'execution_environment' }),
    declaration({ id: 'browser-main', title: 'Browser', ui_category: 'browser', enabled: false }),
    declaration({ id: 'recorder', title: 'Recorder', ui_category: 'voice_media' }),
  ],
  instances: [],
}

function answerWith(rows: readonly Row[]): void {
  vi.mocked(fetchRelayQuery).mockResolvedValue(ok({ keeperAddonSubscriptions: rows }) as never)
}

/** The roster the service marks read their Keeper names from. */
function listKeepers(names: readonly string[]): void {
  vi.mocked(readKeeperRosterSources).mockReturnValue({
    roster: observedValue({ rows: names.map(keeper) }),
    turns: observedValue(new Map()),
  } as unknown as ReturnType<typeof readKeeperRosterSources>)
}

/** Puts a finished read of [rows] in the cache. */
async function primeSubscriptions(rows: readonly Row[]): Promise<void> {
  await resourceCache.fetch<KeeperAddonSubscriptions>(
    KEEPER_ADDON_SUBSCRIPTIONS_KEY,
    async () => ok(groupKeeperAddonSubscriptions(rows)),
  )
}

/** Puts the Add-on list in the entry every Add-on view shares, as one of them would. null: the server has not read the folder. */
async function primeAddonList(list: AddonList | null): Promise<void> {
  await resourceCache.fetch<LaneAddonsPayload>(
    LANE_ADDONS_CACHE_KEY,
    async () => ok({
      configuration: list === null
        ? null
        : { directory: '/x', complete: list.complete ?? true, issues: [], declarations: list.declarations },
      instances: list === null ? [] : list.instances,
      rows: [],
      coverage: [],
    }),
    LANE_ADDONS_CACHE_OPTIONS,
  )
}

function renderRoster(items: readonly KeeperRosterItem[]) {
  return render(
    html`<${KeeperRoster} roster=${observedValue(items)} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`,
  )
}

/** Each mark as [installation id, what the list states of its declaration, the category its glyph draws]. */
function chipsOf(root: Element | null): readonly (readonly (string | null)[])[] {
  return [...(root?.querySelectorAll('.kp-addon-mark') ?? [])].map((chip) => [
    chip.getAttribute('data-addon'),
    chip.getAttribute('data-declaration'),
    chip.querySelector('.lane-addon-category-glyph')?.getAttribute('data-category-glyph') ?? null,
  ])
}

const titlesOf = (root: Element | null): readonly string[] =>
  [...(root?.querySelectorAll('.kp-addon-mark') ?? [])].map((chip) => chip.getAttribute('title') ?? '')

function renderHeader(name: string) {
  return render(
    html`<${KeeperHeader} keeper=${keeper(name)} activeTab="chat" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
  )
}

describe('Keeper Add-on subscriptions', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    vi.mocked(fetchRelayQuery).mockReset()
    vi.mocked(readKeeperRosterSources).mockReset()
    vi.mocked(readLaneAddons).mockReset()
    listKeepers([])
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
  })

  it('groups the saved rows by Keeper, then by Add-on', () => {
    expect([...groupKeeperAddonSubscriptions(SAVED)]).toEqual([
      ['alpha', [
        {
          installationId: 'msx',
          outputs: [
            { runId: 'run-a', outputId: 'screen', wake: false },
            { runId: 'run-a', outputId: 'audio', wake: true },
            { runId: 'run-b', outputId: 'screen', wake: false },
          ],
        },
        { installationId: 'browser-main', outputs: [{ runId: 'run-a', outputId: 'page', wake: false }] },
        { installationId: 'gone', outputs: [{ runId: 'run-a', outputId: 'events', wake: false }] },
      ]],
      ['beta', [{ installationId: 'recorder', outputs: [{ runId: 'run-a', outputId: 'clips', wake: true }] }]],
    ])
  })

  it('marks the header with the Add-ons the Keeper has saved subscriptions to, named and drawn from the Add-on list', async () => {
    await primeSubscriptions(SAVED)
    await primeAddonList(LISTED)
    const marks = renderHeader('alpha').getByTestId('keeper-addon-chips')
    expect(marks.getAttribute('data-size')).toBe('md')
    expect(chipsOf(marks)).toEqual([
      ['msx', 'enabled', 'execution_environment'],
      ['browser-main', 'disabled', 'browser'],
      // The list does not name it: it is shown by its id, without a category.
      ['gone', 'unknown', 'uncategorized'],
    ])
    const said = [
      // The subscriptions to MSX name two runs, so each output is said with its run, and so is the one whose wake is on.
      'MSX · run-a/screen, run-a/audio, run-b/screen · 깨우기 켜짐: run-a/audio',
      // One run: the outputs alone. The Add-on is switched off, and no wake is on.
      'Browser · page · Add-on 꺼짐',
      // Nothing is said of an Add-on the list does not name.
      'gone · events',
    ]
    expect(titlesOf(marks)).toEqual(said)
    expect(marks.getAttribute('aria-label')).toBe(`저장된 Add-on 구독: ${said.join('; ')}`)
    expect(marks.querySelector('.kp-addons-more')).toBeNull()
  })

  it('takes from the Add-on list what the declaration states, and judges no worker record', async () => {
    await primeSubscriptions(['switched-on', 'switched-off'].map((id) => row('alpha', id, 'run-a', 'out')))
    await primeAddonList({
      declarations: [
        declaration({ id: 'switched-on', title: 'On', instance_id: 'w-1' }),
        declaration({ id: 'switched-off', title: 'Off', enabled: false }),
      ],
      // The Add-on's only worker failed, in another run, and is kept for the operator. Whether the Keeper's
      // turn finds its observations is the server's judgment under the Keeper's authority: a mark says nothing of it.
      instances: [
        worker('switched-on', 'w-1', { run_id: 'run-b', phase: { kind: 'failed', message: 'exit 1' }, visibility: { kind: 'operator' } }),
      ],
    })
    const view = renderHeader('alpha')
    expect(chipsOf(view.container)).toEqual([
      ['switched-on', 'enabled', 'uncategorized'],
      ['switched-off', 'disabled', 'uncategorized'],
    ])
    expect(titlesOf(view.container)).toEqual(['On · out', 'Off · out · Add-on 꺼짐'])
  })

  it('says nothing of an Add-on the list does not name, whatever keeps the list from naming it', async () => {
    const saved = [row('alpha', 'msx', 'run-a', 'screen'), row('alpha', 'browser-main', 'run-a', 'page')]
    const unnamed = [['msx', 'unknown', 'uncategorized'], ['browser-main', 'unknown', 'uncategorized']]
    const bare = ['msx · screen', 'browser-main · page']

    // No view has read the list yet.
    await primeSubscriptions(saved)
    const unread = renderHeader('alpha')
    expect(chipsOf(unread.container)).toEqual(unnamed)
    expect(titlesOf(unread.container)).toEqual(bare)
    unread.unmount()

    // The list answered before the server had read the declaration folder.
    await primeAddonList(null)
    const early = renderHeader('alpha')
    expect(chipsOf(early.container)).toEqual(unnamed)
    expect(titlesOf(early.container)).toEqual(bare)
    early.unmount()

    // The server read part of the folder: what it read is stated, and the rest is not called missing.
    resourceCache.clearAll()
    await primeSubscriptions(saved)
    await primeAddonList({
      complete: false,
      declarations: [declaration({ id: 'browser-main', title: 'Browser', ui_category: 'browser', enabled: false })],
      instances: [],
    })
    const partial = renderHeader('alpha')
    expect(chipsOf(partial.container)).toEqual([['msx', 'unknown', 'uncategorized'], ['browser-main', 'disabled', 'browser']])
    expect(titlesOf(partial.container)).toEqual(['msx · screen', 'Browser · page · Add-on 꺼짐'])
  })

  it('draws one Add-on on a roster row and counts the rest, beside the slots of the channels and the services', async () => {
    const services: readonly IdentityConnection[] = ['atlassian', 'datadog', 'figma', 'github']
      .map((id) => ({ providerId: id, providerLabel: id, state: { kind: 'on' } }))
    listKeepers(['alpha', 'beta', 'gamma'])
    await resourceCache.fetch<KeeperIdentityConnections>(
      keeperIdentityConnectionsKey(['alpha', 'beta', 'gamma'].map(keeper)),
      async () => ok({ byKeeper: new Map([['alpha', services]]) }),
    )
    const bindings = decodeKeeperChannelBindings([{
      connectorId: 'discord',
      displayName: 'Discord',
      connection: 'CONNECTED',
      bindings: { __typename: 'GateConnectorBindingsRead', targets: [{ kind: 'CHANNEL', keeperName: 'alpha' }] },
    }] as never)
    if (!bindings.ok) throw new Error(bindings.error)
    await resourceCache.fetch<KeeperChannelBindings>(KEEPER_CHANNEL_BINDINGS_KEY, async () => ok(bindings.value))
    await primeSubscriptions(SAVED)
    await primeAddonList(LISTED)
    const view = renderRoster([keeper('alpha'), keeper('beta'), keeper('gamma')])
    const strips = (name: string) =>
      [...(view.container.querySelector(`[data-keeper="${name}"] .kp-roster-marks`)?.children ?? [])].map((strip) => strip.className)

    const alpha = view.container.querySelector('[data-keeper="alpha"]')
    expect(strips('alpha')).toEqual(['kp-channels', 'kp-identity', 'kp-addons'])
    expect(chipsOf(alpha).map(([installationId]) => installationId)).toEqual(['msx'])
    const more = alpha?.querySelector('.kp-addons-more')
    expect(more?.textContent?.trim()).toBe('+2')
    // The count names the marks it folds.
    expect(more?.getAttribute('title')?.split('\n').map((line) => line.split(' · ')[0])).toEqual(['Browser', 'gone'])
    // The Add-on mark takes none of the slots: one channel still leaves the services three.
    expect([...(alpha?.querySelectorAll('.kp-identity-mark') ?? [])].map((chip) => chip.getAttribute('data-provider')))
      .toEqual(['atlassian', 'datadog'])
    expect(alpha?.querySelector('.kp-identity-more')?.textContent?.trim()).toBe('+2')

    // A Keeper that only subscribes gets the box for that one strip, and no count.
    expect(strips('beta')).toEqual(['kp-addons'])
    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]')))
      .toEqual([['recorder', 'enabled', 'voice_media']])
    // The wake of every output of the subscription is on, so none is singled out.
    expect(titlesOf(view.container.querySelector('[data-keeper="beta"]'))).toEqual(['Recorder · clips · 깨우기 켜짐'])
    expect(view.container.querySelector('[data-keeper="beta"] .kp-addons-more')).toBeNull()
    expect(view.container.querySelector('[data-keeper="gamma"] .kp-roster-marks')).toBeNull()
    expect(view.container.querySelector('[data-testid="keeper-addons-unread"]')).toBeNull()
  })

  it('reads when the workspace opens, again after a save, and asks for the Add-on list once there is a subscription', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Screen = () => {
      useKeeperAddonSubscriptions(true)
      return html`<${KeeperRoster} roster=${observedValue([keeper('alpha')])} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`
    }
    answerWith([])
    const view = render(html`<${Screen} />`)
    await waitFor(() => expect(asked()).toBe(1))
    // Nobody subscribes: there is no mark to name, so the Add-on list is not asked for.
    expect(readLaneAddons).not.toHaveBeenCalled()

    // The Add-ons tab marks the read stale after it saves. The server announces no save.
    answerWith(SAVED)
    resourceCache.invalidateKey(KEEPER_ADDON_SUBSCRIPTIONS_KEY)
    await waitFor(() => expect(asked()).toBe(2))
    await waitFor(() => expect(readLaneAddons).toHaveBeenCalledTimes(1))
    expect(readLaneAddons).toHaveBeenCalledWith('mount')
    // Until the list answers, the mark is drawn without a category.
    await waitFor(() => expect(chipsOf(view.container)).toEqual([['msx', 'unknown', 'uncategorized']]))
    await primeAddonList(LISTED)
    await waitFor(() => expect(chipsOf(view.container)).toEqual([['msx', 'enabled', 'execution_environment']]))
    // Every observation a worker commits marks the shared list stale. The marks do not follow it: they
    // would ask the server for the list as often as the Add-ons observe.
    resourceCache.invalidateTopic('lane_addon')
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(readLaneAddons).toHaveBeenCalledTimes(1)
  })

  it('keeps the marks through a refresh that fails, says so without asking again, and reads on request', async () => {
    const asked = () => vi.mocked(fetchRelayQuery).mock.calls.length
    const Screen = () => {
      useKeeperAddonSubscriptions(true)
      return html`<${KeeperRoster} roster=${observedValue([keeper('alpha')])} turnsObservation=${null} selectedKeeper=${null} onSelectKeeper=${vi.fn()} onCreatedKeeper=${vi.fn()} />`
    }
    answerWith([row('alpha', 'msx', 'run-a', 'screen')])
    const view = render(html`<${Screen} />`)
    const marks = () => chipsOf(view.container.querySelector('[data-keeper="alpha"]')).map(([installationId]) => installationId)
    const notice = () => view.container.querySelector('[data-testid="keeper-addons-unread"]')
    await waitFor(() => expect(marks()).toEqual(['msx']))
    expect(notice()).toBeNull()

    // The read after a save meets a server that is down. A hook that followed the kept value would ask
    // without end, so past a few answers the server stops answering and the count below fails.
    const down = err({ kind: 'http', status: 502, code: 'bad_gateway', message: 'Bad Gateway', retryable: true })
    vi.mocked(fetchRelayQuery).mockImplementation(
      () => (asked() > 5 ? new Promise<never>(() => {}) : Promise.resolve(down as never)),
    )
    resourceCache.invalidateKey(KEEPER_ADDON_SUBSCRIPTIONS_KEY)
    await waitFor(() => expect(notice()?.textContent).toContain('Bad Gateway'))
    expect(marks()).toEqual(['msx'])
    await new Promise((resolve) => setTimeout(resolve, 30))
    expect(asked()).toBe(2)

    answerWith([row('alpha', 'recorder', 'run-a', 'clips')])
    const again = [...(notice()?.querySelectorAll('button') ?? [])].find((button) => button.getAttribute('data-label') === '다시 불러오기')
    if (!again) throw new Error('the notice offers no manual read')
    fireEvent.click(again)
    await waitFor(() => expect(marks()).toEqual(['recorder']))
    expect(notice()).toBeNull()
    expect(asked()).toBe(3)
  })

  it('says the read failed when there is no earlier read to keep', async () => {
    vi.mocked(fetchRelayQuery).mockResolvedValue(
      err({ kind: 'graphql', status: 200, code: 'graphql_error', message: 'Add-on subscriptions cannot be read', retryable: false }) as never,
    )
    await loadKeeperAddonSubscriptions('mount')
    const view = renderRoster([keeper('alpha')])
    expect(view.getByTestId('keeper-addons-unread').textContent).toContain('Add-on subscriptions cannot be read')
    expect(chipsOf(view.container)).toEqual([])
  })

  it('sends nothing for a session that is not a member', async () => {
    authSession.value = makePlayerSession()
    expect((await loadKeeperAddonSubscriptions('mount')).kind).toBe('absent')
    expect(fetchRelayQuery).not.toHaveBeenCalled()
  })
})
