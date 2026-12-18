/**
 * HITL wire payload decoders for shell-state.
 *
 * Kept in a dedicated module so `refreshPendingHitl` loads the decoders
 * concurrently with its HTTP requests instead of bloating the initial boot chunk,
 * while `shell-state.ts` still re-exports the pure parsers for tests.
 */

import { decodeKeeperAsksWire } from '../api/hitl-decoders'
import { earliestFirst } from '../lib/earliest-first'
import { readInstantMs } from '../lib/format-time'
import { decodeReviewObservation } from '../lib/review-observation'
import { decodeVerificationCoverage } from '../lib/verification-coverage'
import type {
  PendingAskItem,
  PendingVerificationItem,
} from './shell-state'

export { decodeKeeperAsksWire, decodeVerificationCoverage }

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function asNonEmptyString(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

export function parseKeeperAsksPayload(
  raw: unknown,
  workspaceId: string,
): readonly PendingAskItem[] {
  const decoded = decodeKeeperAsksWire(raw)
  if (!decoded.ok) return []
  return decoded.asks.map((ask) => ({
    askId: ask.askId,
    keeper: ask.keeper,
    prompt: ask.promptSummary ?? 'Keeper awaiting operator answer',
    questionCount: ask.questionCount,
    askedAt: ask.askedAt,
    workspaceId,
    revision: ask.revision,
    // The REST list does not say which waits the server pushes.
    pushedToOperator: null,
  }))
}

export function parsePendingVerificationsPayload(
  raw: unknown,
  workspaceId: string,
): readonly PendingVerificationItem[] {
  if (!isRecord(raw)) return []
  const list = Array.isArray(raw.requests)
    ? raw.requests
    : Array.isArray(raw.items)
      ? raw.items
      : []
  const items: PendingVerificationItem[] = []
  for (const row of list) {
    if (!isRecord(row)) continue
    const requestId = asNonEmptyString(row.request_id) ?? asNonEmptyString(row.id)
    const taskId = asNonEmptyString(row.task_id)
    if (!requestId || !taskId) continue
    items.push({
      requestId,
      taskId,
      title: asNonEmptyString(row.task_title) ?? asNonEmptyString(row.title) ?? taskId,
      worker: asNonEmptyString(row.submitted_by) ?? asNonEmptyString(row.worker) ?? asNonEmptyString(row.producer),
      waitingSinceMs: readInstantMs(typeof row.created_at === 'string' ? row.created_at : null),
      review: decodeReviewObservation(row.review_observation),
      workspaceId,
    })
  }
  // Longest wait first: the overlay shows the head of this list.
  return earliestFirst(items, (item) => item.waitingSinceMs)
}
