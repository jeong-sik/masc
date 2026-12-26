import { useCallback, useEffect, useRef, useState, type RefObject } from 'react'
import { uploadedItem } from '../../components/attachments'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { dropSubmission } from './chat-pending-submissions'
import type { ChatRead, ChatReadRun } from './chat-reads'
import { operationReceiptId } from './chat-receipts'
import { sessionAccountId } from './keeper-access'
import type { BtwQuery } from './keeper-chat-btw'
import { returnMessage, type KeeperChatDraft } from './keeper-chat-draft'
import type { ChatMessages } from './keeper-chat-messages'
import type { ChatScope } from './keeper-chat-scope'
import {
  cancelQueuedChatOperation,
  fetchQueuedChatOperations,
  type moveQueuedChatOperationToEndApi,
} from './chat-queue-api'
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
  /** Whether the server did it. */
  readonly change: (operationId: string, action: typeof moveQueuedChatOperationToEndApi) => Promise<boolean>
  /** Takes a message out of the queue. The one who wrote it finds it in the box again, unless the Keeper has read it. */
  readonly cancel: (operation: QueuedChatOperation) => Promise<void>
  /** Shows that a read was asked for, keeping the rows already read. */
  readonly markAsked: () => void
  readonly load: (run: ChatReadRun, isAskedAgain: () => boolean) => Promise<void>
  readonly reset: () => void
}

export function useChatQueue(keeperName: string, epoch: number, chat: {
  readonly scope: ChatScope
  readonly messages: ChatMessages
  readonly draft: KeeperChatDraft
  readonly btw: BtwQuery
  readonly composerRef: RefObject<HTMLTextAreaElement | null>
  readonly refresh: (...reads: ChatRead[]) => void
}): ChatQueue {
  const { scope, messages, draft, btw, composerRef, refresh } = chat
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
    ) return false
    const stillShown = scope.hold(keeperName)
    const seq = ++changeSeq.current
    changing.current = true
    setIsChanging(true)
    setChangeError(null)
    try {
      const res = await action(keeperName, operationId)
      if (stillShown() && changeSeq.current === seq) {
        if (res.ok) refresh('queue', 'waiting')
        else setChangeError(`대기열 작업 실패: ${res.error.message}`)
      }
      return res.ok
    } finally {
      if (changeSeq.current === seq) {
        changing.current = false
        if (scope.isMounted()) setIsChanging(false)
      }
    }
  }

  const cancel = async (operation: QueuedChatOperation) => {
    const { operationId, writer, isSideQuestion } = operation
    const stillShown = scope.hold(keeperName)
    const pressed = document.activeElement
    const rows = messages.drawn(keeperName)
    // The server masks what looks like a secret in its copy.
    const sent = rows.find((entry) => entry.role === 'user' && entry.operationId === operationId)
    // A request that stopped for an approval waits here again. The Keeper has read that one, and the conversation keeps it.
    const isRead = sent?.deliveryState === 'Delivered'
      || rows.some((entry) => operationReceiptId(entry, 'accepted_user') === operationId)
    if (!await change(operationId, cancelQueuedChatOperation) || isRead) return
    dropSubmission(operationId)
    messages.edit(keeperName, (entries) => entries.filter((entry) => entry.operationId !== operationId))
    if (writer === null || writer !== sessionAccountId(authSession.peek())) return
    // The answer can take a while, and the person may be writing somewhere else by then.
    const isFocusFree = stillShown() && (document.activeElement === pressed || document.activeElement === document.body)
    const text = sent?.content ?? operation.written
    if (isSideQuestion) {
      if (!btw.hasAsked(operationId)) btw.takeBack(text, isFocusFree)
      return
    }
    returnMessage(draft, { operationId, text, attachments: operation.attachments.map(uploadedItem), reason: null })
    if (isFocusFree) composerRef.current?.focus()
  }

  return {
    read,
    isChanging,
    changeError,
    clearChangeError: useCallback(() => setChangeError(null), []),
    change,
    cancel,
    markAsked,
    load,
    reset: useCallback(() => setLastRead(null), []),
  }
}
