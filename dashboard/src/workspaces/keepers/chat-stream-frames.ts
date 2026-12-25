/** The frames of a chat reply stream, turned into the callbacks the chat listens to. */

import { type AttachmentRef, decodeAttachmentRef } from '../../api/attachments'
import { isWorkspaceMediaPath, isWorkspaceRasterMime } from '../../lib/keeper-media'
import { formatNativeCompletionSummary, formatNativeProgressLabel } from './chat-blocks'
import { keeperChatEventFields, KeeperChatStreamEventSchema } from '../../schemas/sse'
import type {
  KeeperInteractiveReceipt,
  KeeperInterruptSkipped,
  KeeperProviderRetry,
  KeeperRunOutcome,
} from '../../lib/keeper-chat-stream-contract'
import type { ChatJournalTextOwner, RetainedChatImage } from './types'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'
import { decodeResponseOwner } from './chat-reply-journal'
import { admitOwner, FRESH_OWNERSHIP, type ResponseOwner, retireAttempt } from './chat-reply-owner'
import { runAcceptanceOf } from './chat-submit'

interface StreamAttachmentEvent {
  readonly attachment: AttachmentRef
  readonly role?: 'user' | 'assistant' | 'tool'
  readonly toolCallId?: string
  readonly blockIndex?: number
}

export interface StreamKeeperChatCallbacks {
  readonly onBatchBound?: (operationId: string, executionId: string) => void
  readonly onAccepted?: (info: {
    readonly operationId: string
    readonly state: string
    readonly queuedCount: number
    readonly controlToken: string | null
    /** Set when an interrupt-and-send could not interrupt the running turn. */
    readonly interruptProblem: string | null
  }) => void
  /** A turn of the run started (masc.KEEPER_TURN_STARTED). */
  readonly onTurnStarted?: () => void
  /** A new runtime attempt replaces what the previous one streamed. `null`
   *  when the event's payload did not pass the stream contract. */
  readonly onAttemptStarted?: (attempt: KeeperStreamAttempt | null) => void
  /** The provider answered with a retryable failure and the runtime waits
   *  before trying again. */
  readonly onProviderRetry?: (retry: KeeperProviderRetry) => void
  /** The stream broke its contract. `quarantinedStreamKey` names the tool
   *  occurrence the server set aside, when there is one. */
  readonly onStreamProtocolError?: (info: {
    readonly message: string
    readonly quarantinedStreamKey?: string
  }) => void
  /** The turn stopped at a continuation checkpoint and will go on later. */
  readonly onContinuationCheckpoint?: (message: string | null) => void
  readonly onModelActivity?: (channel: 'thinking' | 'text') => void
  readonly onTextDelta?: (delta: string) => void
  readonly onAttachment?: (event: StreamAttachmentEvent) => void
  readonly onRetainedImages?: (images: readonly RetainedChatImage[]) => void
  readonly onThinkingDelta?: (delta: string, blockKey?: string) => void
  readonly onThinkingSnapshot?: (snapshot: string, blockKey?: string) => void
  readonly onToolStart?: (toolName: string, toolCallId?: string, streamKey?: string) => void
  readonly onToolAdmitted?: (toolName: string, toolCallId?: string, streamKey?: string) => void
  readonly onToolArgsDelta?: (toolCallId: string, delta: string, streamKey?: string) => void
  readonly onToolArgsSnapshot?: (toolCallId: string, snapshot: string, streamKey?: string) => void
  readonly onToolEnd?: (toolCallId?: string, streamKey?: string) => void
  readonly onToolResultReady?: (info: {
    readonly executionId: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly isError?: boolean
  }) => void
  readonly onToolResult?: (toolCallId: string, content: string, streamKey?: string) => void
  readonly onNativeToolProgress?: (info: {
    readonly toolName?: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly progressLabel: string
  }) => void
  readonly onNativeToolEnd?: (info: {
    readonly toolName?: string
    readonly toolCallId?: string
    readonly streamKey?: string
    readonly status: 'completed' | 'error'
    readonly summary?: string
  }) => void
  readonly onToolApprovalRequested?: (info: {
    readonly toolCallId: string
    readonly toolName: string
    readonly args?: string
    readonly question?: string
    readonly because?: string
  }) => void
  readonly onToolApprovalSettled?: (info: {
    readonly toolCallId: string
    readonly toolName?: string
    readonly outcome: string
  }) => void
  readonly onExternalEffectCompleted?: () => void
  readonly onReplyDetails?: (reply: string, turnRef: string | null, turnOutcome?: string | null) => void
  readonly onFinished?: () => void
  /** The run ended cancelled: the operation was cancelled while queued,
   *  before its first turn or between a continuation's turns. */
  readonly onCancelled?: () => void
  readonly onError?: (message: string) => void
}

