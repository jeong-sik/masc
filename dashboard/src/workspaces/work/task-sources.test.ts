import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { extractObserverTopics, observerFrame } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation, parseGraphqlRequest } from '../../test-support/graphql-request'
import { gqlScheduledAutomationPageData } from '../../test-support/gate-graphql'
import { schedulePagePath } from './schedule-observation'
import { loadSchedulePage } from './schedule-read'
import { executionKey, loadTaskSources, type ExecutionTasks } from './task-sources'

afterEach(() => {
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

function countTaskAndScheduleReads() {
  authSession.value = makeSignedInSession({ role: 'worker' })
  const page = schedulePagePath(true, 'reviewer')
  const reads = { planning: 0, execution: 0, schedules: 0 }
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const gql = parseGraphqlRequest(input, init)
    if (gql?.op === 'ScheduledAutomationPageQuery') {
      expect(gql.vars).toEqual({ activeOnly: true, payloadTarget: 'keeper:reviewer', cursor: null })
      reads.schedules++
      return Response.json({ data: gqlScheduledAutomationPageData([], { payloadTargetSelector: 'keeper:reviewer' }) })
    }
    const operation = graphqlOperation(url, init)
    if (operation === 'TaskSourcesPlanningQuery') {
      reads.planning++
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (operation === 'TaskSourcesExecutionQuery') {
      reads.execution++
      return Response.json({
        data: {
          tasks: {
            __typename: 'TasksSnapshot',
            currentTasks: [],
            backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 0, done: 0, cancelled: 0 },
          },
        },
      })
    }
    throw new Error(`Unexpected read ${url}`)
  })
  const read = async () => {
    const [, schedule] = await Promise.all([loadTaskSources('sse'), loadSchedulePage(page, 'sse')])
    expect(schedule).toMatchObject({ kind: 'value', stale: false, data: { state: 'available' } })
  }
  return { reads, read }
}

// The observer marks the cached answers filed under a name a frame carries stale.
const announce = (data: object) => resourceCache.invalidateTopics(
  extractObserverTopics(observerFrame('message', JSON.stringify(data))),
)
const topicNotice = (topic: string) =>
  ({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['workspace'] })
const datasetNotice = (dataset: string) => ({ type: 'workspace_dataset_changed', dataset })
const keeperNotice = (topic: string, keeper: string) =>
  ({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['keeper', keeper] })

it('keeps Task reads fresh for schedule changes', async () => {
  const { reads, read } = countTaskAndScheduleReads()
  await read()
  // The queue belongs to a Keeper the page does not list.
  for (const notice of [topicNotice('scheduled_automation'), keeperNotice('keeper_queue', 'acme-porter')]) {
    const previous = reads.schedules
    announce(notice)
    await read()
    expect(reads).toEqual({ planning: 1, execution: 1, schedules: previous + 1 })
  }
})

it('reads the planning list again for a Goal notice and both Task lists for a backlog or verification notice', async () => {
  const { reads, read } = countTaskAndScheduleReads()
  await read()
  // `Query.planning` is the Goal projection; `Query.tasks` does not read the Goal store.
  announce(datasetNotice('goals'))
  await read()
  expect(reads).toEqual({ planning: 2, execution: 1, schedules: 1 })
  announce(datasetNotice('backlog'))
  await read()
  expect(reads).toEqual({ planning: 3, execution: 2, schedules: 1 })
  announce(datasetNotice('verification_requests'))
  await read()
  expect(reads).toEqual({ planning: 4, execution: 3, schedules: 1 })
  announce(topicNotice('verification_requests'))
  await read()
  expect(reads).toEqual({ planning: 5, execution: 4, schedules: 1 })
})


