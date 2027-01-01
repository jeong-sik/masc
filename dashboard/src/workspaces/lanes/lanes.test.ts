// @vitest-environment happy-dom
import { graphqlOperation } from '../../test-support/graphql-request'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { Component, type ReactNode } from 'react'
import { render, act, fireEvent, waitFor, within } from '@testing-library/react'
import { h } from '../../lib/html'
import { CodeLoadError } from '../../lib/lazy-component'
import { commitLocalUpdate } from 'relay-runtime'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { forgetUnsavedPatch, keepUnsavedPatch, unsavedPatch } from '../../patchbay/patchbay-drafts'
import * as observer from '../../core/observer'
import { resetObserverStateForTests, viewProvenance } from '../../core/observer'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resetUserPrefs, updateUserPrefs } from '../../lib/user-prefs'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { routed } from '../../test-support/routed-screen'
import { keeperPath, patchbayCoursePath, patchbayManualPath, patchbayPath, patchbayPracticePath, patchbayRecipePath, ROUTE } from '../../routes/paths'
import { currentRoute, initAPlusRouter, navigate, resetRouterForTests } from '../../routes/router'
import { decodeWaitingSummary, startReasonLabel } from '../keepers/turn-context'
import type { KeeperRosterItem, KeeperTurnPreparation, TurnActivity } from '../keepers/types'
import { rackOf } from '../runtime/addon-rack'
import type { LaneAddonDeclaration, LaneAddonInstanceRow } from '../runtime/types'
import { inboxGoalsRead } from '../work/inbox-goals'
import type { GoalItem, TaskItem } from '../work/types'
import { buildFlowList, type FlowRow, type FlowStation } from './lanes-flows'
import { buildLanesList, keeperActivity, turnViewOf } from './lanes-model'
import { workspaceEntry } from '../registry'
import { addonAct } from './module-lamps'
import { keeperNowIndex } from './patchbay-keeper-card'
import type {
  PatchbayCable,
  PatchbayGroup,
  PatchbayModuleKind,
  PatchbayPatch,
  PatchbayRackLayout,
  PatchbaySnapshot,
} from '../../patchbay/patchbay-model'
import * as workflowsTabModule from './workflows-tab'
import { LookRoomLoadBoundary, WorkflowsTab } from './workflows-tab'
import {
  WORKFLOWS_GRAPHQL_KEY,
  resetWorkflowsTabReadsForTest,
  workflowsQueryPreparation,
} from './workflows-tab-reads'

const AUTH_METHODS = { google: false, github: false, local_operator: true } as const

function preloadWorkflows() {
  const entry = workspaceEntry({ workspace: 'lanes', subroute: 'workflows' })
  return entry.preloadSubroute?.('workflows', 'navigation')
}

/** A moment the fixtures read time against, in epoch seconds. */
const NOW_SEC = 1_797_000_000

function jsonGoal(id: string, title: string, phase: 'EXECUTING' | 'AWAITING_CONFIRMATION' | 'BLOCKED') {
  return {
    id: btoa(`Goal:${id}`),
    goalId: id,
    criterionRevision: `rev-${id}`,
    title,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: '검증 통과' },
    procedure: '리뷰',
    dueDate: null,
    priority: 1,
    // A blocked Goal says which phase it returns to.
    phase: { kind: phase, resumePhase: phase === 'BLOCKED' ? 'EXECUTING' : null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: {
      __typename: 'GoalVerificationRecord',
      goalId: id,
      completion: { __typename: 'GoalCompletionIdle', idle: true },
    },
  }
}

function planningResponse(planning: unknown): Response {
  return jsonResponse({ data: { planning } })
}

function makeKeeper(name: string, over: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name,
    status: 'active',
    phase: 'ready',
    health: 'ok',
    attention: { state: 'clear' },
    paused: false,
    keepalive_running: true,
    activation_mode: 'always',
    runtime_id: 'rt-1',
    sandbox_profile: null,
    group: null,
    context_ratio: null,
    context_tokens: null,
    context_max: null,
    context_unavailable_reason: null,
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 0,
    candle_balance_milli: 0,
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
    ...over,
  }
}

function makeGoal(id: string, title: string, phase: GoalItem['phase'] = 'Executing'): GoalItem {
  return {
    id,
    title,
    phase,
    resumePhase: null,
    priority: 1,
    measure: null,
    measureText: 'all tests green',
    procedure: 'run suite',
    dueDate: null,
    criterionRevision: 'rev-1',
    criterionVerdict: { kind: 'pending', state: 'pending', detail: null },
    lastReviewNote: null,
    verification: null,
    taskCounts: { kind: 'not_read' },
    linkedTasks: [],
    pendingApprovalCount: null,
    activity: { kind: 'unavailable', detail: null },
    createdAt: null,
    updatedAt: null,
  }
}

function makeTask(id: string, title: string, status: TaskItem['status'], assignee: string | null): TaskItem {
  return {
    id,
    title,
    description: null,
    priority: 2,
    status,
    assignee,
    goalId: null,
    verificationId: null,
    createdAt: null,
    updatedAt: null,
    cancelledBy: null,
    cancelReason: null,
    unansweredRejection: null,
    criteria: null,
    flawRejections: { kind: 'read', rows: [] },
    handoff: { kind: 'absent' },
  }
}

/** A worker record's phase: `attached` runs, `failed` lights the trouble lamp. */
type WorkerPhase = LaneAddonInstanceRow['phase']

