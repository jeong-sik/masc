import { decodeKeeperChatDeliveryProvenance } from '../api/schemas/keeper-chat-delivery-provenance'
// Lightweight schema-at-boundary for Keeper chat stream events from the MCP
// server.
//
// This module intentionally avoids pulling a generic schema runtime into the
// dashboard hot path, so keep validation direct and limited to the boundary
// guarantees the handlers rely on.

import {
  KEEPER_CACHE_WRITE_BUCKETS,
  KEEPER_CACHE_WRITE_FIELDS,
  KEEPER_CACHE_WRITE_LIFETIMES,
  KEEPER_CHAT_CUSTOM_EVENT_NAMES,
  KEEPER_DELTA_COUNTERS,
  KEEPER_STREAM_PROTOCOL_ERROR_KINDS,
  KEEPER_TOKEN_COUNTERS,
} from '../lib/keeper-chat-stream-contract'
import type { KeeperChatCustomEventName, KeeperChatStreamEvent, KeeperInterruptSkipped } from '../lib/keeper-chat-stream-contract'
import { isRecord } from '../lib/type-guards'

type SchemaIssue = { path: string; message: string }
type SafeParseSuccess<T> = { success: true; data: T }
type SafeParseFailure = { success: false; error: { issues: SchemaIssue[] } }
type SafeParseResult<T> = SafeParseSuccess<T> | SafeParseFailure

const KEEPER_CHAT_AG_UI_EVENT_TYPES = new Set([
  'RUN_STARTED',
  'RUN_FINISHED',
  'RUN_ERROR',
  'TEXT_MESSAGE_START',
  'TEXT_MESSAGE_CONTENT',
  'TEXT_MESSAGE_END',
  'REASONING_START',
  'REASONING_MESSAGE_START',
  'REASONING_MESSAGE_CONTENT',
  'REASONING_MESSAGE_END',
  'REASONING_END',
  'TOOL_CALL_START',
  'TOOL_CALL_ARGS',
  'TOOL_CALL_END',
  'CUSTOM',
])

const KEEPER_CHAT_CUSTOM_EVENT_NAME_SET: ReadonlySet<string> = new Set(
  KEEPER_CHAT_CUSTOM_EVENT_NAMES,
)

function isKeeperCustomEventName(name: string): name is KeeperChatCustomEventName {
  return KEEPER_CHAT_CUSTOM_EVENT_NAME_SET.has(name)
}
// AG-UI 1.0 gives threadId and runId to RUN_STARTED and RUN_FINISHED only.
// Every other frame masc writes carries them, and its stream fields, in
// metadata.masc (RFC-agui-1-0-conformance D2).
// RUN_STARTED's metadata.masc is the acceptance (KeeperRunAcceptance), not
// the stream fields the other kinds carry there.
const KEEPER_CHAT_AG_UI_RUN_FIELDS = ['type', 'timestamp', 'threadId', 'runId'] as const
const KEEPER_CHAT_AG_UI_FIELDS_BY_TYPE = new Map<string, ReadonlySet<string>>([
  ['RUN_STARTED', new Set([...KEEPER_CHAT_AG_UI_RUN_FIELDS, 'protocolVersion', 'metadata'])],
  ['RUN_FINISHED', new Set([...KEEPER_CHAT_AG_UI_RUN_FIELDS, 'outcome'])],
  ['RUN_ERROR', new Set(['type', 'timestamp', 'message', 'code'])],
  ['TEXT_MESSAGE_START', new Set(['type', 'timestamp', 'messageId', 'role', 'metadata'])],
  ['TEXT_MESSAGE_CONTENT', new Set(['type', 'timestamp', 'messageId', 'delta', 'metadata'])],
  ['TEXT_MESSAGE_END', new Set(['type', 'timestamp', 'messageId', 'metadata'])],
  ['REASONING_START', new Set(['type', 'timestamp', 'messageId', 'metadata'])],
  ['REASONING_MESSAGE_START', new Set(['type', 'timestamp', 'messageId', 'role', 'metadata'])],
  ['REASONING_MESSAGE_CONTENT', new Set(['type', 'timestamp', 'messageId', 'delta', 'metadata'])],
  ['REASONING_MESSAGE_END', new Set(['type', 'timestamp', 'messageId', 'metadata'])],
  ['REASONING_END', new Set(['type', 'timestamp', 'messageId', 'metadata'])],
  ['TOOL_CALL_START', new Set(['type', 'timestamp', 'toolCallId', 'toolCallName', 'metadata'])],
  ['TOOL_CALL_ARGS', new Set(['type', 'timestamp', 'toolCallId', 'delta', 'metadata'])],
  ['TOOL_CALL_END', new Set(['type', 'timestamp', 'toolCallId', 'metadata'])],
  ['CUSTOM', new Set(['type', 'timestamp', 'name', 'value', 'metadata'])],
])
const KEEPER_CHAT_MASC_FRAME_FIELDS = ['threadId', 'runId'] as const
const KEEPER_CHAT_MASC_TOOL_FIELDS = [
  ...KEEPER_CHAT_MASC_FRAME_FIELDS,
  'toolStreamScope',
  'toolCallBlockIndex',
  'providerMessageId',
  'providerToolCallId',
] as const
const KEEPER_CHAT_MASC_REASONING_FIELDS = [
  ...KEEPER_CHAT_MASC_FRAME_FIELDS,
  'reasoningResponse',
  'thinkingBlockIndex',
] as const
const KEEPER_CHAT_MASC_FIELDS_BY_TYPE = new Map<string, ReadonlySet<string>>([
  ['TEXT_MESSAGE_START', new Set(KEEPER_CHAT_MASC_FRAME_FIELDS)],
  ['TEXT_MESSAGE_CONTENT', new Set([...KEEPER_CHAT_MASC_FRAME_FIELDS, 'textResponse'])],
  ['TEXT_MESSAGE_END', new Set(KEEPER_CHAT_MASC_FRAME_FIELDS)],
  ['REASONING_START', new Set(KEEPER_CHAT_MASC_REASONING_FIELDS)],
  ['REASONING_MESSAGE_START', new Set(KEEPER_CHAT_MASC_REASONING_FIELDS)],
  ['REASONING_MESSAGE_CONTENT', new Set(KEEPER_CHAT_MASC_REASONING_FIELDS)],
  ['REASONING_MESSAGE_END', new Set(KEEPER_CHAT_MASC_REASONING_FIELDS)],
  ['REASONING_END', new Set(KEEPER_CHAT_MASC_REASONING_FIELDS)],
  ['TOOL_CALL_START', new Set(KEEPER_CHAT_MASC_TOOL_FIELDS)],
  ['TOOL_CALL_ARGS', new Set(KEEPER_CHAT_MASC_TOOL_FIELDS)],
  ['TOOL_CALL_END', new Set(KEEPER_CHAT_MASC_TOOL_FIELDS)],
  ['CUSTOM', new Set(KEEPER_CHAT_MASC_FRAME_FIELDS)],
])

