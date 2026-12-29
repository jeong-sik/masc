/**
 * What changed in the World memory, as this dashboard asks it.
 *
 * `Query.worldMemoryDiff` answers for a period, or for one change by its number in the World log. Each period and each
 * change is a read of its own, and its answer lives in the Relay store (`core/relay-store-read.ts`), so reading a
 * period again, or failing to, takes nothing off the screen.
 */

import { graphql } from 'relay-runtime'
import worldMemoryChangeRequest, {
  type WorldMemoryDiffReadsChangeQuery,
} from '../../__generated__/WorldMemoryDiffReadsChangeQuery.graphql'
import worldMemoryDiffRequest, {
  type WorldMemoryDiffReadsQuery,
} from '../../__generated__/WorldMemoryDiffReadsQuery.graphql'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { createStoreRead, type StoreRead, type StoreReadOpening } from '../../core/relay-store-read'
import type { TimeWindow } from '../../core/time-window'

void graphql`
  query WorldMemoryDiffReadsQuery($window: MemoryDiffWindow!) {
    worldMemoryDiff(window: $window) {
      __typename
      ... on WorldMemoryDiff {
        observedRev
      }
      ... on MemoryDiffUnavailable {
        detail
      }
    }
    ...MemoryTabDiff_query
  }
`

void graphql`
  query WorldMemoryDiffReadsChangeQuery($seq: Int!) {
    worldMemoryDiff(fromRev: $seq, toRev: $seq) {
      __typename
      ... on MemoryDiffUnavailable {
        detail
      }
    }
    ...WorldMemoryChange_query
  }
`

/** How long an answer about the World memory is taken as current when nothing has marked it stale. */
export const WORLD_MEMORY_TTL_MS = 12_000
export const WORLD_MEMORY_READS: readonly ServerRead[] = ['world_memory']
/** The generic `memory` topic also covers private Keeper activity, which doesn't change the shared log. */
export const WORLD_MEMORY_TOPICS = noticeNamesFor(WORLD_MEMORY_READS)

type WorldMemoryDiffRead = StoreRead<WorldMemoryDiffReadsQuery>
export type WorldMemoryChangeRead = StoreRead<WorldMemoryDiffReadsChangeQuery>

/** The World log cannot be read: that is a failed read, in the server's words, and not an answer without changes. */
function unreadLog(
  { worldMemoryDiff }: (WorldMemoryDiffReadsQuery | WorldMemoryDiffReadsChangeQuery)['response'],
): string | null {
  switch (worldMemoryDiff.__typename) {
    case 'WorldMemoryDiff':
      return null
    case 'MemoryDiffUnavailable':
      return worldMemoryDiff.detail
    default: {
      const unnamed: '%other' = worldMemoryDiff.__typename
      return `알 수 없는 응답입니다 (${unnamed}). 페이지를 새로고침하세요.`
    }
  }
}

function periodRead(period: TimeWindow, window: WorldMemoryDiffReadsQuery['variables']['window']): WorldMemoryDiffRead {
  return createStoreRead<WorldMemoryDiffReadsQuery>({
    key: `kn:memory:diff:${period}`,
    node: worldMemoryDiffRequest,
    variables: { window },
    refusal: unreadLog,
    ttlMs: WORLD_MEMORY_TTL_MS,
    topics: WORLD_MEMORY_TOPICS,
  })
}

/** The changes of a period. */
export const worldMemoryDiffReads: Readonly<Record<TimeWindow, WorldMemoryDiffRead>> = {
  '24h': periodRead('24h', 'WINDOW_24H'),
  '7d': periodRead('7d', 'WINDOW_7D'),
  '30d': periodRead('30d', 'WINDOW_30D'),
}

const changeReads = new Map<number, WorldMemoryChangeRead>()

/**
 * One change, by its number. A view that begins to show it reads it, however lately it was read: the server leaves out
 * a change whose memory is private by now. No notice marks it stale. The view reads it again together with the period.
 */
export function worldMemoryChangeRead(seq: number): WorldMemoryChangeRead {
  let read = changeReads.get(seq)
  if (read === undefined) {
    read = createStoreRead<WorldMemoryDiffReadsChangeQuery>({
      key: `kn:memory:diff:r${seq}`,
      node: worldMemoryChangeRequest,
      variables: { seq },
      refusal: unreadLog,
      ttlMs: 0,
      topics: [],
    })
    changeReads.set(seq, read)
  }
  return read
}

/** The standalone reader does not publish to the analysis store. A later
 * return to the graph must check both the period and any link anew. */
export function forgetWorldAnalysis() {
  for (const read of Object.values(worldMemoryDiffReads)) read.forget()
  for (const read of changeReads.values()) read.forget()
}

/** What a view can say of the changes it asked for. */
export type WorldMemoryHistoryStatus = 'loading' | 'failed' | 'unavailable' | 'ready'

export function worldMemoryHistoryStatus(opening: StoreReadOpening<WorldMemoryDiffReadsQuery>): WorldMemoryHistoryStatus {
  switch (opening.kind) {
    case 'readable':
      return 'ready'
    case 'unreadable':
      return opening.read.kind === 'failed' ? 'failed' : 'unavailable'
    case 'reading':
    case 'not_permitted':
      return 'loading'
  }
}
