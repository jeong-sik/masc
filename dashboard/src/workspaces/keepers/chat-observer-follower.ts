/**
 * Draws the replies that this tab does not stream, from the observer's copy of their events: those of operations
 * another window started, and the rest of one whose own stream was cut.
 */

import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ChatFramePosition } from '../../lib/keeper-chat-frame-position'
import { scheduleSseRetry } from '../../lib/sse-reader'
import {
  createAssistantStream,
  type AssistantStream,
  type AssistantStreamHost,
  type EntryUpdate,
} from './chat-assistant-stream'
import {
  followedOperation,
  recordFramePosition,
  type ChatOperations,
  type FollowedEvent,
  type FollowedOperation,
} from './chat-operations'
import { pendingSubmission } from './chat-pending-submissions'
import { hasSettledOperation, unendedOperationId } from './chat-receipts'
import type { ChatRead } from './chat-reads'
import { recoverCutReplyFromJournal, type RecoveredReply } from './chat-reply-journal'
import type { ChatMessages } from './keeper-chat-messages'
import { createChatStreamFrameDispatcher } from './chat-stream-frames'
import { acceptedReplyState } from './chat-stream-notices'
import type { KeeperObserverChatSignal } from './keeper-observer-events'
import type { ChatDeliveryState, ChatTranscriptEntry } from './types'

type OperationEvent = Extract<KeeperObserverChatSignal, { readonly kind: 'chat_operation_event' }>

/** How often the journal of a reply is read again after it could not be read. The waits add up to half a minute. */
const MAX_REREADS = 5

/** A reply that this tab streamed, and that goes on without its stream. */
export interface CutReply {
  readonly operationId: string
  readonly executionId: string
  /** The row that shows it. */
  readonly assistantId: string
  /** Draws in that row. */
  readonly stream: AssistantStream
  /** The last frame that was drawn. */
  readonly readTo: ChatFramePosition | null
}

export interface ObserverFollower {
  /** Draws an event of an operation that this tab does not stream. */
  readonly receive: (event: OperationEvent) => void
  /** Draws what the reply still being written has said by now. */
  readonly followRunning: (entries: readonly ChatTranscriptEntry[]) => void
  /** Goes on with a reply in its row. */
  readonly followCut: (cut: CutReply) => void
  /** Draws what the followed replies said while the observer was away. */
  readonly catchUp: () => void
}

function isSettledIn(entries: readonly ChatTranscriptEntry[], operationId: string): boolean {
  if (hasSettledOperation(entries, operationId)) return true
  return entries.some(
    (entry) =>
      entry.role === 'assistant'
      && (entry.operationId === operationId || entry.replyOperationId === operationId)
      && (entry.deliveryState === 'Delivered' || entry.deliveryState === 'Cut_recovered'),
  )
}

