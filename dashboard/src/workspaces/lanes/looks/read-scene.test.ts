import { describe, expect, it } from 'vitest'
import { askTarget } from '../../../api/keeper-ask-target'
import type { OpenKeeperAsk } from '../../../api/keeper-asks-read'
import { keeperRosterRows } from '../../../test-support/keeper-rows'
import type { KeeperRosterItem, KeeperWaitingSummary } from '../../keepers/types'
import type { PatchbayCable, PatchbayGroup, PatchbayPatch, PatchbaySnapshot } from '../../../patchbay/patchbay-model'
import { undeliveredText } from '../../../lib/patchbay-delivery'
import { silentText } from './look-card-words'
import { ALL_VISIBLE } from './look-filters'
import { arrivals } from '../../../flow-views/kit/arrivals'
import type { TaskItem } from '../../work/types'
import { readScene, type SceneInput } from './read-scene'
import { reachOf } from '../../../flow-views/btop/reach'
import { reachesOf } from '../../../flow-views/cult/people'
import { broughtBy } from '../../../flow-views/machine/board'
import { reachedBy } from '../../../flow-views/machine/display'
import { DAY_SLOTS, HALF_HOUR_SEC, isGone, turnSeconds, type FlowScene, type SceneFlow, type SceneKeeper } from '../../../flow-views/scene'

const THIS_HALF_HOUR = 1_800_000_000
const NOW_SEC = THIS_HALF_HOUR + 600
const LAST = DAY_SLOTS - 1

function keeper(name: string, over: Partial<KeeperRosterItem> = {}, row: Record<string, unknown> = {}): KeeperRosterItem {
  const [item] = keeperRosterRows([{ name, health: 'healthy', status: 'idle', phase: 'idle', keepalive_running: true, ...row }])
  if (item === undefined) throw new Error('no roster row')
  return { ...item, ...over }
}

function waiting(count: number, holding: number, over: Partial<KeeperWaitingSummary> = {}): KeeperWaitingSummary {
  return {
    state: 'waiting', count, state_holding_count: holding, primary_reason: null, due_at: null, heads: [],
    diagnostics: { read_error: 0, observation_unavailable: 0, runtime_quota_spent: 0 }, ...over,
  }
}

function runningTurn(tool: string | null): NonNullable<KeeperRosterItem['active_turn']> {
  return {
    lane: 'autonomous',
    started_at_unix: NOW_SEC - 90,
    preview: {
      status_text: '', activity: tool === null ? 'streaming' : 'tool', preparation: null, work_context: null,
      open_activities: tool === null ? [] : [{
        kind: 'tool', tool_use_id: null, name: tool, stage: 'executing', started_at_unix: NOW_SEC - 5,
        since_unix: NOW_SEC - 5, cohort: null, reach: null,
      }],
      text_tail: '  the last\nwords ', last_tool: null, last_failure: null, runtime_id: null,
      updated_at_unix: NOW_SEC, revision: 1,
    },
  }
}

let cableCount = 0
function cable(from: string, to: string, over: Partial<PatchbayCable> = {}): PatchbayCable {
  cableCount += 1
  return {
    id: `c${cableCount}`, fromJack: from, toJack: to, wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null,
    lastFiredAt: null, waiting: { rowCount: 0, oldestAt: null }, recentDeliveries: [], ...over,
  }
}

/** A cable that delivered `count` times in the half hour that runs now. */
const busy = (count: number, over: Partial<PatchbayCable> = {}) =>
  cable('domain:tasks.out.task_done', 'keeper:ember.in.inbox', {
    recentDeliveries: [{ startsAt: THIS_HALF_HOUR, deliveredCount: count }], ...over,
  })

function patch(id: string, cables: readonly PatchbayCable[], over: Partial<PatchbayPatch> = {}): PatchbayPatch {
  return {
    id, name: `Flow ${id}`, description: '', enabled: true, operatorAuthority: false, toml: '', utilities: [], walks: [],
    cables, ...over,
  }
}

function group(id: string, name: string): PatchbayGroup {
  return {
    id, name, description: '', instructions: '', goals: [], requiredIdentities: [], members: [], outJacks: [], checks: [],
    checkRuns: null,
  }
}

function patches(list: readonly PatchbayPatch[], over: Partial<PatchbaySnapshot> = {}): PatchbaySnapshot {
  return {
    groups: [], refusedGroups: [], unresolvedKeepers: [], patches: list, refusedPatches: [], shutGuestPaths: [],
    templates: [], refusedTemplates: [], availableTools: [], availableAddons: [], outJacks: [],
    goalThroughput: { linkedGoalIds: [] }, passageReadError: null, passageUnreadQueues: [], passageOldestAt: null,
    passageUnreadableLines: 0, ...over,
  }
}

function read(over: Partial<SceneInput>, before: FlowScene | null = null): FlowScene {
  return readScene({
    keepers: [], turns: 'live', tasks: [], patches: null, asks: null, diskPct: null, tints: new Map(), laying: [],
    reader: 'u-1', nowSec: NOW_SEC, keepersUntil: null, turnsUntil: null, flowsUntil: null, flowAgesHold: true, askAgesHold: true, ...over,
  }, before)
}

