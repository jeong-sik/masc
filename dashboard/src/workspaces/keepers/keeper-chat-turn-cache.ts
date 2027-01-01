import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { TurnRecordsResponse } from '../../api/dashboard-turn-records'
import { isEpochCurrent } from '../../core/auth'
import { useFollowedReads } from '../../core/followed-reads'
import { resourceCache } from '../../core/resource-cache'
import { HISTORY_READS, loadTurnRecords } from './keeper-turn-history-read'
import { indexTurnCacheHitsByRef, keeperTurnRecordsCacheKey, type TurnCacheHitMetric } from './turn-cache-hit'
import type { ChatTranscriptEntry } from './types'

const TURN_RECORD_ROWS = 60

// History supplies Delivered explicitly. An unknown or in-flight reply
// cannot borrow an earlier attempt's measurement for the same reference.
function completedTurn(entry: ChatTranscriptEntry): string | null {
  if (entry.role !== 'assistant' || !entry.turnRef) return null
  switch (entry.deliveryState) {
    case 'Delivered':
    case 'Cut_recovered':
    case 'Failed':
      return entry.turnRef
    case 'Queued':
    case 'Sending':
    case 'Pending_processing':
    case 'Confirming_delivery':
    case 'Streaming':
    case undefined:
      return null
  }
}

function latestReply(entries: readonly ChatTranscriptEntry[]) {
  for (let i = entries.length - 1; i >= 0; --i) {
    const entry = entries[i]!
    if (completedTurn(entry)) return entry
  }
  return undefined
}

export function useTurnCacheHits(
  keeperName: string,
  epoch: number,
  enabled: boolean,
  entries: readonly ChatTranscriptEntry[],
): (entry: ChatTranscriptEntry) => TurnCacheHitMetric | null {
  const cacheKey = keeperTurnRecordsCacheKey(keeperName, TURN_RECORD_ROWS)
  const records = resourceCache.observe<TurnRecordsResponse>(cacheKey).value
  const latest = enabled ? latestReply(entries) : undefined
  const id = latest?.id
  const turnRef = latest?.turnRef
  // A retry can finish with the same turn number. A new reply still
  // needs its own read even when the cached page contains that number.
  const target = useMemo(() => id && turnRef ? { keeperName, epoch, id, turnRef } : null,
    [keeperName, epoch, id, turnRef])
  // A fast refresh can clear and confirm the same target in a single
  // React batch. Commit each answer independently of the reply identity.
  const [confirmed, setConfirmed] = useState<{ target: NonNullable<typeof target> } | null>(null)
  const sequence = useRef(0)
  const reload = useCallback(async (reason: 'mount' | 'sse' | 'manual') => {
    const request = ++sequence.current
    setConfirmed(null)
    if (!target || !isEpochCurrent(target.epoch)) return
    if (reason === 'sse' && resourceCache.accessDenied(cacheKey)) return
    // A newly completed reply or an explicit change notice supersedes a
    // cached page, even while its TTL is fresh. Join a queued re-read.
    if (reason !== 'manual') resourceCache.invalidateKey(cacheKey)
    const wanted = () => sequence.current === request && isEpochCurrent(target.epoch)
      && !resourceCache.accessDenied(cacheKey)
    const result = await loadTurnRecords(target.keeperName, TURN_RECORD_ROWS, reason, wanted)
    if (wanted() && result.kind === 'value') setConfirmed({ target })
  }, [cacheKey, target])

  useEffect(() => {
    void reload('mount')
    return () => { sequence.current++ }
  }, [reload])

  useFollowedReads(HISTORY_READS, cause => {
    if (target) void reload(cause === 'maybe_behind' ? 'manual' : 'sse')
  }, keeperName, () => {
    if (!target) return false
    // Suppress a superseded read during the notice coalescing delay.
    sequence.current++
    setConfirmed(null)
    return true
  })

  const hits = useMemo(() => target && confirmed?.target === target && records.kind === 'value' && !records.refreshError
    ? indexTurnCacheHitsByRef(records.data.entries) : null, [target, confirmed, records])
  return useCallback((entry: ChatTranscriptEntry) => {
    const ref = completedTurn(entry)
    return ref ? hits?.get(ref) ?? null : null
  }, [hits])
}
