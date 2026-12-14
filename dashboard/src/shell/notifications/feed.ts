/**
 * Feed reads for shell notifications.
 *
 * Each read goes through `resourceCache`, so a burst of refresh triggers costs
 * one request per TTL window, and each decodes with the decoder its workspace
 * already uses. A read that fails or comes back malformed yields `null`: the
 * caller then keeps its previous snapshot instead of diffing against a gap.
 */

import { decodeKeeperAsksWire } from '../../api/hitl-decoders'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet } from '../../core/transport'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { decodeBoardPost, type BoardPostItem } from '../../workspaces/knowledge/types'
import {
  decodeSchedulesResponse,
  type ScheduleRow,
} from '../../workspaces/work/schedule-observation'
import { taskTopics } from '../../workspaces/work/task-sources'
import { decodeTaskItem } from '../../workspaces/work/types'
import type { AskResolutionFeed, BoardFeedPost, OpenAskFeedRow, TaskFeedItem } from './diff'

/** Refresh triggers may arrive several times a second; reads may not. */
export const NOTIFICATION_FEED_TTL_MS = 15_000

const boardKey = 'shell:notifications:board'
const tasksKey = 'shell:notifications:tasks'
const asksKey = 'shell:notifications:asks'
const schedulesKey = 'shell:notifications:schedules'

/** The Board tab's default view (signal-only, system posts out), shorter. */
export const NOTIFICATION_BOARD_PATH =
  '/api/v1/dashboard/board?sort_by=recent&limit=50&signal_only=true&exclude_system=true'
/** Compact Tasks view omitting description and handoff_context blobs (~90% smaller). */
export const NOTIFICATION_TASKS_PATH =
  '/api/v1/dashboard/execution?light=true&view=tasks_summary'
const OPEN_ASKS_PATH = '/api/v1/keepers/asks?include_resolved=false'
/** Active rows only: a finished run is read from `lastWake`, an ended one from its absence. */
const SCHEDULES_PATH = '/api/v1/dashboard/scheduled-automation?active_only=true'

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function decodeBoardFeed(raw: unknown): BoardFeedPost[] {
  if (!isRecord(raw) || !Array.isArray(raw.posts)) throw new Error('Board 목록 응답 형식이 잘못되었습니다.')
  const posts: BoardPostItem[] = []
  for (const item of raw.posts) {
    const post = decodeBoardPost(item)
    if (post !== null) posts.push(post)
  }
  return posts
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
    (signal) => apiGet<readonly BoardFeedPost[]>(NOTIFICATION_BOARD_PATH, { signal, decode: decodeBoardFeed }),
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

function decodeTasksFeed(raw: unknown): TaskFeedItem[] {
  if (!isRecord(raw) || !Array.isArray(raw.tasks)) {
    throw new Error('Task 목록 응답 형식이 잘못되었습니다.')
  }
  const tasks: TaskFeedItem[] = []
  for (const row of raw.tasks) {
    const task = decodeTaskItem(row)
    if (task !== null) tasks.push(task)
  }
  return tasks
}

export async function readTasksFeed(reason: FetchReason): Promise<readonly TaskFeedItem[] | null> {
  return valueOf(await resourceCache.fetch<readonly TaskFeedItem[]>(
    tasksKey,
    (signal) => apiGet<readonly TaskFeedItem[]>(NOTIFICATION_TASKS_PATH, { signal, decode: decodeTasksFeed }),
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
