import { useCallback, useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'

/** This close to the end counts as reading the newest message. */
const NEAR_BOTTOM_PX = 72

/** Where the reader is in the conversation, and whether it follows new messages. */
export interface TranscriptScroll {
  readonly listRef: RefObject<HTMLDivElement | null>
  readonly feedRef: RefObject<HTMLDivElement | null>
  readonly isNearBottom: boolean
  /** Changes at the end of the conversation since the reader scrolled away from it. */
  readonly unseenBelow: number
  readonly onScroll: () => void
  readonly toBottom: (behavior?: ScrollBehavior) => void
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
  const [isNearBottom, setIsNearBottom] = useState(true)
  const [unseenBelow, setUnseenBelow] = useState(0)
  const sticks = useRef(true)
  const forced = useRef(true)
  const heldPlace = useRef<{ readonly scrollHeight: number; readonly scrollTop: number } | null>(null)
  const drawnTail = useRef('')

  const toBottom = useCallback((behavior: ScrollBehavior = 'auto') => {
    const list = listRef.current
    if (!list) return
    sticks.current = true
    setIsNearBottom(true)
    setUnseenBelow(0)
    if (behavior === 'auto' || typeof list.scrollTo !== 'function') {
      list.scrollTop = list.scrollHeight
    } else {
      list.scrollTo({ top: list.scrollHeight, behavior })
    }
  }, [])

  useEffect(() => {
    const feed = feedRef.current
    if (!feed || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => {
      if (sticks.current) toBottom()
    })
    observer.observe(feed)
    return () => observer.disconnect()
  }, [toBottom])

  const onScroll = useCallback(() => {
    const list = listRef.current
    if (!list) return
    const near = list.scrollHeight - list.scrollTop - list.clientHeight <= NEAR_BOTTOM_PX
    sticks.current = near
    setIsNearBottom(near)
    if (near) setUnseenBelow(0)
  }, [])

  const forceBottom = useCallback(() => {
    forced.current = true
  }, [])
  const holdPlace = useCallback(() => {
    const list = listRef.current
    if (list) heldPlace.current = { scrollHeight: list.scrollHeight, scrollTop: list.scrollTop }
  }, [])
  const releasePlace = useCallback(() => {
    heldPlace.current = null
  }, [])

  const reset = useCallback(() => {
    sticks.current = true
    forceBottom()
    releasePlace()
    setIsNearBottom(true)
    setUnseenBelow(0)
  }, [forceBottom, releasePlace])

  /** Moves the view after a draw: keeps the held place, goes to the end when
   *  forced or following, and otherwise counts what the reader has not seen. */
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
        toBottom('auto')
      }
      return
    }
    if (!changed) return
    if (sticks.current) {
      toBottom('auto')
    } else if (rowCount > 0) {
      setUnseenBelow((count) => count + 1)
    }
  }, [toBottom])

  return { listRef, feedRef, isNearBottom, unseenBelow, onScroll, toBottom, forceBottom, holdPlace, releasePlace, reset, follow }
}

export function useFollowTail({ follow }: TranscriptScroll, { signature, rowCount, isLoading }: TranscriptTail): void {
  useLayoutEffect(() => {
    follow({ signature, rowCount, isLoading })
  }, [signature, isLoading, rowCount, follow])
}