// A TOOL_CALL frame's toolCallId is the server's id for the occurrence. The
// Dashboard picks the tool row by occurrence and matches approvals, history
// rows and tool outputs by the provider's id, so KeeperChatStreamEvent's
// toolCallId is the provider's (RFC-agui-1-0-conformance D2).
const KEEPER_CHAT_MASC_EVENT_FIELD = new Map<string, string>([['providerToolCallId', 'toolCallId']])

/** A frame with the fields masc keeps in metadata.masc brought up beside the
 *  AG-UI ones: the shape of KeeperChatStreamEvent, which the stream readers
 *  use. The fields are read from metadata.masc only, so a copy at the top of
 *  the frame (the shape before AG-UI 1.0) is dropped, not read. A TOOL_CALL
 *  frame's providerToolCallId comes up as toolCallId in place of the
 *  server's. */
export function keeperChatEventFields(frame: Record<string, unknown>): Record<string, unknown> {
  const mascFields = typeof frame.type === 'string' ? KEEPER_CHAT_MASC_FIELDS_BY_TYPE.get(frame.type) : undefined
  if (!mascFields) return frame
  const { metadata, ...fields } = frame
  const masc = isRecord(metadata) && isRecord(metadata.masc) ? metadata.masc : {}
  for (const key of mascFields) {
    const eventField = KEEPER_CHAT_MASC_EVENT_FIELD.get(key) ?? key
    delete fields[key]
    delete fields[eventField]
    if (Object.prototype.hasOwnProperty.call(masc, key)) fields[eventField] = masc[key]
  }
  return fields
}

function ok<T>(data: T): SafeParseSuccess<T> {
  return { success: true, data }
}

function fail<T = never>(path: string, message: string): SafeParseResult<T> {
  return { success: false, error: { issues: [{ path, message }] } }
}

const KEEPER_STREAM_PROTOCOL_ERROR_KIND_SET: ReadonlySet<string> = new Set<string>(
  KEEPER_STREAM_PROTOCOL_ERROR_KINDS,
)
const KEEPER_TURN_OUTCOMES = new Set([
  'visible_reply',
  'continuation_checkpoint',
  'input_restart',
  'external_effect_completed',
  'external_effect_pending',
  'handed_to_next_turn',
  'no_visible_reply',
])

function exactCustomObject(
  value: unknown,
  name: string,
  allowedFields: readonly string[],
  path = 'ag_ui_event.value',
): SafeParseResult<Record<string, unknown>> {
  if (!isRecord(value)) {
    return fail(path, `Expected ${name} object payload`)
  }
  const allowed = new Set(allowedFields)
  const unknown = Object.keys(value).find(key => !allowed.has(key))
  return unknown !== undefined
    ? fail(`${path}.${unknown}`, `Unexpected ${name} payload field`)
    : ok(value)
}

function requiredString(
  value: Record<string, unknown>,
  field: string,
  allowBlank = false,
): SafeParseResult<true> {
  return typeof value[field] === 'string' && (allowBlank || value[field].trim() !== '')
    ? ok(true)
    : fail(`ag_ui_event.value.${field}`, `Expected non-empty ${field}`)
}

function requiredInteger(
  value: Record<string, unknown>,
  field: string,
  minimum = 0,
  path = 'ag_ui_event.value',
): SafeParseResult<true> {
  const fieldValue = value[field]
  return typeof fieldValue === 'number'
    && Number.isSafeInteger(fieldValue)
    && fieldValue >= minimum
    ? ok(true)
    : fail(`${path}.${field}`, `Expected ${field} integer >= ${minimum}`)
}

function validateResponseOwner(value: unknown): SafeParseResult<true> {
  const owner = exactCustomObject(value, 'response', ['content_generation', 'stream_scope'])
  if (!owner.success) return owner
  const generation = requiredInteger(owner.data, 'content_generation')
  return generation.success ? requiredInteger(owner.data, 'stream_scope') : generation
}

function optionalString(
  value: Record<string, unknown>,
  field: string,
): SafeParseResult<true> {
  return value[field] === undefined || (typeof value[field] === 'string' && value[field].trim() !== '')
    ? ok(true)
    : fail(`ag_ui_event.value.${field}`, `Expected non-empty optional ${field}`)
}

function optionalText(
  value: Record<string, unknown>,
  field: string,
): SafeParseResult<true> {
  return value[field] === undefined || typeof value[field] === 'string'
    ? ok(true)
    : fail(`ag_ui_event.value.${field}`, `Expected optional string ${field}`)
}

function validateToolStreamOccurrence(
  value: Record<string, unknown>,
  path: string,
): SafeParseResult<true> {
  for (const field of ['toolStreamScope', 'toolCallBlockIndex'] as const) {
    const fieldValue = value[field]
    if (
      typeof fieldValue !== 'number'
      || !Number.isSafeInteger(fieldValue)
      || fieldValue < 0
    ) {
      return fail(`${path}.${field}`, `Expected ${field} non-negative integer`)
    }
  }
  for (const field of ['providerMessageId', 'providerToolCallId', 'toolCallId'] as const) {
    const fieldValue = value[field]
    if (
      fieldValue !== undefined
      && (typeof fieldValue !== 'string' || fieldValue.trim() === '')
    ) {
      return fail(`${path}.${field}`, `Expected non-empty optional ${field}`)
    }
  }
  return ok(true)
}

// Every TOOL_CALL frame names its call by the server's toolCallId and its
// occurrence in metadata.masc.
function validateToolCallFrame(
  frame: Record<string, unknown>,
  masc: Record<string, unknown>,
  path: string,
): SafeParseResult<true> {
  if (typeof frame.toolCallId !== 'string' || frame.toolCallId.trim() === '') {
    return fail('ag_ui_event.toolCallId', 'Expected non-empty AG-UI toolCallId')
  }
  return validateToolStreamOccurrence(masc, path)
}

// Every REASONING frame names its reasoning message, and in metadata.masc the
// provider response and the thinking block the message belongs to.
function validateReasoningFrame(
  frame: Record<string, unknown>,
  masc: Record<string, unknown>,
  path: string,
): SafeParseResult<true> {
  if (typeof frame.messageId !== 'string' || frame.messageId.trim() === '') {
    return fail('ag_ui_event.messageId', 'Expected non-empty AG-UI messageId')
  }
  const response = exactCustomObject(
    masc.reasoningResponse,
    'reasoningResponse',
    ['content_generation', 'stream_scope'],
    `${path}.reasoningResponse`,
  )
  if (!response.success) return response
  for (const [record, field, fieldPath] of [
    [response.data, 'content_generation', `${path}.reasoningResponse.content_generation`],
    [response.data, 'stream_scope', `${path}.reasoningResponse.stream_scope`],
    [masc, 'thinkingBlockIndex', `${path}.thinkingBlockIndex`],
  ] as const) {
    const fieldValue = record[field]
    if (typeof fieldValue !== 'number' || !Number.isSafeInteger(fieldValue) || fieldValue < 0) {
      return fail(fieldPath, `Expected ${field} non-negative integer`)
    }
  }
  return ok(true)
}

