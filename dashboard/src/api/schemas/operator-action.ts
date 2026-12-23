// Schemas of the operator broadcast: the preview that waits for a confirmation,
// and the answer to that confirmation (`POST /api/v1/operator/action` and
// `/api/v1/operator/confirm`).

import {
  literal,
  nonEmpty,
  nullable,
  object,
  picklist,
  pipe,
  string,
  variant,
  type BaseIssue,
  type InferOutput,
} from 'valibot'

import { SchemaDriftError, parseOrThrow } from './drift-error'

export class OperatorActionSchemaDriftError extends SchemaDriftError {
  constructor(issues: readonly BaseIssue<unknown>[]) {
    super('operator-action', issues)
  }
}

const OperatorBroadcastPreviewSchema = object({
  status: literal('ok'),
  confirm_required: literal(true),
  confirm_token: pipe(string(), nonEmpty()),
  preview: object({
    action_type: literal('broadcast'),
    target_type: literal('workspace'),
    payload: object({ message: string() }),
  }),
})

export function parseOperatorBroadcastPreview(data: unknown) {
  return parseOrThrow(
    OperatorActionSchemaDriftError,
    OperatorBroadcastPreviewSchema,
    data,
  )
}

const BroadcastMentionRejectionReasonSchema = picklist([
  'target_not_configured',
  'invalid_target',
  'invalid_request',
])

export type BroadcastMentionRejectionReason = InferOutput<typeof BroadcastMentionRejectionReasonSchema>

const OperatorBroadcastConfirmationSchema = variant('status', [
  object({ status: literal('ok'), decision: picklist(['confirm', 'deny']) }),
  object({ status: literal('deferred'), decision: literal('confirm') }),
  object({
    status: literal('error'),
    decision: literal('confirm'),
    result: object({
      tool_name: literal('masc_broadcast'),
      result: object({
        mention: nullable(string()),
        mention_delivery: object({
          kind: literal('rejected'),
          reason: BroadcastMentionRejectionReasonSchema,
        }),
      }),
    }),
  }),
])

export function parseOperatorBroadcastConfirmation(data: unknown) {
  return parseOrThrow(
    OperatorActionSchemaDriftError,
    OperatorBroadcastConfirmationSchema,
    data,
  )
}
