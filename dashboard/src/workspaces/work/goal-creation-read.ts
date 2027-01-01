import { sameJson } from '../../lib/json-equality'
import { parseUniqueJson } from '../../lib/json-unique'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { callDetails, confirmedToolCall } from './tool-receipt'
import { sameSavedFields, type GoalFields } from './goal-save'
import type { ExpectedWorkspace } from './types'

type Observed =
  | { kind: 'absent' }
  | { kind: 'stored'; title: string; matches: boolean }

function checked(metadata: unknown, id: string, workspace: ExpectedWorkspace, found: boolean) {
  const row = isRecord(metadata) ? metadata.goal_lookup : null
  return isRecord(row) && row.goal_id === id && row.found === found && sameJson(row.workspace, workspace)
}

/** Only the checked not_found for this one ID can authorize another create.
 * A list, an older server, a generic RPC failure or an unreadable store cannot. */
function absent(result: unknown, id: string, workspace: ExpectedWorkspace) {
  const call = callDetails(result, 'masc_goal_list', 'error')
  if (!call || call.failure_class !== 'policy_rejection' || !checked(call.metadata, id, workspace, false)
    || !isRecord(result) || !Array.isArray(result.content) || result.content.length !== 1) return false
  const item: unknown = result.content[0]
  const data = result.structuredContent
  if (!isRecord(item) || item.type !== 'text' || !isNonBlank(item.text)
    || !isRecord(data) || data.status !== 'error' || data.error_code !== 'not_found'
    || !isNonBlank(data.message) || Object.keys(data).length !== 3) return false
  try { return sameJson(parseUniqueJson(item.text), data) } catch { return false }
}

export async function readCreation(
  id: string, workspace: ExpectedWorkspace, expected: GoalFields | null,
): Promise<Observed | null> {
  const reply = await confirmedToolCall('masc_goal_list', { goal_id: id, expected_workspace: workspace })
  if (!reply.ok) {
    const { error } = reply
    return error.status === 200 && error.code === 'tool_rejected' && absent(error.body, id, workspace)
      ? { kind: 'absent' } : null
  }
  const { data, metadata } = reply.value
  if (!checked(metadata, id, workspace, true) || !isRecord(data) || data.status !== 'ok'
    || 'error' in data || 'error_code' in data || ('ok' in data && data.ok !== true)
    || ('success' in data && data.success !== true)
    || data.count !== 1 || !Array.isArray(data.goals) || data.goals.length !== 1) return null
  const row: unknown = data.goals[0]
  if (!isRecord(row) || row.id !== id || !isNonBlank(row.title) || !isNonBlank(row.criterion_revision)) return null
  return { kind: 'stored', title: row.title, matches: expected !== null && sameSavedFields(row, expected) }
}
