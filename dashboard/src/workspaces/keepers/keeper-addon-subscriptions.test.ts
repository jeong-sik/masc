// @vitest-environment jsdom

// The roster and the header mark the Add-ons each Keeper subscribes to, from one read of the saved
// subscriptions (`Query.keeperAddonSubscriptions`), named and drawn from the shared Add-on list.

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
  // The same Add-on in a run its worker does not run in.
  row('alpha', 'msx', 'run-b', 'screen'),
  row('alpha', 'browser-main', 'run-a', 'page'),
  row('beta', 'recorder', 'run-a', 'clips'),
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
}

/**
 * The Add-on list: MSX observes in `run-a`, Browser is switched off, Recorder is switched on and no
 * worker holds it. `gone` is not in it.
 */
const LISTED: AddonList = {
  declarations: [
    declaration({ id: 'msx', title: 'MSX', ui_category: 'execution_environment', instance_id: 'msx-1' }),
    declaration({ id: 'browser-main', title: 'Browser', ui_category: 'browser', enabled: false }),
    declaration({ id: 'recorder', title: 'Recorder', ui_category: 'voice_media' }),
  ],
  instances: [worker('msx', 'msx-1')],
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

/** Puts the Add-on list in the entry every Add-on view shares, as one of them would. */
async function primeAddonList({ declarations, instances }: AddonList): Promise<void> {
  await resourceCache.fetch<LaneAddonsPayload>(
    LANE_ADDONS_CACHE_KEY,
    async () => ok({
      configuration: { directory: '/x', complete: true, issues: [], declarations },
      instances,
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

/** Each mark as [installation id, run, state, the category its glyph draws]. */
function chipsOf(root: Element | null): readonly (readonly (string | null)[])[] {
  return [...(root?.querySelectorAll('.kp-addon-chip') ?? [])].map((chip) => [
    chip.getAttribute('data-addon'),
    chip.getAttribute('data-run'),
    chip.getAttribute('data-state'),
    chip.querySelector('.lane-addon-category-glyph')?.getAttribute('data-category-glyph') ?? null,
  ])
}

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

  it('groups the saved rows by Keeper, then by Add-on and run', () => {
    expect([...groupKeeperAddonSubscriptions(SAVED)]).toEqual([
      ['alpha', [
        { installationId: 'msx', runId: 'run-a', outputs: ['screen', 'audio'], wakes: true },
        { installationId: 'msx', runId: 'run-b', outputs: ['screen'], wakes: false },
        { installationId: 'browser-main', runId: 'run-a', outputs: ['page'], wakes: false },
        { installationId: 'gone', runId: 'run-a', outputs: ['events'], wakes: false },
      ]],
      ['beta', [{ installationId: 'recorder', runId: 'run-a', outputs: ['clips'], wakes: false }]],
    ])
  })

  it('marks the header with the Add-ons the Keeper subscribes to, named and drawn from the Add-on list', async () => {
    await primeSubscriptions(SAVED)
    await primeAddonList(LISTED)
    const marks = renderHeader('alpha').getByTestId('keeper-addon-chips')
    expect(marks.getAttribute('data-size')).toBe('md')
    expect(chipsOf(marks)).toEqual([
      ['msx', 'run-a', 'on', 'execution_environment'],
      ['msx', 'run-b', 'other_run', 'execution_environment'],
      ['browser-main', 'run-a', 'off', 'browser'],
      // The list does not hold it: nothing is said of its state, and it is named by its id.
      ['gone', 'run-a', 'unknown', 'uncategorized'],
    ])
    // A mark names the Add-on and the outputs read there, and says when a new observation wakes the Keeper.
    const [waking, quiet, , unlisted] = [...marks.querySelectorAll('.kp-addon-chip')].map((chip) => chip.getAttribute('title') ?? '')
    expect(waking).toContain('MSX')
    expect(waking).toContain('screen, audio')
    expect(waking).toContain('깨움')
    expect(quiet).not.toContain('깨움')
    expect(unlisted).toContain('gone')
    for (const said of ['MSX', 'Browser', 'gone', 'screen, audio', 'page', 'events']) {
      expect(marks.getAttribute('aria-label')).toContain(said)
    }
    expect(marks.querySelector('.kp-addons-more')).toBeNull()
  })

  it('draws a subscription as read only when the server would find its worker for that Keeper', async () => {
    // One Add-on per way the server finds no producer, or one it serves nothing new from.
    const cases: readonly (readonly [string, Partial<LaneAddonDeclaration>, readonly LaneAddonInstanceRow[]])[] = [
      ['observing', { instance_id: 'observing-1' }, [worker('observing', 'observing-1')]],
      ['attached', { instance_id: 'attached-1' }, [worker('attached', 'attached-1', { phase: { kind: 'attached' } })]],
      ['failed', { instance_id: 'failed-1' }, [worker('failed', 'failed-1', { phase: { kind: 'failed', message: 'exit 1' } })]],
      ['two-workers', {}, [worker('two-workers', 'two-1'), worker('two-workers', 'two-2')]],
      ['for-beta', { instance_id: 'for-beta-1' }, [worker('for-beta', 'for-beta-1', { visibility: { kind: 'keeper', keeper: 'beta' } })]],
      ['for-operator', { instance_id: 'op-1' }, [worker('for-operator', 'op-1', { visibility: { kind: 'operator' } })]],
      ['elsewhere', { instance_id: 'elsewhere-1' }, [worker('elsewhere', 'elsewhere-1', { run_id: 'run-b' })]],
      ['detaching', { instance_id: 'detaching-1' }, [worker('detaching', 'detaching-1', { phase: { kind: 'detaching' } })]],
      ['stopped', {}, [worker('stopped', 'stopped-1', { phase: { kind: 'detached' }, runtime_presence: 'retained' })]],
      ['switched-off', { enabled: false }, []],
      // The declaration names a running worker whose record this session is not shown.
      ['out-of-sight', { instance_id: 'hidden-1' }, []],
      ['unreadable-visibility', { instance_id: 'odd-1' }, [worker('unreadable-visibility', 'odd-1', { visibility: { kind: 'tenant' } })]],
    ]
    await primeAddonList({
      declarations: cases.map(([id, overrides]) => declaration({ id, title: id, ...overrides })),
      instances: cases.flatMap(([, , instances]) => instances),
    })
    // The state of each of [ids] as the header of [name] draws it. The header has fewer slots than there are cases.
    const statesFor = async (name: string, ids: readonly string[]): Promise<Record<string, string | null>> => {
      resourceCache.invalidateKey(KEEPER_ADDON_SUBSCRIPTIONS_KEY)
      await primeSubscriptions(ids.map((id) => row(name, id, 'run-a', 'out')))
      const view = renderHeader(name)
      const drawn = chipsOf(view.container)
      view.unmount()
      return Object.fromEntries(drawn.map(([id, , state]) => [id, state]))
    }

    expect(await statesFor('alpha', ['observing', 'attached', 'failed', 'two-workers'])).toEqual({
      observing: 'on',
      attached: 'on',
      failed: 'failed',
      'two-workers': 'ambiguous',
    })
    expect(await statesFor('alpha', ['for-beta', 'for-operator', 'elsewhere', 'detaching'])).toEqual({
      'for-beta': 'keeper_cannot_read',
      'for-operator': 'keeper_cannot_read',
      elsewhere: 'other_run',
      detaching: 'detached',
    })
    expect(await statesFor('alpha', ['stopped', 'switched-off', 'out-of-sight', 'unreadable-visibility'])).toEqual({
      stopped: 'detached',
      'switched-off': 'off',
      'out-of-sight': 'unknown',
      'unreadable-visibility': 'unknown',
    })
    // The Keeper the worker is kept for reads it.
    expect(await statesFor('beta', ['for-beta', 'for-operator'])).toEqual({ 'for-beta': 'on', 'for-operator': 'keeper_cannot_read' })
  })

  it('draws one Add-on on a roster row and counts the rest, beside the slots of the channels and the services', async () => {
    const services: readonly IdentityConnection[] = ['atlassian', 'datadog', 'figma', 'github']
      .map((id) => ({ providerId: id, providerLabel: id, state: { kind: 'on' } }))
    listKeepers(['alpha', 'beta', 'gamma'])
    await resourceCache.fetch<KeeperIdentityConnections>(
      keeperIdentityConnectionsKey(['alpha', 'beta', 'gamma']),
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
    expect(more?.textContent?.trim()).toBe('+3')
    // The count names the marks it folds: the other run of MSX, Browser and `gone`.
    expect(more?.getAttribute('title')?.split('\n').map((line) => line.split(' · ')[0])).toEqual(['MSX', 'Browser', 'gone'])
    // The Add-on mark takes none of the slots: one channel still leaves the services three.
    expect([...(alpha?.querySelectorAll('.kp-identity-chip') ?? [])].map((chip) => chip.getAttribute('data-provider')))
      .toEqual(['atlassian', 'datadog'])
    expect(alpha?.querySelector('.kp-identity-more')?.textContent?.trim()).toBe('+2')

    // A Keeper that only subscribes gets the box for that one strip, and no count.
    expect(strips('beta')).toEqual(['kp-addons'])
    expect(chipsOf(view.container.querySelector('[data-keeper="beta"]')))
      .toEqual([['recorder', 'run-a', 'detached', 'voice_media']])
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
    // Until the list answers, nothing is said of the mark's state and it is drawn without a category.
    await waitFor(() => expect(chipsOf(view.container)).toEqual([['msx', 'run-a', 'unknown', 'uncategorized']]))
    await primeAddonList(LISTED)
    await waitFor(() => expect(chipsOf(view.container)).toEqual([['msx', 'run-a', 'on', 'execution_environment']]))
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
    const again = [...(notice()?.querySelectorAll('button') ?? [])].find((button) => button.getAttribute('data-label') === '다시 읽기')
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
