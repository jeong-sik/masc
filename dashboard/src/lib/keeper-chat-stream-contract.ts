// What the chat reads of a Keeper chat stream. schemas/sse.ts reads a frame into
// one of these events, once. A field that the chat does not use is not here.
import type { AttachmentRef } from '../api/attachments'

export const KEEPER_OPERATION_STATES = ['Queued', 'Running', 'Succeeded', 'Failed', 'Cancelled'] as const
export type KeeperOperationState = (typeof KEEPER_OPERATION_STATES)[number]

export const KEEPER_INTERACTIVE_OUTCOMES = ['applied', 'stale_control', 'paused', 'replayed'] as const

/** Why an applied interactive submit did not interrupt the turn it named. */
export const KEEPER_INTERRUPT_SKIPPED = [
  'not_current', 'settling', 'maintenance_running', 'held_by_autonomous_turn',
] as const
export type KeeperInterruptSkipped = (typeof KEEPER_INTERRUPT_SKIPPED)[number]

export interface KeeperInteractiveReceipt {
  readonly outcome: (typeof KEEPER_INTERACTIVE_OUTCOMES)[number]
  readonly chatControlToken: string
  /** The public failure of the interrupt that the submit asked for. */
  readonly interruptError?: { readonly message: string; readonly code: string }
  readonly interruptSkipped?: KeeperInterruptSkipped
}

/** How the server took the message: metadata.masc of the RUN_STARTED that a
 *  Keeper chat response opens with. */
export interface KeeperRunAcceptance {
  readonly state: KeeperOperationState
  readonly interactive?: KeeperInteractiveReceipt
}

/** What the provider said about the end of a tool that it ran itself
 *  (Runtime_native_tools.completion). No kind is a success verdict: an exit
 *  status or an error flag that it did not report is null. */
export type KeeperNativeToolCompletion = { readonly exit_code: number | null } & (
  | {
      readonly kind:
        | 'end_observed'
        | 'completion_unrecorded'
        | 'completion_reported'
        | 'error_reported'
        | 'decline_reported'
    }
  | { readonly kind: 'result_received'; readonly is_error: boolean | null }
  | { readonly kind: 'unrecognized_status'; readonly status: string }
)

export type KeeperNativeToolProgress =
  | { readonly kind: 'output_observed'; readonly byte_count: number }
  | { readonly kind: 'message_reported'; readonly message: string }
  // Provider-reported elapsed seconds, independent of local arrival timers.
  | { readonly kind: 'heartbeat_reported'; readonly elapsed_seconds: number }
  | {
      readonly kind: 'retry_reported'
      readonly attempt: number
      readonly max_retries: number
      readonly error_category: string
    }
  | { readonly kind: 'retry_cleared' }

/** The provider response that a piece of the reply belongs to. */
export interface KeeperStreamResponse {
  readonly contentGeneration: number
  readonly streamScope: number
}

/** One block of one provider response. */
export interface KeeperStreamBlock {
  readonly response: KeeperStreamResponse
  readonly index: number
}

/** The call of the reply that a tool frame is about. */
export interface KeeperToolOccurrence {
  /** The call's place in the stream. */
  readonly streamKey: string
  /** The provider's id for the call, which approvals, history rows and tool
   *  outputs carry too. Not every provider gives one. */
  readonly toolCallId?: string
}

type NativeToolOccurrence = KeeperToolOccurrence & { readonly toolCallName?: string }

