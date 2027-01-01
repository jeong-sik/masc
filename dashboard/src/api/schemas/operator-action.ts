// Schemas of the operator broadcast: the preview that waits for a confirmation,
// and the answer to that confirmation (`POST /api/v1/operator/action` and
// `/api/v1/operator/confirm`).

import {
  boolean,
  check,
  literal,
  null_,
  number,
  nullable,
  object,
  picklist,
  pipe,
  string,
  union,
  type BaseIssue,
  type InferOutput,
} from 'valibot'

import { isRecord } from '../../lib/type-guards'
import { SchemaDriftError, parseOrThrow } from './drift-error'

export class OperatorActionSchemaDriftError extends SchemaDriftError {
  constructor(issues: readonly BaseIssue<unknown>[]) {
    super('operator-action', issues)
  }
}

const text = pipe(string(), check(value => value.trim() !== ''))
const tool = literal('masc_broadcast')
const staged = {
  actor: text,
  action_type: literal('broadcast'),
  target_type: literal('workspace'),
  target_id: null_(),
  payload: object({ message: text }),
}
const preview = object({
  status: literal('ok'),
  trace_id: text,
  tool_name: tool,
  confirm_required: literal(true),
  confirm_token: text,
  preview: object(staged),
})
export type BroadcastPreview = InferOutput<typeof preview>

function hasFailure(value: unknown) {
  return isRecord(value) && ('error' in value || 'error_code' in value
    || ('ok' in value && value.ok !== true) || ('success' in value && value.success !== true))
}

export function parseOperatorBroadcastPreview(data: unknown) {
  return parseOrThrow(OperatorActionSchemaDriftError, preview, hasFailure(data) ? null : data)
}

const rejection = picklist(['target_not_configured', 'invalid_target', 'invalid_request'])
export type BroadcastMentionRejectionReason = InferOutput<typeof rejection>

const execution = {
  trace_id: text,
  tool_name: tool,
  executed_action: object({ ...staged, trace_id: text, confirm_token: text, delegated_tool: tool }),
}
const saved = {
  request_id: text,
  seq: pipe(number(), check(seq => Number.isSafeInteger(seq) && seq > 0)),
  content: text,
  from_agent: text,
  workspace_only: boolean(),
  fanout_state: picklist(['not_started', 'active', 'finished', 'durable_admitted']),
  mention: nullable(text),
}

const confirmation = union([
  object({ ...execution, status: literal('ok'), decision: literal('deny'), result_status: literal('not_executed') }),
  object({
    ...execution, status: literal('ok'), decision: literal('confirm'),
    result: object({ tool_name: tool, result: object({
      ...saved, ok: literal(true),
      mention_delivery: object({ kind: picklist(['passive', 'accepted', 'already_accepted']) }),
    }) }),
  }),
  object({
    ...execution, status: literal('deferred'), decision: literal('confirm'),
    result: object({ tool_name: tool, result: object({
      ...saved, ok: literal(false), mention_delivery: object({ kind: picklist(['pending', 'deferred']) }),
    }) }),
  }),
  object({
    ...execution, status: literal('error'), decision: literal('confirm'),
    result: object({ tool_name: tool, result: object({
      ...saved, ok: literal(false), mention_delivery: object({ kind: literal('rejected'), reason: rejection }),
    }) }),
  }),
])

export function parseOperatorBroadcastConfirmation(data: unknown) {
  const wire = isRecord(data) && isRecord(data.result) ? data.result.result : null
  const failed = isRecord(wire) && ('error' in wire || 'error_code' in wire
    || ('success' in wire && wire.success !== wire.ok))
  const refused = failed || hasFailure(data) || (isRecord(data) && (data.decision === 'deny'
    ? 'result' in data : 'result_status' in data || hasFailure(data.result)))
  return parseOrThrow(OperatorActionSchemaDriftError, confirmation, refused ? null : data)
}

export function confirmationFor(preview: BroadcastPreview, decision: 'confirm' | 'deny', data: unknown) {
  const receipt = parseOperatorBroadcastConfirmation(data)
  const actual = receipt.executed_action
  const { actor, payload } = preview.preview
  if (receipt.decision !== decision || receipt.trace_id !== preview.trace_id || actual.trace_id !== preview.trace_id
    || actual.confirm_token !== preview.confirm_token || actual.actor !== actor || actual.payload.message !== payload.message) {
    throw new Error('미리 본 방송에 대한 처리 결과를 확인하지 못했습니다.')
  }
  if (receipt.decision === 'confirm') {
    const message = receipt.result.result
    if (message.from_agent !== actor || message.content !== payload.message
      || (message.mention_delivery.kind === 'passive' && message.mention !== null)) {
      throw new Error('저장된 방송이 미리 본 내용과 다릅니다.')
    }
  }
  return receipt
}