function validateQuarantinedToolOccurrence(value: unknown): SafeParseResult<true> {
  const path = 'ag_ui_event.value.quarantined_occurrence'
  const occurrence = exactCustomObject(
    value,
    'quarantined_occurrence',
    ['toolStreamScope', 'toolCallBlockIndex', 'providerMessageId'],
    path,
  )
  if (!occurrence.success) return occurrence
  return validateToolStreamOccurrence(occurrence.data, path)
}

const usageCounters = [...KEEPER_TOKEN_COUNTERS, 'total_tokens']
const usageFields = [...usageCounters, 'cost_usd']
const deltaFields = [
  ...KEEPER_DELTA_COUNTERS, 'cache_snapshot', 'cache_write_lifetime', 'cache_write_breakdown', 'cost_usd',
]
const breakdownFields = [...KEEPER_CACHE_WRITE_BUCKETS, 'rejected_fields']
const usagePath = 'ag_ui_event.value.usage'

function validateUsage(value: unknown): SafeParseResult<true> {
  const result = exactCustomObject(value, 'usage', usageFields, usagePath)
  if (!result.success) return result
  for (const field of usageCounters) {
    const valid = requiredInteger(result.data, field, 0, usagePath)
    if (!valid.success) return valid
  }
  return result.data.cost_usd === undefined
    || (typeof result.data.cost_usd === 'number' && Number.isFinite(result.data.cost_usd))
    ? ok(true)
    : fail('ag_ui_event.value.usage.cost_usd', 'Expected finite cost_usd')
}

function validateCacheWriteBreakdown(value: unknown): SafeParseResult<true> {
  const path = `${usagePath}.cache_write_breakdown`
  const result = exactCustomObject(value, 'cache write breakdown', breakdownFields, path)
  if (!result.success) return result
  for (const field of KEEPER_CACHE_WRITE_BUCKETS) {
    const valid = requiredInteger(result.data, field, 0, path)
    if (!valid.success) return valid
  }
  const rejected = result.data.rejected_fields
  if (rejected === undefined) return ok(true)
  return Array.isArray(rejected) && rejected.every(field =>
    Array.isArray(field) && field.length === 1 && KEEPER_CACHE_WRITE_FIELDS.some(tag => field[0] === tag))
    ? ok(true)
    : fail(`${path}.rejected_fields`, 'Expected cache write field variants')
}

function validateDeltaUsage(value: unknown): SafeParseResult<true> {
  const result = exactCustomObject(value, 'usage', deltaFields, usagePath)
  if (!result.success) return result
  for (const field of KEEPER_DELTA_COUNTERS) {
    if (result.data[field] === undefined) continue
    const valid = requiredInteger(result.data, field, 0, usagePath)
    if (!valid.success) return valid
  }
  const { cache_snapshot, cache_write_lifetime, cache_write_breakdown } = result.data
  if (cache_snapshot !== undefined && typeof cache_snapshot !== 'boolean') {
    return fail(`${usagePath}.cache_snapshot`, 'Expected a boolean')
  }
  if (cache_write_lifetime !== undefined && !KEEPER_CACHE_WRITE_LIFETIMES.some(ttl => ttl === cache_write_lifetime)) {
    return fail(`${usagePath}.cache_write_lifetime`, 'Expected a cache write lifetime')
  }
  if (cache_write_breakdown !== undefined) {
    const valid = validateCacheWriteBreakdown(cache_write_breakdown)
    if (!valid.success) return valid
  }
  return result.data.cost_usd === undefined
    || (typeof result.data.cost_usd === 'number' && Number.isFinite(result.data.cost_usd)
      && result.data.cost_usd >= 0)
    ? ok(true)
    : fail('ag_ui_event.value.usage.cost_usd', 'Expected finite nonnegative cost_usd')
}

function validateNativeToolObservation(value: Record<string, unknown>): SafeParseResult<true> {
  const occurrence = validateToolStreamOccurrence(value, 'ag_ui_event.value')
  if (!occurrence.success) return occurrence
  for (const field of ['providerMessageId', 'toolCallId', 'toolCallName']) {
    if (!Object.prototype.hasOwnProperty.call(value, field)) continue
    const valid = requiredString(value, field)
    if (!valid.success) return valid
  }
  return ok(true)
}

function validateNativeToolCompletion(payload: unknown): SafeParseResult<true> {
  const path = 'ag_ui_event.value.completion'
  if (!isRecord(payload)) return fail(path, 'Expected native completion object')
  let fields: readonly string[]
  switch (payload.kind) {
    case 'end_observed':
    case 'completion_reported':
    case 'error_reported':
    case 'decline_reported':
      fields = ['kind', 'exit_code']
      break
    case 'result_received':
      fields = ['kind', 'exit_code', 'is_error']
      if (payload.is_error !== null && typeof payload.is_error !== 'boolean') {
        return fail(`${path}.is_error`, 'Expected reported native error boolean or null')
      }
      break
    case 'unrecognized_status':
      fields = ['kind', 'exit_code', 'status']
      if (typeof payload.status !== 'string') {
        return fail(`${path}.status`, 'Expected original native status string')
      }
      break
    case 'completion_unrecorded':
      // An end whose record kept no completion: nothing is known of the
      // provider's status, so there is no exit code either.
      fields = ['kind', 'exit_code']
      if (payload.exit_code !== null) {
        return fail(`${path}.exit_code`, 'Expected no exit code for an unrecorded native completion')
      }
      break
    default:
      return fail(`${path}.kind`, 'Expected typed native completion kind')
  }
  const object = exactCustomObject(payload, 'native completion', fields, path)
  if (!object.success) return object
  // Unlike byte counts, a process exit status may be negative. Preserve the
  // provider fact without interpreting zero, completion, or missing as success.
  return payload.exit_code === null
    || (typeof payload.exit_code === 'number' && Number.isSafeInteger(payload.exit_code))
    ? ok(true)
    : fail(`${path}.exit_code`, 'Expected native exit code integer or null')
}

function isNonblankNativeRetryString(value: unknown): value is string {
  if (typeof value !== 'string') return false
  // Runtime_native_tools owns this predicate: OCaml String.trim removes these
  // ASCII characters. ECMAScript trim removes additional Unicode content and
  // would discard metadata already emitted by the canonical server codec.
  for (const character of value) {
    switch (character) {
      case ' ': case '\t': case '\n': case '\r': case '\f': break
      default: return true
    }
  }
  return false
}

