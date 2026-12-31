// @vitest-environment happy-dom
import { act, cleanup, fireEvent, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { navigate, resetRouterForTests, resolveRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlDashboardGateData,
  gqlDashboardGatePendingItem,
  gqlDashboardGateResolvedItem,
  gqlKeeperAskFromRest,
  gqlKeeperAsksListData,
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationPageData,
  isDashboardGateRead,
  isKeeperAsksOpenRead,
} from '../../test-support/gate-graphql'
import { isKeeperToolApprovalsRead, keeperToolApprovalsData } from '../../test-support/keeper-tool-approvals'
import { renderInShell as render } from '../../test-support/relay-shell'
import { routed } from '../../test-support/routed-screen'
import { GoalsTab } from '../../test-support/ready-goals-tab'
import { InboxTab } from './inbox-tab'
import { scheduleDate } from './schedule-observation'
import { SchedulesTab } from './schedules-tab'
import { TasksTab } from './tasks-tab'

function gqlTaskRow(id: string, title: string, assignee: string, goalId: string | null = null) {
  return {
    id: btoa(`Task:${id}`),
    taskId: id,
    contract: null,
    title,
    description: '',
    priority: 2,
    createdAt: '',
    lastTransitionAt: '',
    goalId,
    lifecycle: { __typename: 'TaskInProgress', assigneeName: assignee },
    unansweredRejection: null,
    flawRejections: [],
    handoff: null,
  }
}

function gqlGoalRow(id: string, title: string, condition: string) {
  const criterionRevision = `rev-${id}`
  return {
    id: btoa(`Goal:${id}`),
    goalId: id,
    criterionRevision,
    title,
    measure: { __typename: 'GoalDoneWhenMeasure', condition },
    procedure: 'Verify',
    dueDate: null,
    priority: 1,
    phase: { kind: 'EXECUTING', resumePhase: null },
    lastReviewNote: null,
    createdAt: '2026-12-07T00:00:00Z',
    updatedAt: '2026-12-07T00:00:00Z',
    criterionReview: { __typename: 'GoalCriterionReviewUnchecked', unchecked: true },
    verification: {
      __typename: 'GoalVerificationRecord',
      goalId: id,
      completion: { __typename: 'GoalCompletionIdle', idle: true },
    },
    linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 0, archived: 0 },
    tasks: [],
    pendingApprovalCount: 0,
    activity: {
      __typename: 'GoalActivityUnavailable',
      unavailable: true,
      detail: 'No timestamp candidate parsed for this goal',
    },
    measurement: { __typename: 'GoalMeasurementNotRecorded', criterionRevision },
  }
}

function scheduleFixture(overrides: Record<string, unknown>) {
  return {
    schedule_id: 'sched-default',
    schedule_instance_id: 'inst-default',
    status: 'scheduled',
    payload_summary: 'Default schedule',
    payload_keeper_name: 'desk',
    payload_target: 'keeper:desk',
    next_due_at_iso: '2026-12-10T09:00:00Z',
    due_at_iso: '2026-12-10T09:00:00Z',
    payload: {
      kind: 'masc.keeper_wake',
      body: { keeper_name: 'desk', message: 'Check ledger', title: 'Default schedule' },
    },
    ...overrides,
  }
}

function dispatchWindowKey(init: KeyboardEventInit) {
  act(() => {
    window.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, ...init }))
  })
}

