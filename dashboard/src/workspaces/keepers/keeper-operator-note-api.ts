/** What an operator says to a Keeper once, for its next turn to read. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import type { KeeperOperatorNoteData } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

function decodeKeeperOperatorNote(raw: unknown, keeper: string): KeeperOperatorNoteData {
  if (!isRecord(raw) || raw.keeper !== keeper || typeof raw.pending !== 'boolean'
    || !isRecord(raw.note) || typeof raw.note.text !== 'string') {
    throw new Error('전할 말의 응답을 확인할 수 없습니다.')
  }
  return {
    keeper,
    pending: raw.pending,
    text: raw.note.text,
    created_by: asNonEmptyString(raw.note.created_by) ?? '',
    created_at: asFiniteNumber(raw.note.created_at) ?? 0,
    consumed_turn: asFiniteNumber(raw.note.consumed_turn),
  }
}

export function fetchKeeperOperatorNoteApi(keeper: string, signal?: AbortSignal): Promise<Result<KeeperOperatorNoteData, ApiError>> {
  return apiGet<KeeperOperatorNoteData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/operator-note`,
    { signal, decode: (raw) => decodeKeeperOperatorNote(raw, keeper) },
  )
}

export function saveKeeperOperatorNoteApi(keeper: string, text: string, signal?: AbortSignal): Promise<Result<KeeperOperatorNoteData, ApiError>> {
  return apiMutate<KeeperOperatorNoteData>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/operator-note`,
    { text },
    { signal, decode: (raw) => decodeKeeperOperatorNote(raw, keeper) },
  )
}
