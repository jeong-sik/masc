import type { ConfirmGoalInput } from '../../__generated__/GoalConfirmMutation.graphql'
import { mutationOutbox } from '../../core/mutation-outbox'
import type { CheckStoreAnswer } from '../../core/relay-store-read'
import { isNonBlank, isRecord } from '../../lib/type-guards'

type Proof = Pick<ConfirmGoalInput, 'criterionRevision' | 'requestId' | 'verificationRunId'>

export function proofRevision(proof: Proof): string {
  return JSON.stringify([proof.criterionRevision, proof.requestId, proof.verificationRunId])
}

// Read the network answer before fragments in other queries can fill in
// missing fields. The mutation addresses Node.id. Every write locks goalId.
function proofOf(goal: Record<string, unknown>, phase: 'AWAITING_CONFIRMATION' | 'COMPLETED') {
  if (!isNonBlank(goal.id) || !isRecord(goal.phase) || goal.phase.kind !== phase
    || !isRecord(goal.verification) || goal.verification.__typename !== 'GoalVerificationRecord') return null
  const completion = goal.verification.completion
  if (!isRecord(completion) || !(completion.__typename === 'GoalHumanConfirmed'
    || (phase === 'AWAITING_CONFIRMATION' && completion.__typename === 'GoalProofProven'))) return null
  const verdict = completion.verdict
  if (!isRecord(verdict) || !isRecord(verdict.criterion) || !isNonBlank(verdict.criterion.revision)
    || !isNonBlank(verdict.requestId) || !isNonBlank(verdict.verificationRunId)) return null
  return {
    id: goal.id,
    revision: proofRevision({
      criterionRevision: verdict.criterion.revision,
      requestId: verdict.requestId,
      verificationRunId: verdict.verificationRunId,
    }),
  }
}

/** Refuse a mismatched success before Relay can apply its updater. */
export function confirmationRefusal(goalId: string, input: ConfirmGoalInput, answer: unknown): string | null {
  const result = isRecord(answer) ? answer.confirmGoal : null
  if (!isRecord(result) || result.__typename !== 'GoalConfirmed') return null
  const proof = isRecord(result.goal) && result.goal.goalId === goalId ? proofOf(result.goal, 'COMPLETED') : null
  return proof && proof.id === input.goalId && proof.revision === proofRevision(input)
    ? null : '확정한 목표와 검증 기록이 요청과 일치하지 않습니다.'
}

// A creation is checked by ID, with the workspace and the submitted fields.
const goalEdits = [
  'goal_update', 'goal_measure', 'goal_request_complete', 'goal_pause',
  'goal_resume', 'goal_block', 'goal_unblock', 'goal_drop', 'goal_reopen',
] as const

export function beginGoalCheck(source: 'planning' | 'goals'): CheckStoreAnswer | undefined {
  const check = mutationOutbox.captureRead('goal', ['goal_confirm', ...goalEdits])
  if (!check.pending) return undefined
  return answer => {
    const list = isRecord(answer) ? answer[source] : null
    if (!isRecord(list) || !Array.isArray(list.goals)
      || (source === 'planning' ? list.__typename !== 'PlanningSnapshot'
        : list.__typename !== 'GoalsSnapshot' && list.__typename !== 'GoalTaskLinksUnavailable')) return () => {}
    const proofs: { readonly goalId: string; readonly revision: string }[] = []
    const ids: string[] = []
    const nodes = new Set<string>()
    for (const goal of list.goals) {
      if (!isRecord(goal) || !isNonBlank(goal.id) || !isNonBlank(goal.goalId) || nodes.has(goal.id)) return () => {}
      nodes.add(goal.id)
      ids.push(goal.goalId)
      const proof = proofOf(goal, 'AWAITING_CONFIRMATION') ?? proofOf(goal, 'COMPLETED')
      if (proof) proofs.push({ goalId: goal.goalId, revision: proof.revision })
    }
    if (new Set(ids).size !== ids.length) return () => {}
    return () => {
      for (const proof of proofs) check.release(['goal_confirm'], [proof.goalId], proof.revision)
      if (source === 'goals') check.release(goalEdits, ids)
    }
  }
}
