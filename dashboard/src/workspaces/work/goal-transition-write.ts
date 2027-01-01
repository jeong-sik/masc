import { runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate } from '../../core/transport'
import { proofReceipt, type ProofRequest } from './goal-proof-request'
import { phaseReceipt, type GoalDelivery, type PhaseAction, type PhaseRequest } from './goal-transition'
import type { ExpectedWorkspace, GoalItem } from './types'

type TransitionReceipt =
  | { action: 'request_complete'; requestId: string; delivery: GoalDelivery }
  | { action: PhaseAction; change: 'applied' | 'unchanged'; delivery: GoalDelivery }

/** Keep an uncertain write in the outbox until a subsequent Goal list is accepted. */
export function submitGoalTransition(
  goal: Pick<GoalItem, 'id' | 'phase' | 'resumePhase' | 'criterionRevision'>,
  input: ProofRequest | PhaseRequest,
  workspace: ExpectedWorkspace,
) {
  const payload = { goal_id: goal.id, ...input, expected_workspace: workspace }
  return runOutboxMutation<TransitionReceipt>({
    domain: 'goal',
    actionKind: `goal_${input.action}`,
    targetId: goal.id,
    expectedRevision: goal.criterionRevision ?? null,
    payload,
  }, () => apiMutate<TransitionReceipt>('POST', '/api/v1/tools/masc_goal_transition', payload, {
    decode(value, status) {
      if (input.action === 'request_complete') {
        const proof = status === 200 && proofReceipt(value, goal.id, input)
        if (proof) return { action: input.action, ...proof }
        throw new Error('검증 접수를 확인하지 못했습니다. 다시 보내기 전에 목표의 검증 기록을 확인해 주세요.')
      }
      const phase = status === 200 && phaseReceipt(value, goal, input)
      if (phase) return { action: input.action, ...phase }
      throw new Error('목표의 변경 결과를 확인하지 못했습니다. 다시 보내기 전에 목표의 단계와 사유를 확인해 주세요.')
    },
  }))
}
