// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { forgetUnsavedPatch } from './patchbay-drafts'
import * as observer from '../../core/observer'
import { markViewSnapshot, resetObserverStateForTests, viewProvenance } from '../../core/observer'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { entityPath, keeperPath, ROUTE } from '../../routes/paths'
import { currentRoute, initAPlusRouter, navigate, resetRouterForTests } from '../../routes/router'
import { shellToasts } from '../../shell/shell-state'
import { observedAbsent, observedValue } from '../../core/resource-cache'
import type { KeeperRosterItem } from '../keepers/types'
import { rackOf } from '../runtime/addon-rack'
import { decodeSubscriptionConfig, SUBSCRIPTIONS_PATH } from '../runtime/addon-subscriptions'
import type { LaneAddonDeclaration, LaneAddonInstanceRow } from '../runtime/types'
import { decodeSchedulesResponse, type ScheduleRow } from '../work/schedule-observation'
import type { GoalItem, TaskItem } from '../work/types'
import {
  buildWorkflowLanes,
  classifyNonUrgentKeeperActivity,
  countTaskDrives,
  foldSchedules,
  matchesLaneLens,
  keeperActivity,
  laneActivity,
  laneAwaitsReview,
  laneTaskSummary,
  matchesLaneQuery,
  scheduleDrive,
  shortRuntimeLabel,
  taskDrive,
  taskDriveSummary,
  turnViewOf,
} from './lanes-model'
import { preloadLanesSubroute } from './index'
import { LanesComposer } from './lanes-composer'
import { addonAct, keeperFaultLight, scheduleUntilText, subscriptionLamp } from './module-lamps'
import { resetAiCoverSessionForTest } from './lane-head-tile'
import {
  LANE_ARCHETYPE_META,
  LANE_HEAD_OVERRIDES_STORAGE_KEY,
  laneMemberKeys,
  loadLaneHeadOverrides,
  resolveWorkflowLaneIdentity,
  saveLaneHeadOverrides,
  withLaneHeadPick,
  type LaneHeadOverrideMap,
} from './lane-identity'
import { laneReachOf, patchTouchesLane, patchWiringOf } from './lane-patch-reach'
import { laneBlockerChip, WorkflowsTab } from './workflows-tab'
import {
  WORKFLOWS_GRAPHQL_KEY,
  WORKFLOWS_GRAPHQL_TOPICS,
  resetWorkflowsTabReadsForTest,
  workflowsQueryPreparation,
  workflowsTabOperation,
} from './workflows-tab-reads'

const AUTH_METHODS = { google: false, github: false, local_operator: true } as const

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

function planningResponse(
  planning: unknown,
  mcpClients: {
    readonly readFailures?: readonly string[]
    readonly clients?: ReadonlyArray<{ readonly id?: string; readonly name: string; readonly status: string }>
  } = {},
): Response {
  return jsonResponse({
    data: {
      planning,
      mcpClients: {
        readFailures: mcpClients.readFailures ?? [],
        clients: (mcpClients.clients ?? []).map((c) => ({
          id: c.id ?? btoa(`McpClient:${c.name}`),
          name: c.name,
          status: c.status,
        })),
      },
    },
  })
}

function makeKeeper(name: string, over: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name,
    status: 'active',
    phase: 'ready',
    health: 'ok',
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
    linkedTaskCount: observedAbsent(),
    linkedTasks: [],
    pendingApprovalCount: null,
    activity: { kind: 'unavailable', detail: null },
    createdAt: null,
    updatedAt: null,
  }
}

function makeTask(id: string, title: string, status: TaskItem['status'], assignee: string | null, goalId: string | null): TaskItem {
  return {
    id,
    title,
    description: null,
    priority: 2,
    status,
    assignee,
    goalId,
    verificationId: null,
    createdAt: null,
    updatedAt: null,
    cancelledBy: null,
    cancelReason: null,
    unansweredRejection: null,
    handoff: { kind: 'absent' },
  }
}

function makeSchedule(id: string, definition: ScheduleRow['definition'], status: ScheduleRow['status'] = 'scheduled'): ScheduleRow {
  return {
    scheduleId: id,
    scheduleInstanceId: `${id}-i1`,
    status,
    dueAt: '2026-12-07T07:00:00.000Z',
    nextDueAt: '2026-12-07T07:00:00.000Z',
    nextDueUnix: 1796626800,
    requestedAt: null,
    requestedBy: null,
    createdAt: null,
    editedAt: null,
    expiresAt: null,
    expiresAtUnix: null,
    cancellation: null,
    recurrence: 'interval',
    repeat: { kind: 'interval', seconds: 600 },
    definition,
    keeperName: definition?.kind === 'keeper' ? definition.keeper : null,
    target: null,
    summary: null,
    message: null,
    action: null,
    lastWake: null,
    queueStatus: null,
    hold: null,
  }
}

function makeRack(entries: Array<{ id: string; run: string; outputs?: string[]; upstream?: string }>) {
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
    phase: { kind: 'attached' },
    observation_seq: 4,
    rows_count: 10,
    action_schema: null,
    configuration: { id: e.id, source_path: `/cfg/${e.id}.toml`, revision: `rev-${e.id}` },
    binding: {
      sources: e.upstream
        ? [{ kind: 'lane_output', source_id: 'up', installation_id: e.upstream, selection: 'latest_completed' }]
        : [],
    },
    visibility: { kind: 'shared' },
    package: {
      outputs: Object.fromEntries((e.outputs ?? ['changes']).map((o) => [o, {}])),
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

interface RelayCableAnswer {
  readonly wake?: 'NOW' | 'AT_TICK' | 'CARRY'
  readonly whenFilter?: string
  readonly fromJackProduced?: boolean
  readonly lastSubjectKey?: string
  readonly lastFiredAt?: number
}

const NO_MODULE_IDS = { name: null, runId: null, installationId: null }

/**
 * What the stubbed server answers for the source of each jack the fixtures use: its module and its event.
 * A fixture with another jack states the answer here; nothing reads the jack to guess it.
 */
const FIXTURE_SOURCES: Readonly<Record<string, { readonly module: object; readonly port: string }>> = {
  'domain:tasks.out.task_submitted': { module: { ...NO_MODULE_IDS, kind: 'TASKS' }, port: 'TASK_SUBMITTED' },
  'domain:tasks.out.task_created': { module: { ...NO_MODULE_IDS, kind: 'TASKS' }, port: 'TASK_CREATED' },
  'goal:g-1.out.executing': { module: { ...NO_MODULE_IDS, kind: 'GOAL', name: 'g-1' }, port: 'GOAL_EXECUTING' },
  'goal:g-1.out.completed': { module: { ...NO_MODULE_IDS, kind: 'GOAL', name: 'g-1' }, port: 'GOAL_COMPLETED' },
  'keeper:k-solo.out.verdict_approved': { module: { ...NO_MODULE_IDS, kind: 'KEEPER', name: 'k-solo' }, port: 'VERDICT_APPROVED' },
}

/** The same for the sink of each jack the fixtures use. */
const FIXTURE_SINKS: Readonly<Record<string, { readonly module: object }>> = {
  'keeper:k-solo.in.inbox': { module: { ...NO_MODULE_IDS, kind: 'KEEPER', name: 'k-solo' } },
  'keeper:k-solo-2.in.inbox': { module: { ...NO_MODULE_IDS, kind: 'KEEPER', name: 'k-solo-2' } },
  'keeper:k-wired.in.inbox': { module: { ...NO_MODULE_IDS, kind: 'KEEPER', name: 'k-wired' } },
  'group:makers.in.dispatch_one': { module: { ...NO_MODULE_IDS, kind: 'GROUP', name: 'makers' } },
}

function fixtureEnd<E>(table: Readonly<Record<string, E>>, jack: string): E {
  const end = table[jack]
  if (end === undefined) throw new Error(`The fixture tables hold no server answer for the jack ${jack}`)
  return end
}

/** A patch as `PatchbayRelayPatch_patch` and the list's own read see it, with one cable per pair. */
function relayPatch(
  id: string,
  over: {
    readonly enabled?: boolean
    readonly archetype?: 'GOAL' | 'PIPELINE' | 'WATCH' | 'SOLO' | null
    /** A cable as its two jacks, and what the server answers about it when that differs from a cable that may ring and never fired. */
    readonly cables: ReadonlyArray<readonly [string, string, RelayCableAnswer?]>
  },
) {
  return {
    id,
    name: `패치 ${id}`,
    description: '',
    enabled: over.enabled ?? true,
    operatorAuthority: false,
    archetype: over.archetype ?? null,
    cover: null,
    mounted: [],
    bays: [],
    toml: `[patch]\nname = "패치 ${id}"\n`,
    utilities: [],
    cables: over.cables.map(([fromJack, toJack, answer], i) => ({
      id: `c-${i}`,
      fromJack,
      fromJackProduced: answer?.fromJackProduced ?? true,
      toJack,
      from: fixtureEnd(FIXTURE_SOURCES, fromJack),
      to: fixtureEnd(FIXTURE_SINKS, toJack),
      wake: answer?.wake ?? 'NOW',
      whenFilter: answer?.whenFilter ?? 'any',
      excludeActor: false,
      gate: null,
      lastDigest: null,
      lastSubjectKey: answer?.lastSubjectKey ?? null,
      lastFiredAt: answer?.lastFiredAt ?? null,
    })),
    inserts: [],
  }
}

/** How many GraphQL requests the stubbed server got for `queryName`. */
function graphqlReads(queryName: string): number {
  return vi.mocked(globalThis.fetch).mock.calls.filter(([input, init]) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    return url.startsWith('/graphql') && `${url} ${typeof init?.body === 'string' ? init.body : ''}`.includes(queryName)
  }).length
}

type PatchListAnswer = readonly ReturnType<typeof relayPatch>[] | 'unreadable'
type RefusedPatchFile = { readonly idOrFile: string; readonly reason: string }
/** What the stubbed server answers the list's read of the patches with. */
interface ListPatchbayAnswer {
  readonly aiCoverAvailable: boolean
  readonly refusedPatches: readonly RefusedPatchFile[]
  readonly patches: readonly ReturnType<typeof relayPatch>[]
  readonly state: { readonly __typename: string }
}

/**
 * A server with one Keeper `k-solo` holding one Task: the list draws a single lane for it, moving while the
 * Task is in progress and quiet while it waits (`todo`).
 */
function stubSingleKeeperLaneServer(server: {
  /** Answers each read of the patches, the list's and the rack's; a function answers each read anew. */
  readonly patches?: PatchListAnswer | (() => PatchListAnswer)
  /** The patch files the list's read reports as refused. */
  readonly listRefused?: readonly RefusedPatchFile[]
  /** The patch files the rack's read reports as refused. */
  readonly rackRefused?: readonly RefusedPatchFile[]
  readonly taskStatus?: 'in_progress' | 'todo'
  /** Whether each read of the schedule ledger answers; a ledger that does not answer warns above the list. */
  readonly scheduleAnswers?: () => boolean
  /** The Goal the Task serves at each read; the Goal list then holds that Goal. */
  readonly taskGoalId?: () => string | null
  /** The phase of that Goal; it executes when absent. */
  readonly goalPhase?: 'EXECUTING' | 'BLOCKED'
  /** Keepers beside `k-solo` that hold no Task, schedule or turn. */
  readonly idleKeepers?: readonly { readonly name: string; readonly group?: string }[]
  /** Why the server could not read what the cables last fired for; it read the record when absent. */
  readonly firingsUnreadable?: string
  /**
   * The list's read of the patches answers only after this settles. Given a function, it is asked for each
   * read by its number, counted from 1. The answer held is the one the server had when the read came.
   */
  readonly listPatchReadGate?: Promise<void> | ((read: number) => Promise<void> | undefined)
  /** Changes the answer to the list's read before it is sent, to answer what a later server might. */
  readonly rewriteListAnswer?: (patchbay: ListPatchbayAnswer) => unknown
} = {}): void {
  const readPatches = (): PatchListAnswer => {
    const answer = server.patches ?? []
    return typeof answer === 'function' ? answer() : answer
  }
  const refusedOf = (files: readonly RefusedPatchFile[] | undefined) => (files ?? []).map((file) => ({ ...file }))
  let listReads = 0
  vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
    const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
    if (url.startsWith('/graphql')) {
      const bodyText = typeof init?.body === 'string' ? init.body : ''
      const asked = `${url} ${bodyText}`
      if (asked.includes('LanesPatchLinksQuery')) {
        listReads += 1
        const patches = readPatches()
        const gate = server.listPatchReadGate
        await (typeof gate === 'function' ? gate(listReads) : gate)
        if (patches === 'unreadable') return jsonResponse({ error: 'patch store unavailable' }, 503)
        const state = server.firingsUnreadable === undefined
          ? { __typename: 'PatchbayStateLoaded', loaded: true }
          : { __typename: 'PatchbayStateUnreadable', detail: server.firingsUnreadable }
        const patchbay: ListPatchbayAnswer = { aiCoverAvailable: false, refusedPatches: refusedOf(server.listRefused), patches, state }
        return jsonResponse({ data: { patchbay: server.rewriteListAnswer?.(patchbay) ?? patchbay } })
      }
      if (asked.includes('PatchbayRelayQuery')) {
        const patches = readPatches()
        if (patches === 'unreadable') return jsonResponse({ error: 'patch store unavailable' }, 503)
        return jsonResponse({
          data: {
            patchbay: {
              groups: [],
              refusedGroups: [],
              unresolvedKeepers: [],
              patches,
              // The rack's query also reads why a file was refused.
              refusedPatches: refusedOf(server.rackRefused).map((file) => ({ ...file, detail: '' })),
              templates: [],
              refusedTemplates: [],
              availableTools: [],
              availableAddons: [],
              outJacks: [],
              goalThroughput: {
                linkedGoalIds: [],
              },
              state: { __typename: 'PatchbayStateLoaded', loaded: true },
              configuredKeeperNames: [],
              aiCoverAvailable: false,
            },
          },
        })
      }
      const goalId = server.taskGoalId?.() ?? null
      return planningResponse({ __typename: 'PlanningSnapshot', goals: goalId === null ? [] : [jsonGoal(goalId, '출시', server.goalPhase ?? 'EXECUTING')] })
    }
    if (url === '/api/v1/agents') return jsonResponse({ ok: true, data: { agents: [] } })
    if (url === '/api/v1/lane-addons') {
      return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
    }
    if (url === SUBSCRIPTIONS_PATH) {
      return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
    }
    if (url.startsWith('/api/v1/dashboard/execution')) {
      const goalId = server.taskGoalId?.() ?? null
      return jsonResponse({ tasks: [{ id: 't-1', title: 'Ship', priority: 1, status: server.taskStatus ?? 'in_progress', assignee: 'k-solo', goal_id: goalId }] })
    }
    if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
      if (server.scheduleAnswers !== undefined && !server.scheduleAnswers()) {
        return jsonResponse({ error: 'schedule store unavailable' }, 503)
      }
      return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
    }
    if (url.startsWith('/api/v1/gate/keepers')) {
      return jsonResponse({
        keepers: [{ name: 'k-solo' }, ...(server.idleKeepers ?? [])].map((keeper) => ({
          status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1',
          ...keeper,
        })),
      })
    }
    if (url.includes('/turns')) return jsonResponse({ keepers: [] })
    return jsonResponse({})
  })
}

