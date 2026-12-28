/** Choose the evidence once. The schedule and its notification can show it in either language. */
import type { BilingualCopy } from '../../lib/copy'
import type { ScheduleRun } from './schedule-observation'
import type { QueueStatus, ScheduleStatus, UnknownStatus } from './schedule-status'

type Tone = 'idle' | 'info' | 'ok' | 'warn' | 'err'
export type ScheduleReading = readonly [text: BilingualCopy, tone: Tone]

export function scheduleReading(status: ScheduleStatus | UnknownStatus | null): ScheduleReading {
  switch (status) {
    case 'scheduled': return [{ ko: '예정', en: 'Scheduled' }, 'idle']
    case 'due': return [{ ko: '예정 시각 도달', en: 'Due' }, 'warn']
    case 'running': return [{ ko: '전달 시도 중', en: 'Delivering' }, 'info']
    case 'succeeded': return [{ ko: '전달 성공', en: 'Delivered' }, 'ok']
    case 'failed': return [{ ko: '전달 실패', en: 'Delivery failed' }, 'err']
    case 'cancelled': return [{ ko: '취소', en: 'Cancelled' }, 'idle']
    case 'expired': return [{ ko: '만료', en: 'Expired' }, 'idle']
    default: return [{ ko: '상태 미확인', en: 'Status unknown' }, 'idle']
  }
}

export function dispatchReading(run: ScheduleRun): ScheduleReading {
  switch (run.settlement) {
    case 'cancelled_schedule': return [{ ko: '회차 취소', en: 'Run cancelled' }, 'idle']
    case 'orphaned_attempt': return [{ ko: '회차 정리', en: 'Orphaned run cleared' }, 'idle']
    case 'process_interrupted': return [{ ko: '전달 중단', en: 'Delivery interrupted' }, 'err']
    default: return scheduleReading(run.status)
  }
}

export function turnReading(outcome: string | null): BilingualCopy {
  switch (outcome) {
    case 'completed': return { ko: '턴 완료', en: 'Turn complete' }
    case 'checkpointed': return { ko: '체크포인트 저장', en: 'Checkpoint saved' }
    case 'input_required': return { ko: '입력 대기', en: 'Waiting for input' }
    case 'cancelled': return { ko: '턴 취소', en: 'Turn cancelled' }
    case 'skipped': return { ko: '턴 건너뜀', en: 'Turn skipped' }
    case 'failed': return { ko: '턴 실패', en: 'Turn failed' }
    case 'rested': return { ko: '모델 휴식', en: 'Model resting' }
    default: return { ko: '턴 종료', en: 'Turn ended' }
  }
}

const PROCESSED: BilingualCopy = { ko: '대기열 처리 확인', en: 'Queue item processed' }
const CANCELLED: BilingualCopy = { ko: '대기열에서 취소', en: 'Cancelled in the queue' }
const UNREADABLE_RECEIPT: BilingualCopy = { ko: '전달 영수증 해석 실패', en: 'Could not interpret the delivery receipt' }

// What one evidence axis says about a wake. A result is an outcome the axis
// observed. A problem means the axis could not tell, and silent means it has
// nothing to add. Results from either axis show before problems.
type AxisReading =
  | { readonly kind: 'result'; readonly label: ScheduleReading }
  | { readonly kind: 'problem'; readonly label: ScheduleReading }
  | { readonly kind: 'silent' }

const SILENT_AXIS: AxisReading = { kind: 'silent' }

function axisResult(label: ScheduleReading): AxisReading {
  return { kind: 'result', label }
}

function axisProblem(text: BilingualCopy): AxisReading {
  return { kind: 'problem', label: [text, 'warn'] }
}

