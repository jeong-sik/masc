/**
 * The read behind the Models screen, and the line its changes are saved on.
 *
 * Both are outside the screen's code: a navigation starts the read before the
 * screen has arrived, and a change that is out when the screen closes is still
 * saved.
 */

import { fetchQuery } from 'relay-runtime'
import modelsScreenQueryNode, { type modelsScreenQuery, type modelsScreenQuery$data } from '../../__generated__/modelsScreenQuery.graphql'
import { sessionEpoch } from '../../core/auth'
import { followReads, noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { getRelayEnvironment } from '../../core/relay-environment'
import { createStoreRead } from '../../core/relay-store-read'
import { resourceCache } from '../../core/resource-cache'
import type { ModelSettings } from './model-types'
import { saveModelChanges } from './save'
import { createSaveLine } from './save-line'

const MODEL_READS: readonly ServerRead[] = ['model_settings']
/** How long an answer is taken as current when no notice has marked it. */
const MODEL_SETTINGS_TTL_MS = 15_000
/** Notices come in bursts; one read after the burst settles. */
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

/** Whether the last read failed. While the one that is to replace it is out, what the screen has is still as old. */
export function isReadBehind(): boolean {
  const seen = resourceCache.observeKeepingLastValue(modelsRead.key).value
  return seen.kind === 'value' && seen.refreshError !== undefined
}

/** What the Relay store holds. It is asked for over the network only when the store lost a part of it. */
export async function storedSettings(): Promise<ModelSettings | null> {
  const held = await fetchQuery<modelsScreenQuery>(
    getRelayEnvironment(), modelsScreenQueryNode, {}, { fetchPolicy: 'store-or-network' },
  ).toPromise()
  return held?.modelSettings ?? null
}

/**
 * The settings as the server has them now, or `null` when no answer came. When the change stream comes back, a newer read
 * takes the place of the one that is out, and that one hands back what was there before it, though it may have failed. So
 * only an answer that has come since counts.
 */
export async function rereadSettings(): Promise<ModelSettings | null> {
  const before = modelsRead.answers.peek()
  const isAnswered = () => modelsRead.answers.peek() !== before
  const asked = await modelsRead.refresh('manual')
  const isReplaced = (asked.kind === 'value' || asked.kind === 'loading') && !isAnswered()
  const read = isReplaced ? await modelsRead.refresh('sse') : asked
  return isAnswered() && read.kind === 'value' && read.refreshError === undefined ? storedSettings().catch(() => null) : null
}

/** Reads as a notice has it done, so that a read that is out is not cut off. */
export function lookAgain(): void {
  modelsRead.invalidate()
  void modelsRead.refresh('sse')
}

/** The settings of the next answer the store takes in, or `null` when waiting stops. The change stream reads again when it comes back, and so does a person who asks. */
function nextRead(signal: AbortSignal): Promise<ModelSettings | null> {
  if (signal.aborted) return Promise.resolve(null)
  return new Promise((resolve) => {
    let done = false
    let unsubscribe = () => {}
    const before = modelsRead.answers.peek()
    const finish = (settings: ModelSettings | null) => {
      if (done) return
      done = true
      unsubscribe()
      signal.removeEventListener('abort', onAbort)
      resolve(settings)
    }
    const onAbort = () => finish(null)
    signal.addEventListener('abort', onAbort, { once: true })
    unsubscribe = modelsRead.answers.subscribe((answers) => {
      if (answers === before) return
      void storedSettings().catch(() => null).then((settings) => {
        if (settings !== null) finish(settings)
      })
    })
  })
}

/** Each answer is read off the store as it comes in: a screen can be closed, or draw only the last of several. */
function follow(seen: (settings: ModelSettings) => void): void {
  modelsRead.answers.subscribe((answers) => {
    if (answers === 0) return
    const held = getRelayEnvironment().lookup(modelsRead.operation.fragment)
    if (!held.isMissingData) seen((held.data as modelsScreenQuery$data).modelSettings)
  })
}

export const modelsLine = createSaveLine({ stored: storedSettings, reread: rereadSettings, nextRead, follow, save: saveModelChanges })

// A change belongs to the session it was made in.
sessionEpoch.subscribe(() => modelsLine.clear())