describe('buildWorkflowLanes (loose connected-component model)', () => {
  it('groups full [Schedule -> Addon -> Keeper -> Task -> Goal] and standalone pieces without tight coupling', () => {
    const rack = makeRack([
      { id: 'observer', run: 'deploy', outputs: ['diff'] },
      { id: 'stats', run: 'deploy', outputs: ['summary'], upstream: 'observer' },
      { id: 'solo-sensor', run: 'sensor-only', outputs: ['frames'] },
    ])
    const subscriptions = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml',
      source_revision: 'rev-sub',
      subscriptions: [
        { keeper_name: 'builder', run_id: 'deploy', installation_id: 'stats', output_id: 'summary', wake: true },
      ],
      reader_states: [
        {
          subscription: { keeper_name: 'builder', run_id: 'deploy', installation_id: 'stats', output_id: 'summary', wake: true },
          instance_id: 'w-stats',
          after_sequence: 2,
          latest_sequence: 4,
          new_observations: true,
          replaced: false,
        },
      ],
    })

    const snap = buildWorkflowLanes({
      rack,
      subscriptions,
      schedules: [
        makeSchedule('s-lane', { kind: 'lane', installation: 'observer', action: {} }, 'running'),
        makeSchedule('s-addonless', { kind: 'keeper', keeper: 'writer', message: 'draft', title: '연재 스케줄', urgency: null, delivery: null, watch: null }),
      ],
      keepers: [
        makeKeeper('builder'),
        makeKeeper('writer'),
        makeKeeper('solo-worker'),
        makeKeeper('idle-keeper'),
      ],
      goals: [
        makeGoal('g-deploy', '스토어 배포 검증', 'Awaiting_confirmation'),
        makeGoal('g-novel', '연작 소설 3화', 'Executing'),
        makeGoal('g-unassigned', '새 연구 주제 발굴', 'Executing'),
      ],
      tasks: [
        makeTask('t1', 'Diff 분석', 'Done', 'builder', 'g-deploy'),
        makeTask('t2', 'E2E 확인', 'AwaitingVerification', 'builder', 'g-deploy'),
        makeTask('t3', '미할당 후속 확인', 'Todo', null, 'g-deploy'),
        makeTask('t4', '초고 작성', 'InProgress', 'writer', 'g-novel'),
        makeTask('t5', '독립 정리', 'InProgress', 'solo-worker', null),
      ],
    })

    expect(snap.lanes.map((l) => l.title)).toEqual([
      '스토어 배포 검증',
      '연작 소설 3화',
      'solo-worker 작업 흐름',
      '묶음 · sensor-only',
    ])
    const deployLane = snap.lanes[0]!
    expect(deployLane.modules.map((m) => m.id)).toEqual(['observer', 'stats'])
    expect(deployLane.schedules.map((s) => s.scheduleId)).toEqual(['s-lane'])
    expect(deployLane.keepers.map((k) => k.name)).toEqual(['builder'])
    expect(deployLane.taskCounts).toEqual({ total: 3, todo: 1, inProgress: 0, awaitingVerification: 1, done: 1 })
    expect(deployLane.stageActivity).toEqual({
      triggerActive: true,
      addonActive: true,
      keeperActive: false,
      goalAttention: true,
    })

    const novelLane = snap.lanes[1]!
    expect(novelLane.modules).toHaveLength(0)
    expect(novelLane.schedules.map((s) => s.scheduleId)).toEqual(['s-addonless'])

    expect(snap.unassignedGoals.map((g) => g.id)).toEqual(['g-unassigned'])
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['idle-keeper'])
    expect(snap.summary.attentionGoalCount).toBe(1)
  })

  it('joins cross-Keeper directives and goalless groups without collapsing distinct Goals, hides wired detached corpses, and orders Spotlight', () => {
    expect(shortRuntimeLabel('zai.glm-5_a1b2c3d4')).toBe('glm-5')
    expect(shortRuntimeLabel('openai.gpt-5.4')).toBe('gpt-5.4')
    expect(shortRuntimeLabel('claude-3.5-sonnet')).toBe('claude-3.5-sonnet')
    expect(shortRuntimeLabel('unassigned')).toBeNull()

    const detachedBase: LaneAddonInstanceRow = {
      instance_id: 'old-probe-1',
      addon_id: 'probe',
      title: 'Old Detached Probe',
      revision: 'r1',
      incarnation: 'i1',
      run_id: 'probe-run',
      runtime_presence: 'live',
      phase: { kind: 'detached' },
      observation_seq: 1,
      rows_count: 0,
      action_schema: null,
      configuration: { id: 'old-probe-up', source_path: '/cfg/old.toml', revision: 'r1' },
      binding: { sources: [] },
      visibility: { kind: 'shared' },
      package: {
        outputs: { out: {} },
        exported_tools: [],
        contributions: ['observe'],
        refresh_policy: 'every_hint',
        model_access: 'disabled',
      },
    }
    const detachedConsumer: LaneAddonInstanceRow = {
      ...detachedBase,
      instance_id: 'old-probe-2',
      title: 'Old Detached Consumer',
      configuration: null,
      binding: {
        sources: [{ kind: 'lane_output', source_id: 'up', installation_id: 'old-probe-up', selection: 'latest_completed' }],
      },
    }
    // `rackOf` already excludes undeclared `retained` rows; `buildWorkflowLanes` excludes
    // undeclared `live` records in `detached` phase even when wired to each other.
    const rack = rackOf(
      {
        configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] },
        instances: [
          detachedBase,
          detachedConsumer,
          { ...detachedBase, instance_id: 'old-probe-retained', runtime_presence: 'retained' },
        ],
        rows: [],
        coverage: [],
      },
      [],
    )

    const directive: ScheduleRow = {
      ...makeSchedule('s-dir', {
        kind: 'keeper',
        keeper: 'wkbl-growth',
        message: 'check metrics',
        title: '성장 지표 점검 지령',
        urgency: null,
        delivery: null,
        watch: null,
      }),
      requestedBy: 'wkbl-web-leader',
      requestedByKind: 'automated_actor',
    }
    const humanCollision: ScheduleRow = {
      ...makeSchedule('s-human', {
        kind: 'keeper',
        keeper: 'solo-a',
        message: 'manual ping',
        title: '운영자 예약',
        urgency: null,
        delivery: null,
        watch: null,
      }),
      requestedBy: 'wkbl-idle',
      requestedByKind: 'human_operator',
    }

    const snap = buildWorkflowLanes({
      rack,
      subscriptions: null,
      schedules: [directive, humanCollision],
      keepers: [
        makeKeeper('wkbl-web-leader', { group: 'wkbl', runtime_id: 'anthropic.claude-sonnet-4_1234abcd' }),
        makeKeeper('wkbl-growth', {
          group: 'wkbl',
          active_turn: {
            lane: 'main',
            started_at_unix: 1000,
            preview: {
              status_text: '실행 중',
              activity: 'tool',
              open_activities: [{
                kind: 'tool',
                tool_use_id: 'tu-1',
                name: 'bash',
                stage: 'executing',
                started_at_unix: 1000,
                since_unix: 1000,
                cohort: null,
                reach: 'sandbox',
              }],
              preparation: null,
              work_context: { task_id: 'task-4436', start_reasons: ['scheduled_automation_due'] },
              text_tail: 'checking\n  funnel',
              last_tool: 'bash',
              last_failure: null, runtime_id: null,
              updated_at_unix: 1005,
              revision: 1,
            },
          },
        }),
        makeKeeper('wkbl-front', { group: 'wkbl' }),
        makeKeeper('wkbl-idle', { group: 'wkbl' }),
        makeKeeper('solo-a'),
        makeKeeper('broken-keeper', { health: 'failing', runtime_blocker_summary: 'provider auth expired' }),
        makeKeeper('offline-queued', {
          keepalive_running: false,
          health: 'offline',
          phase: 'offline',
          waiting_summary: {
            state: 'waiting',
            count: 2,
            state_holding_count: 2,
            primary_reason: '예약 작업 도래',
            due_at: null,
            heads: [
              { source: 'schedule', what: '미래 예약', next_action: 'wait_until_due', due_at: null },
              { source: 'schedule', what: '일일 점검 도래', next_action: 'operator_start_keeper', due_at: null },
            ],
          },
        }),
      ],
      goals: [],
      tasks: [
        makeTask('task-4436', '퍼널 지표 분석', 'InProgress', 'wkbl-growth', null),
        makeTask('task-4437', '랜딩 QA', 'Claimed', 'wkbl-front', null),
        makeTask('task-ext-1', '외부 PR 리뷰', 'InProgress', 'claude-069f6a65', null),
      ],
    })

    // Both wired live-detached corpses are excluded (retained corpse already filtered by rackOf).
    expect(snap.summary.hiddenAddonCount).toBe(2)
    expect(snap.lanes.some((l) => l.title.includes('probe'))).toBe(false)

    // Human operator matching a Keeper name does not create a cross-Keeper directive or wake wkbl-idle.
    const soloLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'solo-a'))!
    expect(soloLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBeNull()

    const wkblLane = snap.lanes.find((l) => l.groups.includes('wkbl'))!
    expect(wkblLane.title).toBe('wkbl 그룹 흐름')
    expect(wkblLane.keepers.map((k) => k.name)).toEqual(['wkbl-growth', 'wkbl-front', 'wkbl-web-leader'])
    const growthNode = wkblLane.keepers.find((k) => k.name === 'wkbl-growth')!
    const leaderNode = wkblLane.keepers.find((k) => k.name === 'wkbl-web-leader')!
    expect(growthNode.inboundSchedules[0]?.directedByKeeper).toBe('wkbl-web-leader')
    expect(growthNode.activeReachLabel).toBe('샌드박스')
    expect(growthNode.turnStartReasons).toEqual(['예약 작업 도래'])
    expect(growthNode.turnTextTail).toBe('checking funnel')
    expect(leaderNode.outboundDirectives[0]?.toKeeper).toBe('wkbl-growth')

    // An idle group member stays idle; failing & queued Keepers do not disappear into idleKeepers.
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['wkbl-idle'])

    // External coding session is classified accurately.
    const extLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'claude-069f6a65'))!
    expect(extLane.keepers[0]!.actorKind).toBe('external_agent')

    // Spotlight priority: running -> failing -> needs_start -> working (alpha tie-break).
    expect(snap.spotlight.map((s) => [s.name, s.statusKind])).toEqual([
      ['wkbl-growth', 'running'],
      ['broken-keeper', 'failing'],
      ['offline-queued', 'needs_start'],
      ['claude-069f6a65', 'working'],
      ['wkbl-front', 'working'],
    ])
    // Non-wait_until_due waiting head is prioritized first.
    const offlineLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'offline-queued'))!
    expect(offlineLane.keepers[0]!.waitingHeads[0]?.next_action).toBe('operator_start_keeper')
  })

  it('names the blocker on running+failing lanes, keeps distinct group Goals separate, honors rosterKnown, and handles waiting_summary edge cases', () => {
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [
        makeSchedule('s-unlisted', {
          kind: 'keeper',
          keeper: 'ghost-keeper',
          message: 'ping',
          title: '유령 예약',
          urgency: null,
          delivery: null,
          watch: null,
        }),
      ],
      keepers: [
        makeKeeper('group-a', {
          group: 'alpha',
          health: 'failing',
          runtime_blocker_summary: 'rate limit reached',
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '실패한 시도',
              activity: 'failed',
              open_activities: [{
                kind: 'tool',
                tool_use_id: 'stale-1',
                name: 'curl',
                stage: 'executing',
                started_at_unix: 190,
                since_unix: 190,
                cohort: null,
                reach: 'network',
              }],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: 'curl',
              last_failure: 'http 429', runtime_id: null,
              updated_at_unix: 201,
              revision: 2,
            },
          },
        }),
        makeKeeper('group-b', { group: 'alpha' }),
        makeKeeper('idle-omitted-holding', {
          waiting_summary: {
            state: 'idle',
            count: 3,
            primary_reason: '미래 예약',
            due_at: null,
            heads: [{ source: 'schedule', what: '미래 예약', next_action: 'wait_until_due', due_at: null }],
          },
        }),
        makeKeeper('idle-zero-holding', {
          waiting_summary: {
            state: 'idle',
            count: 1,
            state_holding_count: 0,
            primary_reason: '미래 예약',
            due_at: null,
            heads: [{ source: 'schedule', what: '미래 예약', next_action: 'wait_until_due', due_at: null }],
          },
        }),
        makeKeeper('queued-no-heads', {
          waiting_summary: {
            state: 'waiting',
            count: 2,
            state_holding_count: 2,
            primary_reason: null,
            due_at: null,
            heads: [],
          },
        }),
      ],
      goals: [
        makeGoal('g-a', '목표 A', 'Executing'),
        makeGoal('g-b', '목표 B', 'Executing'),
      ],
      tasks: [
        makeTask('t-a', '작업 A', 'InProgress', 'group-a', 'g-a'),
        makeTask('t-b', '작업 B', 'InProgress', 'group-b', 'g-b'),
      ],
    })

    // Members of the same group on distinct open Goals stay in separate Goal cards.
    const laneA = snap.lanes.find((l) => l.id === 'lane:goal:g-a')!
    const laneB = snap.lanes.find((l) => l.id === 'lane:goal:g-b')!
    expect(laneA.keepers.map((k) => k.name)).toEqual(['group-a'])
    expect(laneB.keepers.map((k) => k.name)).toEqual(['group-b'])
    expect(laneA.groups).toEqual(['alpha'])
    expect(laneB.groups).toEqual(['alpha'])

    // Running + failing lane keeps running pulse, names its blocker, matches blocked lens,
    // drops stale open_activities reach on `failed` preview, and surfaces unified status/blocker.
    expect(laneA.flowPulse).toBe('running')
    expect(laneA.blockers).toEqual([{ kind: 'keeper_fault', keeper: 'group-a' }])
    expect(matchesLaneLens(laneA, 'blocked')).toBe(true)
    expect(snap.summary.blockedCount).toBe(1)
    expect(snap.summary.attentionFlowCount).toBe(2) // laneA (blocked) + queued-no-heads (queuedHoldingCount > 0)
    expect(laneA.keepers[0]!.activeReachLabel).toBeNull()
    const spotA = snap.spotlight.find((s) => s.name === 'group-a')!
    expect(spotA.statusLabel).toBe('실행 중 · 오류')
    expect(spotA.tone).toBe('bad')
    expect(spotA.faultText).toContain('rate limit reached')
    // A turn runs (ACT) and the fault blocks it. The list folds the failure; the fault state still reads `err`.
    expect(spotA.activity).toBe('turning')
    expect(keeperFaultLight(spotA.faultState)).toBe('err')

    // Idle Keepers with omitted or 0 holding count + wait_until_due heads stay in idleKeepers.
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['idle-omitted-holding', 'idle-zero-holding'])

    // Queued Keeper with empty heads is still tracked.
    const qLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'queued-no-heads'))!
    expect(qLane.keepers[0]!.queuedHoldingCount).toBe(2)
    expect(qLane.keepers[0]!.waitingHeads).toEqual([])

    // Unlisted schedule target is distinguished from external coding agent.
    const ghostLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'ghost-keeper'))!
    expect(ghostLane.keepers[0]!.actorKind).toBe('unlisted_keeper')

    // When roster is not yet loaded (`rosterKnown: false`), assignees are `unknown`, never `external_agent`.
    const unknownSnap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [],
      rosterKnown: false,
      goals: [],
      tasks: [makeTask('t-load', '로딩 중 작업', 'InProgress', 'real-keeper', null)],
    })
    expect(unknownSnap.lanes[0]!.keepers[0]!.actorKind).toBe('unknown')
  })

  it('requires explicit automated_actor requestedByKind and keeps hub, cross-group, and cross-Goal directives from collapsing into mega-cards', () => {
    const decoded = decodeSchedulesResponse({
      status: 'ok',
      schedule_store_known: true,
      requests: [
        {
          schedule_id: 's-human',
          status: 'scheduled',
          requested_by: { id: 'leader', kind: 'human_operator' },
          payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'w1', message: 'go' } },
        },
        {
          schedule_id: 's-auto',
          status: 'scheduled',
          requested_by: { id: 'leader', kind: 'automated_actor' },
          payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'w1', message: 'go' } },
        },
        {
          schedule_id: 's-sys',
          status: 'scheduled',
          requested_by: { id: 'leader', kind: 'system' },
          payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'w1', message: 'go' } },
        },
        {
          schedule_id: 's-unknown',
          status: 'scheduled',
          requested_by: { id: 'leader', kind: 'rogue_kind' },
          payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'w1', message: 'go' } },
        },
        {
          schedule_id: 's-legacy',
          status: 'scheduled',
          requested_by: { id: 'leader' },
          payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'w1', message: 'go' } },
        },
      ],
    })
    expect(decoded.state).toBe('available')
    if (decoded.state === 'available') {
      expect(decoded.rows.map((r) => [r.scheduleId, r.requestedByKind])).toEqual([
        ['s-human', 'human_operator'],
        ['s-auto', 'automated_actor'],
        ['s-sys', 'system'],
        ['s-unknown', null],
        ['s-legacy', null],
      ])
    }

    const mkDir = (
      id: string,
      from: string,
      to: string,
      kind: ScheduleRow['requestedByKind'],
      status: ScheduleRow['status'] = 'scheduled',
    ): ScheduleRow => ({
      ...makeSchedule(
        id,
        { kind: 'keeper', keeper: to, message: 'run', title: `${from}->${to}`, urgency: null, delivery: null, watch: null },
        status,
      ),
      requestedBy: from,
      requestedByKind: kind,
    })

    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [
        // Legacy null, system, and human_operator rows must NOT register as directives.
        mkDir('s-null', 'legacy-keeper', 'target-non-dir', null),
        mkDir('s-sys-dir', 'sys-keeper', 'target-non-dir', 'system'),
        mkDir('s-human-dir', 'human-keeper', 'target-non-dir', 'human_operator'),
        // Hub leader fanning out to 3 ungrouped reviewers -> stays separate coordinator card.
        mkDir('s-hub-1', 'hub-leader', 'rev-1', 'automated_actor', 'scheduled'),
        mkDir('s-hub-2', 'hub-leader', 'rev-2', 'automated_actor', 'scheduled'),
        mkDir('s-hub-3', 'hub-leader', 'rev-3', 'automated_actor', 'scheduled'),
        // Active hub leader (one due directive) -> triggerActive + attention pulse.
        mkDir('s-ahub-1', 'active-hub', 'arev-1', 'automated_actor', 'due'),
        mkDir('s-ahub-2', 'active-hub', 'arev-2', 'automated_actor', 'scheduled'),
        // Cross-group 1:1 directive -> stays separate.
        mkDir('s-xgroup', 'alpha-lead', 'beta-work', 'automated_actor'),
        // Cross-Goal 1:1 ungrouped directive -> stays separate.
        mkDir('s-xgoal', 'goal-lead', 'goal-work', 'automated_actor'),
        // True 1:1 ungrouped delegation (no conflicting goals/runs) -> joins into 1 card.
        mkDir('s-pair', 'pair-lead', 'pair-work', 'automated_actor'),
        // Fan-in to a shared ungrouped worker -> stays separate (in-degree > 1).
        mkDir('s-fanin-1', 'caller-1', 'shared-bot', 'automated_actor'),
        mkDir('s-fanin-2', 'caller-2', 'shared-bot', 'automated_actor'),
        // Conflicting 1:1 chain a(g3) -> b() -> c(g4) -> stays completely separate (order-independent).
        mkDir('s-chain-1', 'chain-a', 'chain-b', 'automated_actor'),
        mkDir('s-chain-2', 'chain-b', 'chain-c', 'automated_actor'),
      ],
      keepers: [
        makeKeeper('legacy-keeper'),
        makeKeeper('sys-keeper'),
        makeKeeper('human-keeper'),
        makeKeeper('target-non-dir'),
        makeKeeper('hub-leader'),
        makeKeeper('rev-1'),
        makeKeeper('rev-2'),
        makeKeeper('rev-3'),
        makeKeeper('active-hub'),
        makeKeeper('arev-1'),
        makeKeeper('arev-2'),
        makeKeeper('alpha-lead', { group: 'alpha' }),
        makeKeeper('beta-work', { group: 'beta' }),
        makeKeeper('goal-lead'),
        makeKeeper('goal-work'),
        makeKeeper('pair-lead'),
        makeKeeper('pair-work'),
        makeKeeper('caller-1'),
        makeKeeper('caller-2'),
        makeKeeper('shared-bot'),
        makeKeeper('chain-a'),
        makeKeeper('chain-b'),
        makeKeeper('chain-c'),
      ],
      goals: [
        makeGoal('g-1', 'Goal One', 'Executing'),
        makeGoal('g-2', 'Goal Two', 'Executing'),
        makeGoal('g-3', 'Chain Goal A', 'Executing'),
        makeGoal('g-4', 'Chain Goal C', 'Executing'),
      ],
      tasks: [
        makeTask('t-g1', 'Lead task', 'InProgress', 'goal-lead', 'g-1'),
        makeTask('t-g2', 'Work task', 'InProgress', 'goal-work', 'g-2'),
        makeTask('t-g3', 'Chain A task', 'InProgress', 'chain-a', 'g-3'),
        makeTask('t-g4', 'Chain C task', 'InProgress', 'chain-c', 'g-4'),
      ],
    })

    // Non-automated_actor requesters stay in idleKeepers and do not tag inbound schedules.
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['human-keeper', 'legacy-keeper', 'sys-keeper'])
    const targetNonDir = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'target-non-dir'))!
    expect(targetNonDir.keepers[0]!.inboundSchedules.every((inb) => inb.directedByKeeper === null)).toBe(true)

    // Hub leader stays separated from all 3 reviewers with standby pulse (not dormant).
    const hubLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'hub-leader'))!
    expect(hubLane.keepers.map((k) => k.name)).toEqual(['hub-leader'])
    expect(hubLane.flowPulse).toBe('standby')
    expect(hubLane.keepers[0]!.outboundDirectives.map((d) => d.toKeeper)).toEqual(['rev-1', 'rev-2', 'rev-3'])
    for (const r of ['rev-1', 'rev-2', 'rev-3']) {
      const rLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === r))!
      expect(rLane.id).not.toBe(hubLane.id)
      expect(rLane.keepers.map((k) => k.name)).toEqual([r])
      expect(rLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBe('hub-leader')
    }

    // Active hub with a `due` outbound directive gets triggerActive + attention pulse.
    const activeHubLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'active-hub'))!
    expect(activeHubLane.stageActivity.triggerActive).toBe(true)
    expect(activeHubLane.flowPulse).toBe('attention')

    // Cross-group & cross-Goal 1:1 directives stay separate.
    const alphaLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'alpha-lead'))!
    const betaLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'beta-work'))!
    expect(alphaLane.id).not.toBe(betaLane.id)
    const g1Lane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'goal-lead'))!
    const g2Lane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'goal-work'))!
    expect(g1Lane.id).not.toBe(g2Lane.id)

    // 1:1 ungrouped delegation without conflicting goals/runs joins into one card.
    const pairLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'pair-lead'))!
    expect(pairLane.keepers.map((k) => k.name).sort()).toEqual(['pair-lead', 'pair-work'])

    // Fan-in (multiple requesters targeting one shared worker) stays separate.
    const sharedLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'shared-bot'))!
    expect(sharedLane.keepers.map((k) => k.name)).toEqual(['shared-bot'])
    expect(snap.lanes.find((l) => l.keepers.some((k) => k.name === 'caller-1'))!.id).not.toBe(sharedLane.id)
    expect(snap.lanes.find((l) => l.keepers.some((k) => k.name === 'caller-2'))!.id).not.toBe(sharedLane.id)

    // Conflicting 1:1 chain a(g3) -> b() -> c(g4) leaves bridge b separate (order-independent).
    const chainALane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'chain-a'))!
    const chainBLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'chain-b'))!
    const chainCLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'chain-c'))!
    expect(new Set([chainALane.id, chainBLane.id, chainCLane.id]).size).toBe(3)
  })

  it('keeps grouped↔ungrouped 1:1 directives and intra-group fan-out/fan-in hubs separate while preserving non-hub grouping by group and 1-keeper-per-card invariant', () => {
    const dir = (id: string, requester: string, target: string): ScheduleRow => ({
      ...makeSchedule(id, {
        kind: 'keeper',
        keeper: target,
        message: 'run',
        title: `${requester} -> ${target}`,
        urgency: null,
        delivery: null,
        watch: null,
      }),
      requestedBy: requester,
      requestedByKind: 'automated_actor',
    })

    const inputKeepers = [
      makeKeeper('grouped-lead', { group: 'group-x' }),
      makeKeeper('ungrouped-worker'),
      makeKeeper('ungrouped-lead'),
      makeKeeper('grouped-worker', { group: 'group-y' }),
      makeKeeper('rev-coord', { group: 'code-review' }),
      makeKeeper('rev-sister', { group: 'code-review' }),
      makeKeeper('rev-brother', { group: 'code-review' }),
      makeKeeper('rev-mate-1', { group: 'code-review' }),
      makeKeeper('rev-mate-2', { group: 'code-review' }),
      makeKeeper('rev-idle', { group: 'code-review' }),
      makeKeeper('ops-a', { group: 'ops' }),
      makeKeeper('ops-b', { group: 'ops' }),
      makeKeeper('ops-shared', { group: 'ops' }),
      // Cross-group fan-in with sole liaisons keeps each liaison inside its own group card.
      makeKeeper('fe-lead', { group: 'frontend' }),
      makeKeeper('fe-dev', { group: 'frontend' }),
      makeKeeper('be-lead', { group: 'backend' }),
      makeKeeper('be-dev', { group: 'backend' }),
      makeKeeper('global-shared'),
      // Cross-group fan-out hitting 1 liaison per group keeps liaison in group card.
      makeKeeper('global-coord'),
      makeKeeper('mob-lead', { group: 'mobile' }),
      makeKeeper('mob-dev', { group: 'mobile' }),
      makeKeeper('web-lead', { group: 'web' }),
      // External fan-out hitting >=2 distinct components in the same group keeps them separate.
      makeKeeper('ext-coord'),
      makeKeeper('qa-1', { group: 'qa' }),
      makeKeeper('qa-2', { group: 'qa' }),
      // Ungrouped fan-out with a 1:1 return directive stays separated in Step 4.5.
      makeKeeper('u-hub'),
      makeKeeper('u-w1'),
      makeKeeper('u-w2'),
    ]

    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [
        // Grouped <-> ungrouped strictly 1:1 directives in both directions.
        dir('s-gu', 'grouped-lead', 'ungrouped-worker'),
        dir('s-ug', 'ungrouped-lead', 'grouped-worker'),
        // Intra-group fan-out hub inside `code-review`.
        dir('s-rev-1', 'rev-coord', 'rev-sister'),
        dir('s-rev-2', 'rev-coord', 'rev-brother'),
        // Intra-group fan-in shared worker inside `ops`.
        dir('s-ops-1', 'ops-a', 'ops-shared'),
        dir('s-ops-2', 'ops-b', 'ops-shared'),
        // Cross-group fan-in with sole group liaisons.
        dir('s-xfi-1', 'fe-lead', 'global-shared'),
        dir('s-xfi-2', 'be-lead', 'global-shared'),
        // Cross-group fan-out hitting 1 liaison per group.
        dir('s-xfo-1', 'global-coord', 'mob-lead'),
        dir('s-xfo-2', 'global-coord', 'web-lead'),
        // External fan-out hitting 2 members of `qa`.
        dir('s-qa-1', 'ext-coord', 'qa-1'),
        dir('s-qa-2', 'ext-coord', 'qa-2'),
        // Ungrouped fan-out + 1:1 return callback u-w1 -> u-hub.
        dir('s-uh-1', 'u-hub', 'u-w1'),
        dir('s-uh-2', 'u-hub', 'u-w2'),
        dir('s-uh-ret', 'u-w1', 'u-hub'),
      ],
      keepers: inputKeepers,
      goals: [],
      tasks: [
        makeTask('t-m1', 'Non-hub group task 1', 'InProgress', 'rev-mate-1', null),
        makeTask('t-m2', 'Non-hub group task 2', 'Claimed', 'rev-mate-2', null),
        makeTask('t-fe', 'FE dev task', 'InProgress', 'fe-dev', null),
        makeTask('t-be', 'BE dev task', 'InProgress', 'be-dev', null),
        makeTask('t-mob', 'Mobile dev task', 'InProgress', 'mob-dev', null),
      ],
    })

    const laneOf = (name: string) => snap.lanes.find((l) => l.keepers.some((k) => k.name === name))!

    // Grouped -> ungrouped 1:1 directive stays separate with directive links intact.
    const gLeadLane = laneOf('grouped-lead')
    const uWorkLane = laneOf('ungrouped-worker')
    expect(gLeadLane.id).not.toBe(uWorkLane.id)
    expect(gLeadLane.keepers[0]!.outboundDirectives.map((d) => d.toKeeper)).toEqual(['ungrouped-worker'])
    expect(uWorkLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBe('grouped-lead')

    // Ungrouped -> grouped 1:1 directive stays separate with directive links intact.
    const uLeadLane = laneOf('ungrouped-lead')
    const gWorkLane = laneOf('grouped-worker')
    expect(uLeadLane.id).not.toBe(gWorkLane.id)
    expect(uLeadLane.keepers[0]!.outboundDirectives.map((d) => d.toKeeper)).toEqual(['grouped-worker'])
    expect(gWorkLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBe('ungrouped-lead')

    // Intra-group fan-out hub & dispatched workers stay in 3 distinct `code-review` cards,
    // while the other `code-review` members still merge into `code-review 그룹 흐름`.
    const revCoordLane = laneOf('rev-coord')
    const revSisterLane = laneOf('rev-sister')
    const revBrotherLane = laneOf('rev-brother')
    const revGroupLane = laneOf('rev-mate-1')
    expect(new Set([revCoordLane.id, revSisterLane.id, revBrotherLane.id, revGroupLane.id]).size).toBe(4)
    expect(revCoordLane.groups).toEqual(['code-review'])
    expect(revSisterLane.groups).toEqual(['code-review'])
    expect(revBrotherLane.groups).toEqual(['code-review'])
    expect(revCoordLane.keepers[0]!.outboundDirectives.map((d) => d.toKeeper)).toEqual(['rev-brother', 'rev-sister'])
    expect(revSisterLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBe('rev-coord')
    expect(revBrotherLane.keepers[0]!.inboundSchedules[0]?.directedByKeeper).toBe('rev-coord')
    expect(revGroupLane.title).toBe('code-review 그룹 흐름')
    expect(revGroupLane.keepers.map((k) => k.name).sort()).toEqual(['rev-mate-1', 'rev-mate-2'])

    // Intra-group fan-in callers & shared worker stay in 3 separate `ops` cards.
    const opsALane = laneOf('ops-a')
    const opsBLane = laneOf('ops-b')
    const opsSharedLane = laneOf('ops-shared')
    expect(new Set([opsALane.id, opsBLane.id, opsSharedLane.id]).size).toBe(3)
    expect(opsSharedLane.keepers[0]!.inboundSchedules.map((inb) => inb.directedByKeeper).sort()).toEqual([
      'ops-a',
      'ops-b',
    ])

    // Cross-group fan-in/fan-out does not eject a sole group liaison from its own `<group> 그룹 흐름`.
    expect(laneOf('fe-lead').id).toBe(laneOf('fe-dev').id)
    expect(laneOf('fe-lead').title).toBe('frontend 그룹 흐름')
    expect(laneOf('be-lead').id).toBe(laneOf('be-dev').id)
    expect(laneOf('mob-lead').id).toBe(laneOf('mob-dev').id)
    expect(laneOf('mob-lead').title).toBe('mobile 그룹 흐름')

    // External fan-out targeting >=2 distinct `qa` components still isolates them.
    expect(new Set([laneOf('ext-coord').id, laneOf('qa-1').id, laneOf('qa-2').id]).size).toBe(3)

    // Ungrouped fan-out with a 1:1 return directive stays separated in Step 4.5.
    expect(new Set([laneOf('u-hub').id, laneOf('u-w1').id, laneOf('u-w2').id]).size).toBe(3)

    // Partition invariant: every input Keeper appears exactly once across all lanes and idleKeepers.
    const seenKeepers = [
      ...snap.lanes.flatMap((l) => l.keepers.map((k) => k.name)),
      ...snap.idleKeepers.map((k) => k.name),
    ]
    expect(seenKeepers.length).toBe(new Set(seenKeepers).size)
    expect([...seenKeepers].sort()).toEqual(inputKeepers.map((k) => k.name).sort())
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['rev-idle'])
  })

  it('aligns row ordering and classifyNonUrgentKeeperActivity with Spotlight precedence and disambiguates duplicate fallback group titles', () => {
    const dir = (id: string, requester: string, target: string): ScheduleRow => ({
      ...makeSchedule(id, {
        kind: 'keeper',
        keeper: target,
        message: 'run',
        title: `${requester} -> ${target}`,
        urgency: null,
        delivery: null,
        watch: null,
      }),
      requestedBy: requester,
      requestedByKind: 'automated_actor',
    })

    // 1. Unified priority ordering inside a single Goal card using STRICTLY DESCENDING
    // lexicographical names (`k-k-*` down to `k-a-*`) so `localeCompare` opposes every tier.
    const orderSnap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [dir('s-out', 'k-b-outbound', 'k-ext-target')],
      keepers: [
        makeKeeper('k-a-idle'),
        makeKeeper('k-b-outbound'),
        makeKeeper('k-ext-target', { group: 'ext' }),
        makeKeeper('k-c-resting', {
          runtime_path_rest: { status: 'resting', runtime_id: 'rt-1', release_at: null, release_basis: null },
        }),
        // Overlapping waitingUnavailable + resting -> verifies waiting_error > resting.
        makeKeeper('k-d-wait-err', {
          waiting_summary: { unavailable: true, reason: 'locked' },
          runtime_path_rest: { status: 'resting', runtime_id: 'rt-1', release_at: null, release_basis: null },
        }),
        makeKeeper('k-e-working'),
        // Queued-only Keeper (`Todo`, activeTaskCount === 0) with name AFTER `k-e-working`
        // strictly verifies `queued > working` sorting (not masked by activeTaskCount).
        makeKeeper('k-f-queued-only', {
          waiting_summary: { state: 'waiting', count: 1, state_holding_count: 1, primary_reason: 'pending', due_at: null, heads: [] },
        }),
        // Overlapping queued + InProgress -> ranks above queued-only via secondary activeTaskCount tie-break & classifies as `queued`.
        makeKeeper('k-g-queued-overlap', {
          waiting_summary: { state: 'waiting', count: 1, state_holding_count: 1, primary_reason: 'pending', due_at: null, heads: [] },
        }),
        // Overlapping awaitingVerification + queued -> classifies as `awaiting_verification`.
        makeKeeper('k-h-verify', {
          waiting_summary: { state: 'waiting', count: 1, state_holding_count: 1, primary_reason: 'pending', due_at: null, heads: [] },
        }),
        makeKeeper('k-i-needs-start', {
          keepalive_running: false,
          health: 'offline',
          phase: 'offline',
          waiting_summary: {
            state: 'waiting',
            count: 1,
            state_holding_count: 1,
            primary_reason: 'start',
            due_at: null,
            heads: [{ source: 'schedule', what: 'start needed', next_action: 'operator_start_keeper', due_at: null }],
          },
        }),
        makeKeeper('k-j-failing', { health: 'failing', runtime_blocker_summary: 'err' }),
        makeKeeper('k-k-running', {
          active_turn: {
            lane: 'main',
            started_at_unix: 100,
            preview: { status_text: 'running', activity: 'streaming', updated_at_unix: 101, preparation: null, open_activities: [], work_context: null, text_tail: '', last_tool: null, last_failure: null, runtime_id: null, revision: 1 },
          },
        }),
      ],
      goals: [makeGoal('g-order', '우선순위 정렬', 'Executing')],
      tasks: [
        makeTask('to-1', 't', 'Todo', 'k-k-running', 'g-order'),
        makeTask('to-2', 't', 'Todo', 'k-j-failing', 'g-order'),
        makeTask('to-3', 't', 'Todo', 'k-i-needs-start', 'g-order'),
        makeTask('to-4', 't', 'AwaitingVerification', 'k-h-verify', 'g-order'),
        makeTask('to-5', 't', 'InProgress', 'k-g-queued-overlap', 'g-order'),
        makeTask('to-6', 't', 'Todo', 'k-f-queued-only', 'g-order'),
        makeTask('to-7', 't', 'InProgress', 'k-e-working', 'g-order'),
        makeTask('to-8', 't', 'Todo', 'k-d-wait-err', 'g-order'),
        makeTask('to-9', 't', 'Todo', 'k-c-resting', 'g-order'),
        makeTask('to-10', 't', 'Todo', 'k-b-outbound', 'g-order'),
        makeTask('to-11', 't', 'Todo', 'k-a-idle', 'g-order'),
      ],
    })

    const gOrderLane = orderSnap.lanes.find((l) => l.id === 'lane:goal:g-order')!
    expect(gOrderLane.keepers.map((k) => k.name)).toEqual([
      'k-k-running',
      'k-j-failing',
      'k-i-needs-start',
      'k-h-verify',
      'k-g-queued-overlap',
      'k-f-queued-only',
      'k-e-working',
      'k-d-wait-err',
      'k-c-resting',
      'k-b-outbound',
      'k-a-idle',
    ])
    const nodeBy = (name: string) => gOrderLane.keepers.find((k) => k.name === name)!
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-h-verify'))).toBe('awaiting_verification')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-g-queued-overlap'))).toBe('queued')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-f-queued-only'))).toBe('queued')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-e-working'))).toBe('working')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-d-wait-err'))).toBe('waiting_error')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-c-resting'))).toBe('resting')
    expect(classifyNonUrgentKeeperActivity(nodeBy('k-a-idle'))).toBeNull()
    expect(orderSnap.spotlight.find((s) => s.name === 'k-g-queued-overlap')?.statusKind).toBe('queued')
    expect(orderSnap.spotlight.find((s) => s.name === 'k-f-queued-only')?.statusKind).toBe('queued')

    // 2. Disambiguate duplicate fallback `<group> 그룹 흐름` titles both across two fallback
    // group cards (stopped `runId === null` Add-on) and against a non-fallback Goal title.
    const stoppedDecl: LaneAddonDeclaration = {
      id: 'dup-mod',
      source_path: '/cfg/dup-mod.toml',
      enabled: true,
      instance_id: null,
      source_revision: 'src-dup',
      desired_revision: 'rev-dup',
      application: { kind: 'inactive' },
      title: 'dup-mod',
      ui_category: 'analysis',
    }
    const stoppedRack = rackOf(
      { configuration: { directory: '/cfg', complete: true, issues: [], declarations: [stoppedDecl] }, instances: [], rows: [], coverage: [] },
      [],
    )
    const stoppedSubs = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml',
      source_revision: 'r1',
      subscriptions: [
        { keeper_name: 'dup-hub-target', run_id: 'r-stop', installation_id: 'dup-mod', output_id: 'out', wake: false },
        { keeper_name: 'dup-sub-mate', run_id: 'r-stop', installation_id: 'dup-mod', output_id: 'out', wake: false },
      ],
      reader_states: [],
    })
    const dupSnap = buildWorkflowLanes({
      rack: stoppedRack,
      subscriptions: stoppedSubs,
      schedules: [
        dir('s-dup-1', 'ext-dir', 'dup-hub-target'),
        dir('s-dup-2', 'ext-dir', 'dup-solo'),
      ],
      keepers: [
        makeKeeper('ext-dir'),
        makeKeeper('dup-hub-target', { group: 'dup' }),
        makeKeeper('dup-sub-mate', { group: 'dup' }),
        makeKeeper('dup-solo', { group: 'dup' }),
        makeKeeper('dup-mate-a', { group: 'dup' }),
        makeKeeper('dup-mate-b', { group: 'dup' }),
        makeKeeper('clash-a', { group: 'clash' }),
        makeKeeper('clash-b', { group: 'clash' }),
        makeKeeper('goal-owner'),
      ],
      goals: [makeGoal('g-clash', 'clash 그룹 흐름', 'Executing')],
      tasks: [
        makeTask('td-1', 'hub task', 'InProgress', 'dup-hub-target', null),
        makeTask('td-2', 'mate a task', 'InProgress', 'dup-mate-a', null),
        makeTask('td-3', 'mate b task', 'Claimed', 'dup-mate-b', null),
        makeTask('tc-1', 'clash a task', 'InProgress', 'clash-a', null),
        makeTask('tc-2', 'clash b task', 'Claimed', 'clash-b', null),
        makeTask('tc-g', 'goal task', 'InProgress', 'goal-owner', 'g-clash'),
      ],
    })
    const dupSubLane = dupSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'dup-hub-target'))!
    const dupGroupLane = dupSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'dup-mate-a'))!
    expect(dupSubLane.id).not.toBe(dupGroupLane.id)
    expect(dupSubLane.title).toBe('dup 그룹 흐름 (dup-hub-target 외 1명)')
    expect(dupGroupLane.title).toBe('dup 그룹 흐름 (dup-mate-a 외 1명)')
    expect(dupSubLane.titleSource).toBe('group_fallback')
    expect(dupGroupLane.titleSource).toBe('group_fallback')
    expect(dupSnap.spotlight.find((s) => s.name === 'dup-hub-target')?.laneTitle).toBe(dupSubLane.title)
    expect(dupSnap.spotlight.find((s) => s.name === 'dup-mate-a')?.laneTitle).toBe(dupGroupLane.title)
    // Fallback card colliding with an explicit Goal title is suffixed while the Goal keeps its title.
    const clashGoalLane = dupSnap.lanes.find((l) => l.id === 'lane:goal:g-clash')!
    const clashGroupLane = dupSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'clash-a'))!
    const extDirLane = dupSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'ext-dir'))!
    const dupSoloLane = dupSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'dup-solo'))!
    expect(clashGoalLane.title).toBe('clash 그룹 흐름')
    expect(clashGoalLane.titleSource).toBe('goal')
    expect(clashGroupLane.title).toBe('clash 그룹 흐름 (clash-a 외 1명)')
    expect(clashGroupLane.titleSource).toBe('group_fallback')
    expect(extDirLane.titleSource).toBe('keeper')
    expect(dupSoloLane.titleSource).toBe('schedule_title')
    expect(gOrderLane.titleSource).toBe('goal')

    // Verify remaining LaneTitleSource branches (`run`, `module`, `schedule_id`).
    const runRack = makeRack([{ id: 'r-mod', run: 'run-42', outputs: ['out'] }])
    const stoppedModOnlyRack = rackOf(
      { configuration: { directory: '/cfg', complete: true, issues: [], declarations: [stoppedDecl] }, instances: [], rows: [], coverage: [] },
      [],
    )
    const runSnap = buildWorkflowLanes({ rack: runRack, subscriptions: null, schedules: [], keepers: [], goals: [], tasks: [] })
    expect(runSnap.lanes[0]?.titleSource).toBe('run')
    const modSnap = buildWorkflowLanes({ rack: stoppedModOnlyRack, subscriptions: null, schedules: [], keepers: [], goals: [], tasks: [] })
    expect(modSnap.lanes[0]?.titleSource).toBe('module')
    const schedOnlySnap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [makeSchedule('s-lane-only', { kind: 'lane', installation: 'ext-inst', action: {} })],
      keepers: [],
      goals: [],
      tasks: [],
    })
    expect(schedOnlySnap.lanes[0]?.titleSource).toBe('schedule_id')
  })

  it('separates disconnected external sessions using activeAgentNames while preserving Goal tasks and verification/rejection attention', () => {
    const rejectedTask: TaskItem = {
      ...makeTask('t-dead-rej', '거절된 작업', 'InProgress', 'claude-dead-rej', null),
      unansweredRejection: { kind: 'unreadable' },
    }
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [makeKeeper('real-keeper')],
      activeAgentNames: new Set(['real-keeper', 'codex-live']),
      goals: [makeGoal('g-ext', '외부 세션 목표', 'Executing')],
      tasks: [
        makeTask('t-live', '실시간 외부 작업', 'InProgress', 'codex-live', null),
        makeTask('t-dead-1', '오래된 세션 작업 1', 'InProgress', 'claude-dead-1', null),
        makeTask('t-dead-2', '오래된 세션 작업 2', 'Claimed', 'claude-dead-1', null),
        makeTask('t-dead-goal', '목표 연결 작업', 'InProgress', 'claude-dead-goal', 'g-ext'),
        makeTask('t-dead-verify', '검증 대기 작업', 'AwaitingVerification', 'claude-dead-verify', null),
        rejectedTask,
      ],
    })

    // Connected external agent stays on main board and Spotlight.
    const liveLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'codex-live'))!
    expect(liveLane.keepers[0]!.externalConnection).toBe('connected')
    expect(liveLane.keepers[0]!.whereSummary).toEqual(['외부 세션'])
    expect(liveLane.flowPulse).toBe('attention')
    expect(snap.spotlight.find((s) => s.name === 'codex-live')?.statusKind).toBe('working')

    // Goalless disconnected external session moves to disconnectedSessions dock without inflating lanes/spotlight.
    expect(snap.lanes.some((l) => l.keepers.some((k) => k.name === 'claude-dead-1'))).toBe(false)
    expect(snap.spotlight.some((s) => s.name === 'claude-dead-1')).toBe(false)
    expect(snap.disconnectedSessions).toHaveLength(1)
    expect(snap.disconnectedSessions[0]!.name).toBe('claude-dead-1')
    expect(snap.disconnectedSessions[0]!.tasks.map((t) => t.id)).toEqual(['t-dead-1', 't-dead-2'])
    expect(snap.disconnectedSessions[0]!.activeTaskCount).toBe(2)
    expect(snap.summary.disconnectedSessionTaskCount).toBe(2)

    // Goal-linked disconnected task preserves Goal taskCounts without inflating Spotlight or `active` pulse.
    const goalLane = snap.lanes.find((l) => l.id === 'lane:goal:g-ext')!
    expect(goalLane.taskCounts.inProgress).toBe(1)
    expect(goalLane.keepers[0]!.externalConnection).toBe('disconnected')
    expect(goalLane.keepers[0]!.whereSummary).toEqual(['외부 세션 또는 옛 Keeper'])
    expect(classifyNonUrgentKeeperActivity(goalLane.keepers[0]!)).toBeNull()
    expect(goalLane.flowPulse).toBe('standby')
    expect(snap.spotlight.some((s) => s.name === 'claude-dead-goal')).toBe(false)

    // AwaitingVerification and unansweredRejection stay visible on main board.
    expect(snap.lanes.some((l) => l.keepers.some((k) => k.name === 'claude-dead-verify'))).toBe(true)
    expect(snap.spotlight.find((s) => s.name === 'claude-dead-verify')?.statusKind).toBe('awaiting_verification')
    const rejLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'claude-dead-rej'))!
    expect(rejLane.blockers).toEqual([{ kind: 'rejection_unanswered', taskId: 't-dead-rej' }])
    expect(rejLane.flowPulse).toBe('blocked')

    // Mixed session (open Goal task + goalless task) stays atomically on the main board without splitting.
    const mixedSnap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [makeKeeper('real-keeper')],
      activeAgentNames: new Set(['real-keeper']),
      goals: [
        makeGoal('g-open', '열린 목표', 'Executing'),
        makeGoal('g-done', '완료 목표', 'Completed'),
      ],
      tasks: [
        makeTask('tm-goal', '열린 목표 작업', 'InProgress', 'claude-mixed', 'g-open'),
        makeTask('tm-free', '무목표 작업', 'InProgress', 'claude-mixed', null),
        makeTask('tm-closed', '종료 목표 작업', 'InProgress', 'claude-closed-only', 'g-done'),
      ],
    })
    expect(mixedSnap.disconnectedSessions.map((s) => s.name)).toEqual(['claude-closed-only'])
    const mixedLane = mixedSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'claude-mixed'))!
    expect(mixedLane.keepers[0]!.assignedTasks.map((t) => t.id)).toEqual(['tm-free', 'tm-goal'])

    // When goalsKnown is false (goals loading/failed), Goal-linked tasks stay on the main board.
    const goalsUnknownSnap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [],
      goalsKnown: false,
      activeAgentNames: new Set(),
      goals: [],
      tasks: [
        makeTask('tu-goal', '목표 미로딩 작업', 'InProgress', 'claude-wait-goal', 'g-unloaded'),
        makeTask('tu-free', '순수 무목표 작업', 'InProgress', 'claude-no-goal', null),
      ],
    })
    expect(goalsUnknownSnap.lanes.some((l) => l.keepers.some((k) => k.name === 'claude-wait-goal'))).toBe(true)
    expect(goalsUnknownSnap.disconnectedSessions.map((s) => s.name)).toEqual(['claude-no-goal'])
  })

  it('distinguishes recovering_turn from active_fault against real Detail_row payloads and structural blockers', () => {
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [
        // Real Detail_row payload: non-null runtime_blocker_summary for retryable provider/turn prior failure.
        makeKeeper('k-recover', {
          health: 'failing',
          failing_since: 100,
          runtime_blocker_summary: 'Provider timeout during stream_idle: retrying',
          operator_disposition: 'retry_later',
          last_failure: { cause: 'provider', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '추론 중',
              activity: 'streaming',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: 'retrying cleanly',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 3,
            },
          },
        }),
        // Same-turn attempt retry with healthy roster health but non-null preview.last_failure.
        makeKeeper('k-same-turn-retry', {
          health: 'healthy',
          runtime_blocker_summary: null,
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '스트리밍',
              activity: 'streaming',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: 'http 503 on candidate 1', runtime_id: null,
              updated_at_unix: 205,
              revision: 2,
            },
          },
        }),
        // Hard structural blockers remain active_fault even while a turn runs.
        makeKeeper('k-config-blocked', {
          health: 'failing',
          runtime_blocker_summary: 'Keeper configuration error',
          last_failure: { cause: 'configuration', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-op-action', {
          health: 'failing',
          runtime_blocker_summary: 'auth refused',
          operator_disposition: 'operator_action_required',
          last_failure: { cause: 'provider', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-no-preview', {
          health: 'failing',
          last_failure: { cause: 'turn', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: null,
          },
        }),
        makeKeeper('k-failed-with-prep', {
          health: 'ok',
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '실패',
              activity: 'failed',
              open_activities: [],
              preparation: { phase: 'context', state: 'active', started_at_unix: 200 },
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: 'stream timeout', runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-dir-issue', {
          health: 'failing',
          directory_issue: 'bad keeper toml',
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-idle-fail', {
          health: 'failing',
          last_failure: { cause: 'turn', at_unix: 90 },
          active_turn: null,
        }),
        makeKeeper('k-op-unknown', {
          health: 'failing',
          operator_disposition: 'unknown',
          last_failure: { cause: 'provider', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-unknown-cause', {
          health: 'failing',
          operator_disposition: 'retry_later',
          last_failure: { cause: 'future_unmapped', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-runtime-exhausted', {
          health: 'failing',
          operator_disposition: 'fail_open_next_runtime',
          operator_disposition_reason: 'runtime_exhausted',
          last_failure: { cause: 'provider', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
        makeKeeper('k-unknown-blocker-class', {
          health: 'failing',
          runtime_blocker_class: 'future_blocker_class',
          last_failure: { cause: 'turn', at_unix: 100 },
          active_turn: {
            lane: 'main',
            started_at_unix: 200,
            preview: {
              status_text: '대기 중',
              activity: 'waiting',
              open_activities: [],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: null,
              last_failure: null, runtime_id: null,
              updated_at_unix: 205,
              revision: 1,
            },
          },
        }),
      ],
      goals: [],
      tasks: [],
    })

    const recoverLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'k-recover'))!
    const recoverNode = recoverLane.keepers[0]!
    expect(recoverNode.faultState).toBe('recovering_turn')
    expect(recoverNode.failing).toBe(false)
    expect(recoverNode.blockerText).toContain('Provider timeout')
    expect(recoverLane.blockers).toEqual([])
    expect(matchesLaneLens(recoverLane, 'blocked')).toBe(false)
    const recoverSpot = snap.spotlight.find((s) => s.name === 'k-recover')!
    expect(recoverSpot.statusLabel).toBe('실행 중 · 재시도')
    expect(recoverSpot.tone).toBe('info')
    expect(recoverSpot.faultText).toContain('직전 실패: Provider timeout')
    // The list folds the failure: the reason line never carries it.
    expect(recoverSpot.whyText ?? '').not.toContain('직전 실패')

    const sameTurnLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'k-same-turn-retry'))!
    expect(sameTurnLane.keepers[0]!.faultState).toBe('recovering_turn')
    expect(sameTurnLane.blockers).toEqual([])
    expect(snap.spotlight.find((s) => s.name === 'k-same-turn-retry')?.faultText).toContain('http 503')

    for (const badName of [
      'k-config-blocked',
      'k-op-action',
      'k-no-preview',
      'k-failed-with-prep',
      'k-dir-issue',
      'k-idle-fail',
      'k-op-unknown',
      'k-unknown-cause',
      'k-runtime-exhausted',
      'k-unknown-blocker-class',
    ]) {
      const badLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === badName))!
      expect(badLane.keepers[0]!.faultState).toBe('active_fault')
      expect(badLane.keepers[0]!.failing).toBe(true)
      expect(badLane.blockers).toEqual([{ kind: 'keeper_fault', keeper: badName }])
      expect(snap.spotlight.find((s) => s.name === badName)?.tone).toBe('bad')
    }
  })

  it('projects tool Add-on services, unions Keeper-private modules, matches exact active tool calls, and searches exportedTools/reasons', () => {
    const rack = rackOf(
      {
        configuration: {
          directory: '/cfg',
          complete: true,
          issues: [
            {
              source_path: '/cfg/wkbl-pbp.toml',
              id: 'wkbl-pbp',
              message: 'host_process execution requires operator configuration',
            },
            {
              source_path: '/cfg/bad-legacy.toml',
              id: null,
              message: 'package "legacy" is not carried',
            },
          ],
          declarations: [
            {
              id: 'msx-machine',
              source_path: '/cfg/msx-machine.toml',
              enabled: true,
              instance_id: 'w-msx',
              source_revision: 's-msx',
              desired_revision: 'r-msx',
              application: { kind: 'applied', instance_id: 'w-msx' },
              title: 'MSX machine',
              ui_category: null,
            },
            {
              id: 'browser-ego',
              source_path: '/cfg/browser-ego.toml',
              enabled: true,
              instance_id: 'w-browser',
              source_revision: 's-br',
              desired_revision: 'r-br',
              application: { kind: 'applied', instance_id: 'w-browser' },
              title: 'Browser ego',
              ui_category: 'browser',
            },
            {
              id: 'private-note',
              source_path: '/cfg/private-note.toml',
              enabled: true,
              instance_id: 'w-priv',
              source_revision: 's-priv',
              desired_revision: 'r-priv',
              application: { kind: 'applied', instance_id: 'w-priv' },
              title: 'Private note',
              ui_category: null,
            },
            {
              id: 'wkbl-pbp',
              source_path: '/cfg/wkbl-pbp.toml',
              enabled: true,
              instance_id: null,
              source_revision: 's-pbp',
              desired_revision: 'r-pbp',
              application: { kind: 'failed', messages: ['host_process execution requires operator configuration'] },
              title: 'WKBL pbp',
              ui_category: 'analysis',
            },
          ],
        },
        instances: [
          {
            instance_id: 'w-msx',
            addon_id: 'msx-machine',
            title: 'MSX machine',
            revision: '0.2.0',
            incarnation: 'i-msx',
            run_id: 'shared-msx',
            runtime_presence: 'live',
            phase: { kind: 'attached' },
            observation_seq: 3,
            rows_count: 1,
            action_schema: null,
            configuration: { id: 'msx-machine', source_path: '/cfg/msx-machine.toml', revision: 'r-msx' },
            binding: { sources: [] },
            visibility: { kind: 'shared' },
            package: {
              outputs: { screen: { lanes: ['msx/screen'] } },
              exported_tools: ['masc_msx_step', 'masc_msx_screen'],
              contributions: ['observe'],
              refresh_policy: 'every_hint',
              model_access: 'disabled',
            },
          },
          {
            instance_id: 'w-browser',
            addon_id: 'browser-ego',
            title: 'Browser ego',
            revision: '0.1.0',
            incarnation: 'i-br',
            run_id: 'browser-ego',
            runtime_presence: 'live',
            phase: { kind: 'attached' },
            observation_seq: 7,
            rows_count: 1,
            action_schema: null,
            configuration: { id: 'browser-ego', source_path: '/cfg/browser-ego.toml', revision: 'r-br' },
            binding: { sources: [] },
            visibility: { kind: 'shared' },
            package: {
              service: 'browser',
              outputs: { connections: { all_lanes: true } },
              exported_tools: ['browser_command'],
              contributions: ['observe'],
              refresh_policy: 'every_hint',
              model_access: 'disabled',
            },
          },
          {
            instance_id: 'w-priv',
            addon_id: 'private-note',
            title: 'Private note',
            revision: '0.1.0',
            incarnation: 'i-priv',
            run_id: 'priv-run',
            runtime_presence: 'live',
            phase: { kind: 'attached' },
            observation_seq: 1,
            rows_count: 2,
            action_schema: null,
            configuration: { id: 'private-note', source_path: '/cfg/private-note.toml', revision: 'r-priv' },
            binding: { sources: [] },
            visibility: { kind: 'keeper', keeper: 'msx-bot' },
            package: {
              outputs: { notes: {} },
              exported_tools: ['note_write'],
              contributions: ['observe'],
              refresh_policy: 'every_hint',
              model_access: 'disabled',
            },
          },
        ],
        rows: [],
        coverage: [],
      },
      [],
    )
    const subscriptions = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml',
      source_revision: 'r-sub',
      subscriptions: [
        { keeper_name: 'wkbl-data', run_id: 'wkbl-046', installation_id: 'wkbl-pbp', output_id: 'runs', wake: false },
      ],
      reader_states: [],
    })
    const snap = buildWorkflowLanes({
      rack,
      subscriptions,
      schedules: [],
      keepers: [
        makeKeeper('msx-bot', {
          active_turn: {
            lane: 'main',
            started_at_unix: 100,
            preview: {
              status_text: 'running tool',
              activity: 'tool',
              open_activities: [{
                kind: 'tool',
                tool_use_id: 't1',
                name: 'masc_msx_step',
                stage: 'executing',
                started_at_unix: 100,
                since_unix: 100,
                cohort: null,
                reach: 'masc_state',
              }],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: 'masc_msx_screen_extra', // non-exact name must NOT match
              last_failure: null, runtime_id: null,
              updated_at_unix: 101,
              revision: 1,
            },
          },
        }),
        makeKeeper('wkbl-data'),
      ],
      goals: [],
      tasks: [],
    })

    // Private Keeper Add-on unions onto its owner's lane card without overriding the title with `묶음 · priv-run`.
    const msxBotLane = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'msx-bot'))!
    expect(msxBotLane.modules.map((m) => m.id)).toEqual(['private-note'])
    expect(msxBotLane.title).toBe('msx-bot 작업 흐름')
    expect(msxBotLane.titleSource).toBe('keeper')
    const msxBotNode = msxBotLane.keepers.find((k) => k.name === 'msx-bot')!
    expect(msxBotNode.addonToolLinks).toEqual([
      {
        moduleId: 'msx-machine',
        installationId: 'msx-machine',
        moduleTitle: 'MSX machine',
        toolNames: ['masc_msx_step'],
      },
    ])

    const msxSvc = snap.addonServices.find((s) => s.moduleId === 'msx-machine')!
    expect(msxSvc.role).toBe('every_keeper_tools')
    expect(msxSvc.exportedToolCount).toBe(2)
    expect(msxSvc.activeCallerKeepers).toEqual(['msx-bot'])

    const brSvc = snap.addonServices.find((s) => s.moduleId === 'browser-ego')!
    expect(brSvc.role).toBe('browser_host_tools')

    const privSvc = snap.addonServices.find((s) => s.moduleId === 'private-note')!
    expect(privSvc.role).toBe('one_keeper_tools')
    expect(privSvc.ownerKeeper).toBe('msx-bot')

    const pbpSvc = snap.addonServices.find((s) => s.moduleId === 'wkbl-pbp')!
    expect(pbpSvc.role).toBe('subscription_feed')
    expect(pbpSvc.subscribedKeepers).toEqual(['wkbl-data'])
    expect(pbpSvc.issueReason).toContain('operator configuration')

    expect(snap.summary.liveAddonCount).toBe(3)
    expect(snap.summary.refusedAddonCount).toBe(1)

    // matchesLaneQuery matches exported tool names and refusal reasons.
    const msxOnlyLane = snap.lanes.find((l) => l.modules.some((m) => m.id === 'msx-machine'))!
    expect(matchesLaneQuery(msxOnlyLane, 'masc_msx_step')).toBe(true)
    const pbpLane = snap.lanes.find((l) => l.modules.some((m) => m.id === 'wkbl-pbp'))!
    expect(matchesLaneQuery(pbpLane, 'operator configuration')).toBe(true)

    // Server contract guards: browserService non-reachability, clashingTools quarantine,
    // failed live worker exclusion, finished last_tool exclusion, and grouping across private runs.
    const guardRack = rackOf(
      {
        configuration: {
          directory: '/cfg',
          complete: true,
          issues: [],
          declarations: [
            { id: 'twin-a', source_path: '/cfg/twin-a.toml', enabled: true, instance_id: 'w-ta', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-ta' }, title: 'Twin A', ui_category: null },
            { id: 'twin-b', source_path: '/cfg/twin-b.toml', enabled: true, instance_id: 'w-tb', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-tb' }, title: 'Twin B', ui_category: null },
            { id: 'br-host', source_path: '/cfg/br-host.toml', enabled: true, instance_id: 'w-bh', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-bh' }, title: 'Browser Host', ui_category: 'browser' },
            { id: 'failed-mod', source_path: '/cfg/failed-mod.toml', enabled: true, instance_id: 'w-fm', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-fm' }, title: 'Failed Mod', ui_category: null },
            { id: 'priv-a', source_path: '/cfg/priv-a.toml', enabled: true, instance_id: 'w-pa', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-pa' }, title: 'Priv A', ui_category: null },
            { id: 'priv-b', source_path: '/cfg/priv-b.toml', enabled: true, instance_id: 'w-pb', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-pb' }, title: 'Priv B', ui_category: null },
            { id: 'priv-ghost', source_path: '/cfg/priv-ghost.toml', enabled: true, instance_id: 'w-pg', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-pg' }, title: 'Priv Ghost', ui_category: null },
            { id: 'op-obs', source_path: '/cfg/op-obs.toml', enabled: true, instance_id: 'w-oo', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-oo' }, title: 'Op Obs', ui_category: null },
            { id: 'unresolved-tools', source_path: '/cfg/unresolved-tools.toml', enabled: true, instance_id: null, source_revision: 's', desired_revision: 'r', application: { kind: 'failed', messages: ['upstream producer unresolved'] }, title: 'Unresolved Tools', ui_category: null, run_id: 'unresolved-run', visibility: null, binding: { sources: [] }, package: { outputs: {}, exported_tools: ['unresolved_tool'], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
            { id: 'unresolved-obs', source_path: '/cfg/unresolved-obs.toml', enabled: true, instance_id: null, source_revision: 's', desired_revision: 'r', application: { kind: 'failed', messages: ['upstream producer unresolved'] }, title: 'Unresolved Obs', ui_category: null, run_id: 'unresolved-run', visibility: null, binding: { sources: [] }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          ],
        },
        instances: [
          { instance_id: 'w-ta', addon_id: 'twin', title: 'Twin A', revision: '1', incarnation: '1', run_id: 'ra', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'twin-a', source_path: '/cfg/twin-a.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'shared' }, package: { outputs: {}, exported_tools: ['dup_tool', 'only_a'], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-tb', addon_id: 'twin', title: 'Twin B', revision: '1', incarnation: '1', run_id: 'rb', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'twin-b', source_path: '/cfg/twin-b.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'shared' }, package: { outputs: {}, exported_tools: ['dup_tool'], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-bh', addon_id: 'br', title: 'Browser Host', revision: '1', incarnation: '1', run_id: 'rbh', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'br-host', source_path: '/cfg/br-host.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'shared' }, package: { service: 'browser', outputs: {}, exported_tools: ['browser_command'], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-fm', addon_id: 'fm', title: 'Failed Mod', revision: '1', incarnation: '1', run_id: 'rfm', runtime_presence: 'live', phase: { kind: 'failed', message: 'worker crashed' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'failed-mod', source_path: '/cfg/failed-mod.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'shared' }, package: { outputs: {}, exported_tools: ['dead_tool'], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-pa', addon_id: 'pa', title: 'Priv A', revision: '1', incarnation: '1', run_id: 'rpa', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'priv-a', source_path: '/cfg/priv-a.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'keeper', keeper: 'mate-a' }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-pb', addon_id: 'pb', title: 'Priv B', revision: '1', incarnation: '1', run_id: 'rpb', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'priv-b', source_path: '/cfg/priv-b.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'keeper', keeper: 'mate-b' }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-pg', addon_id: 'pg', title: 'Priv Ghost', revision: '1', incarnation: '1', run_id: 'rpg', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'priv-ghost', source_path: '/cfg/priv-ghost.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'keeper', keeper: 'ghost-owner' }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
          { instance_id: 'w-oo', addon_id: 'oo', title: 'Op Obs', revision: '1', incarnation: '1', run_id: 'roo', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 2, rows_count: 1, action_schema: null, configuration: { id: 'op-obs', source_path: '/cfg/op-obs.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'operator' }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
        ],
        rows: [],
        coverage: [],
      },
      [],
    )
    const guardSnap = buildWorkflowLanes({
      rack: guardRack,
      subscriptions: null,
      schedules: [],
      keepers: [
        makeKeeper('mate-a', {
          group: 'squad',
          active_turn: {
            lane: 'main',
            started_at_unix: 100,
            preview: {
              status_text: 'calling tools',
              activity: 'tool',
              open_activities: [
                { kind: 'tool', tool_use_id: '1', name: 'dup_tool', stage: 'executing', started_at_unix: 100, since_unix: 100, cohort: null, reach: 'masc_state' },
                { kind: 'tool', tool_use_id: '2', name: 'browser_command', stage: 'executing', started_at_unix: 100, since_unix: 100, cohort: null, reach: 'masc_state' },
                { kind: 'tool', tool_use_id: '3', name: 'dead_tool', stage: 'executing', started_at_unix: 100, since_unix: 100, cohort: null, reach: 'masc_state' },
                { kind: 'tool', tool_use_id: '4', name: 'unresolved_tool', stage: 'executing', started_at_unix: 100, since_unix: 100, cohort: null, reach: 'masc_state' },
              ],
              preparation: null,
              work_context: null,
              text_tail: '',
              last_tool: 'only_a', // finished tool must NOT count as active calling link
              last_failure: null, runtime_id: null,
              updated_at_unix: 101,
              revision: 1,
            },
          },
        }),
        makeKeeper('mate-b', { group: 'squad' }),
      ],
      goals: [],
      tasks: [makeTask('tg-1', 'ghost task', 'InProgress', 'ghost-owner', null)],
    })
    const squadLane = guardSnap.lanes.find((l) => l.groups.includes('squad'))!
    expect(squadLane.title).toBe('squad 그룹 흐름')
    expect(squadLane.keepers.map((k) => k.name)).toEqual(['mate-a', 'mate-b'])
    expect(squadLane.keepers.find((k) => k.name === 'mate-a')!.addonToolLinks).toEqual([])
    expect(guardSnap.lanes.find((l) => l.keepers.some((k) => k.name === 'ghost-owner'))!.keepers[0]!.actorKind).toBe('unlisted_keeper')
    expect(guardSnap.addonServices.find((s) => s.moduleId === 'priv-a')?.role).toBe('keeper_observation')
    expect(guardSnap.addonServices.find((s) => s.moduleId === 'op-obs')?.role).toBe('operator_observation')
    expect(guardSnap.addonServices.find((s) => s.moduleId === 'unresolved-tools')?.role).toBe('unknown_scope_tools')
    expect(guardSnap.addonServices.find((s) => s.moduleId === 'unresolved-obs')?.role).toBe('unknown_observation')
  })
})

describe('a kind picked on a card stays with its lane', () => {
  // Lanes drawn from Keepers' Tasks and the Goals they serve, as the list draws them.
  const lanesOf = (
    tasks: readonly TaskItem[],
    goals: readonly GoalItem[],
    keepers: readonly string[],
    schedules: readonly ScheduleRow[] = [],
  ) =>
    buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules,
      keepers: keepers.map((name) => makeKeeper(name)),
      goals,
      tasks,
    }).lanes
  type Lane = ReturnType<typeof lanesOf>[number]
  const laneOf = (lanes: readonly Lane[], keeper: string) =>
    lanes.find((lane) => lane.keepers.some((k) => k.name === keeper))!
  const pickOn = (overrides: LaneHeadOverrideMap, lane: Lane) => {
    const identity = resolveWorkflowLaneIdentity(lane, { overrides })
    return { archetype: identity.archetype, cover: identity.cover }
  }
  const kindOf = (overrides: LaneHeadOverrideMap, lane: Lane) => pickOn(overrides, lane).archetype
  const goals = [makeGoal('g-1', 'Launch')]
  // k-a serves g-1 and k-b works alone, or both serve g-1 as one lane.
  const apart = () => lanesOf(
    [makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'), makeTask('t-2', 'Docs', 'InProgress', 'k-b', null)],
    goals,
    ['k-a', 'k-b'],
  )
  const joined = () => laneOf(lanesOf(
    [makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'), makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-1')],
    goals,
    ['k-a', 'k-b'],
  ), 'k-a')

  it('keeps a pick when a Goal joins the lane or the order of its Goals changes, though the lane id moves', () => {
    const alone = laneOf(lanesOf([makeTask('t-1', 'Ship', 'InProgress', 'k-a', null)], [], ['k-a']), 'k-a')
    const picked = withLaneHeadPick({}, alone, { archetype: 'watch' })

    const withGoal = laneOf(lanesOf([makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1')], goals, ['k-a']), 'k-a')
    expect([alone.id, withGoal.id]).toEqual(['lane:keeper:k-a', 'lane:goal:g-1'])
    expect(kindOf(picked, withGoal)).toBe('watch')

    // The lane id names its most urgent Goal: a new order moves the id, and the pick saved on every member stays.
    const twoGoals = (first: string) => lanesOf(
      [makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'), makeTask('t-2', 'Docs', 'InProgress', 'k-a', 'g-2')],
      [{ ...makeGoal('g-1', 'Launch'), priority: first === 'g-1' ? 1 : 2 }, { ...makeGoal('g-2', 'Guide'), priority: first === 'g-2' ? 1 : 2 }],
      ['k-a'],
    )
    const before = laneOf(twoGoals('g-1'), 'k-a')
    const after = laneOf(twoGoals('g-2'), 'k-a')
    expect([before.id, after.id]).toEqual(['lane:goal:g-1', 'lane:goal:g-2'])
    expect(kindOf(withLaneHeadPick({}, before, { archetype: 'pipeline' }), after)).toBe('pipeline')
  })

  it('shows the pick of the larger part when lanes join, the later one for parts of one size, and keeps a joined pick on both parts', () => {
    // The Goal's lane (g-1, k-a) joins k-b's lane: two members against one.
    let overrides = withLaneHeadPick({}, laneOf(apart(), 'k-a'), { archetype: 'goal' })
    overrides = withLaneHeadPick(overrides, laneOf(apart(), 'k-b'), { archetype: 'watch' })
    expect(joined().keepers.map((k) => k.name)).toEqual(['k-a', 'k-b'])
    expect(kindOf(overrides, joined())).toBe('goal')

    // Two lanes of one Keeper each meet in a new Goal: one member each, so the later pick shows.
    const solo = lanesOf([makeTask('t-1', 'Ship', 'InProgress', 'k-a', null), makeTask('t-2', 'Docs', 'InProgress', 'k-b', null)], [], ['k-a', 'k-b'])
    let pairs = withLaneHeadPick({}, laneOf(solo, 'k-a'), { archetype: 'goal' })
    pairs = withLaneHeadPick(pairs, laneOf(solo, 'k-b'), { archetype: 'watch' })
    expect(kindOf(pairs, joined())).toBe('watch')

    overrides = withLaneHeadPick(overrides, joined(), { archetype: 'solo' })
    expect(kindOf(overrides, laneOf(apart(), 'k-a'))).toBe('solo')
    expect(kindOf(overrides, laneOf(apart(), 'k-b'))).toBe('solo')
  })

  it('does not bring back a pick that was cleared or replaced on a lane while one member was away', () => {
    // Picked on the joined lane; k-b works apart; the person clears the kind on what stays (g-1, k-a).
    let overrides = withLaneHeadPick({}, joined(), { archetype: 'watch' })
    overrides = withLaneHeadPick(overrides, laneOf(apart(), 'k-a'), { archetype: null })
    expect(kindOf(overrides, laneOf(apart(), 'k-b'))).toBe('watch')
    expect(kindOf(overrides, joined())).toBeNull()

    // The same when the lane gets another kind while k-b works apart.
    overrides = withLaneHeadPick(overrides, joined(), { archetype: 'watch' })
    overrides = withLaneHeadPick(overrides, laneOf(apart(), 'k-a'), { archetype: 'pipeline' })
    expect(kindOf(overrides, joined())).toBe('pipeline')

    // A pick made on k-b's own lane while it works apart stays there: back in the lane, the lane's pick shows.
    overrides = withLaneHeadPick(overrides, laneOf(apart(), 'k-b'), { archetype: 'solo' })
    expect(kindOf(overrides, joined())).toBe('pipeline')
  })

  it('keeps a lane\'s own pick when a Keeper moves in from another lane, and keeps the other lane\'s pick on what stays', () => {
    const before = lanesOf(
      [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-2'),
        makeTask('t-3', 'Index', 'InProgress', 'k-c', 'g-2'),
      ],
      [makeGoal('g-1', 'Launch'), makeGoal('g-2', 'Guide')],
      ['k-a', 'k-b', 'k-c'],
    )
    let overrides = withLaneHeadPick({}, laneOf(before, 'k-a'), { archetype: 'goal', cover: 'music-studio' })
    // The other lane is picked later, so its decisions are the newer ones.
    overrides = withLaneHeadPick(overrides, laneOf(before, 'k-b'), { archetype: 'watch', cover: 'it-studio' })

    // k-b takes a Task of g-1 now.
    const after = lanesOf(
      [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-1'),
        makeTask('t-3', 'Index', 'InProgress', 'k-c', 'g-2'),
      ],
      [makeGoal('g-1', 'Launch'), makeGoal('g-2', 'Guide')],
      ['k-a', 'k-b', 'k-c'],
    )
    expect(laneOf(after, 'k-b').keepers.map((k) => k.name)).toEqual(['k-a', 'k-b'])
    expect(pickOn(overrides, laneOf(after, 'k-b'))).toEqual({ archetype: 'goal', cover: 'music-studio' })
    expect(pickOn(overrides, laneOf(after, 'k-c'))).toEqual({ archetype: 'watch', cover: 'it-studio' })

    // A Keeper of the lane finishes and another moves in: the lane keeps its pick.
    const later = lanesOf(
      [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'Done', 'k-b', 'g-1'),
        makeTask('t-3', 'Index', 'InProgress', 'k-c', 'g-1'),
        makeTask('t-4', 'Notes', 'InProgress', 'k-b', null),
      ],
      [makeGoal('g-1', 'Launch'), makeGoal('g-2', 'Guide')],
      ['k-a', 'k-b', 'k-c'],
    )
    const launch = laneOf(later, 'k-c')
    expect(launch.keepers.map((k) => k.name)).not.toContain('k-b')
    expect(pickOn(overrides, launch)).toEqual({ archetype: 'goal', cover: 'music-studio' })
    // A pick on the lane k-b went to stays there.
    const away = laneOf(later, 'k-b')
    const pickedAway = withLaneHeadPick(overrides, away, { archetype: 'solo' })
    expect(kindOf(pickedAway, away)).toBe('solo')
    expect(pickOn(pickedAway, launch)).toEqual({ archetype: 'goal', cover: 'music-studio' })
  })

  it('keeps a Goal lane\'s pick when another Keeper takes over its next Task, or its last old member leaves', () => {
    const goalsBoth = [makeGoal('g-1', 'Launch'), makeGoal('g-2', 'Guide')]
    const before = lanesOf(
      [makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'), makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-2')],
      goalsBoth,
      ['k-a', 'k-b'],
    )
    let overrides = withLaneHeadPick({}, laneOf(before, 'k-a'), { archetype: 'goal', cover: 'music-studio' })
    overrides = withLaneHeadPick(overrides, laneOf(before, 'k-b'), { archetype: 'watch', cover: 'it-studio' })
    // k-a finishes, and k-b takes the Goal's next Task: one Goal against one Keeper, and the Goal decides.
    const handedOver = lanesOf(
      [
        makeTask('t-1', 'Ship', 'Done', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'Done', 'k-b', 'g-2'),
        makeTask('t-3', 'Ship again', 'InProgress', 'k-b', 'g-1'),
      ],
      goalsBoth,
      ['k-a', 'k-b'],
    )
    expect(laneOf(handedOver, 'k-b').goals.map((goal) => goal.id)).toEqual(['g-1'])
    expect(pickOn(overrides, laneOf(handedOver, 'k-b'))).toEqual({ archetype: 'goal', cover: 'music-studio' })

    // A pick made on k-b's own lane while it worked apart does not take over when k-a later leaves.
    let picks = withLaneHeadPick({}, joined(), { archetype: 'watch' })
    picks = withLaneHeadPick(picks, laneOf(apart(), 'k-b'), { archetype: 'solo' })
    const withoutKa = laneOf(lanesOf(
      [makeTask('t-1', 'Ship', 'Done', 'k-a', 'g-1'), makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-1')],
      goals,
      ['k-a', 'k-b'],
    ), 'k-b')
    expect(withoutKa.keepers.map((k) => k.name)).toEqual(['k-b'])
    expect(kindOf(picks, withoutKa)).toBe('watch')
  })

  it('shows a pick a Goal holds over one made before the lane had a Goal, when the two lanes join', () => {
    // L (k-a, k-b, one group) is picked before it serves a Goal; M (g-2, k-m) was picked earlier.
    const goalsBoth = [makeGoal('g-1', 'Launch'), makeGoal('g-2', 'Guide')]
    const plain = ['k-a', 'k-b', 'k-m']
    const early = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [makeKeeper('k-a', { group: 'alpha' }), makeKeeper('k-b', { group: 'alpha' }), makeKeeper('k-m')],
      goals: goalsBoth,
      tasks: [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', null),
        makeTask('t-2', 'Docs', 'InProgress', 'k-b', null),
        makeTask('t-m', 'Index', 'InProgress', 'k-m', 'g-2'),
      ],
    }).lanes
    expect(laneMemberKeys(laneOf(early, 'k-a'))).toEqual(['keeper:k-a', 'keeper:k-b'])
    let overrides = withLaneHeadPick({}, laneOf(early, 'k-m'), { archetype: 'watch' })
    overrides = withLaneHeadPick(overrides, laneOf(early, 'k-a'), { archetype: 'pipeline' })

    // L's Tasks get the Goal g-1: the pick stays.
    const withGoal = lanesOf(
      [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-1'),
        makeTask('t-m', 'Index', 'InProgress', 'k-m', 'g-2'),
      ],
      goalsBoth,
      plain,
    )
    expect(kindOf(overrides, laneOf(withGoal, 'k-a'))).toBe('pipeline')

    // k-m takes a Task of g-1 too, and the two lanes join. g-1 joined after L's pick and holds nothing,
    // while g-2 holds M's pick: the pick a Goal holds shows, though L brings more members.
    const merged = laneOf(lanesOf(
      [
        makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1'),
        makeTask('t-2', 'Docs', 'InProgress', 'k-b', 'g-1'),
        makeTask('t-m', 'Index', 'InProgress', 'k-m', 'g-2'),
        makeTask('t-m2', 'Review', 'InProgress', 'k-m', 'g-1'),
      ],
      goalsBoth,
      plain,
    ), 'k-a')
    expect(laneMemberKeys(merged)).toEqual(['goal:g-1', 'goal:g-2', 'keeper:k-a', 'keeper:k-b', 'keeper:k-m'])
    expect(kindOf(overrides, merged)).toBe('watch')
  })

  it('keeps a cover picked on one lane when the kind is picked on the lane it joins', () => {
    let overrides = withLaneHeadPick({}, laneOf(apart(), 'k-b'), { cover: 'music-studio' })
    overrides = withLaneHeadPick(overrides, laneOf(apart(), 'k-a'), { archetype: 'goal' })
    expect(pickOn(overrides, joined())).toEqual({ archetype: 'goal', cover: 'music-studio' })

    overrides = withLaneHeadPick(overrides, joined(), { archetype: 'pipeline' })
    expect(pickOn(overrides, joined())).toEqual({ archetype: 'pipeline', cover: 'music-studio' })
    // Going back to the automatic head clears both on every member.
    overrides = withLaneHeadPick(overrides, joined(), { archetype: null, cover: null })
    expect(pickOn(overrides, laneOf(apart(), 'k-b'))).toEqual({ archetype: null, cover: null })
  })

  it('saves a pick under the modules of a lane too', () => {
    const lane = buildWorkflowLanes({ rack: makeRack([{ id: 'r-mod', run: 'run-42', outputs: ['out'] }]), subscriptions: null, schedules: [], keepers: [], goals: [], tasks: [] }).lanes[0]!
    expect(laneMemberKeys(lane)).toEqual(['run:run-42', 'mod:r-mod'])
  })

  it('saves a pick under the schedules of a lane too, so a lane made of a schedule has a member to keep it', () => {
    const ping = makeSchedule('s-ping', { kind: 'keeper', keeper: 'k-late', message: 'ping', title: '아침 점검', urgency: null, delivery: null, watch: null })
    expect(laneMemberKeys(laneOf(lanesOf([], [], [], [ping]), 'k-late'))).toEqual(['keeper:k-late', 'sched:s-ping'])
    const sweep = makeSchedule('s-sweep', { kind: 'lane', installation: 'observer', action: {} }, 'running')
    const scheduleOnly = lanesOf([], [], [], [sweep])[0]!
    expect(scheduleOnly.keepers).toEqual([])
    expect(laneMemberKeys(scheduleOnly)).toEqual(['sched:s-sweep'])
    expect(Object.keys(withLaneHeadPick({}, scheduleOnly, { archetype: 'watch' }))).toEqual(['sched:s-sweep'])
  })

  it('stores a pick across a reload, reads none saved in the earlier layout, and none saved under a group', () => {
    const lane = laneOf(lanesOf([makeTask('t-1', 'Ship', 'InProgress', 'k-a', 'g-1')], goals, ['k-a']), 'k-a')
    // A cleared field is a decision too, and it survives the reload that a dropped one would not.
    const saved = withLaneHeadPick(withLaneHeadPick({}, lane, { cover: 'it-studio' }), lane, { archetype: 'watch', cover: null })
    saveLaneHeadOverrides('default', saved)
    expect(loadLaneHeadOverrides('default')).toEqual(saved)
    expect(pickOn(loadLaneHeadOverrides('default'), lane)).toEqual({ archetype: 'watch', cover: null })

    // Picks stored in another layout are not read, even when each entry would parse; picking again saves anew.
    window.localStorage.setItem(
      LANE_HEAD_OVERRIDES_STORAGE_KEY,
      JSON.stringify({ v: 1, workspaces: { default: { 'keeper:k-a': { archetype: { value: 'watch', seq: 1 } } } } }),
    )
    expect(loadLaneHeadOverrides('default')).toEqual({})
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    // The key the earlier build wrote is not read either, even holding picks in this layout.
    window.localStorage.setItem(
      'masc.lanes.headOverrides.v1',
      JSON.stringify({ v: 2, workspaces: { default: { 'keeper:k-a': { archetype: { value: 'watch', seq: 1 } } } } }),
    )
    expect(loadLaneHeadOverrides('default')).toEqual({})
    window.localStorage.removeItem('masc.lanes.headOverrides.v1')

    // Two lanes can share a group, so a group key would show one lane's pick on another.
    const grouped = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [makeKeeper('k-a', { group: 'alpha' })],
      goals: [],
      tasks: [makeTask('t-1', 'Ship', 'InProgress', 'k-a', null)],
    }).lanes[0]!
    expect(grouped.groups).toEqual(['alpha'])
    expect(kindOf({ 'group:alpha': { archetype: { value: 'goal', seq: 1 } } }, grouped)).toBeNull()
  })
})

describe('laneReachOf: a lane offers the patchbay the modules it draws', () => {
  it('names a Keeper-only Add-on of the card, which is not among its runIds', () => {
    const rack = rackOf(
      {
        configuration: {
          directory: '/cfg',
          complete: true,
          issues: [],
          declarations: [
            { id: 'priv-a', source_path: '/cfg/priv-a.toml', enabled: true, instance_id: 'w-pa', source_revision: 's', desired_revision: 'r', application: { kind: 'applied', instance_id: 'w-pa' }, title: 'Priv A', ui_category: null },
          ],
        },
        instances: [
          { instance_id: 'w-pa', addon_id: 'pa', title: 'Priv A', revision: '1', incarnation: '1', run_id: 'rpa', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1, action_schema: null, configuration: { id: 'priv-a', source_path: '/cfg/priv-a.toml', revision: 'r' }, binding: { sources: [] }, visibility: { kind: 'keeper', keeper: 'mate-a' }, package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' } },
        ],
        rows: [],
        coverage: [],
      },
      [],
    )
    const snap = buildWorkflowLanes({ rack, subscriptions: null, schedules: [], keepers: [makeKeeper('mate-a')], goals: [], tasks: [] })
    const card = snap.lanes.find((l) => l.keepers.some((k) => k.name === 'mate-a'))!
    // A Keeper-only module belongs to the Keeper's card but names no shared run.
    expect(card.runIds).toEqual([])
    const reach = laneReachOf(card)
    expect(reach.addonModules).toEqual([{ runId: 'rpa', installationId: 'priv-a' }])
    expect(patchTouchesLane({ cables: [], mounted: ['addon:rpa/priv-a'] }, reach)).toBe(true)
    expect(patchTouchesLane({ cables: [{ fromJack: 'addon:rpa/priv-a.out.summary', toJack: 'group:ops.in.dispatch_one', whenFilter: 'any' }] }, reach)).toBe(true)
  })
})

describe('Keeper lamps: the ACT lamp and the fault state are read apart', () => {
  const turn = (activity: string) => ({
    lane: 'main',
    started_at_unix: 100,
    preview: { status_text: 'running', activity, updated_at_unix: 101, preparation: null, open_activities: [], work_context: null, text_tail: '', last_tool: null, last_failure: null, runtime_id: null, revision: 1 },
  })

  it('maps the roster fault state one-to-one onto how the folded failure reads', () => {
    expect(keeperFaultLight('none')).toBe('none')
    expect(keeperFaultLight('active_fault')).toBe('err')
    expect(keeperFaultLight('recovering_turn')).toBe('retry')
  })

  it('keeps a running Keeper turning while ERR follows its fault state', () => {
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [
        makeKeeper('runs-health-fails', { health: 'failing', runtime_blocker_summary: 'auth expired', active_turn: turn('streaming') }),
        makeKeeper('runs-attempt-fails', { active_turn: turn('failed') }),
        makeKeeper('runs-clean', { active_turn: turn('streaming') }),
        makeKeeper('idle-blocked', { runtime_blocker_summary: 'auth expired' }),
        makeKeeper('paused-keeper', { paused: true }),
      ],
      goals: [],
      // A held Task puts the paused Keeper in a lane, where its lamps are drawn.
      tasks: [makeTask('t-paused', '멈춘 채 쥔 Task', 'InProgress', 'paused-keeper', null)],
    })
    const node = (name: string) => snap.lanes.flatMap((lane) => lane.keepers).find((k) => k.name === name)!
    const spot = (name: string) => snap.spotlight.find((s) => s.name === name)

    // Past failures with a turn that goes on are a retry (amber); a failed attempt inside the turn is a fault (red).
    expect(keeperActivity(node('runs-health-fails'), 'live')).toBe('turning')
    expect(node('runs-health-fails').faultState).toBe('recovering_turn')
    expect(keeperActivity(node('runs-attempt-fails'), 'live')).toBe('turning')
    expect(node('runs-attempt-fails').faultState).toBe('active_fault')
    expect(keeperActivity(node('runs-clean'), 'live')).toBe('turning')
    expect(node('runs-clean').faultState).toBe('none')

    expect(keeperActivity(node('idle-blocked'), 'live')).toBe('idle')
    expect(spot('idle-blocked')?.statusKind).toBe('failing')

    expect(keeperActivity(node('paused-keeper'), 'live')).toBe('down')

    // A flow's ACT lamp takes its most active Keeper; a flow with no Keeper draws no lamp.
    expect(laneActivity([node('paused-keeper'), node('idle-blocked')], 'live')).toBe('idle')
    expect(laneActivity([node('paused-keeper'), node('runs-clean')], 'live')).toBe('turning')
    expect(laneActivity([node('paused-keeper')], 'live')).toBe('down')
    expect(laneActivity([], 'live')).toBeNull()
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
  const turn = {
    lane: 'main',
    started_at_unix: 100,
    preview: { status_text: 'running', activity: 'streaming', updated_at_unix: 101, preparation: null, open_activities: [], work_context: { task_id: 't-x', start_reasons: [] }, text_tail: '', last_tool: null, last_failure: null, runtime_id: null, revision: 1 },
  }
  const snap = buildWorkflowLanes({
    rack: null,
    subscriptions: null,
    schedules: [],
    keepers: [makeKeeper('k-base', { active_turn: turn })],
    goals: [],
    tasks: [makeTask('t-x', '쥔 Task', 'InProgress', 'k-base', null)],
  })
  const turning = snap.lanes.flatMap((lane) => lane.keepers).find((k) => k.name === 'k-base')!
  const stopped = { ...turning, running: false, resting: false, offline: false, paused: false, needsOperatorStart: false }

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
    expect(laneActivity([turning, { ...stopped, paused: true }], 'unseen')).toBe('down')
    expect(laneActivity([{ ...turning, roster: null }, { ...stopped, resting: true }], 'live')).toBe('resting')
  })
})

describe('taskDrive: whether a held Task moves now', () => {
  it('marks the Task the running turn names, and holds other held Tasks as not moving', () => {
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [
        makeKeeper('turning-keeper', {
          active_turn: {
            lane: 'main',
            started_at_unix: 100,
            preview: { status_text: 'running', activity: 'streaming', updated_at_unix: 101, preparation: null, open_activities: [], work_context: { task_id: 't-now', start_reasons: [] }, text_tail: '', last_tool: null, last_failure: null, runtime_id: null, revision: 1 },
          },
        }),
        makeKeeper('turning-no-task', {
          active_turn: {
            lane: 'main',
            started_at_unix: 100,
            preview: { status_text: 'running', activity: 'streaming', updated_at_unix: 101, preparation: null, open_activities: [], work_context: null, text_tail: '', last_tool: null, last_failure: null, runtime_id: null, revision: 1 },
          },
        }),
        makeKeeper('idle-keeper'),
      ],
      goals: [],
      tasks: [
        makeTask('t-now', '지금', 'InProgress', 'turning-keeper', null),
        makeTask('t-held', '쥐고만 있음', 'InProgress', 'turning-keeper', null),
        makeTask('t-todo', '아직', 'Todo', 'turning-keeper', null),
        makeTask('t-blind', '턴이 Task 를 안 밝힘', 'Claimed', 'turning-no-task', null),
        makeTask('t-idle', '멈춘 Keeper', 'InProgress', 'idle-keeper', null),
      ],
    })
    const keeper = (name: string) => snap.lanes.flatMap((lane) => lane.keepers).find((k) => k.name === name)!
    const drive = (name: string, taskId: string) => {
      const k = keeper(name)
      return taskDrive(k.assignedTasks.find((t) => t.id === taskId)!, k, 'live')
    }
    expect(drive('turning-keeper', 't-now')).toBe('this_turn')
    expect(drive('turning-keeper', 't-held')).toBe('not_now')
    expect(drive('turning-keeper', 't-todo')).toBeNull()
    expect(drive('turning-no-task', 't-blind')).toBe('unknown')
    expect(drive('idle-keeper', 't-idle')).toBe('not_now')

    // A flow counts the Tasks its running turns hold, apart from Tasks it cannot tell about.
    const allKeepers = snap.lanes.flatMap((lane) => lane.keepers)
    expect(countTaskDrives(allKeepers, 'live')).toEqual({ moving: 1, unknown: 1 })
    expect(countTaskDrives(allKeepers.filter((k) => k.name !== 'turning-keeper' && k.name !== 'turning-no-task'), 'live')).toEqual({ moving: 0, unknown: 0 })
    expect(countTaskDrives([], 'live')).toEqual({ moving: 0, unknown: 0 })

    // Turns that are not read are not drawn as running: a Task they held reads unknown, not this_turn.
    expect(drive('turning-keeper', 't-now')).toBe('this_turn')
    const turningKeeper = keeper('turning-keeper')
    expect(taskDrive(turningKeeper.assignedTasks.find((t) => t.id === 't-now')!, turningKeeper, 'unseen')).toBe('unknown')
    expect(countTaskDrives(allKeepers, 'unseen').moving).toBe(0)
  })

  it('writes the footer line from the counts without calling unknown "none"', () => {
    expect(taskDriveSummary({ moving: 2, unknown: 0 })).toEqual({ light: 'pulse', text: '지금 턴이 잡은 Task 2건' })
    expect(taskDriveSummary({ moving: 1, unknown: 3 })).toEqual({ light: 'pulse', text: '지금 턴이 잡은 Task 1건 · 확인 안 됨 3건' })
    expect(taskDriveSummary({ moving: 0, unknown: 2 })).toEqual({ light: 'unseen', text: '확인 안 됨 2건' })
    expect(taskDriveSummary({ moving: 0, unknown: 0 })).toEqual({ light: 'dim', text: '지금 턴이 잡은 Task 없음' })
  })
})

describe('WorkflowsTab DOM integration', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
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
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    container.remove()
    vi.restoreAllMocks()
  })

  it('renders live Keeper activity, toggles subscription wake, and submits composer actions', async () => {
    const savedBodies: Array<{ url: string; body: Record<string, unknown> }> = []
    let currentWake = false

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      const method = (init?.method ?? 'GET').toUpperCase()
      const parsedBody = typeof init?.body === 'string' ? (JSON.parse(init.body) as Record<string, unknown>) : {}

      if (url === '/api/v1/lane-addons') {
        return jsonResponse({
          configuration: {
            directory: '/cfg',
            complete: true,
            issues: [],
            declarations: [{
              id: 'docs',
              source_path: '/cfg/docs.toml',
              enabled: true,
              instance_id: 'w-docs',
              source_revision: 's1',
              desired_revision: 'r1',
              application: { kind: 'applied', instance_id: 'w-docs' },
              title: 'Docs Watcher',
              ui_category: 'analysis',
            }],
          },
          instances: [{
            instance_id: 'w-docs',
            addon_id: 'docs',
            title: 'Docs Watcher',
            revision: '1',
            incarnation: 'i1',
            run_id: 'study',
            runtime_presence: 'live',
            phase: { kind: 'attached' },
            observation_seq: 3,
            rows_count: 5,
            action_schema: null,
            configuration: { id: 'docs', source_path: '/cfg/docs.toml', revision: 'r1' },
            binding: { sources: [] },
            visibility: { kind: 'shared' },
            package: {
              outputs: { changes: {} },
              exported_tools: [],
              contributions: ['observe'],
              refresh_policy: 'every_hint',
              model_access: 'disabled',
            },
          }],
          rows: [],
          coverage: [],
        })
      }

      if (url === SUBSCRIPTIONS_PATH && method === 'POST') {
        if (parsedBody.operation === 'save') {
          savedBodies.push({ url, body: parsedBody })
          const subs = parsedBody.subscriptions as Array<{ wake?: boolean }>
          currentWake = Boolean(subs[0]?.wake)
        }
        return jsonResponse({
          source_path: '/cfg/lane-subscriptions.toml',
          source_revision: 'rev-sub-1',
          subscriptions: [{
            keeper_name: 'researcher',
            run_id: 'study',
            installation_id: 'docs',
            output_id: 'changes',
            wake: currentWake,
          }],
          reader_states: [{
            subscription: {
              keeper_name: 'researcher',
              run_id: 'study',
              installation_id: 'docs',
              output_id: 'changes',
              wake: currentWake,
            },
            instance_id: 'w-docs',
            after_sequence: 1,
            latest_sequence: 3,
            new_observations: true,
            replaced: false,
          }],
        })
      }

      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [],
          total_count: 0,
          truncated: false,
          next_cursor: null,
          keeper_targets: ['researcher'],
          counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 },
        })
      }

      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-1', '문서 검증 완료', 'AWAITING_CONFIRMATION')],
        })
      }

      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{
            id: 't-1',
            title: '변경 사항 요약',
            status: 'InProgress',
            priority: 2,
            assignee: 'researcher',
            goal_id: 'g-1',
          }],
        })
      }

      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [{
            name: 'researcher',
            status: 'active',
            phase: 'ready',
            health: 'ok',
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'rt-1',
          }],
        })
      }

      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [{
            name: 'researcher',
            status: 'ok',
            active_turn: {
              turn_id: 'turn-1',
              started_at_unix: 100,
              preview: {
                revision: 1,
                status_text: 'masc_lane_updates 실행 중',
                activity: 'tool_running',
                updated_at_unix: 101,
                preparation: null,
                open_activities: [{ kind: 'tool', name: 'masc_lane_updates', since_unix: 100 }],
              },
            },
          }],
        })
      }

      if (url === '/api/v1/tools/masc_schedule_create') {
        savedBodies.push({ url, body: parsedBody })
        return jsonResponse({ ok: true })
      }

      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-researcher"]')).not.toBeNull()
    })

    expect(container.querySelector('[data-testid="lane-goal-g-1"]')?.textContent).toContain('문서 검증 완료')
    expect(container.querySelector('[data-testid="lane-keeper-doing-researcher"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-source-warnings"]')).toBeNull()

    // Toggle subscription wake ON inline.
    const wakeBtn = container.querySelector('[data-testid="lane-wake-toggle-researcher-docs-changes"]') as HTMLButtonElement
    expect(wakeBtn.textContent?.trim()).toBe('참조만')
    expect(wakeBtn.getAttribute('aria-label')).toContain('researcher')
    expect(wakeBtn.getAttribute('aria-pressed')).toBe('false')
    await act(async () => {
      fireEvent.click(wakeBtn)
    })
    await waitFor(() => {
      expect(savedBodies.some((r) => r.url === SUBSCRIPTIONS_PATH)).toBe(true)
    })
    const subSave = savedBodies.find((r) => r.url === SUBSCRIPTIONS_PATH)!
    expect(subSave.body).toMatchObject({
      operation: 'save',
      expected_source_revision: 'rev-sub-1',
      subscriptions: [{ keeper_name: 'researcher', wake: true }],
    })

    // Open composer and create a one-shot wake schedule.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-create-workflow-btn"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-composer-form"]')).not.toBeNull()
    })
    await act(async () => {
      fireEvent.submit(container.querySelector('[data-testid="lanes-composer-form"]') as HTMLFormElement)
    })
    await waitFor(() => {
      expect(savedBodies.some((r) => r.url === '/api/v1/tools/masc_schedule_create')).toBe(true)
    })
    const schedCreate = savedBodies.find((r) => r.url === '/api/v1/tools/masc_schedule_create')!
    expect(schedCreate.body).toMatchObject({ keeper_name: 'researcher', due_in_sec: 1, recurrence_kind: 'one_shot' })
  })

  it('does not request subscription configuration for non-admin member sessions', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', authMethods: AUTH_METHODS, csrfToken: 'csrf-2' })
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({
          configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] },
          instances: [],
          rows: [],
          coverage: [],
        })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [],
          total_count: 0,
          truncated: false,
          next_cursor: null,
          keeper_targets: [],
          counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 },
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(requestedUrls).toContain('/api/v1/lane-addons')
    })
    expect(requestedUrls).not.toContain(SUBSCRIPTIONS_PATH)
  })

  it('disambiguates lane IDs across entity kinds, trims assignees, ignores serving rest state, and isolates Done tasks', () => {
    const snap = buildWorkflowLanes({
      schedules: [],
      rack: null,
      subscriptions: null,
      keepers: [
        {
          ...makeKeeper('alpha'),
          runtime_path_rest: { status: 'serving', summary: 'ok', until_unix: null, consecutive_failures: 0 } as unknown as KeeperRosterItem['runtime_path_rest'],
        },
        makeKeeper('done-only'),
      ],
      goals: [
        makeGoal('alpha', 'Alpha Goal', 'Executing'),
        makeGoal('closed-g', 'Closed Goal', 'Completed'),
      ],
      tasks: [
        makeTask('t-space', 'Trimmed assignee task', 'InProgress', ' alpha ', 'alpha'),
        makeTask('t-closed', 'Old done task', 'Done', 'done-only', 'closed-g'),
      ],
    })
    expect(snap.lanes).toHaveLength(1)
    expect(snap.lanes[0]!.id).toBe('lane:goal:alpha')
    expect(snap.lanes[0]!.keepers[0]!.activeTaskCount).toBe(1)
    expect(snap.lanes[0]!.keepers[0]!.resting).toBe(false)
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['done-only'])
  })

  it('surfaces the goal store reason when planning reports the store unavailable', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: null, subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'GoalStoreUnavailable',
          reason: 'UNREADABLE',
          field: null,
          file: 'goals.json',
          mirror: { status: 'MIRROR_ABSENT', goalCount: null },
          resetStep: 'RESTORE_PERMISSION',
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain('Goal 목록:')
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain('goals.json')
    })
  })

  const mountKeeperWithTurns = async (turnsAnswer: () => Response) => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [{
            name: 'researcher',
            status: 'active',
            phase: 'ready',
            health: 'ok',
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'rt-1',
          }],
        })
      }
      if (url.includes('/turns')) return turnsAnswer()
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-1', title: '쥔 Task', status: 'InProgress', priority: 2, assignee: 'researcher', goal_id: null }],
        })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      return jsonResponse({})
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-workflow-card"] .ln-actor-badges .ln-lamps')).not.toBeNull()
    })
    return container.querySelector('[data-testid="lane-workflow-card"] .ln-actor-badges .ln-lamps')!
  }

  it('draws a Keeper as unobserved, not as having no turn, while the turns cannot be read', async () => {
    const lamps = await mountKeeperWithTurns(() => new Response('turns are down', { status: 500 }))
    expect(lamps.getAttribute('data-act')).toBe('unseen')
    expect(container.querySelector('[data-testid="lane-task-t-1"]')?.getAttribute('data-drive')).toBe('unknown')
    expect(container.querySelector('.ln-goal-moving')?.getAttribute('data-moving')).toBe('false')
  })

  it('draws the same Keeper as idle once the turns are read and none runs', async () => {
    const lamps = await mountKeeperWithTurns(() => jsonResponse({ keepers: [] }))
    expect(lamps.getAttribute('data-act')).toBe('dim')
    expect(container.querySelector('[data-testid="lane-task-t-1"]')?.getAttribute('data-drive')).toBe('not_now')
  })

  it('keeps the lanes it drew and names each source when a refresh fails for a reason that may pass', async () => {
    // What a gateway in front of the server answers while the server restarts.
    let gatewayDown = false
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (gatewayDown) return new Response('Bad Gateway', { status: 502 })
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({
          configuration: {
            directory: '/cfg',
            complete: true,
            issues: [],
            declarations: [{
              id: 'docs',
              source_path: '/cfg/docs.toml',
              enabled: true,
              instance_id: 'w-docs',
              source_revision: 's1',
              desired_revision: 'r1',
              application: { kind: 'applied', instance_id: 'w-docs' },
              title: 'Docs Watcher',
              ui_category: 'analysis',
            }],
          },
          instances: [{
            instance_id: 'w-docs',
            addon_id: 'docs',
            title: 'Docs Watcher',
            revision: '1',
            incarnation: 'i1',
            run_id: 'study',
            runtime_presence: 'live',
            phase: { kind: 'attached' },
            observation_seq: 3,
            rows_count: 5,
            action_schema: null,
            configuration: { id: 'docs', source_path: '/cfg/docs.toml', revision: 'r1' },
            binding: { sources: [] },
            visibility: { kind: 'shared' },
            package: {
              outputs: { changes: {} },
              exported_tools: [],
              contributions: ['observe'],
              refresh_policy: 'every_hint',
              model_access: 'disabled',
            },
          }],
          rows: [],
          coverage: [],
        })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        const subscription = { keeper_name: 'researcher', run_id: 'study', installation_id: 'docs', output_id: 'changes', wake: false }
        return jsonResponse({
          source_path: '/cfg/lane-subscriptions.toml',
          source_revision: 'rev-sub-1',
          subscriptions: [subscription],
          reader_states: [{ subscription, instance_id: 'w-docs', after_sequence: 1, latest_sequence: 3, new_observations: true, replaced: false }],
        })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-1', '문서 검증 완료', 'AWAITING_CONFIRMATION')],
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-1', title: '변경 사항 요약', status: 'InProgress', priority: 2, assignee: 'researcher', goal_id: 'g-1' }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [{
            name: 'researcher',
            status: 'active',
            phase: 'ready',
            health: 'ok',
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'rt-1',
          }],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    // The entries the tab shares with the Add-ons and Tasks views, and its own two.
    const sourceKeys = [
      'runtime:lane-addons',
      'runtime:lane-addons-asks',
      'runtime:lane-subscriptions',
      'lanes:schedules',
      WORKFLOWS_GRAPHQL_KEY,
      'work:tasks:execution',
    ]
    const pressRefresh = () => act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    const retained = () => container.querySelector('[data-testid="lanes-source-retained"]')
    const unread = () => container.querySelector('[data-testid="lanes-source-warnings"]')
    const wakeToggle = () => container.querySelector('[data-testid="lane-wake-toggle-researcher-docs-changes"]')
    const goalCard = () => container.querySelector('[data-testid="lane-goal-g-1"]')
    const keeperCard = () => container.querySelector('[data-testid="lane-keeper-researcher"]')
    // The refresh button stays busy until the load its press started has run to its end.
    const refreshSettled = () => waitFor(() => {
      expect(container.querySelector('.refresh-btn')?.getAttribute('aria-busy')).not.toBe('true')
    }, { timeout: 4000 })

    // The page's mark starts at SNAPSHOT, whatever an earlier test left.
    resetObserverStateForTests()
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      for (const key of sourceKeys) expect(resourceCache.peek(key)?.kind).toBe('value')
      expect(goalCard()).not.toBeNull()
      expect(keeperCard()).not.toBeNull()
      expect(wakeToggle()).not.toBeNull()
      // No stream is connected here, so the load that opened the tab marks the page SYNCED when it ends.
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    expect(retained()).toBeNull()
    expect(unread()).toBeNull()

    gatewayDown = true
    markViewSnapshot()
    await pressRefresh()
    await waitFor(() => {
      for (const source of ['Add-on 목록', 'Add-on 질문', '구독 설정', '예약 원장', 'Goal 목록', 'Task 목록', 'Keeper 목록']) {
        expect(retained()?.textContent).toContain(`${source}: HTTP 502`)
      }
      // Who is working or connected right now is not kept.
      expect(unread()?.textContent).toContain('Keeper 실행 상태: HTTP 502')
      expect(unread()?.textContent).toContain('접속 에이전트 목록: HTTP 502')
    })
    expect(unread()?.textContent).not.toContain('Task 목록')
    // The lanes drawn from the earlier reads are still on the page.
    expect(goalCard()?.textContent).toContain('문서 검증 완료')
    expect(keeperCard()).not.toBeNull()
    // The entries say what their reads answered, for the views that show a failure instead.
    for (const key of sourceKeys) expect(resourceCache.peek(key)?.kind).toBe('failed')
    // A kept configuration is drawn and not offered for editing.
    expect(wakeToggle()).toBeNull()
    // The load has ended, and a page that draws values it could not read again is not marked caught up.
    await refreshSettled()
    expect(viewProvenance.peek()).toBe('SNAPSHOT')

    gatewayDown = false
    await pressRefresh()
    await waitFor(() => {
      expect(retained()).toBeNull()
      expect(unread()).toBeNull()
      expect(wakeToggle()).not.toBeNull()
      expect(goalCard()).not.toBeNull()
      expect(viewProvenance.peek()).toBe('SYNCED')
    })
    // The press keeps its label up for its minimum time; a test that ends first leaves that
    // timer to set state after the file's window is gone.
    await refreshSettled()
  })

  it('reports a source it never read as unread, with nothing to keep', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => new Response('Bad Gateway', { status: 502 }))
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      const unread = container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent
      for (const source of ['Add-on 목록', 'Add-on 질문', '구독 설정', '예약 원장', 'Goal 목록', 'Task 목록', 'Keeper 목록']) {
        expect(unread).toContain(`${source}: HTTP 502`)
      }
      expect(container.querySelector('[data-testid="lanes-source-retained"]')).toBeNull()
    })
  })

  it('lists the schedule ledger once when its last answer was that it could not be read', async () => {
    let gatewayDown = false
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (gatewayDown) return new Response('Bad Gateway', { status: 502 })
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: null, subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) return jsonResponse({ schedule_store_read_error: 'ledger locked' })
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    const retained = () => container.querySelector('[data-testid="lanes-source-retained"]')?.textContent
    const unread = () => container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(unread()).toContain('예약 원장: ledger locked')
      expect(resourceCache.peek('work:tasks:execution')?.kind).toBe('value')
    })

    gatewayDown = true
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(resourceCache.peek('lanes:schedules')?.kind).toBe('failed')
      expect(retained()).toContain('Task 목록: HTTP 502')
    })
    // The ledger had no rows to keep: it stays under what could not be read, with the reason it gave.
    expect(retained()).not.toContain('예약 원장')
    expect(unread()).toContain('예약 원장: ledger locked')
  })

  it('renders Live Spotlight, external agent chip, task links, and filters by lens and search without portrait fetches', async () => {
    const requestedUrls: string[] = []
    const onNavigate = vi.fn()

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse(
          {
            __typename: 'PlanningSnapshot',
            goals: [jsonGoal('g-live', '실시간 API 점검', 'EXECUTING')],
          },
          {
            clients: [
              { name: 'researcher', status: 'ACTIVE' },
              { name: 'standby-bot', status: 'ACTIVE' },
              { name: 'claude-069f6a65', status: 'ACTIVE' },
            ],
          },
        )
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            {
              id: 'task-101',
              title: 'API 계약 점검',
              status: 'InProgress',
              priority: 1,
              assignee: 'researcher',
              goal_id: 'g-live',
            },
            {
              id: 'task-202',
              title: 'PR 리뷰 반영',
              status: 'InProgress',
              priority: 2,
              assignee: 'claude-069f6a65',
              goal_id: null,
            },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [
            {
              schedule_id: 'sched-standby',
              schedule_instance_id: 'sched-standby-1',
              status: 'scheduled',
              due_at_iso: '2026-12-08T00:00:00.000Z',
              next_due_at_iso: '2026-12-08T00:00:00.000Z',
              recurrence_kind: 'daily',
              recurrence: { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: 'Asia/Seoul' },
              payload: {
                kind: 'masc.keeper_wake',
                body: { keeper_name: 'standby-bot', title: '아침 점검', message: 'ping' },
              },
              payload_keeper_name: 'standby-bot',
            },
          ],
          total_count: 1,
          truncated: false,
          next_cursor: null,
          keeper_targets: ['standby-bot'],
          counts: { active: 1, due: 0, delivered: 0, terminal_without_success: 0 },
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            {
              name: 'researcher',
              status: 'active',
              phase: 'ready',
              health: 'ok',
              paused: false,
              keepalive_running: true,
              activation_mode: 'always',
              runtime_id: 'anthropic.claude-sonnet-4_deadbeef',
              meta: { sandbox_profile: 'docker' },
            },
            {
              name: 'offline-bot',
              status: 'offline',
              phase: 'offline',
              health: 'offline',
              paused: false,
              keepalive_running: false,
              activation_mode: 'always',
              runtime_id: 'zai.glm-5_11223344',
            },
            {
              name: 'standby-bot',
              status: 'active',
              phase: 'ready',
              health: 'ok',
              paused: false,
              keepalive_running: true,
              activation_mode: 'always',
              runtime_id: 'openai.gpt-5.4',
            },
          ],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [
            {
              name: 'researcher',
              status: 'ok',
              active_turn: {
                lane: 'main',
                turn_id: 'turn-101',
                started_at_unix: 100,
                preview: {
                  revision: 1,
                  status_text: 'bash 실행 중',
                  activity: 'tool',
                  updated_at_unix: 101,
                  preparation: null,
                  work_context: { task_id: 'task-101', start_reasons: ['mention_pending'] },
                  text_tail: 'diffs verified',
                  open_activities: [{
                    kind: 'tool',
                    tool_use_id: 't1',
                    name: 'bash',
                    stage: 'executing',
                    started_at_unix: 100,
                    since_unix: 100,
                    cohort: null,
                    reach: 'sandbox',
                  }],
                },
              },
            },
            {
              name: 'offline-bot',
              status: 'ok',
              active_turn: null,
              waiting: {
                state: 'waiting',
                waiting_count: 2,
                state_holding_count: 2,
                due_at: null,
                waiting_heads: [
                  { source: 'schedule', what: '일일 점검 도래', next_action: 'operator_start_keeper', due_at: null },
                ],
              },
            },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate, onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-live-spotlight"]')).not.toBeNull()
    })

    // Zero portrait fetches triggered by KeeperBadge sigil variant.
    expect(requestedUrls.some((u) => u.includes('portrait.png'))).toBe(false)

    // Spotlight renders running Keeper, offline queued Keeper, and external coding agent.
    const spotlight = container.querySelector('[data-testid="lanes-live-spotlight"]')!
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-researcher"]')?.textContent).toContain('claude-sonnet-4')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-researcher"]')?.textContent).toContain('샌드박스')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-researcher"]')?.textContent).toContain('sandbox:docker')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-researcher"]')?.textContent).toContain('멘션 도착')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-researcher"]')?.textContent).toContain('task-101')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-offline-bot"]')?.textContent).toContain('기동 필요')
    expect(spotlight.querySelector('[data-testid="lanes-spotlight-card-claude-069f6a65"]')?.textContent).toContain('외부 에이전트')

    // External agent is never labeled 미등록; clicking its task navigates to ROUTE.workTasks.
    const extNode = container.querySelector('[data-testid="lane-keeper-claude-069f6a65"]')!
    expect(extNode.textContent).toContain('외부 에이전트')
    expect(extNode.textContent).not.toContain('미등록')

    const extTaskBtn = container.querySelector('[data-testid="lane-task-task-202"]') as HTMLButtonElement
    expect(extTaskBtn.textContent).toContain('PR 리뷰 반영')
    fireEvent.click(extTaskBtn)
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks/task-202')

    // Default `active` lens hides standby-bot.
    expect(container.querySelector('[data-testid="lane-keeper-standby-bot"]')).toBeNull()

    // `blocked` lens focuses on offline-bot (needs operator start).
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-lens-blocked"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-keeper-offline-bot"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-claude-069f6a65"]')).toBeNull()

    // `all` lens reveals standby-bot.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-keeper-standby-bot"]')).not.toBeNull()

    // Search filters by Task ID and shows empty filter card when nothing matches.
    const search = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(search, { target: { value: 'task-202' } })
    })
    expect(container.querySelectorAll('[data-testid="lane-workflow-card"]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="lane-keeper-claude-069f6a65"]')).not.toBeNull()

    await act(async () => {
      fireEvent.change(search, { target: { value: 'no-such-lane-xyz' } })
    })
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')).not.toBeNull()
  })

  it('keeps standby lanes searchable during autoShowingAll fallback and surfaces waiting_errors + empty-head queues', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [
            {
              schedule_id: 'sched-quiet',
              schedule_instance_id: 'sched-quiet-1',
              status: 'scheduled',
              due_at_iso: '2026-12-08T00:00:00.000Z',
              next_due_at_iso: '2026-12-08T00:00:00.000Z',
              recurrence_kind: 'daily',
              recurrence: { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: 'Asia/Seoul' },
              payload: {
                kind: 'masc.keeper_wake',
                body: { keeper_name: 'quiet-bot', title: '아침 점검', message: 'ping' },
              },
              payload_keeper_name: 'quiet-bot',
            },
          ],
          total_count: 1,
          truncated: false,
          next_cursor: null,
          keeper_targets: ['quiet-bot'],
          counts: { active: 1, due: 0, delivered: 0, terminal_without_success: 0 },
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            {
              name: 'quiet-bot',
              status: 'active',
              phase: 'ready',
              health: 'ok',
              paused: false,
              keepalive_running: true,
              activation_mode: 'always',
              runtime_id: 'openai.gpt-5.4',
            },
          ],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          waiting_errors: [{ what: 'inventory locked' }],
          keepers: [
            { name: 'quiet-bot', status: 'ok', active_turn: null },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-quiet-bot"]')).not.toBeNull()
    })
    // Waiting read error is surfaced both in warnings banner and inside the lane cell.
    expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain('대기열 조회 실패')
    expect(container.textContent).toContain('대기 목록 읽기 실패')

    // Searching while autoShowingAll is active keeps matching standby lanes visible.
    const search = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(search, { target: { value: 'quiet' } })
    })
    expect(container.querySelector('[data-testid="lane-keeper-quiet-bot"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')).toBeNull()
  })

  it('renders queue box count even when waiting_heads is empty', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [{ name: 'busy-q', status: 'active', phase: 'ready', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' }],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [{
            name: 'busy-q',
            status: 'ok',
            active_turn: null,
            waiting: { state: 'waiting', waiting_count: 2, state_holding_count: 2, due_at: null, waiting_heads: [] },
          }],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-busy-q"]')).not.toBeNull()
    })
    expect(container.textContent).toContain('대기열 2건')
  })

  it('renders cross-card directive jump chips without nested buttons and folds large Keeper tables while keeping urgent Keepers visible', async () => {
    const groupNames = ['k-run', 'k-fail', 'k-idle-1', 'k-idle-2', 'k-idle-3', 'k-idle-4', 'k-idle-5']
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-big', '대규모 그룹 목표', 'EXECUTING')],
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: groupNames.map((name, idx) => ({
            id: `t-big-${idx}`,
            title: `작업 ${name}`,
            status: 'Todo',
            priority: 2,
            assignee: name,
            goal_id: 'g-big',
          })),
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [
            {
              schedule_id: 's-h1',
              status: 'due',
              requested_by: { id: 'coord', kind: 'automated_actor' },
              payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'rev-a', title: '리뷰 A', message: 'go' } },
            },
            {
              schedule_id: 's-h2',
              status: 'scheduled',
              requested_by: { id: 'coord', kind: 'automated_actor' },
              payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'rev-b', title: '리뷰 B', message: 'go' } },
            },
          ],
          total_count: 2,
          truncated: false,
          next_cursor: null,
          keeper_targets: ['rev-a', 'rev-b'],
          counts: { active: 2, due: 1, delivered: 0, terminal_without_success: 0 },
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            ...groupNames.map((name) => ({
              name,
              status: 'active',
              phase: 'ready',
              health: name === 'k-fail' ? 'failing' : 'ok',
              runtime_blocker_summary: name === 'k-fail' ? 'auth error' : null,
              paused: false,
              keepalive_running: true,
              activation_mode: 'always',
              runtime_id: 'openai.gpt-5.4',
            })),
            { name: 'coord', status: 'active', phase: 'ready', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'rev-a', status: 'active', phase: 'ready', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'rev-b', status: 'active', phase: 'ready', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
          ],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [
            {
              name: 'k-run',
              status: 'ok',
              active_turn: { lane: 'main', started_at_unix: 100, preview: { status_text: '실행 중', activity: 'streaming', updated_at_unix: 101, preparation: null } },
            },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-k-run"]')).not.toBeNull()
    })

    // Zero nested buttons anywhere in the rendered tree.
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Large 7-keeper lane folds 2 excess standby rows while keeping k-run and k-fail visible.
    expect(container.querySelector('[data-testid="lane-keeper-k-run"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-k-fail"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-k-idle-5"]')).toBeNull()
    const moreBtn = container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-big"]') as HTMLButtonElement
    expect(moreBtn.textContent).toContain('+2명 작업자 더 보기')

    // Searching a folded Keeper auto-expands the lane so it is visible immediately.
    const search = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(search, { target: { value: 'k-idle-5' } })
    })
    expect(container.querySelector('[data-testid="lane-keeper-k-idle-5"]')).not.toBeNull()

    await act(async () => {
      fireEvent.change(search, { target: { value: '' } })
    })
    expect(container.querySelector('[data-testid="lane-keeper-k-idle-5"]')).toBeNull()

    // Explicit expand + collapse toggle works.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-big"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-keeper-k-idle-5"]')).not.toBeNull()
    const collapseBtn = Array.from(container.querySelectorAll('button')).find(
      (b) => b.textContent?.trim() === '작업자 접기',
    ) as HTMLButtonElement
    expect(collapseBtn).toBeDefined()
    await act(async () => {
      fireEvent.click(collapseBtn)
    })
    expect(container.querySelector('[data-testid="lane-keeper-k-idle-5"]')).toBeNull()

    // While still on `active` lens, rev-b (standby) is hidden; clicking coord's outbound jump chip
    // has a distinct accessible name, switches to `all` lens, and focuses rev-b's card.
    expect(container.querySelector('[data-testid="lane-keeper-rev-b"]')).toBeNull()
    const jumpToRevB = container.querySelector('[data-testid="lane-directive-to-coord-rev-b"]') as HTMLButtonElement
    expect(jumpToRevB).not.toBeNull()
    expect(jumpToRevB.getAttribute('aria-label')).toBe('rev-b 흐름으로 이동')

    await act(async () => {
      fireEvent.click(jumpToRevB)
    })
    const jumpFromCoord = container.querySelector('[data-testid="lane-directive-from-rev-b-coord"]') as HTMLButtonElement
    expect(jumpFromCoord).not.toBeNull()
    expect(jumpFromCoord.getAttribute('aria-label')).toBe('coord 흐름으로 이동')
    const revBCard = container.querySelector('[data-testid="lane-keeper-rev-b"]')?.closest('[data-testid="lane-workflow-card"]')
    expect(revBCard?.getAttribute('data-focused')).toBe('true')
  })

  it('summarizes folded awaiting-verification, active-task, queued, and resting Keepers without double-counting', async () => {
    const names = [
      'h-run-1',
      'h-run-2',
      'h-run-3',
      'h-fail-1',
      'h-verify-a',
      'h-verify-b',
      'h-active',
      'h-queued',
      'h-rest',
    ]
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-hints', '접힘 힌트 목표', 'EXECUTING')],
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 'th-1', title: 'run 1', status: 'Todo', priority: 2, assignee: 'h-run-1', goal_id: 'g-hints' },
            { id: 'th-2', title: 'run 2', status: 'Todo', priority: 2, assignee: 'h-run-2', goal_id: 'g-hints' },
            { id: 'th-3', title: 'run 3', status: 'Todo', priority: 2, assignee: 'h-run-3', goal_id: 'g-hints' },
            { id: 'th-4', title: 'fail 1', status: 'Todo', priority: 2, assignee: 'h-fail-1', goal_id: 'g-hints' },
            { id: 'th-5a', title: 'verify top', status: 'AwaitingVerification', priority: 1, assignee: 'h-verify-a', goal_id: 'g-hints' },
            { id: 'th-5b', title: 'verify top active', status: 'InProgress', priority: 2, assignee: 'h-verify-a', goal_id: 'g-hints' },
            // h-verify-b has awaiting-verification + in-progress + queued items to verify single highest-priority count.
            { id: 'th-6a', title: 'verify fold', status: 'AwaitingVerification', priority: 1, assignee: 'h-verify-b', goal_id: 'g-hints' },
            { id: 'th-6b', title: 'active overlap', status: 'InProgress', priority: 2, assignee: 'h-verify-b', goal_id: 'g-hints' },
            // h-queued has both InProgress + queued items to verify queued > working exclusivity (matching Spotlight).
            { id: 'th-7', title: 'active fold', status: 'InProgress', priority: 2, assignee: 'h-active', goal_id: 'g-hints' },
            { id: 'th-8', title: 'queued overlap fold', status: 'InProgress', priority: 2, assignee: 'h-queued', goal_id: 'g-hints' },
            { id: 'th-9', title: 'resting fold', status: 'Todo', priority: 2, assignee: 'h-rest', goal_id: 'g-hints' },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: names.map((name) => ({
            name,
            status: 'active',
            phase: 'ready',
            health: name === 'h-fail-1' ? 'failing' : 'ok',
            runtime_blocker_summary: name === 'h-fail-1' ? 'provider error' : null,
            runtime_path_rest: name === 'h-rest'
              ? { status: 'resting', runtime_id: 'openai.gpt-5.4' }
              : null,
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'openai.gpt-5.4',
          })),
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [
            ...['h-run-1', 'h-run-2', 'h-run-3'].map((name) => ({
              name,
              status: 'ok',
              active_turn: { lane: 'main', started_at_unix: 100, preview: { status_text: '실행 중', activity: 'streaming', updated_at_unix: 101, preparation: null } },
            })),
            {
              name: 'h-verify-a',
              status: 'ok',
              active_turn: null,
              waiting: { state: 'waiting', waiting_count: 2, state_holding_count: 2, due_at: null, waiting_heads: [] },
            },
            {
              name: 'h-verify-b',
              status: 'ok',
              active_turn: null,
              waiting: { state: 'waiting', waiting_count: 2, state_holding_count: 2, due_at: null, waiting_heads: [] },
            },
            {
              name: 'h-active',
              status: 'ok',
              active_turn: null,
              waiting: { state: 'idle', waiting_count: 0, state_holding_count: 0, due_at: null, waiting_heads: [] },
            },
            {
              name: 'h-queued',
              status: 'ok',
              active_turn: null,
              waiting: { state: 'waiting', waiting_count: 1, state_holding_count: 1, due_at: null, waiting_heads: [] },
            },
            {
              name: 'h-rest',
              status: 'ok',
              active_turn: null,
              waiting: { state: 'idle', waiting_count: 0, state_holding_count: 0, due_at: null, waiting_heads: [] },
            },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      const moreBtn = container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-hints"]')
      expect(moreBtn?.textContent?.trim()).toBe(
        '+4명 작업자 더 보기 (검증 대기 1명 · 대기열 1명 · 작업 진행 1명 · 휴식 1명)',
      )
    })

    // Fold button exposes aria-expanded="false" and WCAG 2.5.3 Label-in-Name with card scope.
    const moreBtn = container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-hints"]') as HTMLButtonElement
    expect(moreBtn.getAttribute('aria-expanded')).toBe('false')
    expect(moreBtn.getAttribute('aria-label')).toContain('접힘 힌트 목표')
    expect(moreBtn.getAttribute('aria-label')).toContain(moreBtn.textContent!.trim())

    // Spotlight agrees 1:1 with the folded hints: h-queued is `대기 1건`, h-active is `작업 진행`.
    expect(container.querySelector('[data-testid="lanes-spotlight-card-h-queued"]')?.textContent).toContain('대기 1건')
    expect(container.querySelector('[data-testid="lanes-spotlight-card-h-active"]')?.textContent).toContain('작업 진행')

    // 4 urgent + 1st awaiting-verification Keeper remain visible; remaining 4 are folded.
    expect(container.querySelector('[data-testid="lane-keeper-h-verify-a"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-h-verify-b"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-h-active"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-h-queued"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-h-rest"]')).toBeNull()

    // Expanding exposes aria-expanded="true" on the card-scoped collapse button.
    await act(async () => {
      fireEvent.click(moreBtn)
    })
    const lessBtn = container.querySelector('[data-testid="lane-keepers-less-lane:goal:g-hints"]') as HTMLButtonElement
    expect(lessBtn).not.toBeNull()
    expect(lessBtn.getAttribute('aria-expanded')).toBe('true')
    expect(lessBtn.getAttribute('aria-label')).toBe('접힘 힌트 목표 작업자 접기')
  })

  it('surfaces waiting-read failure count on folded Keepers when /turns reports waiting_errors', async () => {
    const names = ['w-1', 'w-2', 'w-3', 'w-4', 'w-5', 'w-6']
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-werr', '대기 조회 오류 목표', 'EXECUTING')],
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: names.map((name, idx) => ({
            id: `tw-${idx}`,
            title: `task ${name}`,
            status: 'Todo',
            priority: 2,
            assignee: name,
            goal_id: 'g-werr',
          })),
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: names.map((name) => ({
            name,
            status: 'active',
            phase: 'ready',
            health: 'ok',
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'openai.gpt-5.4',
          })),
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          waiting_errors: [{ what: 'inventory locked' }],
          keepers: names.map((name) => ({ name, status: 'ok', active_turn: null })),
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      const moreBtn = container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-werr"]')
      expect(moreBtn?.textContent?.trim()).toBe('+1명 작업자 더 보기 (대기 조회 실패 1명)')
    })
  })

  it('renders interactive group filter chips for multi-card groups and filters strictly by exact group without substring collisions', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            // Substring trap 1: task title contains "QA", keeper belongs to group `single`.
            { id: 't-other-qa', title: '랜딩 QA 점검', status: 'InProgress', priority: 1, assignee: 'other-bot', goal_id: null },
            // Substring trap 2: group name `qa-ops` starts with `qa`, must NOT match exact group `qa`.
            { id: 't-qaops', title: '운영 점검', status: 'InProgress', priority: 1, assignee: 'qaops-bot', goal_id: null },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({
          status: 'ok',
          schedule_store_known: true,
          requests: [
            {
              schedule_id: 's-qa-1',
              status: 'scheduled',
              requested_by: { id: 'ext-coord', kind: 'automated_actor' },
              payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'qa-1', title: 'QA 1', message: 'go' } },
            },
            {
              schedule_id: 's-qa-2',
              status: 'scheduled',
              requested_by: { id: 'ext-coord', kind: 'automated_actor' },
              payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'qa-2', title: 'QA 2', message: 'go' } },
            },
          ],
          total_count: 2,
          truncated: false,
          next_cursor: null,
          keeper_targets: ['qa-1', 'qa-2'],
          counts: { active: 2, due: 0, delivered: 0, terminal_without_success: 0 },
        })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'ext-coord', status: 'active', phase: 'ready', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'qa-1', status: 'active', phase: 'ready', health: 'ok', group: 'qa', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'qa-2', status: 'active', phase: 'ready', health: 'ok', group: 'qa', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'other-bot', status: 'active', phase: 'ready', health: 'ok', group: 'single', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
            { name: 'qaops-bot', status: 'active', phase: 'ready', health: 'ok', group: 'qa-ops', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'openai.gpt-5.4' },
          ],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [
            {
              name: 'qa-1',
              status: 'ok',
              active_turn: { lane: 'main', started_at_unix: 100, preview: { status_text: '실행 중', activity: 'streaming', updated_at_unix: 101, preparation: null } },
            },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keeper-other-bot"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keeper-qaops-bot"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keeper-qa-2"]')).toBeNull()
    })

    // Single-card group `single` stays a static <span> (not an interactive chip button).
    expect(container.querySelector('[data-testid="lane-group-chip-lane:keeper:other-bot-single"]')).toBeNull()
    const singlePill = Array.from(container.querySelectorAll('span.ln-pill')).find((el) => el.textContent?.trim() === '그룹:single')
    expect(singlePill).toBeDefined()

    // Multi-card group chip displays count, aria-pressed="false", and WCAG Label-in-Name.
    const qaChip = container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement
    expect(qaChip.textContent?.trim()).toBe('그룹:qa · 2개 흐름')
    expect(qaChip.getAttribute('aria-pressed')).toBe('false')
    expect(qaChip.getAttribute('aria-label')).toContain('그룹:qa · 2개 흐름')
    expect(qaChip.getAttribute('aria-label')).toContain('전체 기준 · 같은 그룹 모아 보기')
    expect(qaChip.getAttribute('title')).toContain('전체 기준')
    expect(qaChip.getAttribute('title')).toContain('(전체 보기로 전환)')

    // Pre-existing searchQuery is cleared when activating the group chip so all `N` group flows appear.
    const search = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(search, { target: { value: 'qa-1' } })
    })

    // Clicking switches to `all` lens, reveals standby qa-2, and filters out both `other-bot` ("QA" task) and `qaops-bot` (`qa-ops` group).
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lanes-lens-all"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(search.value).toBe('')
    expect(container.querySelector('[data-testid="lane-keeper-qa-1"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-qa-2"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-other-bot"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-qaops-bot"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-ext-coord"]')).toBeNull()
    const activeQaChip = container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement
    expect(activeQaChip.getAttribute('aria-pressed')).toBe('true')
    expect(activeQaChip.getAttribute('aria-label')).toContain('그룹:qa · 2개 흐름')
    expect(activeQaChip.getAttribute('aria-label')).toContain('전체 기준 · 필터 해제')
    expect(activeQaChip.getAttribute('title')).toContain('전체 기준 2개 흐름')

    // Zero nested buttons in the rendered DOM.
    expect(container.querySelectorAll('button button')).toHaveLength(0)

    // Filter bar clear chip pronounces cleanly (decorative `×` is aria-hidden) and clears filter.
    const clearBtn = container.querySelector('[data-testid="lanes-group-filter-clear"]') as HTMLButtonElement
    expect(clearBtn).not.toBeNull()
    expect(clearBtn.getAttribute('aria-label')).toBe('그룹:qa 필터 해제')
    await act(async () => {
      fireEvent.click(clearBtn)
    })
    expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-other-bot"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-qaops-bot"]')).not.toBeNull()
    expect(
      container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]')?.getAttribute('title'),
    ).not.toContain('(전체 보기로 전환)')

    // Re-clicking active group chip toggles the filter off directly.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).toBeNull()

    // Jumping to a filtered-out card via Spotlight clears the active group filter.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lane-keeper-other-bot"]')).toBeNull()
    const otherSpotBtn = container.querySelector('[data-testid="lanes-spotlight-card-other-bot"] button.ln-spot-main') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(otherSpotBtn)
    })
    expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-other-bot"]')).not.toBeNull()

    // Session epoch change resets active groupFilter.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-group-chip-lane:keeper:qa-1-qa"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).not.toBeNull()
    await act(async () => {
      sessionEpoch.value += 1
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-group-filter-clear"]')).toBeNull()
    })
  })

  it('preserves exact button DOM identity and keyboard focus across expand/collapse on all 4 fold toggles', async () => {
    // 9 working Keepers -> >8 triggers Spotlight toggle, >5 triggers Keeper rows toggle.
    // f-k0 has 5 assigned tasks (>4 triggers per-Keeper tasks toggle).
    // g-focus has 7 unassigned tasks (>6 triggers unassigned tasks toggle).
    const keeperNames = Array.from({ length: 9 }, (_, i) => `f-k${i}`)
    const assignedTasks = [
      ...Array.from({ length: 5 }, (_, i) => ({
        id: `tf-k0-${i}`,
        title: `k0 task ${i}`,
        status: 'InProgress',
        priority: 1,
        assignee: 'f-k0',
        goal_id: 'g-focus',
      })),
      ...keeperNames.slice(1).map((name, i) => ({
        id: `tf-other-${i}`,
        title: `${name} task`,
        status: 'InProgress',
        priority: 2,
        assignee: name,
        goal_id: 'g-focus',
      })),
    ]
    const unassignedTasks = Array.from({ length: 7 }, (_, i) => ({
      id: `tf-u-${i}`,
      title: `unassigned ${i}`,
      status: 'Todo',
      priority: 3,
      assignee: null,
      goal_id: 'g-focus',
    }))

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-focus', '포커스 유지 목표', 'EXECUTING')],
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({ tasks: [...assignedTasks, ...unassignedTasks] })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: keeperNames.map((name) => ({
            name,
            status: 'active',
            phase: 'ready',
            health: 'ok',
            paused: false,
            keepalive_running: true,
            activation_mode: 'always',
            runtime_id: 'openai.gpt-5.4',
          })),
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({ keepers: keeperNames.map((name) => ({ name, status: 'ok', active_turn: null })) })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-spotlight-toggle"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keepers-more-lane:goal:g-focus"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-tasks-more-lane:goal:g-focus-f-k0"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-unassigned-more-lane:goal:g-focus"]')).not.toBeNull()
    })

    const assertFocusRetained = async (
      collapsedSelector: string,
      expandedSelector: string,
      revealedSelector: string,
    ) => {
      const btn = container.querySelector(collapsedSelector) as HTMLButtonElement
      expect(btn).not.toBeNull()
      expect(container.querySelector(revealedSelector)).toBeNull()
      expect(btn.getAttribute('aria-expanded')).toBe('false')
      const collapsedText = btn.textContent?.trim() ?? ''
      expect(collapsedText.length).toBeGreaterThan(0)
      expect(btn.getAttribute('aria-label')).toContain(collapsedText)
      btn.focus()
      expect(document.activeElement).toBe(btn)

      await act(async () => {
        fireEvent.click(btn)
      })
      const afterExpand = container.querySelector(expandedSelector) as HTMLButtonElement
      expect(afterExpand).toBe(btn)
      expect(document.activeElement).toBe(btn)
      expect(container.querySelector(revealedSelector)).not.toBeNull()
      expect(btn.getAttribute('aria-expanded')).toBe('true')
      const expandedText = btn.textContent?.trim() ?? ''
      expect(expandedText.length).toBeGreaterThan(0)
      expect(btn.getAttribute('aria-label')).toContain(expandedText)

      await act(async () => {
        fireEvent.click(btn)
      })
      const afterCollapse = container.querySelector(collapsedSelector) as HTMLButtonElement
      expect(afterCollapse).toBe(btn)
      expect(document.activeElement).toBe(btn)
      expect(container.querySelector(revealedSelector)).toBeNull()
      expect(btn.getAttribute('aria-expanded')).toBe('false')
      const reCollapsedText = btn.textContent?.trim() ?? ''
      expect(reCollapsedText.length).toBeGreaterThan(0)
      expect(btn.getAttribute('aria-label')).toContain(reCollapsedText)
    }

    await assertFocusRetained(
      '[data-testid="lanes-spotlight-toggle"]',
      '[data-testid="lanes-spotlight-toggle"]',
      '[data-testid="lanes-spotlight-card-f-k8"]',
    )
    await assertFocusRetained(
      '[data-testid="lane-keepers-more-lane:goal:g-focus"]',
      '[data-testid="lane-keepers-less-lane:goal:g-focus"]',
      '[data-testid="lane-keeper-f-k8"]',
    )
    await assertFocusRetained(
      '[data-testid="lane-tasks-more-lane:goal:g-focus-f-k0"]',
      '[data-testid="lane-tasks-less-lane:goal:g-focus-f-k0"]',
      '[data-testid="lane-task-tf-k0-4"]',
    )
    await assertFocusRetained(
      '[data-testid="lane-unassigned-more-lane:goal:g-focus"]',
      '[data-testid="lane-unassigned-less-lane:goal:g-focus"]',
      '[data-testid="lane-task-tf-u-6"]',
    )
    // Collapse buttons omit `tnum` when showing digitless labels.
    const spotToggle = container.querySelector('[data-testid="lanes-spotlight-toggle"]') as HTMLButtonElement
    expect(spotToggle.className).toContain('tnum')
    await act(async () => {
      fireEvent.click(spotToggle)
    })
    expect(spotToggle.className).not.toContain('tnum')
  })

  it('renders addon services strip, recovering_turn without false-red blocker, active tool links, and focus-retaining disconnected sessions dock from GraphQL Query.mcpClients', async () => {
    const onNavigate = vi.fn()
    const deadTasks = [
      ...Array.from({ length: 6 }, (_, i) => ({
        id: `td-${i}`,
        title: `stale task ${i}`,
        status: 'InProgress',
        priority: 2,
        assignee: `claude-dead-${i}`,
        goal_id: null,
      })),
      { id: 'td-5-a', title: 'active task a', status: 'InProgress', priority: 2, assignee: 'claude-dead-5', goal_id: null },
      { id: 'td-5-b', title: 'active task b', status: 'InProgress', priority: 2, assignee: 'claude-dead-5', goal_id: null },
      { id: 'td-5-c', title: 'active task c', status: 'Claimed', priority: 2, assignee: 'claude-dead-5', goal_id: null },
      { id: 'td-5-other', title: 'unrelated item', status: 'Todo', priority: 3, assignee: 'claude-dead-5', goal_id: null },
      { id: 'td-5-extra', title: 'second matched task', status: 'Todo', priority: 4, assignee: 'claude-dead-5', goal_id: null },
    ]

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({
          configuration: {
            directory: '/cfg',
            complete: true,
            issues: [
              { source_path: '/cfg/wkbl-pbp.toml', id: 'wkbl-pbp', message: 'host_process execution requires operator configuration' },
              { source_path: '/cfg/broken.toml', id: null, message: 'world.exact_protocol is missing' },
            ],
            declarations: [
              {
                id: 'msx-machine',
                source_path: '/cfg/msx-machine.toml',
                enabled: true,
                instance_id: 'w-msx',
                source_revision: 's-msx',
                desired_revision: 'r-msx',
                application: { kind: 'applied', instance_id: 'w-msx' },
                title: 'MSX machine',
                ui_category: 'execution_environment',
              },
              {
                id: 'wkbl-pbp',
                source_path: '/cfg/wkbl-pbp.toml',
                enabled: true,
                instance_id: null,
                source_revision: 's-pbp',
                desired_revision: 'r-pbp',
                application: { kind: 'failed', messages: ['host_process execution requires operator configuration'] },
                title: 'WKBL pbp',
                ui_category: 'analysis',
              },
            ],
          },
          instances: [
            {
              instance_id: 'w-msx',
              addon_id: 'msx-machine',
              title: 'MSX machine',
              revision: '0.2.0',
              incarnation: 'i-msx',
              run_id: 'shared-msx',
              runtime_presence: 'live',
              phase: { kind: 'attached' },
              observation_seq: 5,
              rows_count: 1,
              action_schema: null,
              configuration: { id: 'msx-machine', source_path: '/cfg/msx-machine.toml', revision: 'r-msx' },
              binding: { sources: [] },
              visibility: { kind: 'shared' },
              package: {
                outputs: { screen: { lanes: ['msx/screen'] } },
                exported_tools: ['masc_msx_step'],
                contributions: ['observe'],
                refresh_policy: 'every_hint',
                model_access: 'disabled',
              },
            },
          ],
          rows: [],
          coverage: [],
        })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse(
          { __typename: 'PlanningSnapshot', goals: [] },
          {
            clients: [
              { name: 'msx-bot', status: 'ACTIVE' },
              { name: 'codex-live', status: 'BUSY' },
              { name: 'claude-dead-0', status: 'INACTIVE' },
            ],
          },
        )
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 't-msx', title: 'MSX hotseat', status: 'InProgress', priority: 1, assignee: 'msx-bot', goal_id: null },
            { id: 't-live', title: 'Live MCP fix', status: 'InProgress', priority: 1, assignee: 'codex-live', goal_id: null },
            ...deadTasks,
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            {
              name: 'msx-bot',
              status: 'active',
              phase: 'running',
              health: 'failing',
              paused: false,
              keepalive_running: true,
              activation_mode: 'always',
              runtime_id: 'glm-coding.glm-5-4',
              runtime_blocker_summary: 'Provider timeout during stream_idle',
              operator_disposition: 'retry_later',
              last_failure: { cause: 'provider', at_unix: 90 },
            },
          ],
        })
      }
      if (url.includes('/turns')) {
        return jsonResponse({
          keepers: [
            {
              name: 'msx-bot',
              status: 'ok',
              active_turn: {
                lane: 'main',
                turn_id: 'turn-msx',
                started_at_unix: 100,
                preview: {
                  revision: 1,
                  status_text: 'tool executing',
                  activity: 'tool',
                  updated_at_unix: 102,
                  preparation: null,
                  work_context: { task_id: 't-msx', start_reasons: ['autonomous'] },
                  text_tail: '',
                  open_activities: [{
                    kind: 'tool',
                    tool_use_id: 'tu-1',
                    name: 'masc_msx_step',
                    stage: 'executing',
                    started_at_unix: 100,
                    since_unix: 100,
                    cohort: null,
                    reach: 'masc_state',
                  }],
                },
              },
            },
          ],
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate, onInspect: vi.fn() }), { container })
    })

    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-addon-services"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keeper-addon-tool-msx-bot-msx-machine"]')).not.toBeNull()
    })

    // Recovering running Keeper with real Detail_row runtime_blocker_summary renders blue `info` tone without red `차단 · 오류 동반`.
    const spotMsx = container.querySelector('[data-testid="lanes-spotlight-card-msx-bot"]')!
    expect(spotMsx.getAttribute('data-tone')).toBe('info')
    // The lamp says a turn runs (ACT pulse). The earlier failure is a retry, not a fault, and the list keeps it
    // closed behind the 세부 button, where Observability's own words are one click away.
    expect(spotMsx.querySelector('.ln-lamps[data-act="pulse"][data-fault="none"]')).not.toBeNull()
    expect(spotMsx.querySelector('.ln-lamps[data-fault="err"]')).toBeNull()
    expect((spotMsx.querySelector('[data-testid="lanes-spotlight-fold-msx-bot"]') as HTMLDetailsElement).open).toBe(false)
    expect(spotMsx.querySelector('[data-testid="lanes-spotlight-fault-msx-bot"]')?.getAttribute('data-fault')).toBe('retry')
    expect(spotMsx.textContent).toContain('직전 실패: Provider timeout during stream_idle')
    expect(container.querySelector('[data-testid="lane-keeper-prior-fault-msx-bot"]')?.textContent).toContain('직전 실패: Provider timeout during stream_idle')
    expect(container.textContent).not.toContain('차단 · 오류 동반')

    // Active tool link chip navigates to the Add-on declaration page.
    const toolChip = container.querySelector('[data-testid="lane-keeper-addon-tool-msx-bot-msx-machine"]') as HTMLButtonElement
    expect(toolChip).not.toBeNull()
    fireEvent.click(toolChip)
    expect(onNavigate).toHaveBeenCalledWith('/lanes/addons/msx-machine')

    // Add-on services strip shows live caller, stopped refusal reason, and refused declarations link.
    const msxSvcBtn = container.querySelector('[data-testid="lanes-addon-service-msx-machine"]') as HTMLButtonElement
    expect(msxSvcBtn.textContent).toContain('전체 Keeper 도구 1개')
    expect(msxSvcBtn.textContent).toContain('호출 중: msx-bot')
    const pbpSvcBtn = container.querySelector('[data-testid="lanes-addon-service-wkbl-pbp"]') as HTMLButtonElement
    expect(pbpSvcBtn.textContent).toContain('host_process')
    const refusedLink = container.querySelector('[data-testid="lanes-addon-refused-link"]') as HTMLButtonElement
    expect(refusedLink.textContent).toContain('읽히지 않은 선언 1건')

    // Connected external agent stays visible; 6 disconnected sessions (incl. inactive `claude-dead-0`) move to dock.
    // `claude-dead-5` has 4 active tasks + 2 todo (6 total), so it sorts first; `claude-dead-4` is 6th (hidden until expand).
    expect(container.querySelector('[data-testid="lane-keeper-codex-live"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lane-keeper-claude-dead-0"]')).toBeNull()
    expect(container.querySelector('[data-testid="lanes-disconnected-session-claude-dead-4"]')).toBeNull()

    // Per-session task folding inside dock collapses `claude-dead-5` (6 tasks) to 4 + focus-retaining toggle button.
    const dead5Row = container.querySelector('[data-testid="lanes-disconnected-session-claude-dead-5"]')!
    expect(dead5Row.textContent).toContain('6건')
    expect(container.querySelector('[data-testid="lanes-disconnected-task-td-5"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-disconnected-task-td-5-extra"]')).toBeNull()
    const dead5TasksToggle = container.querySelector('[data-testid="lanes-disconnected-tasks-more-claude-dead-5"]') as HTMLButtonElement
    expect(dead5TasksToggle).not.toBeNull()
    expect(dead5TasksToggle.textContent).toBe('+2건 더 보기')
    expect(dead5TasksToggle.className).toContain('tnum')
    expect(dead5TasksToggle.getAttribute('aria-expanded')).toBe('false')
    expect(dead5TasksToggle.getAttribute('aria-label')).toBe('claude-dead-5 보유 Task +2건 더 보기')
    dead5TasksToggle.focus()
    await act(async () => {
      fireEvent.click(dead5TasksToggle)
    })
    const dead5LessBtn = container.querySelector('[data-testid="lanes-disconnected-tasks-less-claude-dead-5"]') as HTMLButtonElement
    expect(dead5LessBtn).toBe(dead5TasksToggle)
    expect(document.activeElement).toBe(dead5TasksToggle)
    expect(dead5LessBtn.getAttribute('aria-expanded')).toBe('true')
    expect(dead5LessBtn.className).not.toContain('tnum')
    expect(dead5LessBtn.textContent).toBe('접기')
    expect(container.querySelector('[data-testid="lanes-disconnected-task-td-5-extra"]')).not.toBeNull()
    await act(async () => {
      fireEvent.click(dead5LessBtn)
    })
    expect(container.querySelector('[data-testid="lanes-disconnected-tasks-more-claude-dead-5"]')).toBe(dead5TasksToggle)
    expect(document.activeElement).toBe(dead5TasksToggle)
    expect(dead5TasksToggle.getAttribute('aria-expanded')).toBe('false')
    expect(container.querySelector('[data-testid="lanes-disconnected-task-td-5-extra"]')).toBeNull()

    // Disconnected sessions dock toggle preserves exact DOM button node & focus.
    const discToggle = container.querySelector('[data-testid="lanes-disconnected-toggle"]') as HTMLButtonElement
    expect(discToggle.getAttribute('aria-expanded')).toBe('false')
    expect(discToggle.className).toContain('tnum')
    discToggle.focus()
    await act(async () => {
      fireEvent.click(discToggle)
    })
    expect(container.querySelector('[data-testid="lanes-disconnected-toggle"]')).toBe(discToggle)
    expect(document.activeElement).toBe(discToggle)
    expect(discToggle.getAttribute('aria-expanded')).toBe('true')
    expect(discToggle.className).not.toContain('tnum')
    expect(container.querySelector('[data-testid="lanes-disconnected-session-claude-dead-4"]')).not.toBeNull()

    // Searching a query matching 1 collapsed task on `claude-dead-5` surfaces it directly without manual expand.
    const search = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(search, { target: { value: 'td-5-extra' } })
    })
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')?.textContent).toContain('미접속 세션 · 옛 Keeper 보유 Task 1세션(1건)')
    expect(container.querySelector('[data-testid="lanes-disconnected-task-td-5-other"]')).toBeNull()
    expect(container.querySelector('[data-testid="lanes-disconnected-tasks-more-claude-dead-5"]')).toBeNull()
    fireEvent.click(container.querySelector('[data-testid="lanes-disconnected-task-td-5-extra"]') as HTMLButtonElement)
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks/td-5-extra')
    expect(container.querySelectorAll('button button')).toHaveLength(0)
  })

  it('surfaces source warnings and fails closed for Query.mcpClients readFailures or unknown AgentStatus, and keeps search bar visible when only disconnected sessions exist', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse(
          { __typename: 'PlanningSnapshot', goals: [] },
          { clients: [{ name: 'bad-agent', status: 'BOGUS_STATE' }] },
        )
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-keep-board', title: 'kept on board', status: 'InProgress', priority: 2, assignee: 'claude-maybe', goal_id: null }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      const warn = container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent ?? ''
      expect(warn).toContain('접속 에이전트 목록:')
      expect(warn).toContain('BOGUS_STATE')
    })
    // Fail-closed: unknown AgentStatus keeps task on main board instead of moving to dock.
    expect(container.querySelector('[data-testid="lane-keeper-claude-maybe"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).toBeNull()

    // Non-empty `mcpClients.readFailures` surfaces explicit partial-read warning and fails closed.
    await act(async () => {
      render(null, { container })
    })
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    sessionEpoch.value += 1
    vi.restoreAllMocks()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse(
          { __typename: 'PlanningSnapshot', goals: [] },
          { readFailures: ['agents/corrupt.json: parse error'], clients: [] },
        )
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-keep-readfail', title: 'kept on read failure', status: 'InProgress', priority: 2, assignee: 'claude-orphan', goal_id: null }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain(
        '접속 에이전트 목록 일부 읽기 실패: agents/corrupt.json: parse error',
      )
    })
    expect(container.querySelector('[data-testid="lane-keeper-claude-orphan"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).toBeNull()

    // When `lanes.length === 0` and only disconnected sessions exist, filter bar & empty-state guidance remain rendered.
    await act(async () => {
      render(null, { container })
    })
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    sessionEpoch.value += 1
    vi.restoreAllMocks()
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 't-only-dead', title: 'orphan task', status: 'InProgress', priority: 2, assignee: 'claude-orphan', goal_id: null },
            { id: 't-second-dead', title: 'second orphan', status: 'Claimed', priority: 2, assignee: 'claude-second', goal_id: null },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="lanes-filter-bar"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-empty-state"]')?.textContent).toContain('미접속 세션 · 옛 Keeper 보유 Task 2세션(2건)')

    // Partial search match reports filtered disconnected counts rather than unfiltered totals.
    const emptySearch = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      fireEvent.change(emptySearch, { target: { value: 't-only-dead' } })
    })
    expect(container.querySelector('[data-testid="lanes-empty-state"]')?.textContent).toContain('일치하는 미접속 세션 · 옛 Keeper 보유 Task 1세션(1건)')
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).not.toBeNull()

    // Non-matching search unmounts the dock and switches copy to zero-match without dangling "아래" guidance.
    await act(async () => {
      fireEvent.change(emptySearch, { target: { value: 'no-such-session' } })
    })
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).toBeNull()
    const zeroMatchText = container.querySelector('[data-testid="lanes-empty-state"]')?.textContent ?? ''
    expect(zeroMatchText).toContain('현재 검색 조건에 맞는 작업 흐름이나 미접속 세션 · 옛 Keeper 보유 Task가 없습니다.')
    expect(zeroMatchText).not.toContain('아래')
    const resetBtn = container.querySelector('[data-testid="lanes-empty-reset-search"]') as HTMLButtonElement
    expect(resetBtn).not.toBeNull()
    await act(async () => {
      fireEvent.click(resetBtn)
    })
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-empty-state"]')?.textContent).toContain('미접속 세션 · 옛 Keeper 보유 Task 2세션(2건)')
  })

  it('shows provisional hint and preserves search focus while WorkflowsTabQuery is pending, then reads & reacts directly from Relay store without calling /api/v1/agents', async () => {
    const requestedUrls: string[] = []
    let resolveGraphql!: (res: Response) => void
    const pendingGraphql = new Promise<Response>((resolve) => {
      resolveGraphql = resolve
    })

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) return pendingGraphql
      if (url.startsWith('/graphql')) {
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 't-fast', title: 'active keeper task', status: 'InProgress', priority: 1, assignee: 'k-fast', goal_id: 'g-open' },
            { id: 't-old-goal', title: 'goal retired task', status: 'InProgress', priority: 2, assignee: 'old-keeper-goal', goal_id: 'g-open' },
            { id: 't-old-orphan', title: 'orphan retired task', status: 'InProgress', priority: 2, assignee: 'old-keeper-orphan', goal_id: null },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'k-fast', status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' },
          ],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })

    // While /graphql (`WorkflowsTabQuery`) is still pending, REST KPIs and cards render immediately
    // with a polite provisional hint, and zero `/api/v1/agents` requests are made.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-k-fast"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lane-keeper-old-keeper-orphan"]')).not.toBeNull()
      const kpiTexts = [...container.querySelectorAll('.ln-kpi dd')].map((el) => el.textContent?.trim())
      expect(kpiTexts.slice(0, 4)).not.toContain('…')
      expect(kpiTexts[4]).toBe('…')
    })
    const hint = container.querySelector('[data-testid="lanes-agents-provisional-hint"]')
    expect(hint).not.toBeNull()
    expect(hint?.getAttribute('role')).toBe('status')
    expect(hint?.textContent).toContain('접속 에이전트 확인 중')
    expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).toBeNull()
    expect(requestedUrls.some((u) => u.includes('/api/v1/agents'))).toBe(false)

    // Filtering out every provisional lane hides the polite hint (`visibleLanes`-scoped).
    const searchInput = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    await act(async () => {
      searchInput.focus()
      fireEvent.change(searchInput, { target: { value: 'no-such-lane' } })
    })
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-agents-provisional-hint"]')).toBeNull()

    // Typing a matching query restores the hint, and focus + value survive the awaiting_answer -> answered transition.
    await act(async () => {
      searchInput.focus()
      fireEvent.change(searchInput, { target: { value: 'old-keeper' } })
    })
    expect(container.querySelector('[data-testid="lanes-agents-provisional-hint"]')).not.toBeNull()
    expect(document.activeElement).toBe(searchInput)

    await act(async () => {
      resolveGraphql(
        planningResponse(
          { __typename: 'PlanningSnapshot', goals: [jsonGoal('g-open', '열린 목표', 'EXECUTING')] },
          { clients: [] },
        ),
      )
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-agents-provisional-hint"]')).toBeNull()
      expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).not.toBeNull()
    })
    const searchInputAfter = container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement
    expect(searchInputAfter).not.toBeNull()
    expect(document.activeElement).toBe(searchInputAfter)
    expect(searchInputAfter.value).toBe('old-keeper')

    // Clear search and verify exact copy (`외부 세션 또는 옛 Keeper`, `미접속 · 미등록`) and zero-domain-data resourceCache receipt.
    await act(async () => {
      fireEvent.change(searchInputAfter, { target: { value: '' } })
    })
    expect(container.querySelector('[data-testid="lane-keeper-old-keeper-orphan"]')).toBeNull()
    const dock = container.querySelector('[data-testid="lanes-disconnected-sessions"]')!
    expect(dock.textContent).toContain('미접속 세션 · 옛 Keeper 보유 Task (1세션 · 1건)')
    expect(dock.textContent).toContain('목록에서 빠진 옛 Keeper')
    const oldGoalActor = container.querySelector('[data-testid="lane-keeper-old-keeper-goal"]')!
    expect(oldGoalActor.textContent).toContain('미접속 · 미등록')
    expect(oldGoalActor.textContent).toContain('외부 세션 또는 옛 Keeper')
    const oldGoalRow = oldGoalActor.closest('.ln-flow-row')!
    expect(oldGoalRow.querySelector('.ln-cell--in')?.textContent).toContain('외부 세션 또는 옛 Keeper')
    const receipt = resourceCache.peek<{ readonly environment: unknown }>(WORKFLOWS_GRAPHQL_KEY)
    expect(receipt?.kind).toBe('value')
    if (receipt?.kind === 'value') {
      expect(Object.keys(receipt.data)).toEqual(['environment'])
    }
    expect(requestedUrls.filter((u) => u.includes('WorkflowsTabQuery'))).toHaveLength(1)
    expect(requestedUrls.some((u) => u.includes('/api/v1/agents'))).toBe(false)

    // Relay store reactivity (RFC §3.7): committing a reconnected McpClient into the store updates UI
    // in place with exact search input DOM identity and 0 extra fetches.
    const fetchCountBeforeCommit = requestedUrls.length
    await act(async () => {
      getRelayEnvironment().commitPayload(workflowsTabOperation, {
        planning: {
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-open', '열린 목표', 'EXECUTING')],
        },
        mcpClients: {
          readFailures: [],
          clients: [
            { id: btoa('McpClient:old-keeper-orphan'), name: 'old-keeper-orphan', status: 'ACTIVE' },
          ],
        },
      })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-keeper-old-keeper-orphan"]')).not.toBeNull()
      expect(container.querySelector('[data-testid="lanes-disconnected-sessions"]')).toBeNull()
    })
    expect(container.querySelector('[data-testid="lanes-search-input"]')).toBe(searchInputAfter)
    expect(requestedUrls).toHaveLength(fetchCountBeforeCommit)
  })

  it('invalidates & refreshes WorkflowsTabQuery on clients/ide_presence SSE frames without refetch storms on unrelated ticks during partial store failures', async () => {
    const listeners: Array<(frame: observer.ObserverFrame) => void> = []
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.push(listener)
      return () => {
        const idx = listeners.indexOf(listener)
        if (idx >= 0) listeners.splice(idx, 1)
      }
    })

    let workflowsQueryCalls = 0
    let recovered = false
    const unavailablePlanning = {
      __typename: 'GoalStoreUnavailable',
      reason: 'UNREADABLE',
      field: null,
      file: 'goals.json',
      mirror: { status: 'MIRROR_ABSENT', goalCount: null },
      resetStep: 'RESTORE_PERMISSION',
    }
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) {
        workflowsQueryCalls += 1
        if (!recovered) {
          return planningResponse(
            unavailablePlanning,
            { readFailures: ['agents/corrupt.json: parse error'], clients: [] },
          )
        }
        return planningResponse(
          { __typename: 'PlanningSnapshot', goals: [] },
          { readFailures: [], clients: [{ name: 'ext-live', status: 'ACTIVE' }] },
        )
      }
      if (url.startsWith('/graphql')) {
        // `TaskSourcesPlanningQuery` shares Relay's normalized `ROOT.planning` field.
        return planningResponse(recovered ? { __typename: 'PlanningSnapshot', goals: [] } : unavailablePlanning)
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-ext', title: 'ext work', status: 'InProgress', priority: 2, assignee: 'ext-live', goal_id: null }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    expect(WORKFLOWS_GRAPHQL_TOPICS).toContain('clients')
    expect(WORKFLOWS_GRAPHQL_TOPICS).toContain('ide_presence')

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      const warn = container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent ?? ''
      expect(warn).toContain('Goal 목록:')
      expect(warn).toContain('접속 에이전트 목록 일부 읽기 실패: agents/corrupt.json: parse error')
      expect(warn).not.toContain('Goal · 접속 에이전트 갱신:')
      expect(warn).not.toContain('일부 GraphQL 상태를 읽지 못했습니다.')
    })
    expect(workflowsQueryCalls).toBe(1)
    expect(resourceCache.peek(WORKFLOWS_GRAPHQL_KEY)?.kind).toBe('value')

    // Unrelated SSE frame within TTL must NOT refetch `WorkflowsTabQuery` during persistent partial failures.
    await act(async () => {
      const taskFrame = observer.observerFrame('task_updated', '{"type":"task_updated"}')
      for (const listener of listeners) listener(taskFrame)
    })
    await new Promise((r) => setTimeout(r, 320))
    expect(workflowsQueryCalls).toBe(1)

    // `clients` dataset frame extracts & marks receipt stale, and `ide_presence` triggers a live refresh.
    const clientsFrame = observer.observerFrame(
      'workspace_dataset_changed',
      '{"datasets":["clients"]}',
    )
    const clientTopics = observer.extractObserverTopics(clientsFrame)
    expect(clientTopics).toContain('clients')
    for (const topic of clientTopics) resourceCache.invalidateTopic(topic)
    const staleAfterClients = resourceCache.peek(WORKFLOWS_GRAPHQL_KEY)
    expect(staleAfterClients?.kind === 'value' && staleAfterClients.stale).toBe(true)

    recovered = true
    await act(async () => {
      const presenceFrame = observer.observerFrame(
        'workspace_dataset_changed',
        '{"datasets":["ide_presence"]}',
      )
      for (const topic of observer.extractObserverTopics(presenceFrame)) {
        resourceCache.invalidateTopic(topic)
      }
      for (const listener of listeners) listener(presenceFrame)
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(2)
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')).toBeNull()
    })
    expect(container.querySelector('[data-testid="lane-keeper-ext-live"]')).not.toBeNull()
  })

  it('recovers from missing Relay store data once (bypassing fresh TTL) without entering a refetch loop', async () => {
    let workflowsQueryCalls = 0
    let mode: 'ok' | 'http_500' | 'incomplete_200' = 'ok'

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) {
        workflowsQueryCalls += 1
        if (mode === 'http_500') {
          return new Response(JSON.stringify({ error: 'boom' }), {
            status: 500,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        if (mode === 'incomplete_200') {
          return jsonResponse({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
        }
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] }, { clients: [] })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(1)
      expect(resourceCache.peek(WORKFLOWS_GRAPHQL_KEY)?.kind).toBe('value')
    })

    // Evict `mcpClients` while receipt TTL is still fresh; failed reread must happen once and stop.
    mode = 'http_500'
    await act(async () => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        store.getRoot().setValue(undefined, 'mcpClients')
      })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(2)
      const warn = container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent ?? ''
      expect(warn).toContain('Goal 목록:')
      expect(warn).toContain('접속 에이전트 목록:')
    })
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(2)

    // Manual refresh recovers cleanly and resets the missing-data recovery guard.
    mode = 'ok'
    const refreshBtn = container.querySelector('button[aria-label="새로고침"], .ln-hero-actions button:last-child') as HTMLButtonElement
    await act(async () => {
      fireEvent.click(refreshBtn)
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(3)
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')).toBeNull()
    })

    // A second eviction whose HTTP 200 payload still omits `mcpClients` tries once and surfaces incomplete warning without looping.
    mode = 'incomplete_200'
    await act(async () => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        store.getRoot().setValue(undefined, 'mcpClients')
      })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(4)
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain(
        'Goal 목록: Relay 스토어 응답이 불완전합니다.',
      )
    })
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(4)
  })

  it('gates preloadLanesSubroute(workflows) on member access and suppresses preload while WorkflowsTab is open', async () => {
    const requestedUrls: string[] = []
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      requestedUrls.push(url)
      if (url.startsWith('/graphql')) {
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] }, { clients: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    // Non-member session does not preload `WorkflowsTabQuery`.
    authSession.value = { kind: 'signed_out', authMethods: AUTH_METHODS }
    await preloadLanesSubroute('workflows')
    expect(requestedUrls.filter((u) => u.includes('WorkflowsTabQuery'))).toHaveLength(0)
    expect(workflowsQueryPreparation.peek().kind).toBe('unprepared')

    // Signed-in member preloads `WorkflowsTabQuery` before mount.
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-preload' })
    await preloadLanesSubroute('workflows')
    await waitFor(() => {
      expect(workflowsQueryPreparation.peek().kind).toBe('answered')
    })
    expect(requestedUrls.filter((u) => u.includes('WorkflowsTabQuery'))).toHaveLength(1)

    // Mounting an open tab suppresses subsequent route preload even after cache invalidation.
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    resourceCache.invalidateKey(WORKFLOWS_GRAPHQL_KEY)
    await preloadLanesSubroute('workflows')
    expect(requestedUrls.filter((u) => u.includes('WorkflowsTabQuery'))).toHaveLength(1)

    // Advancing `sessionEpoch` disposes preparation cleanly.
    await act(async () => {
      render(null, { container })
      sessionEpoch.value += 1
    })
    expect(workflowsQueryPreparation.peek().kind).toBe('unprepared')
  })

  it('settles already-answered incomplete mounts in one recovery attempt without wiping missingRecoveryTokenRef', async () => {
    let workflowsQueryCalls = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) {
        workflowsQueryCalls += 1
        return jsonResponse({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      }
      if (url.startsWith('/graphql')) {
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    // Preload completes with an incomplete HTTP 200 (omitting `mcpClients`), leaving `isAnswered === true` and `isMissing === true`.
    await preloadLanesSubroute('workflows')
    await waitFor(() => {
      expect(workflowsQueryPreparation.peek().kind).toBe('answered')
      expect(workflowsQueryCalls).toBe(1)
    })

    // Mounting on top of that preloaded incomplete store runs child recovery before parent effect;
    // the single recovery attempt must settle into the explicit incomplete error instead of hanging at `…`.
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(workflowsQueryCalls).toBe(2)
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain(
        'Relay 스토어 응답이 불완전합니다.',
      )
    })
    const kpiTexts = [...container.querySelectorAll('.ln-kpi dd')].map((el) => el.textContent?.trim())
    expect(kpiTexts[4]).toBe('—')
    await new Promise((r) => setTimeout(r, 80))
    expect(workflowsQueryCalls).toBe(2)
  })

  it('preserves LanesComposer DOM identity and unsaved draft across awaiting_answer -> answered and populates newly resolved goals', async () => {
    let resolveGraphql!: (res: Response) => void
    const pendingGraphql = new Promise<Response>((resolve) => {
      resolveGraphql = resolve
    })

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) return pendingGraphql
      if (url.startsWith('/graphql')) {
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'k-draft', status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' },
          ],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-create-workflow-btn"]')).not.toBeNull()
    })

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-create-workflow-btn"]') as HTMLButtonElement)
    })
    const formBefore = container.querySelector('[data-testid="lanes-composer-form"]')
    const titleInputBefore = container.querySelector('[data-testid="lanes-composer-task-title"]') as HTMLInputElement
    expect(formBefore).not.toBeNull()
    await act(async () => {
      titleInputBefore.focus()
      fireEvent.input(titleInputBefore, { target: { value: '초안 작업 제목 유지' } })
    })
    expect(titleInputBefore.value).toBe('초안 작업 제목 유지')

    await act(async () => {
      resolveGraphql(
        planningResponse(
          { __typename: 'PlanningSnapshot', goals: [jsonGoal('g-loaded', '뒤늦게 도착한 목표', 'EXECUTING')] },
          { clients: [] },
        ),
      )
    })
    await waitFor(() => {
      const goalSelect = container.querySelector('[data-testid="lanes-composer-goal"]')
      expect(goalSelect?.textContent).toContain('뒤늦게 도착한 목표')
    })
    expect(container.querySelectorAll('[data-testid="lanes-composer-form"]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="lanes-composer-form"]')).toBe(formBefore)
    expect(container.querySelector('[data-testid="lanes-composer-task-title"]')).toBe(titleInputBefore)
    expect(titleInputBefore.value).toBe('초안 작업 제목 유지')
    expect(document.activeElement).toBe(titleInputBefore)
  })

  it('keeps goals dropped on board and LanesComposer while retrying after a non-retryable HTTP 403 refresh failure', async () => {
    let phase: 'ok_initial' | 'forbidden' | 'retry_pending' | 'ok_recovered' = 'ok_initial'
    let resolveRetry!: (res: Response) => void
    const pendingRetry = new Promise<Response>((resolve) => {
      resolveRetry = resolve
    })

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql') && url.includes('WorkflowsTabQuery')) {
        if (phase === 'forbidden') return new Response('Forbidden', { status: 403 })
        if (phase === 'retry_pending') return pendingRetry
        return planningResponse(
          {
            __typename: 'PlanningSnapshot',
            goals: [
              jsonGoal(
                phase === 'ok_recovered' ? 'g-fresh' : 'g-drop',
                phase === 'ok_recovered' ? '복구된 목표' : '이전 권한 목표',
                'AWAITING_CONFIRMATION',
              ),
            ],
          },
          { clients: [] },
        )
      }
      if (url.startsWith('/graphql')) {
        // Keep Relay's shared `ROOT.planning` holding `g-drop` across `forbidden` and `retry_pending`.
        if (phase === 'forbidden' || phase === 'retry_pending') {
          return new Response('Forbidden', { status: 403 })
        }
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [
            jsonGoal(
              phase === 'ok_recovered' ? 'g-fresh' : 'g-drop',
              phase === 'ok_recovered' ? '복구된 목표' : '이전 권한 목표',
              'AWAITING_CONFIRMATION',
            ),
          ],
        })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-drop', title: 'goal linked work', status: 'InProgress', priority: 1, assignee: 'k-drop', goal_id: 'g-drop' }],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'k-drop', status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' },
          ],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-goal-g-drop"]')).not.toBeNull()
    })

    // Open LanesComposer so we also verify its Relay store goal lookup drops on HTTP 403 and during retry.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-create-workflow-btn"]') as HTMLButtonElement)
    })
    expect(container.querySelector('[data-testid="lanes-composer-goal"]')?.textContent).toContain('이전 권한 목표')

    // Non-retryable HTTP 403 clears kept goals (not listed in `lanes-source-retained`).
    phase = 'forbidden'
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => {
      const warn = container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent ?? ''
      expect(warn).toContain('Goal 목록: HTTP 403')
      expect(warn).toContain('접속 에이전트 목록: HTTP 403')
      expect(container.querySelector('.refresh-btn')?.getAttribute('aria-busy')).not.toBe('true')
    })
    expect(container.querySelector('[data-testid="lanes-source-retained"]')).toBeNull()
    expect(container.querySelector('[data-testid="lane-goal-g-drop"]')).toBeNull()
    expect(container.querySelector('[data-testid="lanes-composer-goal"]')?.textContent).not.toContain('이전 권한 목표')

    // Pending manual retry must keep dropped goals absent (not resurrected from Relay store) with KPI 5 showing `…`.
    phase = 'retry_pending'
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => {
      const kpiTexts = [...container.querySelectorAll('.ln-kpi dd')].map((el) => el.textContent?.trim())
      expect(kpiTexts[4]).toBe('…')
    })
    expect(container.querySelector('[data-testid="lane-goal-g-drop"]')).toBeNull()
    expect(container.querySelector('[data-testid="lanes-composer-goal"]')?.textContent).not.toContain('이전 권한 목표')

    // Resolving the retry restores fresh goals cleanly.
    phase = 'ok_recovered'
    await act(async () => {
      resolveRetry(
        planningResponse(
          { __typename: 'PlanningSnapshot', goals: [jsonGoal('g-fresh', '복구된 목표', 'AWAITING_CONFIRMATION')] },
          { clients: [] },
        ),
      )
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-composer-goal"]')?.textContent).toContain('복구된 목표')
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')).toBeNull()
    })
    const kpiAfter = [...container.querySelectorAll('.ln-kpi dd')].map((el) => el.textContent?.trim())
    expect(kpiAfter[4]).toBe('1')
  })

  it('never triggers Mutation.generateLaneCover automatically when opening Lanes or returning from Patchbay with aiCoverAvailable', async () => {
    resetAiCoverSessionForTest()
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-ai-cover' })
    const attUrl = `/api/v1/attachments/att_${'c'.repeat(64)}`
    let patchbayQueryCalls = 0
    let generateLaneCoverCalls = 0

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) {
        const bodyText = typeof init?.body === 'string' ? init.body : ''
        const combined = `${url} ${bodyText}`
        if (combined.includes('generateLaneCover')) {
          generateLaneCoverCalls += 1
          return jsonResponse({
            data: {
              generateLaneCover: {
                __typename: 'GenerateLaneCoverSuccess',
                coverUrl: attUrl,
                runtimeId: 'gemini-image',
              },
            },
          })
        }
        if (combined.includes('PatchbayRelayQuery') || combined.includes('aiCoverAvailable')) {
          patchbayQueryCalls += 1
          return jsonResponse({
            data: {
              patchbay: {
                groups: [],
                refusedGroups: [],
                unresolvedKeepers: [],
                patches: [],
                refusedPatches: [],
                templates: [],
                refusedTemplates: [],
                availableTools: [],
                availableAddons: [],
                outJacks: [],
                goalThroughput: {
                  linkedGoalIds: [],
                },
                state: { __typename: 'PatchbayStateLoaded', loaded: true },
                configuredKeeperNames: [],
                aiCoverAvailable: true,
              },
            },
          })
        }
        return planningResponse({
          __typename: 'PlanningSnapshot',
          goals: [jsonGoal('g-flag', 'Flagship Release Goal', 'EXECUTING')],
        })
      }
      if (url === '/api/v1/agents') return jsonResponse({ ok: true, data: { agents: [{ name: 'k-fast' }] } })
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 't-1', title: 'Ship release', priority: 1, status: 'in_progress', assignee: 'k-fast', goal_id: 'g-flag' },
            { id: 't-2', title: 'Verify build', priority: 1, status: 'todo', assignee: 'k-fast', goal_id: 'g-flag' },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'k-fast', status: 'active', phase: 'busy', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' },
          ],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      if (url.startsWith('/api/v1/attachments/')) {
        return new Response(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), {
          status: 200,
          headers: { 'content-type': 'image/png' },
        })
      }
      return jsonResponse({})
    })

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid^="lane-head-btn-"]')).not.toBeNull()
    })
    // The list reads the patch list once, for the patches its cards name.
    await waitFor(() => {
      expect(patchbayQueryCalls).toBe(1)
    })
    expect(generateLaneCoverCalls).toBe(0)

    // Switch to Patchbay so the rack reads `PatchbayRelayQuery` too,
    // then return to Flows: still zero automatic generateLaneCover calls.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-view-patchbay"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(patchbayQueryCalls).toBeGreaterThanOrEqual(2)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-view-flows"]') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid^="lane-head-btn-"]')).not.toBeNull()
    })
    await act(async () => {
      await Promise.resolve()
    })
    expect(generateLaneCoverCalls).toBe(0)

    // Explicit admin click inside the head popover invokes generateLaneCover exactly once.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid^="lane-head-btn-"]') as HTMLButtonElement)
    })
    const genBtn = await waitFor(() => {
      const btn = container.querySelector('[data-testid="lane-head-ai-generate"]') as HTMLButtonElement | null
      expect(btn).not.toBeNull()
      return btn!
    })
    await act(async () => {
      fireEvent.click(genBtn)
    })
    await waitFor(() => {
      expect(generateLaneCoverCalls).toBe(1)
    })
    // The cover is saved under every member of the card, so it stays when one of them leaves the lane.
    await waitFor(() => {
      expect(loadLaneHeadOverrides('default')).toMatchObject({
        'goal:g-flag': { cover: { value: attUrl } },
        'keeper:k-fast': { cover: { value: attUrl } },
      })
    })
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
  })

  it('shows a lane kind only after a person picks it, under one name in the pill, the filter and the popover', async () => {
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    stubSingleKeeperLaneServer()
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const headBtn = await waitFor(() => {
      const btn = container.querySelector('[data-testid^="lane-head-btn-"]') as HTMLButtonElement | null
      expect(btn).not.toBeNull()
      return btn!
    })
    // Nobody picked a kind: the card names none and no filter matches it.
    expect(container.querySelector('.ln-arch-pill')).toBeNull()
    expect(container.querySelector('[data-testid="lane-workflow-card"]')?.hasAttribute('data-archetype')).toBe(false)

    await act(async () => {
      fireEvent.click(headBtn)
    })
    const popover = container.querySelector('[data-testid^="lane-head-popover-"]') as HTMLElement
    expect(popover.querySelector('[data-testid$="-arch-none"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(popover.querySelector('[data-testid$="-arch-note"]')).not.toBeNull()
    expect(popover.querySelector('[data-testid$="-device-note"]')).not.toBeNull()

    await act(async () => {
      fireEvent.click(popover.querySelector('[data-testid$="-arch-watch"]') as HTMLButtonElement)
    })
    const name = LANE_ARCHETYPE_META.watch.label
    expect(container.querySelector('.ln-arch-pill')?.textContent?.trim()).toBe(name)
    expect(container.querySelector('[data-testid="lanes-arch-watch"]')?.textContent?.trim()).toBe(name)
    expect(container.querySelector('[data-testid^="lane-head-popover-"] [data-testid$="-arch-watch"]')?.textContent?.trim()).toBe(name)
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
  })

  it('keeps the kind a person picked on a card when a Goal joins its lane', async () => {
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    let goalId: string | null = null
    stubSingleKeeperLaneServer({ taskGoalId: () => goalId })
    const mount = async () => {
      await act(async () => {
        render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
      })
    }
    await mount()
    const headBtn = await waitFor(() => {
      const btn = container.querySelector('[data-testid="lane-head-btn-lane:keeper:k-solo"]') as HTMLButtonElement | null
      expect(btn).not.toBeNull()
      return btn!
    })
    await act(async () => {
      fireEvent.click(headBtn)
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid^="lane-head-popover-"] [data-testid$="-arch-watch"]') as HTMLButtonElement)
    })
    const name = LANE_ARCHETYPE_META.watch.label
    expect(container.querySelector('.ln-arch-pill')?.textContent?.trim()).toBe(name)

    // Later the Task serves a Goal: the lane is drawn from that Goal now, and the card keeps the pick.
    render(null, { container })
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    goalId = 'g-launch'
    await mount()
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-head-btn-lane:goal:g-launch"]')).not.toBeNull()
    })
    expect(container.querySelector('.ln-arch-pill')?.textContent?.trim()).toBe(name)
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
  })

  it('folds a quiet lane into a row and keeps a moving lane as a card, whatever kind anyone picked', async () => {
    window.localStorage.removeItem(LANE_HEAD_OVERRIDES_STORAGE_KEY)
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      if (url === '/api/v1/agents') return jsonResponse({ ok: true, data: { agents: [] } })
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [
            { id: 't-moving', title: 'Ship', priority: 1, status: 'in_progress', assignee: 'k-moving', goal_id: null },
            { id: 't-waiting', title: 'Later', priority: 2, status: 'todo', assignee: 'k-quiet', goal_id: null },
          ],
        })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: ['k-moving', 'k-quiet'].map((name) => ({
            name, status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1',
          })),
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    // The list opens on moving lanes; the quiet one shows under all lanes.
    await act(async () => {
      fireEvent.click(await waitFor(() => {
        const btn = container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement | null
        expect(btn).not.toBeNull()
        return btn!
      }))
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-zone-compact"] .ln-card--slim')).not.toBeNull()
    })
    const slimRow = container.querySelector('[data-testid="lanes-zone-compact"] .ln-card--slim')!
    expect(slimRow.querySelector('[data-testid="lane-head-btn-lane:keeper:k-quiet"]')).not.toBeNull()
    const movingCard = container.querySelector('[data-testid="lanes-zone-primary"] [data-testid="lane-workflow-card"]')!
    expect(movingCard.querySelector('[data-testid="lane-head-btn-lane:keeper:k-moving"]')).not.toBeNull()
    expect(movingCard.getAttribute('data-tier')).toBe('standard')
  })

  it('names the patches that touch a lane on its card and opens one on the rack from its chip', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [
        relayPatch('elsewhere', { enabled: false, cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo-2.in.inbox']] }),
        relayPatch('solo-wake', { archetype: 'PIPELINE', cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] }),
      ],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const chip = await waitFor(() => {
      const el = container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]') as HTMLButtonElement | null
      expect(el).not.toBeNull()
      return el!
    })
    expect(chip.getAttribute('data-enabled')).toBe('true')
    expect(chip.querySelector('.ln-patch-chip-kind')?.textContent?.trim()).toBe(LANE_ARCHETYPE_META.pipeline.label)
    // `keeper:k-solo-2` is another Keeper, not a longer spelling of `k-solo`.
    expect(container.querySelector('.ln-patch-chip[data-testid$="-elsewhere"]')).toBeNull()

    await act(async () => {
      fireEvent.click(chip)
    })
    const select = () => container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null
    await waitFor(() => {
      expect(select()?.value).toBe('solo-wake')
    })
    expect(currentRoute.value.query).toEqual({ view: 'patchbay', patch: 'solo-wake' })
    const rack = container.querySelector('[data-testid="patchbay-rack-root"]')

    // Picking another patch moves the address with it, so back, a reload or a copied link return to it.
    // The rack wrote that address itself and stays the same rack.
    await act(async () => {
      fireEvent.change(select()!, { target: { value: 'elsewhere' } })
    })
    await waitFor(() => expect(currentRoute.value.query).toEqual({ view: 'patchbay', patch: 'elsewhere' }))
    expect(select()?.value).toBe('elsewhere')
    expect(container.querySelector('[data-testid="patchbay-rack-root"]')).toBe(rack)

    // A patch the address names from outside while the rack is open, as a pasted link does, opens on a new rack.
    await act(async () => {
      navigate(`${ROUTE.lanes}?view=patchbay&patch=solo-wake`)
    })
    await waitFor(() => {
      expect(select()?.value).toBe('solo-wake')
    })
    expect(currentRoute.value.query).toEqual({ view: 'patchbay', patch: 'solo-wake' })
    forgetUnsavedPatch()
  })

  it('keeps the patches of the last read and says so when a later read of the patch list fails', async () => {
    let patchesReadable = true
    stubSingleKeeperLaneServer({
      patches: () =>
        patchesReadable
          ? [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })]
          : 'unreadable',
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]')).not.toBeNull()
    })
    expect(container.querySelector('[data-testid="lanes-patch-list-gap"]')).toBeNull()

    // A refresh reads the patch list again and fails. The patches decide which Keepers are lanes, so the
    // last read stays drawn, like the other sources of the list, and the note says it is the last read.
    patchesReadable = false
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    const note = await waitFor(() => {
      const el = container.querySelector('[data-testid="lanes-patch-list-gap"]')
      expect(el?.getAttribute('data-gap')).toBe('stale')
      return el!
    })
    expect(note.textContent).toContain('마지막으로 읽은 내용')
    expect(container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]')).not.toBeNull()
  })

  it('says the list drew no cable when the first read of the patch list fails', async () => {
    stubSingleKeeperLaneServer({ patches: 'unreadable' })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const note = await waitFor(() => {
      const el = container.querySelector('[data-testid="lanes-patch-list-gap"]')
      expect(el?.getAttribute('data-gap')).toBe('unread')
      return el!
    })
    expect(note.textContent).toContain('케이블로 이어진 흐름')
    expect(container.querySelector('.ln-patch-chip')).toBeNull()
    // No band either: a card must not say that no cable reaches it on a list that was not read.
    expect(container.querySelector('[data-testid^="lane-cables-"]')).toBeNull()
  })

  it('reads the patches for the list again after a refresh on the rack did not answer', async () => {
    forgetUnsavedPatch()
    let patchesReadable = true
    stubSingleKeeperLaneServer({
      patches: () =>
        patchesReadable
          ? [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })]
          : 'unreadable',
    })
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect((container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null)?.value).toBe('solo-wake')
    })

    // The rack's refresh fails, so it hands the list nothing newer than the patches it read before.
    patchesReadable = false
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => expect(graphqlReads('PatchbayRelayQuery')).toBe(2))
    await act(async () => {
      navigate(ROUTE.lanes)
    })
    // The list reads on its own and fails too: the patches the rack read before stay, marked as the last read.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-patch-list-gap"]')?.getAttribute('data-gap')).toBe('stale')
    })
    expect(container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]')).not.toBeNull()
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)
    forgetUnsavedPatch()
  })

  it('names the patch files the server refused while drawing the chips of the patches it read', async () => {
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
      listRefused: [{ idOrFile: 'broken.toml', reason: 'invalid_toml' }],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const note = await waitFor(() => {
      const el = container.querySelector('[data-testid="lanes-patch-list-gap"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(note.getAttribute('data-gap')).toBe('refused')
    expect(note.textContent).toContain('broken.toml')
    expect(container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]')).not.toBeNull()
  })

  it('draws the patches the rack read once the list is back, then reads them itself for what the rack does not ask', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['goal:g-1.out.executing', 'keeper:k-solo.in.inbox', { fromJackProduced: false }]] })],
      rackRefused: [{ idOrFile: 'broken.toml', reason: 'invalid_toml' }],
      listRefused: [{ idOrFile: 'broken.toml', reason: 'invalid_toml' }],
    })
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect((container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null)?.value).toBe('solo-wake')
    })
    await act(async () => {
      navigate(ROUTE.lanes)
    })
    const note = await waitFor(() => {
      const el = container.querySelector('[data-testid="lanes-patch-list-gap"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(note.getAttribute('data-gap')).toBe('refused')
    expect(note.textContent).toContain('broken.toml')
    expect(container.querySelector('.ln-patch-chip[data-testid$="-solo-wake"]')).not.toBeNull()
    // The rack's read does not ask whether a cable's jack can ring, so the list reads once more and the
    // row then says what the list's own read answered.
    await waitFor(() => expect(graphqlReads('LanesPatchLinksQuery')).toBe(1))
    await waitFor(() => {
      expect(container.querySelector('.ln-cable[data-silent="true"] .ln-cable-last')?.textContent?.trim()).toBe('이 잭은 지금 울릴 수 없어요')
    })
    forgetUnsavedPatch()
  })

  it('draws a Keeper that only a cable wires as a lane, with its cables on the quiet row, the band and the trigger slot', async () => {
    stubSingleKeeperLaneServer({
      idleKeepers: [{ name: 'k-wired', group: 'makers' }, { name: 'k-idle' }],
      patches: [
        relayPatch('hand-off', {
          cables: [
            ['keeper:k-solo.out.verdict_approved', 'keeper:k-wired.in.inbox', { lastFiredAt: 1_797_000_000, lastSubjectKey: 't-1' }],
            ['domain:tasks.out.task_created', 'group:makers.in.dispatch_one'],
            ['domain:tasks.out.task_created', 'keeper:k-wired.in.inbox', { wake: 'CARRY' }],
            ['goal:g-1.out.executing', 'keeper:k-wired.in.inbox', { fromJackProduced: false }],
          ],
        }),
      ],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    // The lane of `k-wired` stands by, so it is among every lane rather than the moving ones.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-cables-lane:keeper:k-solo"]')).not.toBeNull()
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement)
    })
    const summary = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cable-summary-lane:keeper:k-wired"]')
      expect(el).not.toBeNull()
      return el!
    })
    // The quiet row counts what can wake the lane apart from what only tells it and what cannot ring now.
    expect(summary.textContent?.replace(/\s+/g, ' ').trim().startsWith('케이블 깨움 2 · 알림 1 · 못 울림 1 · ')).toBe(true)
    // Only the Keeper no cable names stays among the idle Keepers.
    const idle = container.querySelector('[data-testid="lanes-idle-keepers"]')
    expect(idle?.textContent).toContain('k-idle')
    expect(idle?.textContent).not.toContain('k-wired')

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lane-slim-expand-lane:keeper:k-wired"]') as HTMLButtonElement)
    })
    const band = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cables-lane:keeper:k-wired"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(band.getAttribute('data-count')).toBe('4')
    const fired = band.querySelector('[data-testid="lane-cable-lane:keeper:k-wired-hand-off/c-0"]')
    expect(fired?.textContent).toContain('울림 · t-1')
    // The far end is the lane of `k-solo`, so the row offers the way there.
    expect(fired?.querySelector('.ln-peer-jump')).not.toBeNull()
    const wiredCard = band.closest('[data-testid="lane-workflow-card"]')
    expect(wiredCard?.querySelector('.ln-cell--in')?.textContent).toContain('케이블 1개가 깨워요 · 그룹으로 오는 케이블 1개')
  })

  it('draws a cable that starts at a Goal on the lane of that Goal and on the lane it wakes, each with the way to the other', async () => {
    stubSingleKeeperLaneServer({
      // The Task of `k-solo` serves the Goal, so one lane holds the Goal and `k-solo`.
      taskGoalId: () => 'g-1',
      idleKeepers: [{ name: 'k-wired' }],
      patches: [relayPatch('goal-done', { cables: [['goal:g-1.out.completed', 'keeper:k-wired.in.inbox']] })],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const goalBand = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cables-lane:goal:g-1"]')
      expect(el?.getAttribute('data-count')).toBe('1')
      return el!
    })
    const leaving = goalBand.querySelector('[data-testid="lane-cable-lane:goal:g-1-goal-done/c-0"]')
    expect(leaving?.getAttribute('data-direction')).toBe('out')
    // The Goal is named by its title and the event by the phase name, not by the jack as written.
    expect(leaving?.querySelector('.ln-cable-flow-text')?.textContent?.replace(/\s+/g, ' ').trim()).toBe('목표 출시 · 완료 → k-wired · 받은함')
    expect(leaving?.querySelector('.ln-peer-jump')).not.toBeNull()

    // The lane of `k-wired` stands by, so it is among every lane rather than the moving ones.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(await waitFor(() => {
        const btn = container.querySelector('[data-testid="lane-slim-expand-lane:keeper:k-wired"]') as HTMLButtonElement | null
        expect(btn).not.toBeNull()
        return btn!
      }))
    })
    const waking = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cable-lane:keeper:k-wired-goal-done/c-0"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect([waking.getAttribute('data-direction'), waking.getAttribute('data-effect')]).toEqual(['in', 'wakes'])
    const goalLaneTitle = goalBand.closest('[data-testid="lane-workflow-card"]')?.querySelector('.ln-card-title')?.textContent?.trim()
    expect(goalLaneTitle === undefined || goalLaneTitle === '').toBe(false)
    expect(waking.querySelector('.ln-peer-jump')?.getAttribute('title')).toBe(`${goalLaneTitle} 카드로 이동`)
  })

  it('draws a cable that carries one Goal\'s signals on the lane of that Goal and on the lane it wakes, each with the way to the other', async () => {
    stubSingleKeeperLaneServer({
      // The Task of `k-solo` serves the Goal, so one lane holds the Goal and `k-solo`.
      taskGoalId: () => 'g-1',
      idleKeepers: [{ name: 'k-wired' }],
      patches: [
        relayPatch('goal-tasks', {
          cables: [
            // The Task store rings both; only the first is narrowed to Tasks of the Goal.
            ['domain:tasks.out.task_submitted', 'keeper:k-wired.in.inbox', { whenFilter: 'goal:g-1' }],
            ['domain:tasks.out.task_created', 'keeper:k-wired.in.inbox'],
          ],
        }),
      ],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const goalBand = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cables-lane:goal:g-1"]')
      expect(el?.getAttribute('data-count')).toBe('1')
      return el!
    })
    const leaving = goalBand.querySelector('[data-testid="lane-cable-lane:goal:g-1-goal-tasks/c-0"]')
    expect([leaving?.getAttribute('data-direction'), leaving?.getAttribute('data-effect')]).toEqual(['out', 'leaves'])
    expect(leaving?.querySelector('.ln-cable-cond')?.textContent).toBe('목표 「출시」 신호만')
    // The far end of the row on the Goal's card is the lane of the Keeper the cable ends at.
    expect(leaving?.querySelector('.ln-peer-jump')?.getAttribute('title')).toBe('k-wired 작업 흐름 카드로 이동')

    // The lane of `k-wired` stands by, so it is among every lane rather than the moving ones.
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement)
    })
    await act(async () => {
      fireEvent.click(await waitFor(() => {
        const btn = container.querySelector('[data-testid="lane-slim-expand-lane:keeper:k-wired"]') as HTMLButtonElement | null
        expect(btn).not.toBeNull()
        return btn!
      }))
    })
    const narrowed = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cable-lane:keeper:k-wired-goal-tasks/c-0"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect([narrowed.getAttribute('data-direction'), narrowed.getAttribute('data-effect')]).toEqual(['in', 'wakes'])
    const goalLaneTitle = goalBand.closest('[data-testid="lane-workflow-card"]')?.querySelector('.ln-card-title')?.textContent?.trim()
    expect(goalLaneTitle === undefined || goalLaneTitle === '').toBe(false)
    expect(narrowed.querySelector('.ln-peer-jump')?.getAttribute('title')).toBe(`${goalLaneTitle} 카드로 이동`)
    // The cable with no filter comes from the Task store alone, which no lane holds.
    const open = container.querySelector('[data-testid="lane-cable-lane:keeper:k-wired-goal-tasks/c-1"]')
    expect(open?.getAttribute('data-direction')).toBe('in')
    expect(open?.querySelector('.ln-peer-jump')).toBeNull()
  })

  it('brings a lane only cables wire into view from the address, however late the patch list answers', async () => {
    let openGate: () => void = () => undefined
    const gate = new Promise<void>((resolve) => { openGate = resolve })
    stubSingleKeeperLaneServer({
      idleKeepers: [{ name: 'k-wired' }],
      listPatchReadGate: gate,
      patches: [relayPatch('hand-off', { cables: [['domain:tasks.out.task_created', 'keeper:k-wired.in.inbox']] })],
    })
    const laneId = 'lane:keeper:k-wired'
    navigate(`${ROUTE.lanes}?lane=${encodeURIComponent(laneId)}`)
    const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    const missingSaid = () => shellToasts.peek().some((t) => t.id > mark && t.message === '고른 흐름이 지금 목록에 없어요.')
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    // Every other source has answered and drawn its lane; the patch list has not, so the request waits.
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lane-head-btn-lane:keeper:k-solo"]')).not.toBeNull()
    })
    await new Promise((r) => setTimeout(r, 50))
    expect(missingSaid()).toBe(false)

    await act(async () => {
      openGate()
    })
    await waitFor(() => {
      const card = [...container.querySelectorAll('[data-testid="lane-workflow-card"]')]
        .find((el) => el.querySelector(`[data-testid="lane-head-btn-${laneId}"]`) !== null)
      expect(card?.getAttribute('data-focused')).toBe('true')
    })
    expect(missingSaid()).toBe(false)
  })

  it('names what blocks a flow on its card and opens it, and offers the rack among the card buttons when no cable reaches the flow', async () => {
    stubSingleKeeperLaneServer({ taskGoalId: () => 'g-stuck', goalPhase: 'BLOCKED' })
    const onNavigate = vi.fn()
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate, onInspect: vi.fn() }), { container })
    })
    const chip = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-blocker-lane:goal:g-stuck-goal:g-stuck"]')
      expect(el).not.toBeNull()
      return el as HTMLButtonElement
    })
    expect(chip.textContent?.trim()).toBe('Goal Blocked · 출시')
    fireEvent.click(chip)
    expect(onNavigate).toHaveBeenLastCalledWith(entityPath(ROUTE.workGoals, 'g-stuck'))

    // The flow serves a Goal, so its summary says how many of its Tasks are done; no cable reaches it.
    const cells = Array.from(container.querySelectorAll('[data-testid="lane-spec-grid-lane:goal:g-stuck"] .ln-spec-cell'))
      .map((cell) => `${cell.querySelector('dt')?.textContent?.trim()} ${cell.querySelector('dd')?.textContent?.trim()}`)
    expect(cells).toEqual(['담당 1명', 'Task 0/1 완료', '예약 0', '케이블 0', 'Add-on 0'])
    expect(container.querySelector('[data-testid="lane-cables-lane:goal:g-stuck"]')).toBeNull()
    fireEvent.click(container.querySelector('[data-testid="lane-cables-open-lane:goal:g-stuck"]') as HTMLButtonElement)
    expect(onNavigate).toHaveBeenLastCalledWith(`${ROUTE.lanes}?view=patchbay`)
  })

  it('counts cables as a floor after a read the server partly refused, and says nothing of cables when the list was not read', async () => {
    stubSingleKeeperLaneServer({ listRefused: [{ idOrFile: 'broken.toml', reason: 'invalid_toml' }] })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    const specCells = () => Array.from(container.querySelectorAll('[data-testid="lane-spec-grid-lane:keeper:k-solo"] .ln-spec-cell'))
      .map((cell) => `${cell.querySelector('dt')?.textContent?.trim()} ${cell.querySelector('dd')?.textContent?.trim()}`)
    await waitFor(() => {
      expect(specCells()).toContain('케이블 0 이상')
    })
    expect(container.querySelector('[data-testid="lane-cables-open-lane:keeper:k-solo"]')).not.toBeNull()

    render(null, { container })
    resetWorkflowsTabReadsForTest()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    vi.restoreAllMocks()
    stubSingleKeeperLaneServer({ patches: 'unreadable' })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: vi.fn(), onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(specCells().length).toBeGreaterThan(0)
    })
    expect(specCells().some((cell) => cell.startsWith('케이블'))).toBe(false)
    expect(container.querySelector('[data-testid="lane-cables-open-lane:keeper:k-solo"]')).toBeNull()
  })

  it('counts open Tasks and offers the rack on a quiet row once it is opened', async () => {
    stubSingleKeeperLaneServer({ taskStatus: 'todo' })
    const onNavigate = vi.fn()
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate, onInspect: vi.fn() }), { container })
    })
    const expand = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-slim-expand-lane:keeper:k-solo"]') as HTMLButtonElement | null
      if (el === null) fireEvent.click(container.querySelector('[data-testid="lanes-lens-all"]') as HTMLButtonElement)
      expect(el).not.toBeNull()
      return el!
    })
    const row = expand.closest('[data-testid="lane-workflow-card"]')!
    // A flow without a Goal holds open Tasks alone, so the row says how many are open, as its foot does.
    expect(row.querySelector('.ln-slim-task-count')?.textContent?.trim()).toBe('열린 1')
    expect(row.querySelector('[data-testid="lane-cables-open-lane:keeper:k-solo"]')).toBeNull()
    await act(async () => {
      fireEvent.click(expand)
    })
    fireEvent.click(row.querySelector('[data-testid="lane-cables-open-lane:keeper:k-solo"]') as HTMLButtonElement)
    expect(onNavigate).toHaveBeenLastCalledWith(`${ROUTE.lanes}?view=patchbay`)
  })

  it('says once on the band that the firing record was not read, instead of calling its cables unfired', async () => {
    stubSingleKeeperLaneServer({
      firingsUnreadable: 'state file is locked',
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const band = await waitFor(() => {
      const el = container.querySelector('[data-testid="lane-cables-lane:keeper:k-solo"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(band.querySelector('[data-testid="lane-cables-firings-unread-lane:keeper:k-solo"]')).not.toBeNull()
    expect(band.textContent).not.toContain('아직 울린 적 없어요')
  })

  it.each<[string, (patchbay: ListPatchbayAnswer) => unknown]>([
    [
      'Unknown PatchbayWakeMode: LATER',
      (patchbay) => ({
        ...patchbay,
        patches: patchbay.patches.map((patch) => ({ ...patch, cables: patch.cables.map((cable) => ({ ...cable, wake: 'LATER' })) })),
      }),
    ],
    ['Unknown PatchbayStateRead: PatchbayStateMoved', (patchbay) => ({ ...patchbay, state: { __typename: 'PatchbayStateMoved' } })],
    [
      'Unknown PatchbayModuleKind: PLUGIN',
      (patchbay) => ({
        ...patchbay,
        patches: patchbay.patches.map((patch) => ({
          ...patch,
          cables: patch.cables.map((cable) => ({ ...cable, from: { ...cable.from, module: { ...NO_MODULE_IDS, kind: 'PLUGIN' } } })),
        })),
      }),
    ],
    [
      'A Keeper module carries no name',
      (patchbay) => ({
        ...patchbay,
        patches: patchbay.patches.map((patch) => ({
          ...patch,
          cables: patch.cables.map((cable) => ({ ...cable, to: { module: { ...NO_MODULE_IDS, kind: 'KEEPER' } } })),
        })),
      }),
    ],
  ])('refuses a patch list it cannot read whole rather than drawing it as something else: %s', async (refusal, rewriteListAnswer) => {
    stubSingleKeeperLaneServer({
      rewriteListAnswer,
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const note = await waitFor(() => {
      const el = container.querySelector('[data-testid="lanes-patch-list-gap"]')
      expect(el?.getAttribute('data-gap')).toBe('unread')
      return el!
    })
    expect(note.textContent).toContain(refusal)
    expect(container.querySelector('.ln-patch-chip')).toBeNull()
    expect(container.querySelector('[data-testid^="lane-cables-"]')).toBeNull()
  })

  it('reads the patch list again when the server says the patchbay changed, and for no other event', async () => {
    const listeners: Array<(frame: observer.ObserverFrame) => void> = []
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.push(listener)
      return () => {
        const idx = listeners.indexOf(listener)
        if (idx >= 0) listeners.splice(idx, 1)
      }
    })
    const send = async (type: string, fields: Record<string, unknown> = {}) => {
      await act(async () => {
        const frame = observer.observerFrame(type, JSON.stringify({ type, ...fields }))
        for (const listener of listeners) listener(frame)
      })
    }
    let fired = false
    stubSingleKeeperLaneServer({
      patches: () => [
        relayPatch('solo-wake', {
          cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox', fired ? { lastFiredAt: 1_797_000_000, lastSubjectKey: 't-1' } : {}]],
        }),
      ],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const lastFire = () => container.querySelector('[data-testid="lane-cable-lane:keeper:k-solo-solo-wake/c-0"] .ln-cable-last')
    await waitFor(() => expect(lastFire()?.textContent?.trim()).toBe('아직 울린 적 없어요'))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)

    // An event about a Task refreshes the list's other sources. The patch list is not read for it.
    fired = true
    await send('task_updated')
    await new Promise((r) => setTimeout(r, 400))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)
    expect(lastFire()?.textContent?.trim()).toBe('아직 울린 적 없어요')

    // The server's word that the patchbay changed reads it again, and the row shows the firing.
    await send('workspace_dataset_changed', { dataset: 'patchbay', ts_unix: 1_797_000_001 })
    await waitFor(() => expect(lastFire()?.textContent).toContain('울림 · t-1'))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)
  })

  it('reads the patch list again with the next refresh of the list after a read of it failed', async () => {
    const listeners: Array<(frame: observer.ObserverFrame) => void> = []
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.push(listener)
      return () => {
        const idx = listeners.indexOf(listener)
        if (idx >= 0) listeners.splice(idx, 1)
      }
    })
    const send = async (type: string, fields: Record<string, unknown> = {}) => {
      await act(async () => {
        const frame = observer.observerFrame(type, JSON.stringify({ type, ...fields }))
        for (const listener of listeners) listener(frame)
      })
    }
    let readable = false
    stubSingleKeeperLaneServer({
      patches: () => readable
        ? [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })]
        : 'unreadable',
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const gap = () => container.querySelector('[data-testid="lanes-patch-list-gap"]')
    const row = () => container.querySelector('[data-testid="lane-cable-lane:keeper:k-solo-solo-wake/c-0"]')
    await waitFor(() => expect(gap()).not.toBeNull())
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)

    // The server answers again, and says nothing of the patchbay: nothing in it changed. An event that
    // refreshes the list's other sources reads the patch list with them.
    readable = true
    await send('task_updated')
    await waitFor(() => expect(row()).not.toBeNull())
    expect(gap()).toBeNull()
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)

    // Once a read answered, such an event reads the patch list no more.
    await send('task_updated')
    await new Promise((r) => setTimeout(r, 400))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)
  })

  describe('a patchbay change that comes while the patch list is being read', () => {
    const frameOf = () =>
      observer.observerFrame('workspace_dataset_changed', '{"type":"workspace_dataset_changed","dataset":"patchbay"}')
    const lastFire = () => container.querySelector('[data-testid="lane-cable-lane:keeper:k-solo-solo-wake/c-0"] .ln-cable-last')

    /**
     * The list with its first read drawn and its second read, which carries the answer from before the
     * cable fired, held on its way back. The cable has fired when this returns.
     */
    const mountWithSecondReadHeld = async () => {
      const listeners: Array<(frame: observer.ObserverFrame) => void> = []
      vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
        listeners.push(listener)
        return () => {
          const idx = listeners.indexOf(listener)
          if (idx >= 0) listeners.splice(idx, 1)
        }
      })
      const sayPatchbayChanged = () => {
        for (const listener of listeners) listener(frameOf())
      }
      let releaseSecondRead: () => void = () => undefined
      const secondReadHeld = new Promise<void>((resolve) => { releaseSecondRead = resolve })
      let fired = false
      stubSingleKeeperLaneServer({
        listPatchReadGate: (read) => (read === 2 ? secondReadHeld : undefined),
        patches: () => [
          relayPatch('solo-wake', {
            cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox', fired ? { lastFiredAt: 1_797_000_000, lastSubjectKey: 't-1' } : {}]],
          }),
        ],
      })
      await act(async () => {
        render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
      })
      await waitFor(() => expect(lastFire()?.textContent?.trim()).toBe('아직 울린 적 없어요'))
      await act(async () => { sayPatchbayChanged() })
      await waitFor(() => expect(graphqlReads('LanesPatchLinksQuery')).toBe(2))
      fired = true
      return { sayPatchbayChanged, releaseSecondRead: () => releaseSecondRead() }
    }

    it('lets the read under way end and reads once more after it, however many changes came meanwhile', async () => {
      const { sayPatchbayChanged, releaseSecondRead } = await mountWithSecondReadHeld()
      // A steady run of changes, each flushed while the second read is still on its way back.
      for (let i = 0; i < 3; i += 1) {
        await act(async () => {
          sayPatchbayChanged()
          await new Promise((r) => setTimeout(r, 300))
        })
      }
      // None of them ended that read or started another beside it.
      expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)
      expect(lastFire()?.textContent?.trim()).toBe('아직 울린 적 없어요')

      // The held answer lands; one more read follows for the changes heard meanwhile and carries the firing.
      await act(async () => { releaseSecondRead() })
      await waitFor(() => expect(lastFire()?.textContent).toContain('울림 · t-1'))
      expect(graphqlReads('LanesPatchLinksQuery')).toBe(3)
    })

    it('starts the read over for another session and reads no more than that', async () => {
      const { releaseSecondRead } = await mountWithSecondReadHeld()
      // The session changes while the second read is on its way back. That read is given up and one
      // starts for the new session; the reset of what the list knew asks for none beside it.
      await act(async () => {
        sessionEpoch.value += 1
        authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-next-session' })
      })
      await waitFor(() => expect(lastFire()?.textContent).toContain('울림 · t-1'))
      expect(graphqlReads('LanesPatchLinksQuery')).toBe(3)
      await act(async () => { releaseSecondRead() })
      await new Promise((r) => setTimeout(r, 400))
      expect(graphqlReads('LanesPatchLinksQuery')).toBe(3)
    })

    it('still reads for a change whose ask lands just as the read under way ends', async () => {
      const { sayPatchbayChanged, releaseSecondRead } = await mountWithSecondReadHeld()
      // The list asks a quarter second after the frame. The held answer is let go at that same moment,
      // outside `act`, so React takes the ask and the answer in whatever order they come.
      sayPatchbayChanged()
      setTimeout(releaseSecondRead, 250)
      await waitFor(() => expect(lastFire()?.textContent).toContain('울림 · t-1'), { timeout: 3000 })
      expect(graphqlReads('LanesPatchLinksQuery')).toBe(3)
    })
  })

  it('reads the patch list again when the event stream resyncs, since a change may have been missed', async () => {
    const resyncListeners: observer.ResyncListener[] = []
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.push(listener)
      return () => {
        const idx = resyncListeners.indexOf(listener)
        if (idx >= 0) resyncListeners.splice(idx, 1)
      }
    })
    const reconnectListeners: Array<() => void> = []
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.push(listener)
      return () => {
        const idx = reconnectListeners.indexOf(listener)
        if (idx >= 0) reconnectListeners.splice(idx, 1)
      }
    })
    let fired = false
    stubSingleKeeperLaneServer({
      patches: () => [
        relayPatch('solo-wake', {
          cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox', fired ? { lastFiredAt: 1_797_000_000, lastSubjectKey: 't-1' } : {}]],
        }),
      ],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const lastFire = () => container.querySelector('[data-testid="lane-cable-lane:keeper:k-solo-solo-wake/c-0"] .ln-cable-last')
    await waitFor(() => expect(lastFire()?.textContent?.trim()).toBe('아직 울린 적 없어요'))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)

    // The stream was cut and a cable fired meanwhile, so no word of the change came.
    fired = true
    await act(async () => {
      for (const listener of resyncListeners) listener('stream-gap')
    })
    await waitFor(() => expect(lastFire()?.textContent).toContain('울림 · t-1'))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)

    // A stream that connects again may have missed a change as well.
    await act(async () => {
      for (const listener of reconnectListeners) listener()
    })
    await waitFor(() => expect(graphqlReads('LanesPatchLinksQuery')).toBe(3))
  })

  it('waits for a lane only cables wire while the first read of the patch list failed, and finds it once a read answers', async () => {
    let readable = false
    stubSingleKeeperLaneServer({
      idleKeepers: [{ name: 'k-wired' }],
      patches: () => readable
        ? [relayPatch('hand-off', { cables: [['domain:tasks.out.task_created', 'keeper:k-wired.in.inbox']] })]
        : 'unreadable',
    })
    const laneId = 'lane:keeper:k-wired'
    navigate(`${ROUTE.lanes}?lane=${encodeURIComponent(laneId)}`)
    const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    const missingSaid = () => shellToasts.peek().some((t) => t.id > mark && t.message === '고른 흐름이 지금 목록에 없어요.')
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(container.querySelector('[data-testid="lanes-patch-list-gap"]')?.getAttribute('data-gap')).toBe('unread')
      expect(container.querySelector('[data-testid="lane-head-btn-lane:keeper:k-solo"]')).not.toBeNull()
    })
    // The note says the cable-wired lanes are not drawn, so the list does not say the lane is missing.
    await new Promise((r) => setTimeout(r, 300))
    expect(missingSaid()).toBe(false)

    readable = true
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => {
      const card = [...container.querySelectorAll('[data-testid="lane-workflow-card"]')]
        .find((el) => el.querySelector(`[data-testid="lane-head-btn-${laneId}"]`) !== null)
      expect(card?.getAttribute('data-focused')).toBe('true')
    })
    expect(missingSaid()).toBe(false)
  })

  it('has the open rack read again when the session changes, so it names the lanes of the new session', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const laneNamed = () => container.querySelector('[data-testid="pb-lane-reach-lane:keeper:k-solo"]') !== null
    await waitFor(() => expect(laneNamed()).toBe(true))
    const rackReads = graphqlReads('PatchbayRelayQuery')

    await act(async () => {
      sessionEpoch.value += 1
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-next-session' })
    })
    // The tab forgot the wiring of the session before; the rack reads again and the lane is named again.
    await waitFor(() => expect(graphqlReads('PatchbayRelayQuery')).toBeGreaterThan(rackReads))
    await waitFor(() => expect(laneNamed()).toBe(true))
    forgetUnsavedPatch()
  })

  it('reads the patch list again when the session changes and when the list is shown again after the rack', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const band = () => container.querySelector('[data-testid="lane-cables-lane:keeper:k-solo"]')
    await waitFor(() => expect(band()).not.toBeNull())
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(1)

    // Another session: the list forgets what it read and reads for the new one.
    await act(async () => {
      sessionEpoch.value += 1
      authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-next-session' })
    })
    await waitFor(() => expect(graphqlReads('LanesPatchLinksQuery')).toBe(2))
    await waitFor(() => expect(band()).not.toBeNull())

    // The rack hands the list its own read, which answers less about a cable than the list asks. The
    // list does not read while the rack is shown, and reads itself once it is shown again.
    await act(async () => {
      navigate(`${ROUTE.lanes}?view=patchbay`)
    })
    await waitFor(() => expect(container.querySelector('[data-testid="patchbay-rack-root"]')).not.toBeNull())
    await waitFor(() => expect(graphqlReads('PatchbayRelayQuery')).toBeGreaterThan(0))
    expect(graphqlReads('LanesPatchLinksQuery')).toBe(2)
    await act(async () => {
      navigate(ROUTE.lanes)
    })
    await waitFor(() => expect(graphqlReads('LanesPatchLinksQuery')).toBe(3))
    await waitFor(() => expect(band()).not.toBeNull())
    forgetUnsavedPatch()
  })

  it('keeps a lane the address names waiting while a source did not answer, and says it is missing once every source did', async () => {
    let scheduleAnswers = false
    stubSingleKeeperLaneServer({ scheduleAnswers: () => scheduleAnswers })
    navigate(`${ROUTE.lanes}?lane=${encodeURIComponent('lane:keeper:k-ghost')}`)
    const mark = Math.max(0, ...shellToasts.peek().map((t) => t.id))
    const missingSaid = () => shellToasts.peek().some((t) => t.id > mark && t.message === '고른 흐름이 지금 목록에 없어요.')
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    // The ledger did not answer, so the lane may still come: the list warns and the request waits.
    await waitFor(() => {
      expect(container.textContent).toContain('예약 원장')
      expect(container.querySelector('[data-testid^="lane-head-btn-"]')).not.toBeNull()
    })
    expect(missingSaid()).toBe(false)

    scheduleAnswers = true
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => expect(missingSaid()).toBe(true))
  })

  it('names the lanes a patch touches on the rack head and brings that card into view in the list', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const laneBtn = await waitFor(() => {
      const el = container.querySelector('[data-testid="pb-lane-reach"] button') as HTMLButtonElement | null
      expect(el).not.toBeNull()
      return el!
    })
    const laneId = laneBtn.getAttribute('data-testid')!.slice('pb-lane-reach-'.length)

    await act(async () => {
      fireEvent.click(laneBtn)
    })
    expect(currentRoute.value.query).toEqual({ lane: laneId })
    await waitFor(() => {
      const card = [...container.querySelectorAll('[data-testid="lane-workflow-card"]')]
        .find((el) => el.querySelector(`[data-testid="lane-head-btn-${laneId}"]`) !== null)
      expect(card?.getAttribute('data-focused')).toBe('true')
    })
    forgetUnsavedPatch()
  })

  it('brings the card back into view when the list reopens from the address with every source cached', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
    })
    const tab = () => h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() })
    const focusedCard = (laneId: string) =>
      [...container.querySelectorAll('[data-testid="lane-workflow-card"]')]
        .find((el) => el.querySelector(`[data-testid="lane-head-btn-${laneId}"]`) !== null)
        ?.getAttribute('data-focused')

    // Rack -> lane: the list opens with the card in view.
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(tab(), { container })
    })
    const laneBtn = await waitFor(() => {
      const el = container.querySelector('[data-testid="pb-lane-reach"] button') as HTMLButtonElement | null
      expect(el).not.toBeNull()
      return el!
    })
    const laneId = laneBtn.getAttribute('data-testid')!.slice('pb-lane-reach-'.length)
    await act(async () => {
      fireEvent.click(laneBtn)
    })
    await waitFor(() => expect(focusedCard(laneId)).toBe('true'))

    // Another screen, then back: the sources answer from the cache on the first render of the new mount.
    await act(async () => {
      render(h('div', null), { container })
    })
    navigate(ROUTE.workGoals)
    navigate(`${ROUTE.lanes}?lane=${encodeURIComponent(laneId)}`)
    await act(async () => {
      render(tab(), { container })
    })
    await waitFor(() => expect(focusedCard(laneId)).toBe('true'))
    forgetUnsavedPatch()
  })

  it('applies a lane request once even when the Lanes query answers late and remounts the board', async () => {
    let workflowsQueryCalls = 0
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) {
        const asked = `${url} ${typeof init?.body === 'string' ? init.body : ''}`
        if (asked.includes('LanesPatchLinksQuery')) return jsonResponse({ data: { patchbay: { aiCoverAvailable: false, refusedPatches: [], patches: [], state: { __typename: 'PatchbayStateLoaded', loaded: true } } } })
        if (asked.includes('WorkflowsTabQuery')) {
          workflowsQueryCalls += 1
          if (workflowsQueryCalls === 1) return jsonResponse({ error: 'forbidden for now' }, 403)
        }
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] })
      }
      if (url === '/api/v1/agents') return jsonResponse({ ok: true, data: { agents: [] } })
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({ tasks: [{ id: 't-1', title: 'Ship', priority: 1, status: 'in_progress', assignee: 'k-solo', goal_id: null }] })
      }
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [{ name: 'k-solo', status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' }],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    const laneId = 'lane:keeper:k-solo'
    navigate(`${ROUTE.lanes}?lane=${encodeURIComponent(laneId)}`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    // The Lanes query failed, the REST sources answered: the request is applied by the board drawn without it.
    await waitFor(() => {
      expect(container.querySelector(`[data-testid="lane-head-btn-${laneId}"]`)?.closest('[data-testid="lane-workflow-card"]')?.getAttribute('data-focused')).toBe('true')
    })
    expect(workflowsQueryPreparation.value.kind).not.toBe('answered')

    // The person narrows the list after the jump.
    await act(async () => {
      fireEvent.change(container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement, { target: { value: 'no-such-lane' } })
    })
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')).not.toBeNull()

    // The Lanes query answers on refresh and the board remounts under the Relay reader.
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => expect(workflowsQueryPreparation.value.kind).toBe('answered'))
    await act(async () => {
      await Promise.resolve()
    })
    expect((container.querySelector('[data-testid="lanes-search-input"]') as HTMLInputElement).value).toBe('no-such-lane')
    expect(container.querySelector('[data-testid="lanes-filter-empty"]')).not.toBeNull()
  })

  it('opens a quiet lane reached from the rack as a card that stays among the quiet lanes', async () => {
    forgetUnsavedPatch()
    stubSingleKeeperLaneServer({
      patches: [relayPatch('solo-wake', { cables: [['domain:tasks.out.task_submitted', 'keeper:k-solo.in.inbox']] })],
      taskStatus: 'todo',
    })
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    const laneBtn = await waitFor(() => {
      const el = container.querySelector('[data-testid="pb-lane-reach"] button') as HTMLButtonElement | null
      expect(el).not.toBeNull()
      return el!
    })
    const laneId = laneBtn.getAttribute('data-testid')!.slice('pb-lane-reach-'.length)
    await act(async () => {
      fireEvent.click(laneBtn)
    })
    const card = await waitFor(() => {
      const el = container.querySelector(`[data-testid="lane-head-btn-${laneId}"]`)?.closest('[data-testid="lane-workflow-card"]')
      expect(el?.getAttribute('data-focused')).toBe('true')
      return el!
    })
    // Focus opens the card; the lane is still only waiting, so it stays under the quiet lanes.
    expect(card.getAttribute('data-tier')).toBe('standard')
    expect(card.closest('[data-testid="lanes-zone-compact"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="lanes-zone-primary"]')).toBeNull()
    forgetUnsavedPatch()
  })

  it('keeps the Patchbay editor mounted across awaiting_answer -> answered and hands it the goals each later read brings', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-patchbay-host' })
    let resolveGraphql!: (res: Response) => void
    const pendingGraphql = new Promise<Response>((resolve) => {
      resolveGraphql = resolve
    })
    let workflowsQueryCalls = 0
    let patchbayQueryCalls = 0
    // Every query that reads `planning` writes the same record of the Relay store, so they all answer from one list.
    let serverGoals = [jsonGoal('g-late', '뒤늦게 도착한 목표', 'EXECUTING')]
    const planningAnswer = () =>
      planningResponse({ __typename: 'PlanningSnapshot', goals: serverGoals }, { clients: [] })

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) {
        const bodyText = typeof init?.body === 'string' ? init.body : ''
        const combined = `${url} ${bodyText}`
        if (combined.includes('PatchbayRelayQuery')) {
          patchbayQueryCalls += 1
          return jsonResponse({
            data: {
              patchbay: {
                groups: [
                  {
                    id: 'builders',
                    name: 'builders',
                    description: '',
                    instructions: '',
                    goals: ['g-late', 'g-later'],
                    members: [{ name: 'k-rack', status: 'IDLE' }],
                    inboxDepth: 0,
                    inboxItems: [],
                    outJacks: [],
                  },
                ],
                refusedGroups: [],
                unresolvedKeepers: [],
                patches: [],
                refusedPatches: [],
                templates: [],
                refusedTemplates: [],
                availableTools: [],
                availableAddons: [],
                outJacks: [],
                goalThroughput: {
                  linkedGoalIds: [],
                },
                state: { __typename: 'PatchbayStateLoaded', loaded: true },
                configuredKeeperNames: ['k-rack'],
                aiCoverAvailable: false,
              },
            },
          })
        }
        if (combined.includes('WorkflowsTabQuery')) {
          workflowsQueryCalls += 1
          if (workflowsQueryCalls === 1) return pendingGraphql
        }
        return planningAnswer()
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) {
        return jsonResponse({
          keepers: [
            { name: 'k-rack', status: 'active', phase: 'idle', health: 'ok', paused: false, keepalive_running: true, activation_mode: 'always', runtime_id: 'r1' },
          ],
        })
      }
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })

    const goalTags = () => [...container.querySelectorAll('.pb-goal-tag')].map((el) => el.textContent?.trim())

    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-view-patchbay"]') as HTMLButtonElement)
    })
    const rackBefore = await waitFor(() => {
      const el = container.querySelector('[data-testid="patchbay-rack-root"]')
      expect(el).not.toBeNull()
      return el
    })
    // No goal has been read yet, so the group's goal tags can only show ids.
    await waitFor(() => {
      expect(goalTags()).toEqual(['g-late', 'g-later'])
    })
    expect(patchbayQueryCalls).toBe(1)
    expect(workflowsQueryPreparation.value.kind).not.toBe('answered')

    await act(async () => {
      resolveGraphql(planningAnswer())
    })
    await waitFor(() => {
      expect(goalTags()).toEqual(['뒤늦게 도착한 목표', 'g-later'])
    })
    expect(workflowsQueryPreparation.value.kind).toBe('answered')
    expect(container.querySelectorAll('[data-testid="patchbay-rack-root"]')).toHaveLength(1)
    expect(container.querySelector('[data-testid="patchbay-rack-root"]')).toBe(rackBefore)
    expect(patchbayQueryCalls).toBe(1)

    // A later read of the Lanes query reaches the editor too, and still does not replace it.
    serverGoals = [...serverGoals, jsonGoal('g-later', '새로 읽어 온 목표', 'EXECUTING')]
    await act(async () => {
      fireEvent.click(container.querySelector('.refresh-btn') as HTMLButtonElement)
    })
    await waitFor(() => {
      expect(goalTags()).toEqual(['뒤늦게 도착한 목표', '새로 읽어 온 목표'])
    })
    expect(container.querySelector('[data-testid="patchbay-rack-root"]')).toBe(rackBefore)
  })

  it('reads the Lanes view from the address and writes it back when the view switch is pressed', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url.startsWith('/graphql')) {
        const bodyText = typeof init?.body === 'string' ? init.body : ''
        if (`${url} ${bodyText}`.includes('PatchbayRelayQuery')) {
          return jsonResponse({
            data: {
              patchbay: {
                groups: [],
                refusedGroups: [],
                unresolvedKeepers: [],
                patches: [],
                refusedPatches: [],
                templates: [],
                refusedTemplates: [],
                availableTools: [],
                availableAddons: [],
                outJacks: [],
                goalThroughput: {
                  linkedGoalIds: [],
                },
                state: { __typename: 'PatchbayStateLoaded', loaded: true },
                configuredKeeperNames: ['sangsu'],
                aiCoverAvailable: false,
              },
            },
          })
        }
        return planningResponse({ __typename: 'PlanningSnapshot', goals: [] }, { clients: [] })
      }
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: 'r1', subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) return jsonResponse({ tasks: [] })
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        return jsonResponse({ status: 'ok', schedule_store_known: true, requests: [], total_count: 0, truncated: false, next_cursor: null, keeper_targets: [], counts: { active: 0, due: 0, delivered: 0, terminal_without_success: 0 } })
      }
      if (url.startsWith('/api/v1/gate/keepers')) return jsonResponse({ keepers: [] })
      if (url.includes('/turns')) return jsonResponse({ keepers: [] })
      return jsonResponse({})
    })
    const rack = () => container.querySelector('[data-testid="patchbay-rack-root"]')
    const pressed = (view: 'patchbay' | 'flows') =>
      container.querySelector(`[data-testid="lanes-view-${view}"]`)?.getAttribute('aria-pressed')

    // A reload or a shared link: the address already names the Patchbay when the page is drawn.
    navigate(`${ROUTE.lanes}?view=patchbay`)
    await act(async () => {
      render(h(WorkflowsTab, { subroute: 'workflows', onNavigate: (path: string) => { navigate(path) }, onInspect: vi.fn() }), { container })
    })
    await waitFor(() => {
      expect(rack()).not.toBeNull()
    })
    expect(pressed('patchbay')).toBe('true')
    expect(pressed('flows')).toBe('false')

    // Picking up a cable starts a patch that is not saved. It is still open after each way of leaving the rack.
    const openPatch = () =>
      (container.querySelector('[data-testid="patchbay-patch-select"]') as HTMLSelectElement | null)?.value
    await waitFor(() => {
      expect(container.querySelector('[data-testid="patchbay-chassis"]')?.getAttribute('data-loading')).toBe('false')
    })
    expect(openPatch()).toBe('')
    await act(async () => {
      fireEvent.click(
        container.querySelector('[data-testid="pb-jack-domain:tasks.out.task_submitted"]') as HTMLButtonElement,
      )
    })
    await act(async () => {
      fireEvent.click(
        container.querySelector('[data-testid="pb-jack-keeper:sangsu.in.inbox"]') as HTMLButtonElement,
      )
    })
    expect(openPatch()).toBe('patch-1')

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-view-flows"]') as HTMLButtonElement)
    })
    expect(currentRoute.value.query.view).toBeUndefined()
    expect(window.location.hash).toBe('#/lanes')
    expect(rack()).toBeNull()
    expect(pressed('flows')).toBe('true')

    await act(async () => {
      fireEvent.click(container.querySelector('[data-testid="lanes-view-patchbay"]') as HTMLButtonElement)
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
})

