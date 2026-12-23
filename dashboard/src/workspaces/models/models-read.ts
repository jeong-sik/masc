/** The read behind the Models screen. It is outside the screen's code: a navigation starts it before the screen has arrived. */

import modelsScreenQueryNode, { type modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
import { followReads, noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { createStoreRead } from '../../core/relay-store-read'

const MODEL_READS: readonly ServerRead[] = ['model_settings']
/** How long an answer is taken as current when no notice has marked it. */
const MODEL_SETTINGS_TTL_MS = 15_000
/** Notices come in bursts; one read after the burst settles, as the Keeper runtime picker waits. */
const NOTICE_SETTLE_MS = 450

export const modelsRead = createStoreRead<modelsScreenQuery>({
  key: 'models:settings',
  node: modelsScreenQueryNode,
  variables: {},
  ttlMs: MODEL_SETTINGS_TTL_MS,
  topics: noticeNamesFor(MODEL_READS),
})

/** Reads again when a notice says the settings changed, or when the stream may have missed one. */
export function followModelSettings(): () => void {
  let timer: ReturnType<typeof setTimeout> | null = null
  const settle = () => {
    if (timer !== null) clearTimeout(timer)
    timer = null
  }
  const unfollow = followReads(MODEL_READS, (_due, cause) => {
    settle()
    if (cause === 'maybe_behind') {
      void modelsRead.refresh('sse')
      return
    }
    modelsRead.invalidate()
    timer = setTimeout(() => {
      timer = null
      void modelsRead.refresh('sse')
    }, NOTICE_SETTLE_MS)
  })
  return () => {
    settle()
    unfollow()
  }
}
