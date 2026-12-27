/** What waits for a Keeper. */

import type { Result } from '../../lib/result'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import { waitingRowDetailLines } from './turn-context'
import type { KeeperWaitingInventoryData, KeeperWaitingRow, QueuedEvent } from './types'
import { isCount, isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import { randomUuid } from '../../lib/uuid'

function decodeQueuedEvent(raw: unknown): readonly QueuedEvent[] {
  if (!isRecord(raw)) return []
  const source_ref = asNonEmptyString(raw.source_ref)
  const source_incarnation = asNonEmptyString(raw.source_incarnation)
  return source_ref === null || source_incarnation === null ? [] : [{ source_ref, source_incarnation }]
}

/** A row that stands for several events names each of them in `group_members`. */
function decodeQueuedEvents(detail: unknown): readonly QueuedEvent[] {
  return isRecord(detail) && Array.isArray(detail.group_members)
    ? detail.group_members.flatMap(decodeQueuedEvent)
    : decodeQueuedEvent(detail)
}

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
    events: decodeQueuedEvents(raw.detail),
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

/** Takes one event out of the Keeper's queue. The server refuses while a turn runs. */
export function cancelQueuedEvent(keeper: string, event: QueuedEvent): Promise<Result<unknown, ApiError>> {
  return apiMutate('POST', `/api/v1/keepers/${encodeURIComponent(keeper)}/events/operator`, {
    schema: 'keeper_event_queue.operator.request.v2',
    action: 'cancel',
    ...event,
    operator_operation_id: randomUuid(),
    reason: 'cancelled on the dashboard',
  })
}
