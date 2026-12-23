/**
 * The read behind the Models screen, and the line its changes are saved on.
 *
 * Both are outside the screen's code: a navigation starts the read before the
 * screen has arrived, and a change that is out when the screen closes is still
 * saved.
 */

import { fetchQuery } from 'relay-runtime'
import modelsScreenQueryNode, { type modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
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
/** A computer that slept does not run its timers on time, so what is waited for is looked at this often. A read that failed is tried again then too. */
export const LOOK_AGAIN_MS = 30_000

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
 * The settings as the server has them now. When the change stream comes back, a newer read takes the place of the one
 * that is out, and that one hands back what was there before it. The newer read is the one with the answer.
 */
async function rereadSettings(): Promise<ModelSettings | null> {
  const before = modelsRead.answers.peek()
  const asked = await modelsRead.refresh('manual')
  const isReplaced = (asked.kind === 'value' || asked.kind === 'loading') && modelsRead.answers.peek() === before
  const read = isReplaced ? await modelsRead.refresh('sse') : asked
  return read.kind === 'value' && read.refreshError === undefined ? storedSettings().catch(() => null) : null
}

/** Reads as a notice has it done, so that a read that is out is not cut off. */
export function lookAgain(): void {
  modelsRead.invalidate()
  void modelsRead.refresh('sse')
}

/**
 * The settings of the next answer the store takes in. The change stream reads again when it comes back. No notice comes
 * while it never broke, so the settings are asked for now and then too.
 */
function nextRead(): Promise<ModelSettings> {
  return new Promise((resolve) => {
    const before = modelsRead.answers.peek()
    const timer = setInterval(lookAgain, LOOK_AGAIN_MS)
    const unsubscribe = modelsRead.answers.subscribe((answers) => {
      if (answers === before) return
      void storedSettings().catch(() => null).then((settings) => {
        if (settings === null) return
        unsubscribe()
        clearInterval(timer)
        resolve(settings)
      })
    })
  })
}

export const modelsLine = createSaveLine({ stored: storedSettings, reread: rereadSettings, nextRead, save: saveModelChanges })

// A change belongs to the session it was made in.
sessionEpoch.subscribe(() => modelsLine.clear())