it('decodes Query.tasks lifecycles, TaskHandoff variants, unansweredRejection, backlog omitted count, and TasksBacklogUnavailable', async () => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  let unavailable = false
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const operation = graphqlOperation(url, init)
    if (operation === 'TaskSourcesPlanningQuery') {
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (operation === 'TaskSourcesExecutionQuery') {
      if (unavailable) {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksBacklogUnavailable',
              detail: 'backlog.json corrupt',
            },
          },
        })
      }
      return Response.json({
        data: {
          tasks: {
            __typename: 'TasksSnapshot',
            currentTasks: [
              {
                id: btoa('Task:t-decoded'),
                taskId: 't-decoded',
                contract: { completionContract: ['saved'], requiredEvidence: ['a log', 'a report'] },
                title: 'Decoded handoff task',
                description: 'Verify handoff mapping',
                priority: 1,
                createdAt: '2026-12-07T00:00:00Z',
                lastTransitionAt: '2026-12-07T01:00:00Z',
                goalId: 'goal-1',
                lifecycle: { __typename: 'TaskAwaitingVerification', assigneeName: 'sangsu', verificationId: 'vr-1' },
                unansweredRejection: { committedAt: '2026-12-07T02:00:00Z', delivery: 'DELIVERED' },
                flawRejections: [
                  {
                    verificationId: 'vr-0',
                    authorityKind: 'SYSTEM_LLM_AGENT',
                    authorityActor: 'judge-1',
                    flaws: [{ flawId: 'alt-text', description: 'Three images have no alt text' }],
                    progress: { __typename: 'TaskFlawProgressFirst', first: true },
                    rejectedAt: '2026-12-07T00:30:00Z',
                  },
                  {
                    verificationId: 'vr-00',
                    authorityKind: 'HUMAN_OPERATOR',
                    authorityActor: 'op-1',
                    flaws: [
                      { flawId: 'alt-text', description: 'The hero image has no alt text' },
                      { flawId: 'focus-order', description: 'Tab skips the form' },
                    ],
                    progress: {
                      __typename: 'TaskFlawProgressNotShrinking',
                      previous: [{ flawId: 'alt-text', description: 'Three images have no alt text' }],
                    },
                    rejectedAt: '2026-12-07T00:45:00Z',
                  },
                ],
                handoff: {
                  __typename: 'TaskHandoffDecoded',
                  summary: 'Ready for review',
                  reason: 'blocked on schema',
                  nextStep: 'run tests',
                  failureMode: null,
                  evidenceRefs: ['  ref-1 ', '', 'ref-2'],
                  updatedAt: '2026-12-07T01:30:00Z',
                  updatedBy: 'sangsu',
                },
              },
              {
                id: btoa('Task:t-unreadable'),
                taskId: 't-unreadable',
                contract: { completionContract: ['saved'], requiredEvidence: [null] },
                title: 'Unreadable handoff task',
                description: '',
                priority: 3,
                createdAt: '2026-12-07T00:00:00Z',
                lastTransitionAt: '2026-12-07T03:00:00Z',
                goalId: null,
                lifecycle: { __typename: 'TaskCancelled', cancelledBy: 'admin', reason: 'superseded' },
                unansweredRejection: null,
                flawRejections: [
                  {
                    verificationId: 'vr-9',
                    authorityKind: 'SYSTEM_LLM_AGENT',
                    authorityActor: 'judge-2',
                    flaws: [{ flawId: 'alt-text', description: 'The logo has no alt text' }],
                    progress: { __typename: 'TaskFlawProgressFirst', first: true },
                    rejectedAt: '2026-12-07T02:30:00Z',
                  },
                ],
                handoff: { __typename: 'TaskHandoffUnreadable', detail: 'invalid JSON shape' },
              },
            ],
            backlog: { todo: 0, claimed: 0, inProgress: 0, awaitingVerification: 1, done: 5, cancelled: 1 },
          },
        },
      })
    }
    throw new Error(`Unexpected read ${url}`)
  })

  await loadTaskSources('mount')
  const obs = resourceCache.peek<ExecutionTasks>(executionKey)
  expect(obs?.kind).toBe('value')
  if (obs?.kind === 'value') {
    expect(obs.data.omitted).toBe(5)
    expect(obs.data.retained).toBe(false)
    expect(obs.data.tasks).toEqual([
      {
        id: 't-decoded',
        criteria: { kind: 'read', completion: ['saved'], evidence: ['a log', 'a report'] },
        title: 'Decoded handoff task',
        description: 'Verify handoff mapping',
        priority: 1,
        status: 'AwaitingVerification',
        assignee: 'sangsu',
        goalId: 'goal-1',
        verificationId: 'vr-1',
        createdAt: '2026-12-07T00:00:00Z',
        updatedAt: '2026-12-07T01:00:00Z',
        cancelledBy: null,
        cancelReason: null,
        unansweredRejection: {
          kind: 'read',
          committedAtMs: Date.parse('2026-12-07T02:00:00Z'),
          delivery: 'delivered',
        },
        flawRejections: {
          kind: 'read',
          rows: [
            {
              verificationId: 'vr-0',
              authorityKind: 'system_llm_agent',
              authorityActor: 'judge-1',
              flaws: [{ id: 'alt-text', description: 'Three images have no alt text' }],
              progress: { kind: 'first' },
              rejectedAt: '2026-12-07T00:30:00Z',
            },
            {
              verificationId: 'vr-00',
              authorityKind: 'human_operator',
              authorityActor: 'op-1',
              flaws: [
                { id: 'alt-text', description: 'The hero image has no alt text' },
                { id: 'focus-order', description: 'Tab skips the form' },
              ],
              progress: {
                kind: 'not_shrinking',
                previous: [{ id: 'alt-text', description: 'Three images have no alt text' }],
              },
              rejectedAt: '2026-12-07T00:45:00Z',
            },
          ],
        },
        handoff: {
          kind: 'readable',
          context: {
            summary: 'Ready for review',
            reason: 'blocked on schema',
            next_step: 'run tests',
            failure_mode: null,
            evidence_refs: ['ref-1', 'ref-2'],
            updated_at: '2026-12-07T01:30:00Z',
            updated_by: 'sangsu',
          },
        },
      },
      {
        id: 't-unreadable',
        criteria: { kind: 'unreadable' },
        title: 'Unreadable handoff task',
        description: null,
        priority: 3,
        status: 'Cancelled',
        assignee: null,
        goalId: null,
        verificationId: null,
        createdAt: '2026-12-07T00:00:00Z',
        updatedAt: '2026-12-07T03:00:00Z',
        cancelledBy: 'admin',
        cancelReason: 'superseded',
        unansweredRejection: null,
        // The same flaw id names another flaw on another Task, and each row keeps its own description.
        flawRejections: {
          kind: 'read',
          rows: [
            {
              verificationId: 'vr-9',
              authorityKind: 'system_llm_agent',
              authorityActor: 'judge-2',
              flaws: [{ id: 'alt-text', description: 'The logo has no alt text' }],
              progress: { kind: 'first' },
              rejectedAt: '2026-12-07T02:30:00Z',
            },
          ],
        },
        handoff: { kind: 'unreadable' },
      },
    ])
  }

  unavailable = true
  await loadTaskSources('manual')
  const failed = resourceCache.peek<ExecutionTasks>(executionKey)
  expect(failed?.kind).toBe('failed')
  if (failed?.kind === 'failed') {
    expect(failed.error.code).toBe('tasks_backlog_unavailable')
    expect(failed.error.message).toBe('backlog.json corrupt')
  }
})
