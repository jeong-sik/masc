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
