import { useSignal } from '@preact/signals-react'
import { useCallback, useEffect, useLayoutEffect, useRef, type RefObject } from 'react'

type Reading = 'following' | 'earlier' | 'unseen'

/** Scroll heights are whole CSS pixels, but scrollTop can be fractional. */
function atEnd(list: HTMLElement): boolean {
  return Math.ceil(Math.max(0, list.scrollTop)) + list.clientHeight >= list.scrollHeight
}

/** Where the reader is in the conversation, and whether it follows new messages. */
export interface TranscriptScroll {
  readonly listRef: RefObject<HTMLDivElement | null>
  readonly feedRef: RefObject<HTMLDivElement | null>
  readonly latest: { readonly hasUnseen: boolean; readonly go: () => void } | null
  readonly onScroll: () => void
  /** The next draw goes to the end, wherever the reader is. */
  readonly forceBottom: () => void
  /** Notes the view before older messages are put above it, so the next draw keeps it in place. */
  readonly holdPlace: () => void
  readonly releasePlace: () => void
  readonly reset: () => void
  readonly follow: (tail: TranscriptTail) => void
}

interface TranscriptTail {
  /** Changes whenever something at the end of the conversation changes. */
  readonly signature: string
  readonly rowCount: number
  readonly isLoading: boolean
}

export function useTranscriptScroll(): TranscriptScroll {
  const listRef = useRef<HTMLDivElement>(null)
  const feedRef = useRef<HTMLDivElement>(null)
  // A bookmark and the next streamed fragment can arrive in the same frame.
  // The scroll handler and the rendered control share one synchronous state.
  const reading = useSignal<Reading>('following')
  // A write takes effect immediately, but its scroll event can arrive after
  // the composer has resized the list and before ResizeObserver runs.
  const pendingEnd = useRef<number | null>(null)
  const forced = useRef(true)
  const heldPlace = useRef<{ readonly scrollHeight: number; readonly scrollTop: number } | null>(null)
  const drawnTail = useRef('')

  const toBottom = useCallback(() => {
    const list = listRef.current
    if (!list) return
    reading.value = 'following'
    const before = list.scrollTop
    list.scrollTop = list.scrollHeight
    // Record the clamped position, including any fractional part. A second
    // write to the same position must leave the first notification pending.
    if (list.scrollTop !== before) pendingEnd.current = list.scrollTop
  }, [reading])

  const go = useCallback(() => {
    toBottom()
    listRef.current?.focus({ preventScroll: true })
  }, [toBottom])

  useEffect(() => {
    const feed = feedRef.current
    const list = listRef.current
    if (!feed || !list || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => {
      if (heldPlace.current) return
      if (reading.peek() === 'following') toBottom()
      else if (atEnd(list)) reading.value = 'following'
    })
    observer.observe(feed)
    // A growing draft or the software keyboard can resize the history while
    // leaving every message the same size.
    observer.observe(list)
    return () => observer.disconnect()
  }, [reading, toBottom])

  const onScroll = useCallback(() => {
    const list = listRef.current
    if (!list) return
    const expected = pendingEnd.current
    pendingEnd.current = null
    if (list.scrollTop === expected && reading.peek() === 'following') return
    if (atEnd(list)) reading.value = 'following'
    else if (reading.peek() === 'following') reading.value = 'earlier'
  }, [reading])

  const forceBottom = useCallback(() => {
    forced.current = true
  }, [])
  const holdPlace = useCallback(() => {
    const list = listRef.current
    pendingEnd.current = null
    if (list) heldPlace.current = { scrollHeight: list.scrollHeight, scrollTop: list.scrollTop }
  }, [])
  const releasePlace = useCallback(() => {
    heldPlace.current = null
  }, [])

  const reset = useCallback(() => {
    pendingEnd.current = null
    reading.value = 'following'
    forceBottom()
    releasePlace()
  }, [reading, forceBottom, releasePlace])

  /** Moves the view after a draw: keeps the held place, goes to the end when
   *  forced or following, and otherwise notes the change below. */
  const follow = useCallback(({ signature, rowCount, isLoading }: TranscriptTail) => {
    const list = listRef.current
    if (!list) return
    const place = heldPlace.current
    if (place) {
      heldPlace.current = null
      list.scrollTop = place.scrollTop + Math.max(0, list.scrollHeight - place.scrollHeight)
      drawnTail.current = signature
      return
    }
    const changed = signature !== drawnTail.current
    drawnTail.current = signature
    if (forced.current) {
      if (rowCount > 0 || !isLoading) {
        forced.current = false
        toBottom()
      }
      return
    }
    if (!changed) return
    if (reading.peek() === 'following') {
      toBottom()
    } else if (rowCount > 0) {
      reading.value = 'unseen'
    }
  }, [reading, toBottom])

  const latest = reading.value === 'following' ? null : { hasUnseen: reading.value === 'unseen', go }
  return { listRef, feedRef, latest, onScroll, forceBottom, holdPlace, releasePlace, reset, follow }
}

export function useFollowTail({ follow }: TranscriptScroll, { signature, rowCount, isLoading }: TranscriptTail): void {
  useLayoutEffect(() => {
    follow({ signature, rowCount, isLoading })
  }, [signature, isLoading, rowCount, follow])
}