function validateNativeToolProgress(payload: unknown): SafeParseResult<true> {
  const path = 'ag_ui_event.value.progress'
  if (!isRecord(payload)) return fail(path, 'Expected native progress object')
  switch (payload.kind) {
    case 'retry_reported':
    case 'retry_cleared': {
      const fields = ['kind', 'agent_id', 'subagent_type']
      if (payload.kind === 'retry_reported') fields.push('attempt', 'max_retries', 'retry_delay_ms', 'error_status', 'error_category')
      const object = exactCustomObject(payload, 'native retry observation', fields, path)
      if (!object.success) return object
      for (const field of ['agent_id', 'subagent_type']) {
        const value = payload[field]
        if (!isNonblankNativeRetryString(value))
          return fail(`${path}.${field}`, 'Expected nonblank native retry identity')
      }
      if (payload.kind === 'retry_reported') {
        for (const field of ['attempt', 'max_retries', 'retry_delay_ms']) {
          const value = payload[field]
          if (typeof value !== 'number' || !Number.isSafeInteger(value))
            return fail(`${path}.${field}`, 'Expected native retry safe integer')
        }
        if (payload.error_status !== null
          && (typeof payload.error_status !== 'number' || !Number.isSafeInteger(payload.error_status)))
          return fail(`${path}.error_status`, 'Expected native retry status integer or null')
        if (!isNonblankNativeRetryString(payload.error_category))
          return fail(`${path}.error_category`, 'Expected native retry error category')
      }
      return ok(true)
    }
    case 'output_observed': {
      const object = exactCustomObject(payload, 'native output observation', ['kind', 'byte_count'], path)
      if (!object.success) return object
      return typeof payload.byte_count === 'number'
        && Number.isSafeInteger(payload.byte_count) && payload.byte_count > 0
        ? ok(true)
        : fail(`${path}.byte_count`, 'Expected positive native output byte count')
    }
    case 'heartbeat_reported': {
      const object = exactCustomObject(payload, 'native heartbeat', ['kind', 'elapsed_seconds'], path)
      if (!object.success) return object
      return typeof payload.elapsed_seconds === 'number'
        && Number.isSafeInteger(payload.elapsed_seconds) && payload.elapsed_seconds >= 0
        ? ok(true)
        : fail(`${path}.elapsed_seconds`, 'Expected nonnegative provider elapsed seconds')
    }
    case 'message_reported': {
      const object = exactCustomObject(payload, 'native progress message', ['kind', 'message'], path)
      if (!object.success) return object
      // Empty messages are valid observations under the OCaml codec too.
      return typeof payload.message === 'string'
        ? ok(true)
        : fail(`${path}.message`, 'Expected native progress message string')
    }
    default:
      return fail(`${path}.kind`, 'Expected typed native progress kind')
  }
}