function makeRack(entries: Array<{ id: string; run: string; phase?: WorkerPhase }>) {
  const declarations: LaneAddonDeclaration[] = entries.map((e) => ({
    id: e.id,
    source_path: `/cfg/${e.id}.toml`,
    enabled: true,
    instance_id: `w-${e.id}`,
    source_revision: `src-${e.id}`,
    desired_revision: `rev-${e.id}`,
    application: { kind: 'applied', instance_id: `w-${e.id}` },
    title: e.id,
    ui_category: 'analysis',
  }))
  const instances: LaneAddonInstanceRow[] = entries.map((e) => ({
    instance_id: `w-${e.id}`,
    addon_id: e.id,
    title: e.id,
    revision: 'r1',
    incarnation: 'i1',
    run_id: e.run,
    runtime_presence: 'live',
    phase: e.phase ?? { kind: 'attached' },
    observation_seq: 4,
    rows_count: 10,
    action_schema: null,
    configuration: { id: e.id, source_path: `/cfg/${e.id}.toml`, revision: `rev-${e.id}` },
    binding: { sources: [] },
    visibility: { kind: 'shared' },
    package: {
      outputs: { changes: {} },
      exported_tools: [],
      contributions: ['observe'],
      refresh_policy: 'every_hint',
      model_access: 'disabled',
    },
  }))
  return rackOf({ configuration: { directory: '/cfg', complete: true, issues: [], declarations }, instances, rows: [], coverage: [] }, [])
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

/** A running turn, as the turns read hands it over. */
function runningTurn(over: {
  readonly taskId?: string | null
  readonly tail?: string
  readonly preparation?: KeeperTurnPreparation
  readonly activity?: TurnActivity
  /** Why an earlier attempt of this turn failed, or the attempt in view when `activity` is 'failed'. */
  readonly lastFailure?: string
} = {}) {
  return {
    lane: 'autonomous' as const,
    started_at_unix: 100,
    preview: {
      status_text: 'running',
      activity: over.activity ?? 'streaming',
      updated_at_unix: 101,
      preparation: over.preparation ?? null,
      open_activities: [],
      work_context: over.taskId === undefined || over.taskId === null ? null : { task_id: over.taskId, start_reasons: [] },
      text_tail: over.tail ?? '',
      last_tool: null,
      last_failure: over.lastFailure ?? null,
      runtime_id: null,
      revision: 1,
    },
  }
}

/* ── The patchbay as the list reads it ─────────────────────────────── */

type Placed = readonly [string, PatchbayModuleKind]

function stagesOf(stages: readonly (readonly Placed[])[]): PatchbayRackLayout {
  return {
    bays: stages.map((modules, index) => ({
      index,
      bayId: `bay-${index}`,
      title: `단 ${index + 1}`,
      pinned: false,
      modules: modules.map(([address, kind], slotIndex) => ({ address, kind, slotIndex })),
    })),
    cables: [],
  }
}

/** Every module a flow row draws: track by track and stage by stage, then the modules no cable touches. */
function stationsOf(row: FlowRow): readonly FlowStation[] {
  return [...row.tracks.flatMap((track) => track.stages.flatMap((stage) => stage.stations)), ...row.loose]
}

function cableOf(id: string, fromJack: string, toJack: string, over: Partial<PatchbayCable> = {}): PatchbayCable {
  return {
    id,
    fromJack,
    toJack,
    wake: 'NOW',
    whenFilter: 'any',
    excludeActor: false,
    gate: null,
    lastSubjectKey: null,
    lastFiredAt: null,
    ...over,
  }
}

function patchOf(id: string, over: Partial<PatchbayPatch> = {}): PatchbayPatch {
  return {
    id,
    name: `패치 ${id}`,
    description: '',
    enabled: true,
    operatorAuthority: false,
    archetype: null,
    toml: '',
    walks: [],
    utilities: [],
    cables: [],
    ...over,
  }
}

function groupOf(id: string, members: readonly (readonly [string, 'IDLE' | 'BUSY' | 'STOPPED'])[]): PatchbayGroup {
  return {
    id,
    name: id,
    description: '',
    instructions: '',
    goals: [],
    members: members.map(([name, status]) => ({ name, status })),
    requiredIdentities: [],
    outJacks: [],
    checks: [],
    checkRuns: null,
  }
}

function snapshotOf(over: Partial<PatchbaySnapshot>): PatchbaySnapshot {
  return {
    groups: [],
    refusedGroups: [],
    unresolvedKeepers: [],
    patches: [],
    refusedPatches: [],
    shutGuestPaths: [],
    templates: [],
    refusedTemplates: [],
    availableTools: [],
    availableAddons: [],
    outJacks: [],
    goalThroughput: { linkedGoalIds: [] },
    passageReadError: null,
    passageUnreadQueues: [],
    passageOldestAt: null,
    passageUnreadableLines: 0,
    ...over,
  }
}

const TASKS_TO_KEEPER = ['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox'] as const

/** What a Keeper's turns read says is waiting for it. */
function waitingFor(count: number, head: { readonly what: string; readonly next_action: string }) {
  return {
    state: 'waiting' as const,
    count,
    state_holding_count: count,
    primary_reason: head.what,
    due_at: null,
    heads: [{ source: 'inbox', what: head.what, next_action: head.next_action, due_at: null }],
  }
}

describe('buildLanesList: the Keepers that get a card, and the counts above them', () => {
  it('shows no id for what a Keeper calls, as nothing here tells an order from a model', () => {
    const snap = buildLanesList({
      keepers: [
        makeKeeper('shared', { runtime_id: 'main', ownership: { kind: 'operator' }, active_turn: runningTurn({ taskId: null, tail: '' }) }),
        makeKeeper('mine', { runtime_id: 'person_5f2c.sol', ownership: { kind: 'person', ownerAccountId: 'someone' }, active_turn: runningTurn({ taskId: null, tail: '' }) }),
      ],
      tasks: [], goals: [], rack: null,
    })
    const where = (name: string) => snap.keepers.find((keeper) => keeper.name === name)?.whereText
    expect(where('shared')).toBeDefined()
    expect(where('shared')).not.toContain('main')
    expect(where('mine')).toBeDefined()
    expect(where('mine')).not.toContain('person_5f2c')
  })

  it('keeps counts, lamps and the active card in sync when a turn stops being observable', () => {
    const row = makeKeeper('idle', { active_turn: runningTurn({ taskId: null, tail: '작업 끝' }) })
    const facts = { tasks: [], goals: [], rack: null }
    const current = buildLanesList({ ...facts, keepers: [row] })
    expect(current.activityByKeeper.get(row.name)).toBe('turning')
    expect(current.keepers[0]?.statusKind).toBe('running')
    for (const unseen of [
      buildLanesList({ ...facts, keepers: [row], turns: 'unseen' }),
      buildLanesList({ ...facts, keepers: [{ ...row, turn_unread: true }] }),
    ]) {
      expect(unseen.activityByKeeper.get(row.name)).toBe('unobserved')
      expect(unseen.keepers).toEqual([])
      expect(unseen.summary).toMatchObject({ runningKeeperCount: 0, unreadTurnCount: 1 })
    }
    const mixed = buildLanesList({ ...facts, keepers: [row, makeKeeper('running', { turn_unread: true }),
      makeKeeper('paused', { turn_unread: true, paused: true })] })
    expect(mixed.summary).toMatchObject({ runningKeeperCount: 1, unreadTurnCount: 1, keeperCount: 3 })
    expect(mixed.activityByKeeper.get('paused')).toBe('down')
  })

  it('gives a card to a Keeper that runs a turn or holds work, and none to one that only waits', () => {
    const snap = buildLanesList({
      keepers: [
        makeKeeper('holder'),
        makeKeeper('runner', { active_turn: runningTurn({ taskId: 't-now', tail: '첫 줄\n둘째 줄' }) }),
        makeKeeper('idle'),
        makeKeeper('cancelled-only'),
        makeKeeper('queued', { waiting_summary: waitingFor(2, { what: '보드 답글 2건', next_action: 'run_turn' }) }),
        makeKeeper('starter', {
          keepalive_running: false,
          waiting_summary: waitingFor(1, { what: '멈춘 Keeper에게 온 메시지', next_action: 'operator_start_keeper' }),
        }),
        makeKeeper('submitter'),
        makeKeeper('paused-holder', { paused: true }),
      ],
      tasks: [
        makeTask('t-now', '지금 하는 일', 'InProgress', 'runner'),
        makeTask('t-held', '쥐고 있는 일', 'InProgress', 'holder'),
        makeTask('t-gone', '취소된 일', 'Cancelled', 'cancelled-only'),
        makeTask('t-check', '판정 기다리는 일', 'AwaitingVerification', 'submitter'),
        makeTask('t-stuck', '멈춘 채 쥔 일', 'InProgress', 'paused-holder'),
      ],
      goals: [],
      rack: null,
    })
    // A running turn leads, then what an operator must start, what waits for a verdict, queued input and held
    // work. A Keeper with nothing to do or only cancelled Tasks has no card.
    expect(snap.keepers.map((k) => [k.name, k.statusKind, k.statusLabel])).toEqual([
      ['runner', 'running', '실행 중'],
      ['starter', 'needs_start', '기동 필요'],
      ['submitter', 'awaiting_verification', '검증 대기'],
      ['queued', 'queued', '대기 2건'],
      // A paused Keeper keeps its Task InProgress, but nothing works it.
      ['holder', 'working', '작업 진행'],
      ['paused-holder', 'working', '멈춘 채 Task 보유'],
    ])
    const card = (name: string) => snap.keepers.find((k) => k.name === name)!
    expect(card('runner').taskSummaryText).toBe('t-now · 지금 하는 일')
    // The newest words of the turn, on one line: the card clamps them to two lines.
    expect(card('runner').lastWordsText).toBe('첫 줄 둘째 줄')
    expect(card('holder').whatText).toBe('t-held · 쥐고 있는 일')
    expect(card('starter').whatText).toBe('멈춘 Keeper에게 온 메시지')
    expect(card('submitter').whatText).toBe('t-check · 판정 기다리는 일')
    expect(card('queued').whatText).toBe('보드 답글 2건')
    // Every listed Keeper has a lamp, card or not: a flow row draws the quiet ones too.
    expect(snap.activityByKeeper.get('runner')).toBe('turning')
    expect(snap.activityByKeeper.get('idle')).toBe('idle')
    expect(snap.summary.runningKeeperCount).toBe(1)
    expect(snap.summary.keeperCount).toBe(8)
  })

  it('keeps waiting diagnostics visible without counting them as work on the list or rack', () => {
    const failure = { source: 'read_error', what: '작업 목록 읽기 실패', next_action: 'retry' }
    const message = { source: 'event_queue_pending', what: '메시지', next_action: 'run_turn' }
    const limited = { source: 'runtime_quota_spent', what: '모든 후보 한도 소진', next_action: 'assign_a_route_with_open_quota' }
    const routeLimit = decodeWaitingSummary({
      state: 'waiting', waiting_count: 3, state_holding_count: 3,
      sources: { event_queue_pending: 2, runtime_quota_spent: 1 }, waiting_heads: [message, limited],
    })!
    const mixed = decodeWaitingSummary({
      state: 'waiting', waiting_count: 9, state_holding_count: 5,
      sources: { read_error: 2, observation_unavailable: 1, schedule_waiting: 5, event_queue_pending: 1 },
      waiting_heads: [message, failure],
    })!
    const error = decodeWaitingSummary({
      state: 'waiting', waiting_count: 1, state_holding_count: 1,
      sources: { read_error: 1 }, waiting_heads: [failure],
    })!
    const turn = runningTurn({ tail: '작업 중' })
    const active = { ...turn, preview: { ...turn.preview, work_context: { task_id: null, start_reasons: ['scheduled_autonomous_turn'] } } }
    const list = buildLanesList({
      keepers: [
        makeKeeper('mixed', { waiting_summary: mixed }),
        makeKeeper('limited', { waiting_summary: routeLimit }),
        makeKeeper('missing-head', { waiting_summary: { ...mixed, heads: mixed.heads.slice(0, 1) } }),
        makeKeeper('manual', { waiting_summary: {
          ...mixed, heads: [...mixed.heads, { ...message, next_action: 'operator_start_keeper', what: '수동 시작 필요', due_at: null }],
        } }),
        makeKeeper('error', { waiting_summary: error }),
        makeKeeper('running', { active_turn: active, waiting_summary: error }),
        makeKeeper('legacy', { waiting_summary: { ...mixed, diagnostics: undefined } }),
        makeKeeper('unknown', { waiting_summary: { ...mixed, diagnostics: null, heads: [] } }),
        makeKeeper('future', { waiting_summary: { ...waitingFor(1, { what: '나중', next_action: 'wait_until_due' }), state_holding_count: 0 } }),
      ],
      tasks: [], goals: [], rack: null,
    })
    const card = (name: string) => list.keepers.find(k => k.name === name)!
    expect(card('mixed').statusLabel).toContain('조회 오류 2')
    expect(card('mixed').whatText).toBe(failure.what)
    expect(card('limited').statusLabel).toContain('모델 제한 1건')
    expect(card('limited').whatText).toBe(limited.what)
    expect(card('limited').noteText).toBe('대기 2건')
    expect(card('missing-head').whatText).not.toContain(message.what)
    expect(card('manual').statusKind).toBe('needs_start')
    expect(card('manual').whatText).toBe('수동 시작 필요')
    expect(card('manual').noteText).toContain('조회 오류 2')
    for (const part of ['관측 불가 1', '대기 2', '예약 4']) {
      expect(card('mixed').noteText).toContain(part)
      expect(card('mixed').whyText).toContain(part)
    }
    expect(card('error').statusLabel).toContain('조회 오류 1')
    expect(card('error').whatText).toBe(failure.what)
    expect(card('error').noteText).toBeNull()
    expect(card('running').noteText).toContain('조회 오류 1')
    const now = keeperNowIndex(list.keepers, ['running']).get('running')!
    expect(now.whyText).toContain('조회 오류 1')
    expect(now.whyText).toContain(startReasonLabel('scheduled_autonomous_turn'))
    expect(card('legacy').statusLabel).toBe('조회 오류')
    expect(card('legacy').noteText).not.toContain('대기 5')
    expect(card('unknown').statusLabel).toBe('목록 9건')
    expect(card('future')).toBeUndefined()
  })

  it.each(['', '최근 발화'])('keeps queued work beside the current turn on both cards (tail "%s")', tail => {
    const waiting = { ...waitingFor(2, { what: '댓글 검토', next_action: 'run_turn' }), count: 6 }
    const turn = runningTurn({ tail })
    const started = { ...turn, preview: { ...turn.preview, work_context: { task_id: null, start_reasons: ['scheduled_autonomous_turn'] } } }
    const list = buildLanesList({
      keepers: [
        makeKeeper('message', { active_turn: turn, waiting_summary: waiting }),
        makeKeeper('started', { active_turn: started, waiting_summary: waiting }),
      ],
      tasks: [], goals: [], rack: null,
    })
    const rows = keeperNowIndex(list.keepers, ['message', 'started'])
    for (const actor of list.keepers) {
      expect(actor.statusKind).toBe('running')
      expect(actor.lastWordsText).toBe(tail || null)
      for (const count of ['대기 2건', '예약 4건']) {
        expect(actor.noteText).toContain(count)
        expect(rows.get(actor.name)?.whyText).toContain(count)
      }
    }
    expect(rows.get('started')?.whyText).toContain(startReasonLabel('scheduled_autonomous_turn'))
    if (tail) expect(rows.get('message')?.whyText).toContain(tail)
  })

  it('counts the Goals that need a look and names the Add-ons whose lamp says trouble', () => {
    const snap = buildLanesList({
      keepers: [],
      tasks: [],
      goals: [
        makeGoal('g-1', '검증 중', 'Verifying'),
        makeGoal('g-2', '확인 대기', 'Awaiting_confirmation'),
        makeGoal('g-3', '막힘', 'Blocked'),
        makeGoal('g-4', '진행', 'Executing'),
      ],
      rack: makeRack([
        { id: 'docs', run: 'study' },
        { id: 'crawler', run: 'study', phase: { kind: 'failed', message: 'worker exited' } },
      ]),
    })
    expect(snap.summary.attentionGoalCount).toBe(3)
    expect(snap.summary.troubleAddonTitles).toEqual(['crawler'])
    expect(snap.summary.refusedAddonCount).toBe(0)
  })

  it('takes a Keeper\'s fault from the server\'s verdict and the attempt in view, not from its health or past failures', () => {
    const snap = buildLanesList({
      keepers: [
        makeKeeper('runs-health-fails', {
          health: 'failing',
          attention: { state: 'retrying' },
          runtime_blocker_summary: 'auth expired',
          active_turn: runningTurn(),
        }),
        makeKeeper('runs-attempt-fails', { active_turn: runningTurn({ activity: 'failed', lastFailure: 'http 500' }) }),
        makeKeeper('runs-blocked', {
          attention: { state: 'blocked', summary: 'Keeper configuration error' },
          active_turn: runningTurn(),
        }),
        makeKeeper('runs-after-failed-attempt', { active_turn: runningTurn({ lastFailure: 'http 503 on candidate 1' }) }),
        makeKeeper('idle-blocked', {
          attention: { state: 'blocked', summary: 'auth expired' },
          runtime_blocker_summary: 'auth expired',
          health: 'failing',
        }),
      ],
      tasks: [],
      goals: [],
      rack: null,
    })
    const card = (name: string) => snap.keepers.find((k) => k.name === name)!
    // The server says the next attempt clears the fault, so the turn goes on as a retry with no sentence of its
    // own, whatever the health and blocker fields say. A failed attempt inside the turn is a fault.
    expect(card('runs-health-fails').faultState).toBe('retrying')
    expect(card('runs-health-fails').faultText).toBeNull()
    expect(card('runs-health-fails').statusLabel).toBe('실행 중 · 재시도')
    expect(card('runs-health-fails').activity).toBe('turning')
    expect(card('runs-attempt-fails').faultState).toBe('active_fault')
    expect(card('runs-attempt-fails').faultText).toBe('http 500')
    // A blocked Keeper is at fault even while a turn runs, and says what the server says.
    expect(card('runs-blocked').faultState).toBe('active_fault')
    expect(card('runs-blocked').statusLabel).toBe('실행 중 · 오류')
    expect(card('runs-blocked').faultText).toBe('Keeper configuration error')
    // An earlier attempt failed and the one in view streams: the server sees no fault, so neither does the list.
    expect(card('runs-after-failed-attempt').faultState).toBe('none')
    expect(card('runs-after-failed-attempt').faultText).toBeNull()
    expect(card('runs-after-failed-attempt').statusLabel).toBe('실행 중')
    expect(card('idle-blocked').statusKind).toBe('failing')
    expect(card('idle-blocked').faultText).toBe('auth expired')
    expect(snap.activityByKeeper.get('idle-blocked')).toBe('idle')
  })
})

describe('turnViewOf: when the turns behind the Keepers count as read', () => {
  const networkError = { kind: 'network' as const, status: null, code: null, message: 'offline', retryable: true }

  it('keeps a read live while it only waits to be refetched', () => {
    const turns = new Map<string, never>()
    // `stale` alone is routine: an event invalidated the read and nobody refetched it yet.
    expect(turnViewOf(observedValue(turns, 1_000, true))).toBe('live')
    expect(turnViewOf(observedValue(turns, 1_000, false))).toBe('live')
  })

  it('reports preparation stops without attributing the previous attempt failure to the retry', () => {
    const stage = (state: KeeperTurnPreparation['state']) => {
      const active_turn = runningTurn({
        activity: 'preparing', preparation: { state, phase: 'failed', started_at_unix: 102 },
        lastFailure: 'previous provider failed',
      })
      return buildLanesList({
        keepers: [makeKeeper('failed', { active_turn })], tasks: [], goals: [], rack: null,
      }).keepers[0]
    }
    expect(stage('active')).toMatchObject({ faultState: 'none', faultText: null })
    expect(stage('cancelled')).toMatchObject({ faultState: 'active_fault', faultText: null })
    expect(stage('prepared')).toMatchObject({ faultState: 'none', faultText: null })
  })

  it('calls the turns unseen when nothing was read, the read failed, or a refresh failed after it', () => {
    const turns = new Map<string, never>()
    // The turns source is read without keeping the last value, so a failed read is `failed` and a retry is `loading`.
    expect(turnViewOf({ kind: 'loading' })).toBe('unseen')
    expect(turnViewOf({ kind: 'failed', error: networkError, retryable: true })).toBe('unseen')
    expect(turnViewOf({ kind: 'absent' })).toBe('unseen')
    expect(turnViewOf({ kind: 'unreported' })).toBe('unseen')
    expect(turnViewOf({ kind: 'value', data: turns, stale: true, updatedAt: 1_000, refreshError: networkError })).toBe('unseen')
  })
})

describe('keeperActivity: every branch of the ACT lamp', () => {
  const stopped = {
    roster: makeKeeper('k-base'),
    running: false,
    resting: false,
    offline: false,
    paused: false,
    needsOperatorStart: false,
  }
  const turning = { ...stopped, running: true }

  it('reads a running Keeper as turning, and a stopped one by why it is stopped', () => {
    expect(keeperActivity(turning, 'live')).toBe('turning')
    expect(keeperActivity(stopped, 'live')).toBe('idle')
    expect(keeperActivity({ ...stopped, resting: true }, 'live')).toBe('resting')
    expect(keeperActivity({ ...stopped, offline: true }, 'live')).toBe('down')
    expect(keeperActivity({ ...stopped, paused: true }, 'live')).toBe('down')
    expect(keeperActivity({ ...stopped, needsOperatorStart: true }, 'live')).toBe('down')
  })

  it('puts a stopped state ahead of resting, and a running turn ahead of both', () => {
    expect(keeperActivity({ ...stopped, resting: true, paused: true }, 'live')).toBe('down')
    expect(keeperActivity({ ...turning, resting: true, paused: true }, 'live')).toBe('turning')
  })

  it('does not see the turns of a Keeper without a roster row, or when the turns are not read', () => {
    expect(keeperActivity({ ...turning, roster: null }, 'live')).toBe('unobserved')
    // Without a turns read a row has no turn: it reads unobserved whether or not `running` or `offline` are set.
    expect(keeperActivity(turning, 'unseen')).toBe('unobserved')
    expect(keeperActivity(stopped, 'unseen')).toBe('unobserved')
    expect(keeperActivity({ ...stopped, offline: true }, 'unseen')).toBe('unobserved')
    expect(keeperActivity({ ...stopped, resting: true }, 'unseen')).toBe('unobserved')
    // What the listing says by itself still holds.
    expect(keeperActivity({ ...stopped, paused: true }, 'unseen')).toBe('down')
    expect(keeperActivity({ ...stopped, needsOperatorStart: true }, 'unseen')).toBe('down')
  })
})

describe('addonAct: what an Add-on lamp claims', () => {
  it('does not say a module with a problem is off: the lamp cannot tell if its worker still runs', () => {
    expect(addonAct('trouble')).toEqual({ light: 'unseen', label: '가동 미확인', fault: 'err' })
  })
})

describe('buildFlowList: one row per saved patch', () => {
  const read = (snapshot: PatchbaySnapshot, over: Partial<Parameters<typeof buildFlowList>[0]> = {}) =>
    buildFlowList({ snapshot, activityByKeeper: new Map(), rack: null, goals: [], nowSec: NOW_SEC, ...over })

  it('names each row from its patch, folds the ones switched off, and passes on what the server refused', () => {
    const list = read(snapshotOf({
      patches: [
        patchOf('handoff', { name: 'WKBL 넘겨주기', archetype: 'pipeline' }),
        patchOf('night', { enabled: false }),
        patchOf('blank', { name: '  ' }),
      ],
      refusedPatches: [{ idOrFile: 'broken.toml', reason: 'parse', detail: null }],
      passageReadError: 'passages: not a directory',
    }))
    expect(list.on.map((row) => [row.id, row.name, row.kindLabel])).toEqual([
      ['handoff', 'WKBL 넘겨주기', '그룹 파이프라인'],
      // A patch without a name goes by its id, and one without a kind shows none.
      ['blank', 'blank', null],
    ])
    expect(list.off.map((row) => [row.id, row.status.power])).toEqual([['night', '꺼짐']])
    expect(list.refused.map((file) => file.idOrFile)).toEqual(['broken.toml'])
    expect(list.passageReadError).toBe('passages: not a directory')
  })

  it('reads the modules in the order of their bays, each with the lamp its source holds', () => {
    const placed = stagesOf([
      [['domain:tasks', 'TASKS']],
      [['keeper:k-run', 'KEEPER'], ['keeper:k-ghost', 'KEEPER']],
      [['group:makers', 'GROUP'], ['group:gone', 'GROUP']],
      [['addon:study/docs', 'ADDON'], ['addon:study/lost', 'ADDON']],
    ])
    const list = read(
      snapshotOf({
        groups: [groupOf('makers', [['m-1', 'BUSY'], ['m-2', 'IDLE'], ['m-3', 'STOPPED']])],
        // The order the server lists the bays in is not their order: the rack reads each bay's index.
        patches: [patchOf('p', { layout: { ...placed, bays: [...placed.bays].reverse() } })],
      }),
      { activityByKeeper: new Map([['k-run', 'turning']]), rack: makeRack([{ id: 'docs', run: 'study' }]) },
    )
    const [row] = list.on
    // This layout routes no cable, so no module is on a track: they read by bay, then by slot.
    expect(stationsOf(row!).map((station) => [station.title, station.lamp])).toEqual([
      // The Tasks source has no lamp of its own on the list.
      ['작업', { kind: 'none' }],
      ['k-run', { kind: 'keeper', name: 'k-run', activity: 'turning', listed: true }],
      ['k-ghost', { kind: 'keeper', name: 'k-ghost', activity: 'unobserved', listed: false }],
      ['makers', { kind: 'group', busy: 1, stopped: 1, members: 3 }],
      ['gone', { kind: 'missing_group' }],
      ['docs', { kind: 'addon', lamp: 'on' }],
      ['lost', { kind: 'addon', lamp: null }],
    ])
    // What the patch names and its source does not hold is said in words.
    expect(row!.missing).toEqual(['목록에 없는 Keeper k-ghost', '없는 그룹 gone', '없는 Add-on lost'])
  })

  it('says nothing is missing while the roster or the Add-on rack is not read', () => {
    const list = read(
      snapshotOf({
        patches: [patchOf('p', { layout: stagesOf([[['keeper:k-any', 'KEEPER'], ['addon:study/docs', 'ADDON']]]) })],
      }),
      { activityByKeeper: null, rack: null },
    )
    expect(stationsOf(list.on[0]!).map((station) => station.lamp)).toEqual([
      { kind: 'keeper', name: 'k-any', activity: 'unobserved', listed: true },
      { kind: 'addon', lamp: 'unread' },
    ])
    expect(list.on[0]!.missing).toEqual([])
  })

  it('says when a signal last passed and what the newest one was about, in the words the rack uses', () => {
    const [from, to] = TASKS_TO_KEEPER
    const list = read(snapshotOf({
      patches: [
        patchOf('busy', {
          cables: [
            cableOf('c-0', from, to, { lastFiredAt: NOW_SEC - 600, lastSubjectKey: 't-old' }),
            cableOf('c-1', from, to, { lastFiredAt: NOW_SEC - 180, lastSubjectKey: 't-new' }),
          ],
        }),
        patchOf('live', { cables: [cableOf('c-0', from, to, { lastFiredAt: NOW_SEC - 10, lastSubjectKey: 't-live' })] }),
        patchOf('quiet', { cables: [cableOf('c-0', from, to)] }),
      ],
    }))
    const row = (id: string) => list.on.find((r) => r.id === id)!
    expect(row('busy').status.lastPass).toBe('마지막 통과 3분 전')
    expect(row('busy').lastSubjectKey).toBe('t-new')
    expect(row('busy').status.flowingCount).toBe(0)
    // A signal of the last moments still flows.
    expect(row('live').status.flowingCount).toBe(1)
    expect(row('quiet').status.lastPass).toBe('마지막 통과 아직 없음')
    expect(row('quiet').lastSubjectKey).toBeNull()
  })

  it('reads a gate as the rack does', () => {
    const list = read(snapshotOf({
      groups: [groupOf('makers', [['m-1', 'IDLE']])],
      patches: [patchOf('p', {
        utilities: [
          { id: 'open-gate', kind: 'GATE', gate: 'group_has_idle:makers', branches: [] },
          { id: 'shut-gate', kind: 'GATE', gate: 'false', branches: [] },
        ],
        layout: stagesOf([[['utility:open-gate', 'UTILITY'], ['utility:shut-gate', 'UTILITY']]]),
      })],
    }))
    expect(stationsOf(list.on[0]!).map((station) => station.lamp)).toEqual([
      { kind: 'gate', state: 'open' },
      { kind: 'gate', state: 'closed' },
    ])
  })
})

/* ── The page ──────────────────────────────────────────────────────── */

/** A saved patch as `PatchbayRelayQuery` answers it. */
function relayPatch(
  id: string,
  over: {
    readonly name?: string
    readonly enabled?: boolean
    readonly archetype?: 'GOAL' | 'PIPELINE' | 'WATCH' | 'SOLO' | null
    readonly stages?: readonly (readonly Placed[])[]
    readonly cables?: ReadonlyArray<{
      readonly from: string
      readonly to: string
      /** The stage the cable leaves and the stage it reaches. The server places every cable it answers. */
      readonly route: readonly [fromBay: number, toBay: number]
      readonly lastFiredAt?: number
      readonly lastSubjectKey?: string
      /** False when the server says nothing rings the sending jack. */
      readonly produced?: boolean
      /** The rows the cable added that a Keeper's queue still holds. Without it, none waits. */
      readonly waiting?: { readonly rowCount: number; readonly oldestAt: number }
    }>
  } = {},
) {
  const name = over.name ?? `패치 ${id}`
  return {
    id,
    name,
    description: '',
    enabled: over.enabled ?? true,
    authority: { __typename: 'PatchbaySharedPatch', editable: true, deletable: true },
    archetype: over.archetype ?? null,
    cover: null,
    mounted: [],
    bays: [],
    layout: {
      ...stagesOf(over.stages ?? []),
      cables: (over.cables ?? []).map(({ route: [fromBay, toBay] }, i) => ({
        cableId: `c-${i}`,
        geometry: toBay > fromBay ? 'FORWARD' : toBay === fromBay ? 'INTRA_BAY' : 'FEEDBACK',
        fromBay,
        fromSlot: 0,
        toBay,
        toSlot: 0,
      })),
    },
    toml: `[patch]\nname = "${name}"\n`,
    utilities: [],
    outsideText: [],
    judges: [],
    walks: [],
    cables: (over.cables ?? []).map((cable, i) => ({
      id: `c-${i}`,
      fromJack: cable.from,
      toJack: cable.to,
      fromJackProduced: cable.produced ?? true,
      wake: 'NOW',
      whenFilter: 'any',
      excludeActor: false,
      gate: null,
      lastSubjectKey: cable.lastSubjectKey ?? null,
      lastFiredAt: cable.lastFiredAt ?? null,
      passage: { undelivered: [], recentDeliveries: [], waiting: { ...(cable.waiting ?? { rowCount: 0, oldestAt: null }), turns: [] } },
    })),
    selfRunningLoop: null,
  }
}

function patchbayResponse(patches: readonly ReturnType<typeof relayPatch>[], over: {
  readonly groups?: readonly unknown[]
  readonly templates?: readonly { templateId: string; patch: ReturnType<typeof relayPatch>; card?: unknown }[]
  readonly configuredKeeperNames?: readonly string[]
} = {}): Response {
  return jsonResponse({
    data: {
      patchbay: {
        groups: over.groups ?? [],
        refusedGroups: [],
        unresolvedKeepers: [],
        patches,
        refusedPatches: [],
        shutGuestPaths: [],
        templates: (over.templates ?? []).map((template) => ({ groups: [], card: null, ...template })),
        refusedTemplates: [],
        availableTools: [],
        availableAddons: [],
        outJacks: [],
        localSignals: [],
        goalThroughput: { linkedGoalIds: [] },
        passageRecord: { readError: null, unreadQueues: [], oldestAt: null, unreadableLineCount: 0 },
        configuredKeeperNames: over.configuredKeeperNames ?? [],
        outsideTextWriters: [],
        outsideTextEffects: [],
        outsideTextReadable: true,
        outsideTextProblems: [],
        walkToolNames: [],
        walkSiteToolNames: [],
        walkMemoryNames: [],
        walkHostKeeperNames: [],
        aiCoverAvailable: false,
      },
    },
  })
}

/** A Keeper group as `PatchbayRelayQuery` answers it: the server reads each member's status at that read. */
function relayGroup(id: string, members: readonly (readonly [string, 'IDLE' | 'BUSY'])[]) {
  return {
    id,
    name: id,
    description: '',
    instructions: '',
    goals: [],
    requiredIdentities: [],
    members: members.map(([name, status]) => ({ name, status })),
    outJacks: [],
    checks: [],
    checkRuns: { __typename: 'PatchbayCheckRunsListing', unreadableRows: 0, endVerified: true, runs: [] },
  }
}

/** The turns read's answer. It names every Keeper the reader may see: `running` run a turn now, and `still` run none. */
function turnsAnswer(running: readonly string[], still: readonly string[] = []): Response {
  return jsonResponse(makeKeepersTurnsGqlEnvelope({
    keepers: [
      ...running.map((name) => ({
        keeper_name: name,
        status: 'ok',
        turn: { lane: 'chat_operation', owner_key: `owner-${name}`, started_at_unix: Math.floor(Date.now() / 1000) - 60, preview: null },
      })),
      ...still.map((name) => ({ keeper_name: name, status: 'ok', turn: null })),
    ],
  }))
}

const NO_ADDONS = { configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] }

