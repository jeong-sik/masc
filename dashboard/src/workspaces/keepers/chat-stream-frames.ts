/** The frames of a chat reply stream, turned into the callbacks the chat listens to. */

import { isWorkspaceMediaPath, isWorkspaceRasterMime } from '../../lib/keeper-media'
import { formatNativeCompletionSummary, formatNativeProgressLabel } from './chat-blocks'
import { decodeKeeperChatEvent } from '../../schemas/sse'
import type {
  KeeperChatStreamEvent,
  KeeperInteractiveReceipt,
  KeeperInterruptSkipped,
  KeeperOperationState,
  KeeperStreamBlock,
  KeeperStreamResponse,
  KeeperToolOccurrence,
} from '../../lib/keeper-chat-stream-contract'
import type { ChatProviderRetry, ChatRuntimeAttempt, RetainedChatImage } from './types'
import { admitOwner, FRESH_OWNERSHIP, retireAttempt } from './chat-reply-owner'
import { isMessageRefused } from './chat-submit'

type StreamAttachmentEvent = Omit<Extract<KeeperChatStreamEvent, { type: 'masc.KEEPER_ATTACHMENT' }>, 'type'>

export interface StreamKeeperChatCallbacks {
  readonly onBatchBound?: (operationId: string, executionId: string) => void
  readonly onAccepted?: (info: {
    readonly state: KeeperOperationState
    readonly controlToken: string | null
    /** Set when an interrupt-and-send could not interrupt the running turn. */
    readonly interruptProblem: string | null
  }) => void
  /** A turn of the run started (masc.KEEPER_TURN_STARTED). */
  readonly onTurnStarted?: () => void
  /** A new runtime attempt replaces what the previous one streamed. `null`
   *  when the server's words about it could not be read. */
  readonly onAttemptStarted?: (attempt: ChatRuntimeAttempt | null) => void
  /** The provider answered with a retryable failure and the runtime waits
   *  before trying again. */
  readonly onProviderRetry?: (retry: ChatProviderRetry) => void
  /** The server reports a broken stream, or a frame could not be read.
   *  `quarantinedStreamKey` names the tool occurrence the server set aside,
   *  when there is one. */
  readonly onStreamProtocolError?: (info: {
    readonly message: string
    readonly quarantinedStreamKey?: string
  }) => void
  /** The turn stopped at a continuation checkpoint and will go on later. */
  readonly onContinuationCheckpoint?: (message: string | undefined) => void
  readonly onModelActivity?: () => void
  readonly onTextDelta?: (delta: string) => void
  readonly onAttachment?: (event: StreamAttachmentEvent) => void
  readonly onRetainedImages?: (images: readonly RetainedChatImage[]) => void
  readonly onThinkingDelta?: (delta: string, blockKey: string) => void
  readonly onThinkingSnapshot?: (snapshot: string, blockKey: string) => void
  readonly onToolStart?: (toolName: string, toolCallId: string | undefined, streamKey: string) => void
  readonly onToolAdmitted?: (toolName: string, toolCallId: string | undefined, streamKey: string) => void
  readonly onToolArgsDelta?: (toolCallId: string | undefined, delta: string, streamKey: string) => void
  readonly onToolArgsSnapshot?: (toolCallId: string | undefined, snapshot: string, streamKey: string) => void
  readonly onToolEnd?: (toolCallId: string | undefined, streamKey: string) => void
  readonly onToolResultReady?: (info: KeeperToolOccurrence & {
    readonly executionId: string
    readonly isError?: boolean
  }) => void
  readonly onNativeToolProgress?: (info: KeeperToolOccurrence & {
    readonly toolName?: string
    readonly progressLabel: string
  }) => void
  readonly onNativeToolEnd?: (info: KeeperToolOccurrence & {
    readonly toolName?: string
    readonly status: 'completed' | 'error'
    readonly summary?: string
  }) => void
  readonly onToolApprovalRequested?: (info: {
    readonly approvalId: string
    readonly streamKey?: string
    readonly toolCallId?: string
    readonly toolName: string
    readonly args?: string
    readonly question?: string
    readonly because?: string
  }) => void
  readonly onToolApprovalSettled?: (info: {
    readonly approvalId: string
    readonly toolCallId?: string
    readonly outcome: string
  }) => void
  readonly onReplyDetails?: (reply: string, turnRef: string, turnOutcome: string) => void
  readonly onFinished?: () => void
  /** The run ended cancelled: the operation was cancelled while queued,
   *  before its first turn or between a continuation's turns. */
  readonly onCancelled?: () => void
  /** The server did not take the message. Without this callback it is an error like any other. */
  readonly onRefused?: (reason: string) => void
  /** A person stopped the turn. Without this callback it is an error like any other. */
  readonly onStopped?: () => void
  readonly onError?: (message: string) => void
}

