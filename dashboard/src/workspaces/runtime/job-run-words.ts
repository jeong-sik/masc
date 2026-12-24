/**
 * What one run of an internal job is called, how it went and who it was for.
 * The terminal screen says the same.
 */

import type {
  ExactLaneRunStatus,
  GoalVerificationRunStatus,
  LaneRunKind,
  LaneRunSummary,
} from '../../api/dashboard-exact-lane-runs'
import type { VerificationRunStatusLabel } from '../../api/dashboard-verification-runs'
import type { BilingualCopy } from '../../lib/copy'
import { jobWords } from '../models/words'

/** `stopped` asks nothing of anybody: the run was cancelled, put off or replaced. */
export type JobRunTone = 'good' | 'working' | 'stopped' | 'warn' | 'bad'

interface JobRunOutcome {
  readonly words: BilingualCopy
  readonly tone: JobRunTone
}

const outcome = (tone: JobRunTone, ko: string, en: string): JobRunOutcome => ({ tone, words: { ko, en } })

const JOB_OUTCOMES: Readonly<Record<ExactLaneRunStatus, JobRunOutcome>> = {
  running: outcome('working', '하는 중', 'Running'),
  succeeded: outcome('good', '끝남', 'Done'),
  cancelled: outcome('stopped', '취소됨', 'Cancelled'),
  failed: outcome('bad', '실패', 'Failed'),
  completion_persistence_failed: outcome('bad', '결과를 저장하지 못함', 'Result not saved'),
  completion_durability_unknown: outcome('warn', '저장됐는지 모름', 'Unknown if saved'),
}

const TASK_OUTCOMES: Readonly<Record<VerificationRunStatusLabel, JobRunOutcome>> = {
  running: outcome('working', '하는 중', 'Running'),
  execution_pending: outcome('working', '시작을 기다림', 'Waiting to start'),
  approved: outcome('good', '승인', 'Approved'),
  rejected: outcome('warn', '반려', 'Rejected'),
  infrastructure_unavailable: outcome('warn', '검증할 수 없었음', 'Could not check'),
  execution_repair_required: outcome('warn', '사람이 고쳐야 함', 'Needs a person'),
  not_reviewed: outcome('stopped', '검증하지 않음', 'Not checked'),
  review_cancelled: outcome('stopped', '취소됨', 'Cancelled'),
  superseded_by: outcome('stopped', '새 검증으로 바뀜', 'Replaced by a newer one'),
  commit_failed: outcome('bad', '결과를 저장하지 못함', 'Result not saved'),
  raised: outcome('bad', '오류로 멈춤', 'Stopped by an error'),
}

const GOAL_OUTCOMES: Readonly<Record<GoalVerificationRunStatus, JobRunOutcome>> = {
  running: outcome('working', '하는 중', 'Running'),
  reviewed: outcome('good', '검증 끝남', 'Checked'),
  committed: outcome('good', '반영됨', 'Applied'),
  deferred: outcome('stopped', '미룸', 'Put off'),
  superseded: outcome('stopped', '새 검증으로 바뀜', 'Replaced by a newer one'),
  review_cancelled: outcome('stopped', '취소됨', 'Cancelled'),
  raised: outcome('bad', '오류로 멈춤', 'Stopped by an error'),
}

export const RUN_KIND_WORDS: Readonly<Record<LaneRunKind, BilingualCopy>> = {
  exact_output: { ko: '내부 작업', en: 'Internal jobs' },
  task_verification: { ko: '일 검증', en: 'Checking work' },
  goal_verification: { ko: '목표 검증', en: 'Checking a goal' },
}

/** An internal job goes by its own name, and a check by its kind. */
export function jobRunName(run: LaneRunSummary): BilingualCopy {
  return run.runKind === 'exact_output' ? jobWords(run.lane).name : RUN_KIND_WORDS[run.runKind]
}

export function jobOutcome(status: ExactLaneRunStatus): JobRunOutcome {
  return JOB_OUTCOMES[status]
}

export function jobRunOutcome(run: LaneRunSummary): JobRunOutcome {
  switch (run.runKind) {
    case 'exact_output':
      return jobOutcome(run.status)
    case 'task_verification':
      return TASK_OUTCOMES[run.status]
    case 'goal_verification':
      return GOAL_OUTCOMES[run.status]
  }
}

/** Why it failed, or else what it was about. */
export function jobRunNote(run: LaneRunSummary): string | null {
  if (run.runKind === 'exact_output' && run.status === 'failed') {
    return [run.code, run.detail].filter(Boolean).join(' · ') || null
  }
  return run.subjectId
}

/** The Keeper a run was for, or `null` when the run names none. */
export function jobRunKeeper(run: LaneRunSummary): string | null {
  // The actor of a review is what gives the verifier its authority, not a Keeper that asked.
  if (run.runKind !== 'exact_output') return null
  switch (run.lane) {
    case 'librarian_exact':
    case 'hitl_auto_judge':
    case 'board_attention_exact':
    // The curator keeps no run record (Lane_run_identity), so the list holds none of its runs.
    case 'workspace_curator_exact':
      return run.actor
    // Its actor is the path of the installation.
    case 'candle_appraiser':
    // This build does not know what the actor of any other job is.
    default:
      return null
  }
}
