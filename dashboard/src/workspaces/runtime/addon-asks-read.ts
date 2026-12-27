import { fetchLaneAddonAsks, type AddonAskId } from '../../api/addon-asks'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { subscribeObserverResync } from '../../core/observer'
import { followReads, noticeNamesFor } from '../../core/observer-notice'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import type { ApiRequestOptions } from '../../core/transport'
import { receipts, retireReplacedDecisions } from './addon-workshop-receipts'
import type { LaneAddonAsksResponse } from './types'

export const LANE_ADDON_ASKS_KEY = 'runtime:lane-addons-asks'
export const addonAsks = resourceCache.observe<LaneAddonAsksResponse>(LANE_ADDON_ASKS_KEY)

/** Two installations of one package may ask under the same id. */
export const addonAskKey = (ask: AddonAskId): string => JSON.stringify([ask.declaration_id, ask.ask_id])

export async function readLaneAddonAsks(
  reason: FetchReason,
  opts: Pick<ApiRequestOptions<unknown>, 'timeoutMs' | 'fetchImpl'> = {},
) {
  let before: typeof receipts.value | undefined
  const read = await resourceCache.fetch<LaneAddonAsksResponse>(
    LANE_ADDON_ASKS_KEY,
    (signal) => {
      before = receipts.peek()
      return fetchLaneAddonAsks({ ...opts, signal })
    },
    // Invalidate on the notices the reader follows. An unrelated worker
    // observation must not leave a draft stale until the next question.
    { ttlMs: 15_000, topics: noticeNamesFor(['lane_addon_asks']), reason },
  )
  if (before?.size && read.kind === 'value' && !read.stale && addonAsks.peek() === read) {
    const serving = new Map<string, string>()
    for (const row of read.data.asks) {
      if (row.answer_instance_id !== undefined) serving.set(addonAskKey(row), row.answer_instance_id)
    }
    retireReplacedDecisions(before, serving)
  }
  return read
}

/** The shell and the rack can be mounted together. Invalidate once per
 *  notice so a second observer cannot queue a redundant read. */
let watchers = 0
let stop: (() => void) | null = null

export function watchAddonAsks(fetchImpl?: typeof fetch) {
  if (watchers === 0) {
    const refresh = () => {
      if (!canAccessMemberWorkspace(authSession.peek())) return
      resourceCache.invalidateKey(LANE_ADDON_ASKS_KEY)
      void readLaneAddonAsks('sse', { fetchImpl })
    }
    const unfollow = followReads(['lane_addon_asks'], refresh)
    const unsync = subscribeObserverResync(refresh)
    stop = () => { unfollow(); unsync() }
  }
  watchers++
  return () => {
    watchers--
    if (watchers === 0) {
      stop?.()
      stop = null
    }
  }
}
