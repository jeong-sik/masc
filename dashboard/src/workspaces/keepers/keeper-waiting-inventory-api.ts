/** What waits for a Keeper. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet } from '../../core/transport'
import { waitingRowDetailLines } from './turn-context'
import type { KeeperWaitingInventoryData, KeeperWaitingRow } from './types'
import { isCount, isRecord } from '../../lib/type-guards'
import { asFiniteNumber } from '../../lib/json-coerce'

function decodeWaitingRow(raw: unknown): KeeperWaitingRow {
  if (!isRecord(raw)) throw new Error('Expected a waiting row')
  const { source, waiting_on, what, next_action } = raw
  if (typeof source !== 'string' || typeof waiting_on !== 'string'
    || typeof what !== 'string' || typeof next_action !== 'string') {
    throw new Error('Expected what a waiting row waits on')
  }
  return {
    source,
    waiting_on,
    what,
    next_action,
    since: asFiniteNumber(raw.since),
    due_at: asFiniteNumber(raw.due_at),
    detail_lines: waitingRowDetailLines(raw.detail),
  }
}

function decodeWaitingInventory(raw: unknown): KeeperWaitingInventoryData {
  if (!isRecord(raw) || !Array.isArray(raw.rows) || !isCount(raw.total_row_count)) {
    throw new Error('Expected the waiting rows and their count')
  }
  return {
    rows: raw.rows.map(decodeWaitingRow),
    total_row_count: raw.total_row_count,
    oldest_age_seconds: asFiniteNumber(raw.oldest_age_seconds),
  }
}

export function fetchKeeperWaitingInventoryApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperWaitingInventoryData, ApiError>> {
  return apiGet<KeeperWaitingInventoryData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/waiting-inventory`,
    { signal, decode: decodeWaitingInventory },
  )
}
