import type { KeeperChatDeliveryKey } from '../keeper-delivery-provenance'
// The CUSTOM event names whose value the decoder in schemas/sse.ts checks. A
// name the server sends that is not listed here passes the decoder with its
// value unchecked.
export const KEEPER_CHAT_CUSTOM_EVENT_NAMES = [
  'masc.KEEPER_CONNECTED',
  'masc.KEEPER_RUNTIME_ATTEMPT_STARTED',
  'masc.KEEPER_PROVIDER_RETRY',
  'masc.KEEPER_STREAM_MESSAGE_START',
  'masc.KEEPER_STREAM_MESSAGE_DELTA',
  'masc.KEEPER_STREAM_MESSAGE_STOP',
  'masc.KEEPER_STREAM_PING',
  'masc.KEEPER_CONTENT_BLOCK_START',
  'masc.KEEPER_CONTENT_BLOCK_STOP',
  'masc.KEEPER_MODEL_CONTENT_ACTIVITY',
  'masc.KEEPER_THINKING_SNAPSHOT',
  'masc.KEEPER_THINKING_SIGNATURE_DELTA',
  'masc.KEEPER_ATTACHMENT',
  'masc.KEEPER_MEDIA_DELTA',
  'masc.KEEPER_STREAM_PROTOCOL_ERROR',
  // A turn of the run (RFC-agui-1-0-conformance D2). The run itself opens
  // with RUN_STARTED and closes with RUN_FINISHED or RUN_ERROR, built from
  // the operation record.
  'masc.KEEPER_TURN_STARTED',
  'masc.KEEPER_TURN_FINISHED',
  'masc.KEEPER_TURN_FAILED',
  'masc.KEEPER_CHAT_BATCH_BOUND',
  'masc.KEEPER_CONTINUATION_CHECKPOINT',
  'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED',
  'masc.KEEPER_REPLY_DETAILS',
  'masc.KEEPER_TOOL_APPROVAL_REQUESTED',
  'masc.KEEPER_TOOL_APPROVAL_SETTLED',
  'masc.KEEPER_TOOL_CALL_ADMITTED',
  'masc.KEEPER_TOOL_CALL_ARGS_REPLACED',
  'masc.KEEPER_TOOL_RESULT_READY',
  'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED',
  'masc.KEEPER_NATIVE_TOOL_START',
  'masc.KEEPER_NATIVE_TOOL_END',
  'masc.KEEPER_NATIVE_TOOL_PROGRESS',
] as const

/** The public failure of the interrupt an interactive submit asked for. */
export interface KeeperInterruptError {
  message: string
  code: 'interrupt_failed'
  incidentId: string
}

/** Why an applied interactive submit did not interrupt the turn it named. */
export type KeeperInterruptSkipped =
  | 'not_current'
  | 'settling'
  | 'maintenance_running'
  | 'held_by_autonomous_turn'

export interface KeeperInteractiveReceipt {
  outcome: 'applied' | 'stale_control' | 'paused' | 'replayed'
  chatControlToken: string
  signalled: boolean
  resumed: boolean
  interruptError?: KeeperInterruptError
  interruptSkipped?: KeeperInterruptSkipped
}

export type KeeperOperationState = 'Queued' | 'Running' | 'Succeeded' | 'Failed' | 'Cancelled'

/** RUN_STARTED.metadata.masc on a Keeper chat response: how the server took
 *  the request. The run is the operation; state and queuedCount are read when
 *  the submit is accepted. */
export interface KeeperRunAcceptance {
  operationId: string
  state: KeeperOperationState
  queuedCount: number
  interactive?: KeeperInteractiveReceipt
}

/** How a run that did not fail ended, from the operation record: success, or
 *  cancelled while it waited in the queue. */
export type KeeperRunOutcome = { type: 'success' } | { type: 'cancelled' }

export type KeeperChatCustomEventName = typeof KEEPER_CHAT_CUSTOM_EVENT_NAMES[number]