function reactionAxis(reaction: NonNullable<ScheduleRun['reaction']>): AxisReading {
  const status = reaction.status
  if (typeof status !== 'string') return axisProblem({
    ko: `알 수 없는 반응 상태 · ${status.raw ?? '값 없음'}`,
    en: `Unknown reaction status · ${status.raw ?? 'missing value'}`,
  })
  switch (status) {
    case 'matched_consumed_ack': {
      const outcome = reaction.outcome
      if (outcome === null) return axisResult([PROCESSED, 'info'])
      return axisResult([turnReading(outcome), outcome === 'failed' ? 'err' : outcome === 'completed' ? 'ok' : 'info'])
    }
    case 'matched_terminal_cancelled': return axisResult([CANCELLED, 'idle'])
    case 'matched_turn_finished':
      return axisResult([turnReading(reaction.outcome), reaction.outcome === 'failed' ? 'err' : 'info'])
    case 'matched_turn_started': return axisResult([{ ko: '턴 시작 관측', en: 'Turn started' }, 'info'])
    case 'conflicting_terminal_evidence': return axisResult([{ ko: '종료 기록 충돌', en: 'Conflicting completion records' }, 'warn'])
    case 'quarantined': return axisProblem({ ko: '반응 기록 해석 실패', en: 'Could not interpret the reaction record' })
    case 'read_error': return axisProblem({ ko: '반응 기록 조회 실패', en: 'Could not read the reaction record' })
    case 'missing_stimulus_id': return axisProblem({ ko: '반응 추적 불가 · ID 없음', en: 'Cannot track the reaction · missing ID' })
    case 'invalid_stimulus_id': return axisProblem({ ko: '반응 추적 불가 · ID 오류', en: 'Cannot track the reaction · invalid ID' })
    case 'unrecognized_receipt': return axisProblem(UNREADABLE_RECEIPT)
    case 'matched_stimulus':
    case 'not_found': return SILENT_AXIS
    default: {
      const _exhaustive: never = status
      return _exhaustive
    }
  }
}

function queueAxis(queueStatus: QueueStatus | UnknownStatus): AxisReading {
  if (typeof queueStatus !== 'string') return axisProblem({
    ko: `알 수 없는 대기열 상태 · ${queueStatus.raw ?? '값 없음'}`,
    en: `Unknown queue status · ${queueStatus.raw ?? 'missing value'}`,
  })
  switch (queueStatus) {
    case 'matched_pending': return axisResult([{ ko: 'Keeper 대기열 대기', en: 'Waiting in the Keeper queue' }, 'warn'])
    case 'matched_terminal_completed': return axisResult([PROCESSED, 'ok'])
    case 'matched_terminal_cancelled':
    case 'withdrawn_at_cancel':
    case 'retained_terminal_wake': return axisResult([CANCELLED, 'idle'])
    case 'terminal_projection_pending': return axisResult([{ ko: '대기열 종료 기록 반영 중', en: 'Updating the queue completion record' }, 'info'])
    case 'transfer_projection_pending': return axisResult([{ ko: '다른 Keeper로 옮기는 중', en: 'Transferring to another Keeper' }, 'info'])
    case 'evidence_invalid': return axisProblem({ ko: '대기열 기록 불일치', en: 'Queue records disagree' })
    case 'read_error': return axisProblem({ ko: '대기열 조회 실패', en: 'Could not read the queue' })
    case 'unrecognized_receipt': return axisProblem(UNREADABLE_RECEIPT)
    case 'not_found': return SILENT_AXIS
    default: {
      const _exhaustive: never = queueStatus
      return _exhaustive
    }
  }
}

export function runReading(run: ScheduleRun | null, queueStatus?: QueueStatus | UnknownStatus | null): ScheduleReading {
  if (run === null) return [{ ko: '회차 기록 없음', en: 'No run recorded' }, 'idle']
  if (run.status === 'failed' || run.status === 'running') return dispatchReading(run)
  const reaction = run.reaction === null ? SILENT_AXIS : reactionAxis(run.reaction)
  const queue = queueStatus == null ? SILENT_AXIS : queueAxis(queueStatus)
  if (reaction.kind === 'result') return reaction.label
  if (queue.kind === 'result') return queue.label
  if (reaction.kind === 'problem') return reaction.label
  if (queue.kind === 'problem') return queue.label
  if (run.receipt === 'masc.lane_act.handed_over') return [{ ko: '레인 인계', en: 'Handed over to the lane' }, 'info']
  if (run.receipt === 'masc.keeper_receipt.delivered') return [{ ko: '예약 영수증 전달', en: 'Schedule receipt delivered' }, 'info']
  if (run.receipt === 'masc.patchbay.tick_emitted') return [{ ko: 'Patchbay 예약 신호 전달', en: 'Patchbay schedule tick delivered' }, 'info']
  if (run.status === 'succeeded') return [{ ko: '전달 성공 · 턴 확인 전', en: 'Delivered · turn unconfirmed' }, 'info']
  return [{ ko: '회차 상태 미확인', en: 'Run status unknown' }, 'idle']
}
