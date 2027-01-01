import { goalToolResult } from '../../test-support/goal-tool'
import { toolReceipt } from '../../test-support/keeper-decision'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { ADMIN_DECISION_LOCKED, KEEPER_ANSWER_LOCKED } from '../../lib/gate-approval-labels'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { act, cleanup, fireEvent, within } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('uplot', () => {
  class MockUPlot {
    width = 480
    constructor(_opts: unknown, _data: unknown, mount?: HTMLElement) {
      if (mount) {
        const el = document.createElement('div')
        el.className = 'uplot-mock'
        mount.appendChild(el)
      }
    }
    setData(): void {}
    setSize(): void {}
    destroy(): void {}
    static sync(key: string) {
      return { key }
    }
  }
  return { default: MockUPlot }
})
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { closeStudy, studyWindow } from '../runtime/study-session'
import { ROUTE, entityPath, inboxItemPath } from '../../routes/paths'
import { currentRoute, navigate } from '../../routes/router'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { READ_LATE_AFTER_MS } from '../../core/late-read'
import {
  observerConnected, rereadMountedViews, resetObserverStateForTests, startObserverStream, stopObserverStream,
  subscribeObserverFrames,
} from '../../core/observer'
import * as observerModule from '../../core/observer'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { mutationOutbox } from '../../core/mutation-outbox'
import { gateModeTarget, setExternalGateMode, setGateMode } from '../../api/dashboard-gate'
import { resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetShellStateForTests, shellToasts, viewportWidth } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession, type SignedInSession } from '../../test-support/auth-session'
import { answerReceipt } from '../../test-support/keeper-answer'
import { mapRelayCandleTabLedger } from '../../api/candle-relay'
import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlCandleLedgerReady,
  gqlGoalCandleObserved,
  isCandleTabLedgerRead,
  isGoalCandleObservationRead,
} from '../../test-support/candle-graphql'
import {
  gqlDashboardGateData,
  gqlDashboardGateHitl,
  gqlDashboardGatePendingItem,
  gqlDashboardGateResolvedItem,
  gqlDashboardGateRule,
  gqlKeeperAsk,
  gqlKeeperAskFromRest,
  gqlKeeperAsksListData,
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationPageData,
  isDashboardGateRead,
  isKeeperAsksOpenRead,
  isScheduledAutomationDetailRead,
  isScheduledAutomationPageRead,
} from '../../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { renderInShell as render } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { stillClock } from '../../test-support/still-clock'
import {
  gqlTaskHistoryFirstRead,
  gqlTaskHistoryNextRead,
  gqlTaskHistoryPage,
  shownTaskHistory,
  taskGid,
  taskHistoryCursor,
  taskHistoryDisclosure,
  toggleTaskHistory,
} from '../../test-support/task-history'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { TASK_HISTORY_ACTION } from './task-history-section'
import {
  WorkWorkspace,
  buildCandleTrendSeries,
  checkTaskGoalLinkable,
  computeTaskFilterCounts,
  decodeGoalPhaseStrict,
  formatMilliCandles,
  preloadWorkSubroute,
  validateGoalInput,
  type TaskItem,
} from './index'
import { workTabs } from './subroutes'
import { refreshGoalList, refreshVerificationList } from './goals-tab-reads'
import { cancelTask, linkGoal, submitVerdict } from './task-operation'
import { transitionTask } from './task-change'
import { loadTaskSources } from './task-sources'
import { callMcpToolViaCore, filterTasksByChip, readWorkspacePrecondition } from './types'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

function gqlGoal(opts: {
  id: string
  title: string
  phase?: 'EXECUTING' | 'VERIFYING' | 'AWAITING_CONFIRMATION' | 'COMPLETED' | 'DROPPED' | 'PAUSED' | 'BLOCKED'
  priority?: number
  condition?: string
  procedure?: string
  criterionRevision?: string
  criterionReview?: { __typename: string; reason?: string | null; detail?: string | null; unchecked?: boolean }
  linkedTasks?: readonly {
    taskId: string
    title: string
    priority: number
    lifecycle: { __typename: string; assigneeName?: string | null }
  }[]
  archivedTasks?: number
  pendingApprovalCount?: number
  activity?: Record<string, unknown>
  verification?: Record<string, unknown>
  measurement?: Record<string, unknown>
}) {
  const linkedTasks = opts.linkedTasks ?? []
  const archived = opts.archivedTasks ?? 0
  const criterionRevision = opts.criterionRevision ?? `rev-${opts.id}`
  return {
    id: btoa(`Goal:${opts.id}`),
    goalId: opts.id,
    criterionRevision,
    title: opts.title,
    measure: { __typename: 'GoalDoneWhenMeasure', condition: opts.condition ?? 'Ready' },
    procedure: opts.procedure ?? 'Check',
    dueDate: null,
    priority: opts.priority ?? 1,
    phase: { kind: opts.phase ?? 'EXECUTING', resumePhase: null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    pushedToOperator: null,
    criterionReview: opts.criterionReview ?? { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: opts.verification ?? {
      __typename: 'GoalVerificationRecord',
      goalId: opts.id,
      completion: { __typename: 'GoalCompletionIdle', idle: true },
    },
    linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: linkedTasks.length + archived, archived },
    tasks: linkedTasks.map((t) => ({ id: btoa(`Task:${t.taskId}`), ...t })),
    pendingApprovalCount: opts.pendingApprovalCount ?? 0,
    activity: opts.activity ?? {
      __typename: 'GoalActivityUnavailable',
      unavailable: true,
      detail: 'No timestamp candidate parsed for this goal',
    },
    measurement: opts.measurement ?? { __typename: 'GoalMeasurementNotRecorded', criterionRevision },
  }
}

function gqlGoals(goals: unknown[] = []): Response {
  return jsonResponse({
    data: {
      goals: {
        __typename: 'GoalsSnapshot',
        goals,
      },
    },
  })
}

function gqlPlanning(goals: unknown[] = []): Response {
  return jsonResponse({
    data: {
      planning: {
        __typename: 'PlanningSnapshot',
        goals,
      },
    },
  })
}

function isGoalsVerificationRead(url: string, init?: RequestInit): boolean {
  return graphqlOperation(url, init) === 'GoalsTabReadsVerificationRequestsQuery'
}

function isTasksVerificationEvidenceRead(url: string, init?: RequestInit): boolean {
  return graphqlOperation(url, init) === 'TasksTabVerificationEvidenceQuery'
}

function isTaskVerificationsRead(url: string, init?: RequestInit): boolean {
  return graphqlOperation(url, init) === 'TaskVerificationsReadQuery'
}

/** Answers `TaskVerificationRunsQuery` with one run that has not ended. */
function gqlTaskVerificationRun(taskId: string, verificationId: string, authorityActor: string): Response {
  return jsonResponse({
    data: {
      taskInspection: {
        __typename: 'TaskInspectionBacklog',
        task: {
          id: taskGid(taskId),
          verificationRuns: {
            totalCount: 1,
            edges: [{
              cursor: `after-${verificationId}`,
              node: {
                __typename: 'VerificationRun',
                id: btoa(`VerificationRun:${verificationId}`),
                verificationId,
                authorityActor,
                state: { __typename: 'VerificationRunRunning', running: true },
              },
            }],
            pageInfo: { endCursor: `after-${verificationId}`, hasNextPage: false },
          },
        },
      },
    },
  })
}

function isPublishedArtifactsRead(url: string, init?: RequestInit): boolean {
  return graphqlOperation(url, init) === 'PublishedArtifactsListQuery'
}

function gqlPublishedArtifacts() {
  return jsonResponse({
    data: {
      publishedArtifacts: {
        __typename: 'PublishedArtifactsListing',
        publishedArtifacts: [],
        diagnostics: [],
      },
    },
  })
}

function gqlVerificationRequest(overrides: Record<string, unknown> = {}) {
  return {
    requestId: 'vr-1',
    taskId: 'task-1',
    taskTitle: 'Verification task',
    createdAt: '2026-11-25T00:00:00Z',
    submittedBy: 'worker',
    completionContract: [],
    requiredArtifacts: [],
    submittedEvidence: [],
    requiredArtifactsError: null,
    submittedEvidenceError: null,
    evidenceProjectionError: null,
    review: null,
    ...overrides,
  }
}

function gqlVerificationRequests(
  opts: {
    requests?: readonly Record<string, unknown>[]
    total?: number
    truncated?: boolean
    backlogError?: string | null
    backlogRecovery?: string | null
    awaitingUnresolvedTotal?: number | null
    unreadableTotal?: number | null
  } = {},
  status = 200,
): Response {
  const requests = opts.requests ?? []
  return jsonResponse({
    data: {
      verificationRequests: {
        total: opts.total ?? requests.length,
        truncated: opts.truncated ?? false,
        backlogError: opts.backlogError ?? null,
        backlogRecovery: opts.backlogRecovery ?? null,
        awaitingUnresolvedTotal: opts.awaitingUnresolvedTotal === undefined ? 0 : opts.awaitingUnresolvedTotal,
        unreadableTotal: opts.unreadableTotal === undefined ? 0 : opts.unreadableTotal,
        requests,
      },
    },
  }, status)
}

function isTasksGql(url: string): boolean {
  return graphqlOperation(url) === 'TaskSourcesExecutionQuery'
}

function gqlTask(opts: {
  id: string
  title: string
  status?: 'todo' | 'claimed' | 'in_progress' | 'awaiting_verification' | 'done' | 'cancelled'
  assignee?: string | null
  priority?: number
  goalId?: string | null
  description?: string
  createdAt?: string
  lastTransitionAt?: string
  verificationId?: string
  cancelledBy?: string
  cancelReason?: string | null
  unansweredRejection?: { committedAt: string; delivery: 'AWAITING_DELIVERY' | 'DELIVERED' } | null
  flawRejections?: readonly Record<string, unknown>[]
  handoff?: Record<string, unknown> | null
}) {
  const status = opts.status ?? 'todo'
  const lifecycle = (() => {
    switch (status) {
      case 'todo': return { __typename: 'TaskTodo', todo: true }
      case 'claimed': return { __typename: 'TaskClaimed', assigneeName: opts.assignee ?? 'keeper' }
      case 'in_progress': return { __typename: 'TaskInProgress', assigneeName: opts.assignee ?? 'keeper' }
      case 'awaiting_verification':
        return {
          __typename: 'TaskAwaitingVerification',
          assigneeName: opts.assignee ?? 'keeper',
          verificationId: opts.verificationId ?? `vr-${opts.id}`,
        }
      case 'done': return { __typename: 'TaskDone', assigneeName: opts.assignee ?? 'keeper' }
      case 'cancelled':
        return {
          __typename: 'TaskCancelled',
          cancelledBy: opts.cancelledBy ?? 'admin',
          reason: opts.cancelReason ?? null,
        }
    }
  })()
  return {
    id: btoa(`Task:${opts.id}`),
    taskId: opts.id,
    title: opts.title,
    description: opts.description ?? '',
    priority: opts.priority ?? 2,
    createdAt: opts.createdAt ?? '',
    lastTransitionAt: opts.lastTransitionAt ?? '',
    goalId: opts.goalId ?? null,
    lifecycle,
    contract: null,
    unansweredRejection: opts.unansweredRejection ?? null,
    flawRejections: opts.flawRejections ?? [],
    handoff: opts.handoff ?? null,
  }
}

function gqlTasks(
  currentTasks: readonly unknown[] = [],
  backlog?: {
    todo?: number
    claimed?: number
    inProgress?: number
    awaitingVerification?: number
    done?: number
    cancelled?: number
  },
): Response {
  return jsonResponse({
    data: {
      tasks: {
        __typename: 'TasksSnapshot',
        currentTasks,
        backlog: {
          todo: backlog?.todo ?? 0,
          claimed: backlog?.claimed ?? 0,
          inProgress: backlog?.inProgress ?? 0,
          awaitingVerification: backlog?.awaitingVerification ?? 0,
          done: backlog?.done ?? 0,
          cancelled: backlog?.cancelled ?? 0,
        },
      },
    },
  })
}

function gqlTasksUnavailable(detail: string): Response {
  return jsonResponse({
    data: {
      tasks: {
        __typename: 'TasksBacklogUnavailable',
        detail,
      },
    },
  })
}
async function flushUi(rounds = 6): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await new Promise((r) => setTimeout(r, 0))
  }
}

// Load the tab modules with this spec. The setup hook must not measure
// cold source transforms or initiate authenticated reads while warming code.
await Promise.all(Object.values(workTabs).map(tab => tab.preload()))

