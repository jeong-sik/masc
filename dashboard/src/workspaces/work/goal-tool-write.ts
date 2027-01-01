import { decodeFailed } from '../../core/transport'
import { sameJson } from '../../lib/json-equality'
import { parseUniqueJson } from '../../lib/json-unique'
import { err } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { callDetails, confirmedToolCall } from './tool-receipt'

type GoalTool = 'masc_goal_measure' | 'masc_goal_upsert'

// Goal writes use Tool_args.error_result_typed or validation_error_result.
// An isError flag on a saved row is contradictory, even with a refusal class.
function refused(name: GoalTool, result: unknown): boolean {
  const call = callDetails(result, name, 'error')
  if (!call || !(call.failure_class === 'policy_rejection' || call.failure_class === 'workflow_rejection')
    || !isRecord(result) || !Array.isArray(result.content) || result.content.length !== 1) return false
  const item: unknown = result.content[0]
  const data = result.structuredContent
  if (!isRecord(item) || item.type !== 'text' || !isNonBlank(item.text)
    || !isRecord(data) || data.status !== 'error' || !isNonBlank(data.error_code) || !isNonBlank(data.message)
    || Object.keys(data).some(key => !['status', 'error_code', 'message', 'field_errors'].includes(key))) return false
  try { return sameJson(parseUniqueJson(item.text), data) } catch { return false }
}

export async function confirmedGoalCall(name: GoalTool, args: Record<string, unknown>) {
  const reply = await confirmedToolCall(name, args)
  if (reply.ok || reply.error.status !== 200 || reply.error.kind === 'decode') return reply
  if (reply.error.code === 'tool_rejected' && refused(name, reply.error.body)) return reply
  return err(decodeFailed('목표 전송 결과를 확인하지 못했습니다. 다시 보내기 전에 최신 기록을 확인하세요.'))
}