describe('scheduleDrive: whether a schedule row is moving now', () => {
  const drive = (status: ScheduleRow['status'], queueStatus: 'matched_pending' | null = null) => scheduleDrive({ status, queueStatus })

  it('splits a row that is due or delivering from one set for later and one already settled', () => {
    expect(drive('due')).toBe('live')
    expect(drive('running')).toBe('live')
    expect(drive('scheduled')).toBe('waiting')
    for (const settled of ['succeeded', 'failed', 'cancelled', 'expired'] as const) expect(drive(settled)).toBe('ended')
  })

  it('reads a wake waiting in the queue as live whatever the schedule status says', () => {
    expect(drive('scheduled', 'matched_pending')).toBe('live')
  })

  it('does not guess for a status outside the closed set, whatever its case', () => {
    expect(drive({ kind: 'unknown', raw: 'Due' })).toBe('unknown')
    expect(drive({ kind: 'unknown', raw: 'RUNNING' })).toBe('unknown')
  })

  it('does not guess for a missing or unrecognized status', () => {
    expect(drive(null)).toBe('unknown')
    expect(drive({ kind: 'unknown', raw: 'paused-by-a-future-server' })).toBe('unknown')
  })
})

describe('subscriptionLamp: a patch cable reads as lit, dim, cut or unseen', () => {
  it('lights a cable with new observations, dims a quiet one, and shows a cut or refused cable as an error', () => {
    expect(subscriptionLamp('unread').light).toBe('lit')
    expect(subscriptionLamp('read').light).toBe('dim')
    expect(subscriptionLamp('unavailable')).toEqual({ light: 'err', label: '끊김' })
    expect(subscriptionLamp('keeper_cannot_read')).toEqual({ light: 'err', label: '권한 없음' })
    expect(subscriptionLamp('unknown').light).toBe('unseen')
  })

  it('names every state in words, so a quiet or unknown cable is not told apart by shade alone', () => {
    for (const state of ['unread', 'read', 'unavailable', 'keeper_cannot_read', 'unknown'] as const) {
      expect(subscriptionLamp(state).label.length).toBeGreaterThan(0)
    }
  })
})

