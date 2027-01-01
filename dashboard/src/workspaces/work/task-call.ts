import { classifyOutboxApiError } from '../../core/mutation-outbox'
import type { ApiError } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { callDetails } from './tool-receipt'
import type { ExpectedWorkspace } from './types'

export { confirmedToolCall as taskCall } from './tool-receipt'

/** A JSON-RPC error, a deferred result and a runtime failure can all
 * follow an attempted write. A typed refusal says it never ran. */
export function taskErrorKind(name: string, error: ApiError): 'rejected' | 'reconciling' {
  if (error.status !== 200) return classifyOutboxApiError(error) === 'rejected' ? 'rejected' : 'reconciling'
  const refusal = error.code === 'tool_rejected' && callDetails(error.body, name, 'error')
  return refusal && (refusal.failure_class === 'policy_rejection' || refusal.failure_class === 'workflow_rejection')
    ? 'rejected' : 'reconciling'
}

export function taskWorkspaceKey(workspace: ExpectedWorkspace): string {
  return JSON.stringify([workspace.base_path, workspace.masc_root])
}

export function matchesWorkspace(value: unknown, workspace: ExpectedWorkspace): boolean {
  return isRecord(value) && value.base_path === workspace.base_path && value.masc_root === workspace.masc_root
}
