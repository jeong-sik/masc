/** The models an account can call, asked of its server: `POST /api/v1/runtime/models/listed`. Only for an account that `listsModels`. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate } from '../../../core/transport'
import { isCount, isRecord, isStringArray } from '../../../lib/type-guards'
import { tryUuidV7 } from '../../../lib/uuid'
import { ALL_EFFORTS } from '../step-draft'
import { say } from '../words'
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
}

export type ListedAnswer =
  | { readonly kind: 'listed'; readonly models: readonly ListedModel[] }
  | { readonly kind: 'refused'; readonly refusals: readonly ConnectRefusal[] }
  | { readonly kind: 'failed'; readonly message: string }

interface Request {
  readonly account: string
  readonly expected_revision: string
  readonly listing_id: string
}

const only = (entry: Record<string, unknown>, keys: readonly string[]) => Object.keys(entry).every((key) => keys.includes(key))
const stated = (value: unknown): value is boolean | null => value === null || typeof value === 'boolean'

function decodeListed(request: Request, raw: unknown, status: number): readonly ListedModel[] {
  if (status !== 200 || !isRecord(raw) || raw.ok !== true || raw.account !== request.account ||
      raw.listing_id !== request.listing_id || raw.source_revision !== request.expected_revision ||
      !only(raw, ['ok', 'account', 'listing_id', 'source_revision', 'models']) || !Array.isArray(raw.models)) {
    throw new Error('The reply does not confirm this model listing.')
  }
  const seen = new Set<string>()
  return raw.models.map((entry: unknown): ListedModel => {
    if (!isRecord(entry) || !only(entry, ['model', 'window', 'takes_tools', 'takes_images', 'efforts', 'thinking_switch']) ||
        typeof entry.model !== 'string' || entry.model.trim() === '' || seen.has(entry.model) ||
        (entry.window !== null && (!isCount(entry.window) || entry.window === 0)) ||
        !stated(entry.takes_tools) || !stated(entry.takes_images) || typeof entry.thinking_switch !== 'boolean' ||
        (entry.efforts !== null && (!isStringArray(entry.efforts) || new Set(entry.efforts).size !== entry.efforts.length ||
          !entry.efforts.every((name) => ALL_EFFORTS.includes(name))))) {
      throw new Error('Invalid or duplicate listed model.')
    }
    seen.add(entry.model)
    return {
      model: entry.model,
      window: entry.window,
      takesTools: entry.takes_tools,
      takesImages: entry.takes_images,
      efforts: entry.efforts,
      thinkingSwitch: entry.thinking_switch,
    }
  })
}

export async function listModels(account: string, revision: string, signal?: AbortSignal): Promise<ListedAnswer> {
  const id = tryUuidV7()
  if (!id) return { kind: 'failed', message: say('조회 번호를 만들지 못했습니다.', 'Could not identify this request.') }
  const request = { account, expected_revision: revision, listing_id: id }
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models/listed',
    request,
    {
      decode: (raw, status) => decodeListed(request, raw, status),
      timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      ...(signal && { signal }),
    },
  )
  if (answer.ok) return { kind: 'listed', models: answer.value }
  const { kind, message, body } = answer.error
  if (kind === 'decode') return {
    kind: 'failed',
    message: say('선택한 계정의 모델 목록을 확인하지 못했습니다.', 'Could not confirm the list for this account.'),
  }
  if (answer.error.code === 'revision_conflict') return {
    kind: 'failed',
    message: say('설정이 바뀌었습니다. 새로 읽고 다시 선택하세요.', 'Settings changed. Refresh and choose again.'),
  }
  const refusals = kind === 'validation' ? readConnectRefusals(body, message) : []
  return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'failed', message }
}
