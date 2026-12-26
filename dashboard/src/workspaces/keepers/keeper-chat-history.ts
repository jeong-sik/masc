import { useCallback, useEffect, useRef, useState } from 'react'
import type { ApiError } from '../../core/transport'
import type { AssistantStreamHost } from './chat-assistant-stream'
import { dedupeHistoryToolRows, firstShownIndex, mergeLatestHistoryPage, type ChatBlockPrefs } from './chat-blocks'
import type { ChatOperations } from './chat-operations'
import { dropRecordedSubmissions } from './chat-pending-submissions'
import type { ChatReadRun } from './chat-reads'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { keepWordsSoFar, lostReplies, withWords } from './chat-unanswered'
import type { ChatMessages } from './keeper-chat-messages'
import type { ChatScope } from './keeper-chat-scope'
import type { TranscriptScroll } from './keeper-chat-scroll'
import { fetchKeeperChatHistoryPageApi } from './chat-history-api'
import type { ChatTranscriptEntry } from './types'

type Entries = readonly ChatTranscriptEntry[]

const NOT_READ: Entries = []
const PAGE_ROWS = 40
const INITIAL_RENDER_WINDOW = 120
const MAX_RENDER_WINDOW = 1000
/** The rows missed since the last read are asked for in the largest pages that the server sends. */
const MISSED_PAGE_ROWS = 400
/** These pages hold more rows than the chat draws. */
const MAX_MISSED_PAGES = 3
/** Invalid or oversized rows and file read errors share this status. */
const INTERNAL_SERVER_ERROR = 500

/** A page that could not be read: the newest one, or the one before the loaded rows. */
export interface ChatReadProblem {
  readonly read: 'latest' | 'earlier'
  readonly message: string
}

const NO_PROBLEMS: Readonly<Record<ChatReadProblem['read'], string | null>> = { latest: null, earlier: null }

