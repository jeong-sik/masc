// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { render, act, fireEvent, waitFor } from '@testing-library/react'
import { authSession, resetAuthStateForTests, sessionEpoch } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { observedAbsent } from '../../core/resource-cache'
import type { KeeperRosterItem } from '../keepers/types'
import { rackOf } from '../runtime/addon-rack'
import { decodeSubscriptionConfig, SUBSCRIPTIONS_PATH } from '../runtime/addon-subscriptions'
import type { LaneAddonDeclaration, LaneAddonInstanceRow } from '../runtime/types'
import type { ScheduleRow } from '../work/schedule-observation'
import type { GoalItem, TaskItem } from '../work/types'
import { buildWorkflowLanes } from './lanes-model'
import { WorkflowsTab } from './workflows-tab'

const AUTH_METHODS = { google: false, github: false, local_operator: true } as const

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
    activity: { kind: 'unavailable' },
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

function makeSchedule(id: string, definition: ScheduleRow['definition'], status = 'scheduled'): ScheduleRow {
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
})

describe('WorkflowsTab DOM integration', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    sessionEpoch.value += 1
    authSession.value = makeSignedInSession({ role: 'admin', authMethods: AUTH_METHODS, csrfToken: 'csrf-1' })
  })

  afterEach(() => {
    render(null, { container })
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
        return jsonResponse({
          data: {
            planning: {
              __typename: 'PlanningSnapshot',
              goals: [{
                id: 'Goal:g-1',
                goalId: 'g-1',
                criterionRevision: 'rev-1',
                title: '문서 검증 완료',
                measure: { __typename: 'GoalDoneWhenMeasure', condition: '검증 통과' },
                procedure: '리뷰',
                dueDate: null,
                priority: 1,
                phase: { kind: 'AWAITING_CONFIRMATION', resumePhase: null },
                lastReviewNote: null,
                createdAt: '2026-12-07T00:00:00Z',
                updatedAt: '2026-12-07T07:00:00Z',
                criterionReview: { state: 'VIABLE', reason: '확인됨', detail: null },
                verification: {
                  __typename: 'GoalVerificationRecord',
                  goalId: 'g-1',
                  completion: { __typename: 'GoalCompletionIdle', idle: true },
                },
              }],
            },
          },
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
      if (url.startsWith('/graphql')) {
        return jsonResponse({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      }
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
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/planning'))).toBe(false)
    expect(requestedUrls.some((u) => u.startsWith('/graphql'))).toBe(true)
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

  it('surfaces a strict parse alert when GraphQL planning returns an error payload', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: null, subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) return jsonResponse({ errors: [{ message: 'ledger unavailable' }] })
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
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain('ledger unavailable')
    })
  })

  it('isolates a malformed Relay Goal row without dropping valid Goal cards', async () => {
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/api/v1/lane-addons') {
        return jsonResponse({ configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] }, instances: [], rows: [], coverage: [] })
      }
      if (url === SUBSCRIPTIONS_PATH) {
        return jsonResponse({ source_path: '/cfg/lane-subscriptions.toml', source_revision: null, subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/graphql')) {
        return jsonResponse({
          data: {
            planning: {
              __typename: 'PlanningSnapshot',
              goals: [
                {
                  id: 'Goal:g-ok',
                  goalId: 'g-ok',
                  criterionRevision: 'rev-1',
                  title: '정상 목표',
                  measure: { __typename: 'GoalDoneWhenMeasure', condition: '통과' },
                  procedure: '검증',
                  dueDate: null,
                  priority: 1,
                  phase: { kind: 'EXECUTING', resumePhase: null },
                  lastReviewNote: null,
                  createdAt: '2026-12-07T00:00:00Z',
                  updatedAt: '2026-12-07T07:00:00Z',
                  criterionReview: { state: 'VIABLE', reason: 'ok', detail: null },
                  verification: {
                    __typename: 'GoalVerificationRecord',
                    goalId: 'g-ok',
                    completion: { __typename: 'GoalCompletionIdle', idle: true },
                  },
                },
                {
                  id: 'Goal:g-bad',
                  goalId: 'g-bad',
                  criterionRevision: 'rev-1',
                  title: '깨진 목표',
                  measure: { __typename: 'GoalDoneWhenMeasure', condition: '통과' },
                  procedure: '검증',
                  dueDate: null,
                  priority: 2,
                  // PAUSED without resumePhase violates mapRelayGoalToItem invariant
                  phase: { kind: 'PAUSED', resumePhase: null },
                  lastReviewNote: null,
                  createdAt: '2026-12-07T00:00:00Z',
                  updatedAt: '2026-12-07T07:00:00Z',
                  criterionReview: { state: 'VIABLE', reason: 'ok', detail: null },
                  verification: {
                    __typename: 'GoalVerificationRecord',
                    goalId: 'g-bad',
                    completion: { __typename: 'GoalCompletionIdle', idle: true },
                  },
                },
              ],
            },
          },
        })
      }
      if (url.startsWith('/api/v1/dashboard/execution')) {
        return jsonResponse({
          tasks: [{ id: 't-ok', title: '작업', status: 'InProgress', priority: 1, assignee: 'alpha', goal_id: 'g-ok' }],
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
      expect(container.querySelector('[data-testid="lanes-source-warnings"]')?.textContent).toContain('Goal 1건을 형식 불일치로 제외했습니다.')
    })
    expect(container.querySelector('[data-testid="lane-goal-g-ok"]')?.textContent).toContain('정상 목표')
  })
})
