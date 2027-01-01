/** Chat messages waiting for a Keeper to take them. */

import { decodeAttachmentRef } from '../../api/attachments'
import { err, type Result } from '../../lib/result'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import {
  decodeQueuedChatOperationPage,
  isQueueSequence,
  queuedChatOperationsPath,
  readQueuedChatOperations,
} from '../../lib/keeper-chat-queue'
import type { QueuedChatOperation } from './types'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

function writerOf(source: unknown): string | null {
  if (!isRecord(source)) return null
  const owner = isRecord(source.person_caller) ? source.person_caller.user_id : null
  return asNonEmptyString(source.dashboard_sender) ?? asNonEmptyString(owner)
}

/** The message has blocks, and its writer put no words in any of them. */
function hasNoWords(blocks: unknown): boolean {
  return Array.isArray(blocks) && blocks.length > 0
    && !blocks.some((block) => isRecord(block) && block.type === 'text')
}

function decodeQueuedChatOperation(raw: unknown): QueuedChatOperation {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_chat_operation.v1' || raw.state !== 'Queued') {
    throw new Error('Expected a queued Keeper chat operation')
  }
  const operationId = asNonEmptyString(raw.operation_id)
  const sequence = raw.sequence
  const createdAt = asFiniteNumber(raw.created_at)
  const input = raw.input
  if (
    !operationId || typeof sequence !== 'string'
    || createdAt === null || createdAt < 0
    || !isRecord(input) || typeof input.message !== 'string'
  ) {
    throw new Error('Queued Keeper chat operation has an invalid contract')
  }
  if (input.reply_mode !== undefined && input.reply_mode !== 'side_question') {
    throw new Error('Queued Keeper chat operation has an unknown reply mode')
  }
  if (input.reply_mode === 'side_question' && input.turn_instructions != null) {
    throw new Error('Queued Keeper chat operation has conflicting instructions')
  }
  const files = Array.isArray(input.attachments) ? input.attachments : []
  return {
    operationId,
    sequence,
    createdAt,
    message: input.message,
    written: hasNoWords(input.user_blocks) ? '' : input.message,
    // The side panel accepts text only. Keep files with their message in
    // the full composer, including custom instructions from older clients.
    isSideQuestion: input.reply_mode === 'side_question' && files.length === 0,
    attachments: files.flatMap((file) => decodeAttachmentRef(file) ?? []),
    writer: writerOf(raw.source),
    state: raw.state,
  }
}

export function fetchQueuedChatOperations(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<readonly QueuedChatOperation[], ApiError>> {
  const startEpoch = currentSessionEpoch()
  return readQueuedChatOperations<QueuedChatOperation, ApiError>((cursor) => {
    if (!isEpochCurrent(startEpoch)) {
      return Promise.resolve(err({
        kind: 'epoch_stale', status: null, code: 'epoch_stale', message: 'Session epoch changed', retryable: false,
      }))
    }
    return apiGet(queuedChatOperationsPath(keeper, cursor), {
      signal,
      decode: (raw) => decodeQueuedChatOperationPage(raw, cursor, decodeQueuedChatOperation),
    })
  })
}

export type QueueReceipt =
  | { readonly kind: 'cancelled' }
  | { readonly kind: 'moved'; readonly sequence: string }
  | { readonly kind: 'prioritized'; readonly signalled: boolean }
  | { readonly kind: 'interrupt_failed'; readonly incidentId: string }

export type QueueAction = (keeper: string, operationId: string) => Promise<Result<QueueReceipt, ApiError>>

function receiptFor(value: unknown, keeper: string): value is Record<string, unknown> {
  return isRecord(value) && isNonBlank(keeper) && value.keeper_name === keeper
    && !('error' in value) && (!('ok' in value) || value.ok === true)
    && (!('success' in value) || value.success === true)
}

function mutateQueued(keeper: string, operationId: string, action: 'cancel' | 'move_to_end') {
  const suffix = action === 'cancel' ? 'cancel' : 'move-to-end'
  return apiMutate<QueueReceipt>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}/${suffix}`,
    {},
    {
      decode: (value) => {
        if (receiptFor(value, keeper) && value.schema === 'masc.keeper_chat_operation.v1'
          && value.mutation === action && isNonBlank(operationId) && value.operation_id === operationId
          && !('error_code' in value) && !('incident_id' in value)) {
          if (action === 'cancel' && value.state === 'Cancelled' && asFiniteNumber(value.completed_at) !== null) {
            return { kind: 'cancelled' }
          }
          if (action === 'move_to_end' && value.state === 'Queued'
            && isQueueSequence(value.sequence) && !('completed_at' in value)) {
            return { kind: 'moved', sequence: value.sequence }
          }
        }
        throw new Error('대기열 요청과 처리 기록이 일치하지 않습니다.')
      },
    },
  )
}

export const cancelQueuedChatOperation: QueueAction = (keeper, id) => mutateQueued(keeper, id, 'cancel')
export const moveQueuedChatOperationToEndApi: QueueAction = (keeper, id) => mutateQueued(keeper, id, 'move_to_end')

export function runQueuedChatOperationNext(
  keeper: string,
  operationId: string,
  interruptToken?: string | null,
): Promise<Result<QueueReceipt, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessAdmin(curSession)) {
    return Promise.resolve(err({
      kind: 'forbidden',
      status: null,
      code: 'admin_only',
      message: '대기열 우선순위 변경은 관리자 전용입니다.',
      retryable: false,
    }))
  }
  const payload: Record<string, unknown> = {
    name: keeper,
    request_id: operationId,
  }
  const interruptRequested = isNonBlank(interruptToken)
  if (interruptRequested) payload.interrupt_token = interruptToken
  return apiMutate<QueueReceipt>('POST', '/api/v1/keepers/turn/run-next', payload, {
    decode: (value) => {
      if (receiptFor(value, keeper) && isNonBlank(operationId) && value.request_id === operationId
        && value.prioritized === true && isNonBlank(value.detail) && typeof value.signalled === 'boolean') {
        if (!('error_code' in value) && !('incident_id' in value) && (!value.signalled || interruptRequested)) {
          return { kind: 'prioritized', signalled: value.signalled }
        }
        if (interruptRequested && !value.signalled && value.error_code === 'interrupt_failed' && isNonBlank(value.incident_id)) {
          return { kind: 'interrupt_failed', incidentId: value.incident_id }
        }
      }
      throw new Error('우선순위 변경 응답이 요청과 일치하지 않습니다.')
    },
  })
}
