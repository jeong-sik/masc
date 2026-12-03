import { isRecord } from '../components/common/normalize'
import { isCanonicalGoalId } from '../lib/goal-identity'
import { decodeGoalMeasure, isServerBlank } from './goal-measure'
import type { GoalConfirmationTiming, GoalProof, GoalProofCompletion, GoalProofCriterion } from '../types/core'

function nonblank(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0
}

function serverNonblank(value: unknown): value is string {
  return typeof value === 'string' && !isServerBlank(value)
}

// Goal_document.criterion_of_yojson: exactly these four fields, a measure of
// one of the three shapes, and a revision and procedure that are not blank
// by OCaml String.trim.
export function decodeGoalProofCriterion(raw: unknown): GoalProofCriterion | null {
  if (!isRecord(raw) || Object.keys(raw).length !== 4) return null
  const measure = decodeGoalMeasure(raw.measure)
  if (!serverNonblank(raw.revision) || typeof raw.title !== 'string' || measure === null
    || !serverNonblank(raw.procedure)) return null
  return { revision: raw.revision, title: raw.title, measure, procedure: raw.procedure }
}

function completion(raw: unknown): GoalProofCompletion | null {
  if (!isRecord(raw)) return null
  switch (raw.state) {
    case 'idle': return { state: 'idle' }
    case 'proof_pending': {
      const bound = decodeGoalProofCriterion(raw.criterion)
      return bound && nonblank(raw.request_id) && nonblank(raw.requested_at)
        ? { state: 'pending', criterion: bound, requestId: raw.request_id, requestedAt: raw.requested_at }
        : null
    }
    case 'human_confirmed':
    case 'proof_proven':
    case 'proof_refuted': {
      const verdict = raw.verdict
      if (!isRecord(verdict)) return null
      const bound = decodeGoalProofCriterion(verdict.criterion)
      const authority = verdict.authority
      if (!bound || !nonblank(verdict.request_id) || !nonblank(verdict.verification_run_id)
        || !nonblank(verdict.evidence) || !nonblank(verdict.recorded_at)
        || !isRecord(authority) || !nonblank(authority.actor)
        || !(authority.kind === 'system_llm_agent' || authority.kind === 'human_operator')) return null
      const proof = { criterion: bound, requestId: verdict.request_id, runId: verdict.verification_run_id,
        evidence: verdict.evidence, recordedAt: verdict.recorded_at, actor: authority.actor }
      if (raw.state === 'human_confirmed' && verdict.outcome === 'proven' && verdict.reason === null)
        return nonblank(raw.operator_id) && nonblank(raw.confirmed_at)
          ? { ...proof, state: 'proven', confirmation: { operatorId: raw.operator_id, confirmedAt: raw.confirmed_at } } : null
      if (raw.state === 'proof_proven' && verdict.outcome === 'proven' && verdict.reason === null)
        return { ...proof, state: 'proven' }
      if (raw.state === 'proof_refuted' && verdict.outcome === 'refuted' && nonblank(verdict.reason))
        return { ...proof, state: 'refuted', reason: verdict.reason }
      return null
    }
    default: return null
  }
}

function isDuration(value: unknown): value is number | null {
  return value === null || (typeof value === 'number' && Number.isFinite(value) && value >= 0)
}

function confirmationTiming(raw: unknown, proof: GoalProofCompletion): GoalConfirmationTiming | undefined {
  if (!isRecord(raw) || proof.state !== 'proven' || !isDuration(raw.creation_to_proof_seconds)) return undefined
  const creationToProofSeconds = raw.creation_to_proof_seconds
  if (proof.confirmation && raw.stage === 'confirmed' && isDuration(raw.proof_to_confirmation_seconds)) {
    return { stage: 'confirmed', creationToProofSeconds, proofToConfirmationSeconds: raw.proof_to_confirmation_seconds }
  }
  if (!proof.confirmation && raw.stage === 'awaiting_operator'
    && (raw.waiting_since === null || raw.waiting_since === proof.recordedAt)) {
    return { stage: 'awaiting_operator', creationToProofSeconds,
      waitingSince: raw.waiting_since === null ? null : proof.recordedAt }
  }
  return undefined
}

export function decodeGoalProof(raw: unknown, goalId: string): GoalProof {
  if (!isRecord(raw)) return { state: 'unreadable', detail: '검증 원장이 응답에 없습니다' }
  if (raw.state === 'ledger_error' && nonblank(raw.detail))
    return { state: 'unreadable', detail: raw.detail }
  if (!isCanonicalGoalId(goalId) || raw.goal_id !== goalId || !nonblank(raw.updated_at) || !isRecord(raw.completion))
    return { state: 'unreadable', detail: '검증 원장의 필드가 올바르지 않습니다' }
  if (raw.completion.state === 'stale_criterion') {
    const historical = completion(raw.completion.historical_completion)
    if (historical && historical.state !== 'idle') return { state: 'stale', historical }
  } else {
    const current = completion(raw.completion)
    if (current) {
      const timing = confirmationTiming(raw.confirmation_timing, current)
      return timing ? { state: 'current', completion: current, timing } : { state: 'current', completion: current }
    }
  }
  return { state: 'unreadable', detail: '검증 상태 또는 판정 증거를 해석할 수 없습니다' }
}