describe('work search and keyboard UX', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetPortraitCacheForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    resetRouterForTests('/work/schedules')
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(600)
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
      width: 600,
      height: 600,
      top: 0,
      left: 0,
      bottom: 600,
      right: 600,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    } as DOMRect)
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetPortraitCacheForTests()
    resetAuthStateForTests()
    resetRouterForTests()
  })

  it('SchedulesTab: `/` focuses search, filters rows with count and day dividers, Escape clears then blurs, j/k/Home/End move aria-current', async () => {
    const schedules = [
      scheduleFixture({
        schedule_id: 'sched-alpha',
        schedule_instance_id: 'inst-alpha',
        payload_summary: 'Morning digest',
        payload_keeper_name: 'alpha',
        payload_target: 'keeper:alpha',
        status: 'scheduled',
        next_due_at_iso: '2026-12-10T09:00:00Z',
        due_at_iso: '2026-12-10T09:00:00Z',
        recurrence_kind: 'interval',
        recurrence_summary: 'every 1800s',
        recurrence: { kind: 'interval', interval_sec: 1800 },
        payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'alpha', message: 'Summarize PR queue', title: 'Morning digest' } },
      }),
      scheduleFixture({
        schedule_id: 'sched-beta',
        schedule_instance_id: 'inst-beta',
        payload_summary: 'Evening audit',
        payload_keeper_name: 'beta',
        payload_target: 'keeper:beta',
        status: 'failed',
        next_due_at_iso: '2026-12-11T18:00:00Z',
        due_at_iso: '2026-12-11T18:00:00Z',
        last_wake: { status: 'failed', error: 'timeout-gate' },
        payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'beta', message: 'Verify audit trail', title: 'Evening audit' } },
      }),
      scheduleFixture({
        schedule_id: 'sched-gamma',
        schedule_instance_id: 'inst-gamma',
        payload_summary: 'Weekly cleanup',
        payload_keeper_name: 'gamma',
        payload_target: 'keeper:gamma',
        status: 'scheduled',
        next_due_at_iso: '2026-12-12T22:00:00Z',
        due_at_iso: '2026-12-12T22:00:00Z',
        payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'gamma', message: 'Prune stale cache', title: 'Weekly cleanup' } },
      }),
    ]

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        return Response.json({
          data: gqlScheduledAutomationPageData(
            schedules.map(gqlScheduleRequestFromRest),
            {
              activeOnlySelector: Boolean(gql.vars.activeOnly),
              payloadTargetSelector: null,
              requestCount: schedules.length,
              keeperTargets: ['alpha', 'beta', 'gamma'],
            },
          ),
        })
      }
      if (gql?.op === 'ScheduledAutomationDetailQuery') {
        const match = schedules.find((s) => s.schedule_id === gql.vars.scheduleId) ?? schedules[0]!
        return Response.json({ data: gqlScheduledAutomationDetailData(gqlScheduleRequestFromRest(match), []) })
      }
      return Response.json({})
    }))

    resetRouterForTests('/work/schedules')
    const route = resolveRoute('/work/schedules')
    const view = render(routed(SchedulesTab, {
      subroute: route.subroute,
      entityId: route.entityId,
      onNavigate: navigate,
      onInspect: vi.fn(),
    }))

    await waitFor(() => expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(3))

    const search = view.getByTestId('schedules-search') as HTMLInputElement
    expect(search.getAttribute('data-shortcut-search')).toBe('true')
    const dayDividers = () => [...view.container.querySelectorAll('.wk-schedule-day')].map((el) => el.textContent?.trim())
    const currentRowTitle = () => view.container.querySelector('.wk-schedule-row[aria-current="true"] .wk-schedule-row-title')?.textContent

    const expectedDays = [
      scheduleDate('2026-12-10T09:00:00Z'),
      scheduleDate('2026-12-11T18:00:00Z'),
      scheduleDate('2026-12-12T22:00:00Z'),
    ]
    expect(dayDividers()).toEqual(expectedDays)

    // `/` focuses search input
    dispatchWindowKey({ key: '/' })
    expect(document.activeElement).toBe(search)

    // Filter by error text / status label recomputes count and day dividers
    fireEvent.input(search, { target: { value: 'timeout-gate' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(1))
    expect(view.getByTestId('schedules-filter-count').textContent).toBe('1 / 3')
    expect(dayDividers()).toEqual([expectedDays[1]])
    expect(view.container.querySelector('.wk-schedule-row-title')?.textContent).toBe('Evening audit')

    // Filter by humanized repeat label
    fireEvent.input(search, { target: { value: '30분마다' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(1))
    expect(dayDividers()).toEqual([expectedDays[0]])

    // Empty filtered state
    fireEvent.input(search, { target: { value: 'no-matching-schedule' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(0))
    expect(view.getByTestId('schedules-filter-count').textContent).toBe('0 / 3')
    expect(view.container.textContent).toContain('검색 조건에 맞는 예약이 없습니다.')

    // First Escape clears query without blurring; second Escape blurs
    fireEvent.keyDown(search, { key: 'Escape' })
    await waitFor(() => expect(search.value).toBe(''))
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(3)
    expect(view.queryByTestId('schedules-filter-count')).toBeNull()

    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)

    // j / k / End / Home move aria-current across rows
    expect(currentRowTitle()).toBe('Morning digest')
    dispatchWindowKey({ key: 'j', code: 'KeyJ' })
    await waitFor(() => expect(currentRowTitle()).toBe('Evening audit'))
    dispatchWindowKey({ key: 'End' })
    await waitFor(() => expect(currentRowTitle()).toBe('Weekly cleanup'))
    dispatchWindowKey({ key: 'k', code: 'KeyK' })
    await waitFor(() => expect(currentRowTitle()).toBe('Evening audit'))
    dispatchWindowKey({ key: 'Home' })
    await waitFor(() => expect(currentRowTitle()).toBe('Morning digest'))
  })

  it('InboxTab: `/` focuses search, filters open queue and 24h Decisions with count, Escape clears then blurs, Home/End move selection', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
      if (isKeeperToolApprovalsRead(url)) {
        return Response.json({
          data: keeperToolApprovalsData([
            {
              approvalId: 'ta-1',
              toolCallId: 'tc-1',
              keeperName: 'alpha',
              tool: 'deploy_prod',
              question: 'Approve production deploy?',
              askedAt: 1_700_000_100,
              timeoutSec: 600,
            },
          ]),
        })
      }
      if (isKeeperAsksOpenRead(url)) {
        return Response.json({
          data: gqlKeeperAsksListData([
            gqlKeeperAskFromRest({
              ask_id: 'ask-99',
              keeper: 'beta',
              asked_at: 1_700_000_200,
              context: 'Release note check',
              questions: [
                { question_id: 'q1', header: 'Release headline', prompt: 'Ship changelog?', mode: 'single', choices: [] },
              ],
            }),
          ]),
        })
      }
      if (isDashboardGateRead(url)) {
        return Response.json({
          data: gqlDashboardGateData({
            approvalQueue: {
              __typename: 'DashboardGateApprovalQueueReady',
              items: [
                gqlDashboardGatePendingItem({
                  approvalId: 'gate-7',
                  keeperName: 'gamma',
                  toolName: 'slack_post',
                  requestedAt: 1_700_000_300,
                }),
              ],
            },
            recentResolved: {
              __typename: 'DashboardGateRecentResolvedReady',
              items: [
                gqlDashboardGateResolvedItem({
                  approvalId: 'res-1',
                  keeperName: 'alpha',
                  toolName: 'fs_write',
                  decisionKind: 'APPROVE',
                  decisionReason: null,
                  actor: 'admin-one',
                  resolvedAt: 1_782_522_200,
                }),
                gqlDashboardGateResolvedItem({
                  approvalId: 'res-2',
                  keeperName: 'zeta',
                  toolName: 'shell_exec',
                  decisionKind: 'REJECT',
                  decisionReason: 'unsafe-flag',
                  actor: 'admin-two',
                  resolvedAt: 1_782_522_100,
                }),
              ],
              page: { returned: 2, matched: 2, limit: 20, windowMinutes: 1440, truncated: false, scanExhausted: false },
            },
          }),
        })
      }
      if (graphqlOperation(url, init) === 'InboxGoalsQuery') {
        return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      }
      if (url.includes('/scheduled-automation/failures')) {
        return Response.json({ failures: [] })
      }
      return Response.json({})
    }))

    resetRouterForTests('/work/inbox')
    const view = render(routed(InboxTab, { subroute: 'inbox', onNavigate: navigate, onInspect: vi.fn() }))

    await waitFor(() => expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(3))

    const search = view.getByTestId('inbox-search') as HTMLInputElement
    const selectedTitle = () => view.container.querySelector('.wk-row-btn[data-selected="true"] .wk-row-title')?.textContent ?? ''

    // `/` focuses inbox-search
    dispatchWindowKey({ key: '/' })
    expect(document.activeElement).toBe(search)

    // Filter open queue updates rows & inbox-filter-count
    fireEvent.input(search, { target: { value: 'release headline' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(1))
    expect(view.getByTestId('inbox-filter-count').textContent).toBe('1 / 3')
    expect(view.container.querySelector('.wk-row-title')?.textContent).toContain('Release headline')

    // Escape clears query, second Escape blurs
    fireEvent.keyDown(search, { key: 'Escape' })
    await waitFor(() => expect(search.value).toBe(''))
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(3)
    expect(view.queryByTestId('inbox-filter-count')).toBeNull()
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)

    // Home / End move selection across open queue rows
    dispatchWindowKey({ key: 'End' })
    await waitFor(() => expect(selectedTitle()).toContain('slack_post'))
    dispatchWindowKey({ key: 'Home' })
    await waitFor(() => expect(selectedTitle()).toContain('deploy_prod'))

    // Switch to 24시간 결정 and verify search filters DataTable rows
    const auditChip = [...view.container.querySelectorAll<HTMLButtonElement>('.wk-chip')]
      .find((btn) => btn.textContent?.includes('24시간 결정'))!
    fireEvent.click(auditChip)
    await waitFor(() => expect(view.container.querySelectorAll('tbody tr')).toHaveLength(2))

    dispatchWindowKey({ key: '/' })
    expect(document.activeElement).toBe(view.getByTestId('inbox-search'))

    fireEvent.input(view.getByTestId('inbox-search'), { target: { value: 'unsafe-flag' } })
    await waitFor(() => expect(view.container.querySelectorAll('tbody tr')).toHaveLength(1))
    expect(view.getByTestId('inbox-filter-count').textContent).toBe('1 / 2')
    expect(view.container.querySelector('tbody tr')?.textContent).toContain('shell_exec')
  })

  it('TasksTab: `/` focuses search standalone, Escape clears non-empty then blurs, Home/End move selection', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const operation = graphqlOperation(url, init)
      if (operation === 'TaskSourcesPlanningQuery') {
        return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      }
      if (operation === 'TaskSourcesExecutionQuery') {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              currentTasks: [
                gqlTaskRow('task-1', 'Alpha Task', 'alice'),
                gqlTaskRow('task-2', 'Beta Task', 'bob'),
                { ...gqlTaskRow('task-3', 'Gamma Task', 'carol'),
                  contract: { completionContract: ['기록을 다시 읽는다'], requiredEvidence: ['저장 결과', '조회 결과'] } },
              ],
              backlog: { todo: 0, claimed: 0, inProgress: 3, awaitingVerification: 0, done: 0, cancelled: 0 },
            },
          },
        })
      }
      if (operation === 'TaskVerificationsReadQuery') {
        return Response.json({ data: { verificationRequests: { total: 0, truncated: false, backlogError: null, backlogRecovery: null, awaitingUnresolvedTotal: null, unreadableTotal: null, requests: [] } } })
      }
      return Response.json({})
    }))

    resetRouterForTests('/work/tasks')
    const view = render(routed(TasksTab, { subroute: 'tasks', onNavigate: navigate, onInspect: vi.fn() }))

    await waitFor(() => expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(3))

    const search = view.container.querySelector<HTMLInputElement>('[data-shortcut-search="true"]')!
    const selectedTitle = () => view.container.querySelector('.wk-row-btn[data-selected="true"] .wk-row-title')?.textContent

    dispatchWindowKey({ key: '/' })
    expect(document.activeElement).toBe(search)

    fireEvent.input(search, { target: { value: 'Beta' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(1))

    fireEvent.keyDown(search, { key: 'Escape' })
    await waitFor(() => expect(search.value).toBe(''))
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelectorAll('.wk-row-btn')).toHaveLength(3)

    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)

    dispatchWindowKey({ key: 'End' })
    await waitFor(() => expect(selectedTitle()).toBe('Gamma Task'))
    const criteria = await view.findByRole('region', { name: '등록할 때 정한 기준' })
    expect(Array.from(criteria.querySelectorAll('li'), item => item.textContent))
      .toEqual(['기록을 다시 읽는다', '저장 결과', '조회 결과'])
    dispatchWindowKey({ key: 'Home' })
    await waitFor(() => expect(selectedTitle()).toBe('Alpha Task'))
    expect(view.queryByRole('region', { name: '등록할 때 정한 기준' })).toBeNull()
  })

  it('GoalsTab: `/` focuses search standalone, Escape clears non-empty then blurs, Home/End move selection', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'GoalsTabReadsVerificationRequestsQuery') {
        return Response.json({
          data: {
            verificationRequests: {
              total: 0,
              truncated: false,
              backlogError: null,
              backlogRecovery: null,
              awaitingUnresolvedTotal: null,
              unreadableTotal: null,
              requests: [],
            },
          },
        })
      }
      if (url.startsWith('/graphql')) {
        return Response.json({
          data: {
            goals: {
              __typename: 'GoalsSnapshot',
              goals: [
                gqlGoalRow('goal-1', 'Alpha Goal', 'alpha done'),
                gqlGoalRow('goal-2', 'Beta Goal', 'beta done'),
                gqlGoalRow('goal-3', 'Gamma Goal', 'gamma done'),
              ],
            },
          },
        })
      }
      return Response.json({})
    }))

    resetRouterForTests('/work/goals')
    const view = render(routed(GoalsTab, { subroute: 'goals', onNavigate: navigate, onInspect: vi.fn() }))

    await waitFor(() => expect(view.container.querySelectorAll('.wk-goal-row')).toHaveLength(3))

    const search = view.container.querySelector<HTMLInputElement>('[data-shortcut-search="true"]')!
    const selectedTitle = () => view.container.querySelector('.wk-goal-row[data-selected="true"] .wk-row-title')?.textContent

    dispatchWindowKey({ key: '/' })
    expect(document.activeElement).toBe(search)

    fireEvent.input(search, { target: { value: 'Beta' } })
    await waitFor(() => expect(view.container.querySelectorAll('.wk-goal-row')).toHaveLength(1))

    fireEvent.keyDown(search, { key: 'Escape' })
    await waitFor(() => expect(search.value).toBe(''))
    expect(document.activeElement).toBe(search)
    expect(view.container.querySelectorAll('.wk-goal-row')).toHaveLength(3)

    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)

    dispatchWindowKey({ key: 'End' })
    await waitFor(() => expect(selectedTitle()).toBe('Gamma Goal'))
    dispatchWindowKey({ key: 'Home' })
    await waitFor(() => expect(selectedTitle()).toBe('Alpha Goal'))
  })
})
