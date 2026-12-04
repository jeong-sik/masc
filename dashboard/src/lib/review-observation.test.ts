import { describe, expect, it } from 'vitest'
import {
  decodeReviewObservation,
  reviewObservationDetail,
  reviewObservationLabel,
  type ReviewObservation,
  type ReviewStopCause,
} from './review-observation'

const STOP_CAUSES: readonly ReviewStopCause[] = [
  'unavailable',
  'not_reviewed',
  'commit_failed',
  'execution_repair_required',
  'failed',
  'cancelled',
]

describe('lib/review-observation', () => {
  it('reads a row with no observation as absent', () => {
    expect(decodeReviewObservation(undefined)).toEqual({ kind: 'absent' })
    expect(decodeReviewObservation('running')).toEqual({ kind: 'absent' })
    expect(decodeReviewObservation({ detail: 'x' })).toEqual({ kind: 'absent' })
    expect(decodeReviewObservation({ state: '  ' })).toEqual({ kind: 'absent' })
  })

  it('reads each state the server names, with what the server wrote on it', () => {
    for (const state of ['unobserved', 'running', 'execution_pending', 'approved', 'rejected', 'superseded'] as const) {
      expect(decodeReviewObservation({ state, detail: ' why ', actor: 'a' })).toEqual({ kind: state, detail: 'why' })
      expect(decodeReviewObservation({ state, detail: '', actor: '' })).toEqual({ kind: state, detail: null })
    }
  })

  it('reads every way a review stops before a decision is committed, with its detail', () => {
    for (const cause of STOP_CAUSES) {
      expect(decodeReviewObservation({ state: cause, detail: ' why ' })).toEqual({ kind: 'stopped', cause, detail: 'why' })
      expect(decodeReviewObservation({ state: cause, detail: '' })).toEqual({ kind: 'stopped', cause, detail: null })
    }
  })

  it('does not read a reviewer run still on its way as a stopped review', () => {
    expect(decodeReviewObservation({ state: 'execution_pending', detail: 'run 7 has not returned' }))
      .toEqual({ kind: 'execution_pending', detail: 'run 7 has not returned' })
    expect(reviewObservationLabel({ kind: 'execution_pending', detail: null })).toBe('검토 실행 결과 대기')
  })

  it('keeps a state this build does not know as sent', () => {
    expect(decodeReviewObservation({ state: 'escalated', detail: 'to a person' }))
      .toEqual({ kind: 'unrecognized', state: 'escalated', detail: 'to a person' })
    expect(reviewObservationLabel({ kind: 'unrecognized', state: 'escalated', detail: null })).toBe('escalated')
  })

  it('says nothing for an absent observation and names the others', () => {
    expect(reviewObservationLabel({ kind: 'absent' })).toBeNull()
    expect(reviewObservationLabel({ kind: 'running', detail: null })).toBe('검토 중')
    expect(reviewObservationLabel({ kind: 'unobserved', detail: null })).toBe('검토 기록 없음')
    expect(reviewObservationLabel({ kind: 'approved', detail: 'meets the contract' })).toBe('승인됨')
    expect(reviewObservationLabel({ kind: 'rejected', detail: 'no regression test' })).toBe('반려됨')
    expect(reviewObservationLabel({ kind: 'superseded', detail: null })).toBe('다른 판정이 먼저 닫음')
  })

  it('names each stop by what happened, with one label per cause', () => {
    const labels = STOP_CAUSES.map((cause) => reviewObservationLabel({ kind: 'stopped', cause, detail: null }))
    expect(labels).toEqual([
      '검토할 수 없었음',
      '판정을 받지 못함',
      '판정을 저장하지 못함',
      '검토 실행 기록 복구 필요',
      '검토 중 오류',
      '검토가 취소됨',
    ])
  })

  it('gives the server detail of every observed state and none for an absent one', () => {
    const observed: readonly ReviewObservation[] = [
      { kind: 'unobserved', detail: 'why' },
      { kind: 'running', detail: 'why' },
      { kind: 'execution_pending', detail: 'why' },
      { kind: 'approved', detail: 'why' },
      { kind: 'rejected', detail: 'why' },
      { kind: 'superseded', detail: 'why' },
      { kind: 'stopped', cause: 'failed', detail: 'why' },
      { kind: 'unrecognized', state: 'escalated', detail: 'why' },
    ]
    for (const observation of observed) expect(reviewObservationDetail(observation)).toBe('why')
    expect(reviewObservationDetail({ kind: 'rejected', detail: null })).toBeNull()
    expect(reviewObservationDetail({ kind: 'absent' })).toBeNull()
  })
})
