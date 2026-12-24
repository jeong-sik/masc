// Decisions the Runtime tabs make about one decoded lane run. Pure functions
// over the decoder's output (api/dashboard-exact-lane-runs.ts).

import type {
  ExactLaneIntendedStatus,
  ExactLanePersistenceState,
  LaneRunSummary,
} from '../../api/dashboard-exact-lane-runs'
import type { BilingualCopy } from '../../lib/copy'

/** An exact run whose producer finished but whose completion record did not
 *  reach the registry (lib/exact_lane_run_registry.ml pending completion).
 *  `intendedStatus` is how the run actually ended; `persistenceError` is why
 *  the record was not written. */
export interface LaneRunCompletionGap {
  readonly persistenceState: ExactLanePersistenceState
  readonly persistenceError: string
  readonly intendedStatus: ExactLaneIntendedStatus
  /** Present only when the run ended as failed. */
  readonly intendedCode: string | null
  readonly intendedDetail: string | null
}

export function laneRunCompletionGap(run: LaneRunSummary): LaneRunCompletionGap | null {
  if (run.runKind !== 'exact_output') return null
  const { persistenceState, persistenceError, intendedStatus } = run
  if (persistenceState === undefined || persistenceError === undefined || intendedStatus === undefined) return null
  return {
    persistenceState,
    persistenceError,
    intendedStatus,
    intendedCode: run.intendedCode ?? null,
    intendedDetail: run.intendedDetail ?? null,
  }
}

export function persistenceStateWords(state: ExactLanePersistenceState): BilingualCopy {
  switch (state) {
    case 'not_persisted': return { ko: '완료 기록을 저장하지 못함', en: 'The result was not saved' }
    case 'durability_unknown': return { ko: '완료 기록이 저장됐는지 모름', en: 'Unknown if the result was saved' }
  }
}