describe('addonAct: what an Add-on lamp claims', () => {
  it('uses the rack words for on, busy and off', () => {
    expect(addonAct('on')).toEqual({ light: 'lit', label: '켜짐', fault: 'none' })
    expect(addonAct('busy')).toEqual({ light: 'changing', label: '바뀌는 중', fault: 'none' })
    expect(addonAct('off')).toEqual({ light: 'off', label: '꺼짐', fault: 'none' })
  })

  it('does not say a module with a problem is off: the lamp cannot tell if its worker still runs', () => {
    expect(addonAct('trouble')).toEqual({ light: 'unseen', label: '가동 미확인', fault: 'err' })
  })
})

describe('scheduleUntilText: the countdown on a waiting schedule', () => {
  it('rounds the last minute up to whole seconds', () => {
    expect(scheduleUntilText(59.743).text).toBe('1분 후')
    expect(scheduleUntilText(41.2).text).toBe('42초 후')
    expect(scheduleUntilText(0.4).text).toBe('1초 후')
    expect(scheduleUntilText(59.743).overdue).toBe(false)
  })

  it('says the time has passed when a row still waits after its due time', () => {
    expect(scheduleUntilText(0)).toEqual({ text: '시각 지남', overdue: true })
    expect(scheduleUntilText(-30)).toEqual({ text: '시각 지남', overdue: true })
    expect(scheduleUntilText(Number.NaN)).toEqual({ text: '시각 지남', overdue: true })
  })
})

