import { describe, expect, it } from 'vitest'
import { decodeGoalProof, decodeGoalProofCriterion } from './goal-proof'
import { countMeasure } from './fixtures/goal-criterion'

const criterion = (procedure: string) => ({ revision: 'criterion-a', title: 'Three services', measure: countMeasure, procedure })

describe('Goal proof criterion reader', () => {
  // The server keeps a procedure that OCaml String.trim leaves non-empty.
  it.each(['\u00a0', '\u3000', '\u000b'])('reads a procedure of %j, which the server stores', procedure => {
    expect(decodeGoalProofCriterion(criterion(procedure))?.procedure).toBe(procedure)
  })

  it.each([' ', '\t\n\r\f'])('refuses a procedure of %j, which the server calls blank', procedure => {
    expect(decodeGoalProofCriterion(criterion(procedure))).toBeNull()
  })

  it('refuses a fifth field', () => {
    expect(decodeGoalProofCriterion({ ...criterion('Count them.'), metric: 'services' })).toBeNull()
  })
})

describe('operator confirmation timing', () => {
  const recordedAt = '2026-12-01T12:00:00Z'
  const verdict = { criterion: criterion('Count them.'), outcome: 'proven', reason: null,
    request_id: 'request-1', verification_run_id: 'run-1', recorded_at: recordedAt,
    authority: { kind: 'system_llm_agent', actor: 'verifier' }, evidence: 'Observed three services' }
  const awaiting = { state: 'proof_proven', verdict }
  const confirmed = { state: 'human_confirmed', verdict, confirmed_at: recordedAt, operator_id: 'operator' }
  const pendingTiming = { stage: 'awaiting_operator', waiting_since: recordedAt, creation_to_proof_seconds: 0 }
  const confirmedTiming = { stage: 'confirmed', creation_to_proof_seconds: null, proof_to_confirmation_seconds: 0 }
  function read(completion: unknown, confirmation_timing: unknown) {
    return decodeGoalProof({ goal_id: 'goal-1', updated_at: recordedAt, completion, confirmation_timing }, 'goal-1')
  }

  it('preserves measured zero and independently unknown durations', () => {
    expect(read(awaiting, pendingTiming)).toMatchObject({ timing: {
      stage: 'awaiting_operator', waitingSince: recordedAt, creationToProofSeconds: 0 } })
    expect(read(confirmed, confirmedTiming)).toMatchObject({ timing: {
      stage: 'confirmed', creationToProofSeconds: null, proofToConfirmationSeconds: 0 } })
  })

  it('keeps the proof when timing is missing or inconsistent with its stage', () => {
    for (const timing of [undefined, confirmedTiming, { ...pendingTiming, waiting_since: 'another instant' },
      { ...pendingTiming, creation_to_proof_seconds: -1 }]) {
      const proof = read(awaiting, timing)
      expect(proof).toMatchObject({ state: 'current', completion: { state: 'proven' } })
      expect(proof).not.toHaveProperty('timing')
    }
    expect(read({ state: 'stale_criterion', historical_completion: confirmed }, confirmedTiming)).not.toHaveProperty('timing')
  })
})
