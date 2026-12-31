import { useEffect, useMemo, useRef, useState } from 'react'
import type { TurnRecordsResponse } from '../../api/dashboard-turn-records'
import { subscribeObserverResync } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err } from '../../lib/result'
import { indexTurnCacheHitsByRef, keeperTurnRecordsCacheKey, type TurnCacheHitMetric } from './turn-cache-hit'
import type { ChatTranscriptEntry } from './types'

const TURN_RECORD_ROWS = 60

/** The newest turn that a reply on screen has finished. */
function latestCompletedTurn(entries: readonly ChatTranscriptEntry[]): string | null {
  for (let i = entries.length - 1; i >= 0; i -= 1) {
    const entry = entries[i]!
    const isSettled =
      !entry.deliveryState
      || entry.deliveryState === 'Delivered'
      || entry.deliveryState === 'Cut_recovered'
      || entry.deliveryState === 'Failed'
    if (entry.role === 'assistant' && entry.turnRef && isSettled) return entry.turnRef
  }
  return null
}

/** How much of each turn's prompt came from the provider's cache, by turn. The
 *  records are read again when a turn they do not name finishes on screen. */
export function useTurnCacheHits(
  keeperName: string,
  epoch: number,
  canRead: boolean,
  entries: readonly ChatTranscriptEntry[],
): ReadonlyMap<string, TurnCacheHitMetric> {
  const cacheKey = keeperTurnRecordsCacheKey(keeperName, TURN_RECORD_ROWS)
  const records = resourceCache.observe<TurnRecordsResponse>(cacheKey).value
  const knownTurns = useMemo<ReadonlySet<string>>(() => {
    if (!canRead || records.kind !== 'value') return new Set()
    const refs = new Set<string>()
    for (const row of records.data.entries) {
      if (row.record.turn_ref) refs.add(row.record.turn_ref)
    }
    return refs
  }, [canRead, records])
  const hits = useMemo<ReadonlyMap<string, TurnCacheHitMetric>>(
    () => (canRead && records.kind === 'value' ? indexTurnCacheHitsByRef(records.data.entries) : new Map()),
    [canRead, records],
  )
  const latestTurn = useMemo(() => (canRead ? latestCompletedTurn(entries) : null), [canRead, entries])
  const isMissing = latestTurn !== null && !knownTurns.has(latestTurn)

  const [retry, setRetry] = useState(0)
  const isStale = records.kind === 'value' && records.stale === true
  const wasStale = useRef(false)
  useEffect(() => {
    if (isStale && !wasStale.current) setRetry((n) => n + 1)
    wasStale.current = isStale
  }, [isStale])
  useEffect(() => subscribeObserverResync(() => {
    setRetry((n) => n + 1)
  }), [])

  const attempted = useRef<string | null>(null)
  useEffect(() => {
    attempted.current = null
    wasStale.current = false
  }, [keeperName, epoch])
  useEffect(() => {
    if (!canRead || !isMissing || !latestTurn) return
    const attempt = `${keeperName}:${epoch}:${latestTurn}:${retry}`
    if (attempted.current === attempt) return
    attempted.current = attempt
    // Always invalidate before fetching so a newly completed turn never coalesces into a stale in-flight read
    resourceCache.invalidateKey(cacheKey)
    void resourceCache.fetch(
      cacheKey,
      (signal) => import('./keeper-turn-evidence-api').then(
        ({ fetchKeeperTurnRecordsApi }) => fetchKeeperTurnRecordsApi(keeperName, TURN_RECORD_ROWS, signal),
        (cause: unknown) => err<ApiError, TurnRecordsResponse>({
          kind: 'network',
          status: null,
          code: 'chunk_load_failed',
          message: cause instanceof Error ? cause.message : String(cause),
          retryable: true,
          cause,
        }),
      ),
      { ttlMs: 12_000, topics: ['keeper_turn', 'keeper_turns', 'keeper-prompt'], reason: 'mount' },
    )
  }, [canRead, keeperName, epoch, cacheKey, isMissing, latestTurn, retry])

  return hits
}