function validateKeeperCustomPayload(
  name: KeeperChatCustomEventName,
  payload: unknown,
): SafeParseResult<true> {
  if ([
    'masc.KEEPER_CONNECTED',
    'masc.KEEPER_STREAM_PING',
  ].includes(name)) {
    return payload === null
      ? ok(true)
      : fail('ag_ui_event.value', `Expected null ${name} payload`)
  }

  if (name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED' && payload === null) {
    return ok(true)
  }

  if (name === 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED') {
    // The payload carries the delivery target of the completed surface post
    // (#28374).
    const object = exactCustomObject(payload, name, ['target'])
    if (!object.success) return object
    const target = object.data.target
    if (!isRecord(target)) {
      return fail('ag_ui_event.value.target', `Expected ${name} target object`)
    }
    const targetObject = exactCustomObject(target, name, [
      'kind',
      'channel_id',
      'thread_ts',
    ])
    if (!targetObject.success) return targetObject
    const kind = target.kind
    if (kind === 'dashboard') return ok(true)
    if (kind !== 'discord' && kind !== 'slack') {
      return fail('ag_ui_event.value.target.kind', `Unknown ${name} target kind`)
    }
    return requiredString(targetObject.data, 'channel_id')
  }

  // Total over the event names, so a name added to the contract without a
  // field list stops the build. It used to fall back to an empty list, which
  // made every field the producer sent read as an unexpected one: three
  // events reached main that way and the stream failed with a message about
  // a payload field rather than about the missing contract.
  //
  // The three answered above are listed with the fields they carry, so the
  // record stays a statement about the wire rather than about this function.
  const allowedFields: Record<KeeperChatCustomEventName, readonly string[]> = {
    'masc.KEEPER_CONNECTED': [],
    'masc.KEEPER_RUNTIME_ATTEMPT_STARTED': ['runtime_id', 'attempt_index'],
    'masc.KEEPER_PROVIDER_RETRY': ['attempt', 'retry'],
    'masc.KEEPER_STREAM_MESSAGE_STOP': ['content_generation', 'stream_scope'],
    'masc.KEEPER_STREAM_PING': [],
    'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED': ['target'],
    'masc.KEEPER_TURN_STARTED': [],
    'masc.KEEPER_TURN_FINISHED': [],
    'masc.KEEPER_TURN_FAILED': ['message', 'code'],
    'masc.KEEPER_CHAT_BATCH_BOUND': ['operation_id', 'execution_id'],
    'masc.KEEPER_TOOL_APPROVAL_REQUESTED': [
      'approval_id',
      'tool_call_id',
      'tool_call_name',
      'args',
      'question',
      'because',
    ],
    'masc.KEEPER_TOOL_APPROVAL_SETTLED': ['approval_id', 'tool_call_id', 'outcome'],
    'masc.KEEPER_STREAM_MESSAGE_START': ['content_generation', 'stream_scope', 'provider_message_id', 'model', 'usage'],
    'masc.KEEPER_STREAM_MESSAGE_DELTA': ['content_generation', 'stream_scope', 'stop_reason', 'usage'],
    'masc.KEEPER_CONTENT_BLOCK_START': ['index', 'content_type', 'tool_call_id', 'tool_call_name'],
    'masc.KEEPER_CONTENT_BLOCK_STOP': ['index'],
    'masc.KEEPER_NATIVE_TOOL_START': [
      'toolStreamScope', 'toolCallBlockIndex', 'providerMessageId', 'toolCallId', 'toolCallName',
    ],
    'masc.KEEPER_NATIVE_TOOL_END': [
      'toolStreamScope', 'toolCallBlockIndex', 'providerMessageId', 'toolCallId', 'toolCallName', 'completion',
    ],
    'masc.KEEPER_NATIVE_TOOL_PROGRESS': [
      'toolStreamScope', 'toolCallBlockIndex', 'providerMessageId', 'toolCallId', 'toolCallName', 'progress',
    ],
    'masc.KEEPER_MODEL_CONTENT_ACTIVITY': [
      'generation', 'stream_scope', 'block_index', 'provider_message_id', 'channel', 'state',
    ],
    'masc.KEEPER_THINKING_SNAPSHOT': ['index', 'snapshot', 'response'],
    'masc.KEEPER_THINKING_SIGNATURE_DELTA': ['index', 'signature_bytes'],
    'masc.KEEPER_ATTACHMENT': [
      'attachment_id',
      'id',
      'sha256',
      'url',
      'mime_type',
      'kind',
      'bytes',
      'width',
      'height',
      'filename',
      'origin',
      'created_at_unix',
      'retention',
      'caption',
      'block_index',
      'tool_call_id',
      'role',
      'response',
    ],
    'masc.KEEPER_MEDIA_DELTA': ['index', 'media_type', 'source_type', 'media_ref', 'response'],
    'masc.KEEPER_STREAM_PROTOCOL_ERROR': [
      'kind',
      'index',
      'tool_call_id',
      'event_type',
      'reason',
      'raw_bytes',
      'quarantined_occurrence',
    ],
    'masc.KEEPER_CONTINUATION_CHECKPOINT': ['message', 'request_id'],
    'masc.KEEPER_REPLY_DETAILS': ['reply', 'turn_outcome', 'turn_ref', 'terminal_stream_scope'],
    'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED': ['deliveryKey', 'executionId', 'ordinal'],
    'masc.KEEPER_TOOL_CALL_ADMITTED': [
      'toolStreamScope', 'toolCallBlockIndex', 'providerMessageId',
      'toolCallId', 'providerToolName', 'toolCallName',
    ],
    'masc.KEEPER_TOOL_CALL_ARGS_REPLACED': [
      'threadId', 'runId', 'toolStreamScope', 'toolCallBlockIndex', 'providerMessageId',
      'providerToolCallId', 'toolCallId', 'snapshot',
    ],
    'masc.KEEPER_TOOL_RESULT_READY': [
      'toolStreamScope',
      'toolCallBlockIndex',
      'providerMessageId',
      'toolCallId',
      'executionId',
      'isError',
    ],
  }
  const object = exactCustomObject(payload, name, allowedFields[name])
  if (!object.success) return object
  const value = object.data

  switch (name) {
    case 'masc.KEEPER_NATIVE_TOOL_START':
      return validateNativeToolObservation(value)
    case 'masc.KEEPER_NATIVE_TOOL_END': {
      const observation = validateNativeToolObservation(value)
      if (!observation.success) return observation
      return Object.prototype.hasOwnProperty.call(value, 'completion')
        ? validateNativeToolCompletion(value.completion)
        : ok(true)
    }
    case 'masc.KEEPER_NATIVE_TOOL_PROGRESS': {
      const observation = validateNativeToolObservation(value)
      return observation.success ? validateNativeToolProgress(value.progress) : observation
    }
    case 'masc.KEEPER_STREAM_MESSAGE_START': {
      const generation = requiredInteger(value, 'content_generation')
      if (!generation.success) return generation
      const scope = requiredInteger(value, 'stream_scope')
      if (!scope.success) return scope
      const provider = requiredString(value, 'provider_message_id', true)
      if (!provider.success) return provider
      const model = requiredString(value, 'model', true)
      if (!model.success) return model
      return value.usage === undefined ? ok(true) : validateUsage(value.usage)
    }
    case 'masc.KEEPER_STREAM_MESSAGE_DELTA': {
      const generation = requiredInteger(value, 'content_generation', 0)
      if (!generation.success) return generation
      const scope = requiredInteger(value, 'stream_scope')
      if (!scope.success) return scope
      const stopReason = optionalString(value, 'stop_reason')
      if (!stopReason.success) return stopReason
      return value.usage === undefined ? ok(true) : validateDeltaUsage(value.usage)
    }
    case 'masc.KEEPER_CONTENT_BLOCK_START': {
      const index = requiredInteger(value, 'index')
      if (!index.success) return index
      const contentType = requiredString(value, 'content_type')
      if (!contentType.success) return contentType
      const toolId = optionalString(value, 'tool_call_id')
      return toolId.success ? optionalString(value, 'tool_call_name') : toolId
    }
    case 'masc.KEEPER_CONTENT_BLOCK_STOP':
      return requiredInteger(value, 'index')
    case 'masc.KEEPER_MODEL_CONTENT_ACTIVITY': {
      for (const field of ['generation', 'stream_scope', 'block_index']) {
        const valid = requiredInteger(value, field)
        if (!valid.success) return valid
      }
      if (Object.prototype.hasOwnProperty.call(value, 'provider_message_id')) {
        const provider = requiredString(value, 'provider_message_id')
        if (!provider.success) return provider
      }
      if (value.channel !== 'text' && value.channel !== 'thinking') {
        return fail('ag_ui_event.value.channel', 'Expected text or thinking content channel')
      }
      return value.state === 'observed' || value.state === 'ended'
        ? ok(true)
        : fail('ag_ui_event.value.state', 'Expected observed or ended content state')
    }
    case 'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED': {
      const ownership = decodeKeeperChatDeliveryProvenance(value.deliveryKey, { kind: 'terminal_result' })
      if (ownership.status !== 'valid') return fail('ag_ui_event.value.deliveryKey', 'Expected exact tool delivery identity')
      const execution = requiredString(value, 'executionId')
      return execution.success ? requiredInteger(value, 'ordinal') : execution
    }
    case 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED': {
      const occurrence = validateToolStreamOccurrence(value, 'ag_ui_event.value')
      if (!occurrence.success) return occurrence
      const threadId = requiredString(value, 'threadId')
      if (!threadId.success) return threadId
      const toolCallId = requiredString(value, 'toolCallId')
      if (!toolCallId.success) return toolCallId
      return typeof value.snapshot === 'string'
        ? ok(true)
        : fail('ag_ui_event.value.snapshot', 'Expected the replacing arguments text')
    }
    case 'masc.KEEPER_TOOL_CALL_ADMITTED': {
      const occurrence = validateToolStreamOccurrence(value, 'ag_ui_event.value')
      if (!occurrence.success) return occurrence
      const providerName = requiredString(value, 'providerToolName')
      return providerName.success ? requiredString(value, 'toolCallName') : providerName
    }
    case 'masc.KEEPER_TOOL_RESULT_READY': {
      const occurrence = validateToolStreamOccurrence(value, 'ag_ui_event.value')
      if (!occurrence.success) return occurrence
      const execId = requiredString(value, 'executionId')
      if (!execId.success) return execId
      if (value.isError !== undefined && typeof value.isError !== 'boolean') {
        return fail('ag_ui_event.value.isError', 'Expected boolean')
      }
      return ok(true)
    }
    case 'masc.KEEPER_TOOL_APPROVAL_REQUESTED': {
      const approvalId = requiredString(value, 'approval_id')
      if (!approvalId.success) return approvalId
      const toolCallId = requiredString(value, 'tool_call_id')
      if (!toolCallId.success) return toolCallId
      const toolCallName = requiredString(value, 'tool_call_name')
      if (!toolCallName.success) return toolCallName
      const args = requiredString(value, 'args')
      if (!args.success) return args
      const question = requiredString(value, 'question')
      return question.success ? optionalText(value, 'because') : question
    }
    case 'masc.KEEPER_TOOL_APPROVAL_SETTLED': {
      const approvalId = requiredString(value, 'approval_id')
      if (!approvalId.success) return approvalId
      const toolCallId = requiredString(value, 'tool_call_id')
      if (!toolCallId.success) return toolCallId
      return requiredString(value, 'outcome')
    }
    case 'masc.KEEPER_CHAT_BATCH_BOUND': {
      const operationId = requiredString(value, 'operation_id')
      return operationId.success ? requiredString(value, 'execution_id') : operationId
    }
    case 'masc.KEEPER_TURN_STARTED':
    case 'masc.KEEPER_TURN_FINISHED':
      return ok(true)
    case 'masc.KEEPER_TURN_FAILED': {
      const message = requiredString(value, 'message')
      return message.success ? requiredString(value, 'code') : message
    }
    case 'masc.KEEPER_STREAM_MESSAGE_STOP': {
      const generation = requiredInteger(value, 'content_generation', 0)
      return generation.success ? requiredInteger(value, 'stream_scope', 0) : generation
    }
    case 'masc.KEEPER_CONNECTED':
    case 'masc.KEEPER_STREAM_PING':
      // Answered above, before the field map: these carry a null payload.
      // Listed so the switch stays total. The nested-shape event is narrowed
      // out of the union by its own early return and cannot appear here.
      return ok(true)
    case 'masc.KEEPER_PROVIDER_RETRY': {
      const attempt = exactCustomObject(value.attempt, 'attempt', ['routing_run_id', 'runtime_id', 'lane_attempt_index'])
      if (!attempt.success) return attempt
      for (const key of ['routing_run_id', 'runtime_id']) {
        const field = requiredString(attempt.data, key)
        if (!field.success) return field
      }
      const index = requiredInteger(attempt.data, 'lane_attempt_index', 0)
      if (!index.success) return index
      const retry = exactCustomObject(value.retry, 'retry', ['observation_id', 'attempt', 'max_retries', 'retry_delay_ms', 'error_status'])
      if (!retry.success) return retry
      const id = requiredString(retry.data, 'observation_id')
      if (!id.success) return id
      for (const key of ['attempt', 'max_retries', 'retry_delay_ms']) {
        const field = requiredInteger(retry.data, key, 0)
        if (!field.success) return field
      }
      return retry.data.error_status === null ? ok(true) : requiredInteger(retry.data, 'error_status', 0)
    }
    case 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED': {
      const runtimeId = optionalString(value, 'runtime_id')
      if (!runtimeId.success) return runtimeId
      return value.attempt_index === undefined ? ok(true) : requiredInteger(value, 'attempt_index', 0)
    }
    case 'masc.KEEPER_THINKING_SNAPSHOT': {
      const owner = validateResponseOwner(value.response)
      if (!owner.success) return owner
      const index = requiredInteger(value, 'index')
      return index.success ? requiredString(value, 'snapshot', true) : index
    }
    case 'masc.KEEPER_THINKING_SIGNATURE_DELTA': {
      const index = requiredInteger(value, 'index')
      return index.success ? requiredInteger(value, 'signature_bytes') : index
    }
    case 'masc.KEEPER_ATTACHMENT': {
      if (value.response !== undefined) {
        const owner = validateResponseOwner(value.response)
        if (!owner.success) return owner
      }
      for (const field of ['attachment_id', 'url', 'mime_type']) {
        const valid = requiredString(value, field)
        if (!valid.success) return valid
      }
      if (
        value.created_at_unix !== undefined
        && (typeof value.created_at_unix !== 'number'
          || !Number.isFinite(value.created_at_unix)
          || value.created_at_unix < 0)
      ) {
        return fail('ag_ui_event.value.created_at_unix', 'Expected non-negative finite created_at_unix')
      }
      if (value.retention !== undefined) {
        const validRetention = requiredString(value, 'retention')
        if (!validRetention.success) return validRetention
      }
      return value.kind === 'image'
        || value.kind === 'audio'
        || value.kind === 'video'
        || value.kind === 'document'
        ? ok(true)
        : fail('ag_ui_event.value.kind', 'Expected typed attachment kind')
    }
    case 'masc.KEEPER_MEDIA_DELTA': {
      const owner = validateResponseOwner(value.response)
      if (!owner.success) return owner
      const index = requiredInteger(value, 'index')
      if (!index.success) return index
      for (const field of ['media_type', 'media_ref']) {
        const valid = requiredString(value, field)
        if (!valid.success) return valid
      }
      return value.source_type === 'base64'
        || value.source_type === 'url'
        || value.source_type === 'file_id'
        ? ok(true)
        : fail('ag_ui_event.value.source_type', 'Expected typed media source')
    }
    case 'masc.KEEPER_STREAM_PROTOCOL_ERROR': {
      if (typeof value.kind !== 'string' || !KEEPER_STREAM_PROTOCOL_ERROR_KIND_SET.has(value.kind)) {
        return fail('ag_ui_event.value.kind', 'Expected typed stream protocol error kind')
      }
      for (const field of ['tool_call_id', 'event_type', 'reason']) {
        const valid = optionalString(value, field)
        if (!valid.success) return valid
      }
      if (value.index !== undefined) {
        const index = requiredInteger(value, 'index')
        if (!index.success) return index
      }
      if (value.raw_bytes !== undefined) {
        const rawBytes = requiredInteger(value, 'raw_bytes')
        if (!rawBytes.success) return rawBytes
      }
      return value.quarantined_occurrence === undefined
        ? ok(true)
        : validateQuarantinedToolOccurrence(value.quarantined_occurrence)
    }
    case 'masc.KEEPER_CONTINUATION_CHECKPOINT': {
      // The server sends an empty message on every checkpoint turn.
      const message = requiredString(value, 'message', true)
      return message.success ? optionalString(value, 'request_id') : message
    }
    case 'masc.KEEPER_REPLY_DETAILS': {
      if (typeof value.reply !== 'string') {
        return fail('ag_ui_event.value.reply', 'Expected reply string')
      }
      const turnRef = requiredString(value, 'turn_ref')
      if (!turnRef.success) return turnRef
      const turnOutcome =
        typeof value.turn_outcome === 'string' && KEEPER_TURN_OUTCOMES.has(value.turn_outcome)
      if (!turnOutcome) {
        return fail('ag_ui_event.value.turn_outcome', 'Expected typed Keeper turn outcome')
      }
      // Optional and key-omitted when absent: the server projector appends it
      // with json_opt (None -> []). Same contract as the OCaml decoder's
      // optional_stream_scope: absent ok, nonnegative integer ok, everything
      // else (including null and negative) rejected.
      const scope = value.terminal_stream_scope
      if (scope === undefined) return ok(true)
      return typeof scope === 'number' && Number.isSafeInteger(scope) && scope >= 0
        ? ok(true)
        : fail(
            'ag_ui_event.value.terminal_stream_scope',
            'Expected terminal_stream_scope integer >= 0',
          )
    }
  }
  // The name reached here from the contract list, so a missing branch is a gap
  // in this function, not an unsupported event. Typed as never so adding a name
  // to the contract without a branch stops the build instead of failing a live
  // turn with a message about the name being unsupported.
  const unhandled: never = name
  return fail('ag_ui_event.name', `No payload contract for ${String(unhandled)}`)
}

