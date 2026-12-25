/** What waits for a Keeper. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet } from '../../core/transport'
import { waitingRowDetailLines } from './turn-context'
import type { KeeperWaitingInventoryData, KeeperWaitingRow } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

export function fetchKeeperWaitingInventoryApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperWaitingInventoryData | null, ApiError>> {
  return apiGet<KeeperWaitingInventoryData | null>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/waiting-inventory`,
    {
      signal,
      decode: (raw) => {
        const body = isRecord(raw) && isRecord(raw.data) ? raw.data : raw
        if (!isRecord(body)) return null
        const rowsRaw = Array.isArray(body.rows) ? body.rows : []
        const rows: KeeperWaitingRow[] = []
        for (const item of rowsRaw) {
          if (!isRecord(item)) continue
          const source = asNonEmptyString(item.source)
          const waitingOn = asNonEmptyString(item.waiting_on)
          if (!source || !waitingOn) continue
          rows.push({
            keeper_name: asNonEmptyString(item.keeper_name),
            source,
            waiting_on: waitingOn,
            what: typeof item.what === 'string' ? item.what : '',
            wake_producer: asNonEmptyString(item.wake_producer) ?? '',
            since: asFiniteNumber(item.since),
            due_at: asFiniteNumber(item.due_at),
            next_action: typeof item.next_action === 'string' ? item.next_action : '',
            detail_lines: waitingRowDetailLines(item.detail),
          })
        }
        return {
          schema: asNonEmptyString(body.schema) ?? 'masc.keeper_waiting_inventory',
          keeper_count: asFiniteNumber(body.keeper_count) ?? 0,
          waiting_keeper_count: asFiniteNumber(body.waiting_keeper_count) ?? 0,
          row_count: asFiniteNumber(body.row_count) ?? rows.length,
          total_row_count: asFiniteNumber(body.total_row_count) ?? rows.length,
          oldest_age_seconds: asFiniteNumber(body.oldest_age_seconds),
          rows,
        }
      },
    },
  )
}
