/**
 * Which item the Inbox shows, and where the focus goes when that changes. The reader picks the item: with a row, a key,
 * a filter, a search or an address. Reading a list again does not. An item that left its list stays on screen as it was
 * last read, until the reader goes on.
 */
import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import { isEpochCurrent } from '../../core/auth'
import { isEditableTarget } from '../../lib/keyboard'
import { currentRoute, type ResolvedRoute } from '../../routes/router'
import { lastInboxRequest } from '../../shell/shell-state'
import type { InboxEntry, OpenInboxRequest } from './types'

// A reply can outlive the component that sent it. Only the reader of this
// session receives it. No key is kept after delivery: a later request can
// reuse it, and a list update alone never means that we answered.
type InboxReceipt = (epoch: number, key: string) => void
const readers = new Set<InboxReceipt>()

export function useInboxReceipts(epoch: number, receive: (key: string) => void) {
  useLayoutEffect(() => {
    const read: InboxReceipt = (owner, key) => {
      if (owner === epoch) receive(key)
    }
    readers.add(read)
    return () => { readers.delete(read) }
  })

  return (key: string) => {
    if (!isEpochCurrent(epoch)) return
    const left = lastInboxRequest.peek()
    if (left?.epoch === epoch && left.entry.key === key) lastInboxRequest.value = null
    for (const read of [...readers]) read(epoch, key)
  }
}

export interface InboxSelection {
  readonly selectedKey: string | null
  readonly selectedEntry: InboxEntry | null
  /** Whether the item shown still waits, as far as the lists say. */
  readonly isWaiting: boolean
  readonly pick: (entry: InboxEntry) => void
  readonly step: (by: 1 | -1) => void
  /** Whether the reader is still in the Inbox. For an answer that arrives after the render that asked for it. */
  readonly isHere: () => boolean
  /** Leaves an item that was decided here for the next one, and gives that. Null when the reader had left it before. */
  readonly goOn: (decidedKey: string) => { readonly next: InboxEntry | null } | null
}

export function useInboxSelection({ route, epoch, canRead, waiting, listed, isCurrent, view, linkedKey, isLinkInView, openLinked }: {
  /** The address this is drawn for. */
  readonly route: ResolvedRoute
  readonly epoch: number
  readonly canRead: boolean
  /** All that waits. */
  readonly waiting: readonly InboxEntry[]
  /** What the filter and the search let through. Null while the screen shows no list. */
  readonly listed: readonly InboxEntry[] | null
  /** A cached row can be shown while its source is being read again. */
  readonly isCurrent: (entry: InboxEntry) => boolean
  /** The filter and the search, as the reader set them. */
  readonly view: string
  /** The item that the address names. */
  readonly linkedKey: string | null
  /** Whether the reader's own filter shows that item too. */
  readonly isLinkInView: boolean
  /** Goes to the address of an item, or to the list's own for none. */
  readonly openLinked: (entry: InboxEntry | null) => void
}): InboxSelection {
  // An address can open an item that the reader's filter leaves out. What they had picked is there again after that.
  const [open, setOpen] = useState<{ readonly [way in 'picked' | 'linked']: OpenInboxRequest | null }>(() => {
    const left = lastInboxRequest.peek()
    return { picked: left && { ...left, view }, linked: null }
  })
  const way = linkedKey === null || isLinkInView ? 'picked' : 'linked'
  useEffect(() => { lastInboxRequest.value = open[way] ?? open.picked }, [open, way])
  const draw = (request: OpenInboxRequest | null) => setOpen((before) => ({ ...before, [way]: request }))

  const last = canRead && open[way]?.epoch === epoch ? open[way] : null
  // The first row stands in for a pick: when nothing was open, and when a filter or a search leaves out what was.
  const isKept = last !== null
    && (listed === null || last.view === view || listed.some((entry) => entry.key === last.entry.key))
  // A decision can arrive while the Inbox is closed. Do not remember the first
  // row of the previous list as a new pick before its replacement arrives.
  const first = listed?.[0]
  const automatic = first && isCurrent(first) ? first.key : null
  const selectedKey = linkedKey ?? (isKept ? last.entry.key : automatic)

  const waitingEntry = waiting.find((entry) => entry.key === selectedKey) ?? null
  const asLastRead = last?.entry.key === selectedKey ? last : null
  const selectedEntry = waitingEntry ?? asLastRead?.entry ?? null
  const row = listed?.findIndex((entry) => entry.key === selectedKey) ?? -1
  const place = row === -1 ? asLastRead?.place ?? 0 : row
  if (canRead && selectedEntry !== null && listed !== null
    && (asLastRead?.entry !== selectedEntry || asLastRead.place !== place || asLastRead.view !== view)) {
    draw({ epoch, view, entry: selectedEntry, place })
  }

  const pick = (entry: InboxEntry | null) => {
    if (linkedKey !== null) openLinked(entry)
    else draw(entry && { epoch, view, entry, place: listed?.indexOf(entry) ?? 0 })
  }

  // What is on screen, for an answer that arrives later. A screen that was left stays on display until the next one is
  // ready, so the address tells whether the reader is still here.
  const drawn = { route, selectedKey, listed, place, pick }
  const latest = useRef<typeof drawn | null>(null)
  useLayoutEffect(() => {
    latest.current = drawn
    return () => { latest.current = null }
  })
  const here = () => latest.current?.route === currentRoute.peek() ? latest.current : null

  return {
    selectedKey,
    selectedEntry,
    isWaiting: waitingEntry !== null,
    pick,
    step(by) {
      if (listed === null || listed.length === 0) return
      // The place of an item that left is taken by the one after it.
      const next = row === -1 && by === 1 ? place : place + by
      pick(listed[Math.max(0, Math.min(next, listed.length - 1))]!)
    },
    isHere: () => here() !== null,
    goOn(decidedKey) {
      // The Inbox does not come back to it, also when the reader has left the Inbox or followed an address by now.
      const unlessDecided = (request: OpenInboxRequest | null) => request?.entry.key === decidedKey ? null : request
      setOpen((before) => ({ ...before, picked: unlessDecided(before.picked) }))
      const shown = here()
      if (shown?.selectedKey !== decidedKey) return null
      const rest = shown.listed?.filter((entry) => entry.key !== decidedKey) ?? []
      const next = rest[Math.min(shown.place, rest.length - 1)] ?? null
      shown.pick(next)
      return { next }
    },
  }
}

