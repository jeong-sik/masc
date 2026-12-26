/**
 * The reads that keep an open Keeper chat current. Asks made in one tick
 * become one round, and a read asked for again while it runs goes out once
 * more when it settles.
 */

import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'

export type ChatRead = 'history' | 'queue' | 'waiting' | 'delivery'

export interface ChatReadRun {
  readonly signal: AbortSignal
  readonly epoch: number
  /** False once the read was aborted, or the chat shows another Keeper or session. */
  readonly isCurrent: () => boolean
}

export interface ChatReads {
  readonly refresh: (...reads: ChatRead[]) => void
  readonly isAskedAgain: (read: ChatRead) => boolean
  /** Aborts the read in progress and asks again. */
  readonly restart: (read: ChatRead) => void
  readonly abort: () => void
  /** Aborts everything and ignores every later ask. */
  readonly stop: () => void
}

export function createChatReads(options: {
  readonly isShown: () => boolean
  /** Runs at once for every ask, before the round starts. */
  readonly onAsked: (reads: readonly ChatRead[]) => void
  readonly read: (read: ChatRead, run: ChatReadRun) => Promise<unknown>
}): ChatReads {
  let stopped = false
  let drainScheduled = false
  const pending = new Set<ChatRead>()
  const running = new Map<ChatRead, AbortController>()

  const abort = () => {
    for (const controller of running.values()) controller.abort()
    running.clear()
    pending.clear()
  }

  const start = (read: ChatRead) => {
    const controller = new AbortController()
    running.set(read, controller)
    const { signal } = controller
    const epoch = currentSessionEpoch()
    const isCurrent = () => !signal.aborted && options.isShown() && isEpochCurrent(epoch)
    void options.read(read, { signal, epoch, isCurrent }).finally(() => {
      if (!isCurrent()) return
      running.delete(read)
      if (pending.has(read)) drain()
    })
  }

  const drain = () => {
    if (stopped || drainScheduled) return
    drainScheduled = true
    queueMicrotask(() => {
      drainScheduled = false
      if (stopped) return
      for (const read of pending) {
        if (running.has(read)) continue
        pending.delete(read)
        start(read)
      }
    })
  }

  const refresh = (...reads: ChatRead[]) => {
    if (stopped) return
    for (const read of reads) pending.add(read)
    options.onAsked(reads)
    drain()
  }

  return {
    refresh,
    isAskedAgain: (read) => pending.has(read),
    restart: (read) => {
      running.get(read)?.abort()
      running.delete(read)
      refresh(read)
    },
    abort,
    stop: () => {
      stopped = true
      abort()
    },
  }
}