const rosterRow = (name: string) => ({
  name,
  status: 'active',
  phase: 'ready',
  health: 'ok',
  attention: { state: 'clear' },
  paused: false,
  keepalive_running: true,
  activation_mode: 'always',
  runtime_id: 'rt-1',
})

/** What the stubbed server answers. Each function is asked at each read, so a test can change the answer. */
interface StubServer {
  readonly keepers?: () => readonly ReturnType<typeof rosterRow>[]
  /** When it gives a status, the Keeper roster answers with that status and no rows. */
  readonly keepersStatus?: () => number
  /** Answers each read of the Tasks. A promise holds the answer back until it settles. */
  readonly tasks?: () => readonly unknown[] | Promise<readonly unknown[]>
  /** While true, the Task list answers 502. */
  readonly tasksDown?: () => boolean
  readonly planning?: () => unknown
  readonly addons?: () => unknown
  /** Answers each read of the turns. A promise holds the answer back until it settles. */
  readonly turns?: () => Response | Promise<Response>
  /** Answers each read of the patchbay, the list's and the rack's. It gets the request's abort signal. */
  readonly patchbay?: (signal: AbortSignal | undefined) => Response | Promise<Response>
  /** While true, a gateway in front of the server answers every request with 502. */
  readonly gatewayDown?: () => boolean
}

function graphqlTaskRow(row: unknown) {
  const rec = (row && typeof row === 'object' ? row : {}) as Record<string, unknown>
  const id = typeof rec.id === 'string' ? rec.id : 't-0'
  const title = typeof rec.title === 'string' ? rec.title : id
  const assignee = typeof rec.assignee === 'string' ? rec.assignee : 'keeper'
  const status = typeof rec.status === 'string' ? rec.status.toLowerCase() : 'todo'
  const lifecycle = status === 'inprogress' || status === 'in_progress'
    ? { __typename: 'TaskInProgress', assigneeName: assignee }
    : status === 'claimed'
      ? { __typename: 'TaskClaimed', assigneeName: assignee }
      : status === 'awaitingverification' || status === 'awaiting_verification'
        ? { __typename: 'TaskAwaitingVerification', assigneeName: assignee, verificationId: 'vr-1' }
        : status === 'done'
          ? { __typename: 'TaskDone', assigneeName: assignee }
          : status === 'cancelled'
            ? { __typename: 'TaskCancelled', cancelledBy: 'admin', reason: null }
            : { __typename: 'TaskTodo', todo: true }
  return {
    id: btoa(`Task:${id}`),
    taskId: id,
    title,
    description: '',
    priority: typeof rec.priority === 'number' ? rec.priority : 2,
    createdAt: '',
    lastTransitionAt: '',
    goalId: typeof rec.goal_id === 'string' ? rec.goal_id : null,
    lifecycle,
    unansweredRejection: null,
    contract: null,
    flawRejections: [],
    handoff: null,
  }
}