export function createObserverFollower(chat: {
  readonly keeperName: string
  readonly isActive: () => boolean
  readonly operations: ChatOperations
  readonly messages: Pick<ChatMessages, 'drawn' | 'edit' | 'updateEntry'>
  readonly streamHost: AssistantStreamHost
  readonly refresh: (...reads: ChatRead[]) => void
}): ObserverFollower {
  const { keeperName, isActive, operations, messages, streamHost, refresh } = chat

  /** This tab, another followed operation or the transcript already shows the execution's reply. */
  const isDrawnElsewhere = (executionId: string, operationId: string) =>
    operations.isOwn(executionId)
    || operations.isExecutionFollowed(executionId, operationId)
    || isSettledIn(messages.drawn(keeperName), executionId)

  /** The server answers the operation in this execution, which can answer others too. One row shows its reply. */
  const bindExecution = (followed: FollowedOperation, executionId: string) => {
    const { operationId, assistantId } = followed
    if (followed.shadowed) return
    if (isDrawnElsewhere(executionId, operationId)) {
      followed.shadowed = true
      followed.terminal = true
      followed.stream?.cancelPending()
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
  }

  /** Every event of the operation goes to `stream` from here on. */
  const drawWith = (followed: FollowedOperation, stream: AssistantStream) => {
    followed.stream = stream
    followed.dispatcher = createChatStreamFrameDispatcher({
      operationId: followed.operationId,
      startEpoch: currentSessionEpoch(),
      callbacks: {
        ...stream.callbacks,
        onBatchBound: (memberId, executionId) => {
          if (memberId === followed.operationId) bindExecution(followed, executionId)
        },
        onAttemptStarted: (attempt) => {
          followed.drawnFrom = null
          stream.callbacks.onAttemptStarted?.(attempt)
        },
      },
    })
  }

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
          isFollowed: true,
        })]
      })
    }

    drawWith(followed, createAssistantStream(streamHost, {
      assistantId,
      userId: `user-${operationId}`,
      initialAcceptedByServer: true,
      updateAssistant,
      updateExistingAssistant: (update) => {
        if (isDrawing()) messages.updateEntry(assistantId, update)
      },
      onWaiting: () => refresh('history'),
    }))
    return followed
  }

  const settle = (followed: FollowedOperation) => {
    followed.terminal = true
    followed.completedAtHistorySeq = operations.historyReads()
    refresh('history', 'queue', 'waiting')
  }

  const draw = (followed: FollowedOperation, { position, agUiEvent }: FollowedEvent) => {
    const outcome = followed.dispatcher?.dispatch(agUiEvent)
    if (position !== null) {
      followed.drawnFrom ??= position.seq
      followed.drawnTo = Math.max(followed.drawnTo, position.seq)
    }
    // The words of this event were read with the ones before it. What a tool did, only the event tells.
    const { journal } = followed
    if (journal !== null && followed.drawnTo <= journal.seq) followed.stream?.showWords(journal.text)
    if (outcome?.terminal && !followed.shadowed) settle(followed)
  }

  /** Draws the words that the journal has of the reply. Answers the position that its last attempt began at. */
  const drawSoFar = (followed: FollowedOperation, { text, lastSeq, attempt }: RecoveredReply): number => {
    // The words were not read, or an event that is drawn could not be written to the journal.
    if (lastSeq === null || lastSeq < followed.drawnTo) return 0
    // What was drawn before this attempt began is of one that was given up.
    if (attempt !== null && (followed.drawnFrom === null || followed.drawnFrom < attempt.seq)) {
      followed.stream?.callbacks.onAttemptStarted?.(attempt)
      followed.drawnFrom = attempt.seq
      followed.drawnTo = Math.max(followed.drawnTo, attempt.seq)
    }
    followed.journal = { seq: lastSeq, text }
    followed.stream?.showWords(text)
    return attempt?.seq ?? 0
  }

  /** The request ended while its events did not come here. */
  const end = (followed: FollowedOperation, read: RecoveredReply) => {
    const { state, turnRef, failureDetail } = read
    if (followed.entryCreated) {
      if (state === 'Succeeded') {
        // The row has a part of the answer, and the history can take a while to bring all of it.
        drawSoFar(followed, read)
        messages.updateEntry(followed.assistantId, (entry) => ({ ...entry, turnRef: turnRef ?? entry.turnRef }))
        followed.stream?.callbacks.onFinished?.()
      } else if (state === 'Cancelled') {
        followed.stream?.callbacks.onCancelled?.()
      } else {
        followed.stream?.callbacks.onError?.(failureDetail ?? acceptedReplyState(state).detail ?? state)
      }
    }
    settle(followed)
  }

  /**
   * Reads what the reply said before its events came here. The events that come meanwhile wait and go on from there.
   * When the journal cannot be read, the reply is drawn from where they begin until a later read has the rest.
   */
  const drawFromJournal = async (followed: FollowedOperation, rereads = 0) => {
    followed.cancelReread?.()
    followed.cancelReread = null
    const held = [...followed.held ?? []]
    followed.held = held
    const read = await recoverCutReplyFromJournal(keeperName, followed.operationId, {
      ownership: streamHost.ownership, wordsWhen: 'running_or_succeeded',
    })
    // The chat shows something else now, or a later read took these events over.
    if (!isActive() || followed.held !== held) return
    followed.held = null
    let attemptSeq = 0
    if (read.ok) {
      const { state, finished, executionId } = read.value
      if (executionId !== null) bindExecution(followed, executionId)
      if (followed.terminal) return
      if (state !== 'Queued' && state !== 'Running') {
        end(followed, read.value)
        return
      }
      if (state === 'Queued') {
        // Its last turn stopped, for an approval as a rule, and what that turn said is stored whole.
        followed.stream?.showWords('')
      } else {
        // The start of its turn can have gone by unseen.
        if (followed.entryCreated) followed.stream?.callbacks.onModelActivity?.()
        // The words of a turn that has finished are stored, and the next turn has said nothing yet.
        if (!finished) attemptSeq = drawSoFar(followed, read.value)
      }
    } else if (read.error.retryable && rereads < MAX_REREADS) {
      followed.cancelReread = scheduleSseRetry(rereads, null, () => {
        if (isActive() && !followed.terminal) void drawFromJournal(followed, rereads + 1)
      })
    }
    for (const event of held) {
      if (followed.terminal) return
      // What came before the last attempt was given up with the attempt that said it.
      if (event.position === null || event.position.seq >= attemptSeq) draw(followed, event)
    }
  }

  const receive = ({ operationId, position, agUiEvent }: OperationEvent) => {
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
        createChatStreamFrameDispatcher({
          operationId,
          startEpoch: currentSessionEpoch(),
          callbacks: {
            // No row of the history tells it, so the message this tab sent would wait on the screen for good.
            onCancelled: () => {
              const { delivery, detail } = acceptedReplyState('Cancelled')
              messages.updateEntry(`user-${operationId}`, (entry) => ({
                ...entry, deliveryState: delivery, errorDetail: detail ?? undefined,
              }))
            },
          },
        }).dispatch(agUiEvent)
        refresh('history', 'queue', 'waiting')
        return
      }
      followed = begin(startFollowing(operationId))
      // The reply began before its events came here.
      if (position !== null && position.seq > 0) void drawFromJournal(followed)
    }

    if (followed.held !== null) followed.held.push({ position, agUiEvent })
    else draw(followed, { position, agUiEvent })
  }

  return {
    receive,
    followRunning: (entries) => {
      const operationId = unendedOperationId(entries)
      if (operationId === undefined || !isActive() || operations.isOwn(operationId)
        || pendingSubmission(operationId) || operations.followed(operationId)) return
      const followed = startFollowing(operationId)
      operations.follow(followed)
      void drawFromJournal(followed)
    },
    followCut: ({ operationId, executionId, assistantId, stream, readTo }) => {
      operations.release(operationId, executionId)
      const followed: FollowedOperation = {
        ...followedOperation(operationId),
        executionId,
        assistantId,
        entryCreated: true,
        // The stream drew every event up to this one. A copy of them can still be on its way.
        drawnFrom: readTo?.seq ?? null,
        drawnTo: readTo?.seq ?? -1,
        evictedWatermark: readTo,
      }
      drawWith(followed, stream)
      operations.follow(followed)
      messages.updateEntry(assistantId, (entry) => ({ ...entry, isFollowed: true }))
      void drawFromJournal(followed)
    },
    catchUp: () => {
      for (const followed of operations.unended()) void drawFromJournal(followed)
    },
  }
}
