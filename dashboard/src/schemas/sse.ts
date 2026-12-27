// Reads the frames of a Keeper chat stream, once, whether they arrive in a direct
// operation stream or in an observer broadcast.

import { decodeAttachmentRef } from '../api/attachments'
import { asNonEmptyString } from '../lib/json-coerce'
import {
  KEEPER_INTERACTIVE_OUTCOMES,
  KEEPER_INTERRUPT_SKIPPED,
  KEEPER_OPERATION_STATES,
} from '../lib/keeper-chat-stream-contract'
import type {
  KeeperChatStreamEvent,
  KeeperInteractiveReceipt,
  KeeperNativeToolCompletion,
  KeeperNativeToolProgress,
  KeeperStreamBlock,
  KeeperStreamResponse,
  KeeperToolOccurrence,
} from '../lib/keeper-chat-stream-contract'
import { isCount, isRecord } from '../lib/type-guards'
import { describeWireType, expectRequiredNumberField, expectRequiredStringField } from '../lib/wire-decode'

type Fields = Record<string, unknown>

/** What is no object has no fields: the first field that the kind needs is the
 *  one that is reported. */
function fieldsOf(value: unknown): Fields {
  return isRecord(value) ? value : {}
}

function text(fields: Fields, field: string, kind: string): string {
  const value = asNonEmptyString(fields[field])
  if (value === null) {
    throw new Error(`${kind}: "${field}" 필드가 비었거나 문자열이 아닙니다 (${describeWireType(fields[field])} 수신).`)
  }
  return value
}

/** Text that the server leaves out or leaves blank when it has none. */
function optionalText(fields: Fields, field: string, kind: string): string | undefined {
  if (fields[field] === undefined || fields[field] === null) return undefined
  return expectRequiredStringField(fields, field, kind).trim() || undefined
}

