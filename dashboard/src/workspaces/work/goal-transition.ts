import { parseUniqueJson } from '../../lib/json-unique'
import { isRecord } from '../../lib/type-guards'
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

// The HTTP tool route wraps Tool_result.message in an activity response.
export function transitionReceipt(value: unknown, goalId: string, action: GoalAction) {
  if (!isRecord(value) || value.ok !== true || typeof value.message !== 'string') return null
  let result: unknown
  try { result = parseUniqueJson(value.message) } catch { return null }
  if (!isRecord(result) || result.status !== 'ok' || result.goal_id !== goalId || result.action !== action
    || !isRecord(result.goal) || result.goal.id !== goalId) return null
  return { result, goal: result.goal }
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
): 'applied' | 'unchanged' | 'unconfirmed' {
  const receipt = transitionReceipt(value, before.id, request.action)
  if (!receipt) return 'unconfirmed'
  const { result, goal } = receipt
  const step = decodeGoalPhaseStrict(goal)
  if (!step.ok || !matchesChange(before, request.action, step.value)) return 'unconfirmed'
  // Repeating a change leaves the original operator's note in place.
  if (result.noop === true) return 'unchanged'
  // finish_goal_reopen omits noop on a successful reopening.
  if (result.noop !== false && !(request.action === 'reopen' && result.noop === undefined)) return 'unconfirmed'
  if (request.note !== undefined && goal.last_review_note !== request.note) return 'unconfirmed'
  return 'applied'
}
