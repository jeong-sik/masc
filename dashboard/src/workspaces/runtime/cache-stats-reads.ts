/**
 * The Efficiency tab's dashboard cache read (`cache-stats-reads.ts`).
 *
 * `Query.cacheStats` is one read for the cache statistics section, and the
 * answer lives in the Relay store (`core/relay-store-read.ts`). The section
 * reads when it mounts; the tab reads on the screen's refresh button and on
 * the Observer changes below.
 */

import cacheStatsQueryNode, {
  type EfficiencyTabCacheStatsQuery,
} from '../../__generated__/EfficiencyTabCacheStatsQuery.graphql'
import { createStoreRead } from '../../core/relay-store-read'

/** How long an answer is taken as current when nothing has invalidated it. */
export const CACHE_STATS_TTL_MS = 15_000

/** Topics that make the answer stale. */
const CACHE_STATS_TOPICS: readonly string[] = ['cache_stats', 'model_metrics', 'telemetry']

/**
 * Observer topics that start a read. `dataset_invalidation` names the dataset
 * it covers only in its payload, so a frame of that kind is a reason to read
 * whatever it covers.
 */
export const CACHE_STATS_CHANGE_TOPICS: ReadonlySet<string> = new Set([
  ...CACHE_STATS_TOPICS,
  'dataset_invalidation',
])

export const cacheStatsRead = createStoreRead<EfficiencyTabCacheStatsQuery>({
  key: 'runtime:cache-stats',
  node: cacheStatsQueryNode,
  variables: {},
  ttlMs: CACHE_STATS_TTL_MS,
  topics: CACHE_STATS_TOPICS,
})

/** An Observer change that touches the statistics: the answer is stale, read again. */
export function readCacheStatsAfterChange() {
  cacheStatsRead.invalidate()
  return cacheStatsRead.refresh('sse')
}
