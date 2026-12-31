import type { KeeperToolCallOutcome } from '../__generated__/KeeperToolCallsRead_call.graphql'

/** How one recorded tool call ended, as the server judged it. The words are
 *  those of Tool_result.recorded_call_outcome_to_string. */
export type RecordedToolOutcome = 'succeeded' | 'failed' | 'deferred' | 'unsettled' | 'malformed'

/** A row without a readable outcome counts as malformed, never as success. */
export function readRecordedToolOutcome(raw: unknown): RecordedToolOutcome {
  switch (raw) {
    case 'succeeded':
    case 'failed':
    case 'deferred':
    case 'unsettled':
      return raw
    default:
      return 'malformed'
  }
}

/** The same outcome as GraphQL names it. A name this build does not know is not a success. */
export function recordedToolOutcomeOf(outcome: KeeperToolCallOutcome): RecordedToolOutcome {
  switch (outcome) {
    case 'SUCCEEDED': return 'succeeded'
    case 'FAILED': return 'failed'
    case 'DEFERRED': return 'deferred'
    case 'UNSETTLED': return 'unsettled'
    default: return 'malformed'
  }
}

/** The tone of a recorded tool call's outcome. */
export function recordedToolOutcomeTone(
  outcome: RecordedToolOutcome,
  hydratedError = false,
): 'ok' | 'warn' | 'bad' {
  if (hydratedError) return 'bad'
  if (outcome === 'failed' || outcome === 'malformed') return 'bad'
  if (outcome === 'deferred' || outcome === 'unsettled') return 'warn'
  return 'ok'
}