function tasksResponse(rows: readonly unknown[] = []): Response {
  return jsonResponse({
    data: {
      tasks: {
        __typename: 'TasksSnapshot',
        currentTasks: rows.map(graphqlTaskRow),
        backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
      },
    },
  })
}

function stubServer(server: StubServer = {}): void {
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    if (server.gatewayDown?.() === true) return new Response('Bad Gateway', { status: 502 })
    if (url.startsWith('/graphql')) {
      const asked = graphqlOperation(url, init)
      if (isKeepersRosterGqlUrl(url, init)) {
        const status = server.keepersStatus?.()
        if (status !== undefined) return new Response('roster unavailable', { status })
        return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: server.keepers?.() ?? [] }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return server.turns?.() ?? turnsAnswer([], (server.keepers?.() ?? []).map(({ name }) => name))
      }
      if (asked === 'PatchbayRelayQuery') return server.patchbay?.(init?.signal ?? undefined) ?? patchbayResponse([])
      if (asked === 'TaskSourcesExecutionQuery') {
        if (server.tasksDown?.() === true) return new Response('Bad Gateway', { status: 502 })
        return tasksResponse(await (server.tasks?.() ?? []))
      }
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(server.addons?.() ?? NO_ADDONS))
      return planningResponse(server.planning?.() ?? { __typename: 'PlanningSnapshot', goals: [] })
    }
    return jsonResponse({})
  })
}

/** How many GraphQL requests the stubbed server got for `queryName`. */
function graphqlReads(queryName: string): number {
  return vi.mocked(globalThis.fetch).mock.calls.filter(([input, init]) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    return url.startsWith('/graphql') && `${url} ${typeof init?.body === 'string' ? init.body : ''}`.includes(queryName)
  }).length
}

/** A hold on the stubbed server's answers: whatever waits on `passed` answers once the test calls `open`. */
function heldBack(): { readonly passed: Promise<void>; readonly open: () => void } {
  let open: () => void = () => {}
  const passed = new Promise<void>((resolve) => {
    open = resolve
  })
  return { passed, open }
}

/** Hands observer frames to the list's listeners, as the server's event stream would. */
function captureObserverFrames() {
  const listeners: Array<(frame: observer.ObserverFrame) => void> = []
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    listeners.push(listener)
    return () => {
      const idx = listeners.indexOf(listener)
      if (idx >= 0) listeners.splice(idx, 1)
    }
  })
  return async (type: string, fields: Record<string, unknown> = {}) => {
    await act(async () => {
      const frame = observer.observerFrame(type, JSON.stringify({ type, ...fields }))
      for (const listener of [...listeners]) listener(frame)
    })
  }
}