function onlyKeeper(over: Partial<SceneInput>): SceneKeeper {
  const [one] = read(over).keepers
  if (one === undefined) throw new Error('no Keeper')
  return one
}

function onlyFlow(over: Partial<SceneInput>): SceneFlow {
  const [one] = read(over).flows ?? []
  if (one === undefined) throw new Error('no flow')
  return one
}

const flowIds = (scene: FlowScene) => scene.flows?.map((flow) => flow.id)

describe('a Keeper', () => {
  it('has turns only up to when the roster was read', () => {
    const recent_turns = { known_since: null, slots: [] }
    const turns = onlyKeeper({ keepers: [keeper('ember', {}, { recent_turns })], keepersUntil: THIS_HALF_HOUR - 60 }).turns
    expect(turns?.slice(-3)).toEqual([0, 0, null])
  })

  it('counts work alone as backlog, and what waits for its time apart', () => {
    const diagnostics = { read_error: 1, observation_unavailable: 1, runtime_quota_spent: 2 }
    const one = onlyKeeper({ keepers: [keeper('ember', { waiting_summary: waiting(12, 9, { diagnostics }) })] })
    expect(one).toMatchObject({ backlog: 5, scheduled: 3 })
  })

  it.each(['schedule_runner_dispatch', 'await_schedule_completion'])('keeps a due schedule in the queue for %s', next_action => {
    const same = '예약 실행 · read_error'
    const example = { source: 'schedule_waiting', what: same, next_action, due_at: null }
    const summary = waiting(6, 5, {
      heads: [example, { ...example, source: 'read_error', next_action: 'repair' }],
      diagnostics: { read_error: 1, observation_unavailable: 0, runtime_quota_spent: 0 },
    })
    const facts = onlyKeeper({ keepers: [keeper('ember', { waiting_summary: summary })] })
    expect(facts).toMatchObject({ backlog: 4, scheduled: 1, queued: [same] })
    // No change to the words, just the scheduled action and the server's counts.
    const reservation = waiting(1, 0, { heads: [{ ...example, next_action: 'wait_until_due' }] })
    expect(onlyKeeper({ keepers: [keeper('ember', { waiting_summary: reservation })] }))
      .toMatchObject({ backlog: 0, scheduled: 1, queued: [] })
  })

  it.each([
    ['a queue that could not be read', { unavailable: true, reason: null }],
    ['a queue nobody read', null],
    ['counts that contradict each other', waiting(4, 4, { diagnostics: null })],
  ] as const)('leaves both unknown for %s', (_, waiting_summary) => {
    expect(onlyKeeper({ keepers: [keeper('ember', { waiting_summary })] })).toMatchObject({ backlog: null, scheduled: null })
  })

  it('says what its turn does, and nothing of it when the turns are not seen', () => {
    const keepers = [keeper('ember', { active_turn: runningTurn('board_post'), waiting_summary: waiting(2, 2) })]
    expect(onlyKeeper({ keepers })).toMatchObject({
      activity: 'turning', turnStartedAt: NOW_SEC - 90, tool: 'board_post', tail: 'the last words', backlog: 2,
    })
    expect(onlyKeeper({ keepers, turns: 'unseen' })).toMatchObject({
      activity: 'unobserved', turnStartedAt: null, doing: null, tool: null, tail: null, backlog: null,
    })
  })

  it('caps a held turn at its own observation and resumes on a live read', () => {
    const keepers = [keeper('ember', { active_turn: runningTurn('board_post') })]
    const held = onlyKeeper({ keepers, turnsUntil: NOW_SEC - 20 })
    const later = NOW_SEC + HALF_HOUR_SEC
    expect(turnSeconds(held, later)).toBe(70)
    expect(turnSeconds(held, NOW_SEC - 30)).toBe(60)
    expect(turnSeconds(onlyKeeper({ keepers }), later)).toBe(90 + HALF_HOUR_SEC)
    expect(turnSeconds(onlyKeeper({ keepers, turns: 'unseen' }), later)).toBeNull()
  })

  it('drops a previous turn and its queue if this row alone becomes unreadable', () => {
    const row = keeper('running-항상실행', { active_turn: runningTurn('board_post'), waiting_summary: waiting(2, 2) })
    const initial = read({ keepers: [row] })
    const missing = read({ keepers: [{ ...row, turn_unread: true }] }, initial)
    expect(missing.keepers[0]).toMatchObject({
      activity: 'unobserved', turnStartedAt: null, doing: null, tail: null, tool: null, backlog: null, queued: [],
    })
    const resumed = read({ keepers: [row] }, missing)
    expect(resumed.keepers[0]).toMatchObject({ activity: 'turning', turnStartedAt: NOW_SEC - 90, backlog: 2 })
  })

  it('puts the turns in their half hours, with a gap before the server counted', () => {
    const slot = (ago: number, ok: number, failed: number) => ({
      starts_at: THIS_HALF_HOUR - ago * HALF_HOUR_SEC, ok, rested: 0, failed,
      scheduled: ok + failed, reacted: 0, chat: 0, own: 0, unknown: 0,
    })
    const recent_turns = { known_since: THIS_HALF_HOUR - 2 * HALF_HOUR_SEC + 60, slots: [slot(0, 2, 1), slot(1, 4, 0)] }
    const turns = onlyKeeper({ keepers: [keeper('ember', {}, { recent_turns })] }).turns
    expect(turns).toHaveLength(DAY_SLOTS)
    expect(turns?.slice(-4)).toEqual([null, 0, 4, 3])
    expect(turns?.slice(0, -3).every((count) => count === null)).toBe(true)
    expect(onlyKeeper({ keepers: [keeper('ember')] }).turns).toBeNull()
  })
})

