/**
 * The reads that name a call and an account (`call-words.ts`), for the screens that only name them: the Keepers
 * workspace and the Quotas tab.
 */

import { computed } from '@preact/signals-react'
import type { modelsScreenQuery$data } from '../../__generated__/modelsScreenQuery.graphql'
import { authSession, canAccessAdmin } from '../../core/auth'
import { storeReadOpening } from '../../core/relay-store-read'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import type { ModelSettings } from '../models/model-types'
import { modelsRead } from '../models/models-read'
import type { CallNames } from './call-words'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolvedPayload,
} from './types'

/** The Relay store that holds an answer. It stays the same one while the answer is read again. */
const answeredStore = computed(() => {
  if (!canAccessAdmin(authSession.value)) return null
  const opening = storeReadOpening(modelsRead)
  return opening.kind === 'readable' ? opening.environment : null
})

/** The settings as the server last said them. `null` before it has, and for a session that may not see whose accounts they are. */
export const modelSettings = computed((): ModelSettings | null => {
  void modelsRead.answers.value
  const held = answeredStore.value?.lookup(modelsRead.operation.fragment)
  return held && !held.isMissingData ? (held.data as modelsScreenQuery$data).modelSettings : null
})

/** The settings as they were last read, and why the last read of them did not answer. */
export interface ModelsHeld {
  readonly settings: ModelSettings | null
  readonly failure: string | null
}

const UNNAMED_FAILURE = '모델 설정 조회 실패'

export const modelsHeld = computed((): ModelsHeld => {
  const settings = modelSettings.value
  if (!canAccessAdmin(authSession.value)) return { settings, failure: null }
  const opening = storeReadOpening(modelsRead)
  switch (opening.kind) {
    case 'readable':
      return { settings, failure: opening.refreshError }
    case 'unreadable':
      return { settings, failure: opening.read.kind === 'failed' ? opening.read.error.message : opening.read.reason ?? UNNAMED_FAILURE }
    case 'reading':
    case 'not_permitted':
      return { settings, failure: null }
  }
})

/** Reads them, for a session that may see them. */
export async function loadModelSettings(reason: FetchReason): Promise<void> {
  if (canAccessAdmin(authSession.peek())) await modelsRead.refresh(reason)
}

const resolvedRuntimes = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY)

/** `null` until both have been read, and for a session that may not see whose accounts they are. */
export const callNames = computed((): CallNames | null => {
  const settings = modelSettings.value
  const resolved = resolvedRuntimes.value
  return settings && resolved.kind === 'value' ? { settings, runtimes: resolved.data.runtimes } : null
})

export async function loadCallNames(reason: FetchReason): Promise<void> {
  if (!canAccessAdmin(authSession.peek())) return
  await Promise.all([
    modelsRead.refresh(reason),
    resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS, topics: RUNTIME_RESOLVED_NOTICES, reason,
    }),
  ])
}