describe('WorkflowsTab DOM integration', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    // A reader of the list, not of a look.
    updateUserPrefs({ lanesLook: 'list' })
    resetAuthStateForTests()
    resetRouterForTests()
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    sessionEpoch.value += 1
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-1' })
  })

  afterEach(() => {
    render(null, { container })
    resetUserPrefs()
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    container.remove()
    vi.restoreAllMocks()
  })

  const mount = (onNavigate: (path: string) => void = (path) => { navigate(path) }) =>
    act(async () => {
      render(routed(WorkflowsTab, { subroute: 'workflows', onNavigate, onInspect: vi.fn() }), { container })
    })
  const q = (testId: string) => container.querySelector(`[data-testid="${testId}"]`)
  const keeperCount = () => q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()
  const pressRefresh = () => act(async () => {
    fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
  })
  // The refresh button stays busy until the load its press started has run to its end.
  const refreshSettled = () => waitFor(() => {
    expect(container.querySelector('.refresh-btn')?.getAttribute('aria-busy')).not.toBe('true')
  }, { timeout: 4000 })

  it('draws a card for a Keeper at work and counts the running ones against the roster', async () => {
    const onNavigate = vi.fn()
    stubServer({
      keepers: () => [rosterRow('researcher'), rosterRow('idle-one')],
      turns: () => turnsAnswer(['researcher'], ['idle-one']),
      tasks: () => [{ id: 't-1', title: '변경 사항 요약', status: 'InProgress', priority: 2, assignee: 'researcher', goal_id: null }],
      planning: () => ({ __typename: 'PlanningSnapshot', goals: [jsonGoal('g-1', '문서 검증 완료', 'AWAITING_CONFIRMATION')] }),
    })
    await mount(onNavigate)
    await waitFor(() => {
      expect(q('lanes-spotlight-card-researcher')).not.toBeNull()
      expect(q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('실행 1 / 전체 2')
      expect(q('lanes-goal-attention')?.textContent).toContain('확인할 Goal 1')
    })
    // A Keeper with nothing to do gets no card.
    expect(q('lanes-spotlight-card-idle-one')).toBeNull()
    expect(q('lanes-spotlight-card-researcher')?.textContent).toContain('t-1 · 변경 사항 요약')
    // No Add-on is in trouble, so the head says nothing of them.
    expect(q('lanes-addon-problems')).toBeNull()

    await act(async () => {
      fireEvent.click(container.querySelector('[aria-label="researcher 대화"]') as HTMLButtonElement)
    })
    expect(onNavigate).toHaveBeenCalledWith(keeperPath('researcher', 'chat'))
  })

  it('surfaces the goal store reason when planning reports the store unavailable', async () => {
    stubServer({
      planning: () => ({
        __typename: 'GoalStoreUnavailable',
        reason: 'UNREADABLE',
        field: null,
        file: 'goals.json',
        mirror: { status: 'MIRROR_ABSENT', goalCount: null },
        resetStep: 'RESTORE_PERMISSION',
      }),
    })
    await mount()
    await waitFor(() => {
      expect(q('lanes-source-warnings')?.textContent).toContain('Goal 목록:')
      expect(q('lanes-source-warnings')?.textContent).toContain('goals.json')
    })
  })

  const mountKeeperWithTurns = async (turns: () => Response) => {
    stubServer({
      keepers: () => [rosterRow('researcher')],
      tasks: () => [{ id: 't-1', title: '쥔 Task', status: 'InProgress', priority: 2, assignee: 'researcher', goal_id: null }],
      turns,
    })
    await mount()
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-spotlight-card-researcher"] .ln-lamps')).not.toBeNull()
    })
    return container.querySelector('[data-testid="lanes-spotlight-card-researcher"] .ln-lamps')!
  }

  it('draws a Keeper as unobserved, not as having no turn, while the turns cannot be read', async () => {
    const lamps = await mountKeeperWithTurns(() => new Response('turns are down', { status: 500 }))
    expect(lamps.getAttribute('data-act')).toBe('unseen')
    // How many run is not known either.
    expect(q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('실행 — / 전체 1')
  })

  it('draws the same Keeper as idle once the turns are read and none runs', async () => {
    const lamps = await mountKeeperWithTurns(() => turnsAnswer([], ['researcher']))
    expect(lamps.getAttribute('data-act')).toBe('dim')
  })

  it('counts a Keeper that the server left out of the turns as one whose turn is not known', async () => {
    let running: readonly string[] = []
    stubServer({ keepers: () => [rosterRow('researcher'), rosterRow('not-mine')], turns: () => turnsAnswer(running, running.length === 0 ? ['researcher'] : []) })
    await mount()
    // Nobody is seen at work, which says nothing of the one that is not seen.
    await waitFor(() => expect(q('lanes-keepers-unseen')).not.toBeNull())
    expect(keeperCount()).toBe('실행 — / 전체 2')
    expect(q('lanes-keepers-quiet')).toBeNull()

    running = ['researcher']
    await pressRefresh()
    await waitFor(() => expect(keeperCount()).toBe('실행 1+ / 전체 2'))
    await refreshSettled()
  })

  it.each([
    ['read_error', '기록 읽기 실패', '조회 오류 1'],
    ['event_queue_pending', '댓글 검토', '대기 1건'],
  ])('keeps %s visible next to a live turn’s latest words', async (source, what, label) => {
    await mountKeeperWithTurns(() => jsonResponse(makeKeepersTurnsGqlEnvelope({ keepers: [{
      keeper_name: 'researcher', status: 'ok', turn: runningTurn({ tail: '마지막 발화' }),
      waiting: {
        state: 'busy', waiting_count: 1, state_holding_count: 1, sources: { [source]: 1 },
        waiting_heads: [{ source, what, next_action: source === 'read_error' ? 'retry' : 'run_turn' }],
      },
    }] })))
    const card = q('lanes-spotlight-card-researcher')!
    expect(card.textContent).toContain('마지막 발화')
    expect(card.textContent).toContain(label)
    expect(card.textContent).toContain(what)
  })

  it('says no Keeper works only once the turns, their waiting queues and the Tasks behind the cards were read', async () => {
    let turnsDown = true
    let queueUnread = false
    let tasksDown = false
    stubServer({
      keepers: () => [rosterRow('idle-one')],
      turns: () => {
        if (turnsDown) return new Response('turns are down', { status: 500 })
        // The server could not read the queue: input may wait there for the Keeper.
        return queueUnread
          ? jsonResponse(makeKeepersTurnsGqlEnvelope({ keepers: [{ keeper_name: 'idle-one', status: 'ok', turn: null }], waiting_errors: [{ what: '대기열 저장소' }] }))
          : turnsAnswer([], ['idle-one'])
      },
      tasksDown: () => tasksDown,
    })
    await mount()
    await waitFor(() => {
      expect(q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('실행 — / 전체 1')
    })
    // Who runs a turn is not known, so the section does not say that nobody does.
    expect(q('lanes-keepers-quiet')).toBeNull()

    turnsDown = false
    queueUnread = true
    await pressRefresh()
    await waitFor(() => expect(q('lanes-source-warnings')?.textContent).toContain('대기열 조회 실패: 대기열 저장소'))
    await refreshSettled()
    expect(q('lanes-keepers-quiet')).toBeNull()

    // A Task the Keeper holds would give it a card, so a Task list that could not be read again says nothing either.
    queueUnread = false
    tasksDown = true
    await pressRefresh()
    await waitFor(() => expect(q('lanes-source-retained')?.textContent).toContain('Task 목록: HTTP 502'))
    await refreshSettled()
    expect(q('lanes-keepers-quiet')).toBeNull()

    tasksDown = false
    await pressRefresh()
    await waitFor(() => expect(q('lanes-keepers-quiet')).not.toBeNull())
    await refreshSettled()
  })

  it('says it is reading the Keepers until the roster, the turns and the Tasks have each answered, in each session', async () => {
    let turns = heldBack()
    const tasks = heldBack()
    stubServer({
      keepers: () => [rosterRow('idle-one')],
      turns: () => turns.passed.then(() => turnsAnswer([], ['idle-one'])),
      tasks: () => tasks.passed.then(() => []),
    })
    await mount()
    // The roster is read and the turns are not: the section says it is reading instead of standing empty.
    await waitFor(() => expect(keeperCount()).toBe('실행 … / 전체 1'))
    expect(q('lanes-keepers-reading')?.textContent).toBe('Keeper를 읽는 중…')

    // The turns answer and the Tasks do not: a Task may still give a Keeper a card.
    await act(async () => {
      turns.open()
    })
    await waitFor(() => expect(keeperCount()).toBe('실행 0 / 전체 1'))
    expect(q('lanes-keepers-reading')).not.toBeNull()

    await act(async () => {
      tasks.open()
    })
    await waitFor(() => expect(q('lanes-keepers-quiet')).not.toBeNull())
    expect(q('lanes-keepers-reading')).toBeNull()

    // Signing in again, or a change of role, starts a new session: its first read says it reads once more.
    turns = heldBack()
    await act(async () => {
      sessionEpoch.value += 1
    })
    await waitFor(() => expect(keeperCount()).toBe('실행 … / 전체 1'), { timeout: 4000 })
    expect(q('lanes-keepers-reading')).not.toBeNull()

    await act(async () => {
      turns.open()
    })
    await waitFor(() => expect(q('lanes-keepers-quiet')).not.toBeNull())
    expect(q('lanes-keepers-reading')).toBeNull()
  })

  it('still says it is reading the Keepers when an event asks for them again before they answered', async () => {
    const send = captureObserverFrames()
    const turns = heldBack()
    stubServer({ keepers: () => [rosterRow('idle-one')], turns: () => turns.passed.then(() => turnsAnswer([], ['idle-one'])) })
    await mount()
    await waitFor(() => expect(q('lanes-keepers-reading')).not.toBeNull())

    // A Keeper's turn changes while the turns are still out. The read of the turns the change asks for waits for
    // the one that is out, and the list still says it reads. The pause gives the change time to be read.
    const turnReads = graphqlReads('KeeperTurnsRelayQuery')
    await send('keeper_turn_changed', { keeper_name: 'idle-one' })
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 100))
    })
    expect(graphqlReads('KeeperTurnsRelayQuery')).toBe(turnReads)
    expect(keeperCount()).toBe('실행 … / 전체 1')
    expect(q('lanes-keepers-reading')).not.toBeNull()

    await act(async () => {
      turns.open()
    })
    await waitFor(() => {
      expect(graphqlReads('KeeperTurnsRelayQuery')).toBe(turnReads + 1)
      expect(q('lanes-keepers-quiet')).not.toBeNull()
    }, { timeout: 4000 })
    expect(q('lanes-keepers-reading')).toBeNull()
  })

  it('does not say it reads the Keepers once a source failed, nor while that source is read again', async () => {
    // Every read of the turns waits on the gate open at the time, then answers with what the server holds then.
    let turns = heldBack()
    turns.open()
    let turnsUp = false
    stubServer({
      keepers: () => [rosterRow('idle-one')],
      turns: () => turns.passed.then(() => (turnsUp ? turnsAnswer([], ['idle-one']) : new Response('turns are down', { status: 500 }))),
    })
    await mount()
    // The warning says the turns failed, and the section says neither that it reads nor that nobody works.
    await waitFor(() => expect(q('lanes-source-warnings')?.textContent).toContain('Keeper 실행 상태'))
    expect(keeperCount()).toBe('실행 — / 전체 1')
    expect(q('lanes-keepers-reading')).toBeNull()
    expect(q('lanes-keepers-quiet')).toBeNull()

    // Read again after the failure, the turns are loading once more, and the section still does not say it reads.
    turns = heldBack()
    turnsUp = true
    await pressRefresh()
    await waitFor(() => expect(keeperCount()).toBe('실행 … / 전체 1'))
    expect(q('lanes-keepers-reading')).toBeNull()

    await act(async () => {
      turns.open()
    })
    await waitFor(() => expect(q('lanes-keepers-quiet')).not.toBeNull())
    await refreshSettled()
  })

  it.each([
    ['failed', 502],
    ['was not found', 404],
  ])('does not say it reads the Keepers when the roster %s, though the turns answered', async (_how, status) => {
    stubServer({ keepers: () => [rosterRow('idle-one')], keepersStatus: () => status, turns: () => turnsAnswer([]) })
    await mount()
    // Without a roster the turns that answered are drawn as unread, yet nothing is left to read.
    await waitFor(() => expect(keeperCount()).toBe('실행 — / 전체 —'))
    expect(q('lanes-keepers-reading')).toBeNull()
  })

  it('keeps what it drew and names each source when a refresh fails for a reason that may pass', async () => {
    // What a gateway in front of the server answers while the server restarts.
    let gatewayDown = false
    stubServer({
      gatewayDown: () => gatewayDown,
      keepers: () => [rosterRow('researcher')],
      tasks: () => [{ id: 't-1', title: '변경 사항 요약', status: 'InProgress', priority: 2, assignee: 'researcher', goal_id: null }],
      planning: () => ({ __typename: 'PlanningSnapshot', goals: [jsonGoal('g-1', '문서 검증 완료', 'AWAITING_CONFIRMATION')] }),
      patchbay: () => patchbayResponse([relayPatch('handoff', { name: '넘겨주기' })]),
    })
    // The entries the tab shares with the Add-ons and Tasks views, and its own.
    const sourceKeys = ['runtime:lane-addons', WORKFLOWS_GRAPHQL_KEY, 'work:tasks:execution']
    const retained = () => q('lanes-source-retained')
    const unread = () => q('lanes-source-warnings')
    const keeperCard = () => q('lanes-spotlight-card-researcher')
    const flowRow = () => q('lanes-flow-handoff')

    // The page's mark starts at SNAPSHOT, whatever an earlier test left.
    resetObserverStateForTests()
    await mount()
    await waitFor(() => {
      for (const key of sourceKeys) expect(resourceCache.peek(key)?.kind).toBe('value')
      expect(keeperCard()).not.toBeNull()
      expect(flowRow()).not.toBeNull()
      // No stream is connected here, so the load that opened the tab marks the page SYNCED when it ends.
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    expect(retained()).toBeNull()
    expect(unread()).toBeNull()

    gatewayDown = true
    resetObserverStateForTests()
    await pressRefresh()
    await waitFor(() => {
      for (const source of ['Add-on 목록', 'Goal 목록', 'Task 목록', 'Keeper 목록']) {
        expect(retained()?.textContent).toContain(`${source}: HTTP 502`)
      }
      // Who is working right now is not kept.
      expect(unread()?.textContent).toContain('Keeper 실행 상태: HTTP 502')
      // The flow rows of the last read stay, with the failure beside them.
      expect(q('lanes-flows-stale')).not.toBeNull()
    })
    expect(unread()?.textContent).not.toContain('Task 목록')
    expect(keeperCard()).not.toBeNull()
    expect(flowRow()?.textContent).toContain('넘겨주기')
    for (const key of sourceKeys) expect(resourceCache.peek(key)?.kind).toBe('failed')
    // The load has ended, and a page that draws values it could not read again is not marked caught up.
    await refreshSettled()
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    gatewayDown = false
    await pressRefresh()
    await waitFor(() => {
      expect(retained()).toBeNull()
      expect(unread()).toBeNull()
      expect(q('lanes-flows-stale')).toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    // The press keeps its label up for its minimum time; a test that ends first leaves that
    // timer to set state after the file's window is gone.
    await refreshSettled()
  })

  it('reports a source it never read as unread, with nothing to keep', async () => {
    stubServer({ gatewayDown: () => true })
    await mount()
    await waitFor(() => {
      const unread = q('lanes-source-warnings')?.textContent
      for (const source of ['Add-on 목록', 'Goal 목록', 'Task 목록', 'Keeper 목록']) {
        expect(unread).toContain(`${source}: HTTP 502`)
      }
      expect(q('lanes-source-retained')).toBeNull()
      expect(q('lanes-flows-failed')?.textContent).toContain('패치 목록을 읽지 못했습니다')
    })
  })

  it('draws one flow row per saved patch, with its stages, and asks for the rack with that patch on a click', async () => {
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      patchbay: () => patchbayResponse([
        relayPatch('handoff', {
          name: 'WKBL 넘겨주기',
          archetype: 'PIPELINE',
          stages: [[['domain:tasks', 'TASKS']], [['keeper:k-solo', 'KEEPER'], ['keeper:k-ghost', 'KEEPER']]],
          cables: [{
            from: TASKS_TO_KEEPER[0],
            to: TASKS_TO_KEEPER[1],
            route: [0, 1],
            lastFiredAt: Math.floor(Date.now() / 1000) - 180,
            lastSubjectKey: 't-9',
          }],
        }),
        relayPatch('night', { name: '야간 점검', enabled: false }),
      ]),
    })
    await mount()
    await waitFor(() => {
      expect(q('lanes-flow-handoff')).not.toBeNull()
      expect(q('lanes-flow-count')?.textContent).toContain('켜진 패치 1')
    })
    const row = q('lanes-flow-handoff')!
    expect(row.textContent).toContain('그룹 파이프라인')
    expect(q('lanes-flow-when-handoff')?.textContent).toContain('마지막 통과 3분 전 · t-9')
    expect([...row.querySelectorAll('.ln-flow-station-name')].map((el) => el.textContent)).toEqual(['작업', 'k-solo', 'k-ghost'])
    expect(q('lanes-flow-missing-handoff')?.textContent).toBe('목록에 없는 Keeper k-ghost')
    // The cable the server placed between the two stages is the arrow in front of the second one.
    expect([...row.querySelectorAll('.ln-flow-hop')].map((hop) => hop.getAttribute('data-state'))).toEqual(['warm'])
    expect(row.querySelector('.ln-flow-sides')).toBeNull()
    // The Keeper the cable does not reach stands apart from the track.
    expect(q('lanes-flow-loose-handoff')?.textContent).toContain('k-ghost')
    // A patch switched off wakes nobody: it waits under the fold.
    expect(q('lanes-flows-off')?.textContent).toContain('꺼진 패치 1')
    expect(q('lanes-flows-off')?.hasAttribute('open')).toBe(false)

    // The patch's name is the row's one button: the stages stay outside it, a list of their own.
    const open = row.querySelector('button.ln-flow-open')!
    expect(open.textContent?.trim()).toBe('WKBL 넘겨주기')
    expect(row.querySelector('ol.ln-flow-stages')?.querySelectorAll(':scope > li')).toHaveLength(2)
    await act(async () => {
      fireEvent.click(open)
    })
    expect(currentRoute.value.path).toBe(ROUTE.lanes)
    expect(currentRoute.value.query).toEqual({ view: 'patchbay', patch: 'handoff' })
  })

  it('says on the row how many cables cannot ring, in the words the rack uses', async () => {
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      patchbay: () => patchbayResponse([
        relayPatch('mute', {
          stages: [[['domain:tasks', 'TASKS']], [['keeper:k-solo', 'KEEPER']]],
          cables: [{ from: TASKS_TO_KEEPER[0], to: TASKS_TO_KEEPER[1], route: [0, 1], produced: false }],
        }),
      ]),
    })
    await mount()
    await waitFor(() => expect(q('lanes-flow-mute')).not.toBeNull())
    const row = q('lanes-flow-mute')!
    // The rack's patch list says 울리지 않음 1 for this patch. The row says it too, and so does the button's
    // title, since the button's pane covers the pill.
    expect([...row.querySelectorAll('.ln-pill')].map((pill) => pill.textContent?.trim())).toContain('출력 없음 1')
    expect(row.querySelector('button.ln-flow-open')?.getAttribute('title')).toContain('출력 없음 1')
  })

  it('says beside a Keeper the rows a cable added that are still in its queue', async () => {
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      patchbay: () => patchbayResponse([
        relayPatch('handoff', {
          stages: [[['domain:tasks', 'TASKS']], [['keeper:k-solo', 'KEEPER']]],
          cables: [{
            from: TASKS_TO_KEEPER[0],
            to: TASKS_TO_KEEPER[1],
            route: [0, 1],
            waiting: { rowCount: 1, oldestAt: Math.floor(Date.now() / 1000) - 3 * 3600 },
          }],
        }),
      ]),
    })
    await mount()
    await waitFor(() => expect(q('lanes-flow-handoff')?.querySelector('.ln-flow-queued')).not.toBeNull())
    const stations = [...q('lanes-flow-handoff')!.querySelectorAll('.ln-flow-station')]
    expect(stations.map((station) => [
      station.querySelector('.ln-flow-station-name')?.textContent,
      station.querySelector('.ln-flow-queued')?.textContent ?? null,
    ])).toEqual([['작업', null], ['k-solo', '대기열에 남은 사건 1건 · 3시간 전부터']])
    expect(q('lanes-flows-passages-failed')).toBeNull()
  })

  it('reads the patch list again with the Keeper cards, so a group lamp agrees with the card beside it', async () => {
    const send = captureObserverFrames()
    let running = false
    let fired = false
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      turns: () => running ? turnsAnswer(['k-solo']) : turnsAnswer([], ['k-solo']),
      patchbay: () => patchbayResponse(
        [relayPatch('solo-wake', {
          stages: [[['domain:tasks', 'TASKS']], [['group:builders', 'GROUP']]],
          cables: [{
            from: TASKS_TO_KEEPER[0],
            to: TASKS_TO_KEEPER[1],
            route: [0, 1],
            ...(fired ? { lastFiredAt: Math.floor(Date.now() / 1000) - 120, lastSubjectKey: 't-1' } : {}),
          }],
        })],
        { groups: [relayGroup('builders', [['k-solo', running ? 'BUSY' : 'IDLE']])] },
      ),
    })
    await mount()
    // The lamp is lit while a member is busy.
    const groupLamp = () =>
      [...(q('lanes-flow-solo-wake')?.querySelectorAll('.ln-flow-station') ?? [])]
        .find((station) => station.querySelector('.ln-flow-station-name')?.textContent === 'builders')
        ?.querySelector('.ln-lamps')?.getAttribute('data-act')
    const when = () => q('lanes-flow-when-solo-wake')?.textContent
    await waitFor(() => {
      expect(groupLamp()).toBe('dim')
      expect(when()).toContain('마지막 통과 아직 없음')
    })

    // The member starts a turn. The event that reads its card again reads the group's members again too.
    running = true
    await send('keeper_turn_changed', { keeper_name: 'k-solo' })
    await waitFor(() => {
      expect(q('lanes-spotlight-card-k-solo')).not.toBeNull()
      expect(q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('실행 1 / 전체 1')
      expect(groupLamp()).toBe('pulse')
    })

    // The server's word that the patchbay changed reads it again, and the row shows the signal.
    fired = true
    const readsBefore = graphqlReads('PatchbayRelayQuery')
    await send('workspace_dataset_changed', { dataset: 'patchbay', ts_unix: 1_797_000_001 })
    await waitFor(() => expect(when()).toContain('마지막 통과 2분 전 · t-1'))
    expect(graphqlReads('PatchbayRelayQuery')).toBe(readsBefore + 1)
  })

  it('drops a patch read that never answers when Refresh is pressed, and reads the patch list again', async () => {
    let hung = true
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      // The server takes the request and never answers. It ends only when it is aborted, as a fetch does.
      patchbay: (signal) => hung
        ? new Promise<Response>((_resolve, reject) => {
          signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
        })
        : patchbayResponse([relayPatch('handoff', { name: '넘겨주기' })]),
    })
    resetObserverStateForTests()
    await mount()
    await waitFor(() => {
      expect(q('lanes-keeper-count')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('실행 0 / 전체 1')
    })
    expect(q('lanes-flows')?.textContent).toContain('패치를 읽는 중')
    expect(graphqlReads('PatchbayRelayQuery')).toBe(1)
    // The cards were read, the rows were not: the page is not called caught up.
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    hung = false
    await pressRefresh()
    await waitFor(() => {
      expect(q('lanes-flow-handoff')).not.toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    expect(graphqlReads('PatchbayRelayQuery')).toBe(2)
    await refreshSettled()
  })

  it('calls the page caught up only once the patch read that answers a refresh has ended', async () => {
    const handoff = () => patchbayResponse([relayPatch('handoff', { name: '넘겨주기' })])
    let answer: () => Response | Promise<Response> = handoff
    stubServer({ keepers: () => [rosterRow('k-solo')], patchbay: () => answer() })
    resetObserverStateForTests()
    await mount()
    await waitFor(() => {
      expect(q('lanes-flow-handoff')).not.toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })

    // The page fell behind. The refresh reads the cards at once and the patch list later.
    resetObserverStateForTests()
    let release: (response: Response) => void = () => {}
    answer = () => new Promise<Response>((resolve) => { release = resolve })
    await pressRefresh()
    await refreshSettled()
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    // The patch read fails: the rows of the last read stay drawn, and the page is still not caught up.
    await act(async () => {
      release(new Response('boom', { status: 500 }))
    })
    await waitFor(() => expect(q('lanes-flows-stale')).not.toBeNull())
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    answer = handoff
    await pressRefresh()
    await waitFor(() => {
      expect(q('lanes-flows-stale')).toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    await refreshSettled()
  })

  it('calls the page caught up once the read that answers a refresh ends, while changes keep the patch list reading', async () => {
    const send = captureObserverFrames()
    const handoff = () => patchbayResponse([relayPatch('handoff', { name: '넘겨주기' })])
    let answer: (signal: AbortSignal | undefined) => Response | Promise<Response> = handoff
    stubServer({ keepers: () => [rosterRow('k-solo')], patchbay: (signal) => answer(signal) })
    resetObserverStateForTests()
    await mount()
    await waitFor(() => {
      expect(q('lanes-flow-handoff')).not.toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })

    // The page fell behind, and the read that answers the refresh takes a while.
    resetObserverStateForTests()
    let answerRefresh: (response: Response) => void = () => {}
    answer = () => new Promise<Response>((resolve) => { answerRefresh = resolve })
    await pressRefresh()
    await refreshSettled()
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    // A change comes while that read runs. The read it asks for starts after that one and never answers, as when
    // changes come faster than a read takes.
    answer = (signal) => new Promise<Response>((_resolve, reject) => {
      signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
    })
    const rosterReads = graphqlReads('KeeperRosterRelayQuery')
    await send('keeper_turn_changed', { keeper_name: 'k-solo' })
    await waitFor(() => expect(graphqlReads('KeeperRosterRelayQuery')).toBeGreaterThan(rosterReads))
    const patchReads = graphqlReads('PatchbayRelayQuery')
    await act(async () => {
      answerRefresh(handoff())
    })
    await waitFor(() => {
      expect(graphqlReads('PatchbayRelayQuery')).toBe(patchReads + 1)
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
  })

  it('calls the page caught up after the stream reconnects only once a patch read that started after the tab asked has ended', async () => {
    const reconnects = new Set<() => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnects.add(listener)
      return () => { reconnects.delete(listener) }
    })
    const handoff = () => patchbayResponse([relayPatch('handoff', { name: '넘겨주기' })])
    const pending: Array<(response: Response) => void> = []
    let slow = false
    stubServer({
      keepers: () => [rosterRow('k-solo')],
      patchbay: () => slow ? new Promise<Response>((resolve) => { pending.push(resolve) }) : handoff(),
    })
    resetObserverStateForTests()
    await mount()
    await waitFor(() => {
      expect(q('lanes-flow-handoff')).not.toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })

    // The stream was cut and is back, so anything may have been missed. The patch list reads again at once, and
    // the tab reads the whole page a moment later.
    resetObserverStateForTests()
    slow = true
    const rosterReads = graphqlReads('KeeperRosterRelayQuery')
    await act(async () => {
      for (const listener of reconnects) listener()
    })
    await waitFor(() => expect(graphqlReads('KeeperRosterRelayQuery')).toBeGreaterThan(rosterReads))
    // The page's load has had time to end. One patch read runs, and it started before the tab asked.
    await act(async () => { await new Promise((resolve) => setTimeout(resolve, 100)) })
    expect(pending).toHaveLength(1)
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    // That read does not answer the tab's ask. The read after it does.
    await act(async () => { pending[0]?.(handoff()) })
    await waitFor(() => expect(pending).toHaveLength(2))
    expect(viewProvenance.peek()).toBe('SNAPSHOT')
    await act(async () => { pending[1]?.(handoff()) })
    await waitFor(() => expect(viewProvenance.peek()).toBe('SYNCED'))
  })

  it('says there is no flow until a patch is saved, and offers the patchbay', async () => {
    stubServer()
    await mount()
    await waitFor(() => expect(q('lanes-flows-empty')).not.toBeNull())
    await act(async () => {
      fireEvent.click(q('lanes-flows-empty')!.querySelector('button') as HTMLButtonElement)
    })
    expect(currentRoute.value.query).toEqual({ view: 'patchbay' })
  })

  it('recovers from missing Relay store data once (bypassing fresh TTL) without entering a refetch loop', async () => {
    let workflowsQueryCalls = 0
    let mode: 'ok' | 'http_500' | 'incomplete_200' = 'ok'
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const asked = graphqlOperation(url, init)
      if (asked === 'WorkflowsTabQuery') {
        workflowsQueryCalls += 1
        if (mode === 'http_500') return jsonResponse({ error: 'boom' }, 500)
        // An answer without `planning` leaves the evicted field missing: the store stays short of what the query asks.
        if (mode === 'incomplete_200') return jsonResponse({ data: {} })
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (isKeepersRosterGqlUrl(url, init)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      if (isKeepersTurnsGqlUrl(url, init)) return jsonResponse(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      if (asked === 'TaskSourcesExecutionQuery') return tasksResponse()
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(NO_ADDONS))
      if (url.startsWith('/graphql')) return patchbayResponse([])
      return jsonResponse({})
    })

    await mount()
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(1)
      expect(resourceCache.peek(WORKFLOWS_GRAPHQL_KEY)?.kind).toBe('value')
    })

    // Evict `planning` while the receipt TTL is still fresh; a failed reread must happen once and stop.
    mode = 'http_500'
    await act(async () => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        store.getRoot().setValue(undefined, 'planning')
      })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(2)
      expect(q('lanes-source-warnings')?.textContent).toContain('Goal 목록:')
    })
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(2)

    // Manual refresh recovers cleanly and resets the missing-data recovery guard.
    mode = 'ok'
    await pressRefresh()
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(3)
      expect(q('lanes-source-warnings')).toBeNull()
    })

    // A second eviction whose HTTP 200 answer is still short tries once and says so without looping.
    mode = 'incomplete_200'
    await act(async () => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        store.getRoot().setValue(undefined, 'planning')
      })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(4)
      expect(q('lanes-source-warnings')?.textContent).toContain('Goal 목록: Relay 스토어 응답이 불완전합니다.')
    })
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(4)
    await refreshSettled()
  })

  it('gates Workflows preload on member access and suppresses preload while WorkflowsTab is open', async () => {
    stubServer()
    const workflowsReads = () => graphqlReads('WorkflowsTabQuery')

    // Non-member session does not preload `WorkflowsTabQuery`.
    authSession.value = { kind: 'signed_out', authMethods: AUTH_METHODS }
    await preloadWorkflows()
    expect(workflowsReads()).toBe(0)
    expect(workflowsQueryPreparation.peek().kind).toBe('unprepared')

    // Signed-in member preloads `WorkflowsTabQuery` before mount.
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-preload' })
    await preloadWorkflows()
    await waitFor(() => {
      expect(workflowsQueryPreparation.peek().kind).toBe('answered')
    })
    expect(workflowsReads()).toBe(1)

    // Mounting an open tab suppresses subsequent route preload even after cache invalidation.
    await mount()
    resourceCache.invalidateKey(WORKFLOWS_GRAPHQL_KEY)
    await preloadWorkflows()
    expect(workflowsReads()).toBe(1)

    // Advancing `sessionEpoch` disposes preparation cleanly.
    await act(async () => {
      render(null, { container })
      sessionEpoch.value += 1
    })
    expect(workflowsQueryPreparation.peek().kind).toBe('unprepared')
  })

  it('settles already-answered incomplete mounts in one recovery attempt without wiping missingRecoveryTokenRef', async () => {
    let workflowsQueryCalls = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const asked = graphqlOperation(url, init)
      if (asked === 'WorkflowsTabQuery') {
        workflowsQueryCalls += 1
        return jsonResponse({ data: { planning: { __typename: 'PlanningSnapshot' } } })
      }
      if (isKeepersRosterGqlUrl(url, init)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [] }))
      if (isKeepersTurnsGqlUrl(url, init)) return jsonResponse(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
      if (asked === 'TaskSourcesExecutionQuery') return tasksResponse()
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(NO_ADDONS))
      if (url.startsWith('/graphql')) return patchbayResponse([])
      return jsonResponse({})
    })

    // Preload completes with an incomplete HTTP 200, leaving `isAnswered === true` and `isMissing === true`.
    await preloadWorkflows()
    await waitFor(() => {
      expect(workflowsQueryPreparation.peek().kind).toBe('answered')
      expect(workflowsQueryCalls).toBe(1)
    })

    // Mounting on top of that preloaded incomplete store runs child recovery before parent effect;
    // the single recovery attempt must settle into the explicit incomplete error instead of hanging at `…`.
    await mount()
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(2)
      expect(q('lanes-source-warnings')?.textContent).toContain('Relay 스토어 응답이 불완전합니다.')
    })
    expect(q('lanes-goal-attention')).toBeNull()
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(2)
  })

  it('counts a Goal once the Shell has read that it waits, without another request', async () => {
    const blocked = jsonGoal('g-2', '막힌 목표', 'BLOCKED')
    let goals: readonly unknown[] = [jsonGoal('g-1', '문서 검증 완료', 'EXECUTING'), blocked]
    stubServer({ planning: () => ({ __typename: 'PlanningSnapshot', goals }) })
    await mount()
    await waitFor(() => expect(q('lanes-goal-attention')?.textContent).toContain('확인할 Goal 1'))
    const listReads = graphqlReads('WorkflowsTabQuery')

    // The Shell's read is the first to bring the proof.
    goals = [{
      ...jsonGoal('g-1', '문서 검증 완료', 'AWAITING_CONFIRMATION'),
      pushedToOperator: null,
      verification: {
        __typename: 'GoalVerificationRecord',
        completion: {
          __typename: 'GoalProofProven',
          verdict: {
            requestId: 'req-1',
            verificationRunId: 'run-1',
            criterion: { revision: 'rev-g-1' },
            actor: 'verifier-a',
            recordedAt: '2026-12-08T00:00:00Z',
            evidence: { __typename: 'EvidenceNote', reference: 'note-1' },
          },
        },
      },
    }, blocked]
    await act(async () => { await inboxGoalsRead.refresh('manual') })
    expect(q('lanes-goal-attention')?.textContent).toContain('확인할 Goal 2')
    expect(graphqlReads('WorkflowsTabQuery')).toBe(listReads)
  })

  it('preloads PatchbayRack through registry preloadSubroute on ?view=patchbay without preloading it on bare /lanes', async () => {
    stubServer({ patchbay: () => patchbayResponse([], { configuredKeeperNames: ['k-preload'] }) })
    const rackPreload = vi.spyOn(workflowsTabModule, 'preloadPatchbayRack')

    // Navigating to bare /lanes preloads workflow reads only, not the PatchbayRack bundle.
    navigate(ROUTE.lanes)
    await preloadWorkflows()
    expect(rackPreload).not.toHaveBeenCalled()

    // Navigating to ?view=patchbay preloads PatchbayRack so mount renders synchronously with no Suspense fallback.
    navigate(patchbayPath())
    await preloadWorkflows()
    expect(rackPreload).toHaveBeenCalledTimes(1)

    await mount()
    expect(q('patchbay-rack-root')).not.toBeNull()
    expect(container.textContent).not.toContain('패치베이를 여는 중입니다.')
  }, 30_000)

  it('keeps the Patchbay editor mounted across awaiting_answer -> answered and hands it the goals each later read brings', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-patchbay-host' })
    let resolveGraphql!: (res: Response) => void
    const pendingGraphql = new Promise<Response>((resolve) => {
      resolveGraphql = resolve
    })
    let workflowsQueryCalls = 0
    // Every query that reads `planning` writes the same record of the Relay store, so they all answer from one list.
    let serverGoals = [jsonGoal('g-late', '뒤늦게 도착한 목표', 'EXECUTING')]
    const planningAnswer = () => planningResponse({ __typename: 'PlanningSnapshot', goals: serverGoals })

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) {
        const asked = graphqlOperation(url, init)
        if (isKeepersRosterGqlUrl(url, init)) return jsonResponse(makeKeepersRosterGqlEnvelope({ keepers: [rosterRow('k-rack')] }))
        if (isKeepersTurnsGqlUrl(url, init)) return jsonResponse(makeKeepersTurnsGqlEnvelope({ keepers: [] }))
        if (asked === 'PatchbayRelayQuery') {
          return patchbayResponse([], {
            groups: [{
              id: 'builders',
              name: 'builders',
              description: '',
              instructions: '',
              goals: ['g-late', 'g-later'],
              requiredIdentities: [],
              members: [{ name: 'k-rack', status: 'IDLE' }],
              outJacks: [],
              checks: [],
              checkRuns: { __typename: 'PatchbayCheckRunsListing', unreadableRows: 0, endVerified: true, runs: [] },
            }],
            configuredKeeperNames: ['k-rack'],
          })
        }
        if (asked === 'TaskSourcesExecutionQuery') return tasksResponse()
        if (asked === 'WorkflowsTabQuery') {
          workflowsQueryCalls += 1
          if (workflowsQueryCalls === 1) return pendingGraphql
        }
        return planningAnswer()
      }
      if (isLaneAddonsRelayUrl(url)) return jsonResponse(laneAddonsRelayData(NO_ADDONS))
      return jsonResponse({})
    })

    const goalTags = () => [...container.querySelectorAll('.pb-goal-option')].map((el) => el.textContent?.trim())

    await mount()
    await act(async () => {
      fireEvent.click(q('lanes-view-patchbay') as HTMLButtonElement)
    })
    const rackBefore = await waitFor(() => {
      const el = q('patchbay-rack-root')
      expect(el).not.toBeNull()
      return el
    }, { timeout: 15_000 })
    // No goal has been read yet, so the group's goal tags can only show ids.
    await waitFor(() => {
      expect(goalTags()).toEqual(['g-late', 'g-later'])
    })
    const patchbayReads = graphqlReads('PatchbayRelayQuery')
    expect(workflowsQueryPreparation.value.kind).not.toBe('answered')

    await act(async () => {
      resolveGraphql(planningAnswer())
    })
    await waitFor(() => {
      expect(goalTags()).toEqual(['뒤늦게 도착한 목표', 'g-later'])
    })
    expect(workflowsQueryPreparation.value.kind).toBe('answered')
    expect(container.querySelectorAll('[data-testid="patchbay-rack-root"]')).toHaveLength(1)
    expect(q('patchbay-rack-root')).toBe(rackBefore)
    // The answer of the Lanes query does not make the rack read the patchbay again.
    expect(graphqlReads('PatchbayRelayQuery')).toBe(patchbayReads)

    // A later read of the Lanes query reaches the editor too, and still does not replace it.
    serverGoals = [...serverGoals, jsonGoal('g-later', '새로 읽어 온 목표', 'EXECUTING')]
    await pressRefresh()
    await waitFor(() => {
      expect(goalTags()).toEqual(['뒤늦게 도착한 목표', '새로 읽어 온 목표'])
    })
    expect(q('patchbay-rack-root')).toBe(rackBefore)
    await refreshSettled()
  })

  it('reads the Lanes view from the address and writes it back when the view switch is pressed', async () => {
    stubServer({ patchbay: () => patchbayResponse([], { configuredKeeperNames: ['sangsu'] }) })
    const rack = () => q('patchbay-rack-root')
    const pressed = (view: 'patchbay' | 'flows') => q(`lanes-view-${view}`)?.getAttribute('aria-pressed')

    // A reload or a shared link: the address already names the Patchbay when the page is drawn.
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await mount()
    await waitFor(() => {
      expect(rack()).not.toBeNull()
    })
    expect(pressed('patchbay')).toBe('true')
    expect(pressed('flows')).toBe('false')

    // Picking up a cable starts a patch that is not saved. It is still open after each way of leaving the rack.
    const openPatch = () => (q('patchbay-patch-select') as HTMLSelectElement | null)?.value
    await waitFor(() => {
      expect(q('patchbay-chassis')?.getAttribute('data-loading')).toBe('false')
    })
    expect(openPatch()).toBe('')
    await act(async () => {
      fireEvent.click(q('pb-jack-domain:tasks.out.task_submitted') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(q('pb-jack-keeper:sangsu.in.inbox') as HTMLButtonElement)
    })
    expect(openPatch()).toBe('patch-1')

    await act(async () => {
      fireEvent.click(q('lanes-view-flows') as HTMLButtonElement)
    })
    expect(currentRoute.value.query.view).toBeUndefined()
    expect(window.location.hash).toBe('#/lanes')
    expect(rack()).toBeNull()
    expect(pressed('flows')).toBe('true')

    await act(async () => {
      fireEvent.click(q('lanes-view-patchbay') as HTMLButtonElement)
    })
    expect(window.location.hash).toBe('#/lanes?view=patchbay')
    await waitFor(() => {
      expect(rack()).not.toBeNull()
    })
    expect(openPatch()).toBe('patch-1')

    // The browser's back and forward buttons change the address and tell the router's listener, nothing else.
    const stopRouter = initAPlusRouter()
    try {
      await act(async () => {
        window.location.hash = '#/lanes'
        window.dispatchEvent(new Event('hashchange'))
      })
      expect(rack()).toBeNull()
      expect(pressed('flows')).toBe('true')

      await act(async () => {
        window.location.hash = '#/lanes?view=patchbay'
        window.dispatchEvent(new Event('hashchange'))
      })
      await waitFor(() => {
        expect(rack()).not.toBeNull()
      })
      expect(pressed('patchbay')).toBe('true')
      expect(openPatch()).toBe('patch-1')
    } finally {
      stopRouter()
      forgetUnsavedPatch()
    }
  })

  it('opens just the course number after the live read and never imports lesson recipients or offers a live sheet in practice', async () => {
    const first = heldBack()
    stubServer({ patchbay: async () => {
      await first.passed
      return patchbayResponse([], { configuredKeeperNames: ['workplace'] })
    } })
    navigate(patchbayRecipePath('55'))
    await mount()
    const sheet = () => container.querySelector<HTMLDialogElement>('.pb-sheet-backdrop[aria-label="업무 조합"]')
    expect(sheet()).toBeNull()
    first.open()
    // The selected recipe mounts before the effect that opens the modal.
    const reader = within(await within(container).findByRole('dialog', { name: '업무 조합' }))
    await waitFor(() => expect(q('recipe-55')?.getAttribute('aria-current')).toBe('true'))
    expect(reader.getByRole('link', { name: /강좌로 열기/ }).getAttribute('href')).toBe('#' + patchbayCoursePath('55'))
    fireEvent.click(reader.getByTestId('recipe-configure'))
    const target = reader.getByTestId('recipe-to-0') as HTMLSelectElement
    expect(target.value).toBe('')
    expect([...target.options].map(option => option.value)).toEqual(['', 'keeper:workplace'])
    expect((reader.getByTestId('recipe-apply') as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(reader.getByRole('button', { name: '닫기' }))
    await waitFor(() => expect(sheet()).toBeNull())
    expect(currentRoute.value.query.recipe).toBeUndefined()
    await pressRefresh()
    await refreshSettled()
    expect(sheet()).toBeNull()
    await act(async () => { navigate(patchbayRecipePath('103')) })
    await waitFor(() => expect(q('recipe-103')?.getAttribute('aria-current')).toBe('true'))
    fireEvent.click(q('recipe-configure')!)
    const live = q('recipe-to-0') as HTMLSelectElement
    expect(live.value).toBe('')
    expect([...live.options].map(option => option.value)).toEqual(['', 'keeper:workplace'])
    await act(async () => { navigate(patchbayRecipePath('unregistered')) })
    await waitFor(() => expect(currentRoute.value.query.recipe).toBeUndefined())
    expect(sheet()).toBeNull()
    await act(async () => { navigate(patchbayPracticePath('course-1') + '&recipe=01') })
    await waitFor(() => expect(q('pb-walkthrough-coach')).not.toBeNull())
    expect(sheet()).toBeNull()
    await act(async () => { navigate(patchbayRecipePath('00')) })
    await waitFor(() => expect(q('pb-recipes-open')).not.toBeNull())
    expect(sheet()).toBeNull()
  })

  it('refreshes the wizard with the live Keeper reads and excludes unread or stale activity from quiet choices', async () => {
    let running = false
    let tasksDown = false
    const names = ['coordinator', 'auditor', 'unread']
    stubServer({
      keepers: () => names.map(rosterRow),
      turns: () => running ? turnsAnswer(['coordinator'], ['auditor']) : turnsAnswer(['auditor'], ['coordinator']),
      tasksDown: () => tasksDown,
      patchbay: () => patchbayResponse([], { configuredKeeperNames: names }),
    })
    navigate(patchbayRecipePath('01'))
    await mount()
    const sheet = within(await within(container).findByRole('dialog', { name: '업무 조합' }))
    const click = (id: string) => fireEvent.click(sheet.getByTestId(id))
    const field = () => sheet.getByTestId<HTMLSelectElement>('recipe-to-0')
    const choices = () => Array.from(field().options, option => option.value)
    const refresh = async () => {
      click('recipe-refresh')
      await waitFor(() => expect(q('recipe-refresh')).toHaveProperty('disabled', false))
    }
    click('recipe-wizard')
    click('setup-next')
    fireEvent.click(await sheet.findByTestId('setup-filter-quiet'))
    expect(choices()).toEqual(['', 'keeper:coordinator'])
    fireEvent.change(field(), { target: { value: 'keeper:coordinator' } })
    running = true
    await refresh()
    // The newly busy selection is preserved until the user chooses again.
    expect(field().value).toBe('keeper:coordinator')
    expect(choices()).toContain('keeper:auditor')
    fireEvent.change(field(), { target: { value: '' } })
    expect(choices()).toEqual(['', 'keeper:auditor'])
    tasksDown = true
    await refresh()
    expect(choices()).toEqual([''])
    click('setup-filter-any')
    expect(choices()).toContain('keeper:unread')
    tasksDown = false
    await refresh()
    click('setup-filter-quiet')
    expect(choices()).toEqual(['', 'keeper:auditor'])
  })

  it('keeps practice separate from the editor across first read, refresh, lesson changes and return', async () => {
    const first = heldBack()
    const prior = patchOf('mine', { enabled: false, cables: [
      cableOf('existing', 'domain:tasks.out.task_done', 'group:builders.in.dispatch_one'),
    ] })
    keepUnsavedPatch(prior, true)
    stubServer({ patchbay: async () => {
      await first.passed
      return patchbayResponse([relayPatch('stored')], { groups: [relayGroup('builders', [['maker', 'BUSY']])] })
    } })
    const go = (path: string) => act(async () => { navigate(path) })
    const click = (id: string) => act(async () => { fireEvent.click(q(id) as HTMLButtonElement) })
    const done = () => q('pb-walkthrough-coach')?.getAttribute('data-done')
    navigate(patchbayPracticePath('course-1'))
    await mount()
    expect(q('patchbay-patch-select')).toBeNull()
    expect(unsavedPatch()?.patch).toEqual(prior)
    first.open()
    await waitFor(() => expect(done()).toBe('false'))
    await click('pb-walkthrough-autofill')
    await click('pb-walkthrough-autofill')
    await pressRefresh()
    await refreshSettled()
    expect(q('pb-wt-step-3')?.getAttribute('aria-current')).toBe('step')
    await click('pb-walkthrough-autofill')
    // Neither a review blocked by a busy group nor an unrelated empty pulse completes the lesson.
    const gate = (value: string) => act(async () => {
      fireEvent.change(q('pb-cable-gate-kind') as HTMLSelectElement, { target: { value } })
    })
    await gate('group_has_idle:builders')
    await click('pb-cable-pulse')
    expect(done()).toBe('false')
    await gate('approval_clear')
    await click('pb-cable-pulse')
    expect(q('pb-jack-group:reviewers.in.dispatch_one')?.getAttribute('data-flashing')).toBe('false')
    const trial = q('patchbay-cable-strip')?.querySelector('[role="status"][data-result]')
    expect(trial?.getAttribute('data-result')).toBe('dynamic')
    expect(done()).toBe('false')
    await gate('always_open')
    await click('pb-expand-domain')
    await act(async () => {
      fireEvent.click(q('pb-jack-domain:tasks.out.task_done') as HTMLButtonElement, { shiftKey: true })
    })
    expect(done()).toBe('false')
    await click('pb-walkthrough-autofill')
    expect(done()).toBe('true')
    expect(q('pb-walkthrough-keep')).toBeNull()
    expect(q('patchbay-save-btn')).toBeNull()
    await go(patchbayPracticePath('course-2'))
    await waitFor(() => expect(q('pb-walkthrough-coach')?.getAttribute('data-track-id')).toBe('track-tools-tapout'))
    await click('pb-expand-tools')
    await click('pb-walkthrough-autofill')
    await click('pb-walkthrough-autofill')
    expect(q('pb-wake-CARRY')?.getAttribute('aria-pressed')).toBe('true')
    await click('pb-walkthrough-autofill')
    expect(done()).toBe('true')
    await click('pb-practice-pulse')
    expect(q('pb-jack-group:incident-group.in.dispatch_one')?.getAttribute('data-flashing')).toBe('true')
    expect(q('pb-jack-group:ops-chronicle.in.broadcast')?.getAttribute('data-flashing')).toBe('false')
    expect(q('pb-walkthrough-keep')).toBeNull()
    expect(q('patchbay-save-btn')).toBeNull()
    expect(unsavedPatch()?.patch).toEqual(prior)
    await go(patchbayPracticePath('example'))
    await waitFor(() => expect(done()).toBe('true'))
    expect(q('pb-jack-domain:tasks.out.task_created')).not.toBeNull()
    expect(q('pb-jack-group:builders.out.task_submitted')).not.toBeNull()
    await click('pb-jack-domain:tasks.out.task_created')
    expect(q('patchbay-armed-strip')).toBeNull()
    expect(unsavedPatch()?.patch).toEqual(prior)
    await go(patchbayPath())
    await waitFor(() => expect((q('patchbay-patch-select') as HTMLSelectElement)?.value).toBe('mine'))
    expect(unsavedPatch()?.patch.cables).toEqual(prior.cables)
    forgetUnsavedPatch()
  })

  it('opens the addressed chapter without a rack and follows the book history without editing the stored draft', async () => {
    const prior = patchOf('mine', { enabled: false })
    keepUnsavedPatch(prior, true)
    stubServer({ patchbay: () => patchbayResponse([relayPatch('stored')]) })
    navigate(patchbayManualPath('tools'))
    await mount()
    const reading = () => q('pb-handbook')?.querySelector('article')?.dataset.reading
    await waitFor(() => expect(reading()).toBe('tools'))
    expect(q('patchbay-rack-root')).toBeNull()
    const course = q('pb-handbook')?.querySelector<HTMLAnchorElement>('.pb-book-launch a')
    expect(course?.hash).toBe('#' + patchbayPracticePath('course-2'))
    expect(course?.target).toBe('_blank')
    // The browser journey follows the Markdown link. In happy-dom the sanitizer
    // falls back to plain text, so exercise the same route through the contents.
    await act(async () => { fireEvent.click(q('pb-handbook')!.querySelector('[data-chapter="toml"]')!) })
    await waitFor(() => expect(reading()).toBe('toml'))
    expect(currentRoute.peek().query.chapter).toBe('toml')
    await act(async () => { navigate(patchbayManualPath('missing')) })
    expect(q('pb-handbook')?.querySelector('[role="alert"]')).toBeTruthy()
    await act(async () => { fireEvent.click(q('pb-handbook')!.querySelector('article button')!) })
    expect(reading()).toBe('start')
    await act(async () => { navigate(patchbayManualPath('tools') + '&patch=stored') })
    expect(q('pb-handbook')).toBeNull()
    expect(q('patchbay-rack-root')).toBeNull()
    expect(unsavedPatch()?.patch).toEqual(prior)
    forgetUnsavedPatch()
  })

  it('takes the IT wiring and its card from this server and never falls through to a saved patch on missing or invalid lessons', async () => {
    const id = 'preset-it-studio'
    const template = relayPatch(id, { enabled: false, cables: [
      { from: 'domain:tasks.out.task_cancelled', to: 'group:triage.in.dispatch_one', route: [0, 1] },
      { from: 'group:triage.out.task_submitted', to: 'keeper:coordinator.in.inbox', route: [1, 2] },
      { from: 'tool:masc_board_post.out.succeeded', to: 'addon:telemetry/metrics-probe.in.refresh', route: [0, 1] },
    ] })
    let served: 'with card' | 'without card' | 'none' = 'with card'
    const card = { order: 8, category: 'PIPELINE', shortLabel: '개발 흐름', summary: '작업 제출을 리뷰 그룹에 전달합니다.', outputBinding: null }
    stubServer({ patchbay: () => patchbayResponse([relayPatch(id)], {
      templates: served === 'none' ? [] : [{ templateId: id, patch: template, card: served === 'with card' ? card : null }],
    }) })
    navigate(patchbayPracticePath('it-studio'))
    await mount()
    const source = () => q('pb-jack-domain:tasks.out.task_cancelled')
    await waitFor(() => expect(source()).not.toBeNull())
    // The lesson names its tab for what it is and explains the wiring with the template's own card.
    expect(q('pb-practice-it-studio')?.textContent).toBe('서버 템플릿')
    expect(container.textContent).toContain(`${card.shortLabel} 템플릿의 기본 배선에서는 ${card.summary}`)
    expect(q('pb-jack-group:triage.in.dispatch_one')).not.toBeNull()
    expect(q('pb-jack-group:triage.out.task_submitted')).not.toBeNull()
    expect(q('pb-jack-keeper:coordinator.in.inbox')).not.toBeNull()
    expect(q('pb-jack-tool:masc_board_post.out.succeeded')).not.toBeNull()
    expect(q('pb-jack-addon:telemetry/metrics-probe.in.refresh')).not.toBeNull()
    expect(q('pb-preset-apply')).toBeNull()
    // A template the menu does not list, gone or served without its card, is no lesson.
    for (const next of ['without card', 'none'] as const) {
      served = next
      await pressRefresh()
      await waitFor(() => expect(q('patchbay-error')?.textContent).toBe(`이 서버의 템플릿 메뉴에 ${id}가 없습니다.`))
      expect(source()).toBeNull()
      expect(q('patchbay-patch-select')).toBeNull()
      await refreshSettled()
    }
    served = 'with card'
    await pressRefresh()
    await waitFor(() => expect(source()).not.toBeNull())
    for (const path of [`${patchbayPath()}&practice=unknown`, `${patchbayPracticePath('example')}&patch=${id}`]) {
      await act(async () => { navigate(path) })
      expect(q('patchbay-rack-root')).toBeNull()
      expect(container.querySelector('[role="alert"]')).not.toBeNull()
    }
  })

  it('draws what the rack read as soon as the list is shown again', async () => {
    let patches = [relayPatch('first', { name: '첫 패치' })]
    stubServer({ patchbay: () => patchbayResponse(patches) })
    await mount()
    await waitFor(() => expect(q('lanes-flow-first')).not.toBeNull())

    await act(async () => {
      fireEvent.click(q('lanes-view-patchbay') as HTMLButtonElement)
    })
    patches = [...patches, relayPatch('second', { name: '둘째 패치' })]
    await pressRefresh()
    await waitFor(() => expect(container.querySelector('[data-testid="patchbay-patch-select"] option[value="second"]')).not.toBeNull())

    // The server stops answering: the list still has the rack's read to draw.
    vi.mocked(globalThis.fetch).mockImplementation(async () => new Response('Bad Gateway', { status: 502 }))
    await act(async () => {
      fireEvent.click(q('lanes-view-flows') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(q('lanes-flow-second')).not.toBeNull()
      expect(q('lanes-flows-stale')).not.toBeNull()
    })
    expect(q('lanes-flow-first')).not.toBeNull()
    await refreshSettled()
  })

  it('focuses the quick filter with /, ignores editable/IME/modal contexts, narrows Keeper cards and Flow rows, and clears/blurs on Escape', async () => {
    const tenKeepers = Array.from({ length: 9 }, (_, i) => rosterRow(`worker-${i + 1}`))
    stubServer({
      keepers: () => [
        { ...rosterRow('alpha'), attention: { state: 'blocked', summary: 'token expired' } } as unknown as ReturnType<typeof rosterRow>,
        ...tenKeepers,
      ],
      tasks: () => [
        { id: 't-alpha', title: '인증 갱신 점검', status: 'InProgress', priority: 2, assignee: 'alpha', goal_id: null },
        ...tenKeepers.map((k, i) => ({
          id: `t-${i + 1}`,
          title: i === 8 ? '특수 검색 대상' : `일반 작업 ${i + 1}`,
          status: 'InProgress',
          priority: 2,
          assignee: k.name,
          goal_id: null,
        })),
      ],
      patchbay: () => patchbayResponse([
        relayPatch('handoff', {
          name: '리뷰 넘겨주기',
          stages: [[['domain:tasks', 'TASKS']], [['keeper:alpha', 'KEEPER']]],
          cables: [{ from: TASKS_TO_KEEPER[0], to: 'keeper:alpha.in.inbox', route: [0, 1] }],
        }),
        relayPatch('night', { name: '야간 백업', enabled: false }),
      ]),
    })
    await mount()
    await waitFor(() => {
      expect(q('lanes-filter-input')).not.toBeNull()
      expect(q('lanes-flow-handoff')).not.toBeNull()
    })
    const input = q('lanes-filter-input') as HTMLInputElement
    expect(q('lanes-filter-count')?.textContent).toBe('Keeper 10 · 흐름 2')
    // Collapsed by default to 8 Keeper cards.
    expect(container.querySelectorAll('.ln-spot-card')).toHaveLength(8)

    // IME composing `/` does not steal focus.
    const imeSlash = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true, isComposing: true })
    window.dispatchEvent(imeSlash)
    expect(imeSlash.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(input)

    // Open modal dialog blocks `/`.
    const modal = document.createElement('div')
    modal.setAttribute('role', 'dialog')
    modal.setAttribute('aria-modal', 'true')
    document.body.appendChild(modal)
    const modalSlash = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    window.dispatchEvent(modalSlash)
    expect(modalSlash.defaultPrevented).toBe(false)
    expect(document.activeElement).not.toBe(input)
    modal.remove()

    // Unmodified `/` focuses and selects the filter input.
    const slash = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    window.dispatchEvent(slash)
    expect(slash.defaultPrevented).toBe(true)
    expect(document.activeElement).toBe(input)

    // `/` while already inside an editable control is ignored.
    const innerSlash = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    input.dispatchEvent(innerSlash)
    expect(innerSlash.defaultPrevented).toBe(false)

    // Filtering bypasses the 8-card collapse and finds the 10th Keeper by taskSummaryText.
    await act(async () => {
      fireEvent.input(input, { target: { value: '특수 검색' } })
    })
    expect(q('lanes-spotlight-card-worker-9')).not.toBeNull()
    expect(container.querySelectorAll('.ln-spot-card')).toHaveLength(1)
    expect(q('lanes-spotlight-toggle')).toBeNull()
    expect(q('lanes-flows-no-match')?.textContent).toBe('조건에 맞는 흐름이 없습니다.')
    expect(q('lanes-filter-count')?.textContent).toBe('Keeper 1 / 10 · 흐름 0 / 2')

    // Filtering by station name keeps the matching enabled flow row; no Keeper matches -> honest copy.
    await act(async () => {
      fireEvent.input(input, { target: { value: 'no-such-item-xyz' } })
    })
    expect(q('lanes-keepers-no-match')?.textContent).toBe('조건에 맞는 Keeper가 없습니다.')
    expect(q('lanes-flows-no-match')?.textContent).toBe('조건에 맞는 흐름이 없습니다.')

    // Filtering for a switched-off patch auto-opens the off fold.
    await act(async () => {
      fireEvent.input(input, { target: { value: '야간 백업' } })
    })
    expect(q('lanes-flows-off')?.hasAttribute('open')).toBe(true)
    expect(q('lanes-flow-night')).not.toBeNull()
    expect(q('lanes-filter-count')?.textContent).toBe('Keeper 0 / 10 · 흐름 1 / 2')

    // Escape clears the query and blurs the input.
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Escape' })
    })
    expect(input.value).toBe('')
    expect(document.activeElement).not.toBe(input)
    expect(container.querySelectorAll('.ln-spot-card')).toHaveLength(8)
  })

  it('traverses Keeper cards and active Flow rows with IME-safe KeyJ/KeyK + Enter and handles nested card/button clicks', async () => {
    stubServer({
      keepers: () => [
        { ...rosterRow('alpha'), attention: { state: 'blocked', summary: 'auth expired' } } as unknown as ReturnType<typeof rosterRow>,
      ],
      tasks: () => [
        { id: 't-1', title: '오류 확인', status: 'InProgress', priority: 2, assignee: 'alpha', goal_id: null },
      ],
      patchbay: () => patchbayResponse([
        relayPatch('handoff', {
          name: '리뷰 흐름',
          stages: [[['domain:tasks', 'TASKS']], [['keeper:alpha', 'KEEPER']]],
          cables: [{ from: TASKS_TO_KEEPER[0], to: 'keeper:alpha.in.inbox', route: [0, 1] }],
        }),
      ]),
    })
    await mount()
    await waitFor(() => {
      expect(q('lanes-spotlight-card-alpha')).not.toBeNull()
      expect(q('lanes-flow-handoff')).not.toBeNull()
    })

    // IME KeyJ is ignored.
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ', bubbles: true, cancelable: true, isComposing: true }))
    })
    expect(container.querySelector('[data-kbd-cursor="true"]')).toBeNull()

    // KeyJ inside a tablist is ignored.
    const tablist = document.createElement('div')
    tablist.setAttribute('role', 'tablist')
    const tab = document.createElement('button')
    tab.setAttribute('role', 'tab')
    tablist.appendChild(tab)
    document.body.appendChild(tablist)
    await act(async () => {
      tab.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true, cancelable: true }))
    })
    expect(container.querySelector('[data-kbd-cursor="true"]')).toBeNull()
    tablist.remove()

    // KeyJ moves to Keeper card; KeyJ again moves to Flow row; KeyK steps back to Keeper card.
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ', bubbles: true, cancelable: true }))
    })
    expect(q('lanes-spotlight-card-alpha')?.getAttribute('data-kbd-cursor')).toBe('true')

    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true, cancelable: true }))
    })
    expect(q('lanes-flow-handoff')?.getAttribute('data-kbd-cursor')).toBe('true')

    // Pressing Enter while focused on a nested interactive button does NOT trigger row navigation.
    const faultBtn = q('lanes-spotlight-fault-alpha') as HTMLButtonElement
    await act(async () => {
      faultBtn.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    })
    expect(currentRoute.value.path).toBe(ROUTE.lanes)

    // Clicking nested `!` fault button opens Pulse instead of Keeper chat.
    await act(async () => {
      fireEvent.click(faultBtn)
    })
    expect(currentRoute.value.path).toBe(ROUTE.pulse)

    // Return to Lanes and click Keeper card body -> opens Keeper chat.
    await act(async () => { navigate(ROUTE.lanes) })
    await waitFor(() => expect(q('lanes-spotlight-card-alpha')).not.toBeNull())
    await act(async () => {
      fireEvent.click(q('lanes-spotlight-card-alpha')!.querySelector('.ln-spot-name')!)
    })
    expect(currentRoute.value.path).toBe(keeperPath('alpha', 'chat'))

    // Return to Lanes, press KeyJ (Keeper) -> KeyJ (Flow) -> Enter -> opens patchbay with patch id.
    await act(async () => { navigate(ROUTE.lanes) })
    await waitFor(() => expect(q('lanes-flow-handoff')).not.toBeNull())
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true, cancelable: true }))
    })
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'j', bubbles: true, cancelable: true }))
    })
    await act(async () => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    })
    expect(currentRoute.value.path).toBe(ROUTE.lanes)
    expect(currentRoute.value.query).toEqual({ view: 'patchbay', patch: 'handoff' })
  })
})