const KEEPER_OPERATION_STATES: ReadonlySet<string> = new Set(['Queued', 'Running', 'Succeeded', 'Failed', 'Cancelled'])
const RUN_ACCEPTANCE_PATH = 'ag_ui_event.metadata.masc'

/** RUN_STARTED.metadata on a Keeper chat response: { masc: KeeperRunAcceptance }. */
function validateRunStartedMetadata(metadata: unknown): SafeParseResult<true> {
  const outer = exactCustomObject(metadata, 'metadata', ['masc'], 'ag_ui_event.metadata')
  if (!outer.success) return outer
  const acceptance = exactCustomObject(
    outer.data.masc, 'acceptance', ['operationId', 'state', 'queuedCount', 'interactive'], RUN_ACCEPTANCE_PATH,
  )
  if (!acceptance.success) return acceptance
  const { operationId, state, queuedCount, interactive } = acceptance.data
  if (typeof operationId !== 'string' || operationId.trim() === '') {
    return fail(`${RUN_ACCEPTANCE_PATH}.operationId`, 'Expected non-empty operationId')
  }
  if (typeof state !== 'string' || !KEEPER_OPERATION_STATES.has(state)) {
    return fail(`${RUN_ACCEPTANCE_PATH}.state`, 'Expected a Keeper operation state')
  }
  if (typeof queuedCount !== 'number' || !Number.isSafeInteger(queuedCount) || queuedCount < 0) {
    return fail(`${RUN_ACCEPTANCE_PATH}.queuedCount`, 'Expected queuedCount integer >= 0')
  }
  return interactive === undefined ? ok(true) : validateInteractiveReceipt(interactive, operationId)
}

