/**
 * Quotas · 지금: the Exact lane runs open now, one row each (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D13). A run is
 * open from its registration until it finishes, which is not the same as
 * calling a model now. The runtime is written only when the run ends, so the
 * rows carry none.
 */

import type { ExactLaneRunSummary, LaneRunSummary, LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'

export interface RunningLaneRunRow {
  /** Unique across the three registries, which name their runs apart. */
  readonly key: string
  readonly runId: string
  /** The lane id; a verification run is named by its kind. */
  readonly lane: string
  /** Who asked, where the run records it, or what a verification run is
   *  about. Null where the run records neither. */
  readonly requester: string | null
  /** Unix seconds. */
  readonly startedAt: number
}

export interface RunningLaneRunsView {
  /** Every open run the server counted, the page or not. */
  readonly total: number
  /** Open runs the page left out. The server pages newest first, so they are
   *  the oldest. */
  readonly older: number
  /** Oldest first: a new run joins at the bottom. */
  readonly rows: readonly RunningLaneRunRow[]
}

/** Said under the block, at zero too: open runs these make are not counted,
 *  so zero may be wrong exactly when it shows. */
export const LANE_RUNS_UNCOUNTED_NOTE = '세지 않는 것: Librarian Memory, 큐레이터, Candle 밖의 Add-on Exact 출력'
export const LANE_RUNS_RUNTIME_NOTE = '런타임은 run 이 끝나면 적힙니다'
/** The requester cell of a run that names no requester. */
export const NO_REQUESTER = '—'

function exactRequester(run: ExactLaneRunSummary): string | null {
  switch (run.lane) {
    // These register a run under the Keeper that asked.
    case 'librarian_exact':
    case 'hitl_auto_judge':
    case 'board_attention_exact':
      return run.actor
    // The curator keeps no run record (Lane_run_identity), so the list holds
    // none of its runs; a row would carry the actor as it came.
    case 'workspace_curator_exact':
      return run.actor
    // Its actor is the installation's path, which names no requester.
    case 'candle_appraiser':
      return null
  }
}

function runningRow(run: LaneRunSummary): RunningLaneRunRow {
  switch (run.runKind) {
    case 'exact_output':
      return { key: `${run.runKind}:${run.runId}`, runId: run.runId, lane: run.lane, requester: exactRequester(run), startedAt: run.startedAt }
    // A verification run's actor is the verifier's authority. The task or
    // Goal it reviews is what the row can name.
    case 'task_verification':
      return { key: `${run.runKind}:${run.runId}`, runId: run.runId, lane: 'Task 검증', requester: `task ${run.subjectId}`, startedAt: run.startedAt }
    case 'goal_verification':
      return { key: `${run.runKind}:${run.runId}`, runId: run.runId, lane: 'Goal 검증', requester: `goal ${run.subjectId}`, startedAt: run.startedAt }
  }
}

export function runningLaneRunsView(page: LaneRunsResponse): RunningLaneRunsView {
  const rows = page.runs
    .map(runningRow)
    .sort((a, b) => a.startedAt - b.startedAt || a.runId.localeCompare(b.runId))
  return {
    total: page.total,
    older: page.hasMore ? Math.max(0, page.total - page.count) : 0,
    rows,
  }
}
