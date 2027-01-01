import type { TurnRecordsResponse } from '../../api/dashboard-turn-records'
import { noticeNamesFor } from '../../core/observer-topics'
import { resourceCache } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err } from '../../lib/result'
import { keeperTurnRecordsCacheKey } from './turn-cache-hit'

export const HISTORY_READS = ['keeper_prompts'] as const
export const HISTORY_TOPICS = noticeNamesFor(HISTORY_READS)

// Chat and received prompts share the same window and invalidation rules.
// Chat can display the label without loading the private prompt inspector.
export function loadTurnRecords(
  keeper: string, limit: number, reason: 'mount' | 'manual' | 'sse', shouldStartQueued?: () => boolean,
) {
  return resourceCache.fetch<TurnRecordsResponse>(
    keeperTurnRecordsCacheKey(keeper, limit),
    (signal) => import('./keeper-turn-evidence-api').then(
      ({ fetchKeeperTurnRecordsApi }) => fetchKeeperTurnRecordsApi(keeper, limit, signal),
      (cause: unknown) => err<ApiError, TurnRecordsResponse>({
        kind: 'network',
        status: null,
        code: 'chunk_load_failed',
        message: cause instanceof Error ? cause.message : String(cause),
        retryable: true,
        cause,
      }),
    ),
    { ttlMs: 30_000, topics: HISTORY_TOPICS, reason, shouldStartQueued },
  )
}
