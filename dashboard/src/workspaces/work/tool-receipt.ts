import { decodeFailed, type ApiError } from '../../core/transport'
import { sameJson } from '../../lib/json-equality'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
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

export async function confirmedToolCall(
  name: string,
  args: Record<string, unknown>,
): Promise<Result<{ data: unknown; metadata: unknown }, ApiError>> {
  const reply = await callMcpToolResult(name, args)
  if (!reply.ok) return reply
  const { result, parsed } = reply.value
  const call = callDetails(result, name, 'ok')
  if (!call || 'failure_class' in call || 'error' in call || 'error_code' in call
    || 'error' in result || 'error_code' in result || 'failure_class' in result
    || !Array.isArray(result.content) || result.content.length !== 1
    || !isRecord(result.content[0]) || result.content[0].type !== 'text' || !('structuredContent' in result)
    || !sameJson(parsed, result.structuredContent)) return err(decodeFailed('도구 호출 결과를 확인할 수 없습니다.'))
  return ok({ data: result.structuredContent, metadata: call.metadata })
}
