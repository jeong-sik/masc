import { describe, expect, it } from 'vitest'
import {
  readRuntimeLaneObservation,
  runtimeCandidateFaultLabel,
} from './keeper-runtime-walk'

function observedWithFault(fault: unknown, leftWaiting: readonly unknown[] = []) {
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
        left_waiting: leftWaiting,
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

  it('reads the candidates a walk ended without calling, with their stated times', () => {
    const observation = readRuntimeLaneObservation(observedWithFault({ kind: 'local_admission' }, [
      { runtime_id: 'runtime-3', stated_until: 1_765_000_120 },
      { runtime_id: 'runtime-4', stated_until: 1_765_259_200.5 },
    ]))
    expect(observation?.state).toBe('observed')
    if (observation?.state !== 'observed') return
    const terminal = observation.evidence.terminal
    expect(terminal.kind).toBe('candidate')
    if (terminal.kind !== 'candidate') return
    expect(terminal.left_waiting).toEqual([
      { runtime_id: 'runtime-3', stated_until: 1_765_000_120 },
      { runtime_id: 'runtime-4', stated_until: 1_765_259_200.5 },
    ])
  })

  it('does not read a candidate terminal without its left_waiting list', () => {
    const raw = observedWithFault({ kind: 'local_admission' })
    const terminal = Object.fromEntries(
      Object.entries(raw.evidence.terminal).filter(([key]) => key !== 'left_waiting'),
    )
    expect(readRuntimeLaneObservation({ ...raw, evidence: { ...raw.evidence, terminal } })?.state)
      .toBe('unreadable')
  })

  it('still reads the fault kinds the schema already had', () => {
    for (const kind of ['unattributed', 'unknown_after_dispatch', 'not_sent']) {
      const observation = readRuntimeLaneObservation(observedWithFault({ kind }))
      expect(observation?.state).toBe('observed')
    }
  })
})
