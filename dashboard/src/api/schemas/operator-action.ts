// Operator action result schema — schema-at-boundary for
// `POST /api/v1/operator/action` and `/api/v1/operator/confirm`.
//
// `status` is the only always-present field (backend contract).
// `confirm_required` marks a preview that still waits for a confirmation;
// callers read it to tell a preview from an executed action. The generic
// result keeps action-specific payloads opaque. Broadcast confirmation checks
// its own preview before offering to send.
//
// Uses the shared `SchemaDriftError` base landed in #7732.

import {
  boolean,
  literal,
  nonEmpty,
  nullable,
  object,
  optional,
  picklist,
  pipe,
  string,
  unknown,
  variant,
  type BaseIssue,
  type InferOutput,
} from 'valibot'

import { SchemaDriftError, parseOrThrow } from './drift-error'

const OperatorActionResultSchema = object({
  status: string(),
  confirm_required: optional(boolean()),
  confirm_token: optional(string()),
  preview: optional(unknown()),
  tool_name: optional(string()),
  result: optional(unknown()),
  executed_action: optional(unknown()),
})

export type OperatorActionResult = InferOutput<typeof OperatorActionResultSchema>

export class OperatorActionSchemaDriftError extends SchemaDriftError {
  constructor(issues: readonly BaseIssue<unknown>[]) {
    super('operator-action', issues)
  }
}

export function parseOperatorActionResult(data: unknown): OperatorActionResult {
  return parseOrThrow(
    OperatorActionSchemaDriftError,
    OperatorActionResultSchema,
    data,
  )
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
