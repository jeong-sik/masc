/**
 * The runtime document (GET /api/v1/runtime/resolved) for the Keeper runtime
 * picker, kept current. It is the shared `runtime:resolved` cache entry,
 * read with the key, freshness and notices `runtime/types.ts` gives every reader.
 */

import { useEffect, useMemo, useState } from 'react'
import { followReads } from '../../core/observer-notice'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { restClockDelayMs, someRestIsOver } from '../runtime/quota-rest-groups'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_READS,
  RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolvedPayload,
} from '../runtime/types'

// Frames come in bursts; one read after the burst settles, as the Quotas tab waits.
const FRAME_SETTLE_MS = 450

function readResolved(reason: 'mount' | 'sse' | 'manual') {
  return resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
    ttlMs: RUNTIME_RESOLVED_TTL_MS,
    topics: RUNTIME_RESOLVED_NOTICES,
    reason,
  })
}

export function useRuntimeResolved(): Observed<RuntimeResolvedPayload> {
  const resolvedObs = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY).value
  // When the rest clock last looked; a look that found no rest over arms it again.
  const [checkedAtMs, setCheckedAtMs] = useState(() => Date.now())

  useEffect(() => {
    void readResolved('mount')
  }, [])

  const fresh = resolvedObs.kind === 'value' && resolvedObs.refreshError === undefined ? resolvedObs.data : null

  // A notice that names the runtime document marks the entry stale; each
  // reader reads again itself, as the Quotas tab does. A name this build does
  // not have marks no entry, so the entry is marked here.
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const stopFollowing = followReads(RUNTIME_RESOLVED_READS, (_due, cause) => {
      if (timer !== null) clearTimeout(timer)
      timer = null
      if (cause === 'maybe_behind') {
        void readResolved('sse')
        return
      }
      resourceCache.invalidateKey(RUNTIME_RESOLVED_KEY)
      timer = setTimeout(() => {
        timer = null
        void readResolved('sse')
      }, FRAME_SETTLE_MS)
    })
    return () => {
      if (timer !== null) clearTimeout(timer)
      stopFollowing()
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
      setCheckedAtMs(now)
      if (someRestIsOver(standingEnds, now)) void readResolved('manual')
    }, delayMs)
    return () => window.clearTimeout(timer)
  }, [standingEnds, checkedAtMs])

  return resolvedObs
}