/** The recorded pages of the conversation: the newest one, and older ones on request. */
export interface ChatHistory {
  readonly isLoading: boolean
  readonly hasMore: boolean
  /** How many of the loaded rows are drawn, counted from the newest. */
  readonly renderWindow: number
  /** Broadcasts the server left out of the loaded pages. */
  readonly omittedBroadcasts: number
  /** It stays until that same page is read. */
  readonly problem: ChatReadProblem | null
  readonly forgetProblems: () => void
  /** Answers the rows of the conversation, or none when the page was not read. */
  readonly loadLatest: (run: ChatReadRun) => Promise<Entries>
  readonly loadEarlier: () => Promise<void>
  /** Ignores the answer of an older page still being read. */
  readonly dropEarlierRead: () => void
  /** The next newest page decides again whether older ones exist. Nothing read before it is kept for it. */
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
  readonly streamHost: AssistantStreamHost
  readonly currentPrefs: () => ChatBlockPrefs
}): ChatHistory {
  const { scope, operations, currentPrefs } = host
  const { drawn, write, updateEntry } = host.messages
  // Changes with the Keeper's owner, whose rights decide what may be read. The roster's own copy changes with every read.
  const { ownership } = host.streamHost
  const { holdPlace, releasePlace } = host.scroll
  const [cursor, setCursor] = useState<string | null>(null)
  const [hasMore, setHasMore] = useState(false)
  const [isLoading, setIsLoading] = useState(true)
  const [renderWindow, setRenderWindow] = useState(INITIAL_RENDER_WINDOW)
  const [problems, setProblems] = useState(NO_PROBLEMS)
  // The newest page's count, replaced on each read of it, plus every older page's count.
  const [omitted, setOmitted] = useState<{
    readonly keeperName: string
    readonly head: number
    readonly earlier: number
  }>({ keeperName, head: 0, earlier: 0 })
  const hasLoadedEarlier = useRef(false)
  const earlierRead = useRef<AbortController | null>(null)
  const earlierSeq = useRef(0)
  // Rows with a turn's last words that `startOver` took off the screen. They keep the words when their page comes again.
  const putAside = useRef<Entries>([])

  const dropEarlierRead = useCallback(() => {
    earlierSeq.current += 1
    earlierRead.current?.abort()
    earlierRead.current = null
  }, [])
  useEffect(() => dropEarlierRead, [dropEarlierRead])

  const forgetEarlier = useCallback(() => {
    hasLoadedEarlier.current = false
    putAside.current = []
    dropEarlierRead()
  }, [dropEarlierRead])

  const report = useCallback((read: ChatReadProblem['read'], message: string | null) => {
    setProblems((before) => before[read] === message ? before : { ...before, [read]: message })
  }, [])
  const forgetProblems = useCallback(() => setProblems(NO_PROBLEMS), [])

  const markLoading = useCallback(() => setIsLoading(true), [])
  const clearCursor = useCallback(() => {
    setHasMore(false)
    setCursor(null)
    report('earlier', null)
  }, [report])
  const reset = useCallback(() => {
    setRenderWindow(INITIAL_RENDER_WINDOW)
    forgetEarlier()
    clearCursor()
    forgetProblems()
  }, [forgetEarlier, clearCursor, forgetProblems])

  const startOver = useCallback(() => {
    const before = putAside.current
    reset()
    releasePlace()
    setOmitted({ keeperName, head: 0, earlier: 0 })
    write(keeperName, (entries) => {
      const rows = entries.filter((entry) => entry.hasLastWords)
      putAside.current = [...rows, ...before.filter(({ id }) => rows.every((row) => row.id !== id))]
      return mergeLatestHistoryPage(entries, [])
    })
    markLoading()
  }, [keeperName, reset, releasePlace, write, markLoading])

  /** Writes the rows, and reads from the journal what a turn without an answer had said. */
  const writeRead = useCallback((change: (entries: Entries) => Entries) => {
    let rows: Entries = []
    write(keeperName, (entries) => (rows = change(entries)))
    for (const { rowId, operationId } of lostReplies(rows)) {
      updateEntry(rowId, (row) => ({ ...row, areWordsSettled: true }))
      void recoverCutReplyFromJournal(keeperName, operationId, { ownership }).then((read) => {
        const problem = read.ok ? read.value.journalProblem : read.error
        // One run can answer several requests, and its words go with the request it ran as. A run that came to its end
        // has a row of its own.
        const content = read.ok && (read.value.executionId ?? operationId) === operationId && !read.value.lastRunFinished
          ? read.value.text
          : ''
        updateEntry(rowId, (row) => {
          // A part of the journal does not take the place of words that are there.
          const isKept = content.trim() === '' || (problem !== null && row.hasLastWords === true)
          const told = isKept ? row : withWords(row, { content })
          // The next read of the history asks again.
          return problem?.retryable ? { ...told, areWordsSettled: undefined } : told
        })
      })
    }
    return rows
  }, [keeperName, ownership, write, updateEntry])

  const loadLatest = useCallback(async (run: ChatReadRun) => {
    const readSeq = operations.historyReadStarted()
    const { broadcast } = currentPrefs()
    const readPage = (rows: number, before?: string) =>
      fetchKeeperChatHistoryPageApi(keeperName, before, rows, run.signal, broadcast)
    // A broadcast toggle during this read queued a read in the new mode.
    const isMoot = () => !run.isCurrent() || broadcast !== currentPrefs().broadcast
    const notRead = ({ message }: ApiError) => {
      setIsLoading(false)
      report('latest', message)
      return NOT_READ
    }
    const newest = await readPage(PAGE_ROWS)
    if (isMoot()) return NOT_READ
    if (!newest.ok) return notRead(newest.error)
    const page = newest.value
    // A turn stores its tool calls and its answer together, and they can be more than a page. Then rows are missing
    // between that page and the ones on screen, the question among them, and the pages before it are read too. A page
    // that hid all its rows, which were broadcasts, brings nothing to join.
    let missed = NOT_READ
    let oldest = page
    let isApart = page.messages.length > 0 && firstShownIndex(page.messages, drawn(keeperName)) < 0
    for (let pages = 0; isApart && oldest.nextCursor !== null && pages < MAX_MISSED_PAGES; pages += 1) {
      const older = await readPage(MISSED_PAGE_ROWS, oldest.nextCursor)
      if (isMoot()) return NOT_READ
      if (!older.ok) {
        if (older.error.status === INTERNAL_SERVER_ERROR) break
        return notRead(older.error)
      }
      oldest = older.value
      const shownFrom = firstShownIndex(oldest.messages, drawn(keeperName))
      isApart = shownFrom < 0
      missed = [...oldest.messages.slice(Math.max(0, shownFrom)), ...missed]
    }
    if (isApart && oldest.nextCursor !== null) {
      // The gap is too large or the server could not read it. Keep the newest page as the starting point.
      startOver()
      missed = NOT_READ
    }
    const messages = [...missed, ...page.messages]
    const added = missed.length
    if (added > 0) setRenderWindow((cur) => Math.min(MAX_RENDER_WINDOW, cur + added))
    setIsLoading(false)
    report('latest', null)
    // With broadcasts hidden, an empty page that has more rows only
    // means its rows were all broadcasts; the transcript is not empty.
    const isEmptyConversation = page.messages.length === 0 && !page.hasMore
    setOmitted((previous) => ({
      keeperName,
      head: page.omittedBroadcasts,
      earlier: previous.keeperName === keeperName && !isEmptyConversation ? previous.earlier : 0,
    }))
    if (isEmptyConversation) forgetEarlier()
    dropRecordedSubmissions(keeperName, messages)
    const ended = operations.endedBeforeRead(readSeq)
    let rows = NOT_READ
    // An empty page of a conversation that is not empty holds no rows to
    // merge; merging it would drop the rows already loaded.
    if (messages.length > 0 || isEmptyConversation) {
      rows = writeRead((entries) => mergeLatestHistoryPage(
        entries,
        messages,
        operations.streaming(),
        ended.size > 0 ? ended : undefined,
        putAside.current,
      ))
    }
    if (isEmptyConversation) {
      clearCursor()
    } else if (!hasLoadedEarlier.current) {
      setHasMore(page.hasMore)
      setCursor(page.nextCursor)
    }
    return rows
  }, [keeperName, operations, currentPrefs, drawn, report, startOver, forgetEarlier, writeRead, clearCursor])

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
      if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') report('earlier', res.error.message)
      return
    }
    report('earlier', null)
    const page = res.value
    holdPlace()
    setRenderWindow((cur) => Math.min(MAX_RENDER_WINDOW, cur + page.messages.length))
    hasLoadedEarlier.current = true
    setOmitted((previous) => previous.keeperName === keeperName
      ? { ...previous, earlier: previous.earlier + page.omittedBroadcasts }
      : { keeperName, head: 0, earlier: page.omittedBroadcasts })
    writeRead((entries) => {
      const known = new Set(entries.map((entry) => entry.id))
      const older = keepWordsSoFar(page.messages.filter((entry) => !known.has(entry.id)), putAside.current)
      return dedupeHistoryToolRows([...older, ...entries])
    })
    setHasMore(page.hasMore)
    setCursor(page.nextCursor)
  }

  return {
    isLoading,
    hasMore,
    renderWindow,
    omittedBroadcasts: omitted.keeperName === keeperName ? omitted.head + omitted.earlier : 0,
    problem: problems.latest !== null ? { read: 'latest', message: problems.latest }
      : problems.earlier !== null ? { read: 'earlier', message: problems.earlier }
      : null,
    forgetProblems,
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