describe('workspaces/work', () => {
  let container: HTMLDivElement
  const origFetch = globalThis.fetch

  beforeEach(() => {
    // These tests reuse both the session number and the request IDs.
    // Start with no open request, pending decision or recorded answer.
    resetShellStateForTests()
    resetAuthStateForTests()
    // An answer put down for a question lasts as long as the session does.
    bumpSessionEpoch()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resourceCache.clearAll()
    // The Goals tab reads the Relay store, so no test starts on another's.
    resetRelayEnvironmentForTest()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
      width: 600,
      height: 480,
      top: 0,
      left: 0,
      bottom: 480,
      right: 600,
      x: 0,
      y: 0,
      toJSON() {
        return {}
      },
    } as DOMRect)
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    // A test that failed between its fake and real timers must not leave the next one on a stopped clock.
    vi.useRealTimers()
    // renderInShell(null) still mounts a subscriber to the session we reset below.
    cleanup()
    globalThis.fetch = origFetch
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
    resourceCache.clearAll()
    resetPortraitCacheForTests()
    resetAuthStateForTests()
    resetObserverStateForTests()
  })

  /** The button a list shows once its read failed or stays out. The text changes while a read is out; the attribute does not. */
  function rereadButton(): HTMLButtonElement | null {
    return container.querySelector<HTMLButtonElement>('button.refresh-btn[data-label="다시 읽기"]')
  }

  function pressReread() {
    const again = rereadButton()
    if (again === null) throw new Error('no list offers its read again')
    again.click()
  }

  /** The stream came back and may have missed a change: every list on screen reads again. */
  async function rereadScreen() {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    rereadMountedViews()
    await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS)
    vi.useRealTimers()
    await flushUi()
  }

  function renderWorkTab(subroute: 'tasks' | 'schedules', query = '') {
    navigate('/work/' + subroute + query)
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute=${subroute} onNavigate=${navigate} onInspect=${vi.fn()} />`, { container })
  }

  async function openWorkTab(subroute: 'tasks' | 'schedules', query = '') {
    renderWorkTab(subroute, query)
    await flushUi(4)
  }

  async function pickTasksFilter(id: string) {
    const select = container.querySelector<HTMLSelectElement>('[data-testid="tasks-status-filter"]')!
    select.value = id
    select.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(3)
  }

  it('reads the matching MCP response across SSE data lines and ignores notifications', async () => {
    globalThis.fetch = vi.fn(async (_url, init) => {
      const { id } = JSON.parse(String(init?.body))
      const payload = JSON.stringify({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: 'done' }] } }, null, 2)
      const response = payload.split('\n').map(line => `data: ${line}\r`).join('')
      return new Response(`${response}\rdata: {"jsonrpc":"2.0","method":"notifications/progress"}\r\r`, {
        headers: { 'Content-Type': 'text/event-stream' },
      })
    })
    const reply = await callMcpToolViaCore('masc_status', {})
    expect(reply).toEqual({ ok: true, value: { rawText: 'done', parsed: 'done' } })
  })

  it('selects the valid reply among malformed frames and same-ID server requests', async () => {
    globalThis.fetch = vi.fn(async (_url, init) => {
      const { id } = JSON.parse(String(init?.body))
      const response = { jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: 'confirmed' }] } }
      const frames = [
        '',
        'bad JSON',
        JSON.stringify({ jsonrpc: '2.0', id, method: 'ping' }),
        JSON.stringify({ ...response, id: 'another-request' }),
        `{"id":"ambiguous",${JSON.stringify(response).slice(1)}`,
        JSON.stringify(response),
      ]
      return new Response(frames.map(data => `data: ${data}\n\n`).join(''), { headers: { 'Content-Type': 'text/event-stream' } })
    })
    expect(await callMcpToolViaCore('masc_status', {})).toMatchObject({ ok: true, value: { rawText: 'confirmed' } })
  })

  it.each(['application/json', 'text/event-stream'])('rejects repeated response id fields in %s', async media => {
    globalThis.fetch = vi.fn(async (_url, init) => {
      const { id } = JSON.parse(String(init?.body))
      const payload = `{"jsonrpc":"2.0","id":"another-request","id":${JSON.stringify(id)},"result":{"content":[]}}`
      return new Response(media === 'application/json' ? payload : `data: ${payload}\n\n`, { headers: { 'Content-Type': media } })
    })
    expect(await callMcpToolViaCore('masc_status', {})).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it.each([
    ['text/plain', 'sse'],
    ['application/json', 'sse'],
    ['text/event-stream', 'duplicate'],
    ['application/json', 'result-and-error'],
    ['text/event-stream', 'result-and-error'],
  ])('rejects MCP media %s with %s reply', async (media, shape) => {
    globalThis.fetch = vi.fn(async (_url, init) => {
      const { id } = JSON.parse(String(init?.body))
      const reply = { jsonrpc: '2.0', id, result: { content: [] },
        ...(shape === 'result-and-error' ? { error: { code: -32603, message: 'failed' } } : {}) }
      const frame = `data: ${JSON.stringify(reply)}\n\n`
      const body = shape === 'duplicate' ? frame + frame
        : media === 'application/json' && shape === 'result-and-error' ? JSON.stringify(reply) : frame
      return new Response(body, { headers: { 'Content-Type': media } })
    })
    expect(await callMcpToolViaCore('masc_status', {})).toMatchObject({ ok: false, error: { kind: 'decode' } })
  })

  it('strict Goal phase decoder rejects legacy status field and requires resume_phase for Paused/Blocked', () => {
    const legacy = decodeGoalPhaseStrict({ phase: 'Executing', status: 'active' })
    expect(legacy.ok).toBe(false)

    expect(decodeGoalPhaseStrict({ phase: 'Executing' })).toEqual({ ok: true, value: { phase: 'Executing', resumePhase: null } })
    expect(decodeGoalPhaseStrict({ phase: 'Verifying' })).toEqual({ ok: true, value: { phase: 'Verifying', resumePhase: null } })
    expect(decodeGoalPhaseStrict({ phase: 'Awaiting_confirmation' })).toEqual({ ok: true, value: { phase: 'Awaiting_confirmation', resumePhase: null } })
    expect(decodeGoalPhaseStrict({ phase: 'Completed' })).toEqual({ ok: true, value: { phase: 'Completed', resumePhase: null } })
    expect(decodeGoalPhaseStrict({ phase: 'Dropped' })).toEqual({ ok: true, value: { phase: 'Dropped', resumePhase: null } })
    expect(decodeGoalPhaseStrict({ phase: 'Paused', resume_phase: 'Executing' })).toEqual({
      ok: true,
      value: { phase: 'Paused', resumePhase: 'Executing' },
    })
    expect(decodeGoalPhaseStrict({ phase: 'Blocked', resume_phase: 'Verifying' })).toEqual({
      ok: true,
      value: { phase: 'Blocked', resumePhase: 'Verifying' },
    })

    expect(decodeGoalPhaseStrict({ phase: 'Paused' }).ok).toBe(false)
    expect(decodeGoalPhaseStrict({ phase: 'Blocked' }).ok).toBe(false)
  })

  it('Goal creation validation enforces measure and non-empty procedure per constitution.xml', () => {
    const missingProc = validateGoalInput({
      title: 'Ship renewal',
      measureKind: 'done_when',
      condition: 'All tests pass',
      noun: '',
      total: '1',
      unit: '',
      direction: 'at_least',
      target: '1',
      procedure: '   ',
      priority: 1,
    })
    expect(missingProc.ok).toBe(false)

    const valid = validateGoalInput({
      title: 'Keep DOM under 1200',
      measureKind: 'quantity',
      condition: '',
      noun: '',
      total: '1',
      unit: 'nodes',
      direction: 'at_most',
      target: '1200',
      procedure: 'Run playwright DOM node audit across all routes',
      priority: 1,
    })
    expect(valid.ok).toBe(true)
    if (valid.ok) {
      expect(valid.value.measure).toEqual({
        kind: 'quantity',
        unit: 'nodes',
        direction: 'at_most',
        target: 1200,
      })
    }
  })

  it('Tasks filter counts reconcile Active = Claimed + InProgress and enforce goalless set_task_goal rule', () => {
    const tasks: TaskItem[] = [
      { id: 't1', title: 'Claimed task', description: null, priority: 1, status: 'Claimed', assignee: 'k1', goalId: null, verificationId: null, createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
      { id: 't2', title: 'InProgress task', description: null, priority: 1, status: 'InProgress', assignee: 'k2', goalId: 'g1', verificationId: null, createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
      { id: 't3', title: 'Awaiting task', description: null, priority: 2, status: 'AwaitingVerification', assignee: 'k1', goalId: 'g1', verificationId: 'v1', createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
      { id: 't4', title: 'Todo unlinked', description: null, priority: 2, status: 'Todo', assignee: null, goalId: null, verificationId: null, createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
      { id: 't5', title: 'Done task', description: null, priority: 3, status: 'Done', assignee: 'k1', goalId: null, verificationId: null, createdAt: null, updatedAt: null, cancelledBy: null, cancelReason: null, criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
      { id: 't6', title: 'Cancelled task', description: null, priority: 3, status: 'Cancelled', assignee: null, goalId: null, verificationId: null, createdAt: null, updatedAt: null, cancelledBy: 'k1', cancelReason: 'No longer needed', criteria: null, unansweredRejection: null, flawRejections: { kind: 'read', rows: [] }, handoff: { kind: 'absent' } },
    ]

    const counts = computeTaskFilterCounts(tasks)
    expect(counts.all).toBe(6)
    expect(counts.active).toBe(2)
    expect(counts.awaiting_verify).toBe(1)
    expect(counts.todo).toBe(1)
    expect(counts.unlinked).toBe(2)
    expect(counts.done).toBe(1)
    expect(counts.cancelled).toBe(1)
    expect(filterTasksByChip(tasks, 'done').map((task) => task.id)).toEqual(['t5'])
    expect(filterTasksByChip(tasks, 'cancelled').map((task) => task.id)).toEqual(['t6'])

    expect(checkTaskGoalLinkable(tasks[0]!).ok).toBe(true)
    expect(checkTaskGoalLinkable(tasks[1]!)).toEqual({ ok: false, error: 'Already_assigned' })
    expect(checkTaskGoalLinkable(tasks[4]!)).toEqual({ ok: false, error: 'Task_finished' })
  })

  it('edits the selected Goal through MCP and reads its stored deadline back', async () => {
    const item = gqlGoal({ id: 'selected', title: 'Check dispatch', priority: 4 })
    const writes: unknown[] = []
    let dueDate: string | null = null
    const workspace = { base_path: '/ws', masc_root: '/ws/.masc' }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (isWorkspacePathsRead(url, init)) return workspacePathsReply(workspace.base_path)
      if (url.startsWith('/graphql')) {
        return gqlGoals([gqlGoal({ id: 'first', title: 'Other' }), { ...item, dueDate }])
      }
      if (url === '/mcp') {
        const rpc: unknown = JSON.parse(String(init?.body))
        if (!isRecord(rpc) || !isRecord(rpc.params) || !isRecord(rpc.params.arguments)) {
          throw new Error('expected an MCP tool request')
        }
        writes.push(rpc.params)
        const args = rpc.params.arguments
        if (typeof args.due_date === 'string') dueDate = args.due_date
        const result = goalToolResult('masc_goal_upsert', {
          status: 'ok', goal_id: args.id, action: 'updated',
          goal: {
            id: args.id, title: item.title, due_date: dueDate, priority: item.priority,
            criterion_revision: item.criterionRevision, procedure: item.procedure,
            measure: { kind: 'done_when', condition: item.measure.condition },
          },
          event_recordings: [{ event_type: 'goal_updated', event_id: 'event', status: 'recorded' }],
        })
        return jsonResponse({ jsonrpc: '2.0', id: rpc.id, result })
      }
      return jsonResponse({}, 404)
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="selected"
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const view = within(container)
    fireEvent.click(view.getByRole('button', { name: '목표 수정' }))
    const editor = within(view.getByRole('dialog'))
    fireEvent.input(editor.getByLabelText(/마감일/), { target: { value: '2028-02-29' } })
    fireEvent.click(editor.getByRole('button', { name: '목표 저장' }))
    await flushUi()
    expect(writes).toEqual([expect.objectContaining({
      name: 'masc_goal_upsert',
      arguments: {
        id: 'selected', expected_workspace: workspace, due_date: '2028-02-29',
        expected_goal: { criterion_revision: item.criterionRevision, priority: 4, phase: 'executing', due_date: null },
      },
    })])
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.getByText(/2028-02-29/)).toBeTruthy()
  })

  it('scopes verification to linked Tasks and separates adding proof from opening the Task', async () => {
    const onNavigate = vi.fn()
    const onInspect = vi.fn()
    const taskId = 'task-42'
    const requestId = 'vr-goal-task'

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isPublishedArtifactsRead(url, init)) return gqlPublishedArtifacts()
      if (isGoalsVerificationRead(url, init)) {
        return gqlVerificationRequests({
          requests: [
            gqlVerificationRequest({
              requestId,
              taskId,
              completionContract: ['Reopen the saved report'],
              requiredArtifacts: ['report.pdf'],
              submittedEvidence: [],
              submittedEvidenceError: 'Submitted snapshot is unreadable',
              evidenceProjectionError: 'Submitted snapshot is unreadable',
            }),
            gqlVerificationRequest({
              requestId: 'vr-unrelated-999',
              taskId: 'other-task-999',
              taskTitle: 'Unrelated Goal Task',
              createdAt: '2026-11-24T05:00:00Z',
            }),
          ],
        })
      }
      if (url.startsWith('/graphql')) {
        return gqlGoals([
          gqlGoal({
            id: 'goal-1',
            title: 'Finish Layer 6 Work & Knowledge',
            priority: 1,
            condition: 'All Work & Knowledge tests pass',
            procedure: 'Run pnpm --dir dashboard test',
            criterionRevision: 'crev-7',
            criterionReview: { __typename: 'GoalCriterionReviewViable', reason: 'Testable and concrete' },
            linkedTasks: [
              {
                taskId,
                title: 'Build Goals tab',
                priority: 1,
                lifecycle: { __typename: 'TaskInProgress', assigneeName: 'ws-work' },
              },
            ],
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${onNavigate} onInspect=${onInspect} />`,
      { container },
    )
    const view = within(container)
    const submissions = await view.findByRole('region', { name: '연결 Task 검증 판정' })
    await within(submissions).findByRole('textbox', { name: `검증 ${requestId} 반려 사유` })
    expect(container.textContent).toContain('Finish Layer 6 Work & Knowledge')
    expect(container.querySelector('.wk-subbar')).toBeNull()
    expect(container.querySelector('.wk-goal-row')).not.toBeNull()
    expect(container.querySelector('.wk-goal-measure')).not.toBeNull()
    // Unrelated verification MUST NOT appear under goal-1
    expect(container.textContent).not.toContain('Unrelated Goal Task')
    expect(container.textContent).not.toContain('vr-unrelated-999')
    expect(submissions.textContent).toContain('Reopen the saved report')
    expect(submissions.textContent).toContain('report.pdf')
    expect(submissions.textContent).toContain('Submitted snapshot is unreadable')
    expect(submissions.textContent).not.toContain('제출된 근거 없음')

    // This Task is offered twice. Adding it to the proof must not follow the link.
    const transition = within(view.getByRole('region', { name: '목표 단계 전환' }))
    fireEvent.click(transition.getByText(/검증 근거 선택/))
    const add = within(transition.getByRole('group', { name: '연결된 할 일 추가' }))
    fireEvent.click(add.getByRole('button', { name: /Build Goals tab/ }))
    expect(transition.getByLabelText('할 일 ID')).toMatchObject({ value: taskId })
    expect(onNavigate).not.toHaveBeenCalled()

    const linked = within(view.getByRole('region', { name: '연결된 Task' }))
    fireEvent.click(linked.getByRole('button', { name: /Build Goals tab/ }))
    expect(onNavigate).toHaveBeenCalledTimes(1)
    expect(onNavigate).toHaveBeenCalledWith(entityPath(ROUTE.workTasks, taskId))

    // The previous workspace's Goal and proof disappear while the new source is pending.
    const oldFetch = globalThis.fetch
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input).startsWith('/graphql')) {
        return new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => reject(init.signal!.reason), { once: true })
        })
      }
      return oldFetch(input, init)
    }) as typeof fetch
    act(() => { bumpSessionEpoch() })
    await view.findByRole('status')
    expect(container.querySelector('.tla')).toBeNull()
    expect(submissions.isConnected).toBe(false)
    expect(container.textContent).not.toContain('Finish Layer 6 Work & Knowledge')
  })

  describe('Goals reads', () => {
    let reads: { goals: number; verification: number }
    // A reply, or one that is still on its way.
    let goalsReply: () => Response | Promise<Response>

    beforeEach(() => {
      reads = { goals: 0, verification: 0 }
      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      globalThis.fetch = vi.fn(async (input, init) => {
        const url = String(input)
        if (isGoalsVerificationRead(url, init)) {
          reads.verification += 1
          return gqlVerificationRequests()
        }
        if (isPublishedArtifactsRead(url, init)) {
          return gqlPublishedArtifacts()
        }
        if (url.startsWith('/graphql')) {
          reads.goals += 1
          return goalsReply()
        }
        return jsonResponse({})
      })
    })

    function openTab() {
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    }

    // What a query that selects fewer Goal fields writes for a Goal this tab
    // has not read: the store then no longer answers the tab's query.
    function addGoalWithFewerFields(id: string, title: string) {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const list = store.getRoot().getLinkedRecord('goals')
        if (list === null || list === undefined) throw new Error('the Goal list is not in the Relay store')
        const globalId = btoa(`Goal:${id}`)
        const partial = store.create(globalId, 'Goal')
        partial.setValue(globalId, 'id')
        partial.setValue(title, 'title')
        list.setLinkedRecords([...(list.getLinkedRecords('goals') ?? []), partial], 'goals')
      })
    }

    it('starts both reads on the event that opens the tab, and mounting reads nothing more', async () => {
      // What a pointer or focus on the tab's link, and the route, call.
      await preloadWorkSubroute('goals')
      await vi.waitFor(() => expect(reads).toEqual({ goals: 1, verification: 1 }))
      await vi.waitFor(() => expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'value', stale: false }))

      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(reads).toEqual({ goals: 1, verification: 1 })
    })

    it('says why the first read did not answer, and reads again when asked', async () => {
      goalsReply = () => jsonResponse({ errors: [{ message: 'Goal store offline' }] })
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('목표 목록 조회 불가 · Goal store offline')
      })
      expect(container.querySelector('.wk-goal-row')).toBeNull()

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      pressReread()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('keeps the focus on the button when a list without rows gets some', async () => {
      goalsReply = () => gqlGoals([])
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('표시할 목표가 없습니다.'))
      goalsReply = () => jsonResponse({ errors: [{ message: 'Goal store offline' }] })
      await rereadScreen()
      await vi.waitFor(() => expect(rereadButton()).not.toBeNull())

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      const again = rereadButton()
      again?.focus()
      pressReread()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(document.activeElement).toBe(again)
    })

    it('keeps the list a reread could not replace, and says the reread failed', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))

      goalsReply = () => jsonResponse({ errors: [{ message: 'Goal store offline' }] })
      await rereadScreen()
      await vi.waitFor(() => {
        expect(container.textContent).toContain('목표 목록 조회 불가 · 마지막 조회 결과 · Goal store offline')
      })
      expect(container.textContent).toContain('Read once')
    })

    it('keeps the tab, its list and what was typed while a reread follows one that failed', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      const search = container.querySelector<HTMLInputElement>('input[aria-label="목표 검색"]')
      if (search === null) throw new Error('the Goals tab has no search box')
      fireEvent.input(search, { target: { value: 'Read' } })

      goalsReply = () => jsonResponse({ errors: [{ message: 'Goal store offline' }] })
      await rereadScreen()
      await vi.waitFor(() => expect(container.textContent).toContain('마지막 조회 결과 · Goal store offline'))

      let answer!: (response: Response) => void
      const held = new Promise<Response>((resolve) => { answer = resolve })
      goalsReply = () => held
      pressReread()
      await vi.waitFor(() => expect(reads.goals).toBe(3))
      await flushUi()
      // The read is out: the tab is still up with its list and the search text.
      expect(container.querySelector<HTMLInputElement>('input[aria-label="목표 검색"]')?.value).toBe('Read')
      expect(container.querySelector('.wk-goal-row')).not.toBeNull()
      expect(container.textContent).not.toContain('화면을 불러오는 중')

      answer(gqlGoals([gqlGoal({ id: 'g', title: 'Read again' })]))
      await vi.waitFor(() => expect(container.textContent).toContain('Read again'))
      expect(container.querySelector<HTMLInputElement>('input[aria-label="목표 검색"]')?.value).toBe('Read')
    })

    it('offers the first read again when it stays out', async () => {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      const held = new Promise<Response>(() => {})
      goalsReply = () => held
      openTab()
      await vi.waitFor(() => expect(reads.goals).toBe(1))
      expect(rereadButton()).toBeNull()

      await vi.advanceTimersByTimeAsync(READ_LATE_AFTER_MS)
      await vi.waitFor(() => expect(rereadButton()).not.toBeNull())
      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      pressReread()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(reads.goals).toBe(2)
    })

    it('reads again when another answer leaves the store without the fields this tab reads', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' }), gqlGoal({ id: 'late', title: 'Came later' })])
      addGoalWithFewerFields('late', 'Came later')
      await vi.waitFor(() => expect(container.querySelectorAll('.wk-goal-row')).toHaveLength(2))
      expect(reads.goals).toBe(2)
      expect(container.textContent).toContain('Came later')
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('waits for the read a change queued behind the reread, and says nothing meanwhile', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))

      // The reread the incomplete store causes is out.
      let answerReread!: (response: Response) => void
      goalsReply = () => new Promise<Response>((resolve) => { answerReread = resolve })
      addGoalWithFewerFields('late', 'Came later')
      await vi.waitFor(() => expect(reads.goals).toBe(2))

      // A change arrives: its read waits for the reread.
      let answer!: (response: Response) => void
      goalsReply = () => new Promise<Response>((resolve) => { answer = resolve })
      resourceCache.invalidateTopics(['goals'])
      void refreshGoalList('sse')
      await flushUi()
      expect(reads.goals).toBe(2)

      // The reread answers and the change's read starts. The reread has not
      // ended while a read is out, so nothing is said meanwhile.
      answerReread(gqlGoals([gqlGoal({ id: 'g', title: 'Read once' }), gqlGoal({ id: 'late', title: 'Came later' })]))
      await vi.waitFor(() => expect(reads.goals).toBe(3))
      await flushUi()
      expect(container.querySelector('[role="alert"]')).toBeNull()

      answer(gqlGoals([gqlGoal({ id: 'g', title: 'Read once' }), gqlGoal({ id: 'late', title: 'Came later' })]))
      await vi.waitFor(() => expect(container.querySelectorAll('.wk-goal-row')).toHaveLength(2))
      expect(container.querySelector('[role="alert"]')).toBeNull()
      expect(reads.goals).toBe(3)
    })

    it('rereads without an alert once an answer that could not be read was replaced by a whole one', async () => {
      // A server that leaves out a field this tab selects: the reread ends and says so.
      const { procedure: _left_out, ...withoutProcedure } = gqlGoal({ id: 'g', title: 'Read once' })
      goalsReply = () => gqlGoals([withoutProcedure])
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('응답에서 목표 목록을 확인할 수 없습니다.')
      })

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      pressReread()
      await vi.waitFor(() => expect(container.querySelector('.wk-goal-row')).not.toBeNull())
      await vi.waitFor(() => expect(container.querySelector('[role="alert"]')).toBeNull())

      // The store is left incomplete again. This reread is a new one, and it is out.
      const readsBefore = reads.goals
      let answer!: (response: Response) => void
      goalsReply = () => new Promise<Response>((resolve) => { answer = resolve })
      addGoalWithFewerFields('late', 'Came later')
      await vi.waitFor(() => expect(reads.goals).toBe(readsBefore + 1))
      await flushUi()
      expect(container.querySelector('[role="alert"]')).toBeNull()

      answer(gqlGoals([gqlGoal({ id: 'g', title: 'Read once' }), gqlGoal({ id: 'late', title: 'Came later' })]))
      await vi.waitFor(() => expect(container.querySelectorAll('.wk-goal-row')).toHaveLength(2))
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('says the answer cannot be read when a reread leaves the store without the fields', async () => {
      // A server that leaves out a field this tab selects.
      const { procedure: _left_out, ...withoutProcedure } = gqlGoal({ id: 'g', title: 'Read once' })
      goalsReply = () => gqlGoals([withoutProcedure])
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('응답에서 목표 목록을 확인할 수 없습니다.')
      })
      // One read for the opening and one because the store did not answer the query. No more follow.
      await flushUi()
      expect(reads.goals).toBe(2)
      expect(container.textContent).not.toContain('목표 목록 불러오는 중')
    })

    it('shows the last list again when the tab is reopened after a reread that failed', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      goalsReply = () => jsonResponse({ errors: [{ message: 'Goal store offline' }] })
      await rereadScreen()
      await vi.waitFor(() => expect(container.textContent).toContain('마지막 조회 결과 · Goal store offline'))

      render(null, { container })
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('마지막 조회 결과 · Goal store offline'))
      expect(container.textContent).toContain('Read once')
    })

    it('reads again on the next opening when the server answered that the list cannot be read', async () => {
      goalsReply = () => jsonResponse({
        data: { goals: { __typename: 'ApprovalQueueUnavailable', title: 'Approval queue', operatorDetail: 'ledger locked' } },
      })
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('목표 목록 조회 불가 · Approval queue: ledger locked')
      })
      expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'failed' })
      expect(reads.goals).toBe(1)
      // The tab itself is up, as it was before the reads moved out of it.
      expect(container.querySelector('input[aria-label="목표 검색"]')).not.toBeNull()

      // Within the time a current list would be kept.
      render(null, { container })
      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(reads.goals).toBe(2)
    })

    it('says so when the answer is a member this build does not know, and keeps a list it had', async () => {
      // A newer server can answer with a member this bundle's query does not name.
      const unknownMember = () => jsonResponse({ data: { goals: { __typename: 'GoalsMovedElsewhere' } } })
      goalsReply = unknownMember
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent)
          .toContain('목표 목록 조회 불가 · 응답에서 목표 목록을 확인할 수 없습니다.')
      })
      expect(container.querySelector('input[aria-label="목표 검색"]')).not.toBeNull()

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      pressReread()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))

      goalsReply = unknownMember
      await rereadScreen()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent)
          .toContain('목표 목록 조회 불가 · 마지막 조회 결과 · 응답에서 목표 목록을 확인할 수 없습니다.')
      })
      expect(container.textContent).toContain('Read once')
    })

    it('says an answer that breaks the schema cannot be read, and stays up', async () => {
      // The schema makes `goals` non-null.
      goalsReply = () => jsonResponse({ data: { goals: null } })
      openTab()
      await vi.waitFor(() => expect(container.querySelector('[role="alert"]')?.textContent).toContain('목표 목록 조회 불가'))

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      pressReread()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('reads again on the next opening when the list holds a Goal this build cannot draw', async () => {
      // A newer server can give a Goal a measure this bundle's mapping does not know.
      goalsReply = () => gqlGoals([{ ...gqlGoal({ id: 'g', title: 'Read once' }), measure: { __typename: 'GoalFutureMeasure' } }])
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('목표 목록 조회 불가')
      })
      expect(reads.goals).toBe(1)
      render(null, { container })

      // Within the time an answer is kept: an answer that could be drawn would not be read again.
      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' })])
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      expect(reads.goals).toBe(2)
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('reads again on the next opening when a reread brought the same list that cannot be drawn', async () => {
      goalsReply = () => gqlGoals([{ ...gqlGoal({ id: 'g', title: 'Read once' }), measure: { __typename: 'GoalFutureMeasure' } }])
      openTab()
      await vi.waitFor(() => {
        expect(container.querySelector('[role="alert"]')?.textContent).toContain('목표 목록 조회 불가')
      })
      // The same answer again: Relay hands the tab the same object, and the read records it as current once more.
      pressReread()
      await vi.waitFor(() => expect(reads.goals).toBe(2))
      await vi.waitFor(() => expect(resourceCache.isFetching('work:goals:list')).toBe(false))
      await flushUi()
      render(null, { container })

      openTab()
      await vi.waitFor(() => expect(reads.goals).toBe(3))
    })

    it('waits for the read of the reopening when the store was left without this tab\'s fields', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      render(null, { container })

      goalsReply = () => gqlGoals([gqlGoal({ id: 'g', title: 'Read once' }), gqlGoal({ id: 'late', title: 'Came later' })])
      addGoalWithFewerFields('late', 'Came later')
      // Past the time an answer is kept, so reopening reads.
      const closed = Date.now()
      vi.spyOn(Date, 'now').mockReturnValue(closed + 60_000)
      openTab()
      await vi.waitFor(() => expect(container.querySelectorAll('.wk-goal-row')).toHaveLength(2))
      // The read of the reopening answered the store. The tab made no read of its own.
      expect(reads.goals).toBe(2)
      expect(container.querySelector('[role="alert"]')).toBeNull()
    })

    it('reads nothing when a pointer crosses the link of the open tab', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))
      const opened = Date.now()
      // Past the time an answer is taken as current.
      vi.spyOn(Date, 'now').mockReturnValue(opened + 60_000)
      await preloadWorkSubroute('goals')
      await flushUi()
      expect(reads).toEqual({ goals: 1, verification: 1 })
      expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'value', stale: false })
    })

    it('starts no read for a session that may not read the member workspace', async () => {
      authSession.value = { kind: 'probing' }
      await preloadWorkSubroute('goals')
      openTab()
      await flushUi()
      expect(reads).toEqual({ goals: 0, verification: 0 })
      expect(container.textContent).toContain('화면을 불러오는 중')
    })

    it('judges the session when the link is reached, not when the read module has arrived', async () => {
      // A page load reaches this while the session is still being probed.
      authSession.value = { kind: 'probing' }
      const preloaded = preloadWorkSubroute('goals')
      // The session is known before the module's import has resolved.
      authSession.value = makeSignedInSession({ role: 'worker' })
      await preloaded
      await flushUi()
      expect(reads).toEqual({ goals: 0, verification: 0 })
    })

    it('reads nothing for a session that changed while the read module was on its way', async () => {
      const preloaded = preloadWorkSubroute('goals')
      bumpSessionEpoch()
      await preloaded
      await flushUi()
      expect(reads).toEqual({ goals: 0, verification: 0 })
    })

    it('shows a Goal as the Relay store holds it, without a read of its own', async () => {
      openTab()
      await vi.waitFor(() => expect(container.textContent).toContain('Read once'))

      // Another query's answer for the same Goal id is written to the same record.
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const goal = store.get(btoa('Goal:g'))
        if (goal === null || goal === undefined) throw new Error('the Goal is not in the Relay store')
        goal.setValue('Renamed by another answer', 'title')
      })
      await vi.waitFor(() => expect(container.textContent).toContain('Renamed by another answer'))
      expect(reads.goals).toBe(1)
    })
  })

  describe('Goals observer changes', () => {
    let reads: { goals: number; verification: number }
    let releaseMount: () => void
    let nextGoalReply: Promise<void> | undefined
    let releaseUpdate: (() => void) | undefined
    let verificationStatus: number
    let events: ReadableStreamDefaultController<Uint8Array>
    let stream: ReadableStream<Uint8Array>
    let observer: Promise<void> | undefined

    beforeEach(() => {
      authSession.value = makeSignedInSession({ role: 'worker' })
      reads = { goals: 0, verification: 0 }
      nextGoalReply = undefined
      releaseUpdate = undefined
      verificationStatus = 200
      observer = undefined
      stream = new ReadableStream({ start: controller => { events = controller } })
      const firstReads = new Promise<void>(resolve => { releaseMount = resolve })
      globalThis.fetch = vi.fn(async (input, init) => {
        const url = String(input)
        if (isGoalsVerificationRead(url, init)) {
          if (++reads.verification === 1) await firstReads
          return gqlVerificationRequests({}, verificationStatus)
        }
        if (isPublishedArtifactsRead(url, init)) {
          return gqlPublishedArtifacts()
        }
        if (url.startsWith('/graphql')) {
          const revision = ++reads.goals
          if (revision === 1) await firstReads
          else if (nextGoalReply) {
            const reply = nextGoalReply
            nextGoalReply = undefined
            await reply
          }
          return gqlGoals([
            gqlGoal({
              id: 'g',
              title: `Goal revision ${revision}`,
              phase: 'EXECUTING',
              priority: 1,
              condition: 'Updated',
              procedure: 'Read the revision',
            }),
          ])
        }
        return jsonResponse({}, 404)
      })
    })

    afterEach(async () => {
      releaseMount()
      releaseUpdate?.()
      stopObserverStream()
      await observer
      vi.useRealTimers()
    })

    async function connect() {
      let markConnected!: () => void
      const connected = new Promise<void>(resolve => { markConnected = resolve })
      const off = observerConnected.subscribe(live => { if (live) markConnected() })
      observer = startObserverStream({ autoReconnect: false,
        fetchImpl: async () => new Response(stream, { headers: observerHeaders }) })
      await connected
      off()
    }

    // `Query.planning` follows the goals dataset alone. Every notice that names the verification list
    // names the Goals too: the requests name their Tasks, which the Goals link.
    const goalsNotice = { type: 'workspace_dataset_changed', dataset: 'goals' }
    const verificationNotice = { type: 'workspace_dataset_changed', dataset: 'verification_requests' }

    async function flushMicrotasks(rounds = 8) {
      await act(async () => {
        for (let i = 0; i < rounds; i++) await Promise.resolve()
      })
    }

    async function notify(...notices: object[]) {
      await act(async () => {
        const delivered = new Promise<void>(resolve => {
          const off = subscribeObserverFrames(() => { off(); resolve() })
        })
        events.enqueue(new TextEncoder().encode(notices.map(notice => `data: ${JSON.stringify(notice)}\n\n`).join('')))
        await delivered
        for (let i = 0; i < 4; i++) await Promise.resolve()
      })
    }

    function mount() {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      expect(reads).toEqual({ goals: 1, verification: 1 })
    }

    async function openGoals() {
      await connect()
      mount()
      releaseMount()
      await flushMicrotasks()
      await vi.waitFor(() => expect(container.textContent).toContain('Goal revision 1'))
      await vi.waitFor(() => expect(resourceCache.peek('work:goals:verification')).toMatchObject({ kind: 'value' }))
    }

    it.each(['fresh connection', 'verification change', 'leave before refresh'] as const)(
      'observes changes during the first read: %s', async (visit) => {
        if (visit !== 'fresh connection') await connect()
        mount()
        if (visit === 'fresh connection') await act(async () => { await connect() })
        else await notify(verificationNotice)
        if (visit === 'leave before refresh') {
          render(null, { container })
          await notify(verificationNotice)
          await act(async () => {
            releaseMount()
            stopObserverStream()
            await observer
            await vi.runOnlyPendingTimersAsync()
          })
          expect(reads).toEqual({ goals: 1, verification: 1 })
        } else {
          releaseMount()
          await flushMicrotasks()
          await act(async () => {
            await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS)
          })
          await flushMicrotasks()
          await vi.waitFor(() => expect(container.textContent).toContain('Goal revision 2'))
          expect(reads).toEqual({ goals: 2, verification: 2 })
          expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'value', stale: false })
        }
      },
    )

    it('refreshes each visible list on its first change and coalesces repeated changes', async () => {
      await openGoals()
      await notify(goalsNotice)
      expect(reads).toEqual({ goals: 2, verification: 1 })
      // The verification list reads at its first change; the Goals' second change waits.
      await notify(verificationNotice)
      expect(reads).toEqual({ goals: 2, verification: 2 })
      await notify(goalsNotice)
      await notify(goalsNotice)
      expect(reads).toEqual({ goals: 2, verification: 2 })
      await act(async () => {
        await vi.runOnlyPendingTimersAsync()
      })
      await flushMicrotasks()
      await vi.waitFor(() => expect(container.textContent).toContain('Goal revision 3'))
      expect(reads).toEqual({ goals: 3, verification: 2 })
    })

    it('makes one verification read for duplicate frames when the response is absent', async () => {
      await openGoals()
      verificationStatus = 404
      await notify(verificationNotice, verificationNotice)
      await flushMicrotasks()
      await vi.waitFor(() => expect(resourceCache.peek('work:goals:verification')).toMatchObject({ kind: 'absent' }))
      await act(async () => {
        await vi.runOnlyPendingTimersAsync()
      })
      expect(reads).toEqual({ goals: 2, verification: 2 })
    })

    it('shows a slow Goal read while the next change is waiting to refresh it', async () => {
      await openGoals()
      nextGoalReply = new Promise<void>(resolve => { releaseUpdate = resolve })
      await notify(goalsNotice)
      await act(async () => { await vi.advanceTimersByTimeAsync(400) })
      await notify(goalsNotice)
      await act(async () => { await vi.advanceTimersByTimeAsync(200) })
      expect(reads.goals).toBe(2)
      releaseUpdate!()
      await flushMicrotasks()
      await vi.waitFor(() => expect(container.textContent).toContain('Goal revision 2'))
      expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'value', stale: true })
      await act(async () => {
        await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS)
      })
      await flushMicrotasks()
      await vi.waitFor(() => {
        expect(container.textContent).toContain('Goal revision 3')
        expect(resourceCache.peek('work:goals:list')).toMatchObject({ kind: 'value', stale: false })
      })
    })
  })

  it('Goals shows independent verification progress without treating a failed or partial queue as empty', async () => {
    const goal = gqlGoal({
      id: 'goal-visible',
      title: 'Independent goal',
      phase: 'EXECUTING',
      priority: 1,
      condition: 'Independent response',
      procedure: 'Return the goal first',
      linkedTasks: [
        { taskId: 'task-linked', title: 'Linked task', priority: 2, lifecycle: { __typename: 'TaskTodo' } },
      ],
    })
    const request = gqlVerificationRequest({
      requestId: 'verification-live',
      taskId: 'task-linked',
      taskTitle: 'Linked task',
      review: { state: 'RUNNING', detail: null, actor: null },
    })
    let resolveVerification!: (response: Response) => void
    let verification = new Promise<Response>((resolve) => { resolveVerification = resolve })
    let goalReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return (await verification).clone()
      if (isPublishedArtifactsRead(url, init)) return gqlPublishedArtifacts()
      if (url.startsWith('/graphql')) {
        goalReads += 1
        return gqlGoals([goal])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const panel = container.querySelector('[aria-label="연결 Task 검증 판정"]')!
    const readAgain = async (response: Response) => {
      verification = Promise.resolve(response)
      await rereadScreen()
    }
    const empty = '이 목표에 연결된 Task의 대기 중인 검증 제출이 없습니다.'
    expect(container.querySelector('[aria-label="목표 목록"]')?.textContent).toContain(goal.title)
    expect(panel.querySelector('[role="status"] [data-inline-spinner]')).not.toBeNull()
    expect(panel.textContent).not.toContain(empty)

    resolveVerification(gqlVerificationRequests({ requests: [request], truncated: false }))
    await flushUi()
    expect(panel.textContent).toContain('검토 중')
    expect(panel.querySelector('button.wk-btn-ok')?.hasAttribute('disabled')).toBe(false)

    // ALL can omit the unresolved count. AWAITING without that join, or a
    // contradictory first page, cannot replace a readable request with none.
    for (const changed of [
      { awaitingUnresolvedTotal: null }, { unreadableTotal: null }, { unreadableTotal: -1 },
      { total: 2 }, { total: 0, truncated: true }, { requests: [request, request] },
    ]) {
      await readAgain(gqlVerificationRequests(changed))
      expect(panel.querySelector('[role="alert"]')).not.toBeNull()
      expect(panel.textContent).toContain(request.requestId)
      expect(panel.querySelector('button.wk-btn-ok')?.hasAttribute('disabled')).toBe(true)
      expect(panel.textContent).not.toContain(empty)
    }
    await readAgain(gqlVerificationRequests({ requests: [], backlogError: 'Primary backlog unavailable' }))
    expect(panel.querySelector('[role="alert"]')?.textContent).toContain('Primary backlog unavailable')
    expect(panel.textContent).toContain(request.requestId)
    expect(panel.querySelector('button.wk-btn-ok')?.hasAttribute('disabled')).toBe(true)
    expect(panel.querySelector('[data-inline-spinner]')).toBeNull()
    expect(panel.textContent).not.toContain(empty)

    await readAgain(jsonResponse({ error: { message: 'Verification temporarily unavailable' } }, 503))
    expect(panel.querySelector('[role="alert"]')?.textContent).toContain('검증 목록 조회 불가')
    expect(panel.textContent).not.toContain(empty)

    // The button beside the failure reads this list again, and no other.
    const goalReadsBefore = goalReads
    verification = Promise.resolve(gqlVerificationRequests({
      requests: [gqlVerificationRequest({ taskId: 'other-task' })], total: 2, truncated: true,
    }))
    panel.querySelector<HTMLButtonElement>('button.refresh-btn')!.click()
    await flushUi()
    expect(goalReads).toBe(goalReadsBefore)
    expect(panel.querySelector('button.refresh-btn')).toBeNull()
    expect(panel.textContent).toContain('읽은 범위에 이 목표의 검증 제출이 없습니다.')
    expect(panel.textContent).not.toContain(empty)

    await readAgain(gqlVerificationRequests({ requests: [], truncated: false }))
    expect(panel.textContent).toContain(empty)

    // The aggregate message cannot tell which list is unreadable, even
    // when the other list is readable and empty.
    await readAgain(gqlVerificationRequests({ requests: [{
      ...request, requiredArtifacts: [], requiredArtifactsError: 'Required file index unavailable',
      submittedEvidence: [], submittedEvidenceError: null, evidenceProjectionError: 'Required file index unavailable',
    }] }))
    expect(panel.textContent).toContain('Required file index unavailable')
    expect(panel.textContent).not.toContain('필수 산출물 없음')
    expect(panel.textContent).toContain('제출된 근거 없음')
    await readAgain(gqlVerificationRequests({ requests: [{
      ...request, requiredArtifactsError: 'Required file index unavailable', submittedEvidenceError: 'Evidence unavailable',
      evidenceProjectionError: 'Required file index unavailable; Evidence unavailable',
    }] }))
    expect(panel.textContent).toContain('Required file index unavailable')
    expect(panel.textContent).toContain('Evidence unavailable')
    expect(panel.textContent).not.toContain('제출된 근거 없음')

    // A review that stopped is named as the rest of the dashboard names it,
    // with the server's reason under it.
    await readAgain(gqlVerificationRequests({
      requests: [{ ...request, review: { state: 'NOT_REVIEWED', detail: 'no evaluator runtime', actor: 'verifier' } }],
      truncated: false,
    }))
    expect(panel.textContent).toContain('판정을 받지 못함')
    expect(panel.textContent).not.toContain('not_reviewed')
    expect(panel.textContent).toContain('no evaluator runtime')
  })

  it('Goals keeps a missing selection empty and aborts an action whose read changes during precondition lookup', async () => {
    const goal = (id: string) =>
      gqlGoal({
        id,
        title: id,
        phase: 'EXECUTING',
        priority: 1,
        condition: 'Refresh Goal safely',
        procedure: 'Invalidate the read before the transition',
      })
    let tree = [goal('goal-selected'), goal('goal-other')]
    let finishPaths!: (response: Response) => void
    const paths = new Promise<Response>((resolve) => { finishPaths = resolve })
    const writes: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (isWorkspacePathsRead(url, init)) return (await paths).clone()
      if (url.startsWith('/graphql')) return gqlGoals(tree)
      if (init?.method === 'POST') writes.push(url)
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-selected" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const transition = container.querySelector('[aria-label="목표 단계 전환"]')!
    const pause = [...transition.querySelectorAll('button')].find((button) => button.textContent?.trim() === '일시정지')!
    pause.click()
    resourceCache.invalidateTopic('goals')
    finishPaths(workspacePathsReply('/ws/masc'))
    await flushUi()
    expect(writes).toEqual([])
    expect(container.textContent).toContain('목표 정보가 변경되었습니다.')

    tree = [goal('goal-other')]
    await rereadScreen()
    expect(container.querySelector('[aria-label="목표 단계 전환"]')).toBeNull()
    expect(container.querySelector('[aria-label="목표 목록"]')?.textContent).toContain('goal-other')
  })

  it('Goals tab allows Worker reads & member mutations without the confirm button, and denies Player all fetches', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const fetchedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) {
        return gqlGoals([
          gqlGoal({
            id: 'goal-ma',
            title: 'Unified RBAC Goal',
            phase: 'AWAITING_CONFIRMATION',
            priority: 1,
            condition: 'Zero 404s',
            procedure: 'Check network requests',
          }),
        ])
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    expect(fetchedUrls.some((u) => isGoalsVerificationRead(u))).toBe(true)
    expect(container.querySelector('[aria-label="목표 단계 전환"]')).not.toBeNull()
    expect(container.textContent).toContain('+ 새 목표')
    expect(container.textContent).toContain('Unified RBAC Goal')
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.includes('최종 완료 확정'))).toBe(false)

    // Player cannot write or fetch
    fetchedUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('이 계정은 목표 목록을 읽을 수 없습니다.')
    expect(container.querySelector('[aria-label="목표 단계 전환"]')).toBeNull()
    expect(container.textContent).not.toContain('+ 새 목표')
    expect(fetchedUrls).toEqual([])
  })

  it.each(['admin', 'worker'] as const)(
    'opens Goals and Tasks for a shared %s without calling unavailable routes',
    async (role) => {
      authSession.value = makeSignedInSession({ role, contentAccess: 'shared_read_only' })
      const calls: { url: string; method: string }[] = []
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        calls.push({ url, method: init?.method ?? 'GET' })
        if (isScheduledAutomationPageRead(url)) {
          return jsonResponse({ data: gqlScheduledAutomationPageData([]) })
        }
        if (url.startsWith('/graphql')) {
          const asked = graphqlOperation(url, init)
          if (asked === 'GoalsTabGoalsQuery') {
            return gqlGoals([
              gqlGoal({
                id: 'goal-relayed',
                title: 'Observed Goal',
                phase: 'AWAITING_CONFIRMATION',
                priority: 1,
                condition: 'Complete the sample',
                procedure: 'Read the sample',
              }),
            ])
          }
          if (asked === 'TaskSourcesExecutionQuery') {
            return gqlTasks([gqlTask({ id: 'task-observed', title: 'Observed Task', status: 'todo' })])
          }
          return gqlPlanning()
        }
        return jsonResponse({ error: 'unsupported_route' }, 404)
      }) as typeof fetch

      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-relayed" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(container.textContent).toContain('Observed Goal')
      expect(container.textContent).not.toContain('+ 새 목표')
      const verdicts = container.querySelector('[aria-label="연결 Task 검증 판정"]')
      expect(verdicts?.textContent).toContain('이 서버는 검증 대기열을 제공하지 않습니다.')
      expect(verdicts?.querySelector('button')).toBeNull()
      expect(container.querySelector('[aria-label="목표 단계 전환"]')).toBeNull()
      expect(container.textContent).not.toContain('최종 완료 확정')

      render(null, { container })
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-observed" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(container.textContent).toContain('Observed Task')
      expect(container.querySelector('details[aria-label="작업 계획"]')).toBeNull()
      expect(container.textContent).not.toContain('+ 새 Task')
      expect(container.querySelector('[aria-label="Task 작업 제어"]')).not.toBeNull()
      const buttonNames = Array.from(container.querySelectorAll('button'), (button) => button.textContent?.trim())
      expect(buttonNames).not.toContain('Claim (담당 잡기)')
      expect(buttonNames).not.toContain('Cancel Task')
      expect(buttonNames).not.toContain('Delete Task')
      expect(buttonNames).not.toContain('Goal 연결')
      expect(calls.some(({ url }) =>
        isGoalsVerificationRead(url)
        || isTaskVerificationsRead(url)
        || url.startsWith('/api/v1/verification/requests'),
      )).toBe(false)
      // The goals GraphQL query exceeds the GET URL limit and arrives as a
      // read-only POST; every other call must stay GET.
      expect(calls.every(({ url, method }) => method === 'GET' || url.startsWith('/graphql'))).toBe(true)
    },
  )

  it('Tasks and Schedules publish each read independently and report unobserved counts', async () => {
    let finishPlanning!: (response: Response) => void
    const pendingPlanning = new Promise<Response>((resolve) => {
      finishPlanning = resolve
    })
    let planning = pendingPlanning
    let execution = gqlTasks([
      gqlTask({ id: 'task-observed', title: 'Observed execution task', status: 'in_progress' }),
    ])
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) return execution.clone()
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({
          data: gqlScheduledAutomationPageData([
            gqlScheduleRequestFromRest({ schedule_id: 'sched-ready', payload_summary: 'Observed schedule' }),
          ]),
        })
      }
      if (isScheduledAutomationDetailRead(url)) {
        return jsonResponse({
          data: gqlScheduledAutomationDetailData(
            gqlScheduleRequestFromRest({ schedule_id: 'sched-ready', payload_summary: 'Observed schedule' }),
          ),
        })
      }
      if (url.startsWith('/graphql')) return (await planning).clone()
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const filterLabel = () => container.querySelector<HTMLSelectElement>('[data-testid="tasks-status-filter"]')!.selectedOptions[0]?.textContent
    await flushUi()

    expect(container.querySelector('[role="status"] [data-inline-spinner]')).not.toBeNull()
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).toContain('Observed execution task')
    expect(filterLabel()).toContain('—')

    await openWorkTab('schedules')
    expect(container.querySelector('[aria-label="예약 자동화 목록"]')?.textContent).toContain('Observed schedule')
    await openWorkTab('tasks')
    await pickTasksFilter('all')
    finishPlanning(jsonResponse({ error: { message: 'Planning offline' } }, 503))
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('계획 목록 조회 불가')
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).toContain('Observed execution task')

    planning = Promise.resolve(gqlPlanning())
    execution = gqlTasks([])
    pressReread()
    await flushUi()
    expect(filterLabel()).toContain('(0)')
    expect(container.textContent).toContain('조건에 맞는 Task가 없습니다.')
    expect(container.textContent).not.toContain('계획 목록 조회 불가')

    execution = gqlTasksUnavailable('backlog store unreadable')
    await rereadScreen()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('실행 Task 조회 불가')
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('backlog store unreadable')
    expect(filterLabel()).toContain('—')
    expect(container.textContent).not.toContain('조건에 맞는 Task가 없습니다.')

    execution = gqlTasks([], { done: 7 })
    pressReread()
    await flushUi()
    expect(container.textContent).toContain('끝난 Task 7건 생략')
    expect(container.textContent).toContain('표시 범위에 해당하는 Task가 없습니다.')

    const active = (title: string) => gqlTasks([
      gqlTask({ id: 'task-returning', title, status: 'in_progress' }),
    ], { inProgress: 1, done: 7 })
    execution = active('')
    await rereadScreen()
    expect(container.textContent).toContain('끝난 Task 7건 생략')
    await pickTasksFilter('active')
    expect(container.querySelector('[data-testid="read-state"] [role="status"]')?.textContent).toContain('1건')
    expect(container.textContent).not.toContain('끝난 Task')
    expect(container.textContent).not.toContain('조건에 맞는 Task가 없습니다.')
    expect(filterLabel()).not.toContain('(0)')
    execution = active('Returned after a second read')
    pressReread()
    await flushUi()
    expect(container.querySelector('[aria-label="Task 목록"] button[title="task-returning"]')).not.toBeNull()
    expect(filterLabel()).toContain('(1)')
    expect(container.querySelector('[data-testid="read-state"]')?.textContent ?? '').not.toContain('1건')
  })

  it('Tasks discards the previous plan on a Task or session change', async () => {
    const requested: unknown[] = []
    let finish!: (response: Response) => void
    const slow = new Promise<Response>(resolve => { finish = resolve })
    const plan = (taskId: string, text: string) => jsonResponse({
      data: {
        taskInspection: {
          __typename: 'TaskInspectionBacklog', taskId,
          runPlan: {
            __typename: 'TaskPlanRevision', taskId, revision: '1', previousRevision: '0',
            updatedAt: '2026-12-25T02:00:00Z', plan: text,
          },
        },
      },
    })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isTasksGql(url)) return gqlTasks([
        gqlTask({ id: 'task-99', title: 'Slow task', status: 'in_progress', priority: 1 }),
        gqlTask({ id: 'task-100', title: 'Second task', status: 'claimed', priority: 2 }),
      ])
      const asked = parseGraphqlRequest(input, init)
      if (asked?.op === 'TaskPlanSectionQuery') {
        requested.push(asked.vars)
        return asked.vars.taskId === 'task-99' ? slow : plan('task-100', 'Current plan')
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    const disclosure = () => within(container).getByLabelText<HTMLDetailsElement>('작업 계획')
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    expect(requested).toEqual([])
    act(() => { disclosure().open = true })
    await flushUi()
    expect(requested).toEqual([{ taskId: 'task-99', revision: null }])
    fireEvent.click(within(container).getByRole('button', { name: /Second task/ }))
    await flushUi(4)
    expect(disclosure().open).toBe(false)
    act(() => { disclosure().open = true })
    await flushUi()
    expect(disclosure().querySelector('pre')?.textContent).toBe('Current plan')
    finish(plan('task-99', 'Late plan'))
    await flushUi()
    expect(disclosure().querySelector('pre')?.textContent).toBe('Current plan')
    act(() => { bumpSessionEpoch() })
    await flushUi(4)
    expect(container.textContent).not.toContain('Current plan')
    expect(requested).toEqual([{ taskId: 'task-99', revision: null }, { taskId: 'task-100', revision: null }])
  })

  it('Tasks tab reads a Task history once it is opened, pages through it, and starts over when asked', async () => {
    const step = (n: number) => ({ older: n, event: { type: `step-${n}` } })
    const firstPages = [
      gqlTaskHistoryPage([step(3), step(2)], { hasNextPage: true }),
      gqlTaskHistoryPage([step(4), step(3)], { hasNextPage: true }),
    ]
    const laterPages = [gqlTaskHistoryPage([step(1)])]
    const historyReads: { op: string; vars: Record<string, unknown> }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-99', title: 'Task with a history', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
          gqlTask({ id: 'task-100', title: 'Second task', status: 'claimed', assignee: 'sangsu', priority: 2, goalId: null }),
        ])
      }
      const asked = parseGraphqlRequest(input, init)
      if (asked?.op === 'TaskHistorySectionQuery') {
        historyReads.push(asked)
        return jsonResponse(gqlTaskHistoryFirstRead('task-99', firstPages.shift()!))
      }
      if (asked?.op === 'TaskHistorySectionNextPageQuery') {
        historyReads.push(asked)
        return jsonResponse(gqlTaskHistoryNextRead('task-99', laterPages.shift()!))
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    const history = () => within(taskHistoryDisclosure(container))
    const loadedCount = () => /\d+/.exec(taskHistoryDisclosure(container).querySelector('summary')!.textContent ?? '')?.[0]

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    expect(historyReads).toEqual([])
    expect(loadedCount()).toBeUndefined()

    toggleTaskHistory(container)
    await flushUi()
    expect(historyReads).toEqual([{ op: 'TaskHistorySectionQuery', vars: { taskId: 'task-99' } }])
    expect(shownTaskHistory(container)).toEqual(['step-3', 'step-2'])
    expect(loadedCount()).toBe('2')

    fireEvent.click(history().getByRole('button', { name: TASK_HISTORY_ACTION.more }))
    await flushUi()
    expect(historyReads[1]).toEqual({
      op: 'TaskHistorySectionNextPageQuery',
      vars: { count: 20, cursor: taskHistoryCursor(2), id: taskGid('task-99') },
    })
    expect(shownTaskHistory(container)).toEqual(['step-3', 'step-2', 'step-1'])
    expect(loadedCount()).toBe('3')

    expect(history().queryByRole('button', { name: TASK_HISTORY_ACTION.more })).toBeNull()

    fireEvent.click(history().getByRole('button', { name: TASK_HISTORY_ACTION.reread }))
    await flushUi()
    expect(historyReads[2]).toEqual({ op: 'TaskHistorySectionQuery', vars: { taskId: 'task-99' } })
    expect(shownTaskHistory(container)).toEqual(['step-4', 'step-3'])
    expect(history().getByRole('button', { name: TASK_HISTORY_ACTION.more })).not.toBeNull()

    // Another Task starts closed and unread.
    ;[...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((row) => row.textContent?.includes('Second task'))!.click()
    await flushUi(4)
    expect(taskHistoryDisclosure(container).open).toBe(false)
    expect(shownTaskHistory(container)).toEqual([])
    expect(historyReads).toHaveLength(3)
  })

  it('Tasks tab keeps a late history answer out of the Task picked after it', async () => {
    let answerFirstTask!: (response: Response) => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-99', title: 'Slow task', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
          gqlTask({ id: 'task-100', title: 'Second task', status: 'claimed', assignee: 'sangsu', priority: 2, goalId: null }),
        ])
      }
      const asked = parseGraphqlRequest(input, init)
      if (asked?.op === 'TaskHistorySectionQuery') {
        return asked.vars.taskId === 'task-99'
          ? new Promise<Response>((resolve) => { answerFirstTask = resolve })
          : jsonResponse(gqlTaskHistoryFirstRead('task-100', gqlTaskHistoryPage([{ older: 0, event: { type: 'step-100' } }])))
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    toggleTaskHistory(container)
    await flushUi(2)
    ;[...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((row) => row.textContent?.includes('Second task'))!.click()
    await flushUi(4)
    toggleTaskHistory(container)
    await flushUi()
    expect(shownTaskHistory(container)).toEqual(['step-100'])

    answerFirstTask(jsonResponse(gqlTaskHistoryFirstRead('task-99', gqlTaskHistoryPage([{ older: 0, event: { type: 'step-99' } }]))))
    await flushUi()
    expect(shownTaskHistory(container)).toEqual(['step-100'])
  })

  it("Tasks tab does not show a Task's verifier runs on the Task picked after it", async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-99', title: 'First task', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
          gqlTask({ id: 'task-100', title: 'Second task', status: 'claimed', assignee: 'sangsu', priority: 2, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url, init)) return gqlVerificationRequests()
      const asked = parseGraphqlRequest(input, init)
      if (asked?.op === 'TaskVerificationRunsQuery') {
        const taskId = String(asked.vars.taskId)
        return gqlTaskVerificationRun(taskId, `vr-${taskId}`, `verifier of ${taskId}`)
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    const runs = () => container.querySelector<HTMLElement>('[data-testid="task-verification-runs"]')!
    const askForRuns = async () => {
      runs().querySelector('button')!.click()
      await flushUi(4)
    }

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    await askForRuns()
    expect(runs().textContent).toContain('verifier of task-99')

    ;[...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((row) => row.textContent?.includes('Second task'))!.click()
    await flushUi(4)
    expect(runs().textContent).not.toContain('verifier of task-99')
    await askForRuns()
    expect(runs().textContent).toContain('verifier of task-100')
  })

  it('keeps the tool approvals and asks current through raw Keeper events that name neither list', async () => {
    const reads = { approvals: 0, asks: 0 }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        reads.approvals += 1
        return jsonResponse({ data: keeperToolApprovalsData([{ approvalId: 'ap-raw', keeperName: 'k1' }]) })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        reads.asks += 1
        return jsonResponse({ data: gqlKeeperAsksListData() })
      }
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    })

    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
    const observer = startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
    })
    try {
      await flushUi()
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(reads).toEqual({ approvals: 1, asks: 1 })

      // These name a Keeper, not a wait or an ask. The server sends `tool_approval_waits` or `keeper_asks`
      // when one of those lists changes, so these frames mark neither list and read neither again.
      const raw = ['keeper_waiting_inventory_changed', 'keeper_tool_approval_mode_changed', 'approval:summary_updated']
      const delivered = new Promise<void>((resolve) => {
        let left = raw.length
        const off = subscribeObserverFrames(() => { if (--left === 0) { off(); resolve() } })
      })
      events.enqueue(new TextEncoder().encode(raw.map((type) =>
        `event: ${type}\ndata: ${JSON.stringify({ type, keeper_name: 'k1', name: 'k1' })}\n\n`).join('')))
      await delivered
      await flushUi()
      expect(resourceCache.peek('work:inbox:tool-approvals')).toMatchObject({ kind: 'value', stale: false })
      expect(resourceCache.peek('work:inbox:keeper-asks')).toMatchObject({ kind: 'value', stale: false })
      expect(reads).toEqual({ approvals: 1, asks: 1 })
    } finally {
      events.close()
      await observer
    }
  })

  it('skips observer reads for a rejected Inbox source until an explicit read succeeds', async () => {
    let rejectApprovals = true
    let approvalReads = 0
    let askReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalReads += 1
        return rejectApprovals ? jsonResponse({}, 401) : jsonResponse({ data: keeperToolApprovalsData() })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        askReads += 1
        return jsonResponse({ data: gqlKeeperAsksListData() })
      }
      if (isDashboardGateRead(url)) {
        return jsonResponse({ data: gqlDashboardGateData() })
      }
      return jsonResponse({ goals: [] })
    })

    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
    const observer = startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
    })
    try {
      await flushUi()
      expect(observerConnected.value).toBe(true)
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(approvalReads).toBe(1)
      expect(askReads).toBe(1)
      expect(container.textContent).toContain('도구 승인 조회 불가')

      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      // The notices that name the two lists. A Keeper's waiting inventory names neither.
      const notices = ['tool_approval_waits', 'keeper_asks'].map((topic) => ({
        type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['keeper', 'k1'],
      }))
      const notify = async () => {
        events.enqueue(new TextEncoder().encode(notices.map((notice) => `data: ${JSON.stringify(notice)}\n\n`).join('')))
        await Promise.resolve()
        await Promise.resolve()
        await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()))
        await vi.advanceTimersByTimeAsync(450)
      }
      await notify()
      await notify()
      expect(approvalReads).toBe(1)
      expect(askReads).toBe(3)
      vi.useRealTimers()

      rejectApprovals = false
      pressReread()
      await flushUi()
      expect(approvalReads).toBe(2)
      expect(container.textContent).not.toContain('도구 승인 조회 불가')

      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      await notify()
      expect(approvalReads).toBe(3)
      expect(askReads).toBe(5)
    } finally {
      vi.useRealTimers()
      events.close()
      await observer
    }
  })

  it.each([
    {
      status: 200, receipt: { ask_id: 'ask-receipt', keeper: 'sangsu', recorded: true,
        actor: makeSignedInSession().accountId, answer_count: 1, answered_question_ids: ['reason'], open_remaining: null },
      message: '답변을 기록했습니다.', shown: null,
    },
    {
      status: 409, receipt: { ask_id: 'ask-receipt', state: 'answered', recorded: true },
      message: '이미 답변이 기록된 질문입니다.', shown: { value: 'Keep this answer', disabled: false, readOnly: true },
    },
    {
      status: 409, receipt: { ask_id: 'ask-receipt', state: 'withdrawn', recorded: false },
      message: '철회된 질문입니다.', shown: { value: 'Keep this answer', disabled: false, readOnly: true },
    },
    {
      status: 409, receipt: { error: 'untyped conflict' },
      message: '질문 상태를 다시 확인합니다.',
    },
    {
      status: 200, receipt: { ask_id: 'other-ask', recorded: true },
      message: '답변 기록 여부를 확인할 수 없습니다.',
    },
    {
      status: 500, receipt: { ask_id: 'ask-receipt', state: 'recording_unconfirmed', recorded: true },
      message: '답변 기록 여부를 확인할 수 없습니다.',
    },
    {
      status: 500, receipt: { error: 'confirmation unavailable' },
      message: '답변 기록 여부를 확인할 수 없습니다.',
    },
    {
      status: 500, receipt: { ask_id: 'ask-receipt', recorded: false, error: 'queue unavailable' },
      message: 'Ask 답변 제출 실패: queue unavailable',
    },
    {
      status: 500,
      receipt: { ask_id: 'ask-receipt', recorded: false, error: 'answer admission failed; nothing recorded: invalid queue snapshot' },
      message: 'Ask 답변 제출 실패: answer admission failed; nothing recorded: invalid queue snapshot',
    },
    {
      status: 200, receipt: '{"ask_id":',
      message: '답변 기록 여부를 확인할 수 없습니다.',
    },
    {
      status: null, receipt: null,
      message: '답변 기록 여부를 확인할 수 없습니다.',
    },
  ])('Inbox uses the Ask receipt to decide whether the question is done ($status, $message)', async ({ status, receipt, message, shown = { value: 'Keep this answer', disabled: false, readOnly: false } }) => {
    const clock = stillClock()
    let submitted = false
    let askReads = 0
    const ask = {
      ask_id: 'ask-receipt', keeper: 'sangsu', revision: 'ask-rev-1',
      asked_at: '2026-11-24T05:30:00Z', resolution: { state: 'open' },
      questions: [{
        question_id: 'reason', header: 'Provide a reason', prompt: 'Why?',
        mode: 'single', choices: [], free_text: { allowed: true, hint: null },
      }],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/keepers/ask-answer' && init?.method === 'POST') {
        expect(JSON.parse(String(init.body))).toMatchObject({ ask_id: 'ask-receipt' })
        submitted = true
        if (status === null) throw new TypeError('connection lost after sending the answer')
        if (typeof receipt === 'string') {
          return new Response(receipt, { status, headers: { 'content-type': 'application/json' } })
        }
        return jsonResponse(receipt, status)
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        askReads += 1
        // The same snapshot again: a list read before the answer still holds the question.
        return jsonResponse({ data: gqlKeeperAsksListData([gqlKeeperAskFromRest(ask)]) })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    const row = [...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((button) => button.textContent?.includes('Provide a reason'))!
    row.click()
    await flushUi()
    const input = container.querySelector<HTMLTextAreaElement>('.wk-field textarea')!
    input.value = 'Keep this answer'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    const submit = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '답변 제출')!
    const beforeSubmit = askReads
    clock.pass(500)
    submit.click()
    await flushUi()

    expect(submitted).toBe(true)
    expect(askReads).toBeGreaterThan(beforeSubmit)
    expect(container.textContent).toContain(message)
    const box = container.querySelector<HTMLTextAreaElement>('.wk-field textarea')
    expect(box && { value: box.value, disabled: box.disabled, readOnly: box.readOnly }).toEqual(shown)
  })

  it('reads the Channel Gate once on the notices of an approval audit, and not on an approval waits notice', async () => {
    const listeners = new Set<observerModule.ObserverListener>()
    const spy = vi.spyOn(observerModule, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    const notice = (topic: string, scope: unknown) => {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope }
      for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
    }
    let gateReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) {
        gateReads += 1
        return jsonResponse({ data: gqlDashboardGateData() })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    })
    // Longer than the Inbox's 450 ms refresh queue.
    const settle = () => act(async () => { await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS + 150) })

    try {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await settle()
      expect(gateReads).toBeGreaterThan(0)
      const before = gateReads

      act(() => { notice('tool_approval_waits', ['keeper', 'reviewer']) })
      await settle()
      expect(gateReads).toBe(before)

      // What the server sends for one approval audit input
      // (server_dashboard_observation_broadcast.ml, Keeper_approval_audit).
      act(() => {
        notice('gate_queue', ['workspace'])
        notice('gate_tool_events', ['workspace'])
        notice('telemetry', ['workspace'])
      })
      await settle()
      expect(gateReads).toBe(before + 1)
    } finally {
      vi.useRealTimers()
      spy.mockRestore()
    }
  })

  it('shows a Channel Gate decision as decided, never as a changed request, and keeps a judged row open', async () => {
    const clock = stillClock()
    const listeners = new Set<observerModule.ObserverListener>()
    const spy = vi.spyOn(observerModule, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
    // The payloads are what keeper_approval_queue_projection.ml sends: a resolution carries no sequence.
    const event = (type: string, payload: Record<string, unknown>) => {
      const data = { type, payload }
      for (const listener of [...listeners]) listener({ id: null, event: type, data, raw: JSON.stringify(data) })
    }
    const posts: unknown[] = []
    let settlePost: (response: Response) => void = () => {}
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/dashboard/gate/resolve') {
        posts.push(JSON.parse(String(init.body)))
        return new Promise<Response>((resolve) => { settlePost = resolve })
      }
      if (isDashboardGateRead(url)) {
        // The list still holds both rows: it was read before either decision.
        return Promise.resolve(jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({ approvalId: 'gate-47', keeperName: 'reviewer', toolName: 'Post the report', sequence: 47, waitingSec: 120 }),
                gqlDashboardGatePendingItem({ approvalId: 'gate-49', keeperName: 'reviewer', toolName: 'Update the schedule', sequence: 49, waitingSec: 30 }),
              ],
            },
          }),
        }))
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isKeeperToolApprovalsRead(url)) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData() }))
      return Promise.resolve(jsonResponse({ goals: [] }))
    }) as typeof fetch
    const row = (name: string) => [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes(name))!
    const approve = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((button) => button.textContent?.trim() === '승인')

    try {
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(row('Post the report')).toBeDefined())
      row('Post the report').click()
      await flushUi()

      // The judge wrote its summary: the request is the one on the screen, so it can still be answered.
      event('approval:summary_updated', { id: 'gate-47', keeper_name: 'reviewer', tool_name: 'Post the report', sequence: 47 })
      await flushUi()
      expect(container.textContent).not.toContain('SSE 변경 감지됨')
      expect(container.querySelector('.md-detail .tla')?.getAttribute('data-locked')).toBe('false')

      // The operator approves, and the server announces that decision before it answers the POST.
      clock.pass(500)
      approve()!.click()
      await flushUi()
      expect(posts).toEqual([expect.objectContaining({ id: 'gate-47', decision: 'approve' })])
      event('approval:resolved', { id: 'gate-47', keeper_name: 'reviewer', tool_name: 'Post the report', decision: 'approve' })
      await flushUi()
      expect(container.querySelector('.md-detail [data-testid="inbox-over"]')).toBeNull()
      expect(container.textContent).not.toContain('대상 리비전이 변경되었습니다')
      expect(container.textContent).not.toContain('sse-')
      expect(approve()?.disabled).toBe(true)

      // Once its own decision is recorded, the Inbox goes on to the other request. A list read before the decision
      // still holds the first one, which does not come back.
      settlePost(jsonResponse({
        ok: true,
        id: 'gate-47',
        decision: 'approve',
        rule_id: null,
        rule_expires_at: null,
        audit_receipts: [{ event: 'resolved', recorded: true }],
      }))
      await flushUi(12)
      expect(row('Post the report')).toBeUndefined()
      expect(container.querySelector('.md-detail .tla')?.getAttribute('data-request-id')).toBe('gate-49')
      expect(container.querySelector('[data-testid="inbox-over"]')).toBeNull()
      expect(approve()?.disabled).toBe(false)

      event('approval:resolved', { id: 'gate-49', keeper_name: 'reviewer', tool_name: 'Update the schedule', decision: 'reject:not now' })
      await flushUi()
      expect(container.querySelector('[data-testid="inbox-over"]')).not.toBeNull()
      expect(approve()).toBeUndefined()
    } finally {
      spy.mockRestore()
    }
  })

  it('names the approval mode on the whole Inbox and says when a held call waits for a person despite it', async () => {
    const mode = (value: string) => ({ __typename: 'DashboardGateModeReady', mode: value, configured: true })
    const held = JSON.stringify({ tool: 'keeper_surface_post', effect: 'posts_elsewhere', sources: ['slack_account'] })
    const gate = (workspaceMode: string) => ({
      ...gqlDashboardGateData({
        approvalQueue: {
          __typename: 'DashboardGateApprovalQueueReady',
          items: [
            gqlDashboardGatePendingItem({ approvalId: 'person', toolName: 'outside_text', inputJson: held, sequence: 47, waitsForPerson: true, waitingSec: 120 }),
            gqlDashboardGatePendingItem({ approvalId: 'judge', toolName: 'outside_text_auto', inputJson: held, sequence: 48, waitsForPerson: false, waitingSec: 30 }),
          ],
        },
        hitl: gqlDashboardGateHitl({ gateMode: mode(workspaceMode), externalGateMode: mode('ALWAYS_ALLOW') }),
      }),
    })
    let workspaceMode = 'ALWAYS_ALLOW'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) return jsonResponse({ data: gate(workspaceMode) })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    const open = async () => {
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await vi.waitFor(() => expect(container.querySelectorAll('.wk-row-btn')).toHaveLength(2))
    }
    const pick = async (index: number) => {
      container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')[index]!.click()
      await flushUi()
    }
    const personOnly = () => container.querySelector('[data-testid="inbox-gate-person-only"]')

    await open()
    const controls = container.querySelector('[data-testid="inbox-gate-controls"]')!
    expect(controls.querySelector('summary')!.textContent).toContain('모두 자동으로 허용합니다')
    expect(controls.querySelector<HTMLSelectElement>('select[aria-label="작업 공간 Gate 모드"]')!.value).toBe('always_allow')
    await pick(0)
    // The server keeps the answerer it chose when the call was filed, so a
    // request filed under Manual still waits for a person after the mode changes.
    const cases = [...personOnly()!.querySelectorAll('li')].map((item) => item.textContent)
    expect(cases).toHaveLength(5)
    expect(cases).toContain('요청이 올라올 때 승인 방식이 「사람이 하나씩 승인합니다」였거나, 승인 방식을 읽지 못했을 때')
    expect(cases).toContain('Patchbay의 승인 규칙을 읽지 못했을 때')
    await pick(1)
    expect(personOnly()).toBeNull()

    // With the mode on Manual every request waits for a person, so nothing needs explaining.
    render(null, { container })
    resourceCache.clearAll()
    workspaceMode = 'MANUAL'
    await open()
    await pick(0)
    expect(personOnly()).toBeNull()
  })

  it('shows who left a call to a person on the request a patch\'s judge passed on, and on no other', async () => {
    const queue = {
      __typename: 'DashboardGateApprovalQueueReady',
      items: [
        gqlDashboardGatePendingItem({
          approvalId: 'passed-on', toolName: 'keeper_surface_post', sequence: 47, waitsForPerson: true, waitingSec: 120,
          cableHandover: { __typename: 'DashboardGateCableHandoverJudgeAsks', patchId: 'calls', judgeId: 'call-check', note: 'who asked for this post?' },
        }),
        gqlDashboardGatePendingItem({ approvalId: 'plain', toolName: 'Execute', sequence: 48, waitsForPerson: true, waitingSec: 30 }),
      ],
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData({ approvalQueue: queue }) })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => expect(container.querySelectorAll('.wk-row-btn')).toHaveLength(2))
    const handover = async (index: number) => {
      container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')[index]!.click()
      await flushUi()
      return container.querySelector('[data-testid="inbox-gate-cable-handover"]')?.textContent ?? null
    }
    const passedOn = await handover(0)
    for (const part of ['calls', 'call-check', 'who asked for this post?']) expect(passedOn).toContain(part)
    expect(await handover(1)).toBeNull()
  })

  it('reads the Channel Gate again when the Inbox opens after a Gate notice came while it was closed', async () => {
    let gateReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) {
        gateReads += 1
        return jsonResponse({ data: gqlDashboardGateData() })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    })
    const settle = () => act(async () => { await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS + 150) })
    const open = () => render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const close = () => render(null, { container })

    try {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      open()
      await settle()
      expect(gateReads).toBeGreaterThan(0)
      close()
      const before = gateReads

      // Opened again inside the list's 8 s TTL, the Inbox draws what it read.
      open()
      await settle()
      expect(gateReads).toBe(before)
      close()

      // Another operator changes a Gate mode. `observer.ts` marks the answers filed under the names a frame
      // carries stale before any screen hears it.
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'gate_policy', scope: 'workspace' }
      resourceCache.invalidateTopics(observerModule.extractObserverTopics({ id: null, event: 'message', data, raw: JSON.stringify(data) }))
      open()
      await settle()
      expect(gateReads).toBe(before + 1)
    } finally {
      vi.useRealTimers()
    }
  })

  it('restores the selected Channel Gate approval when returning from a linked Inbox Ask', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({ approvalId: 'gate-a', keeperName: 'reviewer', toolName: 'Approve release A', sequence: 1, waitingSec: 120 }),
                gqlDashboardGatePendingItem({ approvalId: 'gate-b', keeperName: 'reviewer', toolName: 'Approve release B', sequence: 2, waitingSec: 30 }),
              ],
            },
          }),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return jsonResponse({
          data: gqlKeeperAsksListData([{
            ...gqlKeeperAskFromRest({
              ask_id: 'release-question', keeper: 'reviewer',
              questions: [{ question_id: 'scope', prompt: 'Which release?', mode: 'single', choices: [] }],
            }),
            returnsTo: 'SLACK_CONVERSATION',
          }]),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    })
    const openInbox = async (entityId?: string) => {
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
    }
    const target = () => container.querySelector('.md-detail .tla')?.getAttribute('data-request-id')
    await openInbox()
    const gateFilter = [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((button) => button.textContent?.includes('채널 게이트'))!
    gateFilter.click()
    await flushUi()
    expect(target()).toBe('gate-a')
    const gateB = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('Approve release B'))!
    gateB.click()
    await flushUi()
    expect(target()).toBe('gate-b')

    await openInbox('release-question')
    expect(target()).toBe('release-question')
    expect(container.querySelector('.md-detail')?.textContent).toContain('그 대화에 있는 사람들이 볼 수 있습니다')
    await openInbox()
    expect(gateFilter.getAttribute('aria-pressed')).toBe('true')
    expect(target()).toBe('gate-b')
  })

  it('resumes the exact installation from a notification even when another uses the same ask id', async () => {
    const askId = 'one/two'
    const asks = ['a', 'b'].map((id) => ({
      declaration_id: id, ask_id: askId, title: `공부 ${id}`, context: null, asked_at: 1,
      study: { instance_id: `worker-${id}`, questions_lane: 'quiz/questions', measures_lane: 'quiz/measures',
        review_lane: 'quiz/review', scorecard_lane: 'quiz/scorecard', topics_lane: 'quiz/topics', sessions_lane: 'quiz/sessions' },
      questions: [{ question_id: 'one', header: 'Wiki', prompt: '무엇이 바뀌었나요?', mode: 'single',
        free_text: { allowed: true }, choices: [] }],
    }))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/asks') return jsonResponse({ asks })
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    navigate(ROUTE.workInbox)
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    fireEvent.input(within(container).getByTestId('inbox-search'), { target: { value: '다른 질문' } })
    const key = JSON.stringify(['b', askId])
    navigate(inboxItemPath('addon_ask', key))
    expect(currentRoute.value.entityId).toBe(key)
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${key} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    try {
      fireEvent.click(within(container).getByRole('button', { name: '바로 풀기' }))
      expect(studyWindow.peek()).toMatchObject({ kind: 'question', ask: { declaration_id: 'b', ask_id: askId } })
    } finally {
      closeStudy()
    }
  })

  it('opens the approval an Inbox link names, moves between linked rows, and says when it no longer waits', async () => {
    const items = [
      gqlDashboardGatePendingItem({ approvalId: 'gate-a', keeperName: 'reviewer', toolName: 'Approve release A', sequence: 1, waitingSec: 120 }),
      gqlDashboardGatePendingItem({ approvalId: 'gate-b', keeperName: 'reviewer', toolName: 'Approve release B', sequence: 2, waitingSec: 30 }),
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({ approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items } }),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData([
            { approvalId: 'call-a', toolCallId: 'call-1', keeperName: 'reviewer', tool: 'tool_execute', askedAt: 1_782_522_200 },
            { approvalId: 'call-b', toolCallId: 'call-2', keeperName: 'reviewer', tool: 'tool_execute', askedAt: 1_782_522_300 },
          ]),
        })
      }
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    const onNavigate = vi.fn()
    const open = async (path: string) => {
      navigate(path)
      const { entityId } = currentRoute.value
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${entityId} onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
      await flushUi()
    }
    const target = () => container.querySelector('.md-detail .tla')?.getAttribute('data-request-id')
    const absent = () => container.querySelector('[data-testid="linked-item-absent"]')?.textContent ?? null

    // Not the row that waited longest, which the plain Inbox opens on.
    await open(inboxItemPath('channel_gate', 'gate-b'))
    expect(target()).toBe('gate-b')
    const rowA = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('Approve release A'))!
    rowA.click()
    expect(onNavigate).toHaveBeenCalledWith(inboxItemPath('channel_gate', 'gate-a'))

    await open(inboxItemPath('tool_approval', 'call-b'))
    expect(target()).toBe('call-b')

    await open(inboxItemPath('channel_gate', 'gate-gone'))
    expect(absent()).toContain('Gate 승인')
    expect(absent()).toContain('gate-gone')
  })

  it('keeps saying a linked Inbox item is gone through a re-read that is not late', async () => {
    let approvalCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalCalls += 1
        if (approvalCalls === 1) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData([]) }))
        return new Promise<Response>(() => {})
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isDashboardGateRead(url)) return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      return Promise.resolve(jsonResponse({ goals: [] }))
    }) as typeof fetch
    navigate(inboxItemPath('tool_approval', 'call-gone'))
    const { entityId } = currentRoute.value
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const absent = () => container.querySelector('[data-testid="linked-item-absent"]')?.textContent ?? null
    expect(absent()).toContain('call-gone')

    await rereadScreen()
    expect(approvalCalls).toBe(2)
    expect(absent()).toContain('call-gone')
  })

  it('Inbox shows ready sources during a slow Gate read and preserves audit availability independently', async () => {
    let finishGate!: (response: Response) => void
    let gateRead = new Promise<Response>((resolve) => {
      finishGate = resolve
    })
    const reads: string[] = []
    let approvalBody: unknown = {
      data: keeperToolApprovalsData([{ approvalId: 'approval-ready', toolCallId: 'call-ready', keeperName: 'fixture-sender', tool: 'fixture-tool' }]),
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      reads.push(url)
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse(approvalBody)
      }
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (url === '/api/v1/lane-addons/asks') return jsonResponse({ asks: [] })
      if (isDashboardGateRead(url)) return (await gateRead).clone()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const chip = (name: string) => [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((element) => element.textContent?.trim().startsWith(name))!
    await flushUi()

    expect(container.querySelector('[aria-label="통합 HITL 대기열"]')?.textContent).toContain('fixture-tool')
    expect(container.querySelector('[role="status"] [data-inline-spinner]')).not.toBeNull()
    expect(chip('전체 대기').textContent).toContain('—')
    expect(container.querySelector<HTMLButtonElement>('.wk-btn-ok')?.disabled).toBe(false)

    finishGate(jsonResponse({
      data: gqlDashboardGateData({
        approvalQueue: {
          __typename: 'DashboardGateApprovalQueueUnavailable',
          code: 'reset_required',
          title: 'Gate durable queue unavailable',
          operatorDetail: 'Gate queue unavailable',
          severity: 'bad',
          icon: '!',
        },
      }),
    }))
    await flushUi()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('Gate queue unavailable')
    expect(container.querySelector('[aria-label="통합 HITL 대기열"]')?.textContent).toContain('fixture-tool')

    chip('24시간 결정').click()
    await flushUi()
    expect(container.textContent).toContain('최근 24시간 내 처리된 결정 기록이 없습니다.')
    expect(container.textContent).not.toContain('Gate queue unavailable')

    gateRead = Promise.resolve(jsonResponse({
      data: gqlDashboardGateData({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedUnavailable',
          stage: 'LIST_RECENT_RESOLVED',
          error: 'Audit temporarily unavailable',
        },
      }),
    }))
    await rereadScreen()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('채널 Gate 결정 이력 조회 불가')
    expect(container.textContent).not.toContain('최근 24시간 내 처리된 결정 기록이 없습니다.')
    chip('채널 게이트').click()
    await flushUi()
    expect(container.textContent).toContain('처리가 필요한 항목이 없습니다.')

    gateRead = Promise.resolve(jsonResponse({
      data: gqlDashboardGateData({
        recentResolved: {
          __typename: 'DashboardGateRecentResolvedReady',
          items: [],
          page: {
            returned: 0,
            matched: 0,
            limit: 20,
            windowMinutes: 1440,
            truncated: false,
            scanExhausted: true,
          },
        },
      }),
    }))
    chip('24시간 결정').click()
    await flushUi()
    // Only what failed is read again.
    const approvalReads = reads.filter(isKeeperToolApprovalsRead).length
    pressReread()
    await flushUi()
    expect(reads.filter(isKeeperToolApprovalsRead)).toHaveLength(approvalReads)
    expect(container.textContent).toContain('조회된 범위에 결정 기록이 없습니다.')
    expect(container.textContent).not.toContain('최근 24시간 내 처리된 결정 기록이 없습니다.')

    approvalBody = { data: { keeperToolApprovals: null } }
    chip('도구 승인').click()
    await rereadScreen()
    expect(container.querySelector('[role="alert"]')?.textContent).toContain('도구 승인 조회 불가')
    expect(container.textContent).not.toContain('처리가 필요한 항목이 없습니다.')
  })

  it('Inbox 24h Decisions opens newest first and sorts its 시각 column by the time, not by the words shown', async () => {
    const nowUnix = Math.floor(Date.now() / 1000)
    // Shown as "3분 전", "12분 전" and "2시간 전". Sorted as words they come
    // out "12분 전", "2시간 전", "3분 전": neither order of time.
    const decided: readonly { id: string; resolvedAt: number }[] = [
      { id: 'res-new', resolvedAt: nowUnix - (3 * 60 + 5) },
      { id: 'res-mid', resolvedAt: nowUnix - (12 * 60 + 5) },
      { id: 'res-old', resolvedAt: nowUnix - (2 * 3600 + 30) },
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            recentResolved: {
              __typename: 'DashboardGateRecentResolvedReady',
              // The server sends the newest decision first.
              items: decided.map((row) =>
                gqlDashboardGateResolvedItem({
                  approvalId: row.id,
                  keeperName: 'fixture-keeper',
                  toolName: row.id === 'res-mid' ? 'outside_text_auto' : `tool-of-${row.id}`,
                  heldTool: row.id === 'res-mid' ? 'held-tool' : null,
                  decisionKind: 'APPROVE',
                  decisionSource: 'HUMAN_OPERATOR',
                  decisionReason: null,
                  actor: 'op-1',
                  resolvedAt: row.resolvedAt,
                }),
              ),
              page: {
                returned: decided.length,
                matched: decided.length,
                limit: 20,
                windowMinutes: 1440,
                truncated: false,
                scanExhausted: false,
              },
            },
          }),
        })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()
    const chip = [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((element) => element.textContent?.trim().startsWith('24시간 결정'))!
    chip.click()
    await flushUi()

    const timeHeader = () => [...container.querySelectorAll<HTMLElement>('th')]
      .find((element) => element.textContent?.includes('시각'))!
    const shownTimes = () => [...container.querySelectorAll('tbody tr')]
      .map((row) => row.querySelector('td')?.textContent?.trim())
    expect(shownTimes()).toEqual(['3분 전', '12분 전', '2시간 전'])
    expect(timeHeader().getAttribute('aria-sort')).toBe('descending')
    // An outside-text review shows the tool it held, not its own operation.
    expect(container.querySelector('tbody')?.textContent).toContain('held-tool')
    expect(container.querySelector('tbody')?.textContent).not.toContain('outside_text_auto')

    timeHeader().querySelector<HTMLButtonElement>('button')!.click()
    await flushUi()
    expect(timeHeader().getAttribute('aria-sort')).toBe('ascending')
    expect(shownTimes()).toEqual(['2시간 전', '12분 전', '3분 전'])
  })

  it('opens both approval inputs in full and resets secret visibility for each request', async () => {
    const command = `${'a'.repeat(5000)} -H 'X-API-KEY: fixture-header' -H "Authorization \t: Basic fixture-auth" -H 'Cookie: fixture-cookie; other=fixture-other' --tail`
    const encoded = JSON.stringify(command).replace('X-API-KEY', 'X-AP\\u0049-KEY')
    const source = `{ "command": ${encoded}, "id": 9007199254740993, "id": 9007199254740995, "credentials": {"key":"sample-secret"} }`
    const masked = source
      .replace('fixture-header', '[REDACTED]')
      .replace('Basic fixture-auth', '[REDACTED]')
      .replace('fixture-cookie; other=fixture-other', '[REDACTED]')
      .replace('sample-secret', '[REDACTED]')
    const ambiguous = "preview 'X-Auth-Token: [REDACTED]'; ./evil.sh"
    const nested = 'preview "Authorization: [REDACTED]" && make deploy'
    globalThis.fetch = vi.fn(async (request: RequestInfo | URL) => {
      const url = String(request)
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData([
            { approvalId: 'one', toolCallId: 't1', keeperName: 'k', tool: 'shell-one', args: source },
            { approvalId: 'three', toolCallId: 't3', keeperName: 'k', tool: 'shell-ambiguous', args: ambiguous },
            { approvalId: 'four', toolCallId: 't4', keeperName: 'k', tool: 'shell-nested', args: nested },
          ]),
        })
      }
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'gate',
                  keeperName: 'k',
                  toolName: 'gate-tool',
                  sequence: 1,
                  inputJson: masked,
                  inputMasked: true,
                  originalInputJson: source,
                  inputPreview: 'truncated…',
                }),
                gqlDashboardGatePendingItem({
                  approvalId: 'reader', keeperName: 'k', toolName: 'gate-reader', sequence: 2,
                  inputJson: '{"command":"deploy --password [REDACTED]; ./evil.sh"}', inputMasked: true,
                }),
              ],
            },
          }),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const select = async (tool: string) => {
      const row = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
        .find((button) => button.textContent?.includes(tool))!
      row.click()
      await flushUi()
    }
    await select('shell-one')
    const preview = (id: string) => container.querySelector(`[data-testid="${id}"] pre`)?.textContent
    const revealButton = (id: string) => [...container.querySelectorAll<HTMLButtonElement>(`[data-testid="${id}"] button`)]
      .find((button) => button.textContent?.trim() === '민감값 표시')
    // The server has masked these. Only the value of a key with a secret name is masked here.
    expect(preview('inbox-tool-args')).toBe(source.replace('sample-secret', '[REDACTED]'))
    revealButton('inbox-tool-args')!.click()
    await flushUi()
    expect(preview('inbox-tool-args')).toBe(source)
    await select('gate-tool')
    expect(preview('inbox-gate-input')).toBe(masked)
    expect(container.querySelector('.wk-input-masked')?.textContent).toContain('원문을 봅니다')
    revealButton('inbox-gate-input')!.click()
    await flushUi()
    expect(preview('inbox-gate-input')).toBe(source)
    await select('gate-reader')
    expect(preview('inbox-gate-input')).toBe('{"command":"deploy --password [REDACTED]; ./evil.sh"}')
    expect(container.querySelector('.wk-input-masked')?.textContent).toContain('결정할 수 있는 사람만')
    expect(revealButton('inbox-gate-input')).toBeUndefined()
    await select('gate-tool')
    expect(preview('inbox-gate-input')).toBe(masked)
    await select('shell-ambiguous')
    expect(preview('inbox-tool-args')).toBe(ambiguous)
    await select('shell-nested')
    expect(preview('inbox-tool-args')).toBe(nested)
  })

  it.each([
    { who: 'the owner of a personal Keeper', role: 'worker' as const, viewerCanAnswer: true },
    { who: 'an admin the server refuses', role: 'admin' as const, viewerCanAnswer: false },
  ])('gives $who the buttons the server allows', async ({ role, viewerCanAnswer }) => {
    authSession.value = makeSignedInSession({ role })
    globalThis.fetch = vi.fn(async (request: RequestInfo | URL) => {
      const url = String(request)
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({ data: keeperToolApprovalsData([{ keeperName: 'mine', tool: 'held-tool', viewerCanAnswer }]) })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return jsonResponse({ data: gqlKeeperAsksListData([gqlKeeperAsk({ keeperName: 'mine', viewerCanAnswer })]) })
      }
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    for (const [row, label] of [['held-tool', '승인'], ['결정', '답변 제출']] as const) {
      ;[...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')].find((each) => each.textContent?.includes(row))!.click()
      await flushUi()
      const button = [...container.querySelectorAll('button')].find((each) => each.textContent?.trim() === label)!
      expect(button.disabled).toBe(!viewerCanAnswer)
      expect(container.querySelector('[data-testid="inbox-answer-locked"]')?.textContent)
        .toBe(viewerCanAnswer ? undefined : KEEPER_ANSWER_LOCKED)
    }
  })

  it('names the tool a Patchbay rule holds and does not offer to remember the answer', async () => {
    globalThis.fetch = vi.fn(async (request: RequestInfo | URL) => {
      const url = String(request)
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'held', keeperName: 'k', toolName: 'outside_text_auto', sequence: 1,
                  inputJson: JSON.stringify({
                    tool: 'keeper_skill_update', arguments: '{}', effect: 'persists', sources: ['bot_app', 'slack_account'],
                  }),
                }),
                gqlDashboardGatePendingItem({
                  approvalId: 'unread', keeperName: 'k', toolName: 'outside_text', sequence: 2, inputJson: null,
                }),
                gqlDashboardGatePendingItem({
                  approvalId: 'plain', keeperName: 'k', toolName: 'gate-tool', sequence: 3,
                  inputJson: '{"tool":"not-the-title"}',
                }),
              ],
            },
          }),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData([]) })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const open = async (title: string) => {
      const row = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
        .find((button) => button.textContent?.includes(title))
      expect(row, title).toBeDefined()
      row!.click()
      await flushUi()
      return {
        heading: container.querySelector('h2.wk-heading')?.textContent,
        text: container.textContent ?? '',
        remembers: container.querySelector('.wk-check-label') !== null,
      }
    }
    const held = await open('keeper_skill_update')
    expect(held).toMatchObject({ heading: 'keeper_skill_update', remembers: false })
    expect(held.text).toContain('저장하거나 변경')
    expect(held.text).toContain('봇 · Slack')
    expect(await open('outside_text')).toMatchObject({ heading: 'outside_text', remembers: false })
    expect(await open('gate-tool')).toMatchObject({ heading: 'gate-tool', remembers: true })
  })

  it('unwraps outside_text keeper_surface_post payloads in Inbox with real newlines, full envelope disclosure, and raw JSON toggle', async () => {
    const postArgs = JSON.stringify({
      channel_id: 'C08DEPLOY',
      content: '배포 준비 완료했습니다.\n\n확인 부탁드립니다.',
    })
    const envelope = JSON.stringify({
      tool: 'keeper_surface_post',
      arguments: postArgs,
      fingerprint: 'a'.repeat(64),
      effect: 'posts_elsewhere',
      sources: ['slack_account', 'bot_app'],
      scope: 'b'.repeat(64),
    })
    globalThis.fetch = vi.fn(async (request: RequestInfo | URL) => {
      const url = String(request)
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'post-gate',
                  keeperName: 'k',
                  toolName: 'outside_text_auto',
                  sequence: 1,
                  inputJson: envelope,
                }),
              ],
            },
          }),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData([]) })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const row = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('keeper_surface_post'))!
    row.click()
    await flushUi()

    const gateSection = container.querySelector<HTMLElement>('[data-testid="inbox-gate-input"]')!
    expect(gateSection.querySelector('[data-field="channel_id"] dd')?.textContent).toBe('C08DEPLOY')
    expect(gateSection.querySelector('[data-field="content"] dd')?.textContent)
      .toBe('배포 준비 완료했습니다.\n\n확인 부탁드립니다.')

    const wholeDetails = [...gateSection.querySelectorAll('details')]
      .find((details) => details.querySelector(':scope > summary')?.textContent === '요청 전체')!
    expect(wholeDetails).toBeTruthy()
    expect(wholeDetails.querySelector('.ap-short-id code')?.getAttribute('title')).toBe('a'.repeat(64))
    expect(wholeDetails.querySelector('pre')?.textContent).toBe(envelope)

    const rawToggle = [...gateSection.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '원문 JSON')!
    rawToggle.click()
    await flushUi()
    expect(rawToggle.getAttribute('aria-pressed')).toBe('true')
    expect(gateSection.querySelector('.aip-raw-code .tok-key')?.textContent).toBe('"channel_id"')
    expect(gateSection.querySelector('.aip-raw-code')?.textContent).toContain('\n  "content": ')
  })

  it('draws a tool approval that is no JSON as the server sends it', async () => {
    const cases = [
      `{"command":"curl -H 'X-API-Key: [REDACTED]' h; ./evil.sh`,
      'curl -H Cookie:[REDACTED] h; ./evil.sh',
    ].map((args, i) => ({ tool: `shell-${i}`, args, expected: args }))
    globalThis.fetch = vi.fn(async (request: RequestInfo | URL) => {
      const url = String(request)
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData(cases.map(({ tool, args }, i) => ({
            approvalId: String(i),
            toolCallId: String(i),
            keeperName: 'k',
            tool,
            args,
          }))),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    for (const { tool, expected } of cases) {
      const row = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
        .find((button) => button.textContent?.includes(tool))!
      row.click()
      await flushUi()
      expect(container.querySelector('[data-testid="inbox-tool-args"] pre')?.textContent).toBe(expected)
    }
  })

  it('Unified Inbox wraps decisions in TargetLockedAction, drops earlier-epoch evidence, and allows clearing Keeper Ask drafts', async () => {
    const clock = stillClock()
    const postCalls: { url: string; body: unknown }[] = []
    let waitForNewEpoch = false
    let approveNext = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        postCalls.push({ url, body: init.body ? JSON.parse(String(init.body)) : null })
        return jsonResponse(approveNext ? toolReceipt(postCalls.at(-1)?.body) : { settled: false, remembered: false })
      }
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData([
            {
              approvalId: 'appr-77',
              toolCallId: 'tc-77',
              keeperName: 'code-reviewer-sister',
              tool: 'masc_shell_exec',
              args: '{"cmd":"git status"}',
              question: 'Allow shell command?',
              because: 'Write-capable shell tool',
              askedAt: 1732430000,
              timeoutSec: 120,
            },
          ]),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        if (waitForNewEpoch) return new Promise<Response>(() => {})
        return jsonResponse({
          data: gqlKeeperAsksListData([
            gqlKeeperAskFromRest({
              ask_id: 'ask-55',
              keeper: 'sangsu',
              revision: 'ask-rev-2',
              asked_at: '2026-11-24T05:30:00Z',
              resolution: { state: 'open' },
              questions: [
                {
                  question_id: 'q-choice',
                  header: 'Pick targets',
                  prompt: 'Choose one or more targets',
                  mode: 'multi',
                  choices: [{ choice_id: 'opt-a', label: 'Option A', description: null }],
                  free_text: { allowed: true, hint: null },
                },
                {
                  question_id: 'q-free',
                  header: 'Reason note',
                  prompt: 'Write a reason',
                  mode: 'single',
                  choices: [],
                  free_text: { allowed: true, hint: 'optional note' },
                },
              ],
            }),
          ]),
        })
      }
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            recentResolved: {
              __typename: 'DashboardGateRecentResolvedReady',
              items: [
                gqlDashboardGateResolvedItem({
                  approvalId: 'res-1',
                  keeperName: 'sangsu',
                  toolName: 'masc_git_push',
                  decisionKind: 'APPROVE',
                  decisionSource: 'HUMAN_OPERATOR',
                  decisionReason: null,
                  actor: 'op-1',
                  resolvedAt: Date.parse('2026-11-24T05:00:00Z') / 1000,
                }),
              ],
              page: {
                returned: 1,
                matched: 1,
                limit: 20,
                windowMinutes: 1440,
                truncated: false,
                scanExhausted: false,
              },
            },
          }),
        })
      }
      if (url.startsWith('/graphql')) {
        return gqlPlanning()
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    // The first entry to arrive stays selected, so choose the approval row.
    ;[...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('masc_shell_exec'))!.click()
    await flushUi()

    // 1. Tool Approval TargetLockedAction
    const tla = container.querySelector('.tla')
    expect(tla).not.toBeNull()
    expect(tla!.getAttribute('data-locked')).toBe('false')
    expect(tla!.getAttribute('data-workspace-id')).toBe('default')
    expect(tla!.getAttribute('data-keeper')).toBe('code-reviewer-sister')
    expect(tla!.getAttribute('data-request-id')).toBe('appr-77')
    expect(tla!.getAttribute('data-revision')).toBe('appr-77:1732430000')

    const approveBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === '승인',
    )
    expect(approveBtn).toBeDefined()
    clock.pass(500)
    approveBtn!.click()
    await flushUi()
    expect(postCalls[0]).toEqual({
      url: '/api/v1/keepers/tool-approval',
      body: {
        name: 'code-reviewer-sister',
        tool_call_id: 'tc-77',
        approval_id: 'appr-77',
        decision: 'approve',
      },
    })

    expect(container.textContent).toContain('결정 접수를 확인하지 못했습니다.')
    expect(container.textContent).not.toContain('승인됨')

    approveNext = true
    const retryApproval = [...container.querySelectorAll('button')].find((button) =>
      button.textContent?.trim() === '승인',
    )!
    retryApproval.click()
    await flushUi()
    expect(container.textContent).toContain('승인됨')
    expect(container.textContent).not.toContain('결정 접수를 확인하지 못했습니다.')

    // 2. The Keeper Ask has the approval's place: verify clearing free-text & deselecting last multi-choice
    expect(container.querySelector('.md-detail .tla')?.getAttribute('data-request-id')).toBe('ask-55')

    const optBtn = [...container.querySelectorAll('button.wk-chip')].find((b) =>
      b.textContent?.includes('Option A'),
    ) as HTMLButtonElement
    const freeInput = within(container).getByLabelText('직접 입력 (optional note)') as HTMLInputElement
    expect(optBtn).toBeDefined()
    expect(freeInput).not.toBeNull()

    // Select Option A -> aria-pressed true; click again -> deselected (aria-pressed false)
    optBtn.click()
    await flushUi(2)
    expect(optBtn.getAttribute('aria-pressed')).toBe('true')
    optBtn.click()
    await flushUi(2)
    expect(optBtn.getAttribute('aria-pressed')).toBe('false')

    // Type text then clear to "" -> input value becomes "" and submitting rejects missing answers without POSTing
    freeInput.value = 'Draft note'
    freeInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    expect(freeInput.value).toBe('Draft note')

    freeInput.value = ''
    freeInput.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(2)
    expect(freeInput.value).toBe('')

    const submitAskBtn = [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === '답변 제출',
    ) as HTMLButtonElement
    expect(submitAskBtn).toBeDefined()
    clock.pass(500)
    submitAskBtn.click()
    await flushUi(2)
    expect(container.textContent).toContain('미응답 질문이 2개 있습니다.')
    expect(postCalls.some((c) => c.url === '/api/v1/keepers/ask-answer')).toBe(false)

    // 3. The prior Ask and its draft disappear while the new epoch reads.
    waitForNewEpoch = true
    bumpSessionEpoch()
    await flushUi(2)
    expect(container.textContent).not.toContain('Pick targets')
    expect(container.textContent).not.toContain('ask-55')
    expect(container.textContent).toContain('Keeper 질문 불러오는 중')
  })

  it('Unified Inbox lets Workers read HITL queues read-only and blocks Player with zero fetches', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const fetchedUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      fetchedUrls.push(url)
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) {
        return jsonResponse({ data: gqlDashboardGateData() })
      }
      if (url.startsWith('/graphql')) {
        return gqlPlanning([
          gqlGoal({
            id: 'goal-await-1',
            title: 'Awaiting Confirmation Goal',
            phase: 'AWAITING_CONFIRMATION',
            priority: 1,
            condition: 'Ready',
            procedure: 'Check',
          }),
        ])
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    expect(fetchedUrls.some(isKeeperToolApprovalsRead)).toBe(true)
    expect(fetchedUrls.some(isKeeperAsksOpenRead)).toBe(true)
    expect(fetchedUrls.some((u) => u.startsWith('/api/v1/keepers/asks'))).toBe(false)
    expect(fetchedUrls.some(isDashboardGateRead)).toBe(true)
    expect(fetchedUrls.some((u) => u.startsWith('/api/v1/dashboard/gate'))).toBe(false)
    expect(container.textContent).toContain('Awaiting Confirmation Goal')
    expect(container.querySelector('[data-testid="inbox-answer-locked"]')?.textContent).toBe(ADMIN_DECISION_LOCKED)

    // Player sees inbox-member-locked with 0 fetches
    fetchedUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makePlayerSession()
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()
    expect(fetchedUrls).toEqual([])
    expect(container.querySelector('[data-testid="inbox-member-locked"]')).not.toBeNull()
    // No sources to read are not an empty Inbox.
    expect(container.textContent).not.toContain('처리가 필요한 항목이 없습니다.')
    expect([...container.querySelectorAll('.wk-chip')].find((chip) => chip.textContent?.trim().startsWith('전체 대기'))
      ?.querySelector('.wk-chip-count')?.textContent).toBe('—')
  })

  it.each(['감쇠 잔액 (Candle)', '원장 잔액 (Candle)'])('orders adjacent large amounts by exact value in %s', async (label) => {
    const amounts = ['9007199254740993', '9007199254740992', '12000']
    const balances = amounts.map((amount, index) => ({
      keeper: 'sample-' + index, balanceMilli: amount, decayedMilli: amount,
      lastEventUnix: null, ownedItems: [], equipped: { face: null, neck: null, head: null, hand: null, base: null, back: null },
    }))
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      isCandleTabLedgerRead(input, init)
        ? jsonResponse({ data: gqlCandleLedgerReady({ balances }) })
        : jsonResponse({})) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="candle" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const table = container.querySelector('[aria-label="Keeper Candle 리더보드"] table')!
    const heads = [...table.querySelectorAll('th')]
    const index = heads.findIndex(th => th.textContent?.includes(label))
    const header = heads[index]!
    const button = header.querySelector('button')!
    const values = () => [...table.querySelectorAll('tbody tr')].map(row => row.querySelectorAll('td')[index]?.textContent?.trim())
    const ordered = amounts.map(formatMilliCandles)
    expect(values()).toEqual(ordered)
    for (let pass = 0; pass < 2; pass++) {
      fireEvent.click(button)
      await flushUi()
      expect(['ascending', 'descending']).toContain(header.getAttribute('aria-sort'))
      expect(values()).toEqual(header.getAttribute('aria-sort') === 'ascending' ? [...ordered].reverse() : ordered)
    }
  })

  it('Candle shows the amounts of the ledger, distinguishes absent vs 0, uses native progress gauge, and fires Hold Release', async () => {
    expect(formatMilliCandles('1234500')).toBe('1,234.500')
    expect(formatMilliCandles('0')).toBe('0.000')
    expect(formatMilliCandles(null)).toBe('없음')

    const samplePayload = {
      __typename: 'CandleLedgerReady' as const,
      ledgerState: 'PRESENT' as const,
      totalEvents: 2,
      balanceError: null,
      policy: {
        configuration: 'ENABLED' as const,
        disabledReason: null,
        pricingMode: 'SUPPLY_SCALED' as const,
        halfLife: { mode: 'DECAY' as const, halfLifeHours: 168, halfLifeSec: 604800 },
      },
      supply: {
        issuedMilli: '50000',
        burnedMilli: '0',
        circulatingMilli: '42501',
        totalSupplyMilli: '50000',
        activeKeepers: 1,
      },
      balances: [
        {
          keeper: 'sangsu',
          balanceMilli: '50000',
          decayedMilli: '42501',
          lastEventUnix: 1732430000,
          ownedItems: ['crown'],
          equipped: { face: null, neck: null, head: 'crown', hand: null, base: null, back: null },
        },
      ],
      diagnostics: {
        unattributedCount: 0,
        backlogFencedCount: 0,
        zeroLinkedTasksGoals: 0,
        heldWindowsCount: 1,
        items: [
          {
            goalId: 'goal-held-1',
            title: 'Held Payout Goal',
            kind: 'CANDIDATE_WINDOW_HELD' as const,
            reason: null,
            observation: 'Waiting for candidate fence',
            linkedTaskCount: 2,
            candidateTaskCount: null,
            candidateKeeperCount: null,
            atUnix: 1732430000,
            diagnosticHint: 'Release hold after verifying linked tasks',
          },
        ],
      },
      recentEvents: [
        { seq: 1, atUnix: 1732400000, atRfc3339: '2026-11-24T00:00:00Z', kind: 'PAID' as const, totalMilli: '30000', amountMilli: null, allocations: [] },
        { seq: 2, atUnix: 1732430000, atRfc3339: '2026-11-24T08:00:00Z', kind: 'PAID' as const, totalMilli: '20000', amountMilli: null, allocations: [] },
      ],
    }

    const decoded = mapRelayCandleTabLedger(samplePayload)
    expect(decoded.ok).toBe(true)
    if (decoded.ok) {
      const trend = buildCandleTrendSeries(decoded.value)
      expect(trend.timestamps).toEqual([1732400000, 1732430000])
      expect(trend.cumulativeIssued).toEqual([30, 50])
      expect(trend.decayedSupply[1]!).toBeLessThan(50)
    }

    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:sangsu-candle-portrait')

    const releaseCalls: { url: string; body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/portrait.png')) {
        return new Response(new Blob(['png'], { type: 'image/png' }), {
          status: 200,
          headers: { 'Content-Type': 'image/png' },
        })
      }
      if (isCandleTabLedgerRead(input, init)) {
        return jsonResponse({ data: { candleLedger: samplePayload } })
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/work')
      if (isGoalCandleObservationRead(input, init)) {
        const parsed = parseGraphqlRequest(input, init)
        expect(parsed?.vars.expectedMascRoot).toBe('/work/.masc')
        return jsonResponse({
          data: gqlGoalCandleObserved({
            goalId: 'goal-held-1',
          }),
        })
      }
      if (url === '/api/v1/dashboard/goals/candle/hold/release' && init?.method === 'POST') {
        releaseCalls.push({ url, body: JSON.parse(String(init.body)) })
        return jsonResponse({ ok: true, outcome: 'released', goal_id: 'goal-held-1' })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="candle" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi()

    expect(container.textContent).toContain('42.501')
    expect(container.textContent).toContain('0.000')
    expect(container.textContent).toContain('sangsu')
    const portraitImg = container.querySelector('img.kb-portrait') as HTMLImageElement | null
    expect(portraitImg).not.toBeNull()
    expect(portraitImg?.getAttribute('src')).toBe('blob:sangsu-candle-portrait')
    const progressEl = container.querySelector('progress.wk-gauge') as HTMLProgressElement | null
    expect(progressEl).not.toBeNull()
    expect(progressEl!.getAttribute('style')).toBeNull()

    const findButton = (label: string) => [...container.querySelectorAll('button')].find((b) =>
      b.textContent?.trim() === label,
    )
    const input = container.querySelector<HTMLInputElement>('[aria-label="Goal Candle 조회 ID"]')!
    expect(findButton('Hold Release')).toBeUndefined()
    findButton('보류 확인')!.click()
    await flushUi()

    const confirmation = container.querySelector('[data-request-id="request-1"]')
    expect(confirmation?.textContent).toContain('goal-held-1')
    expect(confirmation?.getAttribute('data-revision')).toBe('verification-2')

    input.value = 'another-goal'
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi()
    expect(findButton('Hold Release')).toBeUndefined()
    expect(releaseCalls).toHaveLength(0)

    findButton('보류 확인')!.click()
    await flushUi()
    findButton('Hold Release')!.click()
    await flushUi()
    expect(releaseCalls).toEqual([
      {
        url: '/api/v1/dashboard/goals/candle/hold/release',
        body: {
          goal_id: 'goal-held-1',
          expected_workspace: { base_path: '/work', masc_root: '/work/.masc' },
          expected_hold: { request_id: 'request-1', verification_run_id: 'verification-2' },
        },
      },
    ])
  })

  it('retains access to task verification and to the full, paginated schedule history on separate tabs', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const requestedUrls: string[] = []
    const requestedScheduleVars: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-unlinked-1', title: 'Standalone fix', status: 'awaiting_verification', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) {
        return gqlVerificationRequests({
          total: 12,
          truncated: true,
          unreadableTotal: 3,
          requests: [
            gqlVerificationRequest({
              requestId: 'vr-standalone-1',
              taskId: 'task-unlinked-1',
              taskTitle: 'Standalone fix',
              submittedBy: 'sangsu',
              createdAt: '2026-11-25T01:00:00Z',
              completionContract: ['Replay the corrected handoff'],
              requiredArtifacts: ['handoff-log.txt'],
              submittedEvidence: ['artifact:captured-handoff'],
              requiredArtifactsError: null,
              submittedEvidenceError: null,
              evidenceProjectionError: null,
              review: { state: 'REJECTED', detail: 'Missing regression test', actor: 'code-reviewer' },
            }),
          ],
        })
      }
      const parsed = parseGraphqlRequest(input, init)
      if (parsed?.op === 'ScheduledAutomationPageQuery') {
        requestedScheduleVars.push(parsed.vars)
        if (parsed.vars.activeOnly === false) {
          return jsonResponse({
            data: gqlScheduledAutomationPageData([
              gqlScheduleRequestFromRest({
                schedule_id: 'sched-hist-1',
                status: 'completed',
                payload_keeper_name: 'sangsu',
                payload_summary: 'Completed run',
                due_at: 1795478400,
                due_at_iso: '2026-11-24T00:00:00Z',
              }),
            ], {
              activeOnlySelector: false,
              requestCount: 50,
              truncated: true,
            }),
          })
        }
        return jsonResponse({
          data: gqlScheduledAutomationPageData([], {
            activeOnlySelector: true,
            requestCount: 0,
            truncated: false,
          }),
        })
      }
      if (parsed?.op === 'ScheduledAutomationDetailQuery') {
        return jsonResponse({
          data: gqlScheduledAutomationDetailData(
            gqlScheduleRequestFromRest({
              schedule_id: 'sched-hist-1',
              status: 'completed',
              payload_keeper_name: 'sangsu',
              payload_summary: 'Completed run',
              due_at: 1795478400,
              due_at_iso: '2026-11-24T00:00:00Z',
            }),
          ),
        })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    await pickTasksFilter('all')

    expect(container.textContent).toContain('검증 판정')
    expect(container.textContent).toContain('전체 검증 저장소에서 3건 읽기 불가')
    expect(container.textContent).toContain('검증 이력 12건 중 1건 표시')
    const verdictBadge = container.querySelector('[aria-label="Task 검증 판정"] [data-review]')
    expect(verdictBadge?.getAttribute('data-review')).toBe('rejected')
    expect(verdictBadge?.textContent?.trim()).toBe('반려됨')
    expect(verdictBadge?.classList.contains('wk-badge--err')).toBe(true)
    expect(container.textContent).toContain('Missing regression test')
    const submission = container.querySelector('[aria-label="Task 검증 판정"]')!
    expect(submission.textContent).toContain('Replay the corrected handoff')
    expect(submission.textContent).toContain('handoff-log.txt')
    expect(submission.textContent).toContain('artifact:captured-handoff')
    expect(requestedUrls.some((u) => isTaskVerificationsRead(u))).toBe(true)
    expect(requestedUrls.some((u) => u.startsWith('/api/v1/verification/requests'))).toBe(false)

    await openWorkTab('schedules')

    const allHistBtn = [...container.querySelectorAll('button.wk-chip')].find((b) =>
      b.textContent?.trim() === '전체 이력',
    ) as HTMLButtonElement
    expect(allHistBtn).toBeDefined()
    allHistBtn.click()
    await flushUi(4)

    expect(requestedScheduleVars.some((vars) => vars.activeOnly === false)).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
    expect(container.textContent).toContain('Completed run')
    expect(container.textContent).toContain('표시 제한으로 일부만 표시됩니다 (1 / 50건)')
  })

  it('does not use the old workspace Task selection to request the new workspace verification history', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let workspace = 'first'
    let releasePlanning!: (response: Response) => void
    const nextPlanning = new Promise<Response>((resolve) => { releasePlanning = resolve })
    const verificationReads: string[] = []
    const planning = (title: string) => gqlTasks([
      gqlTask({ id: 'shared-task', title, status: 'awaiting_verification', priority: 1 }),
    ])
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return workspace === 'first' ? planning('First Workspace Task') : nextPlanning
      }
      if (isTaskVerificationsRead(url)) {
        verificationReads.push(workspace)
        return gqlVerificationRequests({
          requests: [
            gqlVerificationRequest({
              requestId: `verdict-${workspace}`,
              taskId: 'shared-task',
              review: { state: 'REJECTED', detail: `Evidence from ${workspace}`, actor: '' },
            }),
          ],
        })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({ tasks: [], requests: [], events: [], next_cursor: null })
    })
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    await pickTasksFilter('all')
    expect(container.textContent).toContain('First Workspace Task')
    expect(container.textContent).toContain('Evidence from first')

    workspace = 'second'
    bumpSessionEpoch()
    await flushUi()
    expect(container.textContent).not.toContain('First Workspace Task')
    expect(verificationReads).toEqual(['first'])
    releasePlanning(planning('Second Workspace Task'))
    await flushUi()
    expect(container.textContent).toContain('Second Workspace Task')
    expect(container.textContent).toContain('Evidence from second')
    expect(verificationReads).toEqual(['first', 'second'])
  })

  it('renders Gate decision labels and distinguishes recorded decision sources', async () => {
    const resolved = (id: string, decision: 'APPROVE' | 'REJECT', source?: string) =>
      gqlDashboardGateResolvedItem({
        approvalId: id,
        keeperName: 'fixture-sender',
        toolName: 'fixture-tool',
        decisionKind: decision,
        decisionSource: source ?? 'FUTURE_UNKNOWN_SOURCE',
        decisionReason: decision === 'REJECT' ? 'not now' : null,
        actor: 'fixture-actor',
        resolvedAt: Date.now() / 1000 - 60,
      })
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData() }))
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isDashboardGateRead(url)) {
        const items = [
          resolved('human', 'APPROVE', 'HUMAN_OPERATOR'),
          resolved('auto', 'REJECT', 'AUTO_JUDGE'),
          resolved('policy', 'APPROVE', 'ALWAYS_ALLOWED'),
          resolved('unknown', 'APPROVE'),
        ]
        return Promise.resolve(jsonResponse({
          data: gqlDashboardGateData({
            recentResolved: {
              __typename: 'DashboardGateRecentResolvedReady',
              items,
              page: {
                returned: items.length,
                matched: items.length,
                limit: 20,
                windowMinutes: 1440,
                truncated: false,
                scanExhausted: false,
              },
            },
          }),
        }))
      }
      if (url.startsWith('/graphql')) return Promise.resolve(gqlPlanning())
      return Promise.resolve(jsonResponse({}))
    })

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    ;[...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((element) => element.textContent?.trim().startsWith('24시간 결정'))!.click()
    await flushUi()

    const decisions = [...container.querySelectorAll('.wk-badge--ok, .wk-badge--err')].map((badge) => badge.textContent?.trim())
    expect(decisions.sort()).toEqual(['거절', '승인', '승인', '승인'])
    expect(container.querySelector('.wk-badge--brass')?.textContent?.trim()).toBe('운영자 판정')
    expect(container.querySelector('.wk-badge--info')?.textContent?.trim()).toBe('자동 판정')
    expect(container.querySelector('.wk-badge--idle')?.textContent?.trim()).toBe('자동 허용')
    expect(container.textContent).toContain('판단 주체 미확인')
    expect(container.textContent).toContain('not now')
    expect(container.textContent).not.toMatch(/\b(approve|reject)\b/)
  })

  it('loads all Inbox schedule failures in one request and opens the selected dispatch', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const scheduleReads: string[] = []
    const onNavigate = vi.fn()
    const failure = (scheduleId: string, error: string) => ({
      schedule_id: scheduleId,
      schedule_instance_id: `${scheduleId}-instance`,
      status: 'scheduled',
      payload_summary: `${scheduleId} summary`,
      payload_target: 'lane:quiz',
      keeper_reaction_evidence: null,
      last_wake: {
        attempt_id: `${scheduleId}-attempt`,
        status: 'failed',
        settlement_kind: 'retryable_failure',
        error,
        finished_at_iso: '2026-12-03T08:30:00Z',
      },
    })
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData() }))
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isDashboardGateRead(url)) {
        return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      }
      if (url.startsWith('/graphql')) return Promise.resolve(gqlPlanning())
      if (url.startsWith('/api/v1/dashboard/scheduled-automation')) {
        scheduleReads.push(url)
        return Promise.resolve(jsonResponse({
          schema: 'masc.dashboard.schedule_failures.v1',
          status: 'ok',
          schedule_store_known: true,
          requests: [
            failure('operator-quiz-0830', 'lane_act declaration_missing'),
            failure('operator-quiz-0900', 'lane_act outcome_unknown'),
          ],
        }))
      }
      return Promise.resolve(jsonResponse({}))
    })

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    expect(scheduleReads).toEqual(['/api/v1/dashboard/scheduled-automation/failures'])
    expect(container.textContent).toContain('operator-quiz-0830')
    expect(container.textContent).toContain('lane_act declaration_missing')
    expect(container.textContent).toContain('operator-quiz-0900')
    expect(container.textContent).toContain('lane_act outcome_unknown')
    const row = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('operator-quiz-0830'))!
    row.click()
    await flushUi()
    expect(container.querySelector('.wk-detail-pad')?.textContent).toContain('operator-quiz-0830')
    expect(container.querySelector('.wk-detail-pad')?.textContent).toContain('lane_act declaration_missing')
    expect(container.querySelector('.wk-detail-pad')?.textContent).toContain('예약 실패')
    expect(container.querySelector('[data-testid="inbox-answer-locked"]')).toBeNull()
    container.querySelector<HTMLButtonElement>('[data-testid="inbox-schedule-history"]')!.click()
    expect(onNavigate).toHaveBeenLastCalledWith('/work/schedules/operator-quiz-0830?history=1&instance=operator-quiz-0830-instance')

    // A link to an older registration must not pick a newer failure by name.
    const name = 'operator-quiz-0900'
    navigate(inboxItemPath('schedule_failure', name, 'retired'))
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${name}
      onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    expect(container.querySelector('[data-testid="linked-item-absent"]')).not.toBeNull()
    expect(container.querySelector('[data-testid="inbox-schedule-history"]')).toBeNull()
    const current = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find(button => button.textContent?.includes(name))!
    current.click()
    expect(onNavigate).toHaveBeenLastCalledWith(inboxItemPath('schedule_failure', name, 'operator-quiz-0900-instance'))
  })

  it('updates the open Inbox after a scheduled Keeper turn fails', async () => {
    let failedTurn = false
    let instance = 'scheduled-instance'
    const onNavigate = vi.fn()
    let scheduleReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) {
        return jsonResponse({ data: gqlDashboardGateData() })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      if (url === '/api/v1/dashboard/scheduled-automation/failures') {
        scheduleReads += 1
        return jsonResponse({
          schema: 'masc.dashboard.schedule_failures.v1',
          status: 'ok', schedule_store_known: true, requests: failedTurn ? [{
            schedule_id: 'scheduled-turn', schedule_instance_id: instance,
            status: 'succeeded', payload_target: 'keeper:scheduled-keeper',
            last_wake: { attempt_id: 'scheduled-attempt', status: 'succeeded', finished_at: 1200 },
            keeper_reaction_evidence: {
              projection_status: 'matched_turn_finished', turn_finished_disposition: 'failed',
              turn_finished_recorded_at: 1235,
            },
          }] : [],
        })
      }
      return jsonResponse({})
    })

    let events!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
    const observer = startObserverStream({
      autoReconnect: false,
      fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
    })
    try {
      await flushUi()
      expect(observerConnected.value).toBe(true)
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      expect(scheduleReads).toBe(1)
      expect(container.textContent).not.toContain('scheduled-turn')

      failedTurn = true
      const reread = async (at: number) => {
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
        const notice = {
          type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
          topic: 'scheduled_automation', scope: 'workspace', ts_unix: at,
        }
        events.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(notice)}\n\n`))
        await Promise.resolve()
        await Promise.resolve()
        await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()))
        await vi.advanceTimersByTimeAsync(450)
        vi.useRealTimers()
        await flushUi()
      }
      await reread(1235)
      expect(scheduleReads).toBe(2)
      expect(container.textContent).toContain('scheduled-turn')
      expect(container.textContent).toContain('Keeper 턴 실패')
      const row = () => [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
        .find(button => button.textContent?.includes('scheduled-turn'))!
      const history = () => container.querySelector<HTMLButtonElement>('[data-testid="inbox-schedule-history"]')!
      row().click()
      await flushUi()
      const alert = container.querySelector('[data-testid="inbox-schedule-error"]')!
      expect(alert.querySelector('strong')?.textContent).toBe('Keeper 턴 실패')
      expect(alert.querySelector('[data-testid="inbox-schedule-reason"]')).toBeNull()

      // The next read has the same schedule name under a new registration.
      // Until the reader picks that row, the detail still belongs to the old one.
      instance = 'later & separate'
      await reread(1250)
      expect(scheduleReads).toBe(3)
      expect(container.querySelector('[data-testid="inbox-over"]')).not.toBeNull()
      history().click()
      expect(onNavigate).toHaveBeenLastCalledWith('/work/schedules/scheduled-turn?history=1&instance=scheduled-instance')
      row().click()
      await flushUi()
      expect(container.querySelector('[data-testid="inbox-over"]')).toBeNull()
      history().click()
      expect(onNavigate).toHaveBeenLastCalledWith('/work/schedules/scheduled-turn?history=1&instance=later+%26+separate')
    } finally {
      vi.useRealTimers()
      events.close()
      await observer
    }
  })

  it('lists the Inbox queue longest wait first and says each row\'s wait', async () => {
    const nowSec = Date.now() / 1000
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        return Promise.resolve(jsonResponse({
          data: keeperToolApprovalsData([{
            approvalId: 'appr-new', toolCallId: 'tc-new', keeperName: 'fixture-sender', tool: 'fixture-tool',
            askedAt: nowSec - 60, timeoutSec: 600,
          }]),
        }))
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return Promise.resolve(jsonResponse({
          data: gqlKeeperAsksListData([gqlKeeperAskFromRest({
            ask_id: 'ask-old', keeper: 'fixture-asker', revision: 'ask-rev-1', asked_at: nowSec - 3000,
            resolution: { state: 'open' },
            questions: [{ question_id: 'q-1', header: 'Old question', prompt: 'Still open?', mode: 'single', choices: [], free_text: { allowed: true, hint: null } }],
          })]),
        }))
      }
      if (isDashboardGateRead(url)) {
        return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      }
      if (url.startsWith('/graphql')) {
        return Promise.resolve(gqlPlanning([
          gqlGoal({ id: 'g-confirm-1', title: 'Confirm goal stability', phase: 'AWAITING_CONFIRMATION', priority: 1 }),
        ]))
      }
      return Promise.resolve(jsonResponse({}))
    })

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()

    const rows = [...container.querySelectorAll<HTMLElement>('.wk-row-btn')]
    // The reads return the tool approval first; the Ask has waited fifty times as long.
    expect(rows.map((row) => row.querySelector('.wk-row-title')?.textContent)).toEqual([
      'Old question',
      'fixture-tool — 도구 실행 승인',
      'Confirm goal stability',
    ])
    const waits = rows.map((row) => row.querySelector('[data-testid="inbox-row-wait"]')?.textContent ?? null)
    expect(waits[0]).toBe('50분째 대기')
    expect(waits[1]).toMatch(/^\d+분 뒤 시간 초과 · (\d+초|1분)째 대기$/)
    // A Goal awaiting confirmation does not say since when, so its row says no wait.
    expect(waits[2]).toBeNull()
  })

  it('says an Inbox re-read stays out only once it has, and offers it again', async () => {
    let resolveLastApprovals!: (r: Response) => void
    let approvalCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalCalls += 1
        if (approvalCalls === 1) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData() }))
        return new Promise<Response>((resolve) => { resolveLastApprovals = resolve })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      }
      if (isDashboardGateRead(url)) {
        return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      }
      if (url.includes('/scheduled-automation/failures')) {
        return Promise.resolve(jsonResponse({
          schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true,
          requests: [], truncated: false, next_cursor: null,
        }))
      }
      if (url.startsWith('/graphql')) {
        return Promise.resolve(gqlPlanning([
          gqlGoal({ id: 'g-confirm-1', title: 'Confirm goal stability', phase: 'AWAITING_CONFIRMATION', priority: 1 }),
        ]))
      }
      return Promise.resolve(jsonResponse({}))
    })

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const readState = () => container.querySelector('[data-testid="read-state"]')
    expect(readState()).toBeNull()

    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    rereadMountedViews()
    // A re-read that is out says nothing until it has stayed out.
    await vi.advanceTimersByTimeAsync(READ_LATE_AFTER_MS - 1)
    expect(approvalCalls).toBe(2)
    expect(readState()).toBeNull()
    await vi.advanceTimersByTimeAsync(1)
    vi.useRealTimers()
    await flushUi()
    expect(readState()?.textContent).toContain('도구 승인 · 마지막 조회 결과')

    pressReread()
    await flushUi()
    expect(approvalCalls).toBe(3)
    resolveLastApprovals(jsonResponse({ data: keeperToolApprovalsData() }))
    await flushUi()
    expect(readState()).toBeNull()
  })

  it('keeps the Inbox counts and its empty line through a re-read until that re-read is late', async () => {
    let resolveSecondApprovals!: (r: Response) => void
    let approvalCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalCalls += 1
        if (approvalCalls === 1) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData([]) }))
        return new Promise<Response>((resolve) => { resolveSecondApprovals = resolve })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isDashboardGateRead(url)) return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      if (url.includes('/scheduled-automation/failures')) {
        return Promise.resolve(jsonResponse({
          schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true,
          requests: [], truncated: false, next_cursor: null,
        }))
      }
      if (url.startsWith('/graphql')) return Promise.resolve(gqlPlanning([]))
      return Promise.resolve(jsonResponse({}))
    })

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const allOpen = () => [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((element) => element.textContent?.trim().startsWith('전체 대기'))!.querySelector('.wk-chip-count')?.textContent
    const emptyLine = () => container.textContent?.includes('처리가 필요한 항목이 없습니다.')
    expect(allOpen()).toBe('0')
    expect(emptyLine()).toBe(true)

    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      rereadMountedViews()
      // A re-read that is out keeps the last count and the empty line.
      await vi.advanceTimersByTimeAsync(READ_LATE_AFTER_MS - 1)
      expect(allOpen()).toBe('0')
      expect(emptyLine()).toBe(true)
      // Once it is late, the list says it does not know.
      await vi.advanceTimersByTimeAsync(1)
    } finally {
      vi.useRealTimers()
    }
    await flushUi()
    expect(allOpen()).toBe('—')
    expect(emptyLine()).toBe(false)
    expect(container.querySelector('[data-testid="read-state"]')?.textContent).toContain('도구 승인 · 마지막 조회 결과')

    resolveSecondApprovals(jsonResponse({ data: keeperToolApprovalsData([]) }))
    await flushUi()
    expect(allOpen()).toBe('0')
    expect(emptyLine()).toBe(true)
  })

  it('does not show an Inbox count that went stale while the Inbox was closed', async () => {
    let resolveSecondApprovals!: (r: Response) => void
    let approvalCalls = 0
    globalThis.fetch = vi.fn((input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        approvalCalls += 1
        if (approvalCalls === 1) return Promise.resolve(jsonResponse({ data: keeperToolApprovalsData([]) }))
        return new Promise<Response>((resolve) => { resolveSecondApprovals = resolve })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return Promise.resolve(jsonResponse({ data: gqlKeeperAsksListData() }))
      if (isDashboardGateRead(url)) return Promise.resolve(jsonResponse({ data: gqlDashboardGateData() }))
      if (url.includes('/scheduled-automation/failures')) {
        return Promise.resolve(jsonResponse({
          schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true,
          requests: [], truncated: false, next_cursor: null,
        }))
      }
      if (url.startsWith('/graphql')) return Promise.resolve(gqlPlanning([]))
      return Promise.resolve(jsonResponse({}))
    })
    const openInbox = async () => {
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
    }
    const allOpen = () => [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((element) => element.textContent?.trim().startsWith('전체 대기'))!.querySelector('.wk-chip-count')?.textContent
    const emptyLine = () => container.textContent?.includes('처리가 필요한 항목이 없습니다.')

    await openInbox()
    expect(allOpen()).toBe('0')
    render(html`<div />`, { container })
    // The server's tool approval notice comes while the Inbox is closed: nothing reads it.
    resourceCache.invalidateTopic('tool_approval_waits')
    await openInbox()
    expect(approvalCalls).toBe(2)
    expect(allOpen()).toBe('—')
    expect(emptyLine()).toBe(false)

    resolveSecondApprovals(jsonResponse({ data: keeperToolApprovalsData([]) }))
    await flushUi()
    expect(allOpen()).toBe('0')
    expect(emptyLine()).toBe(true)
  })

  it('on a phone shows a decision\'s result at the top of the next item, where the filters were', async () => {
    const clock = stillClock()
    let decided = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeeperToolApprovalsRead(url)) {
        const waits = [
          { approvalId: 'apr-a', toolCallId: 'tc-a', keeperName: 'sangsu', tool: 'tool-a', askedAt: 1_700_000_000 },
          { approvalId: 'apr-b', toolCallId: 'tc-b', keeperName: 'sangsu', tool: 'tool-b', askedAt: 1_700_000_100 },
        ]
        return jsonResponse({ data: keeperToolApprovalsData(decided ? waits.slice(1) : waits) })
      }
      if (url.startsWith('/api/v1/keepers/tool-approval') && init?.method === 'POST') {
        decided = true
        return jsonResponse(toolReceipt(JSON.parse(String(init.body))))
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    authSession.value = makeSignedInSession({ role: 'admin' })
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
      ;[...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
        .find((button) => button.textContent?.includes('tool-a'))!.click()
      await flushUi()
      const detailPill = () => container.querySelector('.md-detail .wk-detail-pad > .wk-status-pill')?.textContent ?? null
      expect(detailPill()).toBeNull()
      clock.pass(500)
      ;[...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
        .find((button) => button.textContent?.trim() === '승인')!.click()
      await flushUi(5)
      expect(decided).toBe(true)
      expect(container.querySelector('.md-detail .wk-heading')?.textContent).toBe('tool-b')
      expect(detailPill()).toBe('sangsu / tool-a → 승인됨')
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
    // A wide screen keeps it beside the filters, where the list is in view.
    expect(container.querySelector('.md-detail .wk-detail-pad > .wk-status-pill')).toBeNull()
    expect(container.querySelector('.wk-toolbar-end .wk-status-pill')?.textContent).toBe('sangsu / tool-a → 승인됨')
  })

  const waitingPairs = [
    { kind: 'tool', first: 'tool-a', next: 'tool-b' },
    { kind: 'gate', first: 'gate-a', next: 'gate-b' },
  ] as const

  /** Opens the Inbox on two requests of one kind. */
  function openWaitingPair({ kind, first, next }: (typeof waitingPairs)[number], reply?: Promise<void>) {
    const answered: string[] = []
    const settled = new Set<string>()
    let isReadHeld = false
    const waiting = (of: string) => kind === of ? [first, next].filter((id) => !settled.has(id)) : []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && !url.startsWith('/graphql')) {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        const id = String(body.approval_id ?? body.id)
        answered.push(id)
        if (reply) await reply
        settled.add(id)
        if (url === '/api/v1/dashboard/gate/resolve') {
          return jsonResponse({
            ok: true,
            id: body.id,
            decision: body.decision,
            rule_id: null,
            rule_expires_at: null,
            audit_receipts: [{ event: 'resolved', recorded: true }],
          })
        }
        return jsonResponse(toolReceipt(body))
      }
      if (isReadHeld) return new Promise<Response>(() => {})
      if (url === '/api/v1/lane-addons/asks') return jsonResponse({ asks: [] })
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData(waiting('tool').map((id) => ({
            approvalId: id, toolCallId: `call-${id}`, keeperName: 'sangsu', tool: id, askedAt: id === first ? 1_700_000_000 : 1_700_000_100,
          }))),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: waiting('gate').map((id) => gqlDashboardGatePendingItem({
                approvalId: id, keeperName: 'sangsu', toolName: id, sequence: id === first ? 1 : 2, waitingSec: id === first ? 120 : 30,
              })),
            },
          }),
        })
      }
      if (url.startsWith('/graphql')) return gqlPlanning([])
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    authSession.value = makeSignedInSession({ role: 'admin' })
    const openInbox = () => render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openInbox()
    const decide = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((button) => button.textContent?.trim() === '승인')
    const ready = (id: string) => vi.waitFor(() => {
      expect(container.querySelector('.md-detail .wk-heading')?.textContent).toBe(id)
      expect(decide()?.disabled).toBe(false)
    })
    return { answered, decide, ready, openInbox, holdReads: () => { isReadHeld = true } }
  }

  it.each(waitingPairs)('moves on when our $kind reply reaches an Inbox we have reopened', async (pair) => {
    const clock = stillClock()
    let deliver!: () => void
    const reply = new Promise<void>((resolve) => { deliver = resolve })
    const { answered, decide, ready, openInbox } = openWaitingPair(pair, reply)
    await ready(pair.first)
    clock.pass(500)
    decide()!.click()
    await vi.waitFor(() => expect(answered).toEqual([pair.first]))
    render(null, { container })
    openInbox()
    await vi.waitFor(() => expect(decide()?.disabled).toBe(true))
    clock.pass(500)
    decide()!.click()
    expect(answered).toEqual([pair.first])
    deliver()
    await ready(pair.next)
    expect(answered).toEqual([pair.first])
    expect(container.querySelector('[data-testid="inbox-over"]')).toBeNull()
  })

  it('does not move the new session when a receipt for the same key arrives', async () => {
    const clock = stillClock()
    let deliver!: () => void
    const reply = new Promise<void>((resolve) => { deliver = resolve })
    const pair = waitingPairs[0]
    const first = openWaitingPair(pair, reply)
    await first.ready(pair.first)
    clock.pass(500)
    first.decide()!.click()
    await vi.waitFor(() => expect(first.answered).toEqual([pair.first]))
    render(null, { container })
    act(() => { bumpSessionEpoch() })
    const second = openWaitingPair(pair)
    await second.ready(pair.first)
    deliver()
    await flushUi()
    await second.ready(pair.first)
    expect(second.answered).toEqual([])
  })

  it('leaves a decided item behind when the reader has opened the audit list', async () => {
    const clock = stillClock()
    const pair = waitingPairs[0]
    const { ready, decide, openInbox, answered } = openWaitingPair(pair)
    await ready(pair.first)
    clock.pass(500)
    decide()!.click()
    const chip = (label: string) => [...container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((button) => button.textContent?.includes(label))
    chip('24시간 결정')!.click()
    await vi.waitFor(() => expect(chip('도구 승인')?.textContent).toContain('1'))
    render(null, { container })
    openInbox()
    await ready(pair.next)
    expect(answered).toEqual([pair.first])
  })

  it.each(waitingPairs)('a second press does not answer the $kind request that took the place of the answered one', async (pair) => {
    const clock = stillClock()
    const { first, next } = pair
    const { answered, decide, ready } = openWaitingPair(pair)
    const toastsBefore = shellToasts.value.map((toast) => toast.id)
    const refusals = () => shellToasts.value
      .filter((toast) => !toastsBefore.includes(toast.id) && toast.message.includes('누른 것을 받지 않았습니다')).length
    await ready(first)
    clock.pass(500)

    decide()!.click()
    await ready(next)
    clock.pass(499)
    decide()!.click()
    await flushUi(5)
    expect(answered).toEqual([first])
    expect(refusals()).toBe(1)

    // A held Enter presses the button again and again.
    expect(fireEvent.keyDown(decide()!, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(decide()!, { key: 'Enter' })).toBe(true)

    clock.pass(1)
    decide()!.click()
    await vi.waitFor(() => expect(answered).toEqual([first, next]))
  })

  it.each(waitingPairs)('takes an answer to a $kind request while its list is read again', async (pair) => {
    const clock = stillClock()
    const { answered, decide, ready, holdReads } = openWaitingPair(pair)
    await ready(pair.first)
    holdReads()
    await rereadScreen()
    clock.pass(500)
    decide()!.click()
    await vi.waitFor(() => expect(answered).toEqual([pair.first]))
  })

  it.each(['same', 'reopened'] as const)('keeps the next answer unsent in the %s Inbox', async (where) => {
    let arrive!: () => void
    const receipt = new Promise<void>((resolve) => { arrive = resolve })
    const clock = stillClock()
    const answered: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/keepers/ask-answer' && init?.method === 'POST') {
        const id = String((JSON.parse(String(init.body)) as Record<string, unknown>).ask_id)
        answered.push(id)
        if (where === 'reopened') await receipt
        return jsonResponse(answerReceipt(JSON.parse(String(init.body))))
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return jsonResponse({
          data: gqlKeeperAsksListData(['ask-a', 'ask-b'].filter((id) => !answered.includes(id)).map((id, index) => gqlKeeperAskFromRest({
            ask_id: id, keeper: 'sangsu', revision: `rev-${id}`, asked_at: `2026-11-24T05:3${index}:00Z`, resolution: { state: 'open' },
            questions: [{
              question_id: 'pick', header: `Header ${id}`, prompt: 'Which?', mode: 'single',
              choices: [{ choice_id: 'yes', label: `Yes ${id}`, description: null }], free_text: { allowed: false, hint: null },
            }],
          }))),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    const openInbox = () => render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    openInbox()
    const press = async (selector: string, text: string) => {
      const target = () => [...container.querySelectorAll<HTMLButtonElement>(selector)].find((button) => button.textContent?.includes(text))
      await vi.waitFor(() => expect(target()).toBeDefined())
      target()!.click()
      await flushUi()
    }
    const shownAsk = () => container.querySelector('.md-detail .tla')?.getAttribute('data-request-id')
    for (const id of ['ask-b', 'ask-a']) {
      await press('.wk-row-btn', `Header ${id}`)
      await press('.md-detail button', `Yes ${id}`)
    }
    clock.pass(500)

    await press('.md-detail button', '답변 제출')
    if (where === 'reopened') {
      await vi.waitFor(() => expect(answered).toEqual(['ask-a']))
      render(null, { container })
      openInbox()
      await flushUi()
      arrive()
    }
    await vi.waitFor(() => expect(shownAsk()).toBe('ask-b'))
    await press('.md-detail button', '답변 제출')
    expect(answered).toEqual(['ask-a'])

    clock.pass(500)
    await press('.md-detail button', '답변 제출')
    await vi.waitFor(() => expect(answered).toEqual(['ask-a', 'ask-b']))
  })

  it('opens the request the viewer left, and puts no other in place of one answered elsewhere', async () => {
    const clock = stillClock()
    let waiting = ['tool-a', 'tool-b', 'tool-c']
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST' && url === '/api/v1/keepers/tool-approval') {
        const answered = (JSON.parse(String(init.body)) as Record<string, unknown>).approval_id
        waiting = waiting.filter((id) => id !== answered)
        return jsonResponse(toolReceipt(JSON.parse(String(init.body))))
      }
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData(waiting.map((id) => ({
            approvalId: id, toolCallId: `call-${id}`, keeperName: 'sangsu', tool: id, askedAt: 1_700_000_000 + id.charCodeAt(5),
          }))),
        })
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    const open = async (path: string = ROUTE.workInbox) => {
      navigate(path)
      const { entityId } = currentRoute.value
      render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" entityId=${entityId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await flushUi()
    }
    const reread = async (left: string[]) => {
      waiting = left
      await rereadScreen()
    }
    const pick = async (id: string) => {
      ;[...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')].find((button) => button.textContent?.includes(id))!.click()
      await flushUi()
    }
    const heading = () => container.querySelector('.md-detail .wk-heading')?.textContent ?? null
    const over = () => container.querySelector('[data-testid="inbox-over"]')
    const approve = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')].find((button) => button.textContent?.trim() === '승인')

    await open()
    expect(heading()).toBe('tool-a')
    await pick('tool-b')
    render(null, { container })
    await open()
    expect(heading()).toBe('tool-b')

    // A link opens another request, and that is the one to come back to.
    render(null, { container })
    await open(inboxItemPath('tool_approval', 'tool-c'))
    expect(heading()).toBe('tool-c')
    await open()
    expect(heading()).toBe('tool-c')
    await open(inboxItemPath('tool_approval', 'tool-c'))
    render(null, { container })
    await open()
    expect(heading()).toBe('tool-c')

    await open(inboxItemPath('tool_approval', 'tool-c'))
    await reread(['tool-a', 'tool-b'])
    expect(heading()).toBe('tool-c')
    expect(over()).not.toBeNull()
    render(null, { container })
    await open()
    expect(heading()).toBe('tool-c')
    expect(over()).not.toBeNull()

    await reread(['tool-a', 'tool-b', 'tool-c'])
    expect(over()).toBeNull()
    await pick('tool-b')

    // Somebody else answers it while it is open.
    await reread(['tool-a', 'tool-c'])
    expect(heading()).toBe('tool-b')
    expect(approve()).toBeUndefined()
    expect(over()).not.toBeNull()
    await pick('tool-c')
    expect(over()).toBeNull()
    expect(heading()).toBe('tool-c')

    // A request answered from a link can return under the same key.
    await open(inboxItemPath('tool_approval', 'tool-c'))
    clock.pass(500)
    approve()!.click()
    await vi.waitFor(() => expect(heading()).toBeNull())
    await reread(['tool-a', 'tool-c'])
    expect(heading()).toBe('tool-c')
    await open()
    expect(heading()).toBe('tool-c')
    expect(over()).toBeNull()

    // The same while the Inbox is closed.
    render(null, { container })
    waiting = ['tool-a']
    resourceCache.clearAll()
    await open()
    expect(heading()).toBe('tool-c')
    expect(over()).not.toBeNull()
  })

  it('lists an ask\'s short choices as rows on a phone and as chips on a wide screen', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return jsonResponse({
          data: gqlKeeperAsksListData([gqlKeeperAskFromRest({
            ask_id: 'ask-short-1',
            keeper: 'sangsu',
            asked_at: 1_700_000_000,
            questions: [{
              question_id: 'q1', header: 'Release', prompt: 'Publish?', mode: 'single',
              choices: [
                { choice_id: 'yes', label: '발행 승인', description: null },
                { choice_id: 'hold', label: '보류', description: null },
              ],
            }],
          })]),
        })
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData([]) })
      if (isDashboardGateRead(url)) return jsonResponse({ data: gqlDashboardGateData() })
      return jsonResponse({ goals: [] })
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi()
    const cards = () => [...container.querySelectorAll('.md-detail .wk-ask-choice-card')]
    expect(cards()).toHaveLength(0)
    expect([...container.querySelectorAll('.md-detail .wk-chips > .wk-chip')].map((chip) => chip.textContent?.trim()))
      .toEqual(['발행 승인', '보류'])
    const width = viewportWidth.value
    try {
      await act(async () => { viewportWidth.value = 428 })
      expect(cards().map((card) => card.textContent?.trim())).toEqual(['발행 승인', '보류'])
      cards()[1]!.querySelector<HTMLButtonElement>('button')!.click()
      await flushUi()
      expect(cards().map((card) => card.getAttribute('data-selected'))).toEqual(['false', 'true'])
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  function goalsFetch(tree: readonly { id: string; title: string; phase: 'EXECUTING' | 'COMPLETED' }[]) {
    return vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) {
        return gqlGoals(
          tree.map((goal) =>
            gqlGoal({
              id: goal.id,
              title: goal.title,
              phase: goal.phase,
              priority: 1,
              condition: 'All checks pass',
              procedure: 'Run vitest',
            }),
          ),
        )
      }
      return jsonResponse({})
    }) as typeof fetch
  }

  // The tab opens on the Goals not finished yet. With nothing chosen, the
  // detail shows a row the list shows: the first Goal of the read is one the
  // filter leaves out.
  it('Goals opens on the unfinished ones and with nothing chosen shows the first row the list shows', async () => {
    globalThis.fetch = goalsFetch([
      { id: 'goal-done', title: 'Finished goal', phase: 'COMPLETED' },
      { id: 'goal-open', title: 'Goal under way', phase: 'EXECUTING' },
    ])
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(4)

    const list = container.querySelector('[aria-label="목표 목록"]')!.textContent
    expect(list).toContain('Goal under way')
    expect(list).not.toContain('Finished goal')
    const detail = container.querySelector('.md-detail')!.textContent
    expect(detail).toContain('Goal under way')
    expect(detail).not.toContain('Finished goal')
  })

  it('Goals says the filter left none when Goals were read, and that there are none when none were', async () => {
    globalThis.fetch = goalsFetch([{ id: 'goal-done', title: 'Finished goal', phase: 'COMPLETED' }])
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(4)

    expect(container.textContent).toContain('읽은 목표 1건 중 조건에 맞는 것이 없습니다.')
    expect(container.textContent).not.toContain('표시할 목표가 없습니다.')
    container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-filter"]')!.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-ALL"]')!.click()
    await flushUi(3)
    expect(container.querySelector('[aria-label="목표 목록"]')!.textContent).toContain('Finished goal')

    render(null, { container })
    resourceCache.clearAll()
    globalThis.fetch = goalsFetch([])
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(4)
    expect(container.textContent).toContain('표시할 목표가 없습니다.')
    expect(container.textContent).not.toContain('조건에 맞는 것이 없습니다.')
  })

  it('uses PopoverMenu for Goals phase filter and secondary detail actions, and collapses 0-hold Candle diagnostics by default', async () => {
    const onNavigate = vi.fn()
    const onInspect = vi.fn()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (isCandleTabLedgerRead(input, init)) {
        return jsonResponse({
          data: gqlCandleLedgerReady({
            totalEvents: 1,
            supply: {
              issuedMilli: '1000',
              burnedMilli: '0',
              circulatingMilli: '1000',
              totalSupplyMilli: '1000',
              activeKeepers: 1,
            },
          }),
        })
      }
      if (url.startsWith('/graphql')) {
        return gqlGoals([
          gqlGoal({
            id: 'goal-ux-1',
            title: 'Ship UX Polish',
            priority: 1,
            phase: 'EXECUTING',
            condition: 'All checks pass',
            procedure: 'Run vitest',
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${onNavigate} onInspect=${onInspect} />`, { container })
    await flushUi(3)

    // Phase filter uses PopoverMenu with menuitemradio options
    const phaseTrigger = container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-filter"]')!
    expect(phaseTrigger.textContent).toContain('단계: 끝나지 않음 (1)')
    phaseTrigger.click()
    await flushUi()
    const execItem = container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-Executing"]')!
    expect(execItem.getAttribute('role')).toBe('menuitemradio')
    execItem.click()
    await flushUi()
    expect(phaseTrigger.textContent).toContain('단계: 실행 중 (1)')

    // Secondary Goal detail actions folded into ⋯ PopoverMenu
    const actionsTrigger = container.querySelector<HTMLButtonElement>('[data-testid="goal-detail-actions"]')!
    actionsTrigger.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="goal-action-candle"]')!.click()
    expect(onNavigate).toHaveBeenCalledWith('/work/candle/goal-ux-1')

    // 0-hold Candle diagnostics defaults collapsed
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="candle" onNavigate=${onNavigate} onInspect=${onInspect} />`, { container })
    await flushUi(3)
    const diagDisclosure = container.querySelector<HTMLDetailsElement>('[data-testid="candle-diagnostics-disclosure"]')
    expect(diagDisclosure).not.toBeNull()
    expect(diagDisclosure?.open).toBe(false)
  })

  it('distinguishes current proven, stale historical, and default-expanded refuted Goal verification evidence disclosures', async () => {
    const makeCriterion = (revision: string, title: string) => ({
      revision,
      title,
      measure: { __typename: 'GoalDoneWhenMeasure', condition: 'All checks pass' },
      procedure: 'Run verification suite',
    })
    const makeVerdict = (overrides: {
      revision: string
      title: string
      evidence: string
      actor: string
    }) => ({
      requestId: `vr-${overrides.revision}`,
      verificationRunId: `vrun-${overrides.revision}`,
      verificationRun: { __typename: 'GoalVerificationReviewRunUnavailable', reason: 'ABSENT' },
      criterion: makeCriterion(overrides.revision, overrides.title),
      actor: overrides.actor,
      evidence: { __typename: 'EvidenceUnresolvable', reference: overrides.evidence },
      recordedAt: '2026-11-26T06:00:00Z',
    })

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) {
        return gqlGoals([
          gqlGoal({
            id: 'goal-proven-1',
            title: 'Current Proven Goal',
            priority: 1,
            phase: 'COMPLETED',
            condition: 'All checks pass',
            procedure: 'Run verification suite',
            verification: {
              __typename: 'GoalVerificationRecord',
              goalId: 'goal-proven-1',
              completion: {
                __typename: 'GoalHumanConfirmed',
                operatorId: 'operator',
                confirmedAt: '2026-11-26T06:02:00Z',
                timing: {
                  __typename: 'GoalConfirmationCompletedTiming',
                  creationToProofSeconds: 1800,
                  proofToConfirmationSeconds: 120,
                },
                verdict: makeVerdict({
                  revision: 'crev-1',
                  title: 'Current Proven Goal',
                  evidence: 'Current proven evidence details',
                  actor: 'verifier-alpha',
                }),
              },
            },
          }),
          gqlGoal({
            id: 'goal-stale-1',
            title: 'Stale Proof Goal',
            priority: 2,
            phase: 'EXECUTING',
            condition: 'All checks pass',
            procedure: 'Run verification suite',
            verification: {
              __typename: 'GoalVerificationRecord',
              goalId: 'goal-stale-1',
              completion: {
                __typename: 'GoalStaleCriterion',
                historicalCompletion: {
                  __typename: 'GoalHistoricalProofProven',
                  verdict: makeVerdict({
                    revision: 'crev-old',
                    title: 'Stale Proof Goal',
                    evidence: 'Prior criterion evidence body',
                    actor: 'verifier-beta',
                  }),
                },
              },
            },
          }),
          gqlGoal({
            id: 'goal-refuted-1',
            title: 'Refuted Proof Goal',
            priority: 1,
            phase: 'EXECUTING',
            condition: 'All checks pass',
            procedure: 'Run verification suite',
            verification: {
              __typename: 'GoalVerificationRecord',
              goalId: 'goal-refuted-1',
              completion: {
                __typename: 'GoalProofRefuted',
                reason: 'Regression in p95 latency (240ms exceeded 200ms threshold)',
                verdict: makeVerdict({
                  revision: 'crev-3',
                  title: 'Refuted Proof Goal',
                  evidence: 'Latency benchmark trace',
                  actor: 'verifier-gamma',
                }),
              },
            },
          }),
          gqlGoal({
            id: 'goal-awaiting',
            title: 'Awaiting Operator Goal',
            phase: 'AWAITING_CONFIRMATION',
            priority: 4,
            verification: {
              __typename: 'GoalVerificationRecord',
              goalId: 'goal-awaiting',
              completion: {
                __typename: 'GoalProofProven',
                timing: {
                  __typename: 'GoalConfirmationAwaitingTiming',
                  creationToProofSeconds: 0,
                  provenAt: '2026-11-26T06:00:00Z',
                },
                verdict: makeVerdict({
                  revision: 'crev-4',
                  title: 'Awaiting Operator Goal',
                  evidence: 'Waiting for the operator',
                  actor: 'verifier',
                }),
              },
            },
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(4)

    // The tab opens on the Goals not finished yet: the Completed one is out of
    // the list until All is chosen.
    const goalRow = (title: string) => [...container.querySelectorAll<HTMLButtonElement>('button.wk-goal-row')]
      .find((b) => b.textContent?.includes(title))
    expect(goalRow('Current Proven Goal')).toBeUndefined()
    expect(goalRow('Stale Proof Goal')).toBeDefined()
    container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-filter"]')!.click()
    await flushUi()
    container.querySelector<HTMLButtonElement>('[data-testid="goals-phase-ALL"]')!.click()
    await flushUi(3)
    goalRow('Current Proven Goal')!.click()
    await flushUi(3)

    // 1. Current proven: uses "검증 증거" (not "이전") and stays collapsed by default
    const provenDisclosure = container.querySelector<HTMLDetailsElement>('[data-testid="goal-verification-evidence-disclosure"]')
    expect(provenDisclosure).not.toBeNull()
    expect(provenDisclosure?.open).toBe(false)
    const provenSummary = provenDisclosure?.querySelector('summary')?.textContent ?? ''
    expect(provenSummary).toContain('검증 증거')
    expect(provenSummary).not.toContain('이전')
    const timingRows = [...container.querySelectorAll('.wk-kv')].map(row => row.textContent?.replace(/\s+/g, ''))
    expect(timingRows).toContain('생성부터증명까지30분')
    expect(timingRows).toContain('증명후운영자확인까지2분')

    // 2. Stale historical proof: explicitly labeled "이전 기준 검증 기록" and collapsed by default
    const staleRow = [...container.querySelectorAll<HTMLButtonElement>('button.wk-goal-row')]
      .find((b) => b.textContent?.includes('Stale Proof Goal'))!
    staleRow.click()
    await flushUi(3)
    const staleDisclosure = container.querySelector<HTMLDetailsElement>('[data-testid="goal-verification-evidence-disclosure"]')
    expect(staleDisclosure).not.toBeNull()
    expect(staleDisclosure?.open).toBe(false)
    expect(staleDisclosure?.querySelector('summary')?.textContent).toContain('이전 기준 검증 기록')
    expect(container.textContent).not.toContain('증명 후 운영자 확인까지')

    // 3. Refuted proof: labeled "검증 반증 사유", defaults expanded (open=true) showing proof.reason immediately
    const refutedRow = [...container.querySelectorAll<HTMLButtonElement>('button.wk-goal-row')]
      .find((b) => b.textContent?.includes('Refuted Proof Goal'))!
    refutedRow.click()
    await flushUi(3)
    const refutedDisclosure = container.querySelector<HTMLDetailsElement>('[data-testid="goal-verification-evidence-disclosure"]')
    expect(refutedDisclosure).not.toBeNull()
    expect(refutedDisclosure?.open).toBe(true)
    const refutedSummary = refutedDisclosure?.querySelector('summary')?.textContent ?? ''
    expect(refutedSummary).toContain('검증 반증 사유')
    expect(refutedSummary).not.toContain('이전')
    expect(refutedDisclosure?.textContent).toContain('Regression in p95 latency (240ms exceeded 200ms threshold)')

    const awaitingRow = [...container.querySelectorAll<HTMLButtonElement>('button.wk-goal-row')]
      .find(button => button.textContent?.includes('Awaiting Operator Goal'))!
    awaitingRow.click()
    await flushUi(3)
    const provenAt = [...container.querySelectorAll('.wk-kv')]
      .find(row => row.textContent?.includes('증명 판정 시각'))
    expect(provenAt?.querySelector('time')?.dateTime).toBe('2026-11-26T06:00:00.000Z')
    expect(container.textContent).not.toContain('증명 후 운영자 확인까지')
  })

  it.each(['initial read', 'Tasks tab', 'unmounted route'] as const)(
    'preserves the schedule refresh owed by a former Keeper queue notice during %s',
    async (phase) => {
      let pageReads = 0
      let historyReads = 0
      let queued = true
      let finishFirstRead: (() => void) | undefined
      const scheduleId = 'schedule-queue-refresh'
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const parsed = parseGraphqlRequest(input, init)
        if (parsed?.op !== 'ScheduledAutomationPageQuery' && parsed?.op !== 'ScheduledAutomationDetailQuery') {
          return jsonResponse({ goals: [], tasks: [] })
        }
        const request = gqlScheduleRequestFromRest({
          schedule_id: scheduleId,
          schedule_instance_id: 'schedule-instance',
          status: 'scheduled',
          payload_keeper_name: 'current-keeper',
          last_wake: { status: 'succeeded', due_at: 1 },
          keeper_reaction_evidence: queued
            ? { projection_status: 'matched_stimulus', keeper_name: 'former-keeper' }
            : {
                projection_status: 'matched_consumed_ack',
                keeper_name: 'former-keeper',
                turn_finished_disposition: 'completed',
              },
          keeper_queue_evidence: { projection_status: queued ? 'matched_pending' : 'matched_terminal_completed' },
        })
        if (parsed.op === 'ScheduledAutomationDetailQuery') {
          historyReads += 1
          return jsonResponse({ data: gqlScheduledAutomationDetailData(request, []) })
        }
        const page = { data: gqlScheduledAutomationPageData([request], { requestCount: 1 }) }
        pageReads += 1
        if (phase === 'initial read' && pageReads === 1) {
          return new Promise<Response>((resolve) => { finishFirstRead = () => resolve(jsonResponse(page)) })
        }
        return jsonResponse(page)
      })

      let events!: ReadableStreamDefaultController<Uint8Array>
      const stream = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
      const observer = startObserverStream({
        autoReconnect: false,
        fetchImpl: async () => new Response(stream, { headers: observerHeaders }),
      })
      const renderTasks = () => render(
        html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      try {
        await flushUi()
        renderTasks()
        await flushUi()
        await openWorkTab('schedules')
        expect(pageReads).toBe(1)
        if (phase !== 'initial read') {
          expect(historyReads).toBe(1)
          expect(container.textContent).toContain('Keeper 대기열 대기')
          if (phase === 'Tasks tab') await openWorkTab('tasks')
          else render(null, { container })
        }

        queued = false
        vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
        events.enqueue(new TextEncoder().encode(
          'data: {"type":"workspace_dataset_changed","dataset":"dashboard_observation",'
            + '"topic":"keeper_queue","scope":["keeper","former-keeper"]}\n\n',
        ))
        await Promise.resolve()
        await Promise.resolve()
        await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()))
        await vi.advanceTimersByTimeAsync(450)
        vi.useRealTimers()
        if (phase !== 'initial read') {
          expect(pageReads).toBe(1)
          expect(historyReads).toBe(1)
          if (phase === 'unmounted route') {
            renderTasks()
            await flushUi()
          }
          await openWorkTab('schedules')
        }
        await flushUi()
        if (phase === 'initial read') {
          // The event's read waits for the first read, which is still out, and
          // starts when it answers.
          expect(pageReads).toBe(1)
          finishFirstRead?.()
          await flushUi()
        }
        expect(pageReads).toBe(2)
        expect(historyReads).toBe(phase === 'initial read' ? 1 : 2)
        await flushUi()
        expect(container.textContent).toContain('턴 완료')
        expect(container.textContent).not.toContain('Keeper 대기열 대기')
      } finally {
        vi.useRealTimers()
        finishFirstRead?.()
        events.close()
        await observer
      }
    },
  )

  describe('workspace materials read', () => {
    // The app loads the read module on demand (`workspace-materials-preload.ts`).
    // Loading it before these tests lets that import settle within a UI
    // flush, so a read it starts is counted at the same point as one started
    // directly.
    beforeAll(async () => {
      await import('../knowledge/artifact-observations')
    })

    function heldMaterialsFetch(tab: 'goals' | 'tasks') {
      let releaseLists!: () => void
      const listsHeld = new Promise<void>((resolve) => { releaseLists = resolve })
      let releaseMaterials!: () => void
      const materialsHeld = new Promise<void>((resolve) => { releaseMaterials = resolve })
      const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const asked = graphqlOperation(url, init)
        if (asked === 'GoalsTabGoalsQuery') {
          await listsHeld
          return gqlGoals([gqlGoal({ id: 'goal-1', title: 'First goal' })])
        }
        if (isGoalsVerificationRead(url, init)) {
          await listsHeld
          return gqlVerificationRequests()
        }
        if (isTasksGql(url)) {
          await listsHeld
          return gqlTasks([gqlTask({ id: 'task-1', title: 'First task', status: 'in_progress' })])
        }
        if (graphqlOperation(url, init) === 'TaskSourcesPlanningQuery') {
          await listsHeld
          return gqlPlanning([])
        }
        if (isPublishedArtifactsRead(url, init)) {
          await materialsHeld
          return jsonResponse({ data: { publishedArtifacts: { __typename: 'PublishedArtifactsListing', publishedArtifacts: [{
            artifactId: 'art-1', url: '/a/art-1', latestRevision: {
              revision: 1, title: 'Linked material', summary: '', format: 'MARKDOWN',
              author: 'keeper', createdAt: '', body: { sha256: 'x', bytes: 1 },
              taskId: tab === 'tasks' ? 'task-1' : null, goalId: tab === 'goals' ? 'goal-1' : null,
            },
          }], diagnostics: [] } } })
        }
        return jsonResponse({})
      })
      globalThis.fetch = fetchMock as typeof fetch
      const countOf = (matches: (url: string, init?: RequestInit) => boolean) => () => fetchMock.mock.calls
        .filter(([input, init]) => matches(String(input), init)).length
      return {
        releaseLists, releaseMaterials,
        materialsReads: countOf(isPublishedArtifactsRead),
        goalListReads: countOf((url, init) => graphqlOperation(url, init) === 'GoalsTabGoalsQuery'),
      }
    }

    function startConnectedStream() {
      let events!: ReadableStreamDefaultController<Uint8Array>
      const body = new ReadableStream<Uint8Array>({ start: (controller) => { events = controller } })
      const observer = startObserverStream({
        autoReconnect: false,
        fetchImpl: async () => new Response(body, { headers: observerHeaders }),
      })
      return async () => {
        events.close()
        await observer
      }
    }

    it.each([
      { name: 'Tasks', tab: 'tasks', stream: 'connected', what: 'reads the workspace materials with its lists', early: 1 },
      { name: 'Tasks', tab: 'tasks', stream: 'offline', what: 'leaves the workspace materials read to the detail', early: 0 },
      { name: 'Goals', tab: 'goals', stream: 'connected', what: 'reads the workspace materials with its lists', early: 1 },
      { name: 'Goals', tab: 'goals', stream: 'offline', what: 'leaves the workspace materials read to the detail', early: 0 },
    ] as const)('$name with the stream $stream $what, and reads them once in all', async ({ tab, stream, early }) => {
      const reads = heldMaterialsFetch(tab)
      const stopStream = stream === 'connected' ? startConnectedStream() : null
      try {
        await flushUi()
        expect(observerConnected.value).toBe(stream === 'connected')
        render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute=${tab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
        await flushUi(4)

        // The tab's lists are still out and no entry is selected.
        expect(container.querySelector('.work-materials')).toBeNull()
        expect(reads.materialsReads()).toBe(early)

        reads.releaseLists()
        await flushUi(8)

        // The detail is up while the materials answer is still out. Its panel
        // joined the read that left with the lists, or started the only one.
        expect(container.querySelector('.md-detail')!.textContent).toContain(tab === 'tasks' ? 'First task' : 'First goal')
        expect(container.querySelector('.work-materials')?.textContent).toContain('자료 불러오는 중')
        expect(reads.materialsReads()).toBe(1)

        reads.releaseMaterials()
        await flushUi(8)

        expect(container.querySelector('.work-material-tabs')?.textContent).toContain('Linked material')
        expect(reads.materialsReads()).toBe(1)
      } finally {
        reads.releaseLists()
        reads.releaseMaterials()
        await stopStream?.()
      }
    })

    it('Tasks leaves the workspace materials read to the detail when the stream drops while the read module loads', async () => {
      const reads = heldMaterialsFetch('tasks')
      const observer = startObserverStream({
        autoReconnect: false,
        fetchImpl: async () => new Response(new ReadableStream<Uint8Array>(), { headers: observerHeaders }),
      })
      try {
        await flushUi()
        expect(observerConnected.value).toBe(true)
        render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
        // The workspace asked for the read module with the stream up. The
        // stream drops before the module arrives, so no read starts early.
        stopObserverStream()
        await flushUi(4)
        expect(reads.materialsReads()).toBe(0)

        reads.releaseLists()
        await flushUi(8)
        expect(container.querySelector('.md-detail')!.textContent).toContain('First task')
        expect(reads.materialsReads()).toBe(1)

        reads.releaseMaterials()
        await flushUi(8)
        expect(container.querySelector('.work-material-tabs')?.textContent).toContain('Linked material')
        expect(reads.materialsReads()).toBe(1)
      } finally {
        reads.releaseLists()
        reads.releaseMaterials()
        stopObserverStream()
        await observer
      }
    })

    it.each([
      { stream: 'connected', what: 'starts the workspace materials read with its lists', early: 1 },
      { stream: 'offline', what: 'leaves the workspace materials read to the detail', early: 0 },
    ] as const)('Goals opened by a navigation with the stream $stream $what, and reads them once in all', async ({ stream, early }) => {
      const reads = heldMaterialsFetch('goals')
      const stopStream = stream === 'connected' ? startConnectedStream() : null
      try {
        await flushUi()
        expect(observerConnected.value).toBe(stream === 'connected')

        void preloadWorkSubroute('goals')
        await flushUi(4)

        // Nothing is rendered yet. The navigation started the Goals lists, and
        // the materials read only while the stream is up.
        expect(reads.goalListReads()).toBe(1)
        expect(reads.materialsReads()).toBe(early)

        render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
        reads.releaseLists()
        await flushUi(8)
        expect(container.querySelector('.md-detail')!.textContent).toContain('First goal')
        expect(container.querySelector('.work-materials')?.textContent).toContain('자료 불러오는 중')
        expect(reads.materialsReads()).toBe(1)

        reads.releaseMaterials()
        await flushUi(8)
        expect(container.querySelector('.work-material-tabs')?.textContent).toContain('Linked material')
        expect(reads.materialsReads()).toBe(1)
      } finally {
        reads.releaseLists()
        reads.releaseMaterials()
        await stopStream?.()
      }
    })
  })

  it('opens a Task, returns to its list and opens a schedule on a phone', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isPublishedArtifactsRead(url, init)) return gqlPublishedArtifacts()
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-1', title: 'First task', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url, init)) return gqlVerificationRequests()
      const nightlyReq = gqlScheduleRequestFromRest({
        schedule_id: 'sched-1',
        status: 'pending',
        payload_keeper_name: 'sangsu',
        payload_summary: 'Nightly run',
        due_at: 1795478400,
        due_at_iso: '2026-11-24T00:00:00Z',
      })
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationPageData([nightlyReq], { requestCount: 1, truncated: false }) })
      }
      if (isScheduledAutomationDetailRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationDetailData(nightlyReq) })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    const view = within(container)
    const active = (name: string) => view.getByRole('button', { name, pressed: true })
    const width = viewportWidth.value
    try {
      await act(async () => {
        viewportWidth.value = 390
        renderWorkTab('tasks')
      })
      // The first item is already selected. Picking it must still open the detail.
      const tasks = within(await view.findByRole('region', { name: 'Task 목록' }))
      const task = await tasks.findByRole('button', { name: /First task/ })
      expect(active('Task 목록')).toBeTruthy()
      fireEvent.click(task)
      expect(active('Task 상세')).toBeTruthy()
      expect(view.getByRole('heading', { level: 2, name: 'First task' })).toBeTruthy()
      fireEvent.click(view.getByRole('button', { name: 'Task 목록' }))
      expect(active('Task 목록')).toBeTruthy()

      await act(async () => { renderWorkTab('schedules') })
      const schedules = within(await view.findByRole('region', { name: '예약 목록' }))
      const schedule = await schedules.findByRole('button', { name: /Nightly run/ })
      expect(active('예약 목록')).toBeTruthy()
      fireEvent.click(schedule)
      expect(active('예약 상세')).toBeTruthy()
    } finally {
      await act(async () => { viewportWidth.value = width })
    }
  })

  it('Tasks menu filters Done and Cancelled separately and shows their individual counts', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-done', title: 'Finished task', status: 'done', priority: 1, goalId: null }),
          gqlTask({ id: 'task-cancelled', title: 'Stopped task', status: 'cancelled', priority: 1, goalId: null }),
        ])
      }
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationPageData([], { requestCount: 0, truncated: false }) })
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    await pickTasksFilter('done')
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).toContain('Finished task')
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).not.toContain('Stopped task')
    expect(container.querySelector<HTMLSelectElement>('[data-testid="tasks-status-filter"]')?.selectedOptions[0]?.textContent).toContain('(1)')

    await pickTasksFilter('cancelled')
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).toContain('Stopped task')
    expect(container.querySelector('[aria-label="Task 목록"]')?.textContent).not.toContain('Finished task')
    expect(container.querySelector<HTMLSelectElement>('[data-testid="tasks-status-filter"]')?.selectedOptions[0]?.textContent).toContain('(1)')
  })

  it('Tasks lists work in flight longest first and shows on each row how long it has been in its state', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const minutesAgo = (minutes: number): string => new Date(Date.now() - minutes * 60_000).toISOString()
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-untimed', title: 'Claimed with no time', status: 'claimed', priority: 1, goalId: null }),
          gqlTask({ id: 'task-recent', title: 'Started five minutes ago', status: 'in_progress', priority: 1, goalId: null, lastTransitionAt: minutesAgo(5) }),
          gqlTask({ id: 'task-todo', title: 'Not in flight', status: 'todo', priority: 1, goalId: null, lastTransitionAt: minutesAgo(900) }),
          gqlTask({ id: 'task-oldest', title: 'Started two hours ago', status: 'in_progress', priority: 1, goalId: null, lastTransitionAt: minutesAgo(120) }),
          gqlTask({ id: 'task-middle', title: 'Claimed forty minutes ago', status: 'claimed', priority: 1, goalId: null, lastTransitionAt: minutesAgo(40) }),
        ])
      }
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationPageData([], { requestCount: 0, truncated: false }) })
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    // The tab opens on Active; the first view checked here is All.
    await pickTasksFilter('all')
    const rows = () => [...container.querySelectorAll('[aria-label="Task 목록"] .wk-row-btn')]
    const titles = () => rows().map((row) => row.querySelector('.wk-row-title')?.textContent)
    const ages = () => rows().map((row) => row.querySelector('[data-testid="task-row-state-age"]')?.textContent ?? null)

    // The unfiltered list keeps the order the server sent.
    expect(titles()).toEqual([
      'Claimed with no time',
      'Started five minutes ago',
      'Not in flight',
      'Started two hours ago',
      'Claimed forty minutes ago',
    ])
    expect(ages()).toEqual([null, '5분', '15시간', '2시간', '40분'])

    await pickTasksFilter('active')
    expect(titles()).toEqual([
      'Started two hours ago',
      'Claimed forty minutes ago',
      'Started five minutes ago',
      'Claimed with no time',
    ])
    expect(ages()).toEqual(['2시간', '40분', '5분', null])
    expect(rows()[0]?.querySelector('[data-testid="task-row-state-age"]')?.getAttribute('title')).toBe('진행 중 2시간')
    expect(rows()[1]?.querySelector('[data-testid="task-row-state-age"]')?.getAttribute('title')).toBe('배정된 지 40분')
  })

  it('Tasks marks a Task whose rejection nobody has answered, counts it from the rejection, and lists those under their own filter', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const minutesAgo = (minutes: number): string => new Date(Date.now() - minutes * 60_000).toISOString()
    const rejectedAt = (minutes: number, delivery: 'AWAITING_DELIVERY' | 'DELIVERED') => ({
      committedAt: minutesAgo(minutes),
      delivery,
    })
    const executionRows = [
      gqlTask({ id: 'task-plain', title: 'Under way', status: 'in_progress', priority: 1, goalId: null, lastTransitionAt: minutesAgo(30), unansweredRejection: null }),
      gqlTask({ id: 'task-hour', title: 'Rejected an hour ago', status: 'in_progress', priority: 1, goalId: null, lastTransitionAt: minutesAgo(3000), unansweredRejection: rejectedAt(60, 'DELIVERED') }),
      gqlTask({ id: 'task-day', title: 'Rejected a day ago', status: 'in_progress', priority: 1, goalId: null, lastTransitionAt: minutesAgo(5000), unansweredRejection: rejectedAt(1440, 'AWAITING_DELIVERY') }),
    ]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) return gqlTasks(executionRows)
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationPageData([], { requestCount: 0, truncated: false }) })
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    // The Pulse row for unanswered rejections opens the tab on this route.
    navigate('/work/tasks?view=rejected')
    try {
      render(
        html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      await flushUi(4)
      const rows = () => [...container.querySelectorAll('[aria-label="Task 목록"] .wk-row-btn')]
      const titles = () => rows().map((row) => row.querySelector('.wk-row-title')?.textContent)
      const badges = () => rows().map((row) => row.querySelector('[data-testid="task-row-rejected"]')?.textContent ?? null)
      const ageTitles = () => rows().map((row) => row.querySelector('[data-testid="task-row-state-age"]')?.getAttribute('title') ?? null)
      const filter = container.querySelector<HTMLSelectElement>('[data-testid="tasks-status-filter"]')

      expect(filter?.value).toBe('rejected')
      expect(filter?.selectedOptions[0]?.textContent).toContain('반려됨 (2)')
      expect(titles()).toEqual(['Rejected a day ago', 'Rejected an hour ago'])
      expect(badges()).toEqual(['반려됨', '반려됨'])
      expect(ageTitles()).toEqual(['반려된 지 1일 · 아직 전달 안 됨', '반려된 지 1시간 · 재제출 없음'])

      await pickTasksFilter('all')
      expect(titles()).toEqual(['Under way', 'Rejected an hour ago', 'Rejected a day ago'])
      expect(badges()).toEqual([null, '반려됨', '반려됨'])
      expect(ageTitles()).toEqual(['진행 중 30분', '반려된 지 1시간 · 재제출 없음', '반려된 지 1일 · 아직 전달 안 됨'])
    } finally {
      navigate('/work/tasks')
    }
  })

  it('keeps the detail pane unavailable on an empty schedule tab', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-1', title: 'First task', status: 'awaiting_verification', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (isScheduledAutomationPageRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationPageData([], { requestCount: 0, truncated: false }) })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    await pickTasksFilter('all')
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')
    const detailSwitch = () => container.querySelectorAll<HTMLButtonElement>('.md-switch-btn')[1]!

    // A task is selected on load: its detail is one press away.
    expect(detailSwitch().disabled).toBe(false)
    detailSwitch().click()
    await flushUi(2)
    expect(shownPane()).toBe('detail')

    // No schedule is there to select: the list, and nothing to switch to.
    await openWorkTab('schedules')
    expect(shownPane()).toBe('master')
    expect(detailSwitch().disabled).toBe(true)

    // Going back to Tasks starts on its list.
    await openWorkTab('tasks')
    await pickTasksFilter('all')
    expect(shownPane()).toBe('master')
    expect(detailSwitch().disabled).toBe(false)
  })

  it('Tasks keeps the list for a link while its tasks are on their way, and when they cannot be read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    // Both sources of the task list answer late, and with an error.
    let answer!: () => void
    const answered = new Promise<void>((resolve) => { answer = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql') || url.startsWith('/api/v1/dashboard/execution')) {
        await answered
        return jsonResponse({ error: 'task store unavailable' }, 500)
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-2" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    const shownPane = () => container.querySelector('.md-split')!.getAttribute('data-pane')

    // Still on its way: the pane that says so, not an empty detail.
    expect(shownPane()).toBe('master')
    expect(container.querySelector('.md-master [role="status"]')?.textContent).toContain('불러오는 중…')

    answer()
    await flushUi(4)
    expect(shownPane()).toBe('master')
    expect(container.querySelector('.md-master [role="alert"]')).not.toBeNull()
  })

  it('Tasks opens on the detail for a link to one task', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-1', title: 'First task', status: 'awaiting_verification', assignee: 'sangsu', priority: 1, goalId: null }),
          gqlTask({ id: 'task-2', title: 'Linked task', status: 'awaiting_verification', assignee: 'sangsu', priority: 2, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-2" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Linked task')
  })

  it('Goals opens on the detail for a link to one goal', async () => {
    const goal = (id: string, title: string) =>
      gqlGoal({
        id,
        title,
        phase: 'EXECUTING',
        priority: 1,
        condition: 'The tests pass',
        procedure: 'Run the tests',
        criterionRevision: 'crev-1',
        criterionReview: { __typename: 'GoalCriterionReviewViable', reason: 'Concrete' },
      })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) {
        return gqlGoals([goal('goal-1', 'First goal'), goal('goal-2', 'Linked goal')])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-2" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    expect(container.querySelector('.md-detail')!.textContent).toContain('Linked goal')
  })

  /** The list reads hold `task-1` only; every other id goes to the inspection read. */
  const taskWorkspace = { base_path: '/ws/masc', masc_root: '/ws/masc/.masc' }
  function taskLinkFetch(inspection: () => Response, other?: (url: string) => Response | undefined) {
    return vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws/masc')
      const url = String(input)
      const answered = other?.(url)
      if (answered) return answered
      if (isTaskInspectionGql(url)) return inspection()
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-1', title: 'First task', status: 'awaiting_verification', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    })
  }

  function isTaskInspectionGql(url: string): boolean {
    return graphqlOperation(url) === 'TaskInspectionQuery'
  }

  const INSPECTION_TYPENAMES = {
    backlog: 'TaskInspectionBacklog',
    archive: 'TaskInspectionArchive',
    deletion_recorded: 'TaskInspectionDeletionRecorded',
    not_observed: 'TaskInspectionNotObserved',
  } as const

  /** The `Query.taskInspection` answer for `taskId`. */
  function taskInspectionResponse(
    taskId: string,
    observation: keyof typeof INSPECTION_TYPENAMES,
    fields: Record<string, unknown> = {},
  ): Response {
    return jsonResponse({ data: { taskInspection: { __typename: INSPECTION_TYPENAMES[observation], taskId, ...fields } } })
  }

  /** What the server answers when it cannot read the backlog or the archive. */
  function taskInspectionUnavailable(): Response {
    return jsonResponse({ data: { taskInspection: { __typename: 'TaskInspectionUnavailable', detail: 'task detail unavailable' } } })
  }

  /** The id each inspection read asked for, in order. */
  function inspectedIds(fetchMock: ReturnType<typeof taskLinkFetch>): unknown[] {
    return fetchMock.mock.calls
      .map(([input]) => String(input))
      .filter(isTaskInspectionGql)
      .map((url) => {
        const variables: unknown = JSON.parse(new URL(url, 'http://localhost').searchParams.get('variables') ?? 'null')
        return typeof variables === 'object' && variables !== null && 'taskId' in variables ? variables.taskId : undefined
      })
  }

  function requestedUrls(fetchMock: ReturnType<typeof taskLinkFetch>, prefix: string): string[] {
    return fetchMock.mock.calls.map(([input]) => String(input)).filter((url) => url.startsWith(prefix))
  }

  function detailButtonNames(): (string | undefined)[] {
    return Array.from(container.querySelectorAll('.md-detail button'), (button) => button.textContent?.trim())
  }

  it('Tasks says a linked task is in neither the list nor the archive, and shows no other task in its place', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = taskLinkFetch(() => taskInspectionResponse('task-gone', 'not_observed'))
    globalThis.fetch = fetchMock as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    const detail = container.querySelector('.md-detail')!
    expect(detail.querySelector('[data-testid="task-not-observed"]')?.textContent?.replace(/\s+/g, ' ').trim())
      .toBe('Task(task-gone)는 현재 목록과 보관함 어디에도 없습니다.')
    expect(detail.textContent).not.toContain('First task')
    expect(container.querySelectorAll('.wk-row-btn[data-selected="true"]')).toHaveLength(0)
    expect(inspectedIds(fetchMock)).toEqual(['task-gone'])

    // The list is still the reader's: a row picked from it is shown. The row
    // awaits verification, which the Active chip the tab opens on leaves out.
    await pickTasksFilter('all')
    ;[...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((button) => button.textContent?.includes('First task'))!.click()
    await flushUi(4)
    expect(container.querySelector('.md-detail')!.textContent).toContain('First task')
    expect(container.querySelector('[data-testid="task-not-observed"]')).toBeNull()
  })

  // The archive pass moves finished tasks only. An unfinished row in the
  // archive is one an earlier build stranded there, and the backlog controls
  // would not reach it either.
  it.each(['done', 'todo', 'claimed', 'in_progress'] as const)('Tasks reads a linked %s task out of the archive and shows it without the backlog controls', async (status) => {
    const viewer = makeSignedInSession({ role: 'admin' })
    authSession.value = viewer
    const fetchMock = taskLinkFetch(
      () => taskInspectionResponse('task-old', 'archive', {
        // The viewer holds it, so only the archive can hide Start and Release.
        task: gqlTask({ id: 'task-old', title: 'Archived task', status, assignee: viewer.accountId, priority: 2, goalId: null }),
      }),
      (url) => parseGraphqlRequest(url)?.op === 'TaskHistorySectionQuery'
        ? jsonResponse(gqlTaskHistoryFirstRead('task-old', gqlTaskHistoryPage([{ older: 0, event: { type: 'step-1' } }]), 'TaskInspectionArchive'))
        : undefined,
    )
    globalThis.fetch = fetchMock as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    const detail = container.querySelector('.md-detail')!
    expect(detail.textContent).toContain('Archived task')
    expect(detail.textContent).not.toContain('First task')
    expect(detail.querySelector('details[aria-label="작업 계획"]')).not.toBeNull()
    expect(detail.querySelector('[data-testid="task-archived-notice"]')).not.toBeNull()
    expect(detail.querySelector('[data-testid="task-unlisted-notice"]')).toBeNull()
    // Delete answers "already absent" for a task the backlog does not hold,
    // and the archive row would stay.
    const buttons = detailButtonNames()
    expect(buttons).not.toContain('Delete Task')
    expect(buttons).not.toContain('Cancel Task')
    expect(buttons).not.toContain('Claim (담당 잡기)')
    expect(buttons).not.toContain('Start (진행 시작)')
    expect(buttons).not.toContain('Release (담당 해제)')
    expect(buttons).not.toContain('Release')
    expect(buttons).toContain('원본 검사')
    expect(detail.querySelector('[aria-label="Goal 연결"]')).toBeNull()
    expect(container.querySelectorAll('.wk-row-btn[data-selected="true"]')).toHaveLength(0)
    expect(inspectedIds(fetchMock)).toEqual(['task-old'])
    // Its history and verdicts are read by id, like a listed task's.
    toggleTaskHistory(container)
    await flushUi()
    expect(requestedUrls(fetchMock, '/graphql').map((url) => parseGraphqlRequest(url)))
      .toContainEqual({ op: 'TaskHistorySectionQuery', vars: { taskId: 'task-old' } })
    expect(shownTaskHistory(container)).toEqual(['step-1'])
    expect(requestedUrls(fetchMock, '/graphql').some((url) =>
      isTaskVerificationsRead(url) && decodeURIComponent(url).includes('"taskId":"task-old"'),
    )).toBe(true)
    expect(requestedUrls(fetchMock, '/api/v1/verification/requests')).toHaveLength(0)
  })

  it('Tasks tells a worker nothing about admin-only controls on an archived task, and keeps them for a backlog one', async () => {
    const viewer = makeSignedInSession({ role: 'worker' })
    authSession.value = viewer
    const claimed = gqlTask({ id: 'task-old', title: 'Old task', status: 'claimed', assignee: viewer.accountId, priority: 2, goalId: null })
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-old', 'archive', { task: claimed })) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    let detail = container.querySelector('.md-detail')!
    expect(detail.textContent).toContain('Old task')
    expect(detailButtonNames()).not.toContain('Start (진행 시작)')
    // "Admin only" would say an admin could act on it. No one can.
    expect(detail.querySelector('[data-testid="task-admin-locked"]')).toBeNull()
    expect(detail.querySelector('[aria-label="Goal 연결"]')).toBeNull()

    render(null, { container })
    resourceCache.clearAll()
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-old', 'backlog', { task: claimed })) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    detail = container.querySelector('.md-detail')!
    expect(detailButtonNames()).toContain('Start (진행 시작)')
    expect(detail.querySelector('[data-testid="task-admin-locked"]')).not.toBeNull()
    expect(detail.querySelector('[data-testid="task-link-goal-admin-locked"]')).not.toBeNull()
  })

  it.each([
    ['claimed', ['Start (진행 시작)', 'Release (담당 해제)']],
    ['in_progress', ['Release']],
  ] as const)('Tasks lets only the account that holds a task start or release it: %s', async (status, holderActions) => {
    const holder = makeSignedInSession({ role: 'worker', accountId: 'acct-holder' })
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-held', 'backlog', {
      task: gqlTask({ id: 'task-held', title: 'Held task', status, assignee: holder.accountId, priority: 2, goalId: null }),
    })) as typeof fetch
    const actionsShownTo = async (session: SignedInSession) => {
      render(null, { container })
      resourceCache.clearAll()
      authSession.value = session
      render(
        html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-held" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      await flushUi(6)
      return detailButtonNames()
    }

    expect(await actionsShownTo(holder)).toEqual(expect.arrayContaining([...holderActions]))
    const adminActions = await actionsShownTo(makeSignedInSession({ role: 'admin' }))
    for (const action of holderActions) expect(adminActions).not.toContain(action)
    // The server lets an admin end a Task that somebody else holds.
    expect(adminActions).toContain('Cancel Task')
  })

  it('does not report a successful recovery write from a domain receipt after opening a fresh page', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = taskLinkFetch(() => taskInspectionResponse('task-past', 'deletion_recorded', {
      requestedAt: '2026-12-01T00:00:00Z', cleanup: 'VERIFIED',
    }))
    globalThis.fetch = fetchMock as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    const notice = container.querySelector('[data-testid="task-deletion-recorded"]')
    expect(notice?.textContent).toContain('이 조회에는 복구 사본 결과가 없습니다')
    expect(detailButtonNames()).toContain('뒤처리 다시 하기')
    expect(requestedUrls(fetchMock, '/api/v1/dashboard/tasks/delete')).toEqual([])
  })

  it.each(['confirmed', 'another task', 'lost then refused'])('Tasks reads the linked task again after a deletion reply for %s', async receipt => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let deleted = false
    let posts = 0
    const fetchMock = taskLinkFetch(
      () => (deleted
        ? taskInspectionResponse('task-past', 'deletion_recorded', {
          requestedAt: '2026-12-01T00:00:00Z', cleanup: 'VERIFIED',
        })
        : taskInspectionResponse('task-past', 'backlog', {
          task: gqlTask({ id: 'task-past', title: 'Finished last week', status: 'done', assignee: null, priority: 2, goalId: null }),
        })),
      (url) => {
        if (!url.startsWith('/api/v1/dashboard/tasks/delete')) return undefined
        posts++
        deleted = true
        if (receipt === 'lost then refused') {
          if (posts === 1) throw new TypeError('reply lost after the backlog commit')
          if (posts === 2) return jsonResponse({ error: 'workspace_changed' }, 409)
        }
        return jsonResponse({
          ok: true, task_id: receipt === 'another task' && posts === 1 ? 'other' : 'task-past',
          task_deleted: true, workspace: taskWorkspace, status: posts === 1 ? 'deleted' : 'already_absent', errors: [],
        })
      },
    )
    globalThis.fetch = fetchMock as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    const press = (root: ParentNode | null, name: string) =>
      [...(root?.querySelectorAll<HTMLButtonElement>('button') ?? [])].find((button) => button.textContent?.trim() === name)!.click()
    // Deleting cannot be undone, so the first press only asks.
    press(container.querySelector('.md-detail'), 'Delete Task')
    await flushUi(2)
    expect(deleted).toBe(false)
    const confirm = () => container.querySelector('.md-detail [data-testid="task-delete-confirm"]')
    expect(confirm()?.textContent).toContain('되돌릴 수 없습니다')
    expect(document.activeElement?.textContent?.trim()).toBe('취소')
    press(confirm(), '취소')
    await flushUi(2)
    expect(confirm()).toBeNull()
    expect(deleted).toBe(false)
    // The focus goes back to the button that asked.
    expect(document.activeElement?.textContent?.trim()).toBe('Delete Task')
    press(container.querySelector('.md-detail'), 'Delete Task')
    await flushUi(2)
    press(confirm(), '삭제 확인')
    await flushUi(12)

    expect(inspectedIds(fetchMock)).toHaveLength(2)
    const notice = () => container.querySelector('.md-detail [data-testid="task-deletion-recorded"]')
    expect(notice()).not.toBeNull()
    expect(posts).toBe(1)
    if (receipt !== 'confirmed') {
      expect(shellToasts.value.some(toast => toast.message.includes('task-past 삭제 완료'))).toBe(false)
      expect(mutationOutbox.isTargetReconciling('task', 'task-past')).toBe(true)
      expect(notice()?.textContent).toContain('뒤처리 결과 미확인')
      press(notice(), '뒤처리 다시 하기')
      if (receipt === 'lost then refused') {
        await flushUi(12)
        expect(posts).toBe(2)
        expect(mutationOutbox.isTargetReconciling('task', 'task-past')).toBe(true)
        expect(notice()?.textContent).toContain('뒤처리 결과 미확인')
        press(notice(), '뒤처리 다시 하기')
      }
      await vi.waitFor(() => expect(notice()?.textContent).toContain('뒤처리 끝남'))
      expect(posts).toBe(receipt === 'lost then refused' ? 3 : 2)
      expect(mutationOutbox.isTargetReconciling('task', 'task-past')).toBe(false)
    } else {
      expect(shellToasts.value.some(toast => toast.message.includes('task-past 삭제 완료'))).toBe(true)
    }
    expect(container.querySelector('.md-detail')!.textContent).not.toContain('Finished last week')
    expect(detailButtonNames()).not.toContain('Delete Task')
  })

  it('does not issue a deletion after leaving the task during its workspace read', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const read = taskLinkFetch(() => taskInspectionResponse('task-past', 'backlog', {
      task: gqlTask({ id: 'task-past', title: 'Past task', status: 'done', assignee: null, priority: 2, goalId: null }),
    }))
    let finish: ((reply: Response) => void) | undefined
    const sent: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (String(input).startsWith('/api/v1/dashboard/tasks/delete')) sent.push(String(input))
      if (isWorkspacePathsRead(input, init)) return new Promise<Response>(resolve => { finish = resolve })
      return read(input, init)
    }) as typeof fetch
    const view = render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const button = (text: string) =>
      [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')].find(b => b.textContent?.trim() === text)
    await vi.waitFor(() => expect(button('Delete Task')).toBeDefined())
    fireEvent.click(button('Delete Task')!)
    fireEvent.click(button('삭제 확인')!)
    await vi.waitFor(() => expect(finish).toBeDefined())
    view.unmount()
    await act(async () => {
      finish!(workspacePathsReply(taskWorkspace.base_path))
      await flushUi(6)
    })
    expect(sent).toEqual([])
  })

  // The deletion record holds the cleanup of links and Keepers. A copy of the
  // backlog that could not be written is in the answer alone.
  it.each(['REQUIRED', 'VERIFIED'])('Tasks says what a deletion left behind and asks for that cleanup again (record: %s)', async (recorded) => {
    const taskId = `task-left-${recorded.toLowerCase()}`
    authSession.value = makeSignedInSession({ role: 'admin' })
    let answer: { readonly status: string; readonly errors: readonly string[]; readonly cleanup: string } | null = null
    const deletions: string[] = []
    globalThis.fetch = taskLinkFetch(
      () => (answer === null
        ? taskInspectionResponse(taskId, 'backlog', {
          task: gqlTask({ id: taskId, title: 'Finished last week', status: 'done', assignee: null, priority: 2, goalId: null }),
        })
        : taskInspectionResponse(taskId, 'deletion_recorded', {
          requestedAt: '2026-12-01T00:00:00Z', cleanup: answer.cleanup,
        })),
      (url) => {
        if (!url.startsWith('/api/v1/dashboard/tasks/delete')) return undefined
        deletions.push(url)
        answer = deletions.length === 1
          ? { status: 'cleanup_failed', errors: ['goal links unreadable'], cleanup: recorded }
          : { status: 'already_absent', errors: [], cleanup: 'VERIFIED' }
        return jsonResponse({
          ok: answer.errors.length === 0, task_id: taskId, task_deleted: true, workspace: taskWorkspace, status: answer.status, errors: answer.errors,
        })
      },
    ) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${taskId} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    const press = (name: string) =>
      [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')].find((button) => button.textContent?.trim() === name)!.click()
    press('Delete Task')
    await flushUi(2)
    press('삭제 확인')
    await flushUi(12)

    const said = (text: string) => shellToasts.value.some((toast) => toast.message.includes(text))
    expect(said('goal links unreadable')).toBe(true)
    expect(said(`${taskId} 삭제 완료`)).toBe(false)
    const notice = () => container.querySelector('.md-detail [data-testid="task-deletion-recorded"]')
    expect(notice()?.textContent).toContain('뒤처리 남음 · goal links unreadable')

    press('뒤처리 다시 하기')
    await flushUi(12)
    expect(deletions).toHaveLength(2)
    expect(said(`${taskId} 삭제 완료`)).toBe(false)
    expect(said('이미 없습니다')).toBe(true)
    expect(notice()?.textContent).toContain('뒤처리 끝남')
    expect(detailButtonNames()).not.toContain('뒤처리 다시 하기')
  })

  // The deletion commits before its cleanup runs, so the list can be read
  // without the task while the deletion has not answered.
  it('Tasks keeps showing a task until its deletion answers, then opens it when cleanup was left', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const kept = gqlTask({ id: 'task-2', title: 'Second task', status: 'todo', assignee: null, priority: 2, goalId: null })
    let listed = [gqlTask({ id: 'task-1', title: 'First task', status: 'todo', assignee: null, priority: 1, goalId: null }), kept]
    const read = taskLinkFetch(() => taskInspectionUnavailable(), (url) => (isTasksGql(url) ? gqlTasks(listed) : undefined))
    let answerDeletion: (response: Response) => void = () => {}
    globalThis.fetch = vi.fn((input: RequestInfo | URL, init?: RequestInit) => (String(input).startsWith('/api/v1/dashboard/tasks/delete')
      ? new Promise<Response>((resolve) => { answerDeletion = resolve })
      : read(input, init))) as typeof fetch
    const onNavigate = vi.fn()
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    await pickTasksFilter('all')
    const press = (within: string, name: string) =>
      [...container.querySelectorAll<HTMLButtonElement>(`${within} button`)].find((button) => button.textContent?.includes(name))!.click()
    press('.md-master', 'First task')
    await flushUi(4)
    press('.md-detail', 'Delete Task')
    await flushUi(2)
    press('.md-detail', '삭제 확인')
    await flushUi(2)

    listed = [kept]
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('sse')
    await flushUi(8)
    expect(container.querySelector('.md-detail h2')!.textContent).toBe('First task')

    answerDeletion(jsonResponse({
      ok: false, task_id: 'task-1', task_deleted: true, workspace: taskWorkspace, status: 'cleanup_failed', errors: ['goal links unreadable'],
    }))
    await flushUi(8)
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks/task-1')
  })

  // The transport marks a rate limit, a body cut short and an expired session
  // as not retryable, and each can answer differently the next time.
  it.each([
    ['a store the server could not read', taskInspectionUnavailable],
    ['a 503', () => jsonResponse({ error: 'service unavailable' }, 503)],
    ['a 429', () => jsonResponse({ error: 'rate limited' }, 429)],
    ['a body that is not JSON', () => new Response('<html>', { status: 200, headers: { 'content-type': 'application/json' } })],
  ])('Tasks reads a lookup that failed with %s again when the lists are read again', async (_label, failure) => {
    let storeReadable = false
    const fetchMock = taskLinkFetch(() => (storeReadable
      ? taskInspectionResponse('task-old', 'archive', {
        task: gqlTask({ id: 'task-old', title: 'Archived task', status: 'done', assignee: null, priority: 2, goalId: null }),
      })
      : failure()))
    globalThis.fetch = fetchMock as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(8)
    expect(container.querySelector('.md-detail [data-testid="task-inspection-failed"]')).not.toBeNull()
    const readsWhileFailing = inspectedIds(fetchMock).length

    // What a task event does: the lists are read again. No one presses the button.
    storeReadable = true
    resourceCache.invalidateTopic('tasks')
    await loadTaskSources('sse')
    await flushUi(8)

    expect(inspectedIds(fetchMock)).toHaveLength(readsWhileFailing + 1)
    expect(container.querySelector('.md-detail')!.textContent).toContain('Archived task')
    expect(container.querySelector('[data-testid="task-inspection-failed"]')).toBeNull()
  })

  it('Tasks finds the id the route already names after another row was picked', async () => {
    const onNavigate = vi.fn()
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-old', 'archive', {
      task: gqlTask({ id: 'task-old', title: 'Archived task', status: 'done', assignee: null, priority: 2, goalId: null }),
    })) as typeof fetch
    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)
    // The row awaits verification, which the Active chip leaves out.
    await pickTasksFilter('all')
    ;[...container.querySelectorAll<HTMLButtonElement>('button.wk-row-btn')]
      .find((button) => button.textContent?.includes('First task'))!.click()
    await flushUi(4)
    expect(container.querySelector('.md-detail')!.textContent).toContain('First task')

    // A narrow screen shows one pane, and the search box is in the list.
    container.querySelectorAll<HTMLButtonElement>('.md-switch-btn')[0]!.click()
    await flushUi(2)
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('master')
    const search = container.querySelector<HTMLInputElement>('input.wk-filter-search')!
    search.value = 'task-old'
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(4)
    container.querySelector<HTMLButtonElement>('[data-testid="task-find-by-id"]')!.click()
    // Navigating to the path the route already has leaves the link id as it was.
    await flushUi(6)

    expect(onNavigate).toHaveBeenCalledWith('/work/tasks/task-old')
    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    const detail = container.querySelector('.md-detail')!
    expect(detail.textContent).toContain('Archived task')
    expect(detail.textContent).not.toContain('First task')
  })

  it('Tasks shows a linked task the list left out, with the controls the backlog still takes', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-past', 'backlog', {
      task: gqlTask({ id: 'task-past', title: 'Finished last week', status: 'done', assignee: null, priority: 2, goalId: null }),
    })) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    const detail = container.querySelector('.md-detail')!
    expect(detail.textContent).toContain('Finished last week')
    expect(detail.querySelector('[data-testid="task-unlisted-notice"]')).not.toBeNull()
    expect(detail.querySelector('[data-testid="task-archived-notice"]')).toBeNull()
    expect(detailButtonNames()).toContain('Delete Task')
    expect(detail.querySelector('[aria-label="Goal 연결"]')).toBeNull()
  })

  it('Tasks says a linked task was deleted', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-deleted', 'deletion_recorded', {
      requestedAt: '2026-12-01T00:00:00Z', cleanup: 'REQUIRED',
    })) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-deleted" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    const notice = container.querySelector('.md-detail [data-testid="task-deletion-recorded"]')
    expect(notice?.textContent).toContain('Task(task-deleted)는 삭제되었습니다')
    expect(notice?.textContent).toContain('뒤처리 남음')
    // Only an admin may delete, so only an admin is offered the cleanup.
    expect(detailButtonNames()).not.toContain('뒤처리 다시 하기')
    expect(container.querySelector('[data-testid="task-not-observed"]')).toBeNull()
  })

  it('Tasks says the lookup of a linked task failed, and reads again when asked', async () => {
    let storeReadable = false
    const fetchMock = taskLinkFetch(() => (storeReadable
      ? taskInspectionResponse('task-old', 'archive', {
        task: gqlTask({ id: 'task-old', title: 'Archived task', status: 'cancelled', assignee: null, priority: 2, goalId: null }),
      })
      : taskInspectionUnavailable()))
    globalThis.fetch = fetchMock as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-old" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(6)

    const failed = container.querySelector<HTMLElement>('.md-detail [data-testid="task-inspection-failed"]')
    expect(failed?.getAttribute('role')).toBeNull()
    expect(failed?.textContent).toContain('Task(task-old)가 어디에 있는지 확인하지 못했습니다')
    const failedAlert = failed?.querySelector('[role="alert"]')
    const retryButton = failed?.querySelector('button')
    expect(failedAlert).not.toBeNull()
    expect(retryButton).not.toBeNull()
    expect(failedAlert?.contains(retryButton!)).toBe(false)
    // A failed lookup is not an answer that the task is gone.
    expect(container.querySelector('[data-testid="task-not-observed"]')).toBeNull()
    const readsBeforeRetry = inspectedIds(fetchMock).length

    storeReadable = true
    failed!.querySelector('button')!.click()
    await flushUi(6)

    expect(inspectedIds(fetchMock)).toHaveLength(readsBeforeRetry + 1)
    expect(container.querySelector('.md-detail')!.textContent).toContain('Archived task')
    expect(container.querySelector('[data-testid="task-inspection-failed"]')).toBeNull()
  })

  it('Tasks offers what was typed as a task id when no listed row matches it', async () => {
    const onNavigate = vi.fn()
    globalThis.fetch = taskLinkFetch(() => taskInspectionResponse('task-77', 'not_observed')) as typeof fetch

    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })
    await flushUi(4)
    // An empty list with nothing typed has no id to look up.
    await pickTasksFilter('cancelled')
    expect(container.querySelector('.md-master')!.textContent).toContain('조건에 맞는 Task가 없습니다.')
    expect(container.querySelector('[data-testid="task-find-by-id"]')).toBeNull()
    await pickTasksFilter('all')

    const search = container.querySelector<HTMLInputElement>('input.wk-filter-search')!
    search.value = ' fix a/b '
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await flushUi(4)

    const find = container.querySelector<HTMLButtonElement>('[data-testid="task-find-by-id"]')!
    expect(find.textContent?.replace(/\s+/g, ' ').trim()).toBe('「fix a/b」를 Task ID로 보관함까지 찾기')
    find.click()
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks/fix%20a%2Fb')
  })

  it('Goals counts the archived Tasks of a goal and still reads its Task list as whole', async () => {
    const goal = gqlGoal({
      id: 'goal-archived',
      title: 'Goal with archived Tasks',
      linkedTasks: [
        { taskId: 'task-open', title: 'Open task', priority: 1, lifecycle: { __typename: 'TaskTodo' } },
      ],
      archivedTasks: 3,
    })
    let answer: object = goal
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlGoals([answer])
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-archived" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)
    const linked = () => within(container).getByRole('region', { name: '연결된 Task' })
    expect(within(linked()).getByRole('heading').textContent).toContain('(4)')
    expect(linked().querySelectorAll('.wk-linked-row')).toHaveLength(1)
    expect(linked().querySelector('[role="status"]')).toBeNull()

    // One Task is neither in the list nor counted as archived: the list is not whole.
    answer = { ...goal, linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 5, archived: 3 } }
    await rereadScreen()
    expect(linked().querySelector('[role="status"]')).not.toBeNull()

    // The server could not count this Goal: the row and the card say so, with the reason, and the list stays.
    answer = { ...goal, linkedTaskSummary: { __typename: 'GoalLinkedTasksUncounted', detail: 'linked task task-9: row unread' } }
    await rereadScreen()
    expect(linked().querySelector('[role="status"]')?.textContent).toContain('linked task task-9: row unread')
    expect(linked().querySelectorAll('.wk-linked-row')).toHaveLength(1)
    expect(container.textContent).toContain('Tasks: 집계 실패')
  })

  it('Goals says a linked goal is not in the list, and shows no other goal in its place', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) {
        return gqlGoals([
          gqlGoal({
            id: 'goal-1',
            title: 'First goal',
            phase: 'EXECUTING',
            priority: 1,
            condition: 'The tests pass',
            procedure: 'Run the tests',
            criterionRevision: 'crev-1',
            criterionReview: { __typename: 'GoalCriterionReviewViable', reason: 'Concrete' },
          }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-gone" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(4)

    expect(container.querySelector('.md-split')!.getAttribute('data-pane')).toBe('detail')
    const detail = container.querySelector('.md-detail')!
    expect(detail.querySelector('[data-testid="linked-item-absent"]')?.textContent?.replace(/\s+/g, ' ').trim())
      .toBe('이 링크가 가리키는 목표(goal-gone)가 목록에 없습니다.')
    expect(detail.textContent).not.toContain('First goal')
    expect(container.querySelectorAll('.wk-goal-row[data-selected="true"]')).toHaveLength(0)
  })

  it('enforces unified RBAC boundaries across Goals, Tasks, Inbox, Candle, readWorkspacePrecondition (D4), and POST /mcp (D3)', async () => {
    const clock = stillClock()
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      const asked = graphqlOperation(url, init)
      if (isWorkspacePathsRead(url, init)) return workspacePathsReply('/ws/masc')
      if (url === '/mcp' && init?.method === 'POST') {
        const rpc = JSON.parse(String(init.body)) as { id?: unknown }
        return jsonResponse({ jsonrpc: '2.0', id: rpc.id, result: { content: [{ type: 'text', text: '{"ok":true}' }] } })
      }
      if (isScheduledAutomationPageRead(url)) return jsonResponse({ data: gqlScheduledAutomationPageData([]) })
      if (url.startsWith('/graphql')) {
        if (asked === 'GoalsTabReadsVerificationRequestsQuery' || asked === 'TaskVerificationsReadQuery') {
          return gqlVerificationRequests()
        }
        if (asked === 'GoalsTabGoalsQuery') {
          return gqlGoals([
            gqlGoal({
              id: 'goal-rbac-1',
              title: 'Ship RBAC',
              phase: 'AWAITING_CONFIRMATION',
              priority: 1,
              condition: 'All gates pass',
              procedure: 'Verify',
              criterionRevision: 'crev-1',
              criterionReview: { __typename: 'GoalCriterionReviewViable', reason: 'Clear' },
            }),
          ])
        }
        if (asked === 'TaskSourcesExecutionQuery') return gqlTasks([])
        if (isCandleTabLedgerRead(input, init)) {
          return jsonResponse({
            data: gqlCandleLedgerReady({
              diagnostics: {
                heldWindowsCount: 1,
                unattributedCount: 0,
                backlogFencedCount: 0,
                zeroLinkedTasksGoals: 0,
                items: [
                  {
                    kind: 'CANDIDATE_WINDOW_HELD',
                    goalId: 'goal-rbac-1',
                    title: 'Ship RBAC',
                    reason: null,
                    observation: 'Held',
                    linkedTaskCount: 0,
                    candidateTaskCount: null,
                    candidateKeeperCount: null,
                    diagnosticHint: 'Pending release',
                    atUnix: 1000,
                  },
                ],
              },
            }),
          })
        }
        return gqlPlanning()
      }
      return jsonResponse({ error: 'unexpected route' }, 404)
    }) as typeof fetch

    // 1. Worker readWorkspacePrecondition reads Query.dashboardShell (CanReadState)
    authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-worker-mcp' })
    const workerPre = await readWorkspacePrecondition()
    expect(workerPre.ok).toBe(true)
    if (workerPre.ok) {
      expect(workerPre.value).toEqual({ base_path: '/ws/masc', masc_root: '/ws/masc/.masc' })
    }
    expect(seenUrls.some((u) => isWorkspacePathsRead(u))).toBe(true)

    // Worker can call unified POST /mcp (D3)
    const workerMcp = await callMcpToolViaCore('masc_add_task', { title: 'Test' })
    expect(workerMcp.ok).toBe(true)

    // 2. Worker on Goals & Candle skips CanAdmin endpoints and hides Admin-only controls
    seenUrls.length = 0
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-rbac-1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect([...container.querySelectorAll('button')].some((b) => b.textContent?.includes('최종 완료 확정'))).toBe(false)

    seenUrls.length = 0
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="candle" entityId="goal-rbac-1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(seenUrls.some((u) => isGoalCandleObservationRead(u))).toBe(false)
    expect(container.querySelector('[data-testid="candle-goal-admin-locked"]')).not.toBeNull()
    expect(container.querySelector('input[aria-label="Goal Candle 조회 ID"]')).toBeNull()
    expect(container.textContent).not.toContain('보류 확인')

    // 3. Player is denied readWorkspacePrecondition and POST /mcp (0 fetches)
    seenUrls.length = 0
    authSession.value = makePlayerSession()
    const playerPre = await readWorkspacePrecondition()
    expect(playerPre.ok).toBe(false)
    const playerMcp = await callMcpToolViaCore('masc_add_task', { title: 'Denied' })
    expect(playerMcp.ok).toBe(false)
    expect(seenUrls).toEqual([])

    // 4. Admin on InboxTab can approve tool_approval, answer keeper_ask, and approve channel_gate
    seenUrls.length = 0
    let postedApproval = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      seenUrls.push(url)
      if (isKeeperToolApprovalsRead(url)) {
        return jsonResponse({
          data: keeperToolApprovalsData([{
            approvalId: 'apr-local-1',
            keeperName: 'sangsu',
            toolCallId: 'tc-local-1',
            tool: 'bash',
            args: '{"cmd":"pwd"}',
            question: 'Run pwd?',
            because: 'policy',
            askedAt: 1_700_000_000,
          }]),
        })
      }
      if (url.startsWith('/api/v1/keepers/tool-approval') && init?.method === 'POST') {
        postedApproval = true
        return jsonResponse(toolReceipt(JSON.parse(String(init.body))))
      }
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) {
        return jsonResponse({
          data: gqlKeeperAsksListData([gqlKeeperAskFromRest({
            ask_id: 'ask-local-1',
            keeper: 'sangsu',
            asked_at: 1_700_000_000,
            revision: '1',
            questions: [{ question_id: 'q1', header: 'Confirm', prompt: 'Proceed?', mode: 'single', choices: [] }],
          })]),
        })
      }
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'gate-local-1',
                  keeperName: 'sangsu',
                  toolName: 'deploy',
                  phase: 'HUMAN_REQUIRED',
                  sequence: 1,
                }),
              ],
            },
          }),
        })
      }
      if (url.startsWith('/graphql')) {
        return gqlPlanning([
          gqlGoal({ id: 'goal-local-1', title: 'Local Goal', phase: 'AWAITING_CONFIRMATION', priority: 1 }),
        ])
      }
      return jsonResponse({})
    }) as typeof fetch

    render(null, { container })
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(container.querySelector('[data-testid="inbox-answer-locked"]')).toBeNull()

    // Tool approval is enabled for Admin. The first entry to arrive stays selected, so choose its row.
    ;[...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((button) => button.textContent?.includes('bash'))!.click()
    await flushUi()
    const approveBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '승인')!
    expect(approveBtn.disabled).toBe(false)
    clock.pass(500)
    approveBtn.click()
    await flushUi(5)
    expect(postedApproval).toBe(true)

    // Keeper Ask is enabled for Admin
    const askRow = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((b) => b.textContent?.includes('Confirm'))!
    askRow.click()
    await flushUi(3)
    const submitAskBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '답변 제출')!
    expect(submitAskBtn.disabled).toBe(false)

    // Channel gate is enabled for Admin
    const gateRow = [...container.querySelectorAll<HTMLButtonElement>('.wk-row-btn')]
      .find((b) => b.textContent?.includes('deploy'))!
    gateRow.click()
    await flushUi(3)
    const gateApproveBtn = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '승인')!
    expect(gateApproveBtn.disabled).toBe(false)
  })

  it('readWorkspacePrecondition isolates caller AbortSignal from the shared resourceCache flight', async () => {
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    let resolvePaths!: (res: Response) => void
    let receivedSignal: AbortSignal | undefined
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      receivedSignal = init?.signal ?? undefined
      return new Promise<Response>((resolve) => { resolvePaths = resolve })
    }) as typeof fetch

    const caller1 = new AbortController()
    const p1 = readWorkspacePrecondition(caller1.signal)
    const p2 = readWorkspacePrecondition()
    await flushUi(2)

    caller1.abort()
    const r1 = await p1
    expect(r1.ok).toBe(false)
    if (!r1.ok) expect(r1.error.kind).toBe('aborted')
    // Caller 1 abort must NOT abort the shared cache flight
    expect(receivedSignal?.aborted).toBe(false)

    resolvePaths(workspacePathsReply('/ws/a'))
    expect(await p2).toEqual({ ok: true, value: { base_path: '/ws/a', masc_root: '/ws/a/.masc' } })
    expect(resourceCache.observe('work:workspace-precondition').value.kind).toBe('value')
  })
  it('Scheduled Automation shows prune button for Admin, calls POST /api/v1/dashboard/schedule/prune, refreshes, and toasts', async () => {
    const runAdminPruneCase = async (session: typeof authSession.value) => {
      resourceCache.clearAll()
      authSession.value = session
      let scheduleFetches = 0
      let pruneCalls = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (isTasksGql(url)) return gqlTasks([])
        const doneReq = gqlScheduleRequestFromRest({
          schedule_id: 'sched-done-1',
          status: 'completed',
          payload_keeper_name: 'sangsu',
          payload_summary: 'Done run',
        })
        if (isScheduledAutomationPageRead(url)) {
          scheduleFetches += 1
          return jsonResponse({
            data: gqlScheduledAutomationPageData(
              scheduleFetches === 1 ? [doneReq] : [],
              { activeOnlySelector: false, requestCount: scheduleFetches === 1 ? 1 : 0, truncated: false },
            ),
          })
        }
        if (isScheduledAutomationDetailRead(url)) {
          return jsonResponse({ data: gqlScheduledAutomationDetailData(doneReq) })
        }
        if (url.startsWith('/graphql')) return gqlPlanning()
        if (url.includes('/api/v1/dashboard/schedule/prune') && init?.method === 'POST') {
          pruneCalls += 1
          return jsonResponse({ ok: true, scope: 'all_terminal', pruned_count: 3, pruned_wake_count: 0 })
        }
        return jsonResponse({})
      }) as typeof fetch

      render(
        html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      await flushUi(3)

      // The full history lists the finished schedules this clears.
      await openWorkTab('schedules', '?history=1')

      const pruneBtn = container.querySelector<HTMLButtonElement>('[data-testid="prune-schedules-btn"]')
      expect(pruneBtn).not.toBeNull()
      expect(pruneBtn?.textContent?.trim()).toBe('완료된 예약 정리')
      if (session.kind === 'signed_in' && session.contentAccess === 'shared_read_only') {
        expect(container.textContent).not.toContain('+ 새 예약')
      }

      const beforeScheduleFetches = scheduleFetches
      pruneBtn!.click()
      await flushUi(1)
      expect(pruneCalls).toBe(0)
      container.querySelector<HTMLButtonElement>('[role="dialog"] button[type="submit"]')!.click()
      await flushUi(4)

      expect(pruneCalls).toBe(1)
      expect(scheduleFetches).toBeGreaterThan(beforeScheduleFetches)
      expect(shellToasts.value.some((t) => t.message.includes('완료된 예약 3건을 정리했습니다.'))).toBe(true)

      render(null, { container })
      await flushUi(1)
    }

    await runAdminPruneCase(makeSignedInSession({ accountId: 'acc-admin', role: 'admin', csrfToken: 'csrf-admin' }))
    await runAdminPruneCase(makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' }))
  })

  it('Scheduled Automation hides prune button and sends 0x /schedule/prune for non-admin sessions', async () => {
    const blockedSessions: (typeof authSession.value)[] = [
      makeSignedInSession({ accountId: 'acc-worker', role: 'worker', csrfToken: 'csrf-w' }),
      makePlayerSession(),
    ]

    for (const session of blockedSessions) {
      resourceCache.clearAll()
      authSession.value = session
      let pruneCalls = 0
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.includes('/api/v1/dashboard/schedule/prune')) {
          pruneCalls += 1
          return jsonResponse({ error: 'forbidden' }, 403)
        }
        if (isTasksGql(url)) {
          return gqlTasks([
            gqlTask({ id: 'task-1', title: 'Sample task', status: 'todo', priority: 2, goalId: null }),
          ])
        }
        const activeReq = gqlScheduleRequestFromRest({
          schedule_id: 'sched-1',
          status: 'scheduled',
          payload_keeper_name: 'sangsu',
          payload_summary: 'Active run',
        })
        if (isScheduledAutomationPageRead(url)) {
          return jsonResponse({ data: gqlScheduledAutomationPageData([activeReq], { requestCount: 1, truncated: false }) })
        }
        if (isScheduledAutomationDetailRead(url)) {
          return jsonResponse({ data: gqlScheduledAutomationDetailData(activeReq) })
        }
        if (url.startsWith('/graphql')) return gqlPlanning()
        return jsonResponse({})
      }) as typeof fetch

      render(
        html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
        { container },
      )
      await flushUi(3)

      await openWorkTab('schedules', '?history=1')

      expect(container.querySelector('[data-testid="prune-schedules-btn"]')).toBeNull()
      expect(pruneCalls).toBe(0)

      render(null, { container })
      await flushUi(1)
    }
  })
  it('keeps the current prune busy when an old epoch settles and until the current reload finishes', async () => {
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ accountId: 'acc-admin', role: 'admin' })
    const resolvePrunes: Array<(res: Response) => void> = []
    let deferReload = false
    let resolveReload!: () => void
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isTasksGql(url)) return gqlTasks([])
      const doneReq = gqlScheduleRequestFromRest({
        schedule_id: 'sched-done-1',
        status: 'completed',
        payload_keeper_name: 'sangsu',
        payload_summary: 'Done run',
      })
      if (isScheduledAutomationPageRead(url)) {
        if (deferReload) {
          await new Promise<void>((resolve) => { resolveReload = resolve })
        }
        return jsonResponse({ data: gqlScheduledAutomationPageData([doneReq], { activeOnlySelector: false, requestCount: 1, truncated: false }) })
      }
      if (isScheduledAutomationDetailRead(url)) {
        return jsonResponse({ data: gqlScheduledAutomationDetailData(doneReq) })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      if (url.includes('/api/v1/dashboard/schedule/prune') && init?.method === 'POST') {
        return await new Promise<Response>((resolve) => {
          resolvePrunes.push(resolve)
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await flushUi(3)

    await openWorkTab('schedules', '?history=1')

    const pruneBtn = container.querySelector<HTMLButtonElement>('[data-testid="prune-schedules-btn"]')!
    expect(pruneBtn).not.toBeNull()
    pruneBtn.click()
    await flushUi(1)
    container.querySelector<HTMLButtonElement>('[role="dialog"] button[type="submit"]')!.click()
    await flushUi(2)
    expect(pruneBtn.disabled).toBe(true)

    bumpSessionEpoch()
    await flushUi(4)
    expect(container.querySelector('[role="dialog"]')).toBeNull()
    const pruneBtnAfter = container.querySelector<HTMLButtonElement>('[data-testid="prune-schedules-btn"]')!
    expect(pruneBtnAfter.disabled).toBe(false)
    pruneBtnAfter.click()
    await flushUi(1)
    container.querySelector<HTMLButtonElement>('[role="dialog"] button[type="submit"]')!.click()
    await flushUi(2)
    expect(resolvePrunes).toHaveLength(2)
    expect(pruneBtnAfter.disabled).toBe(true)

    resolvePrunes[0]!(jsonResponse({ ok: true, scope: 'all_terminal', pruned_count: 2, pruned_wake_count: 1 }))
    await flushUi(4)
    expect(pruneBtnAfter.disabled).toBe(true)
    expect(container.querySelector('[role="dialog"]')).not.toBeNull()
    expect(shellToasts.value.some((t) => t.message.includes('완료된 예약 2건을 정리했습니다.'))).toBe(false)

    deferReload = true
    resolvePrunes[1]!(jsonResponse({ ok: true, scope: 'all_terminal', pruned_count: 3, pruned_wake_count: 0 }))
    await flushUi(4)
    expect(pruneBtnAfter.disabled).toBe(true)
    resolveReload()
    await flushUi(4)
    expect(pruneBtnAfter.disabled).toBe(false)
    expect(shellToasts.value.some((t) => t.message.includes('완료된 예약 3건을 정리했습니다.'))).toBe(true)
  })

  it('Player sessions issue zero speculative reads in Tasks and Inbox (also when the screen reads again)', async () => {
    const fetchMock = vi.fn(async () => jsonResponse({}))
    globalThis.fetch = fetchMock as typeof fetch
    authSession.value = makePlayerSession()

    // Tasks: mount + epoch bump must issue zero reads
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="t-1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    bumpSessionEpoch()
    await flushUi(8)
    expect(fetchMock).not.toHaveBeenCalled()

    // Inbox: mount + filter switch to non-all + a reread of the screen must issue zero reads
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(8)
    const approvalChip = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes('도구 승인'))
    approvalChip?.click()
    await flushUi(4)
    await rereadScreen()
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('Goals releases only submissions actually awaiting a verdict in a new accepted response', async () => {
    const own = gqlVerificationRequest({ taskId: 'check:a', requestId: 'b' })
    const other = gqlVerificationRequest({ taskId: 'check', requestId: 'a:b' })
    const sends: unknown[] = []
    const caches: (RequestCache | undefined)[] = []
    let page = () => gqlVerificationRequests({ requests: [own] })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isGoalsVerificationRead(url, init)) {
        caches.push(init?.cache)
        return page()
      }
      if (url === '/api/v1/verification/verdict' && init?.method === 'POST') {
        const sent = JSON.parse(String(init.body))
        sends.push(sent)
        return jsonResponse(sends.length <= 2 ? { ok: true } : { ...sent, ok: true, noop: false, workspace: sent.expected_workspace })
      }
      return jsonResponse({})
    }) as typeof fetch
    await refreshVerificationList('manual')
    const send = () => submitVerdict('check:a', 'b', 'approve', '', taskWorkspace)
    const sendOther = () => submitVerdict('check', 'a:b', 'reject', 'explain', taskWorkspace)
    expect((await send()).ok).toBe(false)
    expect((await sendOther()).ok).toBe(false)
    expect(sends).toHaveLength(2)
    const stillBlocked = async () => {
      expect(await send()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
      expect(sends).toHaveLength(2)
    }
    await refreshVerificationList('mount')
    expect(caches).toHaveLength(1)
    await stillBlocked()
    for (const incomplete of [
      {}, { requests: [own], backlogRecovery: 'last good' },
      { requests: [own], backlogError: 'cannot read backlog' },
      { requests: [{ ...own, taskId: 'check:a ' }] },
      { requests: [{ ...own, requestId: ' b' }] },
      { requests: [own, { ...own, requestId: 'replacement' }] },
      { requests: [{ ...own, review: { state: 'SUPERSEDED', detail: 'closed', actor: null } }] },
      { requests: [{ ...own, taskId: 'check' }] },
    ]) {
      page = () => gqlVerificationRequests(incomplete)
      await refreshVerificationList('manual')
      await stillBlocked()
    }
    page = () => gqlVerificationRequests({ requests: [other], total: 3, truncated: true })
    await refreshVerificationList('manual')
    await stillBlocked()
    expect(await sendOther()).toEqual({ ok: true, value: 'reject' })
    page = () => gqlVerificationRequests({ requests: [own] })
    await refreshVerificationList('manual')
    expect(caches.slice(1).every(cache => cache === 'no-store')).toBe(true)
    expect(sends).toHaveLength(3)
    expect(await send()).toEqual({ ok: true, value: 'approve' })
    expect(sends).toHaveLength(4)
  })

  it('does not send a verdict after leaving the reviewed Task during the workspace read', async () => {
    const taskId = 'task-left'
    const requestId = 'submitted'
    let finish: ((answer: Response) => void) | undefined
    const verdicts: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isWorkspacePathsRead(input, init)) return new Promise<Response>(resolve => { finish = resolve })
      if (isTasksGql(url)) return gqlTasks([gqlTask({
        id: taskId, title: 'Review before leaving', status: 'awaiting_verification', verificationId: requestId,
      })])
      if (isTaskVerificationsRead(url, init)) return gqlVerificationRequests({
        requests: [gqlVerificationRequest({ taskId, requestId })],
      })
      if (url === '/api/v1/verification/verdict') verdicts.push(String(init?.body))
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${taskId}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    fireEvent.click(await within(container).findByRole('button', { name: '검증 승인' }))
    await vi.waitFor(() => expect(finish).toBeDefined())
    render(null, { container })
    finish!(workspacePathsReply(taskWorkspace.base_path))
    await flushUi()
    expect(verdicts).toEqual([])
  })

  it('Tasks keeps an undecided verdict blocked when only its history or another current submission is visible', async () => {
    const taskId = 'task-82'
    const requestId = 'vr-82'
    const item = (verificationId: string) => gqlTask({
      id: taskId, title: 'Check duplicate verdict', status: 'awaiting_verification', verificationId,
    })
    const row = gqlVerificationRequest({ taskId, requestId })
    const inspections: (RequestCache | undefined)[] = []
    let posts = 0
    let current = 'different'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws/masc')
      if (isTasksGql(url)) return gqlTasks([item(requestId)])
      if (isTaskVerificationsRead(url, init)) return gqlVerificationRequests({ requests: [row] })
      if (isTaskInspectionGql(url)) {
        inspections.push(init?.cache)
        return taskInspectionResponse(taskId, 'backlog', { task: item(current) })
      }
      if (url === '/api/v1/verification/verdict' && init?.method === 'POST') {
        posts += 1
        return jsonResponse(posts === 1 ? { ok: true }
          : { ok: true, task_id: taskId, verification_id: requestId, verdict: 'approve', noop: false, workspace: taskWorkspace })
      }
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${taskId}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const approve = () => view.getByRole('button', { name: '검증 승인' }) as HTMLButtonElement
    fireEvent.click(await view.findByRole('button', { name: '검증 승인' }))
    const recheck = () => view.getByRole('button', { name: '판정 대기 상태 다시 확인' }) as HTMLButtonElement
    await vi.waitFor(() => {
      expect(inspections).toEqual(['no-store'])
      expect(recheck().disabled).toBe(false)
    })
    expect(approve().disabled).toBe(true)
    fireEvent.click(approve())
    expect(await submitVerdict(taskId, requestId, 'reject', 'other decision', taskWorkspace))
      .toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
    current = requestId
    fireEvent.click(recheck())
    await vi.waitFor(() => expect(approve().disabled).toBe(false))
    expect(inspections).toEqual(['no-store', 'no-store'])
    expect(posts).toBe(1)
    fireEvent.click(approve())
    await vi.waitFor(() => expect(posts).toBe(2))
    await flushUi()
  })

  it('supports goalless task evidence/verdict, on-demand verification runs, and Inbox gate mode/rule/retry controls', async () => {
    const calls: { method: string; url: string; body: unknown }[] = []
    const operations: string[] = []
    const onInspect = vi.fn()
    const fingerprint = 'a'.repeat(64)
    let ruleDeleted = false
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      const body = typeof init?.body === 'string' && init.body ? JSON.parse(init.body) : undefined
      const operation = graphqlOperation(input, init)
      if (operation) operations.push(operation)
      calls.push({ method, url, body })
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply(taskWorkspace.base_path)
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({
            id: 'task-goalless-1',
            title: 'Goalless verify task',
            status: 'awaiting_verification',
            verificationId: 'vr-100',
            priority: 1,
            goalId: null,
          }),
        ])
      }
      if (operation === 'TaskSourcesPlanningQuery') {
        return gqlPlanning()
      }
      if (isTaskVerificationsRead(url, init)) {
        return gqlVerificationRequests({
          requests: [
            gqlVerificationRequest({
              requestId: 'vr-100',
              taskId: 'task-goalless-1',
              taskTitle: 'Goalless verify task',
              submittedBy: 'sangsu',
              createdAt: '2023-11-14T22:13:20Z',
              review: { state: 'UNOBSERVED', detail: '', actor: '' },
            }),
          ],
        })
      }
      if (isTasksVerificationEvidenceRead(url, init)) {
        return jsonResponse({
          data: {
            verificationEvidence: {
              taskId: 'task-goalless-1',
              verificationId: 'vr-100',
              producer: 'sangsu',
              authorityKind: 'HUMAN_OPERATOR',
              authorityActor: 'admin',
              access: {
                __typename: 'VerificationEvidenceAvailable',
                items: [
                  { __typename: 'VerificationEvidenceNote', content: 'Verified locally' },
                  {
                    __typename: 'VerificationEvidenceCheck',
                    reference: 'check:cr-1',
                    run: '{"run_id":"cr-1","outcome":{"kind":"judged"}}',
                    submittedFiles: 'NOT_COMPARED',
                    uncheckedFiles: [],
                    uncomparedFile: { reference: 'artifact:page/index.html', reason: 'evidence_missing' },
                  },
                  {
                    __typename: 'VerificationEvidenceCheck',
                    reference: 'check:cr-2',
                    run: '{"run_id":"cr-2"}',
                    submittedFiles: 'PARTLY_CHECKED',
                    uncheckedFiles: ['artifact:page/notes.txt'],
                    uncomparedFile: null,
                  },
                ],
              },
            },
          },
        })
      }
      if (url === '/api/v1/verification/verdict' && method === 'POST') {
        return jsonResponse({ ok: true, task_id: 'task-goalless-1', verification_id: 'vr-100', verdict: 'approve', noop: false, workspace: taskWorkspace })
      }
      if (operation === 'TaskVerificationRunsQuery') {
        return gqlTaskVerificationRun('task-goalless-1', 'vr-100', 'verifier-bot')
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData() })
      if (url === '/api/v1/lane-addons/asks') return Promise.resolve(jsonResponse({ asks: [] }))
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData() })
      if (isScheduledAutomationPageRead(url)) return jsonResponse({ data: gqlScheduledAutomationPageData([]) })
      if (url.startsWith('/api/v1/dashboard/gate/retry') && method === 'POST') {
        return jsonResponse({ ok: true, id: 'gate-1' })
      }
      if (url.startsWith('/api/v1/dashboard/gate/rules/delete') && method === 'POST') {
        ruleDeleted = true
        return jsonResponse({
          ok: true,
          id: 'rule-1',
          audit: { event: 'rule_deleted', recorded: true },
        })
      }
      if (url.startsWith('/api/v1/dashboard/gate/mode') && method === 'POST') {
        const reqBody = typeof init?.body === 'string' ? JSON.parse(init.body) as { mode?: string } : {}
        return jsonResponse({
          ok: true,
          mode: reqBody.mode ?? 'manual',
          previous_mode: 'auto_judge',
          actor: 'admin',
          changed_at: '2026-12-07T06:00:01Z',
          recovery_status: (reqBody.mode ?? 'manual') === 'manual' ? 'not_requested' : 'completed',
          recovery_error: null,
          started: 0,
          queued: 0,
          recovery_failure_count: 0,
          recovery_failures: [],
          recovery_blockers: [],
        })
      }
      if (isDashboardGateRead(url)) {
        return jsonResponse({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'gate-1',
                  keeperName: 'sangsu',
                  toolName: 'masc_git_push',
                  sequence: 3,
                  inputHash: fingerprint,
                  phase: 'BLOCKED',
                  exactAttempt: { __typename: 'DashboardGateExactAttemptUnbound', unbound: true },
                  summaryAttemptDisposition: {
                    __typename: 'DashboardGateDispositionIdentityUnbound',
                    operatorDetail: 'Exact-output terminalization stopped before an attempt identity was bound.',
                  },
                }),
              ],
            },
            approvalRules: {
              __typename: 'DashboardGateApprovalRulesReady',
              rules: (ruleDeleted ? ['rule-2'] : ['rule-1', 'rule-2']).map(ruleId =>
                gqlDashboardGateRule({
                  ruleId,
                  keeperName: 'sangsu',
                  toolName: 'masc_git_push',
                  requestFingerprint: fingerprint,
                  createdAt: 1700000000,
                  createdBy: 'admin',
                  sourceApprovalId: 'gate-0',
                  expiresAt: null,
                }),
              ),
            },
            hitl: gqlDashboardGateHitl({
              gateMode: { __typename: 'DashboardGateModeReady', mode: 'AUTO_JUDGE', configured: true },
              externalGateMode: { __typename: 'DashboardGateModeReady', mode: 'MANUAL', configured: false },
              judgeLane: { __typename: 'DashboardGateJudgeLaneUnavailable', laneId: 'gate', reason: 'none' },
            }),
          }),
        })
      }
      return jsonResponse({})
    }) as typeof fetch

    authSession.value = makeSignedInSession({ role: 'admin' })
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-goalless-1" onNavigate=${vi.fn()} onInspect=${onInspect} />`, { container })
    await flushUi(12)

    // Verification history and evidence are requested independently.
    expect(operations).not.toContain('TaskVerificationRunsQuery')
    expect(operations).not.toContain('TasksTabVerificationEvidenceQuery')
    const runsBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.includes('검증기 실행 기록 조회'))!
    runsBtn.click()
    await flushUi(8)
    expect(operations.filter(op => op === 'TaskVerificationRunsQuery')).toHaveLength(1)
    expect(operations).not.toContain('TasksTabVerificationEvidenceQuery')
    expect(container.querySelector('[data-testid="task-verification-runs"]')?.textContent).toContain('verifier-bot')

    const evidenceBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '증거 조회')!
    evidenceBtn.click()
    await flushUi(8)
    expect(operations.filter(op => op === 'TasksTabVerificationEvidenceQuery')).toHaveLength(1)
    expect(onInspect).toHaveBeenCalledWith(expect.objectContaining({
      kind: 'verification_evidence',
      data: expect.objectContaining({
        evidence: {
          access: 'available',
          items: [
            { kind: 'note', content: 'Verified locally' },
            {
              kind: 'check',
              reference: 'check:cr-1',
              submitted_files: {
                state: 'not_compared',
                reference: 'artifact:page/index.html',
                reason: 'evidence_missing',
              },
              run: { run_id: 'cr-1', outcome: { kind: 'judged' } },
            },
            {
              kind: 'check',
              reference: 'check:cr-2',
              submitted_files: { state: 'partly_checked', unchecked: ['artifact:page/notes.txt'] },
              run: { run_id: 'cr-2' },
            },
          ],
        },
      }),
    }))

    const approveBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '검증 승인')!
    approveBtn.click()
    await flushUi(8)
    expect(calls).toContainEqual({
      method: 'POST',
      url: '/api/v1/verification/verdict',
      body: { task_id: 'task-goalless-1', verification_id: 'vr-100', verdict: 'approve', expected_workspace: taskWorkspace },
    })

    // Inbox gate mode, saved rule delete, and Auto-Judge retry
    render(null, { container })
    resourceCache.clearAll()
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(12)
    const gateChip = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.includes('채널 게이트'))!
    gateChip.click()
    await flushUi(8)
    const gateRow = container.querySelector<HTMLButtonElement>('.wk-row-btn')
    gateRow?.click()
    await flushUi(8)
    const retryBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '자동 판정 재시도')!
    retryBtn.click()
    await flushUi(8)
    expect(calls.some((c) => c.method === 'POST' && c.url.includes('/api/v1/dashboard/gate/retry'))).toBe(true)

    const delRuleBtn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '규칙 삭제')!
    delRuleBtn.focus()
    delRuleBtn.click()
    await flushUi(8)
    const remainingRuleButton = [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((button) => button.textContent?.trim() === '규칙 삭제')
    expect(remainingRuleButton).toBeDefined()
    expect(remainingRuleButton?.disabled).toBe(false)
    expect(document.activeElement).toBe(remainingRuleButton)
    expect(calls.some((c) => c.method === 'POST' && c.url.includes('/api/v1/dashboard/gate/rules/delete'))).toBe(true)
    expect(container.textContent).toContain('승인 규칙 rule-1 (masc_git_push) 삭제됨')

    const modeSelect = container.querySelector<HTMLSelectElement>('select[aria-label="작업 공간 Gate 모드"]')!
    modeSelect.value = 'manual'
    modeSelect.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(8)
    expect(calls).toContainEqual({
      method: 'POST',
      url: '/api/v1/dashboard/gate/mode',
      body: { mode: 'manual' },
    })
    expect(container.textContent).toContain('작업 공간 Gate 모드: 사람이 하나씩 승인합니다')

    // Switching to always_allow requires explicit 2-step confirmation
    const modeCallsBefore = calls.filter((c) => c.url === '/api/v1/dashboard/gate/mode').length
    modeSelect.value = 'always_allow'
    modeSelect.dispatchEvent(new Event('change', { bubbles: true }))
    await flushUi(4)
    expect(calls.filter((c) => c.url === '/api/v1/dashboard/gate/mode').length).toBe(modeCallsBefore)
    const confirmWrap = container.querySelector('[data-testid="confirm-always-allow-workspace"]')!
    expect(confirmWrap).not.toBeNull()
    const confirmBtn = [...confirmWrap.querySelectorAll<HTMLButtonElement>('button')].find((b) => b.textContent?.trim() === '자동 허용 확인')!
    confirmBtn.click()
    await flushUi(8)
    expect(calls).toContainEqual({
      method: 'POST',
      url: '/api/v1/dashboard/gate/mode',
      body: { mode: 'always_allow' },
    })
    expect(container.textContent).toContain('작업 공간 Gate 모드: 모두 자동으로 허용합니다')
  })

  it('TasksTab keeps delete confirm open on Escape while delete is busy, blocks repeated Enter, and resets zero-match filter', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let deleted = false
    let resolveDelete: ((res: Response) => void) | null = null
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws/masc')
      const url = String(input)
      if (url.startsWith('/api/v1/dashboard/tasks/delete')) {
        return new Promise<Response>((resolve) => {
          resolveDelete = resolve
        })
      }
      if (isTaskInspectionGql(url)) {
        return deleted
          ? taskInspectionResponse('task-past', 'deletion_recorded', {
            requestedAt: '2026-12-01T00:00:00Z', cleanup: 'VERIFIED',
          })
          : taskInspectionResponse('task-past', 'backlog', {
            task: gqlTask({ id: 'task-past', title: 'Finished last week', status: 'done', assignee: null, priority: 2, goalId: null }),
          })
      }
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-active-1', title: 'Active task', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelectorAll('.md-master .wk-row-btn')).toHaveLength(1))

    // Zero-match filter shows 1-click reset button that clears query, restores rows, and focuses search
    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="Task 검색"]')!
    fireEvent.input(searchInput, { target: { value: 'zzz-no-match' } })
    await vi.waitFor(() => {
      expect(container.querySelectorAll('.md-master .wk-row-btn')).toHaveLength(0)
      expect(container.querySelector('[data-testid="tasks-filter-reset"]')).not.toBeNull()
    })
    const resetBtn = container.querySelector<HTMLButtonElement>('[data-testid="tasks-filter-reset"]')!
    expect(resetBtn.textContent?.trim()).toBe('검색어 지우기')
    fireEvent.click(resetBtn)
    await vi.waitFor(() => {
      expect(searchInput.value).toBe('')
      expect(container.querySelectorAll('.md-master .wk-row-btn')).toHaveLength(1)
      expect(document.activeElement).toBe(searchInput)
    })

    // Delete confirm: blocks repeated Enter and refuses Escape while delete is in flight
    const deleteTrigger = [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((b) => b.textContent?.trim() === 'Delete Task')!
    fireEvent.click(deleteTrigger)
    const dialog = await vi.waitFor(() => {
      const el = container.querySelector<HTMLElement>('.md-detail [data-testid="task-delete-confirm"]')
      expect(el).not.toBeNull()
      return el!
    })
    const cancelBtn = [...dialog.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '취소')!
    const confirmBtn = [...dialog.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '삭제 확인')!

    expect(fireEvent.keyDown(confirmBtn, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(confirmBtn, { key: 'Enter', repeat: false })).toBe(true)

    fireEvent.click(confirmBtn)
    await vi.waitFor(() => {
      expect(resolveDelete).not.toBeNull()
      expect(confirmBtn.disabled).toBe(true)
      expect(confirmBtn.getAttribute('aria-busy')).toBe('true')
      expect(cancelBtn.disabled).toBe(true)
    })

    // Escape while busy must be swallowed without dismissing task-delete-confirm
    expect(fireEvent.keyDown(dialog, { key: 'Escape' })).toBe(false)
    expect(container.querySelector('.md-detail [data-testid="task-delete-confirm"]')).not.toBeNull()

    deleted = true
    const finishDelete = resolveDelete!
    resolveDelete = null
    await act(async () => {
      finishDelete(jsonResponse({
        ok: true, task_id: 'task-past', task_deleted: true, workspace: taskWorkspace, status: 'deleted', errors: [],
      }))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.md-detail [data-testid="task-delete-confirm"]')).toBeNull()
      expect(container.querySelector('.md-detail [data-testid="task-deletion-recorded"]')).not.toBeNull()
    })
  })

  it('TasksTab restores focus to Delete Task on failed delete without stealing external focus', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let resolveDelete: ((res: Response) => void) | null = null
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws/masc')
      const url = String(input)
      if (url.startsWith('/api/v1/dashboard/tasks/delete')) {
        return new Promise<Response>((resolve) => {
          resolveDelete = resolve
        })
      }
      if (isTaskInspectionGql(url)) {
        return taskInspectionResponse('task-past', 'backlog', {
          task: gqlTask({ id: 'task-past', title: 'Finished last week', status: 'done', assignee: null, priority: 2, goalId: null }),
        })
      }
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-active-1', title: 'Active task', status: 'in_progress', assignee: 'sangsu', priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-past" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelectorAll('.md-master .wk-row-btn')).toHaveLength(1))

    const getDeleteTrigger = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((b) => b.textContent?.trim() === 'Delete Task')!

    // Failed delete closes confirm and returns focus to Delete Task when focus was not moved away
    fireEvent.click(getDeleteTrigger())
    const dialog1 = await vi.waitFor(() => {
      const el = container.querySelector<HTMLElement>('.md-detail [data-testid="task-delete-confirm"]')
      expect(el).not.toBeNull()
      return el!
    })
    const confirm1 = [...dialog1.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '삭제 확인')!
    confirm1.focus()
    fireEvent.click(confirm1)
    await vi.waitFor(() => expect(resolveDelete).not.toBeNull())
    const fail1 = resolveDelete!
    resolveDelete = null
    await act(async () => {
      fail1(jsonResponse({ ok: false, error: 'backend refused delete' }, 500))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.md-detail [data-testid="task-delete-confirm"]')).toBeNull()
      expect(document.activeElement).toBe(getDeleteTrigger())
    })

    // Failed delete does NOT steal focus if user moved focus elsewhere while delete was in flight
    fireEvent.click(getDeleteTrigger())
    const dialog2 = await vi.waitFor(() => {
      const el = container.querySelector<HTMLElement>('.md-detail [data-testid="task-delete-confirm"]')
      expect(el).not.toBeNull()
      return el!
    })
    const confirm2 = [...dialog2.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === '삭제 확인')!
    fireEvent.click(confirm2)
    await vi.waitFor(() => expect(resolveDelete).not.toBeNull())

    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="Task 검색"]')!
    searchInput.focus()
    expect(document.activeElement).toBe(searchInput)

    const fail2 = resolveDelete!
    resolveDelete = null
    await act(async () => {
      fail2(jsonResponse({ ok: false, error: 'still refused' }, 500))
    })
    await vi.waitFor(() => {
      expect(container.querySelector('.md-detail [data-testid="task-delete-confirm"]')).toBeNull()
    })
    expect(document.activeElement).toBe(searchInput)
  })

  function transitionReply(id: string, receipt: Record<string, unknown>) {
    const tool = 'masc_transition'
    const message = 'Server response'
    const call = { tool, envelope: { kind: 'tool_call', tool, status: 'ok' }, metadata: { task_transition: receipt } }
    return jsonResponse({ id, jsonrpc: '2.0', result: {
      isError: false, resultType: 'complete', structuredContent: message,
      content: [{ type: 'text', text: message }], _meta: { 'com.github.yousleepwhen.masc/call': call },
    } })
  }

  it.each([
    ['pre-effect refusal', 'proven_pre_effect', true],
    ['post-effect failure', 'proven_post_effect', false],
    ['legacy error', undefined, false],
  ] as const)('only releases the task for a proven refusal on %s', async (_label, evidence, canCorrect) => {
    const tool = 'masc_transition'
    const send = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const { id } = JSON.parse(String(init?.body))
      const call = { tool, envelope: { kind: 'tool_call', tool, status: 'error' },
        failure_class: 'workflow_rejection', effect_disposition: evidence }
      const message = 'transition failed'
      return jsonResponse({ id, jsonrpc: '2.0', result: {
        isError: true, resultType: 'complete', structuredContent: message,
        content: [{ type: 'text', text: message }], _meta: { 'com.github.yousleepwhen.masc/call': call },
      } })
    })
    globalThis.fetch = send as typeof fetch
    const release = () => transitionTask('task-52', 'release', { base_path: '/work', masc_root: '/work/.masc' })
    expect((await release()).ok).toBe(false)
    expect(mutationOutbox.isTargetReconciling('task', 'task-52')).toBe(!canCorrect)
    const next = await release()
    expect(next).toMatchObject({ ok: false, error: { code: canCorrect ? 'tool_rejected' : 'outbox_reconciling' } })
    expect(send).toHaveBeenCalledTimes(canCorrect ? 2 : 1)
  })

  it('accepts a transition only for this workspace, task and action and distinguishes a repeated release', async () => {
    const workspace = { base_path: '/work', masc_root: '/work/.masc' }
    const receipt = { task_id: 'task-52', action: 'release', workspace, noop: false }
    let patch: Record<string, unknown> = {}
    const posts: unknown[] = []
    globalThis.fetch = vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
      const { id, params } = JSON.parse(String(init?.body))
      posts.push(params.arguments)
      return transitionReply(id, { ...receipt, ...patch })
    }) as typeof fetch
    const send = () => transitionTask(receipt.task_id, 'release', workspace)
    for (patch of [{ task_id: 'task-53' }, { action: 'claim' }, { workspace: { ...workspace, base_path: '/other' } },
      { workspace: { ...workspace, masc_root: '/other/.masc' } }, { noop: 'false' }, { noop: undefined },
      { effect_disposition: 'proven_post_effect' }, { failure_class: 'policy_rejection' }, { ok: false }]) {
      mutationOutbox.clearAll()
      const count = posts.length
      expect((await send()).ok).toBe(false)
      expect(await send()).toMatchObject({ ok: false, error: { code: 'outbox_reconciling' } })
      expect(posts).toHaveLength(count + 1)
    }
    mutationOutbox.clearAll()
    patch = {}
    expect(await send()).toEqual({ ok: true, value: 'applied' })
    patch = { noop: true }
    expect(await send()).toEqual({ ok: true, value: 'unchanged' })
    expect(posts.at(-1)).toEqual({ task_id: 'task-52', action: 'release', expected_workspace: workspace })
  })

  it('holds a lost claim through list refreshes until the primary row matches the selected Task', async () => {
    const taskId = 'task-55'
    const row = { id: taskId, title: 'Recheck a lost claim' }
    const snapshots = [
      taskInspectionUnavailable,
      () => taskInspectionResponse(taskId, 'archive', { task: gqlTask(row) }),
      () => taskInspectionResponse(taskId, 'backlog', { task: gqlTask({ ...row, status: 'claimed', assignee: 'other' }) }),
      () => taskInspectionResponse(taskId, 'backlog', { task: gqlTask(row) }),
    ]
    const reads: (RequestCache | undefined)[] = []
    const posts: unknown[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws')
      if (url.endsWith('/mcp') && init?.method === 'POST') {
        const { id, params } = JSON.parse(String(init.body))
        posts.push(params.arguments)
        if (posts.length === 1) return jsonResponse({ jsonrpc: '2.0', id, error: { code: -32000, message: 'reply lost' } })
        return transitionReply(id, { task_id: taskId, action: 'claim', workspace: params.arguments.expected_workspace, noop: false })
      }
      if (isTasksGql(url)) return gqlTasks([gqlTask(row)])
      if (isTaskInspectionGql(url)) {
        reads.push(init?.cache)
        return snapshots.shift()!()
      }
      if (isTaskVerificationsRead(url, init)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${taskId}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const claim = () => view.getByRole<HTMLButtonElement>('button', { name: 'Claim (담당 잡기)' })
    const recheck = () => view.getByRole<HTMLButtonElement>('button', { name: 'Task 상태 다시 확인' })
    await vi.waitFor(() => expect(claim().disabled).toBe(false))
    fireEvent.click(claim())
    for (let i = 0; i < 4; i++) {
      await vi.waitFor(() => expect(recheck().disabled).toBe(false))
      expect(claim().disabled).toBe(true)
      fireEvent.click(claim())
      expect(posts).toHaveLength(1)
      fireEvent.click(recheck())
      await vi.waitFor(() => expect(reads).toHaveLength(i + 1))
    }
    await vi.waitFor(() => expect(claim().disabled).toBe(false))
    expect(reads.every(mode => mode === 'no-store')).toBe(true)
    expect(posts).toHaveLength(1)
    fireEvent.click(claim())
    await vi.waitFor(() => expect(shellToasts.value.some(t => t.tone === 'success' && t.message.includes(taskId))).toBe(true))
    expect(posts).toHaveLength(2)
  })

  it.each([400, 502])('reports a delayed failure for the original Task after selecting another (%i)', async status => {
    const answers: Array<(response: Response) => void> = []
    const read = taskLinkFetch(taskInspectionUnavailable, url => isTasksGql(url)
      ? gqlTasks([gqlTask({ id: 'task-a', title: 'First' }), gqlTask({ id: 'task-b', title: 'Second' })])
      : undefined)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      String(input).endsWith('/mcp') && init?.method === 'POST'
        ? new Promise<Response>(resolve => answers.push(resolve)) : read(input, init)) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-a"
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    await view.findByRole('button', { name: 'Claim (담당 잡기)' })
    await pickTasksFilter('all')
    expect(view.getByRole('button', { name: /Second/ })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Claim (담당 잡기)' }))
    await vi.waitFor(() => expect(answers).toHaveLength(1))
    const other = container.querySelector<HTMLButtonElement>('button.wk-row-btn[title="task-b"]')!
    fireEvent.click(other)
    await vi.waitFor(() => expect(other.dataset.selected).toBe('true'))
    await act(async () => { answers[0]!(jsonResponse({ error: 'cannot claim' }, status)) })
    await vi.waitFor(() => expect(shellToasts.value.some(t => t.message.includes('task-a')
      && t.tone === (status === 400 ? 'error' : 'warning'))).toBe(true))
    expect(mutationOutbox.isTargetReconciling('task', 'task-a')).toBe(status === 502)
    expect(mutationOutbox.isTargetReconciling('task', 'task-b')).toBe(false)
    expect(container.querySelector('.md-detail .wk-notice[role="alert"]')).toBeNull()
    if (status === 502) {
      const inspections: Array<(response: Response) => void> = []
      const previous = globalThis.fetch
      globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
        isTaskInspectionGql(String(input)) ? new Promise<Response>(resolve => inspections.push(resolve))
          : previous(input, init)) as typeof fetch
      const row = (id: string) => container.querySelector<HTMLButtonElement>(`button.wk-row-btn[title="${id}"]`)!
      fireEvent.click(row('task-a'))
      const recheck = () => within(container).getByRole<HTMLButtonElement>('button', { name: 'Task 상태 다시 확인' })
      await vi.waitFor(() => expect(recheck().disabled).toBe(false))
      fireEvent.click(recheck())
      await vi.waitFor(() => expect(inspections).toHaveLength(1))
      fireEvent.click(row('task-b'))
      await vi.waitFor(() => expect(row('task-b').dataset.selected).toBe('true'))
      const prior = shellToasts.value.map(t => t.id)
      await act(async () => { inspections[0]!(taskInspectionResponse('task-a', 'backlog', {
        task: gqlTask({ id: 'task-a', title: 'First' }),
      })) })
      await vi.waitFor(() => expect(shellToasts.value.some(t =>
        !prior.includes(t.id) && t.message.includes('task-a') && t.tone === 'warning')).toBe(true))
      expect(mutationOutbox.isTargetReconciling('task', 'task-a')).toBe(true)
      expect(answers).toHaveLength(1)
    }
  })

  it.each(['cancel', 'link-goal', 'claim'])('rechecks applied %s on the primary after a lost reply and list refresh', async action => {
    const id = 'task-73'
    const row = { id, title: 'Applied on the server' }
    const changed = action === 'cancel' ? gqlTask({ ...row, status: 'cancelled', cancelledBy: 'admin' })
      : action === 'claim' ? gqlTask({ ...row, status: 'claimed', assignee: 'admin' })
      : gqlTask({ ...row, goalId: 'goal-8' })
    let posts = 0
    let inspected = 0
    const read = taskLinkFetch(() => {
      inspected++
      return taskInspectionResponse(id, 'backlog', { task: changed })
    }, url => isTasksGql(url) ? gqlTasks([posts ? changed : gqlTask(row)]) : undefined)
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST' && /\/(mcp|cancel|link-goal)$/.test(String(input))) {
        posts++
        throw new TypeError('lost reply')
      }
      return read(input, init)
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${id}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const claim = await view.findByRole('button', { name: 'Claim (담당 잡기)' })
    if (action === 'claim') fireEvent.click(claim)
    else {
      await act(async () => {
        const result = action === 'cancel' ? await cancelTask(id, 'finished', taskWorkspace)
          : await linkGoal(id, 'goal-8', taskWorkspace)
        expect(result.ok).toBe(false)
        resourceCache.invalidateTopic('tasks')
        await loadTaskSources('manual')
      })
    }
    const recheck = () => view.getByRole<HTMLButtonElement>('button', { name: 'Task 상태 다시 확인' })
    await vi.waitFor(() => expect(recheck().disabled).toBe(false))
    expect(mutationOutbox.isTargetReconciling('task', id)).toBe(true)
    expect(inspected).toBe(0)
    fireEvent.click(recheck())
    await vi.waitFor(() => expect(mutationOutbox.isTargetReconciling('task', id)).toBe(false))
    expect(inspected).toBe(1)
    expect(posts).toBe(1)
  })

  it('verifies the same deletion before allowing a separate cleanup after a lost Task change', async () => {
    const id = 'task-past'
    let deletedAt = '2026-12-01T00:00:00Z'
    const posts: string[] = []
    globalThis.fetch = taskLinkFetch(
      () => taskInspectionResponse(id, 'deletion_recorded', { requestedAt: deletedAt, cleanup: 'REQUIRED' }),
      url => {
        if (url.endsWith('/cancel')) {
          posts.push('cancel')
          throw new TypeError('lost reply')
        }
        if (url.endsWith('/tasks/delete')) {
          posts.push('cleanup')
          return jsonResponse({ ok: true, task_id: id, task_deleted: true, workspace: taskWorkspace, status: 'already_absent', errors: [] })
        }
        return undefined
      }) as typeof fetch
    expect((await cancelTask(id, 'explanation', taskWorkspace)).ok).toBe(false)
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${id}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const view = within(container)
    const button = () => view.getByRole<HTMLButtonElement>('button', { name: '삭제 상태 다시 확인' })
    await vi.waitFor(() => expect(button().disabled).toBe(false))
    expect(detailButtonNames()).not.toContain('뒤처리 다시 하기')
    deletedAt = '2026-12-02T00:00:00Z'
    fireEvent.click(button())
    await vi.waitFor(() => expect(container.querySelector('.md-detail [role="alert"]')).toBeTruthy())
    expect(mutationOutbox.isTargetReconciling('task', id)).toBe(true)
    await vi.waitFor(() => expect(button().disabled).toBe(false))
    fireEvent.click(button())
    const cleanupButton = await view.findByRole<HTMLButtonElement>('button', { name: '뒤처리 다시 하기' })
    expect(mutationOutbox.isTargetReconciling('task', id)).toBe(false)
    expect(posts).toEqual(['cancel'])
    await vi.waitFor(() => expect(cleanupButton.disabled).toBe(false))
    fireEvent.click(cleanupButton)
    await vi.waitFor(() => expect(posts).toEqual(['cancel', 'cleanup']))
  })

  it('requires an explicit choice to stop tracking an earlier workspace without interpreting a namesake as proof', async () => {
    const id = 'task-moved'
    const row = gqlTask({ id, title: 'Another workspace' })
    const confirm = vi.fn<typeof window.confirm>().mockReturnValueOnce(false).mockReturnValueOnce(true)
    vi.stubGlobal('confirm', confirm)
    const fetchMock = taskLinkFetch(() => taskInspectionResponse(id, 'backlog', { task: row }), url => {
      if (url.endsWith('/cancel')) throw new TypeError('lost reply')
      return isTasksGql(url) ? gqlTasks([row]) : undefined
    })
    globalThis.fetch = fetchMock as typeof fetch
    expect((await cancelTask(id, '', { ...taskWorkspace, masc_root: '/previous/.masc' })).ok).toBe(false)
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId=${id}
      onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const button = () => within(container).getByRole<HTMLButtonElement>('button', { name: 'Task 상태 다시 확인' })
    await vi.waitFor(() => expect(button().disabled).toBe(false))
    fireEvent.click(button())
    await vi.waitFor(() => expect(confirm).toHaveBeenCalledTimes(1))
    await vi.waitFor(() => expect(button().disabled).toBe(false))
    expect(mutationOutbox.isTargetReconciling('task', id)).toBe(true)
    fireEvent.click(button())
    await vi.waitFor(() => expect(mutationOutbox.isTargetReconciling('task', id)).toBe(false))
    expect(confirm).toHaveBeenCalledTimes(2)
    expect(inspectedIds(fetchMock)).toEqual([])
    expect(requestedUrls(fetchMock, '/api/v1/dashboard/tasks/cancel')).toHaveLength(1)
    expect(shellToasts.value.some(t => t.tone === 'warning' && t.message.includes(id))).toBe(true)
  })

  it('TasksTab guards same-tick double-submit on transition/cancel and clears busyAction on sessionEpoch advance', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    let resolveTransition: ((res: Response) => void) | null = null
    let transitionCalls = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/ws/masc')
      if (init?.method === 'POST' && String(init.body ?? '').includes('masc_transition')) {
        transitionCalls += 1
        return new Promise<Response>((resolve) => { resolveTransition = resolve })
      }
      if (isTasksGql(url)) {
        return gqlTasks([
          gqlTask({ id: 'task-todo-1', title: 'Unclaimed task', status: 'todo', assignee: null, priority: 1, goalId: null }),
        ])
      }
      if (isTaskVerificationsRead(url)) return gqlVerificationRequests()
      if (url.startsWith('/graphql')) return gqlPlanning()
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="tasks" entityId="task-todo-1" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const getClaimBtn = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((b) => b.textContent?.trim() === 'Claim (담당 잡기)')!
    await vi.waitFor(() => expect(getClaimBtn()).toBeTruthy())

    // Same-tick double-click on Claim fires only one masc_transition call
    const claimBtn = getClaimBtn()
    fireEvent.click(claimBtn)
    fireEvent.click(claimBtn)
    await vi.waitFor(() => expect(resolveTransition).not.toBeNull())
    expect(transitionCalls).toBe(1)
    expect(getClaimBtn().disabled).toBe(true)

    // Advancing sessionEpoch clears wedged busyAction immediately so buttons re-enable in the new epoch
    act(() => { bumpSessionEpoch() })
    await vi.waitFor(() => expect(getClaimBtn().disabled).toBe(false))

    // Settling the stale transition does not show stale errors or re-disable buttons
    const finishStale = resolveTransition!
    resolveTransition = null
    await act(async () => {
      finishStale(jsonResponse({ jsonrpc: '2.0', id: '1', error: { code: -32000, message: 'stale failure' } }, 200))
    })
    expect(getClaimBtn().disabled).toBe(false)
    expect(transitionCalls).toBe(1)
  })

  it('GoalsTab handleVerificationVerdict blocks same-tick double-submit, reports Goal A failure via toast without clobbering Goal B, clears reason on success, and keeps epoch-scoped toast/invalidation on unmount', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const goals = [
      gqlGoal({
        id: 'goal-a',
        title: 'Goal Alpha',
        phase: 'EXECUTING',
        priority: 1,
        linkedTasks: [
          { taskId: 'task-a', title: 'Task A', priority: 1, lifecycle: { __typename: 'TaskAwaitingVerification', assigneeName: 'sangsu' } },
        ],
      }),
      gqlGoal({
        id: 'goal-b',
        title: 'Goal Beta',
        phase: 'EXECUTING',
        priority: 2,
        linkedTasks: [
          { taskId: 'task-b', title: 'Task B', priority: 1, lifecycle: { __typename: 'TaskAwaitingVerification', assigneeName: 'sangsu' } },
        ],
      }),
    ]
    const verifications = [
      gqlVerificationRequest({ requestId: 'vr-a', taskId: 'task-a', taskTitle: 'Task A', submittedBy: 'sangsu' }),
      gqlVerificationRequest({ requestId: 'vr-b', taskId: 'task-b', taskTitle: 'Task B', submittedBy: 'sangsu' }),
    ]
    const verdictResolvers: Array<(res: Response) => void> = []
    const verdictPayloads: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply(taskWorkspace.base_path)
      if (url === '/api/v1/verification/verdict' && init?.method === 'POST') {
        verdictPayloads.push(JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>)
        return new Promise<Response>((resolve) => { verdictResolvers.push(resolve) })
      }
      if (isGoalsVerificationRead(url, init)) return gqlVerificationRequests({ requests: verifications })
      if (isPublishedArtifactsRead(url, init)) return gqlPublishedArtifacts()
      if (url.startsWith('/graphql')) return gqlGoals(goals)
      return jsonResponse({})
    }) as typeof fetch

    render(
      html`<${RoutedScreen} screen=${WorkWorkspace} subroute="goals" entityId="goal-a" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
      { container },
    )
    const approveButton = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((b) => b.textContent?.trim() === '검증 승인')
    const rejectButton = () => [...container.querySelectorAll<HTMLButtonElement>('.md-detail button')]
      .find((b) => b.textContent?.trim() === '검증 반려')

    await vi.waitFor(() => {
      expect(approveButton()).toBeTruthy()
      expect(container.querySelector('input[aria-label="검증 vr-a 반려 사유"]')).not.toBeNull()
    })

    // 1. Two synchronous clicks in one tick must issue exactly 1 POST /api/v1/verification/verdict
    const btnA = approveButton()!
    act(() => {
      btnA.click()
      btnA.click()
    })
    await vi.waitFor(() => expect(verdictResolvers).toHaveLength(1))
    expect(verdictPayloads).toHaveLength(1)
    expect(verdictPayloads[0]).toMatchObject({ task_id: 'task-a', verification_id: 'vr-a', verdict: 'approve', expected_workspace: taskWorkspace })

    // 2. Switch Goal A -> Goal B while verdict A is pending, then fail A -> Goal B shows no inline banner, while Goal A failure toast surfaces
    const goalBRow = [...container.querySelectorAll<HTMLButtonElement>('.md-master .wk-row-btn')]
      .find((b) => b.textContent?.includes('Goal Beta'))!
    fireEvent.click(goalBRow)
    await vi.waitFor(() => {
      expect(container.querySelector('input[aria-label="검증 vr-b 반려 사유"]')).not.toBeNull()
    })

    await act(async () => {
      verdictResolvers[0]!(jsonResponse({ ok: false, error: 'verdict failed for goal-a' }, 500))
      await Promise.resolve()
    })
    await flushUi()
    expect(container.querySelector('.md-detail .wk-notice--err')).toBeNull()
    expect(shellToasts.value.some((t) => t.tone === 'error' && t.message.includes('Goal Alpha'))).toBe(true)

    // 3. Succeeding verdict on Goal B clears its verdict reason input
    const reasonInputB = container.querySelector<HTMLInputElement>('input[aria-label="검증 vr-b 반려 사유"]')!
    fireEvent.input(reasonInputB, { target: { value: 'missing proof artifacts' } })
    expect(reasonInputB.value).toBe('missing proof artifacts')

    fireEvent.click(rejectButton()!)
    await vi.waitFor(() => expect(verdictResolvers).toHaveLength(2))
    await act(async () => {
      verdictResolvers[1]!(jsonResponse({ ok: true, task_id: 'task-b', verification_id: 'vr-b', verdict: 'reject', noop: false, workspace: taskWorkspace }))
      await Promise.resolve()
    })
    await vi.waitFor(() => {
      const updatedInput = container.querySelector<HTMLInputElement>('input[aria-label="검증 vr-b 반려 사유"]')!
      expect(updatedInput.value).toBe('')
    })

    // 4. Unmounting GoalsTab within the same epoch while verdict is pending still pushes completion toast & invalidates verification cache
    await vi.waitFor(() => expect(resourceCache.peek('work:goals:verification')).toMatchObject({ kind: 'value', stale: false }))
    resetShellStateForTests()
    fireEvent.click(approveButton()!)
    await vi.waitFor(() => expect(verdictResolvers).toHaveLength(3))
    render(null, { container })
    await act(async () => {
      verdictResolvers[2]!(jsonResponse({ ok: true, task_id: 'task-b', verification_id: 'vr-b', verdict: 'approve', noop: false, workspace: taskWorkspace }))
      await Promise.resolve()
    })
    await flushUi()
    expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('vr-b'))).toBe(true)
    expect(resourceCache.peek('work:goals:verification')).toMatchObject({ kind: 'value', stale: true })
  })

  it('Inbox channel_gate refresh unlocks reconciling gate_mode/gate_external_mode on Mode_unavailable and Mode_invalid, but stays locked on transport or missing mode', async () => {
    resourceCache.clearAll()
    mutationOutbox.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    const posts: string[] = []
    let gateReplyMode: 'transport_error' | 'missing_mode' | 'unavailable_and_invalid' = 'transport_error'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/scheduled-automation/failures')) return jsonResponse({
        schema: 'masc.dashboard.schedule_failures.v1', status: 'ok', schedule_store_known: true,
        requests: [], truncated: false, next_cursor: null,
      })
      if (url.endsWith('/gate/mode') || url.endsWith('/gate/external-mode')) {
        posts.push(url)
        return jsonResponse({ error: 'upstream lost' }, 502)
      }
      if (isKeeperToolApprovalsRead(url)) return jsonResponse({ data: keeperToolApprovalsData([]) })
      if (isKeeperAsksOpenRead(url)) return jsonResponse({ data: gqlKeeperAsksListData([]) })
      if (isDashboardGateRead(url)) {
        if (gateReplyMode === 'transport_error') {
          return jsonResponse({ error: 'gateway unavailable' }, 503)
        }
        if (gateReplyMode === 'missing_mode') {
          return jsonResponse({
            data: gqlDashboardGateData({
              hitl: gqlDashboardGateHitl({ gateMode: null, externalGateMode: null }),
            }),
          })
        }
        return jsonResponse({
          data: gqlDashboardGateData({
            hitl: gqlDashboardGateHitl({
              gateMode: {
                __typename: 'DashboardGateModeUnavailable',
                mode: 'AUTO_JUDGE',
                configured: true,
                readError: 'judge lane not ready',
              },
              externalGateMode: {
                __typename: 'DashboardGateModeInvalid',
                mode: 'MANUAL',
                configured: true,
                readError: 'corrupt mode file',
              },
            }),
          }),
        })
      }
      if (url.startsWith('/graphql')) return gqlPlanning([])
      return jsonResponse({})
    }) as typeof fetch

    await expect(setGateMode('manual')).rejects.toThrow()
    await expect(setExternalGateMode('manual')).rejects.toThrow()
    expect(posts).toHaveLength(2)
    await mutationOutbox.submit(
      { domain: 'schedule', actionKind: 'schedule_cancel', targetId: 'daily', payload: {} },
      async () => ({ ok: false, error: { kind: 'network', status: null, code: 'offline', message: 'offline', retryable: true } }),
    )
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_mode)).toBe(true)
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_external_mode)).toBe(true)

    // 1. Transport 503 on DashboardGateQuery MUST keep both reconciling locks active.
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await flushUi(10)
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_mode)).toBe(true)
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_external_mode)).toBe(true)

    // 2. Missing mode fields in DashboardGateQuery MUST NOT unlock either mode lock.
    gateReplyMode = 'missing_mode'
    const refreshBtn = () => [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.includes('다시 읽기') || b.getAttribute('aria-label')?.includes('새로고침'))!
    expect(refreshBtn()).toBeTruthy()
    fireEvent.click(refreshBtn())
    await flushUi(10)
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_mode)).toBe(true)
    expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_external_mode)).toBe(true)

    // 3. Authoritative DashboardGateModeUnavailable & DashboardGateModeInvalid MUST unlock both locks so recovery writes can proceed.
    gateReplyMode = 'unavailable_and_invalid'
    resourceCache.invalidateKey('work:inbox:channel-gate')
    render(null, { container })
    render(html`<${RoutedScreen} screen=${WorkWorkspace} subroute="inbox" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    await vi.waitFor(() => {
      expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_mode)).toBe(false)
      expect(mutationOutbox.isTargetReconciling('approval', gateModeTarget.gate_external_mode)).toBe(false)
    })
    expect(resourceCache.peek('work:inbox:schedule-failures')).toMatchObject({ kind: 'value', data: [] })
    expect(mutationOutbox.isTargetReconciling('schedule', 'daily')).toBe(true)
    expect(posts).toHaveLength(2)
  })
})
