import { describe, expect, it } from 'vitest'
import {
  reviewObservationDetail,
  reviewObservationLabel,
  type ReviewObservation,
} from './review-observation'

describe('lib/review-observation', () => {
  it('labels execution_pending and unrecognized observations without folding them', () => {
    expect(reviewObservationLabel({ kind: 'execution_pending', detail: null })).toBe('검토 실행 결과 대기')
    expect(reviewObservationLabel({ kind: 'unrecognized', state: 'escalated', detail: null })).toBe('escalated')
  })

  it('says nothing for an absent observation and names the others', () => {
    expect(reviewObservationLabel({ kind: 'absent' })).toBeNull()
    expect(reviewObservationLabel({ kind: 'running', detail: null })).toBe('검토 중')
    expect(reviewObservationLabel({ kind: 'unobserved', detail: null })).toBe('검토 기록 없음')
    expect(reviewObservationLabel({ kind: 'approved', detail: 'meets the contract' })).toBe('승인됨')
    expect(reviewObservationLabel({ kind: 'rejected', detail: 'no regression test' })).toBe('반려됨')
    expect(reviewObservationLabel({ kind: 'superseded', detail: null })).toBe('판정 전에 바뀜')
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
