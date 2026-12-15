// One page of the schedule ledger, read through the resource cache.
//
// The schedule screen and the Keeper Config card ask for the same pages, so
// the key, the topics that outdate a page, and the request live here. A page
// asked for under the same address is one cache entry for both.

import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ScheduleProjection } from './schedule-observation'
import { fetchScheduledAutomationPage, parseSchedulePagePathVars } from './schedule-relay'

/** Datasets the server announces when a schedule changes. */
export const scheduleTopics = [
  'schedules', 'schedule_store_changed', 'scheduled_automation_changed', 'scheduled_automation',
]
export const keeperQueueTopic = 'keeper_event_queue_changed'
// Retained attempts can belong to a Keeper other than the current target.
// Invalidate the registered reads even when the schedule view is absent.
export const scheduleReadTopics = [...scheduleTopics, keeperQueueTopic]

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