describe('foldSchedules: a long schedule list folds without hiding what runs now', () => {
  const item = (id: string, status: ScheduleRow['status'], queueStatus: 'matched_pending' | null = null) => ({ id, row: { status, queueStatus } })
  const rows = [
    item('a', 'scheduled'), item('b', 'scheduled'), item('c', 'scheduled'), item('d', 'scheduled'),
    item('e', 'scheduled'), item('f', 'due'), item('g', 'scheduled', 'matched_pending'), item('h', 'succeeded'),
  ]

  it('shows the first rows and counts the rest, with the live rows leading', () => {
    const folded = foldSchedules(rows, false, 4)
    expect(folded.visible.map((r) => r.id)).toEqual(['f', 'g', 'a', 'b'])
    expect(folded.hidden).toBe(4)
    expect(folded.ordered.map((r) => r.id)).toEqual(['f', 'g', 'a', 'b', 'c', 'd', 'e', 'h'])
  })

  it('shows every row once expanded, and nothing folds a short list', () => {
    expect(foldSchedules(rows, true, 4)).toMatchObject({ hidden: 0 })
    expect(foldSchedules(rows, true, 4).visible).toHaveLength(8)
    expect(foldSchedules(rows.slice(0, 3), false, 4)).toMatchObject({ hidden: 0 })
    expect(foldSchedules([], false, 4)).toEqual({ ordered: [], visible: [], hidden: 0 })
  })
})

