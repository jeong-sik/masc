import { completedToolData } from '../../lib/completed-tool'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { decodeGoalPhaseStrict, type GoalAction, type GoalItem } from './types'

export type PhaseAction = Exclude<GoalAction, 'request_complete'>
export type PhaseRequest =
  | { readonly action: 'drop'; readonly note: string }
  | { readonly action: Exclude<PhaseAction, 'drop'>; readonly note?: string }

export function phaseRequest(action: PhaseAction, raw: string): PhaseRequest | null {
  const note = raw.trim()
  if (action === 'drop') return note ? { action, note } : null
  return note ? { action, note } : { action }
}

export type GoalDelivery = 'delivered' | 'deferred'

function deliveryOf(value: unknown): GoalDelivery | null {
  if (!isRecord(value)) return null
  if (value.status === 'delivered' && !('durable_retry' in value) && !('detail' in value)) return 'delivered'
  if (value.status === 'deferred' && value.durable_retry === true && isNonBlank(value.detail)) return 'deferred'
  return null
}

// Goal_phase.to_yojson represents a suspension as a pair, while the
// embedded Goal has phase and resume_phase as two sibling fields.
function matchesPhase(phase: unknown, step: Step): boolean {
  if (step.resumePhase === null) return phase === step.phase.toLowerCase()
  return isRecord(phase) && Object.keys(phase).length === 2
    && phase.state === step.phase.toLowerCase() && phase.resume_phase === step.resumePhase.toLowerCase()
}

export function transitionReceipt(value: unknown, goalId: string, action: GoalAction) {
  const result = completedToolData(value, 'masc_goal_transition')
  if (!result || !isNonBlank(goalId) || result.status !== 'ok' || result.goal_id !== goalId
    || 'error' in result || 'error_code' in result
    || ('ok' in result && result.ok !== true) || ('success' in result && result.success !== true)
    || result.action !== action || !isRecord(result.goal) || result.goal.id !== goalId) return null
  const delivery = deliveryOf(result.effect_delivery)
  const step = decodeGoalPhaseStrict(result.goal)
  if (!delivery || !step.ok || result.goal.phase !== step.value.phase.toLowerCase()
    || (result.goal.resume_phase ?? null) !== (step.value.resumePhase?.toLowerCase() ?? null)
    || ('phase' in result && !matchesPhase(result.phase, step.value))) return null
  return { result, goal: result.goal, step: step.value, delivery }
}

type Step = Pick<GoalItem, 'phase' | 'resumePhase'>

function matchesChange(before: Step, action: PhaseAction, after: Step): boolean {
  switch (action) {
    case 'block': return after.phase === 'Blocked' && after.resumePhase === (before.resumePhase ?? before.phase)
    case 'pause': return after.phase === 'Paused' && after.resumePhase === (before.resumePhase ?? before.phase)
    case 'resume':
    case 'unblock': return after.phase === before.resumePhase
    case 'drop': return after.phase === 'Dropped'
    case 'reopen': return after.phase === 'Executing'
  }
}

export function phaseReceipt(
  value: unknown, before: Pick<GoalItem, 'id' | 'phase' | 'resumePhase'>, request: PhaseRequest,
): { change: 'applied' | 'unchanged'; delivery: GoalDelivery } | null {
  const receipt = transitionReceipt(value, before.id, request.action)
  if (!receipt || !matchesChange(before, request.action, receipt.step)) return null
  const { result, goal, delivery } = receipt
  // Repeating a change leaves the original operator's note in place.
  if (result.noop === true) return { change: 'unchanged', delivery }
  if (result.noop !== false || (request.note !== undefined && goal.last_review_note !== request.note)) return null
  return { change: 'applied', delivery }
}
