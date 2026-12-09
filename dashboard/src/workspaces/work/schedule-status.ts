// Projection statuses the server writes for a wake's keeper evidence
// (lib/schedule/schedule_contract_values.ml, `*_to_string`).
// A spelling outside the list stays visible as `unknown` with its raw text.

export const REACTION_STATUSES = [
  'conflicting_terminal_evidence', 'matched_terminal_cancelled', 'matched_consumed_ack',
  'matched_turn_finished', 'matched_turn_started', 'matched_stimulus', 'not_found',
  'quarantined', 'read_error', 'missing_stimulus_id', 'invalid_stimulus_id',
  'unrecognized_receipt',
] as const

export const QUEUE_STATUSES = [
  'matched_pending', 'retained_terminal_wake', 'withdrawn_at_cancel', 'not_found',
  'matched_terminal_completed', 'matched_terminal_cancelled', 'terminal_projection_pending',
  'transfer_projection_pending', 'evidence_invalid', 'read_error', 'unrecognized_receipt',
] as const

// A wake row's own lifecycle status (`scheduleStatus`), spelled by the
// server's schedule contract. Outside this list the row keeps its raw word
// as `unknown` instead of reading as live work.
export const SCHEDULE_STATUSES = [
  'scheduled', 'due', 'running', 'succeeded', 'failed', 'cancelled', 'expired',
] as const

export type ReactionStatus = typeof REACTION_STATUSES[number]
export type QueueStatus = typeof QUEUE_STATUSES[number]
export type ScheduleStatus = typeof SCHEDULE_STATUSES[number]
// `raw` is null when the evidence object carries no status text.
export interface UnknownStatus { readonly kind: 'unknown'; readonly raw: string | null }

function parseStatus<T extends string>(known: readonly T[], raw: unknown): T | UnknownStatus {
  if (typeof raw !== 'string' || raw === '') return { kind: 'unknown', raw: null }
  const match = known.find(value => value === raw)
  return match ?? { kind: 'unknown', raw }
}

export function parseReactionStatus(raw: unknown): ReactionStatus | UnknownStatus {
  return parseStatus(REACTION_STATUSES, raw)
}

export function parseQueueStatus(raw: unknown): QueueStatus | UnknownStatus {
  return parseStatus(QUEUE_STATUSES, raw)
}

export function parseScheduleStatus(raw: unknown): ScheduleStatus | UnknownStatus {
  return parseStatus(SCHEDULE_STATUSES, raw)
}
