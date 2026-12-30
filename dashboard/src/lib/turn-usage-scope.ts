import type { TurnInputProvenance, TurnRecordEntry } from '../api/dashboard-turn-records'

export type ReportedInputScope = 'per_request' | 'turn_total'

/** One request needs its own measurement. A client turn carries an explicit
 * total, with no request provenance on new rows. Older writers tagged those
 * totals as measured requests. The scope remains a turn in either format. */
export function reportedInputScope(
  scope: TurnRecordEntry['usage_scope'],
  source: TurnInputProvenance | undefined,
): ReportedInputScope | null {
  switch (scope) {
    case 'per_request': return source === 'measured_request' ? scope : null
    case 'turn_total': return source === undefined || source === 'measured_request' ? scope : null
    case 'conversation_cumulative':
    case 'unavailable': return null
  }
}