/**
 * Puts the focus on the heading of an item once it is on screen: of one that an address names, and of one that
 * `focusNext` is told of, null for whichever the plain Inbox shows. Until then the reader can use the rest of the
 * dashboard without being pulled back.
 */
export function useItemFocus({ epoch, linkedKey, shownKey, isLinkedAbsent }: {
  readonly epoch: number
  readonly linkedKey: string | null
  /** The item whose detail is on screen. */
  readonly shownKey: string | null
  readonly isLinkedAbsent: boolean
}): { readonly headingRef: RefObject<HTMLHeadingElement | null>; readonly focusNext: (key: string | null) => void } {
  const headingRef = useRef<HTMLHeadingElement>(null)
  // The item to come and where the focus was when that was known. Null for one that comes without the focus.
  const coming = useRef<{ readonly key: string | null; readonly from: Element | null } | null>(null)

  useLayoutEffect(() => {
    const stay = () => { if (coming.current !== null) coming.current = { ...coming.current, from: null } }
    document.addEventListener('pointerdown', stay, true)
    document.addEventListener('keydown', stay, true)
    return () => {
      document.removeEventListener('pointerdown', stay, true)
      document.removeEventListener('keydown', stay, true)
    }
  }, [])

  useLayoutEffect(() => {
    // `focusNext` told of an address that the Inbox went to by itself.
    if (coming.current?.key === linkedKey) return
    coming.current = linkedKey === null ? null : { key: linkedKey, from: document.activeElement }
  }, [linkedKey, epoch])

  useLayoutEffect(() => {
    if (coming.current === null) return
    const { key, from } = coming.current
    if (isLinkedAbsent && key === linkedKey) {
      coming.current = null
      return
    }
    const heading = headingRef.current
    if (!heading || (key === null ? linkedKey !== null : key !== shownKey)) return
    coming.current = null
    const active = document.activeElement
    if (from === null || isEditableTarget(active)) return
    if (active === from || active === document.body || active === heading.closest('.md-detail')) {
      heading.focus({ preventScroll: true })
    }
  }, [linkedKey, shownKey, isLinkedAbsent, epoch])

  return {
    headingRef,
    focusNext(key) {
      const active = document.activeElement
      const isInDetail = headingRef.current?.closest('.md-detail')?.contains(active) === true
      coming.current = { key, from: active === document.body || isInDetail ? active : null }
    },
  }
}
