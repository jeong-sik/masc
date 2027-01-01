// One page of the schedule ledger, read through the resource cache.
//
// The schedule screen and the Keeper Config card ask for the same pages, so
// the key, the topics that outdate a page, and the request live here. A page
// asked for under the same address is one cache entry for both.

import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { mutationOutbox } from '../../core/mutation-outbox'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { scheduleTarget } from '../../lib/schedule-target'
import { isTerminalSchedule, type ScheduleDetail, type ScheduleProjection, type ScheduleRow } from './schedule-observation'
import { fetchScheduledAutomationDetail, fetchScheduledAutomationPage, parseSchedulePagePathVars } from './schedule-relay'

/** The reads a schedule screen follows: the ledger's pages and the history of one schedule. */
export const SCHEDULE_READS: readonly ServerRead[] = ['schedules']
// A page's retained attempts can belong to a Keeper other than the one it lists, so a queue notice of
// any Keeper marks every page stale, even while no schedule screen is open. `schedules` is the topic
// this dashboard's schedule writes mark stale.
export const scheduleReadTopics: readonly string[] = ['schedules', ...noticeNamesFor(SCHEDULE_READS)]

export const SCHEDULE_READ_TTL_MS = 10_000

/** The cache key of the page at `url` (`schedulePagePath`). */
export function schedulePageKey(url: string): string {
  return 'work:schedules:' + url
}

// A pending creation also needs a fresh page. Only the exact schedule
// lookup can confirm creation. This page never releases it.
const changes = ['schedule_edit', 'schedule_cancel', 'schedule_prune', 'schedule_create'] as const

async function readLedger<T>(
  key: string, reason: FetchReason,
  load: (signal: AbortSignal, noStore: boolean) => Promise<Result<T, ApiError>>,
  observe: (data: T) => { rows: readonly ScheduleRow[]; completeHistory: boolean } | null,
): Promise<Observed<T> | undefined> {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  const check = mutationOutbox.captureRead('schedule', changes)
  let received: T | undefined
  const result = await resourceCache.fetch<T>(key, async signal => {
    const answer = await load(signal, check.pending)
    if (answer.ok) received = answer.value
    return answer
  }, { ttlMs: SCHEDULE_READ_TTL_MS, topics: scheduleReadTopics, reason })
  if (!check.pending || result.kind !== 'value' || result.stale || result.refreshError
    || received === undefined || received !== result.data || result !== resourceCache.peek(key)) return result
  const evidence = observe(result.data)
  if (!evidence) return result
  // Only the same live instance can still take an edit or cancellation.
  // A terminal instance can only be selected for history removal.
  const waiting: string[] = []
  const terminal: string[] = []
  for (const row of evidence.rows) {
    if (!row.scheduleInstanceId) continue
    const target = scheduleTarget(row.scheduleId, row.scheduleInstanceId)
    if (row.status === 'scheduled' || row.status === 'due') waiting.push(target)
    else if (isTerminalSchedule(row.status)) terminal.push(target)
  }
  check.release(['schedule_edit', 'schedule_cancel'], waiting)
  if (evidence.completeHistory) terminal.push('all_terminal')
  check.release(['schedule_prune'], terminal)
  return result
}

export function loadSchedulePage(url: string, reason: FetchReason) {
  const vars = parseSchedulePagePathVars(url)
  return readLedger<ScheduleProjection>(schedulePageKey(url), reason,
    (signal, noStore) => fetchScheduledAutomationPage(vars, { signal, noStore, timeoutMs: DEFAULT_GET_TIMEOUT_MS }),
    page => page.state !== 'available' ? null : {
      rows: page.rows,
      completeHistory: !vars.activeOnly && vars.payloadTarget === null && vars.cursor === null
        && !page.truncated && page.nextCursor === null && page.totalCount === page.rows.length
        && page.rows.every(row => row.scheduleInstanceId !== null && typeof row.status === 'string'),
    })
}

export function loadScheduleDetail(key: string, id: string, instance: string, reason: FetchReason) {
  return readLedger<ScheduleDetail>(key, reason,
    (signal, noStore) => fetchScheduledAutomationDetail(id, instance, { signal, noStore }),
    detail => ({ rows: [detail.request], completeHistory: false })
  )
}
