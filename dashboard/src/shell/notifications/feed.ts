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
import { apiGet, type ApiError } from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { readInstantMs } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import type { FeedBoardPostsQuery } from '../../__generated__/FeedBoardPostsQuery.graphql'
import type { FeedTasksQuery } from '../../__generated__/FeedTasksQuery.graphql'
import type { BoardPostItem } from '../../workspaces/knowledge/types'
import type { ScheduleRow } from '../../workspaces/work/schedule-observation'
import { fetchScheduledAutomationFeedPage } from '../../workspaces/work/schedule-relay'
import { taskTopics } from '../../workspaces/work/task-sources'
import type { RejectionDelivery, TaskStatus, UnansweredRejection } from '../../workspaces/work/types'
import type {
  AskResolutionFeed, BoardFeedPost, NonEmptyNames, OpenAskFeedRow, RuntimeAccountCause, RuntimeAlertRow,
  RuntimeAlertsFeed,
  TaskFeedItem,
} from './diff'

/** Refresh triggers may arrive several times a second; reads may not. */
export const NOTIFICATION_FEED_TTL_MS = 15_000

const boardKey = 'shell:notifications:board'
const tasksKey = 'shell:notifications:tasks'
const asksKey = 'shell:notifications:asks'
const schedulesKey = 'shell:notifications:schedules'
const runtimeKey = 'shell:notifications:runtime'
/** The dataset the server names when the runtime alert list moves. */
const runtimeAlertsTopics = ['runtime_alerts'] as const

/** The Board tab's default view (signal-only, system posts out), shorter. */
const feedBoardPostsQuery = graphql`
  query FeedBoardPostsQuery {
    boardPosts(
      sortBy: RECENT
      limit: 50
      signalOnly: true
      excludeSystem: true
    ) {
      posts {
        postId
        title
        body
        author
        replyCount
        createdAtIso
        postKind
      }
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
            }
            ... on TaskDone {
              assigneeName
            }
            ... on TaskCancelled {
              cancelledBy
            }
          }
          unansweredRejection {
            committedAt
            delivery
          }
        }
      }
      ... on TasksBacklogUnavailable {
        detail
      }
    }
  }
`

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

type RelayBoardFeedPost = FeedBoardPostsQuery['response']['boardPosts']['posts'][number]