describe('a flow', () => {
  it('keeps similar ports separate on the same line and follows each emission report', () => {
    const a = 'addon:desk/atlas.out.night_shift', b = 'addon:desk/atlas.out.night-shift'
    const target = 'keeper:ember.in.inbox'
    const before = onlyFlow({ patches: patches([patch('f', [
      cable(a, target, { fromJackProduced: false }),
      cable(b, target, { fromJackProduced: true }),
    ])]) }).lines[0]
    if (!before) throw new Error('no line for the two output ports')
    expect(before.events).toEqual([
      { key: a, title: 'night_shift', produced: false },
      { key: b, title: 'night-shift', produced: true },
    ])
    expect(silentText(before)).toContain('night_shift')
    expect(silentText(before)).not.toContain('night-shift')
    const unreported = onlyFlow({ patches: patches([patch('f', [cable(a, target)])]) })
    expect(unreported.lines[0]?.events[0]?.produced).toBeNull()
    const again = onlyFlow({ patches: patches([patch('f', [
      cable(a, target, { fromJackProduced: true }), cable(a, target), cable(b, target),
    ])], { outJacks: [{ jack: a, produced: false }, { jack: b, produced: true }] }) }).lines[0]
    if (!again) throw new Error('line disappeared on refresh')
    expect(again.id).toBe(before.id)
    expect(again.events.map(event => event.produced)).toEqual([true, true])
    expect(silentText(again)).toBeNull()
  })

  it('joins the cables between the same two modules into one line', () => {
    const flow = onlyFlow({
      patches: patches([patch('f', [
        cable('domain:tasks.out.task_done', 'keeper:ember.in.inbox', {
          lastFiredAt: 50, waiting: { rowCount: 2, oldestAt: 40 }, recentDeliveries: [{ startsAt: THIS_HALF_HOUR, deliveredCount: 3 }],
        }),
        cable('domain:tasks.out.task_created', 'keeper:ember.in.inbox', {
          wake: 'CARRY', lastFiredAt: 70, waiting: { rowCount: 1, oldestAt: 30 },
          recentDeliveries: [{ startsAt: THIS_HALF_HOUR - HALF_HOUR_SEC, deliveredCount: 4 }, { startsAt: THIS_HALF_HOUR, deliveredCount: 1 }],
        }),
        cable('keeper:ash.out.turn_closed', 'keeper:ember.in.inbox', { waiting: { rowCount: 5, oldestAt: 60 } }),
      ])]),
    })
    expect(flow.lines).toHaveLength(2)
    const [tasks] = flow.lines
    expect(tasks?.events).toHaveLength(2)
    expect(tasks).toMatchObject({ delivered: 8, lastAt: 70, waiting: { count: 3, oldestAt: 30 } })
    expect(tasks?.day?.slice(-2)).toEqual([4, 4])
    expect(flow.receivers).toHaveLength(1)
    expect(flow.receivers[0]).toMatchObject({ end: { key: 'keeper:ember' }, waiting: { count: 8, oldestAt: 30 } })
  })

  it('keeps a delivery out of the day once it is older', () => {
    const list = patches([patch('f', [busy(3)])])
    expect(onlyFlow({ patches: list, nowSec: NOW_SEC + LAST * HALF_HOUR_SEC })).toMatchObject({ delivered: 3 })
    expect(onlyFlow({ patches: list, nowSec: NOW_SEC + DAY_SLOTS * HALF_HOUR_SEC })).toMatchObject({ delivered: 0 })
  })

  it('knows no number of a record or a queue the server did not read', () => {
    const unread = onlyFlow({ patches: patches([patch('f', [cable('keeper:ash.out.turn_closed', 'keeper:ember.in.inbox', { waiting: null, recentDeliveries: null })])]) })
    for (const passage of [unread, ...unread.lines, ...unread.receivers]) {
      expect(passage).toMatchObject({ day: null, delivered: null, lastAt: null, waiting: null })
    }
    const partly = onlyFlow({ patches: patches([patch('f', [
      busy(2, { waiting: null }),
      cable('domain:tasks.out.task_done', 'keeper:ash.in.inbox', { waiting: { rowCount: 1, oldestAt: 9 } }),
    ])]) })
    expect(partly).toMatchObject({ delivered: 2, waiting: null })
    expect(partly.receivers.map((receiver) => receiver.waiting)).toEqual([null, { count: 1, oldestAt: 9, takenBy: [] }])
  })

  it('knows who works on what waits, unless the server could not tell', () => {
    const at = (turns: PatchbayCable['turns']) => onlyFlow({ patches: patches([patch('f', [
      busy(2, { waiting: { rowCount: 3, oldestAt: 40 }, turns }),
      busy(1, { waiting: { rowCount: 1, oldestAt: 50 }, turns: [{ keeperName: 'ember', startedAt: 60 }] }),
    ])]) }).waiting
    expect(at([{ keeperName: 'ash', startedAt: 55 }, { keeperName: 'ember', startedAt: 60 }])).toMatchObject({ count: 4, takenBy: ['ash', 'ember'] })
    expect(at(null)).toMatchObject({ count: 4, takenBy: null })
  })

  it('says what was lost until something is delivered again', () => {
    const lost = (over: Partial<PatchbayCable>) => onlyFlow({ patches: patches([patch('f', [busy(2, over), busy(1)])]) }).lost
    const undelivered = [{ reason: 'receiver_refused' as const, lastAt: 90 }]
    expect(lost({ lastFiredAt: 80, undelivered })).toMatchObject({ at: 90, why: undeliveredText('receiver_refused') })
    expect(lost({ lastFiredAt: 95, undelivered })).toBeNull()
    expect(lost({ lastFiredAt: 80, undelivered: [{ reason: 'gate_shut', lastAt: 90 }] })).toBeNull()
  })

  it('is unknown, and not empty, outside the time that was read', () => {
    const slots = [{ startsAt: THIS_HALF_HOUR - 3 * HALF_HOUR_SEC, deliveredCount: 4 }]
    const list = patches([patch('f', [busy(0, { recentDeliveries: slots, lastFiredAt: 50, waiting: { rowCount: 2, oldestAt: 40 } })])], {
      passageOldestAt: THIS_HALF_HOUR - 3 * HALF_HOUR_SEC,
    })
    const stale = { patches: list, flowsUntil: THIS_HALF_HOUR - HALF_HOUR_SEC - 60 }
    const flow = onlyFlow(stale)
    expect(flow.day?.slice(-5)).toEqual([null, 4, 0, null, null])
    expect(flow.delivered).toBe(4)
    // Nothing of the day was read: that is not a day on which nothing arrived.
    const longAgo = { patches: patches([patch('f', [cable('domain:tasks.out.task_done', 'keeper:ember.in.inbox')])]), flowsUntil: NOW_SEC - DAY_SLOTS * HALF_HOUR_SEC * 2 }
    expect(onlyFlow(longAgo)).toMatchObject({ delivered: null })
    // Under a clock that runs on, a row that may be gone by now would seem to wait ever longer.
    expect(onlyFlow({ ...stale, flowAgesHold: false })).toMatchObject({ lastAt: null, waiting: { count: 2, oldestAt: null } })
    expect(flow).toMatchObject({ lastAt: 50, waiting: { count: 2, oldestAt: 40 } })
  })

  it('is the reader\'s own also where the server does not say so', () => {
    const ownerOf = (id: string, mine: boolean) =>
      onlyFlow({ patches: patches([patch('f', [busy(1)], { access: { owner: { id, mine }, editable: mine, deletable: true } })]) })
    expect(ownerOf('u-1', true)).toMatchObject({ owner: 'mine', canChange: true })
    expect(ownerOf('u-1', false)).toMatchObject({ owner: 'mine', canChange: false })
    expect(ownerOf('u-2', false)).toMatchObject({ owner: 'other', canChange: false })
    expect(onlyFlow({ patches: patches([patch('f', [busy(1)])]) }).canChange).toBe(false)
  })

  it('names its ends as the workspace does, with the Keepers that stand there', () => {
    const flow = onlyFlow({
      keepers: [keeper('ember', { group: 'night' }), keeper('ash', { group: 'night' }), keeper('soot')],
      patches: patches([patch('f', [
        cable('addon:run/radio.out.script', 'group:night.in.broadcast'),
        cable('addon:run/other.out.script', 'keeper:gone.in.inbox'),
      ])], {
        groups: [group('night', 'Night watch')],
        availableAddons: [{
          runId: 'run', installationId: 'radio', title: 'Station', outputs: [], actions: [], inPorts: [], outPorts: [], outJacks: [],
        }],
      }),
    })
    expect(flow.lines.map((line) => [line.from.title, line.to.title, line.to.keepers])).toEqual([
      ['Station', 'Night watch', ['ash', 'ember']],
      ['other', 'gone', []],
    ])
  })

  it('stands only the members a line names at a group, and shows the line to nobody else', () => {
    const over: Partial<SceneInput> = {
      keepers: ['ash', 'ember', 'soot'].map(name => keeper(name, { group: 'night' })),
      patches: patches([patch('f', [
        busy(1, { toJack: 'group:night.in.broadcast', members: ['ash'] }),
        busy(1, { fromJack: 'domain:tasks.out.task_created', toJack: 'group:night.in.dispatch_one', members: ['ember', 'former'] }),
      ])], { groups: [group('night', 'Night watch')] }),
    }
    const [reached] = onlyFlow(over).receivers
    expect(reached?.end.keepers).toEqual(['ash', 'ember'])
    const flowsOf = (name: string) => read({ ...over, filters: { ...ALL_VISIBLE, keepers: [name] } }).flows
    expect(flowsOf('ash')?.[0]?.delivered).toBe(1)
    expect(flowsOf('soot')).toEqual([])
  })

  it.each([1, 2])('keeps group traffic at the saved address with %i current members', (count) => {
    const flow = onlyFlow({
      keepers: ['ember', 'ash'].slice(0, count).map(name => keeper(name, { group: 'night' })),
      patches: patches([patch('f', [
        busy(3, { waiting: { rowCount: 1, oldestAt: 100 } }),
        busy(11, { toJack: 'group:night.in.broadcast', waiting: { rowCount: 7, oldestAt: 80 } }),
      ])], { groups: [group('night', 'Night watch')] }),
    })
    expect(flow.delivered).toBe(14)
    expect(flow.receivers.find(r => r.end.kind === 'group')).toMatchObject({
      delivered: 11, waiting: { count: 7 }, end: { title: 'Night watch' },
    })
    const links = reachOf([flow]).get('ember')
    expect(links?.find(r => r.end === 'group:night')).toMatchObject({ count: null, day: null, waiting: null })
    expect(links?.find(r => r.end === 'keeper:ember')).toMatchObject({ count: 3, waiting: { count: 1 } })
    expect(reachesOf(flow).filter(r => r.n !== null).map(r => [r.keeper, r.n])).toEqual([['ember', 3]])
    expect([...broughtBy(flow)]).toEqual([['ember', 3]])
    expect(reachedBy(flow)).toEqual({ keepers: ['ember'], others: [{ title: 'Night watch', gone: false }] })
  })

  it('stands with its rules alone, and under its id without a name', () => {
    expect(onlyFlow({ patches: patches([patch('rules', [], { name: ' ' })]) })).toMatchObject({ name: 'rules', lines: [], delivered: 0 })
  })
})

