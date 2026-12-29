import { useEffect, useLayoutEffect, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { WorldReaderQuery } from '../../__generated__/WorldReaderQuery.graphql'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { markViewSynced, subscribeObserverFrames } from '../../core/observer'
import { readNotice } from '../../core/observer-notice'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { TIME_WINDOWS, timeWindow, type TimeWindow } from '../../core/time-window'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isCount } from '../../lib/type-guards'
import type { LiveWorldProps } from './world-live/use-scene'
import {
  buildWorldMemoryChronology, readNumberedChange, type WorldMemoryHistory, type WorldMemoryNow,
} from './world-memory-chronology-model'
import { WORLD_MEMORY_READS, WORLD_MEMORY_TOPICS, WORLD_MEMORY_TTL_MS } from './world-memory-diff-reads'

// Charts ask for retrieval heat across the fleet. Reading the actual
// sentences should not depend on those logs or a second map request.
const query = graphql`
  query WorldReaderQuery($window: MemoryDiffWindow, $seq: Int) {
    worldMemoryDiff(window: $window, fromRev: $seq, toRev: $seq) {
      __typename
      ... on WorldMemoryDiff @alias(as: "diff") {
        storeState
        observerLimits { questionChars excerptChars }
        myReviews { seq version decision generation changeId }
        ...WorldMemoryChronologyModel_diff
      }
      ... on MemoryDiffUnavailable { detail }
    }
  }
`

export function observerLimits(value: LiveWorldProps['limits'] | undefined): LiveWorldProps['limits'] {
  return isCount(value?.questionChars) && value.questionChars > 0
    && isCount(value?.excerptChars) && value.excerptChars > 0 ? value : null
}

export interface CurrentReading {
  readonly scope: 'current'
  readonly limits: LiveWorldProps['limits']
  readonly reviews: LiveWorldProps['reviews']
  readonly current: WorldMemoryNow
}

interface HistoryReading {
  readonly scope: 'changes'
  readonly limits: LiveWorldProps['limits']
  readonly reviews: LiveWorldProps['reviews']
  readonly memory: WorldMemoryHistory
}

const windows: Record<TimeWindow, WorldReaderQuery['variables']['window']> = {
  '24h': 'WINDOW_24H', '7d': 'WINDOW_7D', '30d': 'WINDOW_30D',
}

async function history(period: TimeWindow, signal: AbortSignal, sequence?: number): Promise<Result<HistoryReading, ApiError>> {
  const variables = sequence === undefined ? { window: windows[period] } : { seq: sequence }
  const result = await fetchRelaySnapshot<WorldReaderQuery>(query, variables, { signal, noStore: true })
  if (!result.ok) return result
  const log = result.value.worldMemoryDiff
  if (log.__typename !== 'WorldMemoryDiff' || log.diff?.storeState !== 'AVAILABLE') {
    return err(decodeFailed(log.detail ?? '월드 메모리를 확인할 수 없습니다.', 'unavailable_history'))
  }
  const memory = sequence === undefined ? buildWorldMemoryChronology(log.diff) : readNumberedChange(log.diff, sequence)
  if (!memory) {
    return err(decodeFailed('요청한 변경 번호와 다른 기록입니다.', 'unexpected_change'))
  }
  return ok({ scope: 'changes', limits: observerLimits(log.diff.observerLimits), memory, reviews: log.diff.myReviews ?? null })
}

type Reading = CurrentReading | HistoryReading
const currentKey = 'kn:memory:live'
const historyKey = (period: TimeWindow) => `kn:memory:history:${period}`
const keys = [currentKey, ...TIME_WINDOWS.map(historyKey)]

/** A session owns these snapshots for as long as its reader is mounted.
 * No update to a hidden graph, question or writer panel can publish to them. */
export function useWorldReader(
  current: (signal: AbortSignal) => Promise<Result<CurrentReading, ApiError>>,
  requested?: Reading['scope'],
  sequence?: number,
): Omit<LiveWorldProps, 'onRefresh'> & { onRefresh: () => Promise<LiveWorldProps['reviews']> } {
  const [userScope, setScope] = useState<Reading['scope']>('changes')
  const scope = requested ?? userScope
  const period = timeWindow.value
  const exact = sequence === undefined ? null : `kn:memory:record:${sequence}`
  const key = exact ?? (scope === 'current' ? currentKey : historyKey(period))
  const observation = resourceCache.observe<Reading>(key).value
  const [retry, setRetry] = useState<{ key: string } | null>(null)
  function read(reason: FetchReason) {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
    if (reason === 'manual') {
      for (const other of keys) if (other !== key) resourceCache.clearKey(other)
    }
    const request = resourceCache.fetch<Reading>(key, scope === 'current' ? current : signal => history(period, signal, sequence),
      { ttlMs: WORLD_MEMORY_TTL_MS, topics: WORLD_MEMORY_TOPICS, reason, retainOnRetryableError: true })
    // Other views still need the last error. Indicate the retry locally and
    // never let a superseded request clear the newer request's progress.
    if (observation.kind === 'value' && observation.refreshError) {
      const ticket = { key }
      setRetry(ticket)
      void request.finally(() => setRetry(active => active === ticket ? null : active))
    }
    return request.then(next => next.kind === 'value' && !next.stale ? next.data.reviews : null)
  }
  useLayoutEffect(() => {
    const unsubscribe = subscribeObserverFrames(({ data }) => {
      // followReads schedules a fetch even for a name this client does not
      // know. Such a name cannot match any cached topic on its own.
      if (readNotice(data).kind === 'unknown_name') {
        for (const entry of keys) resourceCache.invalidateKey(entry)
        if (exact) resourceCache.invalidateKey(exact)
      }
    })
    return () => {
      unsubscribe()
      for (const entry of keys) resourceCache.clearKey(entry)
      if (exact) resourceCache.clearKey(exact)
    }
  }, [exact])
  useEffect(() => { void read('mount') }, [key])
  useFollowedReads(WORLD_MEMORY_READS, () => { void read('sse') })
  const failed = observation.kind === 'value' && !!observation.refreshError && retry?.key !== key
  const lastRead = observation.kind === 'value' && observation.stale && observation.onlyAdditions
    ? { at: observation.updatedAt, failed } : null
  const value = observation.kind === 'value' && (!observation.stale || lastRead) ? observation.data : null
  useEffect(() => {
    if (observation.kind === 'value' && !observation.stale) markViewSynced()
  }, [observation])
  const pending = observation.kind === 'loading' ? 'loading'
    : observation.kind === 'value' && !failed ? 'stale' : 'unavailable'
  return {
    scope, setScope, sequence, lastRead, limits: value?.limits ?? null, reviews: value?.reviews ?? null,
    memory: value?.scope === 'changes' ? value.memory : pending,
    current: value?.scope === 'current' ? value.current : pending,
    onRefresh: () => read('manual'),
  }
}
