import { afterEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  buildTaskLoopRows,
  fetchPulseTaskLoop,
  mapRelayTaskLoop,
  taskLoopIsEmpty,
  taskLoopNotes,
  taskLoopWindowOf,
  type TaskLoopReading,
} from './pulse-task-loop'

const MINUTE = 60
const HOUR = 60 * MINUTE

const snapshot = {
  __typename: 'TaskLoopSnapshot',
  windowDays: 7,
  generatedAt: '2026-12-06T00:00:00Z',
  windowStart: '2026-11-29T00:00:00Z',
  windowEnd: '2026-12-06T00:00:00Z',
  approved: 6,
  rejected: 4,
  submitToVerdict: { samples: 10, p50Seconds: 5 * MINUTE, p90Seconds: 34 * MINUTE },
  verdictsWithoutSubmission: 0,
  rejectionToNextMove: { samples: 3, p50Seconds: 6 * MINUTE, p90Seconds: 4 * HOUR },
  rejectionToResubmission: null,
  afterRejection: { resubmitted: 1, released: 1, cancelled: 1, completed: 0, unanswered: 1 },
  unreadableRows: 0,
}

const reading: TaskLoopReading = mapRelayTaskLoop(snapshot)

describe('pulse/pulse-task-loop', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
    resetRelayEnvironmentForTest()
  })

  it('maps the page window to the closed TaskLoopWindow enum', () => {
    expect(taskLoopWindowOf('24h')).toBe('DAY')
    expect(taskLoopWindowOf('7d')).toBe('WEEK')
    expect(taskLoopWindowOf('30d')).toBe('MONTH')
  })

  it('maps a TaskLoopSnapshot union payload', () => {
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

  it('reads TaskLoopUnreadable as a failure carrying the server reason', () => {
    expect(() =>
      mapRelayTaskLoop({
        __typename: 'TaskLoopUnreadable',
        windowDays: 7,
        generatedAt: '2026-12-06T00:00:00Z',
        error: 'events/2026-12/05.jsonl: permission denied',
      }),
    ).toThrow('이벤트 기록을 읽지 못했습니다: events/2026-12/05.jsonl: permission denied')
  })

  it('refuses an answer it cannot read instead of filling in zeros', () => {
    expect(() => mapRelayTaskLoop(null)).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, __typename: '%other' })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, rejected: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, approved: -1 })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, approved: 1.5 })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, submitToVerdict: { samples: 1, p50Seconds: 'fast', p90Seconds: 1 } })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, submitToVerdict: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, afterRejection: undefined })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, afterRejection: { ...snapshot.afterRejection, unanswered: undefined } })).toThrow()
    expect(() => mapRelayTaskLoop({ ...snapshot, unreadableRows: undefined })).toThrow()
  })

  it('fetches Query.taskLoop with the JSON enum variable over GET /graphql', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(JSON.stringify({ data: { taskLoop: snapshot } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const res = await fetchPulseTaskLoop('7d', new AbortController().signal)
    expect(res.ok).toBe(true)
    if (res.ok) expect(res.value).toEqual(reading)

    const calledUrl = String(fetchMock.mock.calls[0]?.[0] ?? '')
    const parsed = new URL(calledUrl, 'http://localhost')
    expect(parsed.pathname).toBe('/graphql')
    expect(parsed.searchParams.get('operationName')).toBe('pulseTaskLoopQuery')
    expect(JSON.parse(parsed.searchParams.get('variables') ?? '{}')).toEqual({ window: 'WEEK' })
  })

  it('returns an err Result with task_loop_unreadable when TaskLoopUnreadable is returned', async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      new Response(
        JSON.stringify({
          data: {
            taskLoop: {
              __typename: 'TaskLoopUnreadable',
              windowDays: 7,
              generatedAt: '2026-12-06T00:00:00Z',
              error: 'permission denied',
            },
          },
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    vi.stubGlobal('fetch', fetchMock)

    const res = await fetchPulseTaskLoop('7d', new AbortController().signal)
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.code).toBe('task_loop_unreadable')
      expect(res.error.message).toBe('이벤트 기록을 읽지 못했습니다: permission denied')
    }
  })

  it('builds one row per measure, with the share of rejections among the verdicts', () => {
    expect(buildTaskLoopRows(reading)).toEqual([
      { id: 'verdicts', label: '판정', value: '승인 6 · 반려 4 (반려 40%)' },
      { id: 'submit_to_verdict', label: '제출 → 판정', value: 'p50 5분 · p90 34분 (10건)' },
      { id: 'rejection_to_next_move', label: '반려 → 다음 움직임', value: 'p50 6분 · p90 4시간 (3건)' },
      { id: 'rejection_to_resubmission', label: '반려 → 재제출', value: '—' },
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
