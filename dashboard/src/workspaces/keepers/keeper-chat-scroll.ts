import { useSignal } from '@preact/signals-react'
import { useCallback, useEffect, useLayoutEffect, useRef, type RefObject } from 'react'

type Reading = 'following' | 'earlier' | 'unseen'

/** Scroll heights are whole CSS pixels, but scrollTop can be fractional.
 *  A list with zero clientHeight is hidden or not yet laid out. */
function atEnd(list: HTMLElement): boolean {
  return list.clientHeight > 0 && Math.ceil(Math.max(0, list.scrollTop)) + list.clientHeight >= list.scrollHeight
}

/** Where the reader is in the conversation, and whether it follows new messages. */
export interface TranscriptScroll {
  readonly listRef: RefObject<HTMLDivElement | null>
  readonly feedRef: RefObject<HTMLDivElement | null>
  readonly composerRef: RefObject<HTMLTextAreaElement | null>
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
  const composerRef = useRef<HTMLTextAreaElement>(null)
  // A bookmark and the next streamed fragment can arrive in the same frame.
  // The scroll handler and the rendered control share one synchronous state.
  const reading = useSignal<Reading>('following')
  // A growing composer can change the list height between scroll events.
  // A notification at the same position isn't a move away from the end.
  const followedTop = useRef<number | null>(null)
  const forced = useRef(true)
  const heldPlace = useRef<{ readonly scrollHeight: number; readonly scrollTop: number } | null>(null)
  const drawnTail = useRef('')

  const toBottom = useCallback(() => {
    const list = listRef.current
    if (!list) return
    reading.value = 'following'
    list.scrollTop = list.scrollHeight
    // Keep the browser's clamped position, including any fractional part.
    // Before layout or while hidden, scrollTop 0 is not a followed end.
    followedTop.current = atEnd(list) ? list.scrollTop : null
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
      if (heldPlace.current || list.clientHeight === 0) return
      if (reading.peek() === 'following') toBottom()
      else if (atEnd(list)) {
        followedTop.current = list.scrollTop
        reading.value = 'following'
      }
    })
    observer.observe(feed)
    // A growing draft or the software keyboard can resize the history while
    // leaving every message the same size.
    observer.observe(list)
    return () => observer.disconnect()
  }, [reading, toBottom])

  const onScroll = useCallback(() => {
    const list = listRef.current
    if (!list || list.clientHeight === 0) return
    if (reading.peek() === 'following' && list.scrollTop === followedTop.current) return
    if (atEnd(list)) {
      followedTop.current = list.scrollTop
      reading.value = 'following'
    } else {
      followedTop.current = null
      if (reading.peek() === 'following') reading.value = 'earlier'
    }
  }, [reading])

  // Replacing a selection can briefly shrink a content-sized textarea.
  // The list gets taller, clamps its offset, then shrinks again before
  // scroll or ResizeObserver runs. Read any pending user move first.
  useEffect(() => {
    const field = composerRef.current
    if (!field) return
    const beforeEdit = () => {
      if (!heldPlace.current) onScroll()
    }
    const afterEdit = () => {
      const list = listRef.current
      if (!list || heldPlace.current || reading.peek() !== 'following') return
      if (list.clientHeight > 0 && list.scrollTop !== followedTop.current) toBottom()
    }
    field.addEventListener('beforeinput', beforeEdit)
    field.addEventListener('input', afterEdit)
    return () => {
      field.removeEventListener('beforeinput', beforeEdit)
      field.removeEventListener('input', afterEdit)
    }
  }, [onScroll, reading, toBottom])

  const forceBottom = useCallback(() => {
    forced.current = true
  }, [])
  const holdPlace = useCallback(() => {
    const list = listRef.current
    followedTop.current = null
    if (list) heldPlace.current = { scrollHeight: list.scrollHeight, scrollTop: list.scrollTop }
  }, [])
  const releasePlace = useCallback(() => {
    heldPlace.current = null
  }, [])

  const reset = useCallback(() => {
    followedTop.current = null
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
  return { listRef, feedRef, composerRef, latest, onScroll, forceBottom, holdPlace, releasePlace, reset, follow }
}

export function useFollowTail({ follow }: TranscriptScroll, { signature, rowCount, isLoading }: TranscriptTail): void {
  useLayoutEffect(() => {
    follow({ signature, rowCount, isLoading })
  }, [signature, isLoading, rowCount, follow])
}
