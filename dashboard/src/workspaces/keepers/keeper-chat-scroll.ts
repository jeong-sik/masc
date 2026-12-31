import { useSignal } from '@preact/signals-react'
import { useCallback, useEffect, useLayoutEffect, useRef, type RefObject } from 'react'

type Reading = 'following' | 'earlier' | 'unseen'

/** Scroll heights are whole CSS pixels, but scrollTop can be fractional.
 *  A list with zero clientHeight is hidden or not yet laid out. */
function atEnd(list: HTMLElement): boolean {
  return list.clientHeight > 0 && Math.ceil(Math.max(0, list.scrollTop)) + list.clientHeight >= list.scrollHeight
}

/** Optional virtualizer geometry adapter for `useTranscriptScroll`. */
export interface VirtualTranscriptAdapter {
  readonly isActive: boolean
  readonly count: number
  readonly captureAnchor: () => { readonly anchorKey: string; readonly offsetTop: number; readonly start: number } | null
  readonly locateAnchor: (anchorKey: string) => { readonly index: number; readonly start: number } | null
  readonly scrollToIndex: (index: number, options?: { readonly align?: 'start' | 'center' | 'end' | 'auto' }) => void
  readonly scrollToOffset: (offset: number) => void
}

interface HeldPlace {
  readonly scrollHeight: number
  readonly scrollTop: number
  readonly anchorKey: string | null
  readonly offsetTop: number
}

interface SettleAnchor {
  readonly anchorKey: string
  readonly offsetTop: number
  expectedTop: number
}

const POST_PREPEND_SETTLE_MS = 1000

