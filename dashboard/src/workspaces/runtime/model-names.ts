/**
 * What people call an account and a call, for the screens that only name them: the Keepers workspace and the Quotas tab.
 *
 * The server names the call of a turn by a runtime id. `runtimeResolved` says which model and account that is, and the
 * read of the Models screen says what the account is called, so all of these screens say the same.
 */

import { computed } from '@preact/signals-react'
import type { modelsScreenQuery$data } from '../../__generated__/modelsScreenQuery.graphql'
import { authSession, canAccessAdmin } from '../../core/auth'
import { storeReadOpening } from '../../core/relay-store-read'
import { resourceCache, type FetchReason } from '../../core/resource-cache'
import { resolveCopy } from '../../lib/copy'
import type { ModelSettings } from '../models/model-types'
import { modelsRead } from '../models/models-read'
import { accountName, modelWords } from '../models/words'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolution,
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

/** Reads them, for a session that may see them. */
export async function loadModelSettings(reason: FetchReason): Promise<void> {
  if (canAccessAdmin(authSession.peek())) await modelsRead.refresh(reason)
}

/** What a call is named from. */
export interface CallNames {
  readonly settings: ModelSettings
  readonly runtimes: readonly RuntimeResolution[]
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

/** `opus high · Claude Code 「a」`. A call the settings no longer have is shown by its id, as is every call before they are read. */
export function callWords(names: CallNames | null, runtimeId: string): string {
  const runtime = names?.runtimes.find(({ id }) => id === runtimeId)
  if (!names || !runtime) return runtimeId
  const model = modelWords({ model: runtime.model, effort: runtime.declared_reasoning_effort ?? null })
  return `${resolveCopy(model)} · ${resolveCopy(accountName(names.settings, runtime.provider_id))}`
}

/** The login of each account that has one, by the name of the account. */
export function loginsOf(settings: ModelSettings | null): ReadonlyMap<string, string> {
  const accounts = settings?.services.flatMap((service) => service.accounts) ?? []
  return new Map(accounts.flatMap(({ name, login }) => (login ? [[name, login] as const] : [])))
}