describe('a flow card: what blocks it, and how it counts its Tasks', () => {
  it('writes each kind of blocker in the words of its row, with the page that acts on it', () => {
    expect(laneBlockerChip({ kind: 'keeper_fault', keeper: 'k-a' }))
      .toMatchObject({ key: 'keeper-fault:k-a', label: '오류 · k-a', path: keeperPath('k-a', 'chat') })
    expect(laneBlockerChip({ kind: 'keeper_needs_start', keeper: 'k-a' }))
      .toMatchObject({ key: 'keeper-start:k-a', label: '기동 필요 · k-a', path: keeperPath('k-a', 'chat') })
    expect(laneBlockerChip({ kind: 'goal_blocked', goalId: 'g-1', title: '출시' }))
      .toMatchObject({ key: 'goal:g-1', label: 'Goal Blocked · 출시', path: entityPath(ROUTE.workGoals, 'g-1') })
    expect(laneBlockerChip({ kind: 'rejection_unanswered', taskId: 'task-9' }))
      .toMatchObject({ key: 'task:task-9', label: '반려 미응답 · task-9', path: entityPath(ROUTE.workTasks, 'task-9') })
  })

  it('says a ratio of finished Tasks only for a flow that holds a Goal', () => {
    const counts = { total: 4, todo: 1, inProgress: 1, awaitingVerification: 1, done: 1 }
    expect(laneTaskSummary({ goals: [makeGoal('g-1', '출시')], taskCounts: counts })).toBe('1/4 완료')
    expect(laneTaskSummary({ goals: [], taskCounts: counts })).toBe('열린 3')
    expect(laneTaskSummary({ goals: [], taskCounts: { total: 0, todo: 0, inProgress: 0, awaitingVerification: 0, done: 0 } })).toBe('없음')
  })

  it('awaits review for a verdict or a confirmation, and leaves a Blocked Goal to the blocker chips', () => {
    expect(laneAwaitsReview({ goals: [makeGoal('g-1', '출시', 'Blocked')], tasks: [] })).toBe(false)
    expect(laneAwaitsReview({ goals: [makeGoal('g-1', '출시', 'Awaiting_confirmation')], tasks: [] })).toBe(true)
    expect(laneAwaitsReview({ goals: [], tasks: [makeTask('t-1', '검증', 'AwaitingVerification', 'k-a', null)] })).toBe(true)
  })

  it('lists rejected Tasks in the order their numbers read', () => {
    const rejected = (id: string): TaskItem => ({ ...makeTask(id, id, 'InProgress', 'k-a', null), unansweredRejection: { kind: 'unreadable' } })
    const snap = buildWorkflowLanes({
      rack: null,
      subscriptions: null,
      schedules: [],
      keepers: [makeKeeper('k-a')],
      goals: [],
      tasks: [rejected('task-10'), rejected('task-9')],
    })
    expect(snap.lanes[0]?.blockers).toEqual([
      { kind: 'rejection_unanswered', taskId: 'task-9' },
      { kind: 'rejection_unanswered', taskId: 'task-10' },
    ])
  })
})