function findItemRow(list: HTMLElement, anchorKey: string): HTMLElement | null {
  for (const row of list.querySelectorAll<HTMLElement>('[data-chat-item-key]')) {
    if (row.dataset.chatItemKey === anchorKey) return row
  }
  return null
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
  /** Synchronously reports whether the reader is currently following the tail. */
  readonly isFollowing: () => boolean
  /** Immediately scrolls to the tail and records the clamped end position. */
  readonly toBottom: () => void
  /** Keeps the virtualizer geometry handle current for anchor capture/restoration. */
  readonly syncVirtualizer: (adapter: VirtualTranscriptAdapter | null) => void
  /** Re-aligns the post-prepend anchor when newly prepended rows finish measuring. */
  readonly settlePlacedAnchor: () => void
  /** Active anchor key while holding or settling across an earlier-page prepend. */
  readonly getHeldAnchorKey: () => string | null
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
  const virtualRef = useRef<VirtualTranscriptAdapter | null>(null)
  // A bookmark and the next streamed fragment can arrive in the same frame.
  // The scroll handler and the rendered control share one synchronous state.
  const reading = useSignal<Reading>('following')
  // A growing composer can change the list height between scroll events.
  // A notification at the same position isn't a move away from the end.
  const followedTop = useRef<number | null>(null)
  const forced = useRef(true)
  const heldPlace = useRef<HeldPlace | null>(null)
  const settleAnchor = useRef<SettleAnchor | null>(null)
  const settleTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const drawnTail = useRef('')

  const clearSettle = useCallback(() => {
    settleAnchor.current = null
    if (settleTimer.current !== null) {
      clearTimeout(settleTimer.current)
      settleTimer.current = null
    }
  }, [])

  const syncVirtualizer = useCallback((adapter: VirtualTranscriptAdapter | null) => {
    virtualRef.current = adapter
  }, [])

  const getHeldAnchorKey = useCallback(
    () => heldPlace.current?.anchorKey ?? settleAnchor.current?.anchorKey ?? null,
    [],
  )

  const isFollowing = useCallback(() => reading.peek() === 'following', [reading])

  const toBottom = useCallback(() => {
    const list = listRef.current
    if (!list) return
    clearSettle()
    reading.value = 'following'
    const virtual = virtualRef.current
    if (virtual?.isActive && virtual.count > 0 && !atEnd(list)) {
      virtual.scrollToIndex(virtual.count - 1, { align: 'end' })
    }
    list.scrollTop = list.scrollHeight
    // Keep the browser's clamped position, including any fractional part.
    // Before layout or while hidden, scrollTop 0 is not a followed end.
    followedTop.current = atEnd(list) ? list.scrollTop : null
  }, [clearSettle, reading])

  const go = useCallback(() => {
    toBottom()
    listRef.current?.focus({ preventScroll: true })
  }, [toBottom])

  useEffect(() => {
    const list = listRef.current
    if (!list) return
    list.addEventListener('wheel', clearSettle, { passive: true })
    list.addEventListener('pointerdown', clearSettle, { passive: true })
    list.addEventListener('touchstart', clearSettle, { passive: true })
    list.addEventListener('keydown', clearSettle, { passive: true })
    return () => {
      list.removeEventListener('wheel', clearSettle)
      list.removeEventListener('pointerdown', clearSettle)
      list.removeEventListener('touchstart', clearSettle)
      list.removeEventListener('keydown', clearSettle)
      clearSettle()
    }
  }, [clearSettle])

  const settlePlacedAnchor = useCallback(() => {
    const list = listRef.current
    const settle = settleAnchor.current
    if (!list || !settle || heldPlace.current || list.clientHeight === 0) return
    const anchorRow = findItemRow(list, settle.anchorKey)
    if (anchorRow) {
      const box = anchorRow.getBoundingClientRect()
      if (box.height > 0) {
        const delta = Math.round(box.top - list.getBoundingClientRect().top - settle.offsetTop)
        if (Math.abs(delta) > 1) {
          const nextTop = Math.max(0, list.scrollTop + delta)
          list.scrollTop = nextTop
          settle.expectedTop = list.scrollTop
        }
        return
      }
    }
    const virtual = virtualRef.current
    if (virtual?.isActive) {
      const located = virtual.locateAnchor(settle.anchorKey)
      if (located !== null) {
        const nextTop = Math.max(0, located.start - settle.offsetTop)
        if (Math.abs(nextTop - list.scrollTop) > 1) {
          list.scrollTop = nextTop
          settle.expectedTop = list.scrollTop
        }
      }
    }
  }, [])

  useEffect(() => {
    const feed = feedRef.current
    const list = listRef.current
    if (!feed || !list || typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(() => {
      if (heldPlace.current || list.clientHeight === 0) return
      if (settleAnchor.current) {
        settlePlacedAnchor()
        return
      }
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
  }, [reading, settlePlacedAnchor, toBottom])

  const onScroll = useCallback(() => {
    const list = listRef.current
    if (!list || list.clientHeight === 0) return
    if (settleAnchor.current && Math.abs(list.scrollTop - settleAnchor.current.expectedTop) > 2) {
      clearSettle()
    }
    if (reading.peek() === 'following' && list.scrollTop === followedTop.current) return
    if (atEnd(list)) {
      followedTop.current = list.scrollTop
      reading.value = 'following'
    } else {
      followedTop.current = null
      if (reading.peek() === 'following') reading.value = 'earlier'
    }
  }, [clearSettle, reading])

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
    clearSettle()
    if (!list) return
    const virtual = virtualRef.current
    let anchorKey: string | null = null
    let offsetTop = 0

    const listRect = list.getBoundingClientRect()
    for (const row of list.querySelectorAll<HTMLElement>('[data-chat-item-key]')) {
      const box = row.getBoundingClientRect()
      if (box.height > 0 && box.bottom > listRect.top) {
        anchorKey = row.dataset.chatItemKey ?? null
        offsetTop = box.top - listRect.top
        break
      }
    }

    if (anchorKey === null && virtual?.isActive) {
      const captured = virtual.captureAnchor()
      if (captured !== null) {
        anchorKey = captured.anchorKey
        offsetTop = captured.offsetTop
      }
    }

    heldPlace.current = {
      scrollHeight: list.scrollHeight,
      scrollTop: list.scrollTop,
      anchorKey,
      offsetTop,
    }
  }, [clearSettle])

  const releasePlace = useCallback(() => {
    heldPlace.current = null
    clearSettle()
  }, [clearSettle])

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
      const virtual = virtualRef.current
      const anchorRow = place.anchorKey !== null ? findItemRow(list, place.anchorKey) : null
      const anchorBox = anchorRow?.getBoundingClientRect()
      const located = place.anchorKey !== null && virtual?.isActive
        ? virtual.locateAnchor(place.anchorKey)
        : null

      if (anchorBox && anchorBox.height > 0) {
        const delta = Math.round(anchorBox.top - list.getBoundingClientRect().top - place.offsetTop)
        const targetTop = Math.max(0, list.scrollTop + delta)
        if (virtual?.isActive) virtual.scrollToOffset(targetTop)
        list.scrollTop = targetTop
        settleAnchor.current = {
          anchorKey: place.anchorKey!,
          offsetTop: place.offsetTop,
          expectedTop: list.scrollTop,
        }
        if (settleTimer.current !== null) clearTimeout(settleTimer.current)
        settleTimer.current = setTimeout(() => {
          settleAnchor.current = null
          settleTimer.current = null
        }, POST_PREPEND_SETTLE_MS)
      } else if (located !== null) {
        const targetTop = Math.max(0, located.start - place.offsetTop)
        if (Math.abs(place.offsetTop) < 1) {
          virtual!.scrollToIndex(located.index, { align: 'start' })
        } else {
          virtual!.scrollToOffset(targetTop)
        }
        list.scrollTop = targetTop
        settleAnchor.current = {
          anchorKey: place.anchorKey!,
          offsetTop: place.offsetTop,
          expectedTop: list.scrollTop,
        }
        if (settleTimer.current !== null) clearTimeout(settleTimer.current)
        settleTimer.current = setTimeout(() => {
          settleAnchor.current = null
          settleTimer.current = null
        }, POST_PREPEND_SETTLE_MS)
      } else {
        list.scrollTop = place.scrollTop + Math.max(0, list.scrollHeight - place.scrollHeight)
      }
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
  return {
    listRef,
    feedRef,
    composerRef,
    latest,
    onScroll,
    forceBottom,
    holdPlace,
    releasePlace,
    reset,
    follow,
    isFollowing,
    toBottom,
    syncVirtualizer,
    settlePlacedAnchor,
    getHeldAnchorKey,
  }
}

export function useFollowTail({ follow }: TranscriptScroll, { signature, rowCount, isLoading }: TranscriptTail): void {
  useLayoutEffect(() => {
    follow({ signature, rowCount, isLoading })
  }, [signature, isLoading, rowCount, follow])
}