function count(fields: Fields, field: string, kind: string): number {
  const value = fields[field]
  if (!isCount(value)) {
    throw new Error(`${kind}: "${field}" 필드는 0 이상의 정수여야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function flag(fields: Fields, field: string, kind: string): boolean {
  const value = fields[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${kind}: "${field}" 필드는 참이나 거짓이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function unknownWord(value: unknown, field: string, kind: string): Error {
  return new Error(`${kind}: "${field}" 값을 알 수 없습니다 (${JSON.stringify(value)} 수신).`)
}

function word<K extends string>(fields: Fields, field: string, known: readonly K[], kind: string): K {
  const value = known.find((candidate) => candidate === fields[field])
  if (value === undefined) throw unknownWord(fields[field], field, kind)
  return value
}

function responseOf(value: unknown, kind: string): KeeperStreamResponse {
  const response = fieldsOf(value)
  return {
    contentGeneration: count(response, 'content_generation', kind),
    streamScope: count(response, 'stream_scope', kind),
  }
}

function blockOf(value: Fields, kind: string): KeeperStreamBlock {
  return { response: responseOf(value.response, kind), index: count(value, 'index', kind) }
}

function streamKeyOf(occurrence: Fields, kind: string): string {
  return `occ:${count(occurrence, 'toolStreamScope', kind)}:${count(occurrence, 'toolCallBlockIndex', kind)}`
}

/** `providerId` is the field with the provider's id for the call. */
function occurrenceOf(
  fields: Fields,
  providerId: 'providerToolCallId' | 'toolCallId',
  kind: string,
): KeeperToolOccurrence {
  return { streamKey: streamKeyOf(fields, kind), toolCallId: optionalText(fields, providerId, kind) }
}

function optionalStreamKey(fields: Fields, kind: string): { readonly streamKey?: string } {
  return 'toolStreamScope' in fields || 'toolCallBlockIndex' in fields ? { streamKey: streamKeyOf(fields, kind) } : {}
}

function nativeOccurrenceOf(value: Fields, kind: string) {
  return { ...occurrenceOf(value, 'toolCallId', kind), toolCallName: optionalText(value, 'toolCallName', kind) }
}

function nativeCompletion(completion: Fields, kind: string): KeeperNativeToolCompletion {
  const exit_code = completion.exit_code === null ? null : expectRequiredNumberField(completion, 'exit_code', kind)
  switch (completion.kind) {
    case 'end_observed':
    case 'completion_unrecorded':
    case 'completion_reported':
    case 'error_reported':
    case 'decline_reported':
      return { kind: completion.kind, exit_code }
    case 'result_received':
      return {
        kind: completion.kind,
        exit_code,
        is_error: completion.is_error === null ? null : flag(completion, 'is_error', kind),
      }
    case 'unrecognized_status':
      return { kind: completion.kind, exit_code, status: expectRequiredStringField(completion, 'status', kind) }
    default:
      throw unknownWord(completion.kind, 'completion.kind', kind)
  }
}

function nativeProgress(progress: Fields, kind: string): KeeperNativeToolProgress {
  switch (progress.kind) {
    case 'output_observed':
      return { kind: progress.kind, byte_count: count(progress, 'byte_count', kind) }
    case 'message_reported':
      return { kind: progress.kind, message: expectRequiredStringField(progress, 'message', kind) }
    case 'heartbeat_reported':
      return { kind: progress.kind, elapsed_seconds: count(progress, 'elapsed_seconds', kind) }
    case 'retry_reported':
      return {
        kind: progress.kind,
        attempt: expectRequiredNumberField(progress, 'attempt', kind),
        max_retries: expectRequiredNumberField(progress, 'max_retries', kind),
        error_category: expectRequiredStringField(progress, 'error_category', kind),
      }
    case 'retry_cleared':
      return { kind: progress.kind }
    default:
      throw unknownWord(progress.kind, 'progress.kind', kind)
  }
}

function interactiveReceipt(receipt: Fields, kind: string): KeeperInteractiveReceipt {
  const error = receipt.interruptError === undefined ? undefined : fieldsOf(receipt.interruptError)
  return {
    outcome: word(receipt, 'outcome', KEEPER_INTERACTIVE_OUTCOMES, kind),
    chatControlToken: text(receipt, 'chatControlToken', kind),
    interruptError: error && { message: text(error, 'message', kind), code: text(error, 'code', kind) },
    interruptSkipped: receipt.interruptSkipped === undefined
      ? undefined
      : word(receipt, 'interruptSkipped', KEEPER_INTERRUPT_SKIPPED, kind),
  }
}

function decodeCustomEvent(name: string, value: Fields): KeeperChatStreamEvent | null {
  switch (name) {
    case 'masc.KEEPER_TURN_STARTED':
    case 'masc.KEEPER_MODEL_CONTENT_ACTIVITY':
      return { type: name }
    case 'masc.KEEPER_CHAT_BATCH_BOUND':
      return {
        type: name,
        operationId: text(value, 'operation_id', name),
        executionId: text(value, 'execution_id', name),
      }
    case 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED':
      return {
        type: name,
        attempt: {
          runtimeId: optionalText(value, 'runtime_id', name) ?? null,
          attemptIndex: value.attempt_index === undefined ? null : count(value, 'attempt_index', name),
        },
      }
    case 'masc.KEEPER_PROVIDER_RETRY': {
      const retry = fieldsOf(value.retry)
      return {
        type: name,
        retry: {
          runtimeId: text(fieldsOf(value.attempt), 'runtime_id', name),
          attempt: count(retry, 'attempt', name),
          maxRetries: count(retry, 'max_retries', name),
          delayMs: count(retry, 'retry_delay_ms', name),
          errorStatus: retry.error_status === null ? null : count(retry, 'error_status', name),
        },
      }
    }
    case 'masc.KEEPER_STREAM_MESSAGE_START':
      return { type: name, response: responseOf(value, name) }
    case 'masc.KEEPER_THINKING_SNAPSHOT':
      return { type: name, ...blockOf(value, name), snapshot: expectRequiredStringField(value, 'snapshot', name) }
    case 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED':
      return {
        type: name,
        ...occurrenceOf(value, 'providerToolCallId', name),
        snapshot: expectRequiredStringField(value, 'snapshot', name),
      }
    case 'masc.KEEPER_TOOL_CALL_ADMITTED':
      return { type: name, ...occurrenceOf(value, 'toolCallId', name), toolCallName: text(value, 'toolCallName', name) }
    case 'masc.KEEPER_TOOL_RESULT_READY':
      return {
        type: name,
        ...occurrenceOf(value, 'toolCallId', name),
        executionId: text(value, 'executionId', name),
        isError: value.isError === undefined ? undefined : flag(value, 'isError', name),
      }
    case 'masc.KEEPER_NATIVE_TOOL_START':
      return { type: name, ...nativeOccurrenceOf(value, name) }
    case 'masc.KEEPER_NATIVE_TOOL_PROGRESS':
      return { type: name, ...nativeOccurrenceOf(value, name), progress: nativeProgress(fieldsOf(value.progress), name) }
    case 'masc.KEEPER_NATIVE_TOOL_END':
      return {
        type: name,
        ...nativeOccurrenceOf(value, name),
        completion: nativeCompletion(fieldsOf(value.completion), name),
      }
    case 'masc.KEEPER_TOOL_APPROVAL_REQUESTED':
      return {
        type: name,
        approvalId: text(value, 'approval_id', name),
        ...optionalStreamKey(value, name),
        toolCallId: optionalText(value, 'tool_call_id', name),
        toolName: text(value, 'tool_call_name', name),
        args: optionalText(value, 'args', name),
        question: optionalText(value, 'question', name),
        because: optionalText(value, 'because', name),
      }
    case 'masc.KEEPER_TOOL_APPROVAL_SETTLED':
      return {
        type: name,
        approvalId: text(value, 'approval_id', name),
        toolCallId: optionalText(value, 'tool_call_id', name),
        outcome: text(value, 'outcome', name),
      }
    case 'masc.KEEPER_ATTACHMENT': {
      const attachment = decodeAttachmentRef(value)
      if (attachment === null) throw new Error(`${name}: 이 작업공간에 있는 첨부가 아닙니다.`)
      const role = word(value, 'role', ['user', 'assistant', 'tool'], name)
      const position = optionalStreamKey(value, name)
      if (role !== 'tool' && position.streamKey !== undefined) {
        throw new Error(`${name}: 도구가 만든 첨부에만 실행 위치를 지정할 수 있습니다.`)
      }
      return {
        type: name,
        attachment,
        role,
        ...position,
        toolCallId: optionalText(value, 'tool_call_id', name),
        response: value.response === undefined ? undefined : responseOf(value.response, name),
      }
    }
    case 'masc.KEEPER_MEDIA_DELTA':
      return {
        type: name,
        ...blockOf(value, name),
        mediaType: text(value, 'media_type', name),
        sourceType: text(value, 'source_type', name),
        mediaRef: text(value, 'media_ref', name),
      }
    case 'masc.KEEPER_STREAM_PROTOCOL_ERROR':
      return {
        type: name,
        kind: text(value, 'kind', name),
        eventType: optionalText(value, 'event_type', name),
        reason: optionalText(value, 'reason', name),
        quarantinedStreamKey: value.quarantined_occurrence === undefined
          ? undefined
          : streamKeyOf(fieldsOf(value.quarantined_occurrence), name),
      }
    case 'masc.KEEPER_CONTINUATION_CHECKPOINT':
      return { type: name, message: optionalText(value, 'message', name) }
    case 'masc.KEEPER_REPLY_DETAILS':
      return {
        type: name,
        reply: expectRequiredStringField(value, 'reply', name),
        turnRef: text(value, 'turn_ref', name),
        turnOutcome: text(value, 'turn_outcome', name),
      }
    // masc.KEEPER_TURN_FINISHED and masc.KEEPER_TURN_FAILED are here too: they
    // end a turn, and a continuation turn can follow. RUN_FINISHED or RUN_ERROR
    // ends the run.
    default:
      return null
  }
}

/** Reads one frame. `null` for a kind that the chat draws nothing for, which can
 *  be one of a newer server that this build does not know. A frame of a kind that
 *  the chat uses throws when it does not read, and the error names the kind and
 *  the field. Other fields of the frame are left alone. */
export function decodeKeeperChatEvent(frame: Fields): KeeperChatStreamEvent | null {
  const type = text(frame, 'type', 'AG-UI')
  // AG-UI 1.0 leaves masc one key for its own fields (RFC-agui-1-0-conformance
  // D2). The toolCallId of a TOOL_CALL frame is the server's: rows, approvals and
  // tool outputs are matched by the provider's.
  const masc = fieldsOf(fieldsOf(frame.metadata).masc)
  switch (type) {
    case 'RUN_STARTED':
      return {
        type,
        acceptance: {
          state: word(masc, 'state', KEEPER_OPERATION_STATES, type),
          interactive: masc.interactive === undefined
            ? undefined
            : interactiveReceipt(fieldsOf(masc.interactive), type),
        },
      }
    case 'RUN_FINISHED':
      return { type, outcome: word(fieldsOf(frame.outcome), 'type', ['success', 'cancelled'], type) }
    case 'RUN_ERROR':
      return { type, message: text(frame, 'message', type), code: optionalText(frame, 'code', type) }
    case 'TEXT_MESSAGE_CONTENT':
      return {
        type,
        delta: expectRequiredStringField(frame, 'delta', type),
        response: masc.textResponse === undefined ? undefined : responseOf(masc.textResponse, type),
      }
    case 'REASONING_MESSAGE_CONTENT':
      return {
        type,
        delta: expectRequiredStringField(frame, 'delta', type),
        response: responseOf(masc.reasoningResponse, type),
        index: count(masc, 'thinkingBlockIndex', type),
      }
    case 'TOOL_CALL_START':
      return { type, ...occurrenceOf(masc, 'providerToolCallId', type), toolCallName: text(frame, 'toolCallName', type) }
    case 'TOOL_CALL_ARGS':
      return {
        type,
        ...occurrenceOf(masc, 'providerToolCallId', type),
        delta: expectRequiredStringField(frame, 'delta', type),
      }
    case 'TOOL_CALL_END':
      return { type, ...occurrenceOf(masc, 'providerToolCallId', type) }
    case 'CUSTOM':
      return decodeCustomEvent(text(frame, 'name', type), fieldsOf(frame.value))
    default:
      return null
  }
}
