import { describe, expect, it } from 'vitest'
import {
  buildTaskLoopRows,
  decodeTaskLoop,
  taskLoopIsEmpty,
  taskLoopNotes,
  taskLoopPath,
  type TaskLoopReading,
} from './pulse-task-loop'

const MINUTE = 60
const HOUR = 60 * MINUTE

const wire = {
  status: 'ok',
  window_days: 7,
  generated_at: '2026-12-06T00:00:00Z',
  unreadable_rows: 0,
  loop: {
    window_start: '2026-11-29T00:00:00Z',
    window_end: '2026-12-06T00:00:00Z',
    approved: 6,
    rejected: 4,
    submit_to_verdict: { samples: 10, p50_s: 5 * MINUTE, p90_s: 34 * MINUTE },
    verdicts_without_submission: 0,
    rejection_to_next_move: { samples: 3, p50_s: 6 * MINUTE, p90_s: 4 * HOUR },
    rejection_to_resubmission: null,
    after_rejection: { resubmitted: 1, released: 1, cancelled: 1, completed: 0, unanswered: 1 },
  },
}

const reading: TaskLoopReading = decodeTaskLoop(wire)

describe('pulse/pulse-task-loop', () => {
  it('asks for the page window in whole days', () => {
    expect(taskLoopPath('24h')).toBe('/api/v1/dashboard/task-loop?days=1')
    expect(taskLoopPath('7d')).toBe('/api/v1/dashboard/task-loop?days=7')
    expect(taskLoopPath('30d')).toBe('/api/v1/dashboard/task-loop?days=30')
  })

  it('decodes the server answer', () => {
    expect(reading).toEqual({
      windowDays: 7,
      approved: 6,
      rejected: 4,
      submitToVerdict: { samples: 10, p50S: 5 * MINUTE, p90S: 34 * MINUTE },
      verdictsWithoutSubmission: 0,
      rejectionToNextMove: { samples: 3, p50S: 6 * MINUTE, p90S: 4 * HOUR },
      rejectionToResubmission: null,
      afterRejection: { resubmitted: 1, released: 1, cancelled: 1, completed: 0, unanswered: 1 },
      unreadableRows: 0,
    })
  })

  it('reads an unread event log as a failure that carries the server reason', () => {
    expect(() => decodeTaskLoop({ status: 'unreadable', window_days: 7, error: 'events/2026-12/05.jsonl: permission denied' }))
      .toThrow('이벤트 기록을 읽지 못했습니다: events/2026-12/05.jsonl: permission denied')
  })

  it('refuses an answer it cannot read instead of filling in zeros', () => {
    expect(() => decodeTaskLoop(null)).toThrow()
    expect(() => decodeTaskLoop({ ...wire, status: 'partial' })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: undefined })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, rejected: undefined } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, approved: -1 } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, approved: 1.5 } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, submit_to_verdict: { samples: 1, p50_s: 'fast', p90_s: 1 } } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, submit_to_verdict: undefined } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, loop: { ...wire.loop, after_rejection: { ...wire.loop.after_rejection, unanswered: undefined } } })).toThrow()
    expect(() => decodeTaskLoop({ ...wire, unreadable_rows: undefined })).toThrow()
  })

  it('builds one row per measure, with the share of rejections among the verdicts', () => {
    expect(buildTaskLoopRows(reading)).toEqual([
      { id: 'verdicts', label: '판정', value: '승인 6 · 반려 4 (반려 40%)' },
      { id: 'submit_to_verdict', label: '제출 → 판정', value: '중앙값 5분 · 90% 가 34분 안 (10건)' },
      { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: '중앙값 6분 · 90% 가 4시간 안 (3건)' },
      { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: '잰 것 없음' },
      { id: 'after_rejection', label: '반려 뒤', value: '재제출 1 · 놓음 1 · 취소 1 · 완료 0 · 답 없음 1' },
    ])
  })

  it('names no share when the window holds no verdict, and says the window is empty', () => {
    const quiet: TaskLoopReading = { ...reading, approved: 0, rejected: 0, submitToVerdict: null }
    expect(buildTaskLoopRows(quiet)[0]).toEqual({ id: 'verdicts', label: '판정', value: '승인 0 · 반려 0' })
    expect(taskLoopIsEmpty(quiet)).toBe(true)
    expect(taskLoopIsEmpty(reading)).toBe(false)
    expect(taskLoopIsEmpty({ ...quiet, rejected: 1 })).toBe(false)
  })

  it('says what the rows leave out', () => {
    const answered: TaskLoopReading = { ...reading, afterRejection: { ...reading.afterRejection, unanswered: 0 } }
    expect(taskLoopNotes(answered)).toEqual([])
    // The waits leave out a rejection nobody has answered: it has no wait yet.
    expect(taskLoopNotes(reading)).toEqual(['아직 답 없는 반려 1건은 위 시간에 들어 있지 않습니다.'])
    expect(taskLoopNotes({ ...answered, verdictsWithoutSubmission: 2, unreadableRows: 3 })).toEqual([
      '판정 2건은 제출 기록이 이 기간보다 앞이라 시간을 재지 못했습니다.',
      '이벤트 3줄을 읽지 못해 빠졌습니다.',
    ])
  })
})
