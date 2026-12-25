import { useCallback, useEffect, useRef, useState } from 'react'
import { dedupeHistoryToolRows, mergeLatestHistoryPage, type ChatBlockPrefs } from './chat-blocks'
import type { ChatOperations } from './chat-operations'
import { dropRecordedSubmissions } from './chat-pending-submissions'
import type { ChatReadRun } from './chat-reads'
import type { ChatMessages } from './keeper-chat-messages'
import type { ChatScope } from './keeper-chat-scope'
import type { TranscriptScroll } from './keeper-chat-scroll'
import { fetchKeeperChatHistoryPageApi } from './chat-history-api'

const PAGE_ROWS = 40
const INITIAL_RENDER_WINDOW = 120
const MAX_RENDER_WINDOW = 1000

/** The recorded pages of the conversation: the newest one, and older ones on request. */
export interface ChatHistory {
  readonly isLoading: boolean
  readonly hasMore: boolean
  /** How many of the loaded rows are drawn, counted from the newest. */
  readonly renderWindow: number
  /** Broadcasts the server left out of the loaded pages. */
  readonly omittedBroadcasts: number
  readonly loadLatest: (run: ChatReadRun) => Promise<void>
  readonly loadEarlier: () => Promise<void>
  /** Ignores the answer of an older page still being read. */
  readonly dropEarlierRead: () => void
  /** The next newest page decides again whether older ones exist. */
  readonly forgetEarlier: () => void
  readonly markLoading: () => void
  readonly clearCursor: () => void
  readonly reset: () => void
  /** Reads start from the newest page again. Only local requests still waiting for a receipt stay. */
  readonly startOver: () => void
}

export function useChatHistory(keeperName: string, host: {
  readonly scope: ChatScope
  readonly messages: ChatMessages
  readonly operations: ChatOperations
  readonly scroll: Pick<TranscriptScroll, 'holdPlace' | 'releasePlace'>
  readonly currentPrefs: () => ChatBlockPrefs
  /** Shows why a page could not be read; `null` takes the message away. */
  readonly report: (problem: string | null) => void
}): ChatHistory {
  const { scope, operations, currentPrefs, report } = host
  const { write } = host.messages
  const { holdPlace, releasePlace } = host.scroll
  const [cursor, setCursor] = useState<string | null>(null)
  const [hasMore, setHasMore] = useState(false)
  const [isLoading, setIsLoading] = useState(true)
  const [renderWindow, setRenderWindow] = useState(INITIAL_RENDER_WINDOW)
  // The newest page's count, replaced on each read of it, plus every older page's count.
  const [omitted, setOmitted] = useState<{
    readonly keeperName: string
    readonly head: number
    readonly earlier: number
  }>({ keeperName, head: 0, earlier: 0 })
  const hasLoadedEarlier = useRef(false)
  const earlierRead = useRef<AbortController | null>(null)
  const earlierSeq = useRef(0)

  const dropEarlierRead = useCallback(() => {
    earlierSeq.current += 1
    earlierRead.current?.abort()
    earlierRead.current = null
  }, [])
  useEffect(() => dropEarlierRead, [dropEarlierRead])

  const forgetEarlier = useCallback(() => {
    hasLoadedEarlier.current = false
    dropEarlierRead()
  }, [dropEarlierRead])

  const markLoading = useCallback(() => setIsLoading(true), [])
  const clearCursor = useCallback(() => {
    setHasMore(false)
    setCursor(null)
  }, [])
  const reset = useCallback(() => {
    setRenderWindow(INITIAL_RENDER_WINDOW)
    forgetEarlier()
    clearCursor()
  }, [forgetEarlier, clearCursor])

  const startOver = useCallback(() => {
    reset()
    releasePlace()
    setOmitted({ keeperName, head: 0, earlier: 0 })
    write(keeperName, (entries) => mergeLatestHistoryPage(entries, []))
    markLoading()
  }, [keeperName, reset, releasePlace, write, markLoading])

  const loadLatest = useCallback(async (run: ChatReadRun) => {
    const readSeq = operations.historyReadStarted()
    const { broadcast } = currentPrefs()
    const result = await fetchKeeperChatHistoryPageApi(keeperName, undefined, PAGE_ROWS, run.signal, broadcast)
    if (!run.isCurrent()) return
    // A broadcast toggle during this read queued a read in the new mode.
    if (broadcast !== currentPrefs().broadcast) return
    setIsLoading(false)
    report(result.ok ? null : result.error.message)
    if (!result.ok) return
    const page = result.value
    // With broadcasts hidden, an empty page that has more rows only
    // means its rows were all broadcasts; the transcript is not empty.
    const isEmptyConversation = page.messages.length === 0 && !page.hasMore
    setOmitted((previous) => ({
      keeperName,
      head: page.omittedBroadcasts,
      earlier: previous.keeperName === keeperName && !isEmptyConversation ? previous.earlier : 0,
    }))
    if (isEmptyConversation) forgetEarlier()
    dropRecordedSubmissions(keeperName, page.messages)
    const ended = operations.endedBeforeRead(readSeq)
    // An empty page of a conversation that is not empty holds no rows to
    // merge; merging it would drop the rows already loaded.
    if (page.messages.length > 0 || isEmptyConversation) {
      write(keeperName, (entries) => mergeLatestHistoryPage(
        entries,
        page.messages,
        operations.streaming(),
        ended.size > 0 ? ended : undefined,
      ))
    }
    if (isEmptyConversation) {
      clearCursor()
    } else if (!hasLoadedEarlier.current) {
      setHasMore(page.hasMore)
      setCursor(page.nextCursor)
    }
  }, [keeperName, operations, currentPrefs, report, forgetEarlier, write, clearCursor])

  const loadEarlier = async () => {
    if (!cursor || isLoading) return
    const stillShown = scope.hold(keeperName)
    earlierRead.current?.abort()
    const controller = new AbortController()
    earlierRead.current = controller
    const seq = ++earlierSeq.current
    setIsLoading(true)
    const res = await fetchKeeperChatHistoryPageApi(keeperName, cursor, PAGE_ROWS, controller.signal, currentPrefs().broadcast)
    if (!stillShown() || controller.signal.aborted || seq !== earlierSeq.current) return
    earlierRead.current = null
    setIsLoading(false)
    if (!res.ok) {
      if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') report(res.error.message)
      return
    }
    const page = res.value
    holdPlace()
    setRenderWindow((cur) => Math.min(MAX_RENDER_WINDOW, cur + page.messages.length))
    hasLoadedEarlier.current = true
    setOmitted((previous) => previous.keeperName === keeperName
      ? { ...previous, earlier: previous.earlier + page.omittedBroadcasts }
      : { keeperName, head: 0, earlier: page.omittedBroadcasts })
    write(keeperName, (entries) => {
      const known = new Set(entries.map((entry) => entry.id))
      return dedupeHistoryToolRows([...page.messages.filter((entry) => !known.has(entry.id)), ...entries])
    })
    setHasMore(page.hasMore)
    setCursor(page.nextCursor)
  }

  return {
    isLoading,
    hasMore,
    renderWindow,
    omittedBroadcasts: omitted.keeperName === keeperName ? omitted.head + omitted.earlier : 0,
    loadLatest,
    loadEarlier,
    dropEarlierRead,
    forgetEarlier,
    markLoading,
    clearCursor,
    reset,
    startOver,
  }
}
