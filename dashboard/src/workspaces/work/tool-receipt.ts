import { decodeFailed, type ApiError } from '../../core/transport'
import { sameJson } from '../../lib/json-equality'
import { parseUniqueJson } from '../../lib/json-unique'
import { err, ok, type Result } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { callMcpToolResult } from './types'

const callKey = 'com.github.yousleepwhen.masc/call'

export function callDetails(result: unknown, name: string, status: 'ok' | 'error') {
  if (!isRecord(result) || !isRecord(result._meta)
    || result.isError !== (status === 'error')
    || ('resultType' in result && result.resultType !== 'complete')) return null
  const call = result._meta[callKey]
  return isRecord(call) && call.tool === name && isRecord(call.envelope)
    && call.envelope.kind === 'tool_call' && call.envelope.tool === name && call.envelope.status === status
    ? call : null
}

function consistentSuccess(row: unknown): boolean {
  return !isRecord(row) || (!('effect_disposition' in row || 'error' in row
    || 'error_code' in row || 'failure_class' in row)
    && (!('ok' in row) || row.ok === true) && (!('success' in row) || row.success === true)
    && row.status !== 'error')
}

function consistentRefusal(row: unknown, failure: string): boolean {
  return !isRecord(row) || (
    (!('status' in row) || row.status === 'error')
    && (!('ok' in row) || row.ok === false)
    && (!('success' in row) || row.success === false)
    && (!('failure_class' in row) || row.failure_class === failure)
    && (!('effect_disposition' in row) || row.effect_disposition === 'proven_pre_effect')
    && !('task_transition' in row || 'creation_receipt' in row || 'creation_request_id' in row
      || 'evidence_capture' in row || 'measurement' in row || 'goal_at_recording' in row
      || 'event_recordings' in row || 'goal' in row || 'task_ids' in row || 'masc.tool_outcome' in row)
  )
}

// The failure class alone has also been used after an uncertain commit.
// Only the server's pre-effect evidence can release an attempted write.
export function provenWriteRefusal(name: string, result: unknown): boolean {
  const call = callDetails(result, name, 'error')
  if (!call || !isRecord(result) || call.effect_disposition !== 'proven_pre_effect'
    || !Array.isArray(result.content) || result.content.length !== 1) return false
  const failure = call.failure_class
  if (failure !== 'policy_rejection' && failure !== 'workflow_rejection') return false
  const item: unknown = result.content[0]
  const data = result.structuredContent
  if (!isRecord(item) || item.type !== 'text' || !isNonBlank(item.text)
    || ![result, call, call.envelope, call.metadata, data].every(row => consistentRefusal(row, failure))) return false

  // Authorization and schema checks return a separate explanation and diagnosis.
  if (failure === 'policy_rejection') {
    if (data === null) return true
    if (isRecord(data) && data.effect_disposition === 'proven_pre_effect'
      && Object.keys(data).every(k => k === 'effect_disposition' || k === 'auth_error_code')) return true
  }
  if (failure === 'policy_rejection' && isRecord(data) && data.validation === 'agent_core_tool_middleware'
    && data.failure_class === failure && data.error === item.text) return true
  if (typeof data === 'string') return data === item.text
  if (!isRecord(data)) return false
  // Handlers with structured diagnoses render the same object as text.
  const diagnostic = data.status === 'error' && isNonBlank(data.error_code) && isNonBlank(data.message)
    && Object.keys(data).every(key => ['status', 'error_code', 'message', 'field_errors'].includes(key))
  if (!isNonBlank(data.error) && !diagnostic) return false
  try { return sameJson(parseUniqueJson(item.text), data) } catch { return false }
}

export async function confirmedToolCall(
  name: string,
  args: Record<string, unknown>,
): Promise<Result<{ data: unknown; metadata: unknown }, ApiError>> {
  const reply = await callMcpToolResult(name, args)
  if (!reply.ok) return reply
  const { result, parsed } = reply.value
  const call = callDetails(result, name, 'ok')
  if (!call || ![result, call, call.envelope, call.metadata, result.structuredContent].every(consistentSuccess)
    || !Array.isArray(result.content) || result.content.length !== 1
    || !isRecord(result.content[0]) || result.content[0].type !== 'text' || !('structuredContent' in result)
    || !sameJson(parsed, result.structuredContent)) return err(decodeFailed('도구 호출 결과를 확인할 수 없습니다.'))
  return ok({ data: result.structuredContent, metadata: call.metadata })
}