const KEEPER_INTERRUPT_SKIPPED: ReadonlySet<string> = new Set<KeeperInterruptSkipped>([
  'not_current', 'settling', 'maintenance_running', 'held_by_autonomous_turn',
])

function validateInteractiveReceipt(raw: unknown, operationId: string): SafeParseResult<true> {
  const path = `${RUN_ACCEPTANCE_PATH}.interactive`
  const receipt = exactCustomObject(
    raw, 'interactive',
    ['outcome', 'chatControlToken', 'signalled', 'resumed', 'interruptError', 'interruptSkipped'], path,
  )
  if (!receipt.success) return receipt
  const { outcome, chatControlToken, signalled, resumed, interruptError, interruptSkipped } = receipt.data
  if (outcome !== 'applied' && outcome !== 'stale_control' && outcome !== 'paused' && outcome !== 'replayed') {
    return fail(`${path}.outcome`, 'Unknown interactive admission outcome')
  }
  if (typeof chatControlToken !== 'string' || chatControlToken.trim() === '') {
    return fail(`${path}.chatControlToken`, 'Expected non-empty chatControlToken')
  }
  if (typeof signalled !== 'boolean' || typeof resumed !== 'boolean') {
    return fail(path, 'Invalid interactive control receipt')
  }
  if (outcome !== 'applied' && (signalled || resumed || interruptError !== undefined || interruptSkipped !== undefined)) {
    return fail(path, 'Inactive admission cannot report control effects')
  }
  if (interruptSkipped !== undefined) {
    if (typeof interruptSkipped !== 'string' || !KEEPER_INTERRUPT_SKIPPED.has(interruptSkipped)) {
      return fail(`${path}.interruptSkipped`, 'Unknown interrupt skip reason')
    }
    if (signalled || interruptError !== undefined) {
      return fail(path, 'A skipped interrupt cannot also be signalled or failed')
    }
  }
  if (interruptError === undefined) return ok(true)
  const error = exactCustomObject(interruptError, 'interruptError', ['message', 'code', 'incidentId'], `${path}.interruptError`)
  if (!error.success) return error
  if (typeof error.data.message !== 'string' || error.data.message.trim() === '') {
    return fail(`${path}.interruptError.message`, 'Expected non-empty interrupt error message')
  }
  // Keeper_chat_public_error: the interrupt's failure is its operation's incident.
  return error.data.code === 'interrupt_failed' && error.data.incidentId === operationId
    ? ok(true)
    : fail(`${path}.interruptError`, 'Interrupt failure requires its code and incident identity')
}

