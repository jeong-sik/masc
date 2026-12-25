/** The secrets saved for a Keeper. The server never sends their values. */

import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import type { Result } from '../../lib/result'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'

export type SecretScope = 'keeper' | 'shared'

/** An environment variable that is saved. The server never sends its value. */
export interface SavedSecret {
  readonly scope: SecretScope
  readonly name: string
  /** A `reference` is a line of the scope's `refs.toml`, and only that file takes it away. */
  readonly source: 'file' | 'reference'
}

export interface SavedSecrets {
  readonly secrets: readonly SavedSecret[]
  /** Why the server refuses to give the Keeper its secrets now. The names are listed all the same. */
  readonly refusal: string | null
}

function decodeSavedSecrets(raw: unknown): SavedSecrets {
  const projection = isRecord(raw) && isRecord(raw.secret_projection) ? raw.secret_projection : null
  if (projection === null || !Array.isArray(projection.saved_env)) throw new Error('Expected the saved secrets')
  return {
    refusal: typeof projection.error === 'string' ? projection.error : null,
    secrets: projection.saved_env.map((row: unknown): SavedSecret => {
      if (!isRecord(row)) throw new Error('Expected a saved secret')
      const { scope, name, source } = row
      if (scope !== 'keeper' && scope !== 'shared') throw new Error('Expected a known scope')
      if (source !== 'file' && source !== 'reference') throw new Error('Expected a known source')
      if (typeof name !== 'string') throw new Error('Expected the name of a secret')
      return { scope, name, source }
    }),
  }
}

export function fetchKeeperSecretsApi(keeper: string, signal?: AbortSignal): Promise<Result<SavedSecrets, ApiError>> {
  return apiGet<SavedSecrets>(`/api/v1/keepers/${encodeURIComponent(keeper)}/composite`, {
    signal,
    cache: 'no-store',
    timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    decode: decodeSavedSecrets,
  })
}

/** Saves or deletes one, and answers with what is saved after it. */
export function mutateKeeperSecretApi(
  keeper: string,
  payload:
    | { readonly action: 'set_env'; readonly scope: SecretScope; readonly name: string; readonly value: string }
    | { readonly action: 'delete_env'; readonly scope: SecretScope; readonly name: string },
): Promise<Result<SavedSecrets, ApiError>> {
  return apiMutate<SavedSecrets>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/secrets`,
    payload,
    { decode: decodeSavedSecrets },
  )
}