describe('filtered pictures', () => {
  it('removes just the Goal-specific cables before counting a shared line and never replays old deliveries', () => {
    const shared = busy(6)
    const direct = busy(2, { whenFilter: 'goal:launch', waiting: { rowCount: 1, oldestAt: 30 } })
    const input = { keepers: [keeper('ember')], patches: patches([patch('mixed', [direct, shared])]) }
    const full = read(input)
    const hidden = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'hide', ids: ['launch'] } } }, full)
    expect(hidden.flows?.[0]).toMatchObject({
      delivered: 6, waiting: { count: 0 }, lines: [{ delivered: 6 }], receivers: [{ delivered: 6 }],
    })
    const focused = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'only', ids: ['launch'] } } }, hidden)
    expect(focused.flows?.[0]).toMatchObject({ delivered: 2, waiting: { count: 1 }, tint: full.flows?.[0]?.tint })
    expect(arrivals(focused, hidden)).toEqual([])
    const restored = read(input, focused)
    expect(restored.flows?.[0]?.delivered).toBe(8)
    expect(arrivals(focused, restored)).toEqual([])
    const fresh = read({ ...input, patches: patches([patch('mixed', [direct, busy(7, { id: shared.id })])]) }, restored)
    expect(arrivals(restored, fresh)).toEqual([{ flow: 'mixed', end: 'keeper:ember', count: 1 }])
  })

  it('keeps a shared group and a compound gate until their last Goal is hidden, without widening via a common Keeper', () => {
    const keepers = [keeper('ember', { group: 'team' }), keeper('ash')]
    const snapshot = patches([
      patch('joint', [busy(5)]),
      patch('gate', [busy(4, { toJack: 'keeper:ash.in.inbox', gate: 'all(goal_phase:a=executing,not(goal_phase:b=paused))' })]),
      patch('just-a', [busy(3, { fromJack: 'goal:a.out.executing' })]),
      patch('other', [busy(1, { whenFilter: 'goal:c' })]),
    ], { groups: [{ ...group('team', 'Team'), goals: ['a', 'b'] }] })
    const hide = (...ids: string[]) => read({ keepers, patches: snapshot, filters: { ...ALL_VISIBLE, goals: { mode: 'hide', ids } } })
    expect(flowIds(hide('a'))).toEqual(['joint', 'gate', 'other'])
    expect(flowIds(hide('a', 'b'))).toEqual(['other'])
  })

  it('follows group goals on cables and switch outputs without inheriting a receiver’s goals', () => {
    const keepers = [keeper('ash'), keeper('ember', { group: 'leads' })]
    const lines = [
      patch('measure', [busy(2, { fromJack: 'domain:goals.out.measured', whenFilter: 'group_goals:squad' })]),
      patch('branch', [busy(3, { fromJack: 'utility:split.out.branch:draft' })],
        { utilities: [{ id: 'split', kind: 'SWITCH', gate: null, branches: ['draft=group_goals:squad'] }] }),
    ]
    const show = (goals: string[] | null, id: string) => flowIds(read({
      keepers, patches: patches(lines, {
        groups: [
          ...(goals === null ? [] : [{ ...group('squad', 'Squad'), goals }]),
          { ...group('leads', 'Leads'), goals: ['b'] },
        ],
        refusedGroups: goals === null ? [{ idOrFile: 'squad', reason: 'invalid_toml', detail: null }] : [],
      }),
      filters: { ...ALL_VISIBLE, goals: { mode: 'only', ids: [id] } },
    }))?.sort()
    expect(show(['a'], 'a')).toEqual(['branch', 'measure'])
    expect(show(['a'], 'b')).toEqual([])
    expect(show(['b'], 'a')).toEqual([])
    expect(show([], 'b')).toEqual([])
    expect(show(null, 'a')).toEqual(['branch', 'measure'])
  })

  it('includes only the matching switch output and keeps the common input and other branches on hide', () => {
    const via = (port: string, count: number) => busy(count, { fromJack: `utility:split.out.branch:${port}` })
    const snapshot = patches([patch('studio', [
      busy(8, { toJack: 'utility:split.in.trigger' }), via('draft', 3), via('other', 5),
    ], { utilities: [{ id: 'split', kind: 'SWITCH', gate: null, branches: ['draft=goal:book', 'other=any'] }] })])
    const show = (mode: 'only' | 'hide') => onlyFlow({ patches: snapshot, filters: { ...ALL_VISIBLE, goals: { mode, ids: ['book'] } } })
    expect(show('only').receivers).toMatchObject([{ delivered: 3, end: { key: 'keeper:ember' } }])
    expect(show('hide').receivers).toMatchObject([
      { delivered: 8, end: { key: 'utility:split' } }, { delivered: 5, end: { key: 'keeper:ember' } },
    ])
  })

  it('follows a Goal through an approval gate to the actual recipient and its delivery history', () => {
    const input = {
      keepers: [keeper('ash'), keeper('ember')],
      patches: patches([patch('review', [
        busy(0, { fromJack: 'goal:a.out.executing', toJack: 'utility:check.in.trigger' }),
        busy(4, { fromJack: 'utility:check.out.fire', waiting: { rowCount: 2, oldestAt: 30 },
          undelivered: [{ reason: 'keeper_absent', lastAt: 10 }] }),
      ], { utilities: [{ id: 'check', kind: 'GATE', gate: 'approval_clear', branches: [] }] })]),
    }
    const shown = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'only', ids: ['a'] } } })
    expect(shown.keepers.map(k => k.name)).toEqual(['ember'])
    expect(shown.flows?.[0]).toMatchObject({ delivered: 4, waiting: { count: 2 }, lost: { at: 10 } })
    expect(shown.flows?.[0]?.receivers.at(-1)?.end.key).toBe('keeper:ember')
    expect(read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'hide', ids: ['a'] } } }, shown).flows).toEqual([])
  })

  it('follows group signals across gates and switches in either file order, without crossing a patch or a specific branch', () => {
    const utilities = [
      { id: 'pass', kind: 'GATE', gate: 'approval_clear', branches: [] },
      { id: 'split', kind: 'SWITCH', gate: null, branches: ['book=goal:b', 'other=any'] },
    ] as const
    const leads = busy(5, { fromJack: 'utility:split.out.branch:other', toJack: 'group:leads.in.broadcast' })
    const receiver = busy(3, { fromJack: 'utility:split.out.branch:book' })
    const toSwitch = busy(0, { fromJack: 'utility:pass.out.fire', toJack: 'utility:split.in.trigger' })
    const back = busy(0, { fromJack: 'utility:split.out.branch:other', toJack: 'utility:pass.in.trigger' })
    const source = busy(0, { fromJack: 'group:squad.out.verdict_approved', toJack: 'utility:pass.in.trigger' })
    const input = {
      keepers: [keeper('ash', { group: 'leads' }), keeper('ember')],
      patches: patches([
        patch('campaign', [leads, receiver, toSwitch, back, source], { utilities }),
        patch('unrelated', [busy(7, { fromJack: 'utility:pass.out.fire' })], { utilities }),
      ], { groups: [{ ...group('squad', 'Squad'), goals: ['a'] }, group('leads', 'Leads')] }),
    }
    const only = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'only', ids: ['a'] } } })
    expect(only.keepers.map(k => k.name)).toEqual(['ash'])
    expect(only.flows).toMatchObject([{ id: 'campaign', delivered: 5 }])
    const hidden = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'hide', ids: ['a'] } } })
    expect(hidden.flows).toMatchObject([{ id: 'unrelated', delivered: 7 }, { id: 'campaign', delivered: 3 }])
    expect(hidden.flows?.[1]?.receivers).toMatchObject([{ end: { key: 'keeper:ember' } }])
  })

  it('keeps a common output when a different Goal or an input without a Goal can still use it', () => {
    const input = (whenFilter: string) => busy(0, { whenFilter, toJack: 'utility:join.in.trigger' })
    const shared = busy(6, { fromJack: 'utility:join.out.fire' })
    const show = (withOpenInput: boolean, mode: 'only' | 'hide', ...ids: string[]) => read({
      patches: patches([patch('joint', [
        input('goal:a'), input('goal:b'), ...(withOpenInput ? [input('any')] : []), shared,
      ], { utilities: [{ id: 'join', kind: 'GATE', gate: 'approval_clear', branches: [] }] })]),
      filters: { ...ALL_VISIBLE, goals: { mode, ids } },
    })
    expect(show(false, 'only', 'a').flows?.[0]?.delivered).toBe(6)
    expect(show(false, 'hide', 'a').flows?.[0]?.delivered).toBe(6)
    expect(show(false, 'hide', 'a', 'b').flows).toEqual([])
    expect(show(true, 'hide', 'a', 'b').flows?.[0]?.delivered).toBe(6)
  })

  it('keeps questions, limits group membership and never reports a filtered peer as absent', () => {
    const keepers = [keeper('ash', { group: 'team', active_turn: runningTurn(null) }), keeper('ember', { group: 'team' }), keeper('other')]
    const filters = { ...ALL_VISIBLE, groups: ['team'], working: true }
    const input: Partial<SceneInput> = {
      keepers, filters, patches: patches([
        patch('team', [busy(2, { toJack: 'group:team.in.broadcast' })]),
        patch('direct', [busy(4, { fromJack: 'keeper:ash.out.turn_closed' })]),
        patch('idle', [busy(5)]),
      ]),
      asks: [{ askId: 'q', keeper: 'other', askedAt: 1, context: null, promptSummary: 'ok?', questionCount: 1,
        questions: [], revision: '', returnsTo: 'KEEPER', viewerCanAnswer: true, pushedToOperator: null }],
    }
    const focused = read(input)
    expect(focused.keepers.map(k => k.name)).toEqual(['ash'])
    expect(focused.groups[0]?.members).toEqual(['ash'])
    expect(flowIds(focused)).toEqual(['direct', 'team'])
    expect(isGone(focused.flows![0]!.receivers[0]!.end)).toBe(false)
    expect(focused.flows?.[1]?.receivers[0]?.end.keepers).toEqual(['ash'])
    expect(focused.asks?.[0]?.id).toBe(askTarget({ keeper: 'other', askId: 'q' }))
    const noTurn = read({ ...input, turns: 'unseen' }, focused)
    expect(noTurn.keepers).toEqual([])
    expect(noTurn.flows).toEqual([])
    expect(noTurn.asks).toBe(focused.asks)
    expect(read({ ...input, patches: null }).flows).toBeNull()
  })

  it('keeps deliveries to a selected empty group in view until the reader asks for running members', () => {
    const input = {
      keepers: [keeper('ash')],
      patches: patches([patch('unclaimed', [busy(2, { toJack: 'group:team.in.broadcast' })])], { groups: [group('team', 'Team')] }),
    }
    const filters = { ...ALL_VISIBLE, groups: ['team'] }
    const empty = read({ ...input, filters })
    expect(empty.keepers).toEqual([])
    expect(empty.flows?.[0]?.receivers[0]).toMatchObject({ delivered: 2, end: { key: 'group:team', keepers: [] } })
    expect(read({ ...input, filters: { ...filters, working: true } }, empty).flows).toEqual([])
  })

  it('can focus an assigned Goal without wiring and leaves unrelated work on the same Keeper when hiding it', () => {
    const task = (id: string, goalId: string | null): TaskItem => ({
      id, title: id, status: 'InProgress', goalId, assignee: 'ash', priority: 1, description: null, verificationId: null,
      createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, unansweredRejection: null, criteria: null,
      flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' },
    })
    const input = {
      keepers: [keeper('ash'), keeper('ember')], patches: patches([patch('other', [busy(3)])]),
      tasks: [task('one', 'g'), task('two', null)],
    }
    const only = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'only', ids: ['g'] } } })
    expect(only.keepers.map(k => k.name)).toEqual(['ash'])
    expect(only.keepers[0]?.task).toContain('one')
    expect(only.flows).toEqual([])
    const hidden = read({ ...input, filters: { ...ALL_VISIBLE, goals: { mode: 'hide', ids: ['g'] } } }, only)
    expect(hidden.keepers[0]?.task).toContain('two')
    expect(flowIds(hidden)).toEqual(['other'])
  })

  it('hides known quiet flows without hiding delivery or wiring trouble, unread counts, rules or switched-off flows', () => {
    const snapshot = patches([
      patch('quiet', [busy(0)]), patch('unread', [busy(0, { recentDeliveries: null })]),
      patch('waiting', [busy(0, { waiting: { rowCount: 1, oldestAt: 1 } })]),
      patch('failed', [busy(0, { undelivered: [{ reason: 'keeper_absent', lastAt: 10 }] })]),
      patch('off', [busy(0)], { enabled: false }),
      patch('missing', [busy(0, { toJack: 'keeper:gone.in.inbox' })]),
      patch('silent', [busy(0, { fromJackProduced: false })]),
      patch('unknown', [busy(0, { undelivered: null })]),
      patch('rules', [], { outsideText: [{ keeper: 'ember', writers: ['guest'], ask: ['writes_outside'] }] }),
    ])
    const scene = read({ keepers: [keeper('ember')], patches: snapshot, filters: { ...ALL_VISIBLE, hideQuiet: true } })
    expect(new Set(flowIds(scene))).toEqual(new Set(['unread', 'waiting', 'failed', 'off', 'missing', 'silent', 'unknown', 'rules']))
  })
})