/** `Keeper_chat_operation.failure_kind` of a request whose turn a person stopped. */
const TURN_CANCELLED = 'Turn_cancelled'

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

function blockKey({ response, index }: KeeperStreamBlock): string {
  return `${response.contentGeneration}:${response.streamScope}:${index}`
}

/** A tool that the provider ran itself has a row of its own beside a MASC call
 *  at the same place in the stream. */
function nativeRow({ streamKey, toolCallId }: KeeperToolOccurrence): KeeperToolOccurrence {
  return { streamKey: `native:${streamKey}`, toolCallId: toolCallId && `native:${toolCallId}` }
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
  const { callbacks } = params
  let terminal = false
  let isOpened = false
  let mediaOwnership = FRESH_OWNERSHIP
  const completedMedia = new Map<string, RetainedChatImage>()
  const submittedAttachments = new Set<string>()
  const replyAttachments = new Set<string>()

  /** False for a late piece of a response that a newer one replaced. What the
   *  server wrote itself belongs to no response. */
  const admits = (response: KeeperStreamResponse | undefined): boolean => {
    if (response === undefined) return true
    const admitted = admitOwner(mediaOwnership, { kind: 'observed_response', ...response })
    if (admitted.accept) mediaOwnership = admitted.ownership
    return admitted.accept
  }

  const startAttempt = (attempt: ChatRuntimeAttempt | null) => {
    mediaOwnership = retireAttempt(mediaOwnership)
    // The live reply is replaced. Keep the input and the retired response
    // boundary, but none of the previous attempt's gallery or deduplication.
    completedMedia.clear()
    replyAttachments.clear()
    callbacks.onAttemptStarted?.(attempt)
  }

  const apply = (event: KeeperChatStreamEvent, isOpening: boolean): void => {
    switch (event.type) {
      case 'RUN_STARTED': {
        // The response head: how the server took the request. Only a direct
        // response has one; the observer gets the operation's frames.
        const { state, interactive } = event.acceptance
        callbacks.onAccepted?.({
          state,
          controlToken: interactive?.chatControlToken ?? null,
          interruptProblem: interactive ? interruptProblemOf(interactive) : null,
        })
        return
      }
      case 'RUN_FINISHED':
        terminal = true
        if (event.outcome === 'cancelled') callbacks.onCancelled?.()
        else callbacks.onFinished?.()
        return
      case 'RUN_ERROR': {
        const { onRefused, onStopped, onError } = callbacks
        // A response that opens with an error is for a message no run was started for. Unless the code says that the
        // server does not have it, the response ends as a cut one does and the request is looked up.
        const isRefusal = isOpening && onRefused !== undefined
        if (isRefusal && !isMessageRefused(event.code)) return
        terminal = true
        if (event.code === TURN_CANCELLED && onStopped) onStopped()
        else (isRefusal ? onRefused : onError)?.(event.message)
        return
      }
      case 'TEXT_MESSAGE_CONTENT':
        if (admits(event.response)) callbacks.onTextDelta?.(event.delta)
        return
      case 'REASONING_MESSAGE_CONTENT':
        if (admits(event.response)) callbacks.onThinkingDelta?.(event.delta, blockKey(event))
        return
      case 'TOOL_CALL_START':
        callbacks.onToolStart?.(event.toolCallName, event.toolCallId, event.streamKey)
        return
      case 'TOOL_CALL_ARGS':
        callbacks.onToolArgsDelta?.(event.toolCallId, event.delta, event.streamKey)
        return
      case 'TOOL_CALL_END':
        callbacks.onToolEnd?.(event.toolCallId, event.streamKey)
        return
      case 'masc.KEEPER_TURN_STARTED':
        callbacks.onTurnStarted?.()
        return
      case 'masc.KEEPER_MODEL_CONTENT_ACTIVITY':
        callbacks.onModelActivity?.()
        return
      case 'masc.KEEPER_CHAT_BATCH_BOUND':
        callbacks.onBatchBound?.(event.operationId, event.executionId)
        return
      case 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED':
        startAttempt(event.attempt)
        return
      case 'masc.KEEPER_PROVIDER_RETRY':
        callbacks.onProviderRetry?.(event.retry)
        return
      case 'masc.KEEPER_STREAM_MESSAGE_START':
        admits(event.response)
        return
      case 'masc.KEEPER_THINKING_SNAPSHOT':
        if (admits(event.response)) callbacks.onThinkingSnapshot?.(event.snapshot, blockKey(event))
        return
      case 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED':
        callbacks.onToolArgsSnapshot?.(event.toolCallId, event.snapshot, event.streamKey)
        return
      case 'masc.KEEPER_TOOL_CALL_ADMITTED':
        callbacks.onToolAdmitted?.(event.toolCallName, event.toolCallId, event.streamKey)
        return
      case 'masc.KEEPER_TOOL_RESULT_READY':
        callbacks.onToolResultReady?.(event)
        return
      case 'masc.KEEPER_NATIVE_TOOL_START': {
        const row = nativeRow(event)
        callbacks.onToolStart?.(event.toolCallName ?? 'native_tool', row.toolCallId, row.streamKey)
        return
      }
      case 'masc.KEEPER_NATIVE_TOOL_PROGRESS': {
        const progressLabel = formatNativeProgressLabel(event.progress)
        if (progressLabel) {
          callbacks.onNativeToolProgress?.({ ...nativeRow(event), toolName: event.toolCallName, progressLabel })
        }
        return
      }
      case 'masc.KEEPER_NATIVE_TOOL_END':
        callbacks.onNativeToolEnd?.({
          ...nativeRow(event),
          toolName: event.toolCallName,
          ...formatNativeCompletionSummary(event.completion),
        })
        return
      case 'masc.KEEPER_TOOL_APPROVAL_REQUESTED':
        callbacks.onToolApprovalRequested?.(event)
        return
      case 'masc.KEEPER_TOOL_APPROVAL_SETTLED':
        callbacks.onToolApprovalSettled?.(event)
        return
      case 'masc.KEEPER_ATTACHMENT': {
        if (!admits(event.response)) return
        const seen = event.role === 'user' ? submittedAttachments : replyAttachments
        const key = JSON.stringify([event.role, event.streamKey, event.attachment.attachment_id])
        if (seen.has(key)) return
        seen.add(key)
        callbacks.onAttachment?.(event)
        return
      }
      case 'masc.KEEPER_MEDIA_DELTA': {
        // Only a picture that the workspace keeps is drawn.
        if (event.sourceType !== 'base64'
          || !isWorkspaceMediaPath(event.mediaRef) || !isWorkspaceRasterMime(event.mediaType)) return
        const key = blockKey(event)
        if (!admits(event.response) || completedMedia.has(key)) return
        completedMedia.set(key, { path: event.mediaRef, workspaceEpoch: params.startEpoch })
        callbacks.onRetainedImages?.([...completedMedia.values()])
        return
      }
      case 'masc.KEEPER_STREAM_PROTOCOL_ERROR':
        callbacks.onStreamProtocolError?.({
          message: [event.kind, event.eventType && `event=${event.eventType}`, event.reason].filter(Boolean).join(' · '),
          quarantinedStreamKey: event.quarantinedStreamKey,
        })
        return
      case 'masc.KEEPER_CONTINUATION_CHECKPOINT':
        callbacks.onContinuationCheckpoint?.(event.message)
        return
      case 'masc.KEEPER_REPLY_DETAILS':
        callbacks.onReplyDetails?.(event.reply, event.turnRef, event.turnOutcome)
        return
      default: {
        const unhandled: never = event
        return unhandled
      }
    }
  }

  /** A frame that cannot be read is a broken stream. The server did open or end
   *  the run, or start the attempt, even if what it says beside that is lost. */
  const reportUnreadable = (frame: Record<string, unknown>, message: string) => {
    if (frame.type === 'RUN_STARTED' || frame.type === 'RUN_FINISHED' || frame.type === 'RUN_ERROR') {
      terminal = true
      callbacks.onError?.(message)
      return
    }
    if (frame.name === 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED') startAttempt(null)
    callbacks.onStreamProtocolError?.({ message })
  }

  const dispatch = (frame: Record<string, unknown>): { readonly terminal: boolean } => {
    if (terminal) return { terminal }
    const isOpening = !isOpened
    isOpened = true
    let event: KeeperChatStreamEvent | null
    try {
      event = decodeKeeperChatEvent(frame)
    } catch (error) {
      reportUnreadable(frame, error instanceof Error ? error.message : String(error))
      return { terminal }
    }
    if (event !== null) apply(event, isOpening)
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
