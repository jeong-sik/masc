/** Draws the replies of operations another window started, from the observer's copy of their events. */

import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { isRecord } from '../../lib/type-guards'
import { createAssistantStream, type AssistantStreamHost, type EntryUpdate } from './chat-assistant-stream'
import { hasSettledOperation } from './chat-blocks'
import {
  followedOperation,
  recordFramePosition,
  type ChatOperations,
  type FollowedOperation,
} from './chat-operations'
import { pendingSubmission } from './chat-pending-submissions'
import type { ChatRead } from './chat-reads'
import type { ChatMessages } from './keeper-chat-messages'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import type { KeeperObserverChatSignal } from './keeper-observer-events'
import type { ChatDeliveryState, ChatTranscriptEntry } from './types'

type OperationEvent = Extract<KeeperObserverChatSignal, { readonly kind: 'chat_operation_event' }>

function isSettledIn(entries: readonly ChatTranscriptEntry[], operationId: string): boolean {
  if (hasSettledOperation(entries, operationId)) return true
  return entries.some(
    (entry) =>
      entry.role === 'assistant'
      && (entry.operationId === operationId || entry.replyOperationId === operationId)
      && (entry.deliveryState === 'Delivered' || entry.deliveryState === 'Cut_recovered'),
  )
}

/** The execution a batch event binds its operation to. */
function boundExecution(event: Record<string, unknown>): string | null {
  if (event.type !== 'CUSTOM' || event.name !== 'masc.KEEPER_CHAT_BATCH_BOUND' || !isRecord(event.value)) return null
  const id = event.value.execution_id
  return typeof id === 'string' && id.trim() !== '' ? id.trim() : null
}

export function createObserverFollower(chat: {
  readonly keeperName: string
  readonly isActive: () => boolean
  readonly operations: ChatOperations
  readonly messages: Pick<ChatMessages, 'drawn' | 'edit' | 'updateEntry'>
  readonly streamHost: AssistantStreamHost
  readonly refresh: (...reads: ChatRead[]) => void
}): (event: OperationEvent) => void {
  const { keeperName, isActive, operations, messages, streamHost, refresh } = chat

  /** This tab, another followed operation or the transcript already shows the execution's reply. */
  const isDrawnElsewhere = (executionId: string, operationId: string) =>
    operations.isOwn(executionId)
    || operations.isExecutionFollowed(executionId, operationId)
    || isSettledIn(messages.drawn(keeperName), executionId)

  const startFollowing = (operationId: string): FollowedOperation => {
    const epoch = currentSessionEpoch()
    const followed = followedOperation(operationId)
    const { assistantId } = followed
    const isDrawing = () => isActive() && !followed.shadowed && isEpochCurrent(epoch)

    const updateAssistant = (update: EntryUpdate, initialDelivery: ChatDeliveryState = 'Streaming') => {
      if (!isDrawing()) return
      messages.edit(keeperName, (entries) => {
        if (entries.some((entry) => entry.id === assistantId)) {
          return entries.map((entry) => (entry.id === assistantId ? update(entry) : entry))
        }
        if (followed.entryCreated) return entries
        const { executionId } = followed
        if (isSettledIn(entries, operationId) || (executionId !== operationId && isSettledIn(entries, executionId))) {
          followed.terminal = true
          return entries
        }
        followed.entryCreated = true
        return [...entries, update({
          id: assistantId,
          role: 'assistant',
          content: '',
          ts: Date.now() / 1000,
          operationId,
          replyOperationId: executionId !== operationId ? executionId : undefined,
          deliveryState: initialDelivery,
        })]
      })
    }

    const stream = createAssistantStream(streamHost, {
      assistantId,
      userId: `user-${operationId}`,
      initialAcceptedByServer: true,
      updateAssistant,
      updateExistingAssistant: (update) => {
        if (isDrawing()) messages.updateEntry(assistantId, update)
      },
      onBatchBound: (memberId, executionId) => {
        if (memberId !== operationId || followed.shadowed) return
        if (isDrawnElsewhere(executionId, operationId)) {
          followed.shadowed = true
          followed.terminal = true
          followed.cancelPendingDeltas?.()
          if (followed.entryCreated) {
            messages.edit(keeperName, (entries) => entries.some((entry) => entry.id === assistantId)
              ? entries.filter((entry) => entry.id !== assistantId)
              : entries)
          }
          return
        }
        followed.executionId = executionId
        if (followed.entryCreated) {
          messages.updateEntry(assistantId, (entry) => ({ ...entry, replyOperationId: executionId }))
        }
      },
    })
    followed.dispatcher = createChatStreamFrameDispatcher({
      operationId,
      startEpoch: epoch,
      callbacks: stream.callbacks,
    })
    followed.cancelPendingDeltas = stream.cancelPending
    return followed
  }

  return ({ operationId, position, agUiEvent }) => {
    if (!isActive()) return
    const submission = pendingSubmission(operationId)
    if (submission) {
      if (!submission.inFlight
        && (agUiEvent.type === 'RUN_STARTED' || agUiEvent.type === 'RUN_FINISHED' || agUiEvent.type === 'RUN_ERROR')) {
        refresh('delivery')
      }
      return
    }
    if (operations.isOwn(operationId)) return

    let followed = operations.followed(operationId)
    if (followed) {
      if (followed.shadowed || followed.terminal) return
      if (position !== null && !recordFramePosition(followed, position)) return
    } else {
      if (isSettledIn(messages.drawn(keeperName), operationId)) return
      const begin = (operation: FollowedOperation) => {
        if (position !== null) recordFramePosition(operation, position)
        operations.follow(operation)
        return operation
      }
      // The observer never gets a response head (RUN_STARTED): a lone run
      // end is how it learns that an operation it did not follow settled.
      if (agUiEvent.type === 'RUN_FINISHED') {
        begin(followedOperation(operationId, { completedAtHistorySeq: operations.historyReads() }))
        refresh('history', 'queue', 'waiting')
        return
      }
      const executionId = boundExecution(agUiEvent)
      if (executionId && isDrawnElsewhere(executionId, operationId)) {
        begin(followedOperation(operationId, {
          executionId, completedAtHistorySeq: operations.historyReads(), shadowed: true,
        }))
        return
      }
      followed = begin(startFollowing(operationId))
    }

    if (!followed.dispatcher) return
    const outcome = followed.dispatcher.dispatch(agUiEvent)
    if (outcome.terminal && !followed.shadowed) {
      followed.terminal = true
      followed.completedAtHistorySeq = operations.historyReads()
      refresh('history', 'queue', 'waiting')
    }
  }
}
