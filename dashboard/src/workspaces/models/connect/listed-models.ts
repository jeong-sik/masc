/** The models an account can call, asked of its server: `POST /api/v1/runtime/models/listed`. Only for an account that `listsModels`. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate } from '../../../core/transport'
import { isRecord, isStringArray } from '../../../lib/type-guards'
import { readConnectRefusals, type ConnectRefusal } from './connect-refusals'

/** Each part means what it does of a `ModelOffer`. `null` is what the server does not say, and a person does before the model goes into an order. */
export interface ListedModel {
  readonly model: string
  readonly window: number | null
  readonly takesTools: boolean | null
  readonly takesImages: boolean | null
  /** Empty when it takes no effort. */
  readonly efforts: readonly string[] | null
  readonly thinkingSwitch: boolean
  /** Of what several accounts say together: one of them names the efforts, also where `efforts` is `null` since not all do. */
  readonly isEffortKnownToSome?: boolean
}

export type ListedAnswer =
  | { readonly kind: 'listed'; readonly models: readonly ListedModel[] }
  | { readonly kind: 'refused'; readonly refusals: readonly ConnectRefusal[] }
  | { readonly kind: 'failed'; readonly message: string }

const said = (raw: unknown): boolean | null => (typeof raw === 'boolean' ? raw : null)

function decodeListed(raw: unknown): readonly ListedModel[] {
  if (!isRecord(raw) || !Array.isArray(raw.models)) throw new Error('the answer lists no models')
  return raw.models.map((entry: unknown): ListedModel => {
    if (!isRecord(entry) || typeof entry.model !== 'string') throw new Error('a listed model has no name')
    return {
      model: entry.model,
      window: typeof entry.window === 'number' ? entry.window : null,
      takesTools: said(entry.takes_tools),
      takesImages: said(entry.takes_images),
      efforts: isStringArray(entry.efforts) ? entry.efforts : null,
      thinkingSwitch: entry.thinking_switch === true,
    }
  })
}

export async function listModels(account: string, signal?: AbortSignal): Promise<ListedAnswer> {
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models/listed',
    { account },
    { decode: decodeListed, timeoutMs: DEFAULT_POST_TIMEOUT_MS, ...(signal && { signal }) },
  )
  if (answer.ok) return { kind: 'listed', models: answer.value }
  const { kind, message, body } = answer.error
  const refusals = kind === 'validation' ? readConnectRefusals(body, message) : []
  return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'failed', message }
}
