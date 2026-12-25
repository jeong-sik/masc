import { useCallback, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import type { ChatRead, ChatReadRun } from './chat-reads'
import type { ChatScope } from './keeper-chat-scope'
import { fetchQueuedChatOperations, type moveQueuedChatOperationToEndApi } from './chat-queue-api'
import type { QueuedChatOperation } from './types'

type QueueRead = {
  readonly keeperName: string
  readonly epoch: number
  readonly operations: readonly QueuedChatOperation[]
} & (
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly refreshing?: boolean }
  | { readonly kind: 'error'; readonly message: string; readonly retrying?: boolean }
)

/** Messages waiting on the server for their turn. */
export interface ChatQueue {
  readonly read: QueueRead | null
  readonly isChanging: boolean
  readonly changeError: string | null
  readonly clearChangeError: () => void
  readonly change: (operationId: string, action: typeof moveQueuedChatOperationToEndApi) => Promise<void>
  /** Shows that a read was asked for, keeping the rows already read. */
  readonly markAsked: () => void
  readonly load: (run: ChatReadRun, isAskedAgain: () => boolean) => Promise<void>
  readonly reset: () => void
}

export function useChatQueue(
  keeperName: string,
  epoch: number,
  scope: ChatScope,
  refresh: (...reads: ChatRead[]) => void,
): ChatQueue {
  const [lastRead, setLastRead] = useState<QueueRead | null>(null)
  const read = lastRead?.keeperName === keeperName && isEpochCurrent(lastRead.epoch) ? lastRead : null
  const [isChanging, setIsChanging] = useState(false)
  const [changeError, setChangeError] = useState<string | null>(null)
  const changeSeq = useRef(0)
  const changing = useRef(false)

  useEffect(() => {
    changeSeq.current += 1
    changing.current = false
    setIsChanging(false)
    setChangeError(null)
  }, [keeperName, epoch])

  const markAsked = useCallback(() => {
    const askedEpoch = currentSessionEpoch()
    setLastRead((previous) => {
      const sameScope = previous?.keeperName === keeperName && previous.epoch === askedEpoch
      if (sameScope && previous.kind === 'ready') return { ...previous, refreshing: true }
      if (sameScope && previous.kind === 'error') return { ...previous, retrying: true }
      return { keeperName, epoch: askedEpoch, kind: 'loading', operations: sameScope ? previous.operations : [] }
    })
  }, [keeperName])

  const load = useCallback(async (run: ChatReadRun, isAskedAgain: () => boolean) => {
    const result = await fetchQueuedChatOperations(keeperName, run.signal)
    if (!run.isCurrent()) return
    const askedAgain = isAskedAgain()
    if (result.ok) {
      setLastRead({ keeperName, epoch: run.epoch, kind: 'ready', refreshing: askedAgain, operations: result.value })
      return
    }
    const { kind, message } = result.error
    const clear = kind === 'unauthorized' || kind === 'forbidden' || kind === 'epoch_stale'
    setLastRead((previous) => {
      const sameScope = !clear && previous?.keeperName === keeperName && previous.epoch === run.epoch
      const answer = { keeperName, epoch: run.epoch, operations: sameScope ? previous.operations : [] }
      if (askedAgain) {
        return sameScope && previous.kind === 'ready'
          ? { ...answer, kind: 'ready', refreshing: true }
          : { ...answer, kind: 'loading' }
      }
      return { ...answer, kind: 'error', message }
    })
  }, [keeperName])

  const change = async (operationId: string, action: typeof moveQueuedChatOperationToEndApi) => {
    if (
      changing.current
      || read?.kind !== 'ready'
      || read.refreshing === true
      || !isEpochCurrent(read.epoch)
      || !scope.shows(keeperName)
    ) return
    const stillShown = scope.hold(keeperName)
    const seq = ++changeSeq.current
    changing.current = true
    setIsChanging(true)
    setChangeError(null)
    try {
      const res = await action(keeperName, operationId)
      if (!stillShown() || changeSeq.current !== seq) return
      if (!res.ok) {
        setChangeError(`대기열 작업 실패: ${res.error.message}`)
        return
      }
      refresh('queue', 'waiting')
    } finally {
      if (changeSeq.current === seq) {
        changing.current = false
        if (scope.isMounted()) setIsChanging(false)
      }
    }
  }

  return {
    read,
    isChanging,
    changeError,
    clearChangeError: useCallback(() => setChangeError(null), []),
    change,
    markAsked,
    load,
    reset: useCallback(() => setLastRead(null), []),
  }
}
