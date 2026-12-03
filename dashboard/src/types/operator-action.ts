type OperatorActionType = string

type OperatorTargetType = string

export interface OperatorActionRequest {
  actor: string
  action_type: OperatorActionType
  target_type: OperatorTargetType
  target_id?: string
  payload: Record<string, unknown>
}

export type { OperatorActionResult } from '../api/schemas/operator-action'