describe('LookRoomLoadBoundary', () => {
  class ParentBoundary extends Component<
    { readonly onCatch: (error: Error) => void; readonly children?: ReactNode },
    { readonly error: Error | null }
  > {
    override state: { readonly error: Error | null } = { error: null }
    static getDerivedStateFromError(error: Error): { readonly error: Error } {
      return { error }
    }
    override componentDidCatch(error: Error): void {
      this.props.onCatch(error)
    }
    override render() {
      if (this.state.error) return h('div', { 'data-testid': 'parent-caught' }, this.state.error.message)
      return this.props.children
    }
  }

  it('routes CodeLoadError to onCodeLoadError without tripping the parent workspace boundary', () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {})
    const onCodeLoadError = vi.fn()
    const onParentCatch = vi.fn()
    const BrokenChunk = (): never => {
      throw new CodeLoadError(new Error('404 look-room.js'))
    }
    const { queryByTestId, unmount } = render(
      h(
        ParentBoundary,
        { onCatch: onParentCatch },
        h(LookRoomLoadBoundary, { look: 'glass', onCodeLoadError }, h(BrokenChunk, null)),
      ),
    )
    try {
      expect(onCodeLoadError).toHaveBeenCalledTimes(1)
      expect(onParentCatch).not.toHaveBeenCalled()
      expect(queryByTestId('parent-caught')).toBeNull()
    } finally {
      unmount()
      consoleError.mockRestore()
    }
  })

  it('propagates non-load render exceptions to the parent workspace boundary instead of mapping them to files failure', () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {})
    const onCodeLoadError = vi.fn()
    const onParentCatch = vi.fn()
    const BrokenRender = (): never => {
      throw new Error('unexpected render failure')
    }
    const { getByTestId, unmount } = render(
      h(
        ParentBoundary,
        { onCatch: onParentCatch },
        h(LookRoomLoadBoundary, { look: 'glass', onCodeLoadError }, h(BrokenRender, null)),
      ),
    )
    try {
      expect(onCodeLoadError).not.toHaveBeenCalled()
      expect(onParentCatch).toHaveBeenCalledTimes(1)
      expect(getByTestId('parent-caught').textContent).toBe('unexpected render failure')
    } finally {
      unmount()
      consoleError.mockRestore()
    }
  })
})