describe('the scene over time', () => {
  const listed = (counts: Readonly<Record<string, number>>) =>
    patches(Object.entries(counts).map(([id, count]) => patch(id, [busy(count, { id })])))

  it('moves the busier flow immediately and preserves the previous order on a tie', () => {
    const first = read({ patches: listed({ a: 50, b: 100, c: 10 }) })
    expect(flowIds(first)).toEqual(['b', 'a', 'c'])
    const more = read({ patches: listed({ a: 101, b: 100, c: 10 }) }, first)
    expect(flowIds(more)).toEqual(['a', 'b', 'c'])
    const tie = read({ patches: listed({ c: 10, b: 101, a: 101 }) }, more)
    expect(flowIds(tie)).toEqual(['a', 'b', 'c'])
    expect(flowIds(read({ patches: listed({ a: 101, b: 102, c: 300 }) }, tie))).toEqual(['c', 'b', 'a'])
  })

  it('holds a missing observation in place while measured counts cross it', () => {
    const first = read({ patches: listed({ a: 100, b: 50, c: 10 }) })
    const missing = (id: string) => patch(id, [busy(0, { recentDeliveries: null })])
    const next = read({ patches: patches([
      missing('new'), patch('a', [busy(0)]), missing('b'), patch('c', [busy(101)]), patch('d', [busy(1)]),
    ]) }, first)
    expect(next.flows?.map(f => [f.id, f.delivered])).toEqual([
      ['c', 101], ['b', null], ['d', 1], ['a', 0], ['new', null],
    ])
  })

  it('puts a new flow in front of the first that delivered less, and drops one that is gone', () => {
    const first = read({ patches: listed({ a: 100, b: 50, c: 10 }) })
    expect(flowIds(read({ patches: listed({ a: 100, c: 10, d: 55, e: 0 }) }, first))).toEqual(['a', 'd', 'c', 'e'])
  })

  it('keeps the order while the deliveries are not known', () => {
    const first = read({ patches: listed({ a: 1, b: 2 }) })
    const unread = patches(['a', 'b'].map((id) => patch(id, [busy(0, { recentDeliveries: null })])))
    expect(flowIds(read({ patches: unread }, first))).toEqual(['b', 'a'])
  })

  it('keeps the identity of what did not change', () => {
    const input = (ember: number, a: number) => ({
      keepers: [keeper('ember', { waiting_summary: waiting(ember, ember) }), keeper('ash')], patches: listed({ a, b: 1 }),
    })
    const first = read(input(1, 9))
    const same = read({ ...input(1, 9), nowSec: NOW_SEC + 5 }, first)
    expect(same.flows).toBe(first.flows)
    expect(same.keepers).toBe(first.keepers)

    const worked = read(input(2, 9), first)
    expect(worked.flows).toBe(first.flows)
    expect(worked.keepers.map((one, i) => one === first.keepers[i])).toEqual([true, false])

    const delivered = read(input(1, 10), first)
    expect(delivered.flows).not.toBe(first.flows)
    expect(delivered.flows?.map((flow, i) => flow === first.flows?.[i])).toEqual([false, true])
  })

  it('keeps what was not read apart from what is empty', () => {
    expect(read({})).toMatchObject({ flows: null, asks: null, diskPct: null })
    expect(read({ patches: patches([]), asks: [] })).toMatchObject({ flows: [], asks: [] })
  })

  it('gives a picture the disk in whole percent', () => {
    expect(read({ diskPct: 93.03213658062653 }).diskPct).toBe(93)
    expect(read({ diskPct: 0 }).diskPct).toBe(0)
  })

  it('puts the oldest question first', () => {
    const ask = (askId: string, askedAt: number | null): OpenKeeperAsk => ({
      askId, keeper: 'ember', askedAt, context: null, promptSummary: `${askId}?`, questionCount: 2, questions: [],
      revision: '', returnsTo: 'KEEPER', pushedToOperator: null, viewerCanAnswer: false,
    })
    const asks = [ask('undated', null), ask('late', 20), ask('early', 10)]
    const scene = read({ asks })
    const snapshot = read({ asks, askAgesHold: false }, scene)
    const keys = ['early', 'late', 'undated'].map(askId => askTarget({ keeper: 'ember', askId }))
    expect(snapshot.asks?.map(a => [a.id, a.askedAt])).toEqual(keys.map(key => [key, null]))
    expect(scene.asks?.map((one) => one.id)).toEqual(keys)
    const one = ask('same', 10)
    const two = { ...one, keeper: 'ash' }
    const shared = read({ asks: [one, two] })
    expect(new Set(shared.asks?.map(row => row.id))).toEqual(new Set([askTarget(one), askTarget(two)]))
    expect(scene.asks?.[0]).toMatchObject({ text: 'early?', questionCount: 2, canAnswer: false })
  })
})
