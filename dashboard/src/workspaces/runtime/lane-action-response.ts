import { sameJson } from '../../lib/json-equality'
import { isRecord } from '../../lib/type-guards'
import type { ApiError } from '../../core/transport'

export function actionReply(raw: unknown): raw is Record<string, unknown> {
  return isRecord(raw) && !('error' in raw) && !('error_code' in raw)
    && (!('ok' in raw) || raw.ok === true) && (!('success' in raw) || raw.success === true)
}

// The host still has the original ID when a worker could not decode
// the action. Quiz and TRPG send just a reason and a null inner ID then.
export function workerInputRefusal(state: unknown, result: Record<string, unknown>): boolean {
  return state === 'failed_before_effect' && result.request_id === null
    && typeof result.reason === 'string' && !!result.reason.trim() && Object.keys(result).length === 2
}

export function actionResponse(raw: unknown, status: number): unknown {
  if (status !== 200 || !actionReply(raw)) throw new Error('동작 요청의 응답을 확인할 수 없습니다.')
  return raw
}

// The public action route maps both Request_rejected and Runtime_failed
// to HTTP 400. Neither the status alone nor free text proves non-execution.
export function admissionDenied(error: ApiError): boolean {
  return error.kind === 'unauthorized' || error.kind === 'forbidden' || error.kind === 'csrf_rejected'
    || error.status === 413
}

// A refusal lets a user submit a new billable request. Only the original
// identity fields and a refusal reason belong to a pre-effect result.
export function refusalResult(result: Record<string, unknown>, identity: Record<string, unknown>): boolean {
  return Object.entries(result).every(([key, value]) => {
    if (key === 'refused' || key === 'code' || key === 'reason') return typeof value === 'string' && !!value.trim()
    return Object.prototype.hasOwnProperty.call(identity, key) && identity[key] === value
  })
}

interface Requested {
  readonly instance_id: string
  readonly expected_incarnation: string
  readonly request_id: string
  readonly action: unknown
}

export function matchesWorkshopReply(raw: unknown, request: Requested): raw is Record<string, unknown> {
  if (!actionReply(raw) || raw.instance_id !== request.instance_id || raw.incarnation !== request.expected_incarnation
    || raw.request_id !== request.request_id || !sameJson(raw.action, request.action)) return false
  const result = raw.result
  if (result != null && (!isRecord(result) || ('request_id' in result && result.request_id !== request.request_id))) return false
  switch (raw.state) {
    case 'queued': case 'running': return result == null
    case 'confirmed': return actionReply(result) && !('refused' in result)
    case 'failed_before_effect': {
      if (result == null) return true
      const action = request.action
      const follow = isRecord(action) && typeof action.run === 'string'
        ? { run: action.run, expected_seq: action.expected_seq, operation: action.operation } : {}
      return isRecord(result) && refusalResult(result, { request_id: request.request_id, ...follow })
    }
    case 'outcome_unknown': return true
    default: return false
  }
}
