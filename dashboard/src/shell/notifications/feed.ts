/**
 * Feed reads for shell notifications.
 *
 * Each read goes through `resourceCache`, so a burst of refresh triggers costs
 * one request per TTL window, and each decodes with the decoder its workspace
 * already uses. A read that fails or comes back malformed yields `null`: the
 * caller then keeps its previous snapshot instead of diffing against a gap.
 */

import { graphql } from 'relay-runtime'
import { readKeeperAskResolutionRelay, readOpenKeeperAsks } from '../../api/keeper-asks-read'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { type ApiError, apiGet, decodeFailed } from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { unreadBoardNote } from '../../lib/board-sources'
import { readInstantMs } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import type { FeedBoardPostsQuery } from '../../__generated__/FeedBoardPostsQuery.graphql'
import type { FeedTasksQuery } from '../../__generated__/FeedTasksQuery.graphql'
import type { ScheduleRow } from '../../workspaces/work/schedule-observation'
import { fetchScheduledAutomationFeedPage } from '../../workspaces/work/schedule-relay'
import { taskTopics } from '../../workspaces/work/task-sources'
import type {
  AskResolutionFeed, BoardFeedPost, NonEmptyNames, OpenAskFeedRow, RuntimeAccountCause, RuntimeAlertRow,
  RuntimeAlertsFeed,
  TaskFeedItem,
} from './diff'
import { isNonBlank, isRecord, isStringArray } from '../../lib/type-guards'

/** Refresh triggers may arrive several times a second; reads may not. */
export const NOTIFICATION_FEED_TTL_MS = 15_000

const boardKey = 'shell:notifications:board'
const tasksKey = 'shell:notifications:tasks'
const asksKey = 'shell:notifications:asks'
const schedulesKey = 'shell:notifications:schedules'
const runtimeKey = 'shell:notifications:runtime'
/** The dataset the server names when the runtime alert list moves. */
const runtimeAlertsTopics = ['runtime_alerts'] as const

/** The Board tab's default view: the newest posts that MASC itself did not write. */
const feedBoardPostsQuery = graphql`
  query FeedBoardPostsQuery {
    boardPosts(first: 50, sortBy: RECENT, excludeSystem: true) {
      edges {
        node {
          postId
          title
          author
          replyCount
          createdAtIso
          postKind
        }
      }
      unreadableSources
    }
  }
`

const feedTasksQuery = graphql`
  query FeedTasksQuery {
    tasks {
      __typename
      ... on TasksSnapshot {
        currentTasks {
          taskId
          title
          lastTransitionAt
          lifecycle {
            __typename
            ... on TaskTodo {
              todo
            }
            ... on TaskClaimed {
              assigneeName
            }
            ... on TaskInProgress {
              assigneeName
            }
            ... on TaskAwaitingVerification {
              assigneeName
              verificationId
            }
            ... on TaskDone {
              assigneeName
            }
            ... on TaskCancelled {
              cancelledBy
            }
          }
          unansweredRejection {
            verificationId
            committedAt
          }
        }
      }
      ... on TasksBacklogUnavailable {
        detail
      }
    }
  }
`

interface BoardFeed {
  readonly posts: readonly BoardFeedPost[]
  /** False while the server cannot read every comment: its reply counts can be too low then. */
  readonly countsReplies: boolean
}

async function fetchBoardFeed(signal: AbortSignal): Promise<Result<BoardFeed, ApiError>> {
  const res = await fetchRelayQuery<FeedBoardPostsQuery>(feedBoardPostsQuery, {}, {
    signal,
    // A post that is missing now would be news once it is read again. The server takes no new post meanwhile.
    refusal: ({ boardPosts: { unreadableSources } }) =>
      unreadBoardNote(unreadableSources.filter((source) => source === 'POSTS')),
  })
  if (!res.ok) return res
  const { edges, unreadableSources } = res.value.boardPosts
  return ok({ posts: edges.map((edge) => edge.node), countsReplies: !unreadableSources.includes('COMMENTS') })
}

interface ScheduleFeed {
  readonly rows: readonly ScheduleRow[]
  readonly complete: boolean
}

function options(reason: FetchReason) {
  return { ttlMs: NOTIFICATION_FEED_TTL_MS, reason, retainOnRetryableError: true } as const
}

function valueOf<T>(observed: Observed<T> | null): T | null {
  return observed !== null && observed.kind === 'value' ? observed.data : null
}

export async function readBoardFeed(reason: FetchReason): Promise<BoardFeed | null> {
  return valueOf(await resourceCache.fetch<BoardFeed>(
    boardKey,
    fetchBoardFeed,
    options(reason),
  ))
}