export const KEEPER_TOKEN_COUNTERS = [
  'input_tokens', 'output_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens',
] as const
export const KEEPER_DELTA_COUNTERS = [...KEEPER_TOKEN_COUNTERS, 'reasoning_tokens'] as const
export const KEEPER_CACHE_WRITE_LIFETIMES = ['provider_default', 'one_hour'] as const
export const KEEPER_CACHE_WRITE_BUCKETS = [
  'provider_default_input_tokens', 'one_hour_input_tokens', 'twelve_hour_input_tokens',
] as const
export const KEEPER_CACHE_WRITE_FIELDS = [
  'Write_total', 'Default_bucket', 'One_hour_bucket', 'Twelve_hour_bucket',
] as const

type CacheWriteBreakdown = Record<typeof KEEPER_CACHE_WRITE_BUCKETS[number], number> & {
  // The provider codec writes a nullary OCaml variant as a singleton array.
  rejected_fields?: [typeof KEEPER_CACHE_WRITE_FIELDS[number]][]
}

export type KeeperStreamUsage = Partial<Record<typeof KEEPER_TOKEN_COUNTERS[number], number>> & {
  total_tokens?: number
  cost_usd?: number
}

// Cumulative partial observations. A cache snapshot replaces the previous
// cache fields together, including fields the new snapshot omits.
export type KeeperStreamDeltaUsage = Partial<Record<typeof KEEPER_DELTA_COUNTERS[number], number>> & {
  cache_snapshot?: boolean
  cache_write_lifetime?: typeof KEEPER_CACHE_WRITE_LIFETIMES[number]
  cache_write_breakdown?: CacheWriteBreakdown
  cost_usd?: number
}

// One list for the wire kinds of KEEPER_STREAM_PROTOCOL_ERROR. The decoder in
// schemas/sse.ts builds its accept set from it. It is kept by hand in step
// with the OCaml emitter (Keeper_chat_events.stream_protocol_error_kind_to_string).
// A kind missing here is not "unknown": the decoder rejects the frame. The
// chat reads this notice through the decoder (dispatchContractNotice in
// workspaces/keepers/chat-stream-frames.ts) and reports a rejected one as a stream
// protocol error.
export const KEEPER_STREAM_PROTOCOL_ERROR_KINDS = [
  'tool_start_duplicate_index',
  'tool_start_missing_identity',
  'tool_args_without_start',
  'tool_stop_without_start',
  'tool_replay_mismatch',
  'tool_delta_invalid_kind',
  'tool_attempt_superseded',
  'tool_message_start_conflict',
  'stream_event_after_terminal',
  'tool_occurrence_mapping_invalid',
  'media_delta_invalid_block',
  'media_source_unsupported',
  'media_decode_failed',
  'media_payload_too_large',
  'media_persist_failed',
  'sse_error',
  'ndjson_error',
  'sse_parse_failed',
  'sse_undeclared_reasoning_member',
  'ndjson_parse_failed',
  'sse_unknown_event_type',
  'sse_unsupported_part',
  'sse_unsupported_response',
  'sse_stream_incomplete',
  'sse_timeout',
] as const

export type KeeperStreamProtocolErrorKind = (typeof KEEPER_STREAM_PROTOCOL_ERROR_KINDS)[number]

export type KeeperTurnOutcome =
  | 'visible_reply'
  | 'continuation_checkpoint'
  | 'input_restart'
  | 'external_effect_completed'
  | 'external_effect_pending'
  | 'handed_to_next_turn'
  | 'no_visible_reply'

type KeeperToolStreamOccurrence = {
  toolStreamScope: number
  toolCallBlockIndex: number
  providerMessageId?: string
  toolCallId?: string
}

/** Provider observation only: no MASC execution receipt or inferred success. */
export type KeeperNativeToolObservation = KeeperToolStreamOccurrence & {
  toolCallName?: string
}

/** Wire projection of Runtime_native_tools.completion. A reported completion
 * is not a success verdict; absent is_error and absent exit status stay null. */
export type KeeperNativeToolCompletion = { exit_code: number | null } & (
  | { kind: 'end_observed' | 'completion_reported' | 'error_reported' | 'decline_reported' }
  | { kind: 'result_received'; is_error: boolean | null }
  | { kind: 'unrecognized_status'; status: string }
  | { kind: 'completion_unrecorded'; exit_code: null }
)

