import { useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { accessLost, isMoot } from '../../core/transport'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import type { AssistantStreamHost } from './chat-assistant-stream'
import { createObserverFollower, type ObserverFollower } from './chat-observer-follower'
import type { ChatOperations } from './chat-operations'
import {
  confirmSubmission,
  onSubmissionReleased,
  projectConfirmedSubmission,
  projectPendingSubmission,
  releasedSubmissions,
} from './chat-pending-submissions'
import { createChatReads, type ChatRead, type ChatReadRun, type ChatReads } from './chat-reads'
import type { BtwQuery } from './keeper-chat-btw'
import type { ChatHistory } from './keeper-chat-history'
import type { LiveTurnReadings } from './keeper-chat-live-turn'
import type { ChatMessages } from './keeper-chat-messages'
import type { ChatQueue } from './keeper-chat-queue'
import type { ChatScope } from './keeper-chat-scope'
import type { ChatSend } from './keeper-chat-send'
import { parseKeeperLiveObserverEvent } from './keeper-observer-events'
import { fetchKeeperWaitingInventoryApi } from './keeper-waiting-inventory-api'
import type { KeeperOwnership, KeeperWaitingInventoryData } from './types'

/** What keeps the chat of the Keeper on screen current. */
interface FollowedChat {
  readonly reads: ChatReads
  readonly observed: ObserverFollower
}

/** Reaches what keeps the chat current from anywhere in it. It does nothing while no Keeper is followed. */
interface ChatRefresh {
  readonly refresh: (...reads: ChatRead[]) => void
  readonly restart: (read: ChatRead) => void
  readonly followCut: ObserverFollower['followCut']
  readonly follow: (chat: FollowedChat | null) => void
}

export function useChatRefresh(): ChatRefresh {
  const followed = useRef<FollowedChat | null>(null)
  return {
    refresh: useCallback((...reads: ChatRead[]) => followed.current?.reads.refresh(...reads), []),
    restart: useCallback((read: ChatRead) => followed.current?.reads.restart(read), []),
    followCut: useCallback((cut) => followed.current?.observed.followCut(cut), []),
    follow: useCallback((chat: FollowedChat | null) => {
      followed.current = chat
    }, []),
  }
}

/** What the Keeper waits for, as it was last read. */
export interface WaitingRead {
  /** The last list that could be read. It stays when a later read fails. */
  readonly inventory: KeeperWaitingInventoryData | null
  /** A read requested since this list was received must settle before a write. */
  readonly refreshing: boolean
  /** Why the latest read failed. */
  readonly problem: string | null
}

const NOT_READ: WaitingRead = { inventory: null, problem: null, refreshing: false }

/**
 * Keeps the chat of one Keeper current: reads what it shows, and reads again
 * or draws along when the observer reports a change. Answers what the Keeper
 * waits for.
 */
export function useChatLive(keeperName: string, ownership: KeeperOwnership | undefined, chat: {
  readonly scope: ChatScope
  readonly messages: ChatMessages
  readonly history: ChatHistory
  readonly queue: ChatQueue
  readonly liveTurn: LiveTurnReadings
  readonly operations: ChatOperations
  readonly streamHost: AssistantStreamHost
  readonly send: ChatSend
  readonly btw: BtwQuery
  readonly follow: ChatRefresh['follow']
  readonly rereadAutonomous: () => void
}): WaitingRead {
  const { scope, operations, streamHost, rereadAutonomous, follow } = chat
  const { write, edit, drawn, updateEntry } = chat.messages
  const { loadLatest, dropEarlierRead, clearCursor, markLoading, forgetProblems } = chat.history
  const { markAsked: markQueueAsked, load: loadQueue, reset: resetQueue } = chat.queue
  const { receivePreview, invalidate: invalidateTurn, reset: resetTurn } = chat.liveTurn
  const { abandon: abandonSend } = chat.send
  const { abort: abortBtw, reset: resetBtw } = chat.btw
  const [waiting, setWaiting] = useState<WaitingRead>(NOT_READ)
  useEffect(() => setWaiting(NOT_READ), [keeperName])

  useEffect(() => {
    let stopped = false
    const isActive = () => !stopped && scope.shows(keeperName)

    const confirmDeliveries = async (run: ChatReadRun) => {
      const released = releasedSubmissions(keeperName).filter(([id]) => operations.streaming()?.operationId !== id)
      await Promise.all(released.map(async ([id, candidate]) => {
        const confirmed = await confirmSubmission(id, candidate, ownership, run)
        if (confirmed === null) return
        if (confirmed === 'never_received') {
          edit(keeperName, (entries) => entries.filter((entry) => entry.operationId !== id))
          candidate.giveBack('서버가 이 메시지를 받지 못했습니다. 다시 보내세요.')
          return
        }
        if (confirmed.terminal) reads.refresh('history', 'queue', 'waiting')
        edit(keeperName, (entries) => projectConfirmedSubmission(entries, id, confirmed.submission))
      }))
    }
    const readWaiting = async (run: ChatReadRun) => {
      const result = await fetchKeeperWaitingInventoryApi(keeperName, run.signal)
      if (!run.isCurrent()) return
      if (result.ok) {
        setWaiting({ inventory: result.value, problem: null, refreshing: reads.isAskedAgain('waiting') })
        return
      }
      const { error } = result
      if (isMoot(error)) return
      setWaiting(({ inventory }) => ({ inventory: accessLost(error) ? null : inventory, problem: error.message, refreshing: false }))
    }

    const reads = createChatReads({
      isShown: () => scope.shows(keeperName),
      onAsked: (asked) => {
        if (asked.includes('queue')) markQueueAsked()
        if (asked.includes('waiting')) setWaiting(last => last.refreshing ? last : { ...last, refreshing: true })
      },
      // Returns the read itself. A read asked for again goes out when the one
      // before it settles, and another `async` around it would delay that.
      read: (read, run) => {
        switch (read) {
          case 'history': {
            const loaded = loadLatest(run)
            void loaded.then(observed.followRunning)
            return loaded
          }
          case 'queue':
            return loadQueue(run, () => reads.isAskedAgain('queue'))
          case 'delivery':
            return confirmDeliveries(run)
          case 'waiting':
            return readWaiting(run)
        }
      },
    })

    const recover = () => {
      // The preceding connection's reads cannot settle this observation.
      reads.abort()
      dropEarlierRead()
      invalidateTurn()
      observed.catchUp()
      reads.refresh('history', 'queue', 'waiting', 'delivery')
      rereadAutonomous()
    }

    const observed = createObserverFollower({
      keeperName,
      isActive,
      operations,
      messages: { drawn, edit, updateEntry },
      streamHost,
      refresh: reads.refresh,
    })
    follow({ reads, observed })
    const unsubscribeFrames = subscribeObserverFrames((frame) => {
      const event = parseKeeperLiveObserverEvent(frame.data, keeperName)
      switch (event?.kind) {
        case 'turn_preview':
          receivePreview(event.ownerKey, event.preview)
          break
        case 'turn_changed':
          invalidateTurn()
          break
        case 'turn_succeeded':
          rereadAutonomous()
          break
        case 'chat_appended':
          reads.refresh('history', 'delivery')
          break
        case 'waiting_changed':
          reads.refresh('waiting')
          if (event.queueChanged) reads.refresh('queue', 'delivery')
          break
        case 'chat_operation_event':
          observed.receive(event)
          break
        case undefined:
          break
      }
    })
    const unsubscribeResync = subscribeObserverResync(recover)
    const unsubscribeReconnect = subscribeObserverReconnect(recover)
    let epoch = currentSessionEpoch()
    const unsubscribeEpoch = sessionEpoch.subscribe((nextEpoch) => {
      if (nextEpoch === epoch) return
      epoch = nextEpoch
      operations.forget()
      write(keeperName, () => [])
      resetQueue()
      clearCursor()
      setWaiting(NOT_READ)
      resetTurn()
      forgetProblems()
      markLoading()
      resetBtw()
      recover()
    })
    const unsubscribeReleased = onSubmissionReleased((target, asked) => {
      if (!stopped && target === keeperName) reads.refresh(...asked)
    })

    markLoading()
    forgetProblems()
    const released = releasedSubmissions(keeperName)
    if (released.length > 0) {
      write(keeperName, (entries) => released.reduce(
        (shown, [id, submission]) => projectPendingSubmission(shown, id, submission),
        entries,
      ))
    }
    reads.refresh('history', 'queue', 'waiting', 'delivery')

    return () => {
      stopped = true
      unsubscribeReleased()
      reads.stop()
      dropEarlierRead()
      unsubscribeFrames()
      unsubscribeResync()
      unsubscribeReconnect()
      unsubscribeEpoch()
      operations.forget()
      follow(null)
      abandonSend()
      abortBtw()
    }
    // `streamHost` changes with the Keeper's owner, whose rights decide what a reply may read.
  }, [
    keeperName, scope, operations, streamHost, follow, rereadAutonomous, write, edit, drawn, updateEntry,
    loadLatest, dropEarlierRead, clearCursor, markLoading, forgetProblems, markQueueAsked, loadQueue, resetQueue,
    receivePreview, invalidateTurn, resetTurn, abandonSend, abortBtw, resetBtw,
  ])

  return waiting
}