describe('buildWorkflowLanes: the patchbay wires Keepers into flows', () => {
  function patchCable(fromJack: string, toJack: string) {
    return { fromJack, toJack }
  }
  const empty = { rack: makeRack([]), subscriptions: null, schedules: [], tasks: [] }
  const keepers = [
    makeKeeper('lead', { group: 'leads' }),
    makeKeeper('maker', { group: 'makers' }),
    makeKeeper('bystander', { group: 'ops' }),
  ]
  const cycle = {
    enabled: true,
    cables: [
      patchCable('goal:g-cycle.out.executing', 'group:leads.in.dispatch_one'),
      patchCable('domain:tasks.out.task_created', 'keeper:maker.in.inbox'),
    ],
  }

  it('draws a Keeper a cable names as a flow that stands by, and leaves the others idle', () => {
    const snap = buildWorkflowLanes({ ...empty, keepers, goals: [], patchWiring: patchWiringOf([cycle]) })
    expect(snap.lanes.map((lane) => [lane.keepers.map((k) => k.name), lane.flowPulse])).toEqual([
      [['lead'], 'standby'],
      [['maker'], 'standby'],
    ])
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['bystander'])
  })

  it('keeps a wired Keeper in the flow its work already put it in, with that flow\'s activity', () => {
    const snap = buildWorkflowLanes({
      ...empty,
      keepers,
      goals: [],
      tasks: [makeTask('t-1', '화면 고치기', 'InProgress', 'maker', null)],
      patchWiring: patchWiringOf([cycle]),
    })
    const makerLane = snap.lanes.find((lane) => lane.keepers.some((k) => k.name === 'maker'))
    expect(makerLane?.tasks.map((t) => t.id)).toEqual(['t-1'])
    expect(makerLane?.flowPulse).not.toBe('standby')
    expect(snap.lanes).toHaveLength(2)
  })

  it('draws every member of a wired group as one flow', () => {
    const crew = [
      makeKeeper('maker-1', { group: 'makers' }),
      makeKeeper('maker-2', { group: 'makers' }),
      makeKeeper('maker-3', { group: 'makers' }),
      makeKeeper('bystander', { group: 'ops' }),
    ]
    const wiring = patchWiringOf([{ enabled: true, cables: [patchCable('domain:tasks.out.task_created', 'group:makers.in.dispatch_one')] }])
    const snap = buildWorkflowLanes({ ...empty, keepers: crew, goals: [], patchWiring: wiring })
    expect(snap.lanes.map((lane) => [lane.keepers.map((k) => k.name).sort(), lane.flowPulse])).toEqual([
      [['maker-1', 'maker-2', 'maker-3'], 'standby'],
    ])
    expect(snap.idleKeepers.map((k) => k.name)).toEqual(['bystander'])
  })

  it('adds a wired Keeper to the flow its group mate already has, which is why the list waits for the patches', () => {
    const pair = [makeKeeper('alpha', { group: 'ops' }), makeKeeper('bravo', { group: 'ops' })]
    const tasks = [makeTask('t-1', '화면 고치기', 'InProgress', 'bravo', null)]
    const wiring = patchWiringOf([{ enabled: true, cables: [patchCable('domain:tasks.out.task_created', 'keeper:alpha.in.inbox')] }])
    const unread = buildWorkflowLanes({ ...empty, keepers: pair, goals: [], tasks, patchWiring: null })
    const read = buildWorkflowLanes({ ...empty, keepers: pair, goals: [], tasks, patchWiring: wiring })
    expect(unread.lanes.map((lane) => lane.keepers.map((k) => k.name).sort())).toEqual([['bravo']])
    expect(unread.idleKeepers.map((k) => k.name)).toEqual(['alpha'])
    expect(read.lanes.map((lane) => lane.keepers.map((k) => k.name).sort())).toEqual([['alpha', 'bravo']])
    expect(read.idleKeepers).toEqual([])
    // The flow is named after another member once `alpha` joins, so a lane id taken before the patch
    // list is read may name no card after it.
    expect(read.lanes[0]!.id).not.toBe(unread.lanes[0]!.id)
  })

  it('draws no flow from cables while the patch list is not read, or when the patch is switched off', () => {
    for (const patchWiring of [null, patchWiringOf([{ ...cycle, enabled: false }])]) {
      const snap = buildWorkflowLanes({ ...empty, keepers, goals: [], patchWiring })
      expect(snap.lanes).toEqual([])
      expect(snap.idleKeepers.map((k) => k.name)).toEqual(['bystander', 'lead', 'maker'])
    }
  })
})