export type KeeperNativeToolProgress =
  | { kind: 'output_observed'; byte_count: number }
  | { kind: 'message_reported'; message: string }
  // Provider-reported elapsed seconds, independent of local arrival timers.
  | { kind: 'heartbeat_reported'; elapsed_seconds: number }
  | { kind: 'retry_reported'; agent_id: string; subagent_type: string;
      attempt: number; max_retries: number; retry_delay_ms: number;
      error_status: number | null; error_category: string }
  | { kind: 'retry_cleared'; agent_id: string; subagent_type: string }

type KeeperQuarantinedToolOccurrence = {
  toolStreamScope: number
  toolCallBlockIndex: number
  providerMessageId?: string
}

/** Side metadata for an exact model content occurrence, never body bytes,
 * tool progress, or proof that the whole response/turn has ended. */
export type KeeperModelContentActivity = {
  generation: number
  stream_scope: number
  block_index: number
  provider_message_id?: string
  channel: 'text' | 'thinking'
  state: 'observed' | 'ended'
}

export type KeeperProviderRetry = {
  attempt: { routing_run_id: string; runtime_id: string; lane_attempt_index: number }
  retry: { observation_id: string; attempt: number; max_retries: number; retry_delay_ms: number; error_status: number | null }
}

type KeeperChatCustomEvent =
  | { type: 'CUSTOM'; name: 'masc.KEEPER_PROVIDER_RETRY'; value: KeeperProviderRetry }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_CONNECTED'; value: null }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED'
      value: {
        runtime_id?: string
        attempt_index?: number
      } | null
    }
  // #29650 added these two to the name list above and to the SSE field table,
  // but not here, so a decoded frame could not be handed to a handler that
  // takes a KeeperChatStreamEvent. The fields match sse.ts's allowedFields.
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_TOOL_APPROVAL_REQUESTED'
      value: {
        approval_id: string
        tool_call_id: string
        tool_call_name: string
        args: string
        question: string
        because?: string
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_TOOL_APPROVAL_SETTLED'
      value: { approval_id: string; tool_call_id: string; outcome: string }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_CHAT_BATCH_BOUND'
      value: { operation_id: string; execution_id: string }
    }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_TURN_STARTED' | 'masc.KEEPER_TURN_FINISHED'; value: Record<string, never> }
  // A failed turn is not the end of the run: the operation can go on to a
  // continuation turn. The run's failure is the RUN_ERROR built from the
  // record.
  | { type: 'CUSTOM'; name: 'masc.KEEPER_TURN_FAILED'; value: { message: string; code: string } }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_STREAM_MESSAGE_START'
      value: {
        content_generation: number
        stream_scope: number
        provider_message_id?: string
        model?: string
        usage?: KeeperStreamUsage
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_STREAM_MESSAGE_DELTA'
      value: { content_generation: number; stream_scope: number; stop_reason?: string; usage?: KeeperStreamDeltaUsage }
    }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_STREAM_MESSAGE_STOP'; value: { content_generation: number; stream_scope: number } }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_STREAM_PING'; value: null }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_NATIVE_TOOL_START'; value: KeeperNativeToolObservation }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_NATIVE_TOOL_END'
      // Older streams omit completion: only an end was observed.
      value: KeeperNativeToolObservation & { completion?: KeeperNativeToolCompletion }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_NATIVE_TOOL_PROGRESS'
      value: KeeperNativeToolObservation & { progress: KeeperNativeToolProgress }
    }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_TOOL_CALL_ADMITTED';
      value: KeeperToolStreamOccurrence & { providerToolName: string; toolCallName: string } }
  // A provider snapshot that rewrites the arguments text TOOL_CALL_ARGS built.
  // The value names the call as a TOOL_CALL frame's metadata.masc does, plus
  // the server's toolCallId (RFC-agui-1-0-conformance Q5).
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED'
      value: {
        threadId: string
        runId?: string
        toolStreamScope: number
        toolCallBlockIndex: number
        providerMessageId?: string
        providerToolCallId?: string
        toolCallId: string
        snapshot: string
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_TOOL_RESULT_READY'
      value: KeeperToolStreamOccurrence & { executionId: string; isError?: boolean }
    }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED'; value: { deliveryKey: KeeperChatDeliveryKey; executionId: string; ordinal: number } }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_CONTENT_BLOCK_START'
      value: {
        index?: number
        content_type?: string
        tool_call_id?: string
        tool_call_name?: string
      }
    }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_CONTENT_BLOCK_STOP'; value: { index?: number } }
  | { type: 'CUSTOM'; name: 'masc.KEEPER_MODEL_CONTENT_ACTIVITY'; value: KeeperModelContentActivity }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_THINKING_SNAPSHOT'
      value: { index: number; snapshot: string; response: { content_generation: number; stream_scope: number } }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_THINKING_SIGNATURE_DELTA'
      value: { index?: number; signature_bytes?: number }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_ATTACHMENT'
      value: {
        attachment_id: string
        id?: string
        sha256?: string
        url: string
        mime_type: string
        kind: 'image' | 'audio' | 'video' | 'document'
        bytes?: number
        width?: number | null
        height?: number | null
        filename?: string | null
        origin?: string
        created_at_unix?: number
        retention?: string
        caption?: string
        block_index?: number
        tool_call_id?: string | null
        role?: 'user' | 'assistant' | 'tool'
        response?: { content_generation: number; stream_scope: number }
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_MEDIA_DELTA'
      value: {
        response: { content_generation: number; stream_scope: number }
        index?: number
        media_type?: string
        source_type?: 'base64' | 'url' | 'file_id'
        media_ref?: string
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_STREAM_PROTOCOL_ERROR'
      value: {
        kind?: KeeperStreamProtocolErrorKind
        index?: number
        tool_call_id?: string
        event_type?: string
        reason?: string
        raw_bytes?: number
        quarantined_occurrence?: KeeperQuarantinedToolOccurrence
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_CONTINUATION_CHECKPOINT'
      value: { message?: string; request_id?: string }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED'
      // The typed target names the real destination of the completed
      // surface post (#28374).
      value: {
        target: {
          kind?: 'dashboard' | 'discord' | 'slack'
          channel_id?: string
          thread_ts?: string
        }
      }
    }
  | {
      type: 'CUSTOM'
      name: 'masc.KEEPER_REPLY_DETAILS'
      value: {
        reply?: string
        turn_outcome?: KeeperTurnOutcome
        turn_ref?: string
        terminal_stream_scope?: number
      }
    }

/** A reasoning frame's fields: one thinking block of one provider response
 *  is one reasoning message (RFC-agui-1-0-conformance D2). */
type KeeperReasoningFields = {
  messageId: string
  reasoningResponse: { content_generation: number; stream_scope: number }
  thinkingBlockIndex: number
}

type KeeperChatStreamEventBase = {
  threadId?: string
  runId?: string
  timestamp?: number
}

export type KeeperChatStreamEvent = KeeperChatStreamEventBase & (
  // A Keeper chat response opens with the acceptance; the /ag-ui/events
  // prime has no operation and no metadata.
  | { type: 'RUN_STARTED'; protocolVersion: string; metadata?: { masc: KeeperRunAcceptance } }
  | { type: 'RUN_FINISHED'; outcome: KeeperRunOutcome }
  | { type: 'RUN_ERROR'; message?: string; code?: string }
  | { type: 'TEXT_MESSAGE_START'; messageId?: string; role?: 'assistant' | 'user' }
  // A delta without textResponse is text the server wrote itself.
  | {
      type: 'TEXT_MESSAGE_CONTENT'
      messageId?: string
      delta?: string
      textResponse?: { content_generation: number; stream_scope: number }
    }
  | { type: 'TEXT_MESSAGE_END'; messageId?: string }
  | (KeeperReasoningFields & { type: 'REASONING_START' | 'REASONING_MESSAGE_END' | 'REASONING_END' })
  | (KeeperReasoningFields & { type: 'REASONING_MESSAGE_START'; role: 'reasoning' })
  | (KeeperReasoningFields & { type: 'REASONING_MESSAGE_CONTENT'; delta: string })
  | (KeeperToolStreamOccurrence & { type: 'TOOL_CALL_START'; toolCallName?: string })
  | (KeeperToolStreamOccurrence & { type: 'TOOL_CALL_ARGS'; delta: string })
  | (KeeperToolStreamOccurrence & { type: 'TOOL_CALL_END' })
  | KeeperChatCustomEvent
)
