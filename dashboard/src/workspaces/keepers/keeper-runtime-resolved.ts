/**
 * The runtime document (GET /api/v1/runtime/resolved) for the Keeper runtime
 * picker, kept current. It is the `runtime:resolved` cache entry the Quotas
 * and Lanes tabs also read, under the topics Quotas reads it under.
 */

import { useEffect, useMemo, useState } from 'react'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { restClockDelayMs, someRestIsOver } from '../runtime/quota-rest-groups'
import { loadRuntimeResolved, type RuntimeResolvedPayload } from '../runtime/types'

const RESOLVED_KEY = 'runtime:resolved'
const RESOLVED_TTL_MS = 15_000
// The topics the Quotas tab reads the entry under. A server frame on one of
// them only marks the cache entry stale; the picker reads again itself.
const RESOLVED_TOPICS = ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'] as const
// Frames come in bursts; one read after the burst settles, as the Quotas tab waits.
const FRAME_SETTLE_MS = 450

function readResolved(reason: 'mount' | 'sse' | 'manual') {
  return resourceCache.fetch<RuntimeResolvedPayload>(RESOLVED_KEY, loadRuntimeResolved, {
    ttlMs: RESOLVED_TTL_MS,
    topics: RESOLVED_TOPICS,
    reason,
  })
}

export interface RuntimeResolvedReading {
  readonly observed: Observed<RuntimeResolvedPayload>
  /** The page clock relative times count from. */
  readonly nowUnix: number
}

export function useRuntimeResolved(): RuntimeResolvedReading {
  const resolvedObs = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RESOLVED_KEY).value
  const [nowMs, setNowMs] = useState(() => Date.now())

  useEffect(() => {
    void readResolved('mount')
  }, [])

  // Relative times ("3분 전") count from when the document was last read.
  const fresh = resolvedObs.kind === 'value' && resolvedObs.refreshError === undefined ? resolvedObs.data : null
  useEffect(() => {
    if (fresh !== null) setNowMs(Date.now())
  }, [fresh])

  // The cache only marks the entry stale when the server says a standing
  // moved; each reader reads again itself, as the Quotas tab does.
  useEffect(() => {
    const watched = new Set<string>(RESOLVED_TOPICS)
    let timer: ReturnType<typeof setTimeout> | null = null
    const readAfterBurst = () => {
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        void readResolved('sse')
      }, FRAME_SETTLE_MS)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watched.has(topic))) readAfterBurst()
    })
    const recover = () => { void readResolved('sse') }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [])

  // A deferred standing ends at its `until`, and the server sends no frame
  // when it does. While one holds, look at the clock after the next end and
  // read again once one is over. A kept document whose re-read failed sets no
  // clock, as on the Quotas tab.
  const standingEnds = useMemo(
    () => (fresh?.runtimes ?? []).flatMap((rt) => (rt.standing.until !== null ? [rt.standing.until] : [])),
    [fresh],
  )
  useEffect(() => {
    const delayMs = restClockDelayMs(standingEnds, Date.now())
    if (delayMs === null) return undefined
    const timer = window.setTimeout(() => {
      const now = Date.now()
      setNowMs(now)
      if (someRestIsOver(standingEnds, now)) void readResolved('manual')
    }, delayMs)
    return () => window.clearTimeout(timer)
  }, [standingEnds, nowMs])

  return { observed: resolvedObs, nowUnix: nowMs / 1000 }
}