function validateKeeperChatAgUiEvent(value: Record<string, unknown>): SafeParseResult<true> {
  if (
    typeof value.type !== 'string'
    || !KEEPER_CHAT_AG_UI_EVENT_TYPES.has(value.type)
  ) {
    return fail('ag_ui_event.type', 'Expected a supported AG-UI event type')
  }
  const allowedFields = KEEPER_CHAT_AG_UI_FIELDS_BY_TYPE.get(value.type)
  const unknown = Object.keys(value).find(key => !allowedFields?.has(key))
  if (unknown) return fail(`ag_ui_event.${unknown}`, `Unexpected ${value.type} event field`)
  // AG-UI 1.0 BaseEvent: whole milliseconds since the Unix epoch.
  if (typeof value.timestamp !== 'number' || !Number.isSafeInteger(value.timestamp)) {
    return fail('ag_ui_event.timestamp', 'Expected AG-UI timestamp in whole milliseconds')
  }
  for (const key of ['messageId', 'delta', 'toolCallId', 'toolCallName', 'message', 'code', 'name']) {
    if (value[key] != null && typeof value[key] !== 'string') {
      return fail(`ag_ui_event.${key}`, `Expected AG-UI ${key} to be a string`)
    }
  }
  if (value.type === 'RUN_ERROR') {
    // RUN_ERROR names no thread or run: it ends the run its stream has open.
    return typeof value.message === 'string' && value.message.trim() !== ''
      ? ok(true)
      : fail('ag_ui_event.message', 'Expected non-empty AG-UI error message')
  }
  // RUN_STARTED and RUN_FINISHED carry threadId and runId at the top; the
  // other kinds carry them in metadata.masc.
  const mascFields = KEEPER_CHAT_MASC_FIELDS_BY_TYPE.get(value.type)
  let owner: Record<string, unknown> = value
  let ownerPath = 'ag_ui_event'
  if (mascFields) {
    if (!isRecord(value.metadata)) return fail('ag_ui_event.metadata', 'Expected AG-UI metadata object')
    // AG-UI 1.0 opens metadata by key; masc reads only its own.
    const masc = value.metadata.masc
    if (!isRecord(masc)) return fail('ag_ui_event.metadata.masc', 'Expected metadata.masc object')
    const unknownMasc = Object.keys(masc).find(key => !mascFields.has(key))
    if (unknownMasc) {
      return fail(`ag_ui_event.metadata.masc.${unknownMasc}`, `Unexpected ${value.type} metadata.masc field`)
    }
    owner = masc
    ownerPath = 'ag_ui_event.metadata.masc'
  }
  if (typeof owner.threadId !== 'string' || owner.threadId.trim() === '') {
    return fail(`${ownerPath}.threadId`, 'Expected non-empty AG-UI threadId')
  }
  if (owner.runId != null && typeof owner.runId !== 'string') {
    return fail(`${ownerPath}.runId`, 'Expected AG-UI runId to be a string')
  }
  switch (value.type) {
    case 'RUN_STARTED':
      if (typeof value.runId !== 'string' || value.runId.trim() === '') {
        return fail('ag_ui_event.runId', 'Expected non-empty AG-UI runId')
      }
      if (typeof value.protocolVersion !== 'string' || value.protocolVersion.trim() === '') {
        return fail('ag_ui_event.protocolVersion', 'Expected AG-UI protocolVersion')
      }
      return value.metadata === undefined ? ok(true) : validateRunStartedMetadata(value.metadata)
    case 'RUN_FINISHED': {
      if (typeof value.runId !== 'string' || value.runId.trim() === '') {
        return fail('ag_ui_event.runId', 'Expected non-empty AG-UI runId')
      }
      const outcome = exactCustomObject(value.outcome, 'outcome', ['type'], 'ag_ui_event.outcome')
      if (!outcome.success) return outcome
      return outcome.data.type === 'success' || outcome.data.type === 'cancelled'
        ? ok(true)
        : fail('ag_ui_event.outcome.type', 'Expected the run outcome success or cancelled')
    }
    case 'TEXT_MESSAGE_START':
      if (typeof value.messageId !== 'string' || value.messageId.trim() === '') {
        return fail('ag_ui_event.messageId', 'Expected non-empty AG-UI messageId')
      }
      return value.role === 'assistant' || value.role === 'user'
        ? ok(true)
        : fail('ag_ui_event.role', 'Expected assistant or user AG-UI role')
    case 'TEXT_MESSAGE_CONTENT':
      if (typeof value.messageId !== 'string' || value.messageId.trim() === '') {
        return fail('ag_ui_event.messageId', 'Expected non-empty AG-UI messageId')
      }
      if ('textResponse' in owner) {
        const response = exactCustomObject(owner.textResponse, 'textResponse', ['content_generation', 'stream_scope'], `${ownerPath}.textResponse`)
        if (!response.success) return response
        const generation = requiredInteger(response.data, 'content_generation', 0)
        if (!generation.success) return generation
        const scope = requiredInteger(response.data, 'stream_scope', 0)
        if (!scope.success) return scope
      }
      return typeof value.delta === 'string'
        ? ok(true)
        : fail('ag_ui_event.delta', 'Expected AG-UI text delta')
    case 'TEXT_MESSAGE_END':
      return typeof value.messageId === 'string' && value.messageId.trim() !== ''
        ? ok(true)
        : fail('ag_ui_event.messageId', 'Expected non-empty AG-UI messageId')
    case 'REASONING_START':
    case 'REASONING_MESSAGE_END':
    case 'REASONING_END':
      return validateReasoningFrame(value, owner, ownerPath)
    case 'REASONING_MESSAGE_START': {
      const reasoning = validateReasoningFrame(value, owner, ownerPath)
      if (!reasoning.success) return reasoning
      return value.role === 'reasoning'
        ? ok(true)
        : fail('ag_ui_event.role', 'Expected the reasoning AG-UI role')
    }
    case 'REASONING_MESSAGE_CONTENT': {
      const reasoning = validateReasoningFrame(value, owner, ownerPath)
      if (!reasoning.success) return reasoning
      return typeof value.delta === 'string'
        ? ok(true)
        : fail('ag_ui_event.delta', 'Expected AG-UI reasoning delta')
    }
    case 'TOOL_CALL_START':
      {
        const call = validateToolCallFrame(value, owner, ownerPath)
        if (!call.success) return call
      }
      return typeof value.toolCallName === 'string' && value.toolCallName.trim() !== ''
        ? ok(true)
        : fail('ag_ui_event.toolCallName', 'Expected non-empty AG-UI toolCallName')
    case 'TOOL_CALL_ARGS':
      {
        const call = validateToolCallFrame(value, owner, ownerPath)
        if (!call.success) return call
      }
      return typeof value.delta === 'string'
        ? ok(true)
        : fail('ag_ui_event.delta', 'Expected AG-UI tool args delta')
    case 'TOOL_CALL_END':
      return validateToolCallFrame(value, owner, ownerPath)
    case 'CUSTOM':
      // A name this build has not learned passes. Its frame carries nothing
      // the chat draws, and a decoder that fails it fails the whole reply (a
      // server that adds an event before the dashboard learns it did that on
      // 2026-08-24).
      if (typeof value.name === 'string' && value.name.trim() !== ''
        && !isKeeperCustomEventName(value.name)) {
        return ok(true)
      }
      if (typeof value.name !== 'string' || !isKeeperCustomEventName(value.name)) {
        return fail('ag_ui_event.name', 'Expected a Keeper custom event name')
      }
      if (!Object.prototype.hasOwnProperty.call(value, 'value')) {
        return fail('ag_ui_event.value', 'Expected Keeper custom event value')
      }
      return validateKeeperCustomPayload(value.name, value.value)
  }
  return fail('ag_ui_event.type', 'Expected a supported AG-UI event type')
}

/** The payload contract of a Keeper chat stream frame, whether it arrives in a
 * direct operation stream or in an observer broadcast. It lets an unknown
 * CUSTOM event name through. The parsed event has the metadata.masc fields
 * brought up beside the AG-UI ones (`keeperChatEventFields`). */
export const KeeperChatStreamEventSchema = {
  safeParse(value: unknown): SafeParseResult<KeeperChatStreamEvent> {
    if (!isRecord(value)) return fail('ag_ui_event', 'Expected an AG-UI event object')
    const validated = validateKeeperChatAgUiEvent(value)
    return validated.success ? ok(keeperChatEventFields(value) as unknown as KeeperChatStreamEvent) : validated
  },
}
