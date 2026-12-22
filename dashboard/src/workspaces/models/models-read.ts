/**
 * The read behind the Models screen, and the line its edits are saved through.
 *
 * Both are outside the screen's code: a navigation starts the read before the
 * screen has arrived, and an edit that is on its way when the screen closes is
 * still saved, or is still there with its reason when the screen opens again.
 */

import { fetchQuery } from 'relay-runtime'
import modelsScreenQueryNode, { type modelsScreenQuery } from '../../__generated__/modelsScreenQuery.graphql'
import { sessionEpoch } from '../../core/auth'
import { followReads, noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { getRelayEnvironment } from '../../core/relay-environment'
import { createStoreRead } from '../../core/relay-store-read'
import { createEditLine } from './edit-line'
import type { ModelSettings } from './model-types'
import { saveModelChanges } from './save'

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

/** What the Relay store holds. It is asked for over the network only when the store lost a part of it. */
async function storedSettings(): Promise<ModelSettings | null> {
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
  return read.kind === 'value' && read.refreshError === undefined ? storedSettings() : null
}

export const modelsLine = createEditLine({ stored: storedSettings, reread: rereadSettings, save: saveModelChanges })

// An edit belongs to the session it was made in.
sessionEpoch.subscribe(() => modelsLine.clear())