type KeeperStreamAttempt = {
  readonly runtimeId: string | null
  readonly attemptIndex: number | null
}

/** CUSTOM events whose payload the chat reads through the shared stream
 *  contract (`KeeperChatStreamEventSchema`) instead of field by field. */
const CONTRACT_NOTICE_EVENTS: ReadonlySet<string> = new Set([
  'masc.KEEPER_RUNTIME_ATTEMPT_STARTED',
  'masc.KEEPER_PROVIDER_RETRY',
  'masc.KEEPER_STREAM_PROTOCOL_ERROR',
  'masc.KEEPER_CONTINUATION_CHECKPOINT',
])

function protocolErrorMessage(value: {
  readonly kind?: string
  readonly reason?: string
  readonly event_type?: string
}): string {
  return [value.kind ?? 'stream protocol error', value.event_type ? `event=${value.event_type}` : '', value.reason ?? '']
    .filter((part) => part.trim() !== '')
    .join(' · ')
}

/** Reads one of `CONTRACT_NOTICE_EVENTS` through the shared contract. A
 *  payload that fails it is itself a protocol problem and is shown as one;
 *  an attempt start still resets the reply, since the server did start one. */
export function dispatchContractNotice(
  name: string,
  event: unknown,
  callbacks: StreamKeeperChatCallbacks,
): void {
  const result = KeeperChatStreamEventSchema.safeParse(event)
  if (!result.success) {
    if (name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') callbacks.onAttemptStarted?.(null)
    callbacks.onStreamProtocolError?.({ message: `${name}: payload outside the stream contract` })
    return
  }
  const decoded = result.data
  if (decoded.type !== 'CUSTOM') return
  switch (decoded.name) {
    case 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED':
      callbacks.onAttemptStarted?.({
        runtimeId: decoded.value?.runtime_id ?? null,
        attemptIndex: decoded.value?.attempt_index ?? null,
      })
      return
    case 'masc.KEEPER_PROVIDER_RETRY':
      callbacks.onProviderRetry?.(decoded.value)
      return
    case 'masc.KEEPER_STREAM_PROTOCOL_ERROR': {
      const occurrence = decoded.value.quarantined_occurrence
      callbacks.onStreamProtocolError?.({
        message: protocolErrorMessage(decoded.value),
        quarantinedStreamKey: occurrence
          ? `occ:${occurrence.toolStreamScope}:${occurrence.toolCallBlockIndex}`
          : undefined,
      })
      return
    }
    case 'masc.KEEPER_CONTINUATION_CHECKPOINT':
      callbacks.onContinuationCheckpoint?.(decoded.value.message ?? null)
      return
    default:
      return
  }
}

/** The operator-facing problem of an interrupt-and-send, or `null` when the
 *  interrupt went through or none was asked for. */
function interruptProblemOf(interactive: KeeperInteractiveReceipt): string | null {
  const error = interactive.interruptError
  if (error) return `${error.message} (${error.code})`
  // The operation is admitted in every outcome; only the interrupt differs
  // (Keeper_owner.Submit_interactive_operation).
  switch (interactive.outcome) {
    case 'stale_control':
      return '실행 중인 턴이 이미 바뀌어 끊지 않았습니다. 메시지는 차례를 기다립니다.'
    case 'paused':
      return '지금은 턴을 새로 받지 않아 끊지 않았습니다. 메시지는 접수됐습니다.'
    case 'applied':
      return interactive.interruptSkipped === undefined ? null : interruptSkippedText(interactive.interruptSkipped)
    case 'replayed':
      return null
  }
}

/** Why a Steer cut nothing, from the server's typed reason. */
function interruptSkippedText(reason: KeeperInterruptSkipped): string {
  switch (reason) {
    case 'not_current':
      return '끼어들 턴이 지금 도는 턴이 아니라 끊지 않았습니다. 메시지는 차례대로 실행됩니다.'
    case 'settling':
      return '끊으려던 턴이 이미 마무리 중이라 끊지 않았습니다. 메시지는 차례대로 실행됩니다.'
    case 'maintenance_running':
      return '지금은 정리 작업이 돌고 있어 끊지 않았습니다. 메시지는 차례대로 실행됩니다.'
    case 'held_by_autonomous_turn':
      return '지금은 자율 턴이 돌고 있어 끊지 않았습니다. 메시지는 차례대로 실행됩니다.'
  }
}

/** How a RUN_FINISHED ended the run, or `null` when it is outside the contract. */
function runOutcomeOf(frame: Record<string, unknown>): KeeperRunOutcome | null {
  const end = KeeperChatStreamEventSchema.safeParse(frame)
  return end.success && end.data.type === 'RUN_FINISHED' ? end.data.outcome : null
}

function extractToolOccurrenceKey(rec: Record<string, unknown>): string | undefined {
  const scope = asFiniteNumber(rec.toolStreamScope)
  const blockIndex = asFiniteNumber(rec.toolCallBlockIndex)
  if (scope !== null && blockIndex !== null && Number.isInteger(scope) && Number.isInteger(blockIndex)) {
    return `occ:${scope}:${blockIndex}`
  }
  return undefined
}

function prefixNativeStreamKey(key: string | undefined): string | undefined {
  return key ? `native:${key}` : undefined
}

function prefixNativeToolCallId(id: string | null): string | undefined {
  return id ? `native:${id}` : undefined
}

function extractThinkingBlockKey(val: Record<string, unknown>): string {
  const idx = asFiniteNumber(val.index) ?? 0
  const resp = isRecord(val.response) ? val.response : null
  const cg = resp ? (asFiniteNumber(resp.content_generation) ?? 0) : 0
  const ss = resp ? (asFiniteNumber(resp.stream_scope) ?? 0) : 0
  return `${cg}:${ss}:${idx}`
}

export interface ChatStreamFrameDispatcher {
  readonly dispatch: (parsed: Record<string, unknown>) => { readonly terminal: boolean }
  readonly isTerminal: () => boolean
}

/**
 * Single shared AG-UI frame dispatcher used by both direct
 * `POST /api/v1/keepers/chat/stream` responses and observer-broadcast
 * `keeper_chat_operation_event` frames. Maintains monotonic response ownership
 * for retained media and tracks terminal lifecycle transitions.
 */
export function createChatStreamFrameDispatcher(params: {
  readonly operationId: string
  readonly startEpoch: number
  readonly callbacks: StreamKeeperChatCallbacks
}): ChatStreamFrameDispatcher {
  let terminal = false
  let mediaOwnership = FRESH_OWNERSHIP
  const completedMedia = new Map<string, RetainedChatImage>()
  const emittedAttachments = new Set<string>()

  const admitTextOwner = (owner: ChatJournalTextOwner) => {
    const admitted = admitOwner(mediaOwnership, owner)
    if (!admitted.accept) return false
    mediaOwnership = admitted.ownership
    return true
  }
  // Frames that name a response; one whose response does not read is dropped.
  const admitResponse = (owner: ResponseOwner | null) =>
    owner !== null && admitTextOwner({ kind: 'observed_response', ...owner })

  const dispatch = (frame: Record<string, unknown>): { readonly terminal: boolean } => {
    if (terminal) return { terminal: true }
    // The stream fields ride in metadata.masc; the readers below take them
    // from the top, where keeperChatEventFields puts them.
    const parsed = keeperChatEventFields(frame)
    const type = asNonEmptyString(parsed.type)
    if (type === 'RUN_STARTED') {
      // The response head: how the server took the request. Only a direct
      // response has one; the observer gets the operation's frames.
      const acceptance = runAcceptanceOf(frame)
      if (acceptance === null) {
        terminal = true
        params.callbacks.onError?.('RUN_STARTED without the acceptance')
        return { terminal }
      }
      params.callbacks.onAccepted?.({
        operationId: acceptance.operationId,
        state: acceptance.state,
        queuedCount: acceptance.queuedCount,
        controlToken: acceptance.interactive?.chatControlToken ?? null,
        interruptProblem: acceptance.interactive ? interruptProblemOf(acceptance.interactive) : null,
      })
    } else if (type === 'TEXT_MESSAGE_CONTENT' && typeof parsed.delta === 'string') {
      // A delta without textResponse is the server's own text.
      const admitted = parsed.textResponse === undefined
        ? admitTextOwner({ kind: 'server_text' })
        : admitResponse(decodeResponseOwner(parsed.textResponse))
      if (!admitted) return { terminal }
      params.callbacks.onTextDelta?.(parsed.delta)
    } else if (type === 'REASONING_MESSAGE_CONTENT' && typeof parsed.delta === 'string') {
      // The reasoning's response and thinking block ride in metadata.masc;
      // the other REASONING_* frames only open and close it.
      const thought = { index: parsed.thinkingBlockIndex, response: parsed.reasoningResponse }
      if (!admitResponse(decodeResponseOwner(thought.response))) return { terminal }
      params.callbacks.onThinkingDelta?.(parsed.delta, extractThinkingBlockKey(thought))
    } else if (type === 'TOOL_CALL_START') {
      params.callbacks.onToolStart?.(
        asNonEmptyString(parsed.toolCallName) ?? 'tool',
        asNonEmptyString(parsed.toolCallId) ?? undefined,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'TOOL_CALL_ARGS') {
      if (typeof parsed.delta === 'string') {
        params.callbacks.onToolArgsDelta?.(
          asNonEmptyString(parsed.toolCallId) ?? '', parsed.delta, extractToolOccurrenceKey(parsed))
      }
    } else if (type === 'TOOL_CALL_END') {
      params.callbacks.onToolEnd?.(
        asNonEmptyString(parsed.toolCallId) ?? undefined,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'TOOL_CALL_RESULT') {
      const rawContent = typeof parsed.content === 'string'
        ? parsed.content
        : parsed.result !== undefined
          ? JSON.stringify(parsed.result, null, 2)
          : ''
      params.callbacks.onToolResult?.(
        asNonEmptyString(parsed.toolCallId) ?? '',
        rawContent,
        extractToolOccurrenceKey(parsed),
      )
    } else if (type === 'RUN_FINISHED') {
      // The end of the run, built from the operation record.
      terminal = true
      const outcome = runOutcomeOf(frame)
      if (outcome === null) params.callbacks.onError?.('RUN_FINISHED outside the stream contract')
      else if (outcome.type === 'cancelled') params.callbacks.onCancelled?.()
      else params.callbacks.onFinished?.()
    } else if (type === 'RUN_ERROR') {
      terminal = true
      params.callbacks.onError?.(asNonEmptyString(parsed.message) ?? 'Turn error')
    } else if (type === 'CUSTOM') {
      const name = asNonEmptyString(parsed.name)
      const val = isRecord(parsed.value) ? parsed.value : null
      if (name !== null && CONTRACT_NOTICE_EVENTS.has(name)) {
        if (name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') mediaOwnership = retireAttempt(mediaOwnership)
        dispatchContractNotice(name, frame, params.callbacks)
      } else if (name === 'masc.KEEPER_TURN_STARTED') {
        params.callbacks.onTurnStarted?.()
        // masc.KEEPER_TURN_FINISHED and masc.KEEPER_TURN_FAILED end a turn,
        // not the run: a continuation turn can follow. The run's end is the
        // RUN_FINISHED or RUN_ERROR above, so they draw nothing here.
      } else if (name === 'masc.KEEPER_STREAM_MESSAGE_START' && val) {
        admitResponse(decodeResponseOwner(val))
      } else if (name === 'masc.KEEPER_MODEL_CONTENT_ACTIVITY' && val) {
        const ch = asNonEmptyString(val.channel)
        if (ch === 'thinking' || ch === 'text') {
          params.callbacks.onModelActivity?.(ch)
        }
      } else if (name === 'masc.KEEPER_THINKING_SNAPSHOT' && val && typeof val.snapshot === 'string') {
        if (!admitResponse(decodeResponseOwner(val.response))) return { terminal }
        params.callbacks.onThinkingSnapshot?.(val.snapshot, extractThinkingBlockKey(val))
      } else if (name === 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED' && val && typeof val.snapshot === 'string') {
        // The value names the call as TOOL_CALL_ARGS's metadata.masc does; the
        // provider's id is the one the tool rows carry.
        params.callbacks.onToolArgsSnapshot?.(
          asNonEmptyString(val.providerToolCallId) ?? '', val.snapshot, extractToolOccurrenceKey(val))
      } else if (name === 'masc.KEEPER_TOOL_CALL_ADMITTED' && val) {
        const admittedName = asNonEmptyString(val.toolCallName)
        if (admittedName) {
          params.callbacks.onToolAdmitted?.(
            admittedName,
            asNonEmptyString(val.toolCallId) ?? undefined,
            extractToolOccurrenceKey(val),
          )
        }
      } else if (name === 'masc.KEEPER_TOOL_RESULT_READY' && val) {
        const executionId = asNonEmptyString(val.executionId) ?? asNonEmptyString(val.execution_id)
        if (executionId) {
          params.callbacks.onToolResultReady?.({
            executionId,
            toolCallId: asNonEmptyString(val.toolCallId) ?? undefined,
            streamKey: extractToolOccurrenceKey(val),
            isError: typeof val.isError === 'boolean' ? val.isError : undefined,
          })
        }
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_START' && val) {
        params.callbacks.onToolStart?.(
          asNonEmptyString(val.toolCallName) ?? 'native_tool',
          prefixNativeToolCallId(asNonEmptyString(val.toolCallId)),
          prefixNativeStreamKey(extractToolOccurrenceKey(val)),
        )
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_PROGRESS' && val && isRecord(val.progress)) {
        const progressLabel = formatNativeProgressLabel(val.progress)
        if (progressLabel) {
          params.callbacks.onNativeToolProgress?.({
            toolName: asNonEmptyString(val.toolCallName) ?? undefined,
            toolCallId: prefixNativeToolCallId(asNonEmptyString(val.toolCallId)),
            streamKey: prefixNativeStreamKey(extractToolOccurrenceKey(val)),
            progressLabel,
          })
        }
      } else if (name === 'masc.KEEPER_NATIVE_TOOL_END' && val) {
        const completion = isRecord(val.completion) ? formatNativeCompletionSummary(val.completion) : { status: 'completed' as const }
        params.callbacks.onNativeToolEnd?.({
          toolName: asNonEmptyString(val.toolCallName) ?? undefined,
          toolCallId: prefixNativeToolCallId(asNonEmptyString(val.toolCallId)),
          streamKey: prefixNativeStreamKey(extractToolOccurrenceKey(val)),
          status: completion.status,
          summary: completion.summary,
        })
      } else if (name === 'masc.KEEPER_TOOL_APPROVAL_REQUESTED' && val) {
        const tcId = asNonEmptyString(val.tool_call_id) ?? ''
        params.callbacks.onToolApprovalRequested?.({
          toolCallId: tcId,
          toolName: asNonEmptyString(val.tool_call_name) ?? 'tool',
          args: typeof val.args === 'string' && val.args.trim() ? val.args : undefined,
          question: asNonEmptyString(val.question) ?? undefined,
          because: asNonEmptyString(val.because) ?? undefined,
        })
      } else if (name === 'masc.KEEPER_TOOL_APPROVAL_SETTLED' && val) {
        const tcId = asNonEmptyString(val.tool_call_id) ?? ''
        const outcome = asNonEmptyString(val.outcome) ?? ''
        if (outcome) {
          params.callbacks.onToolApprovalSettled?.({
            toolCallId: tcId,
            toolName: asNonEmptyString(val.tool_call_name) ?? undefined,
            outcome,
          })
        }
      } else if (name === 'masc.KEEPER_CHAT_BATCH_BOUND' && val) {
        const operationId = asNonEmptyString(val.operation_id)
        const executionId = asNonEmptyString(val.execution_id)
        if (operationId && executionId) params.callbacks.onBatchBound?.(operationId, executionId)
      } else if (name === 'masc.KEEPER_ATTACHMENT' && val) {
        const attachment = decodeAttachmentRef(val)
        if (attachment) {
          const hasResponseOwner = isRecord(val.response)
          const ownerAdmitted = !hasResponseOwner || admitResponse(decodeResponseOwner(val.response))
          if (ownerAdmitted) {
            const roleRaw = asNonEmptyString(val.role)
            const role: 'user' | 'assistant' | 'tool' | undefined =
              roleRaw === 'user' || roleRaw === 'assistant' || roleRaw === 'tool' ? roleRaw : undefined
            const toolCallId = asNonEmptyString(val.tool_call_id) ?? asNonEmptyString(val.toolCallId) ?? undefined
            const blockIndexRaw = asFiniteNumber(val.block_index)
            const blockIndex = blockIndexRaw !== null && Number.isSafeInteger(blockIndexRaw) && blockIndexRaw >= 0
              ? blockIndexRaw
              : undefined
            const dedupeKey = `${role ?? 'assistant'}:${toolCallId ?? ''}:${attachment.attachment_id || attachment.url}`
            if (!emittedAttachments.has(dedupeKey)) {
              emittedAttachments.add(dedupeKey)
              params.callbacks.onAttachment?.({ attachment, role, toolCallId, blockIndex })
            }
          }
        }
      } else if (name === 'masc.KEEPER_MEDIA_DELTA' && val
        && isWorkspaceMediaPath(val.media_ref) && isWorkspaceRasterMime(val.media_type)
        && val.source_type === 'base64') {
        const index = asFiniteNumber(val.index)
        const owner = decodeResponseOwner(val.response)
        if (index !== null && Number.isSafeInteger(index) && index >= 0
          && owner !== null && admitResponse(owner)) {
          const key = `${owner.contentGeneration}:${owner.streamScope}:${index}`
          if (!completedMedia.has(key)) {
            completedMedia.set(key, { path: val.media_ref, workspaceEpoch: params.startEpoch })
            params.callbacks.onRetainedImages?.([...completedMedia.values()])
          }
        }
      } else if (name === 'masc.KEEPER_EXTERNAL_EFFECT_COMPLETED') {
        params.callbacks.onExternalEffectCompleted?.()
      } else if (name === 'masc.KEEPER_REPLY_DETAILS' && val && typeof val.reply === 'string') {
        params.callbacks.onReplyDetails?.(val.reply, asNonEmptyString(val.turn_ref), asNonEmptyString(val.turn_outcome))
      }
    }
    return { terminal }
  }

  // A response to a settled operation still ends with the run end built from
  // its record, after the replay, so a stream that closes without one was
  // cut: the caller reads the journal.
  return {
    dispatch,
    isTerminal: () => terminal,
  }
}
