import { describe, expect, it } from 'vitest'
import {
  readRuntimeLaneObservation,
  runtimeCandidateFaultLabel,
} from './keeper-runtime-walk'

function observedWithFault(fault: unknown) {
  return {
    state: 'observed',
    turn: { trace_id: 'trace-1', turn_count: 1, ended_at: '2026-11-30T00:00:00Z' },
    error: null,
    evidence: {
      failures: [
        {
          attempt: 0,
          runtime_id: 'runtime-1',
          dispatch: 'rejected_before_dispatch',
          failure: { cause: {} },
          summary: 'stopped at local admission',
          api_candidate_fault: fault,
        },
      ],
      terminal: {
        kind: 'candidate',
        runtime_id: 'runtime-1',
        attempt: 0,
        failure: { cause: {} },
        summary: 'stopped at local admission',
        held: [],
      },
    },
  }
}

describe('readRuntimeLaneObservation', () => {
  it('reads a local_admission fault observation as observed', () => {
    const observation = readRuntimeLaneObservation(
      observedWithFault({ kind: 'local_admission' }),
    )
    expect(observation?.state).toBe('observed')
    if (observation?.state !== 'observed') return
    const fault = observation.evidence.failures[0]?.api_candidate_fault
    expect(fault?.kind).toBe('local_admission')
    expect(runtimeCandidateFaultLabel(fault ?? null)).toBe('요청 허용 제한')
  })

  it('still reads the fault kinds the schema already had', () => {
    for (const kind of ['unattributed', 'unknown_after_dispatch', 'not_sent']) {
      const observation = readRuntimeLaneObservation(observedWithFault({ kind }))
      expect(observation?.state).toBe('observed')
    }
  })
})
