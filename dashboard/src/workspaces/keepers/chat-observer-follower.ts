/** Draws the replies of operations another window started, from the observer's copy of their events. */

import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { createAssistantStream, type AssistantStreamHost, type EntryUpdate } from './chat-assistant-stream'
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

interface ObserverFollower {
  /** Draws an event of an operation that another window started. */
  readonly receive: (event: OperationEvent) => void
  /** Draws what the reply still being written has said by now. */
  readonly followRunning: (entries: readonly ChatTranscriptEntry[]) => void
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
        if (memberId === operationId) bindExecution(followed, executionId)
      },
      onWaiting: () => refresh('history'),
    })
    followed.dispatcher = createChatStreamFrameDispatcher({
      operationId,
      startEpoch: epoch,
      callbacks: {
        ...stream.callbacks,
        onAttemptStarted: (attempt) => {
          followed.drawnFrom = null
          stream.callbacks.onAttemptStarted?.(attempt)
        },
      },
    })
    followed.stream = stream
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

  /** The request ended while its events did not come here. */
  const end = (followed: FollowedOperation, { state, failureDetail }: RecoveredReply) => {
    const callbacks = followed.entryCreated ? followed.stream?.callbacks : undefined
    if (state === 'Succeeded') callbacks?.onFinished?.()
    else if (state === 'Cancelled') callbacks?.onCancelled?.()
    else callbacks?.onError?.(failureDetail ?? acceptedReplyState(state).detail ?? state)
    settle(followed)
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

  /**
   * Reads what the reply said before its events came here. The events that come meanwhile wait and go on from there.
   * When the journal cannot be read, the reply is drawn from where they begin.
   */
  const drawFromJournal = async (followed: FollowedOperation) => {
    const held = [...followed.held ?? []]
    followed.held = held
    const read = await recoverCutReplyFromJournal(keeperName, followed.operationId, {
      ownership: streamHost.ownership, wordsWhen: 'running',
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
      } else if (!finished) {
        // The words of a turn that has finished are stored, and the next turn has said nothing yet.
        attemptSeq = drawSoFar(followed, read.value)
      }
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
    catchUp: () => {
      for (const followed of operations.unended()) void drawFromJournal(followed)
    },
  }
}
