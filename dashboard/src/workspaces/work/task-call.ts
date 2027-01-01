import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { decodeFailed, type ApiError } from '../../core/transport'
import { sameJson } from '../../lib/json-equality'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { callMcpToolResult, type ExpectedWorkspace } from './types'

const callKey = 'com.github.yousleepwhen.masc/call'

function callDetails(result: unknown, name: string, status: 'ok' | 'error') {
  if (!isRecord(result) || !isRecord(result._meta)
    || result.isError !== (status === 'error')
    || ('resultType' in result && result.resultType !== 'complete')) return null
  const call = result._meta[callKey]
  return isRecord(call) && call.tool === name && isRecord(call.envelope)
    && call.envelope.kind === 'tool_call' && call.envelope.tool === name && call.envelope.status === status
    ? call : null
}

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

export async function taskCall(
  name: string,
  args: Record<string, unknown>,
): Promise<Result<{ data: unknown; metadata: unknown }, ApiError>> {
  const reply = await callMcpToolResult(name, args)
  if (!reply.ok) return reply
  const { result, parsed } = reply.value
  const call = callDetails(result, name, 'ok')
  if (!call || 'failure_class' in call || 'error' in result || !('structuredContent' in result)
    || !sameJson(parsed, result.structuredContent)) return err(decodeFailed('작업 응답의 처리 결과를 확인할 수 없습니다.'))
  return ok({ data: result.structuredContent, metadata: call.metadata })
}
