/**
 * What Quotas · 지금 reads for the Exact lane runs open now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D13).
 *
 * The run list is read by an Admin alone (the route is CanAdmin), so another
 * session sends no request and reads absent. The server says a run registry
 * changed with `internal_agent_runs_changed`, which only Admin streams carry;
 * the observer invalidates this entry by that topic and the hook reads again.
 * A re-read that fails keeps the last list, and the tab's head says it failed
 * (D11).
 */

import { useEffect } from 'react'
import { authSession, canAccessAdmin } from '../../core/auth'
import {
  extractObserverTopics,
  isEpochCurrent,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import {
  fetchLaneRunsPageGql,
  type LaneRunsResponse,
} from '../../api/dashboard-exact-lane-runs'

const RUNNING_LANE_RUNS_KEY = 'runtime:lane-runs:running'

/** The frame the server sends when a run registry changes. */
export const RUN_REGISTRY_CHANGED_TOPIC = 'internal_agent_runs_changed'

/** Runs that start or end together read once after this pause, as the turns
 *  do (use-running-turns.ts). */
const REREAD_PAUSE_MS = 250

const NEEDS_ADMIN = 'lane_runs_need_admin'

/** Reads the open runs; a session that is not Admin sends no request. The
 *  tab's refresh button reads through here too. */
export function loadRunningLaneRuns(reason: FetchReason): Promise<Observed<LaneRunsResponse>> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  return resourceCache.fetch<LaneRunsResponse>(
    RUNNING_LANE_RUNS_KEY,
    (signal) => fetchLaneRunsPageGql({ status: 'running', limit: 200 }, signal),
    { ttlMs: 15_000, topics: [RUN_REGISTRY_CHANGED_TOPIC], reason, retainOnRetryableError: true },
  )
}

/** The open runs as the cache holds them, the last list kept through a
 *  failed re-read. A session that is not Admin reads absent. The tab's head
 *  takes its read time from here (D11). */
export function readRunningLaneRuns(): Observed<LaneRunsResponse> {
  if (!canAccessAdmin(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observeKeepingLastValue<LaneRunsResponse>(RUNNING_LANE_RUNS_KEY).value
}

/**
 * Reads the entry `key` again when a run registry changes, and after the
 * stream was cut or resynced. A reconnect has already dropped every cached
 * read; a resync has not, and a read inside the TTL would answer from the
 * cache.
 */
export function followRunRegistry(epoch: number, key: string, reread: () => void): () => void {
  let timer: ReturnType<typeof setTimeout> | null = null
  const rereadSoon = () => {
    if (timer !== null) return
    timer = setTimeout(() => {
      timer = null
      if (isEpochCurrent(epoch)) reread()
    }, REREAD_PAUSE_MS)
  }
  const mayHaveMissed = () => {
    if (!isEpochCurrent(epoch)) return
    resourceCache.invalidateKey(key)
    reread()
  }
  const unsubFrames = subscribeObserverFrames((frame) => {
    if (!isEpochCurrent(epoch)) return
    if (extractObserverTopics(frame).includes(RUN_REGISTRY_CHANGED_TOPIC)) rereadSoon()
  })
  const unsubReconnect = subscribeObserverReconnect(mayHaveMissed)
  const unsubResync = subscribeObserverResync(mayHaveMissed)
  return () => {
    if (timer !== null) clearTimeout(timer)
    unsubFrames()
    unsubReconnect()
    unsubResync()
  }
}

/** Reads the open runs on mount and again when a run registry changes. */
export function useRunningLaneRuns(): Observed<LaneRunsResponse> {
  const epoch = sessionEpoch.value
  const canRead = canAccessAdmin(authSession.value)

  useEffect(() => {
    if (!canRead) return undefined
    void loadRunningLaneRuns('mount')
    return followRunRegistry(epoch, RUNNING_LANE_RUNS_KEY, () => { void loadRunningLaneRuns('sse') })
  }, [epoch, canRead])

  return readRunningLaneRuns()
}