describe('LanesComposer Goal select', () => {
  // A Goal picked in the composer closed on a refresh. The select fell back
  // to "Goal 없이 단독 실행" and the lane was created with no goal_id.
  it('keeps the held Goal listed after it closes', () => {
    const props = {
      keepers: ['maker'],
      rack: null,
      subscriptionConfig: null,
      canEditSubscriptions: false,
      onCreated: vi.fn(),
      onClose: vi.fn(),
    }
    const view = render(h(LanesComposer, { ...props, goals: [makeGoal('g1', 'Open goal'), makeGoal('g2', 'Picked goal')] }))
    const select = view.getByTestId('lanes-composer-goal') as HTMLSelectElement
    fireEvent.change(select, { target: { value: 'g2' } })

    view.rerender(h(LanesComposer, { ...props, goals: [makeGoal('g1', 'Open goal'), makeGoal('g2', 'Picked goal', 'Completed')] }))

    expect(select.value).toBe('g2')
    expect([...select.options].map((option) => option.value)).toEqual(['', 'g1', 'g2'])
    view.unmount()
  })
})

describe('LanesComposer wake for a new Task', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    sessionEpoch.value += 1
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-1' })
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  const WAKE_LINE = 'Task task-77 "문서 정리" 를 아직 아무도 맡지 않았으면 맡아 진행하세요. '

  // `masc_add_task` answers task-77; each schedule call takes the next reply.
  function serve(scheduleReplies: readonly unknown[]) {
    const calls = { addTask: 0, schedules: [] as Record<string, unknown>[] }
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/mcp' && init?.method === 'POST') {
        calls.addTask += 1
        const rpc = JSON.parse(String(init.body)) as { id?: unknown }
        const text = JSON.stringify({ ok: true, task_id: 'task-77', title: '문서 정리' })
        return jsonResponse({ jsonrpc: '2.0', id: rpc.id, result: { content: [{ type: 'text', text }] } })
      }
      if (url === '/api/v1/tools/masc_schedule_create') {
        const reply = scheduleReplies[calls.schedules.length]
        calls.schedules.push(JSON.parse(String(init?.body)) as Record<string, unknown>)
        return jsonResponse(reply)
      }
      return jsonResponse({})
    })
    return calls
  }

  function openComposer(onCreated: () => void) {
    return render(h(LanesComposer, {
      keepers: ['maker'],
      goals: [],
      rack: null,
      subscriptionConfig: null,
      canEditSubscriptions: false,
      onCreated,
      onClose: vi.fn(),
    }))
  }

  // The wake named the new Task by title only. `keeper_task_claim` without an
  // id takes the backlog's highest-priority, oldest Task, so the woken Keeper
  // could claim another one. A typed instruction also dropped the Task line.
  it('names the created task id in the wake for the chosen Keeper, also under a typed instruction', async () => {
    const calls = serve([{ ok: true }])
    const onCreated = vi.fn()
    const view = openComposer(onCreated)
    fireEvent.input(view.getByTestId('lanes-composer-task-title'), { target: { value: '문서 정리' } })
    fireEvent.input(view.getByTestId('lanes-composer-message'), { target: { value: '오늘 안에 끝내 주세요.' } })
    await act(async () => {
      fireEvent.submit(view.getByTestId('lanes-composer-form'))
    })

    await waitFor(() => expect(onCreated).toHaveBeenCalled())
    expect(calls.schedules).toHaveLength(1)
    expect(calls.schedules[0]).toMatchObject({
      keeper_name: 'maker',
      recurrence_kind: 'one_shot',
      message: `${WAKE_LINE}오늘 안에 끝내 주세요.`,
    })
    view.unmount()
  })

  // The Task exists once the first schedule fails, and its title field is
  // empty. The next submit woke the Keeper with no Task named.
  it('still names the Task when the wake is sent again after a failed schedule', async () => {
    const calls = serve([{ ok: false, message: 'store busy' }, { ok: true }])
    const onCreated = vi.fn()
    const view = openComposer(onCreated)
    fireEvent.input(view.getByTestId('lanes-composer-task-title'), { target: { value: '문서 정리' } })
    await act(async () => {
      fireEvent.submit(view.getByTestId('lanes-composer-form'))
    })
    await waitFor(() => expect(view.getByRole('alert').textContent).toContain('store busy'))
    expect((view.getByTestId('lanes-composer-task-title') as HTMLInputElement).value).toBe('')

    await act(async () => {
      fireEvent.submit(view.getByTestId('lanes-composer-form'))
    })

    await waitFor(() => expect(onCreated).toHaveBeenCalled())
    expect(calls.addTask).toBe(1)
    expect(calls.schedules).toHaveLength(2)
    expect(String(calls.schedules[1]!.message).startsWith(WAKE_LINE)).toBe(true)
    view.unmount()
  })
})
