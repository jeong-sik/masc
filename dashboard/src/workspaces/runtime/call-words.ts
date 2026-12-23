/**
 * What people call an account and a call.
 *
 * The server names the call of a turn by a runtime id. `runtimeResolved` says which model and account that is, and the
 * read of the Models screen says what the account is called, so every screen that names a call says the same.
 */

import { resolveCopy } from '../../lib/copy'
import type { ModelSettings } from '../models/model-types'
import { accountName, modelWords } from '../models/words'
import type { RuntimeResolution } from './types'

/** What a call is named from. */
export interface CallNames {
  readonly settings: ModelSettings
  readonly runtimes: readonly RuntimeResolution[]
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
