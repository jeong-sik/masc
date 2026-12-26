/** Chat messages waiting for a Keeper to take them. */

import { decodeAttachmentRef } from '../../api/attachments'
import { err, type Result } from '../../lib/result'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { type ApiError, apiGet, apiMutate } from '../../core/transport'
import {
  decodeQueuedChatOperationPage,
  queuedChatOperationsPath,
  readQueuedChatOperations,
} from '../../lib/keeper-chat-queue'
import type { QueuedChatOperation } from './types'
import { isRecord } from '../../lib/type-guards'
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
  const sequence = asNonEmptyString(raw.sequence)
  const createdAt = asFiniteNumber(raw.created_at)
  const input = raw.input
  if (
    !operationId || sequence === null || !/^\d+$/.test(sequence)
    || createdAt === null || createdAt < 0
    || !isRecord(input) || typeof input.message !== 'string'
  ) {
    throw new Error('Queued Keeper chat operation has an invalid contract')
  }
  const files = Array.isArray(input.attachments) ? input.attachments : []
  return {
    operationId,
    sequence,
    createdAt,
    message: input.message,
    written: hasNoWords(input.user_blocks) ? '' : input.message,
    isSideQuestion: typeof input.turn_instructions === 'string',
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

export function cancelQueuedChatOperation(keeper: string, operationId: string) {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}/cancel`,
    {},
  )
}

export function moveQueuedChatOperationToEndApi(keeper: string, operationId: string) {
  return apiMutate<unknown>(
    'POST',
    `/api/v1/keepers/${encodeURIComponent(keeper)}/chat/operations/${encodeURIComponent(operationId)}/move-to-end`,
    {},
  )
}

export function runQueuedChatOperationNext(
  keeper: string,
  operationId: string,
  interruptToken?: string | null,
): Promise<Result<unknown, ApiError>> {
  const curSession = authSession.peek()
  if (!canAccessAdmin(curSession)) {
    return Promise.resolve(err({
      kind: 'forbidden',
      status: null,
      code: 'admin_only',
      message: '지금 실행(/api/v1/keepers/turn/run-next)은 관리자 전용입니다.',
      retryable: false,
    }))
  }
  const payload: Record<string, unknown> = {
    name: keeper,
    request_id: operationId,
  }
  if (interruptToken) {
    payload.interrupt_token = interruptToken
  }
  return apiMutate<unknown>('POST', '/api/v1/keepers/turn/run-next', payload)
}
