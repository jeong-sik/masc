// One page of the schedule ledger, read through the resource cache.
//
// The schedule screen and the Keeper Config card ask for the same pages, so
// the key, the topics that outdate a page, and the request live here. A page
// asked for under the same address is one cache entry for both.

import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ScheduleProjection } from './schedule-observation'
import { fetchScheduledAutomationPage, parseSchedulePagePathVars } from './schedule-relay'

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

/** Reads the page at `url`. Nothing is sent for a session that is not a member. */
export function loadSchedulePage(
  url: string, reason: FetchReason,
): Promise<Observed<ScheduleProjection> | undefined> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(undefined)
  return resourceCache.fetch(
    schedulePageKey(url),
    (signal) =>
      fetchScheduledAutomationPage(parseSchedulePagePathVars(url), {
        signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      }),
    { ttlMs: SCHEDULE_READ_TTL_MS, topics: scheduleReadTopics, reason },
  )
}
