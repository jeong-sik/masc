/** What an operator says to a Keeper once, for its next turn to read. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import type { KeeperOperatorNoteData } from './types'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'
import { asFiniteNumber } from '../../lib/json-coerce'

function decodeKeeperOperatorNote(raw: unknown, keeper: string, submitted?: string): KeeperOperatorNoteData {
  if (!isRecord(raw) || !isNonBlank(keeper) || raw.keeper !== keeper || typeof raw.pending !== 'boolean'
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)
    || 'error' in raw || 'error_code' in raw || !isRecord(raw.note)
    || !isNonBlank(raw.note.text) || !isNonBlank(raw.note.created_by)) {
    throw new Error('전할 말의 대상과 작성자를 확인할 수 없습니다.')
  }
  if (submitted !== undefined && (raw.ok !== true || !raw.pending || raw.note.text !== submitted)) {
    throw new Error('저장 확인 응답과 보낸 말이 일치하지 않습니다.')
  }
  const created = asFiniteNumber(raw.note.created_at)
  if (created === null || created < 0) throw new Error('전할 말의 작성 시각을 확인할 수 없습니다.')
  const fields = { keeper, text: raw.note.text, created_by: raw.note.created_by, created_at: created }
  if (raw.pending && raw.note.consumed_at === null && raw.note.consumed_turn === null) {
    return { ...fields, pending: true, consumed_at: null, consumed_turn: null }
  }
  const at = asFiniteNumber(raw.note.consumed_at)
  if (!raw.pending && at !== null && at >= 0 && isCount(raw.note.consumed_turn)) {
    return { ...fields, pending: false, consumed_at: at, consumed_turn: raw.note.consumed_turn }
  }
  throw new Error('전한 시각과 턴 기록이 대기 상태와 일치하지 않습니다.')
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
    { signal, decode: (raw) => decodeKeeperOperatorNote(raw, keeper, text) },
  )
}