function mapFeedBoardPostKind(kind: RelayBoardFeedPost['postKind']): BoardPostItem['postKind'] {
  switch (kind) {
    case 'HUMAN':
      return 'direct'
    case 'AUTOMATION':
      return 'automation'
    case 'SYSTEM':
      return 'system'
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function firstLineTitleFallback(body: string): string {
  const nl = body.indexOf('\n')
  const firstLine = (nl === -1 ? body : body.slice(0, nl)).trim()
  return firstLine.length > 0 ? firstLine.slice(0, 80) : '제목 없음'
}

function mapFeedBoardPost(raw: RelayBoardFeedPost): BoardFeedPost | null {
  const id = typeof raw.postId === 'string' ? raw.postId.trim() : ''
  const author = typeof raw.author === 'string' ? raw.author.trim() : ''
  if (!id || !author) return null
  const body = typeof raw.body === 'string' ? raw.body : ''
  const titleRaw = typeof raw.title === 'string' ? raw.title.trim() : ''
  const title = titleRaw.length > 0 ? titleRaw : firstLineTitleFallback(body)
  const commentCount = typeof raw.replyCount === 'number' && Number.isFinite(raw.replyCount)
    ? raw.replyCount
    : 0
  const createdAt = typeof raw.createdAtIso === 'string' ? raw.createdAtIso : ''
  return {
    id,
    title,
    author,
    commentCount,
    createdAt,
    postKind: mapFeedBoardPostKind(raw.postKind),
  }
}

async function fetchBoardFeed(signal: AbortSignal): Promise<Result<readonly BoardFeedPost[], ApiError>> {
  const res = await fetchRelayQuery<FeedBoardPostsQuery>(feedBoardPostsQuery, {}, { signal })
  if (!res.ok) return res
  const rawPosts = res.value?.boardPosts?.posts
  if (!Array.isArray(rawPosts)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Board 목록 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  const posts: BoardFeedPost[] = []
  for (const item of rawPosts) {
    const post = mapFeedBoardPost(item)
    if (post !== null) posts.push(post)
  }
  return ok(posts)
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

export async function readBoardFeed(reason: FetchReason): Promise<readonly BoardFeedPost[] | null> {
  return valueOf(await resourceCache.fetch<readonly BoardFeedPost[]>(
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
  return value === 'credential_rejected' || value === 'every_request_refused'
    || value === 'key_unreadable' || value === 'home_unusable'
}

function isNames(value: unknown): value is NonEmptyNames {
  return Array.isArray(value) && value.length > 0 && value.every((item) => typeof item === 'string')
}

function decodeRuntimeAlert(raw: unknown): RuntimeAlertRow {
  if (!isRecord(raw)) throw new Error('a runtime alert is unreadable')
  if (raw.kind === 'account_needs_person') {
    const runtimeIds = raw.runtime_ids
    if (typeof raw.scope_id !== 'string' || !isNames(runtimeIds) || !isRuntimeAccountCause(raw.cause)) {
      throw new Error('an account alert is unreadable')
    }
    return { kind: 'account_needs_person', scopeId: raw.scope_id, runtimeIds, cause: raw.cause }
  }
  if (raw.kind === 'no_callable_candidate') {
    const keepers = raw.keepers
    if (
      typeof raw.assignment_id !== 'string'
      || typeof raw.release_at !== 'number' || !Number.isFinite(raw.release_at)
      || typeof raw.release_runtime_id !== 'string'
      || !isNames(keepers)
    ) {
      throw new Error('an assignment alert is unreadable')
    }
    return {
      kind: 'no_callable_candidate',
      assignmentId: raw.assignment_id,
      releaseAt: Math.round(raw.release_at * 1000),
      releaseRuntimeId: raw.release_runtime_id,
      keepers,
    }
  }
  if (raw.kind === 'verifier_lane_blocked') {
    const slotIds = raw.slot_ids
    const releaseAtRaw = raw.release_at
    const releaseRuntimeIdRaw = raw.release_runtime_id
    const releaseAtValid =
      releaseAtRaw === null || (typeof releaseAtRaw === 'number' && Number.isFinite(releaseAtRaw))
    const releaseRuntimeValid =
      releaseRuntimeIdRaw === null || (typeof releaseRuntimeIdRaw === 'string' && releaseRuntimeIdRaw !== '')
    const releasePaired = (releaseAtRaw === null) === (releaseRuntimeIdRaw === null)
    if (
      typeof raw.lane_id !== 'string'
      || raw.lane_id === ''
      || !isNames(slotIds)
      || !releaseAtValid
      || !releaseRuntimeValid
      || !releasePaired
    ) {
      throw new Error('a verifier lane alert is unreadable')
    }
    return {
      kind: 'verifier_lane_blocked',
      laneId: raw.lane_id,
      slotIds,
      releaseAt: releaseAtRaw === null ? null : Math.round(releaseAtRaw * 1000),
      releaseRuntimeId: releaseRuntimeIdRaw,
    }
  }
  if (raw.kind === 'outside_mac_login') {
    const runtimeIds = raw.runtime_ids
    if (!isNames(runtimeIds)) throw new Error('a Mac login alert is unreadable')
    return { kind: 'outside_mac_login', runtimeIds }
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

function mapTaskLifecycle(lifecycle: RelayTaskRow['lifecycle']): {
  readonly status: TaskStatus
  readonly assignee: string | null
} | null {
  switch (lifecycle.__typename) {
    case 'TaskTodo':
      return { status: 'Todo', assignee: null }
    case 'TaskClaimed':
      return { status: 'Claimed', assignee: lifecycle.assigneeName.trim() || null }
    case 'TaskInProgress':
      return { status: 'InProgress', assignee: lifecycle.assigneeName.trim() || null }
    case 'TaskAwaitingVerification':
      return { status: 'AwaitingVerification', assignee: lifecycle.assigneeName.trim() || null }
    case 'TaskDone':
      return { status: 'Done', assignee: lifecycle.assigneeName.trim() || null }
    case 'TaskCancelled':
      return { status: 'Cancelled', assignee: null }
    default: {
      const unnamed: '%other' = lifecycle.__typename
      void unnamed
      return null
    }
  }
}

function mapTaskUnansweredRejection(
  raw: RelayTaskRow['unansweredRejection'],
): UnansweredRejection | null {
  if (raw == null) return null
  const committedAtMs = readInstantMs(raw.committedAt.trim() || null)
  let delivery: RejectionDelivery | null
  switch (raw.delivery) {
    case 'AWAITING_DELIVERY':
      delivery = 'awaiting_delivery'
      break
    case 'DELIVERED':
      delivery = 'delivered'
      break
    default: {
      const unnamed: '%future added value' = raw.delivery
      void unnamed
      delivery = null
      break
    }
  }
  if (committedAtMs === null || delivery === null) return { kind: 'unreadable' }
  return { kind: 'read', committedAtMs, delivery }
}

function mapTasksFeedResponse(data: FeedTasksQuery['response']): Result<readonly TaskFeedItem[], ApiError> {
  const tasksResult = data?.tasks
  if (!tasksResult) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Task 목록 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  switch (tasksResult.__typename) {
    case 'TasksSnapshot': {
      if (!Array.isArray(tasksResult.currentTasks as unknown)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'decode_failed',
          message: 'Task 목록 응답 형식이 잘못되었습니다.',
          retryable: false,
        })
      }
      const tasks: TaskFeedItem[] = []
      for (const row of tasksResult.currentTasks) {
        const id = row.taskId.trim()
        const title = row.title.trim()
        const lifecycle = mapTaskLifecycle(row.lifecycle)
        if (!id || !title || !lifecycle) continue
        tasks.push({
          id,
          title,
          status: lifecycle.status,
          assignee: lifecycle.assignee,
          updatedAt: row.lastTransitionAt.trim() || null,
          unansweredRejection: mapTaskUnansweredRejection(row.unansweredRejection),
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
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_tasks_union',
        message: `알 수 없는 Task 응답 형식입니다: ${String(unnamed)}`,
        retryable: false,
      })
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

/** Seconds on the wire (`answered_at`, `withdrawn_at`), or null when absent. */
function secondsToMs(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value > 0 ? Math.round(value * 1000) : null
}

/**
 * Reads how one ask was resolved out of a keeper's rows. The operator feed
 * records that an answer exists and when, not what was answered.
 */
export function decodeAskResolution(raw: unknown, askId: string): AskResolutionFeed | null {
  if (!isRecord(raw) || !Array.isArray(raw.asks)) return null
  for (const row of raw.asks) {
    if (!isRecord(row) || row.ask_id !== askId || !isRecord(row.resolution)) continue
    const state = typeof row.resolution.state === 'string' ? row.resolution.state : ''
    if (state === 'answered') return { state: 'answered', at: secondsToMs(row.resolution.answered_at) }
    if (state === 'withdrawn') {
      return {
        state: 'withdrawn',
        at: secondsToMs(row.resolution.withdrawn_at),
        reason: typeof row.resolution.reason === 'string' ? row.resolution.reason : null,
      }
    }
    return null
  }
  return null
}

/** One read of a single keeper's rows, resolved ones included. Not cached: it runs once per settled ask. */
export async function readAskResolution(keeper: string, askId: string): Promise<AskResolutionFeed | null> {
  return readKeeperAskResolutionRelay(keeper, askId)
}