export async function readOpenAsksFeed(reason: FetchReason): Promise<readonly OpenAskFeedRow[] | null> {
  return valueOf(await resourceCache.fetch<readonly OpenAskFeedRow[]>(
    asksKey,
    async (signal) => {
      const res = await readOpenKeeperAsks({ signal })
      if (!res.ok) return res
      return ok(
        res.value.map((ask) => ({
          askId: ask.askId,
          keeper: ask.keeper,
          promptSummary: ask.promptSummary,
        })),
      )
    },
    options(reason),
  ))
}

function isRuntimeAccountCause(value: unknown): value is RuntimeAccountCause {
  return value === 'credential_rejected' || value === 'payment_refused' || value === 'every_request_refused'
    || value === 'key_unreadable' || value === 'home_unusable'
}

function isNames(value: unknown): value is NonEmptyNames {
  return Array.isArray(value) && value.length > 0 && value.every((item) => typeof item === 'string')
}

function decodeRuntimeAlert(raw: unknown): RuntimeAlertRow {
  if (!isRecord(raw)) throw new Error('a runtime alert is unreadable')
  if (raw.kind === 'account_needs_person') {
    const { accounts, runtime_ids: runtimeIds } = raw
    if (typeof raw.scope_id !== 'string' || !isNames(accounts) || !isNames(runtimeIds) || !isRuntimeAccountCause(raw.cause)) {
      throw new Error('an account alert is unreadable')
    }
    return { kind: 'account_needs_person', scopeId: raw.scope_id, accounts, runtimeIds, cause: raw.cause }
  }
  if (raw.kind === 'no_callable_candidate') {
    const keepers = raw.keepers
    if (
      typeof raw.assignment_id !== 'string'
      || typeof raw.release_at !== 'number' || !Number.isFinite(raw.release_at)
      || typeof raw.release_model !== 'string'
      || !isNames(keepers)
    ) {
      throw new Error('an assignment alert is unreadable')
    }
    return {
      kind: 'no_callable_candidate',
      assignmentId: raw.assignment_id,
      releaseAt: Math.round(raw.release_at * 1000),
      releaseModel: raw.release_model,
      keepers,
    }
  }
  if (raw.kind === 'verifier_lane_blocked') {
    const models = raw.models
    const releaseAtRaw = raw.release_at
    const releaseModel = raw.release_model
    const releaseAtValid =
      releaseAtRaw === null || (typeof releaseAtRaw === 'number' && Number.isFinite(releaseAtRaw))
    const releaseModelValid = releaseModel === null || (typeof releaseModel === 'string' && releaseModel !== '')
    const releasePaired = (releaseAtRaw === null) === (releaseModel === null)
    if (
      typeof raw.lane_id !== 'string'
      || raw.lane_id === ''
      || !isStringArray(models)
      || !releaseAtValid
      || !releaseModelValid
      || !releasePaired
    ) {
      throw new Error('a verifier lane alert is unreadable')
    }
    return {
      kind: 'verifier_lane_blocked',
      laneId: raw.lane_id,
      models,
      releaseAt: releaseAtRaw === null ? null : Math.round(releaseAtRaw * 1000),
      releaseModel,
    }
  }
  if (raw.kind === 'outside_mac_login') {
    const { accounts, runtime_ids: runtimeIds } = raw
    if (!isNames(accounts) || !isNames(runtimeIds)) throw new Error('a Mac login alert is unreadable')
    return { kind: 'outside_mac_login', accounts, runtimeIds }
  }
  throw new Error('a runtime alert names a kind this dashboard does not know')
}

/**
 * Reads `GET /api/v1/runtime/alerts`. A list that does not decode whole is a
 * failed read: an alert left out would read as cleared.
 */
export function decodeRuntimeAlerts(raw: unknown): RuntimeAlertsFeed {
  if (!isRecord(raw) || typeof raw.instance_id !== 'string' || raw.instance_id === '' || !Array.isArray(raw.alerts)) {
    throw new Error('the runtime alert list is unreadable')
  }
  return { instanceId: raw.instance_id, alerts: raw.alerts.map(decodeRuntimeAlert) }
}

/** Admin only: the server refuses every other session. */
export async function readRuntimeAlertsFeed(reason: FetchReason): Promise<RuntimeAlertsFeed | null> {
  return valueOf(await resourceCache.fetch<RuntimeAlertsFeed>(
    runtimeKey,
    (signal) => apiGet('/api/v1/runtime/alerts', { signal, decode: decodeRuntimeAlerts }),
    // The server's notice invalidates the list, so the read it starts is not
    // answered from the cache.
    { ...options(reason), topics: runtimeAlertsTopics },
  ))
}