/** `type` is the AG-UI type, or the name of a CUSTOM frame. */
export type KeeperChatStreamEvent =
  | { readonly type: 'RUN_STARTED'; readonly acceptance: KeeperRunAcceptance }
  // The run that ends here did not fail; a cancelled one was cancelled while it
  // waited in the queue.
  | { readonly type: 'RUN_FINISHED'; readonly outcome: 'success' | 'cancelled' }
  | { readonly type: 'RUN_ERROR'; readonly message: string; readonly code?: string }
  // Text without a response is text that the server wrote itself.
  | { readonly type: 'TEXT_MESSAGE_CONTENT'; readonly delta: string; readonly response?: KeeperStreamResponse }
  | (KeeperStreamBlock & { readonly type: 'REASONING_MESSAGE_CONTENT'; readonly delta: string })
  | (KeeperToolOccurrence & { readonly type: 'TOOL_CALL_START'; readonly toolCallName: string })
  | (KeeperToolOccurrence & { readonly type: 'TOOL_CALL_ARGS'; readonly delta: string })
  | (KeeperToolOccurrence & { readonly type: 'TOOL_CALL_END' })
  | { readonly type: 'masc.KEEPER_TURN_STARTED' }
  | { readonly type: 'masc.KEEPER_MODEL_CONTENT_ACTIVITY' }
  | { readonly type: 'masc.KEEPER_CHAT_BATCH_BOUND'; readonly operationId: string; readonly executionId: string }
  | {
      readonly type: 'masc.KEEPER_RUNTIME_ATTEMPT_STARTED'
      readonly attempt: { readonly runtimeId: string | null; readonly attemptIndex: number | null }
    }
  | {
      readonly type: 'masc.KEEPER_PROVIDER_RETRY'
      readonly retry: {
        readonly runtimeId: string
        readonly attempt: number
        readonly maxRetries: number
        readonly delayMs: number
        readonly errorStatus: number | null
      }
    }
  | { readonly type: 'masc.KEEPER_STREAM_MESSAGE_START'; readonly response: KeeperStreamResponse }
  | (KeeperStreamBlock & { readonly type: 'masc.KEEPER_THINKING_SNAPSHOT'; readonly snapshot: string })
  // A provider snapshot that rewrites the arguments that TOOL_CALL_ARGS built.
  | (KeeperToolOccurrence & { readonly type: 'masc.KEEPER_TOOL_CALL_ARGS_REPLACED'; readonly snapshot: string })
  | (KeeperToolOccurrence & { readonly type: 'masc.KEEPER_TOOL_CALL_ADMITTED'; readonly toolCallName: string })
  | (KeeperToolOccurrence & {
      readonly type: 'masc.KEEPER_TOOL_RESULT_READY'
      readonly executionId: string
      readonly isError?: boolean
    })
  | (NativeToolOccurrence & { readonly type: 'masc.KEEPER_NATIVE_TOOL_START' })
  | (NativeToolOccurrence & {
      readonly type: 'masc.KEEPER_NATIVE_TOOL_PROGRESS'
      readonly progress: KeeperNativeToolProgress
    })
  | (NativeToolOccurrence & {
      readonly type: 'masc.KEEPER_NATIVE_TOOL_END'
      readonly completion: KeeperNativeToolCompletion
    })
  | {
      readonly type: 'masc.KEEPER_TOOL_APPROVAL_REQUESTED'
      readonly approvalId: string
      readonly streamKey?: string
      readonly toolCallId?: string
      readonly toolName: string
      readonly args?: string
      readonly question?: string
      readonly because?: string
    }
  | {
      readonly type: 'masc.KEEPER_TOOL_APPROVAL_SETTLED'
      readonly approvalId: string
      readonly toolCallId?: string
      readonly outcome: string
    }
  | {
      readonly type: 'masc.KEEPER_ATTACHMENT'
      readonly attachment: AttachmentRef
      readonly role: 'user' | 'assistant' | 'tool'
      /** Only a tool result carrying a position can update a tool card. */
      readonly streamKey?: string
      readonly toolCallId?: string
      readonly response?: KeeperStreamResponse
    }
  | (KeeperStreamBlock & {
      readonly type: 'masc.KEEPER_MEDIA_DELTA'
      readonly mediaType: string
      readonly sourceType: string
      readonly mediaRef: string
    })
  | {
      readonly type: 'masc.KEEPER_STREAM_PROTOCOL_ERROR'
      readonly kind: string
      readonly eventType?: string
      readonly reason?: string
      /** The tool call that the server set aside. */
      readonly quarantinedStreamKey?: string
    }
  | { readonly type: 'masc.KEEPER_CONTINUATION_CHECKPOINT'; readonly message?: string }
  | {
      readonly type: 'masc.KEEPER_REPLY_DETAILS'
      readonly reply: string
      readonly turnRef: string
      readonly turnOutcome: string
    }
