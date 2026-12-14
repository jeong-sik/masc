/**
 * Feed reads for shell notifications.
 *
 * Each read goes through `resourceCache`, so a burst of refresh triggers costs
 * one request per TTL window, and each decodes with the decoder its workspace
 * already uses. A read that fails or comes back malformed yields `null`: the
 * caller then keeps its previous snapshot instead of diffing against a gap.
 */

import { graphql } from 'relay-runtime'
import { decodeKeeperAsksWire } from '../../api/hitl-decoders'
import { fetchRelayQuery } from '../../core/relay-environment'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, type ApiError } from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { readInstantMs } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import type { FeedBoardPostsQuery } from '../../__generated__/FeedBoardPostsQuery.graphql'
import type { FeedTasksQuery } from '../../__generated__/FeedTasksQuery.graphql'
import type { BoardPostItem } from '../../workspaces/knowledge/types'
import {
  decodeSchedulesResponse,
  type ScheduleRow,
} from '../../workspaces/work/schedule-observation'
import { taskTopics } from '../../workspaces/work/task-sources'
import type { RejectionDelivery, TaskStatus, UnansweredRejection } from '../../workspaces/work/types'
import type { AskResolutionFeed, BoardFeedPost, OpenAskFeedRow, TaskFeedItem } from './diff'

/** Refresh triggers may arrive several times a second; reads may not. */
export const NOTIFICATION_FEED_TTL_MS = 15_000

const boardKey = 'shell:notifications:board'
const tasksKey = 'shell:notifications:tasks'
const asksKey = 'shell:notifications:asks'
const schedulesKey = 'shell:notifications:schedules'

const OPEN_ASKS_PATH = '/api/v1/keepers/asks?include_resolved=false'
/** Active rows only: a finished run is read from `lastWake`, an ended one from its absence. */
const SCHEDULES_PATH = '/api/v1/dashboard/scheduled-automation?active_only=true'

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
              assignee
            }
            ... on TaskInProgress {
              assignee
            }
            ... on TaskAwaitingVerification {
              assignee
            }
            ... on TaskDone {
              assignee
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

function decodeOpenAsks(raw: unknown): OpenAskFeedRow[] {
  const decoded = decodeKeeperAsksWire(raw)
  if (!decoded.ok) throw new Error(decoded.error)
  return decoded.asks.map((ask) => ({
    askId: ask.askId,
    keeper: ask.keeper,
    promptSummary: ask.promptSummary,
  }))
}

interface ScheduleFeed {
  readonly rows: readonly ScheduleRow[]
  readonly complete: boolean
}

function decodeScheduleFeed(raw: unknown): ScheduleFeed {
  const page = decodeSchedulesResponse(raw)
  if (page.state === 'unavailable') throw new Error(page.reason)
  if (!isRecord(raw) || !Array.isArray(raw.requests) || raw.payload_target_selector != null
    || raw.page_cursor != null || (raw.active_only_selector !== undefined && raw.active_only_selector !== true)) {
    throw new Error('요청한 활성 예약 목록과 응답 범위가 다릅니다.')
  }
  // Only the full active selection can prove a schedule ended. The workspace
  // decoder skips malformed rows and falls back to the decoded count.
  const size = page.rows.length
  const complete = raw.requests.length === size && raw.next_cursor == null
    && (raw.truncated === undefined || raw.truncated === false)
    && (raw.request_count === undefined || raw.request_count === size)
    && (page.counts.active === null || page.counts.active === size)
  return { rows: page.rows, complete }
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
    (signal) => apiGet<readonly OpenAskFeedRow[]>(OPEN_ASKS_PATH, { signal, decode: decodeOpenAsks }),
    options(reason),
  ))
}

export async function readSchedulesFeed(reason: FetchReason): Promise<ScheduleFeed | null> {
  return valueOf(await resourceCache.fetch<ScheduleFeed>(
    schedulesKey,
    (signal) => apiGet<ScheduleFeed>(SCHEDULES_PATH, { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: decodeScheduleFeed }),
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
      return { status: 'Claimed', assignee: lifecycle.assignee.trim() || null }
    case 'TaskInProgress':
      return { status: 'InProgress', assignee: lifecycle.assignee.trim() || null }
    case 'TaskAwaitingVerification':
      return { status: 'AwaitingVerification', assignee: lifecycle.assignee.trim() || null }
    case 'TaskDone':
      return { status: 'Done', assignee: lifecycle.assignee.trim() || null }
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
  const path = `/api/v1/keepers/asks?include_resolved=true&name=${encodeURIComponent(keeper)}`
  const res = await apiGet<AskResolutionFeed | null>(path, { decode: (raw) => decodeAskResolution(raw, askId) })
  return res.ok ? res.value : null
}
