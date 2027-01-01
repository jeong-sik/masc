/** What waits for a Keeper. */

import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import type { Result } from '../../lib/result'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import { waitingRowDetailLines } from './turn-context'
import type { KeeperWaitingInventoryData, KeeperWaitingRow, QueuedEvent } from './types'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'
import { asFiniteNumber } from '../../lib/json-coerce'
import { isQueueSequence } from '../../lib/keeper-chat-queue'
import { randomUuid } from '../../lib/uuid'

function decodeQueuedEvent(raw: unknown): QueuedEvent {
  if (!isRecord(raw) || typeof raw.source_ref !== 'string' || !/^[0-9a-f]{64}$/.test(raw.source_ref)
    || !isQueueSequence(raw.source_incarnation)) throw new Error('Invalid waiting event address')
  return { source_ref: raw.source_ref, source_incarnation: raw.source_incarnation }
}

const address = (event: QueuedEvent) => event.source_ref + '/' + event.source_incarnation

/** Group members are all the addresses to cancel, including the row's own
 * address. A partial group would give a different meaning to the button. */
function decodeQueuedEvents(row: Record<string, unknown>, keeper: string): readonly QueuedEvent[] {
  const { detail } = row
  if (row.source !== 'event_queue_pending' || !isRecord(detail)) return []
  if (!['group_members', 'group_count', 'source_ref', 'source_incarnation'].some(key => key in detail)) return []
  if (row.keeper_name !== keeper) throw new Error('Waiting event belongs to another Keeper')
  const selected = decodeQueuedEvent(detail)
  if (!('group_members' in detail) && !('group_count' in detail)) return [selected]
  if (!Array.isArray(detail.group_members) || detail.group_members.length !== detail.group_count) {
    throw new Error('Incomplete waiting event group')
  }
  const members = detail.group_members.map(decodeQueuedEvent)
  if (!members.some(event => address(event) === address(selected))) throw new Error('Missing selected waiting event')
  return members
}

function decodeWaitingRow(raw: unknown, keeper: string): KeeperWaitingRow {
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
    events: decodeQueuedEvents(raw, keeper),
  }
}

function decodeWaitingInventory(raw: unknown, status: number, keeper: string): KeeperWaitingInventoryData {
  if (status !== 200 || !isRecord(raw) || raw.ok === false || 'error' in raw
    || !Array.isArray(raw.rows) || !isCount(raw.total_row_count) || raw.total_row_count < raw.rows.length) {
    throw new Error('Expected the waiting rows and their count')
  }
  const rows = raw.rows.map(row => decodeWaitingRow(row, keeper))
  const seen = new Set<string>()
  for (const row of rows) {
    for (const event of row.events) {
      const key = address(event)
      if (seen.has(key)) throw new Error('Duplicate waiting event')
      seen.add(key)
    }
  }
  return {
    rows,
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
    { signal, cache: 'no-store', timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode: (raw, status) => decodeWaitingInventory(raw, status, keeper) },
  )
}

export type Cancellation = {
  readonly status: 'applied' | 'already_applied' | 'committed_followup_failed'
  readonly audited: boolean
}

/** Cancellation can commit before projection or the audit log fails. Neither
 * a generic HTTP success nor an unrelated transition confirms this event. */
function cancellation(
  raw: unknown, status: number, keeper: string, event: QueuedEvent, id: string,
): Cancellation | null {
  if (status !== 200 || !isRecord(raw) || raw.schema !== 'keeper_event_queue.operator.result.v1'
    || raw.ok !== true || 'error' in raw || raw.keeper_name !== keeper) return null
  const { operation, result, audit } = raw
  if (!isRecord(operation) || operation.action !== 'cancel' || operation.operator_operation_id !== id
    || operation.source_ref !== event.source_ref || operation.source_incarnation !== event.source_incarnation
    || !isRecord(result) || !isNonBlank(result.transition_id) || 'error' in result) return null
  const audited = isRecord(audit) && audit.recorded === true && Object.keys(audit).length === 1
  switch (result.status) {
    case 'applied':
    case 'already_applied':
      if (Object.keys(result).length !== 2) return null
      return { status: result.status, audited }
    case 'committed_followup_failed': return { status: result.status, audited }
    default: return null
  }
}

export function cancelQueuedEvent(keeper: string, event: QueuedEvent): Promise<Result<Cancellation | null, ApiError>> {
  const id = randomUuid()
  return apiMutate('POST', `/api/v1/keepers/${encodeURIComponent(keeper)}/events/operator`, {
    schema: 'keeper_event_queue.operator.request.v2',
    action: 'cancel',
    source_ref: event.source_ref,
    source_incarnation: event.source_incarnation,
    operator_operation_id: id,
    reason: 'cancelled on the dashboard',
  }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: (raw, status) => cancellation(raw, status, keeper, event, id) })
}
