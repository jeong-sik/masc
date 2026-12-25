/**
 * Whose operations stream into this chat: the ones this tab sent, and the ones
 * another window started, which the chat follows through the observer. One
 * reply must have one owner, so each side asks here before it draws.
 */

import {
  type ChatFramePosition,
  chatFramePositionKey,
  compareChatFramePosition,
} from '../../lib/keeper-chat-frame-position'
import type { ChatStreamFrameDispatcher } from './chat-stream-frames'

const MAX_SEEN_POSITIONS = 4096
const MAX_FOLLOWED = 100
const MAX_OWN_IDS = 200

/** The request this tab streams. `executionId` is the request's own id until the server binds it to a batch. */
interface StreamingOperation {
  readonly operationId: string
  readonly executionId: string
}

/** One operation of another window, as far as this chat has followed it. */
export interface FollowedOperation {
  readonly operationId: string
  executionId: string
  readonly assistantId: string
  dispatcher: ChatStreamFrameDispatcher | null
  cancelPendingDeltas: (() => void) | null
  // Insertion order; the oldest positions leave first and raise the watermark.
  readonly seenPositions: Map<string, ChatFramePosition>
  evictedWatermark: ChatFramePosition | null
  entryCreated: boolean
  terminal: boolean
  completedAtHistorySeq: number | null
  shadowed: boolean
}

/** The transcript row that shows a followed reply until the history has it. */
const FOLLOWED_REPLY_PREFIX = 'obs-asst-'

export function isFollowedReplyId(entryId: string): boolean {
  return entryId.startsWith(FOLLOWED_REPLY_PREFIX)
}

export function followedOperation(
  operationId: string,
  settled?: Partial<Pick<FollowedOperation, 'executionId' | 'completedAtHistorySeq' | 'shadowed'>>,
): FollowedOperation {
  return {
    operationId,
    executionId: operationId,
    assistantId: `${FOLLOWED_REPLY_PREFIX}${operationId}`,
    dispatcher: null,
    cancelPendingDeltas: null,
    seenPositions: new Map(),
    evictedWatermark: null,
    entryCreated: false,
    terminal: settled !== undefined,
    completedAtHistorySeq: null,
    shadowed: false,
    ...settled,
  }
}

/** False when this frame was read before. */
export function recordFramePosition(operation: FollowedOperation, position: ChatFramePosition): boolean {
  const key = chatFramePositionKey(position)
  const watermark = operation.evictedWatermark
  if ((watermark !== null && compareChatFramePosition(position, watermark) <= 0) || operation.seenPositions.has(key)) {
    return false
  }
  operation.seenPositions.set(key, position)
  while (operation.seenPositions.size > MAX_SEEN_POSITIONS) {
    const oldest = operation.seenPositions.entries().next().value
    if (oldest === undefined) break
    const [oldestKey, oldestPosition] = oldest
    operation.seenPositions.delete(oldestKey)
    if (operation.evictedWatermark === null || compareChatFramePosition(oldestPosition, operation.evictedWatermark) > 0) {
      operation.evictedWatermark = oldestPosition
    }
  }
  return true
}

export interface ChatOperations {
  /** The request that holds this tab's live stream, or null. */
  readonly streaming: () => StreamingOperation | null
  readonly isStreaming: () => boolean
  readonly beginStreaming: (operationId: string) => void
  readonly bindStreaming: (operation: StreamingOperation) => void
  readonly endStreaming: () => void
  /** Marks an operation as this tab's, so the observer's copy of it is not drawn. */
  readonly claim: (id: string) => void
  readonly isOwn: (id: string) => boolean

  readonly followed: (operationId: string) => FollowedOperation | undefined
  readonly follow: (operation: FollowedOperation) => void
  readonly isExecutionFollowed: (executionId: string, exceptOperationId: string) => boolean
  /** Stops following this execution, which this tab now draws itself. Answers the rows to remove. */
  readonly shadowExecution: (executionId: string) => readonly string[]

  /** Numbers the reads of the latest history page, to tell which began after a followed reply ended. */
  readonly historyReadStarted: () => number
  readonly historyReads: () => number
  readonly endedBeforeRead: (readSeq: number) => ReadonlySet<string>

  /** The chat shows another Keeper or session: no operation belongs to it any more. */
  readonly forget: () => void
}

export function createChatOperations(): ChatOperations {
  const followed = new Map<string, FollowedOperation>()
  const own = new Set<string>()
  let streaming: StreamingOperation | null = null
  let isStreaming = false
  let historyReads = 0

  const isExecutionOf = (operation: FollowedOperation, executionId: string) =>
    operation.operationId === executionId || operation.executionId === executionId

  const evictFollowed = (exceptOperationId: string) => {
    let oldest: string | undefined
    for (const [id, candidate] of followed) {
      if (id === exceptOperationId) continue
      if (candidate.terminal || candidate.shadowed) return followed.delete(id)
      oldest ??= id
    }
    return oldest !== undefined && followed.delete(oldest)
  }

  return {
    streaming: () => streaming,
    isStreaming: () => isStreaming,
    beginStreaming: (operationId) => {
      isStreaming = true
      streaming = { operationId, executionId: operationId }
    },
    bindStreaming: (operation) => {
      streaming = operation
    },
    endStreaming: () => {
      isStreaming = false
      streaming = null
    },
    claim: (id) => {
      own.delete(id)
      own.add(id)
      while (own.size > MAX_OWN_IDS) {
        const oldest = own.values().next().value
        if (oldest === undefined) break
        own.delete(oldest)
      }
    },
    isOwn: (id) => own.has(id)
      || (isStreaming && streaming !== null && (streaming.operationId === id || streaming.executionId === id)),

    followed: (operationId) => followed.get(operationId),
    follow: (operation) => {
      followed.set(operation.operationId, operation)
      while (followed.size > MAX_FOLLOWED) {
        if (!evictFollowed(operation.operationId)) break
      }
    },
    isExecutionFollowed: (executionId, exceptOperationId) => {
      for (const candidate of followed.values()) {
        if (candidate.operationId === exceptOperationId || candidate.shadowed) continue
        if (isExecutionOf(candidate, executionId)) return true
      }
      return false
    },
    shadowExecution: (executionId) => {
      const drawn: string[] = []
      for (const operation of followed.values()) {
        if (operation.shadowed || !isExecutionOf(operation, executionId)) continue
        operation.shadowed = true
        operation.terminal = true
        operation.cancelPendingDeltas?.()
        if (operation.entryCreated) drawn.push(operation.assistantId)
      }
      return drawn
    },

    historyReadStarted: () => ++historyReads,
    historyReads: () => historyReads,
    endedBeforeRead: (readSeq) => {
      const ended = new Set<string>()
      for (const operation of followed.values()) {
        if (operation.terminal && operation.completedAtHistorySeq !== null && readSeq > operation.completedAtHistorySeq) {
          ended.add(operation.operationId)
        }
      }
      return ended
    },

    forget: () => {
      for (const operation of followed.values()) operation.cancelPendingDeltas?.()
      followed.clear()
      own.clear()
    },
  }
}