export async function readSchedulesFeed(reason: FetchReason): Promise<ScheduleFeed | null> {
  return valueOf(await resourceCache.fetch<ScheduleFeed>(
    schedulesKey,
    (signal) => fetchScheduledAutomationFeedPage({ signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }),
    options(reason),
  ))
}

type RelayTaskRow = Extract<
  FeedTasksQuery['response']['tasks'],
  { readonly __typename: 'TasksSnapshot' }
>['currentTasks'][number]

function mapTaskLifecycle(
  lifecycle: RelayTaskRow['lifecycle'],
): Pick<TaskFeedItem, 'status' | 'assignee' | 'verificationId'> | null {
  switch (lifecycle.__typename) {
    case 'TaskTodo':
      return { status: 'Todo', assignee: null, verificationId: null }
    case 'TaskClaimed':
      return { status: 'Claimed', assignee: lifecycle.assigneeName.trim() || null, verificationId: null }
    case 'TaskInProgress':
      return { status: 'InProgress', assignee: lifecycle.assigneeName.trim() || null, verificationId: null }
    case 'TaskAwaitingVerification':
      return {
        status: 'AwaitingVerification', assignee: lifecycle.assigneeName.trim() || null,
        verificationId: lifecycle.verificationId,
      }
    case 'TaskDone':
      return { status: 'Done', assignee: lifecycle.assigneeName.trim() || null, verificationId: null }
    case 'TaskCancelled':
      return { status: 'Cancelled', assignee: null, verificationId: null }
    default: {
      const unnamed: '%other' = lifecycle.__typename
      void unnamed
      return null
    }
  }
}

function mapTaskUnansweredRejection(
  raw: RelayTaskRow['unansweredRejection'],
): Result<TaskFeedItem['unansweredRejection'], ApiError> {
  if (raw == null) return ok(null)
  const committedAtMs = readInstantMs(raw.committedAt)
  if (!isNonBlank(raw.verificationId) || committedAtMs === null) {
    return err(decodeFailed('Task 반려의 검증 ID와 시각을 확인할 수 없습니다.'))
  }
  return ok({ verificationId: raw.verificationId, committedAtMs })
}

function mapTasksFeedResponse(data: FeedTasksQuery['response']): Result<readonly TaskFeedItem[], ApiError> {
  const tasksResult = data?.tasks
  if (!tasksResult) {
    return err(decodeFailed('Task 목록 응답 형식이 잘못되었습니다.'))
  }
  switch (tasksResult.__typename) {
    case 'TasksSnapshot': {
      if (!Array.isArray(tasksResult.currentTasks as unknown)) {
        return err(decodeFailed('Task 목록 응답 형식이 잘못되었습니다.'))
      }
      const tasks: TaskFeedItem[] = []
      for (const row of tasksResult.currentTasks) {
        const id = row.taskId.trim()
        const title = row.title.trim()
        const lifecycle = mapTaskLifecycle(row.lifecycle)
        if (!id || !title || !lifecycle) continue
        if (lifecycle.status === 'AwaitingVerification' && !isNonBlank(lifecycle.verificationId)) {
          return err(decodeFailed('검증을 기다리는 Task의 검증 ID를 확인할 수 없습니다.'))
        }
        const rejection = mapTaskUnansweredRejection(row.unansweredRejection)
        if (!rejection.ok) return rejection
        tasks.push({
          id,
          title,
          ...lifecycle,
          updatedAt: row.lastTransitionAt.trim() || null,
          unansweredRejection: rejection.value,
        })
      }
      return ok(tasks)
    }
    case 'TasksBacklogUnavailable':
      return err({
        kind: 'server',
        status: 200,
        code: 'tasks_backlog_unavailable',
        message: tasksResult.detail,
        retryable: false,
      })
    default: {
      const unnamed: '%other' = tasksResult.__typename
      return err(decodeFailed(`알 수 없는 Task 응답 형식입니다: ${String(unnamed)}`, 'invalid_tasks_union'))
    }
  }
}

export async function readTasksFeed(reason: FetchReason): Promise<readonly TaskFeedItem[] | null> {
  return valueOf(await resourceCache.fetch<readonly TaskFeedItem[]>(
    tasksKey,
    async (signal) => {
      const res = await fetchRelayQuery<FeedTasksQuery>(feedTasksQuery, {}, { signal })
      return res.ok ? mapTasksFeedResponse(res.value) : res
    },
    { ...options(reason), topics: taskTopics },
  ))
}

/** One read of a single keeper's rows, resolved ones included. Not cached: it runs once per settled ask. */
export async function readAskResolution(keeper: string, askId: string): Promise<AskResolutionFeed | null> {
  return readKeeperAskResolutionRelay(keeper, askId)
}
