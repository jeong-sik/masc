/**
 * Lean wrapper over `@tanstack/virtual-core` for high-density lists & tables.
 */

import { html } from '../../lib/html'
import {
  type ReactNode,
  type RefObject,
  useCallback,
  useImperativeHandle,
  useLayoutEffect,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type FocusEvent as ReactFocusEvent,
} from 'react'
import {
  Virtualizer,
  defaultRangeExtractor,
  elementScroll,
  observeElementOffset,
  observeElementRect,
  type Range,
  type Rect,
  type ScrollToOptions,
  type VirtualItem,
} from '@tanstack/virtual-core'
import { isEditableTarget, isUnmodifiedKeyDown, keyboardNavigationIndex } from '../../lib/keyboard'

const HEIGHT_100_STYLE = Object.freeze({ height: '100%' })

export interface UseVirtualListOptions<TScrollElement extends Element = HTMLDivElement> {
  readonly count: number
  readonly getScrollElement: () => TScrollElement | null
  readonly estimateSize: (index: number) => number
  readonly overscan?: number
  readonly initialHeight?: number
  readonly getItemKey?: (index: number) => string | number
  readonly rangeExtractor?: (range: Range) => number[]
  /** How far down the scroll element's content the list starts. */
  readonly scrollMargin?: number
}

export interface UseVirtualListResult {
  readonly virtualItems: readonly VirtualItem[]
  readonly totalSize: number
  readonly scrollToIndex: (index: number, options?: ScrollToOptions) => void
  readonly scrollToOffset: (offset: number, options?: ScrollToOptions) => void
  /** The offset the virtualizer last read from its scroll element. */
  readonly getScrollOffset: () => number
  readonly measureElement: (el: Element | null) => void
}

/**
 * The drawn height of a row, to the fraction of a pixel: rows placed by a
 * rounded height drift apart by the rounding (a 64.59 px row kept as 65 px
 * leaves 0.41 px of the list showing under it).
 *
 * A row without a layout box (a hidden ancestor, or a DOM that does no layout)
 * reports 0. That is no height, so the row keeps the size it already has.
 */
function measureRow<TScrollElement extends Element>(
  element: Element,
  entry: ResizeObserverEntry | undefined,
  instance: Virtualizer<TScrollElement, Element>,
): number {
  const index = instance.indexFromElement(element)
  const known = instance.itemSizeCache.get(instance.options.getItemKey(index))
  // Registered again without a resize: its observer reports every later change.
  if (!entry && known !== undefined) return known
  const drawn = entry?.borderBoxSize[0]?.blockSize ?? element.getBoundingClientRect().height
  return drawn > 0 ? drawn : known ?? instance.options.estimateSize(index)
}

/**
 * Observes the scroll viewport's size while ignoring a 0-height report when
 * the container has no layout box (a hidden ancestor, or a DOM that does no
 * layout). Without this guard, `observeElementRect` overwrites `initialRect`
 * with `{ width: 0, height: 0 }` on mount, causing `@tanstack/virtual-core`'s
 * `calculateRange` (`outerSize === 0`) to drop every row from the DOM.
 */
function observeViewportRect<TScrollElement extends Element>(
  instance: Virtualizer<TScrollElement, Element>,
  cb: (rect: Rect) => void,
): (() => void) | undefined {
  return observeElementRect(instance, (rect) => {
    if (rect.height > 0) cb(rect)
  })
}

interface WindowSnapshot {
  readonly totalSize: number
  readonly items: readonly {
    readonly index: number
    readonly key: string | number | bigint
    readonly start: number
    readonly size: number
  }[]
}

function sameWindowSnapshot(prev: WindowSnapshot | null, totalSize: number, items: readonly VirtualItem[]): boolean {
  if (prev === null || prev.totalSize !== totalSize || prev.items.length !== items.length) {
    return false
  }
  for (let i = 0; i < items.length; i++) {
    const a = prev.items[i]!
    const b = items[i]!
    if (a.index !== b.index || a.key !== b.key || a.start !== b.start || a.size !== b.size) {
      return false
    }
  }
  return true
}

function captureWindowSnapshot(totalSize: number, items: readonly VirtualItem[]): WindowSnapshot {
  return {
    totalSize,
    items: items.map((item) => ({ index: item.index, key: item.key, start: item.start, size: item.size })),
  }
}

/**
 * Avoids a redundant mount-time `scrollTo({ top: 0 })` when the scroll element
 * is already at the target offset and no explicit scroll behavior was asked for.
 */
function safeElementScroll<TScrollElement extends Element>(
  offset: number,
  options: { adjustments?: number; behavior?: ScrollBehavior },
  instance: Virtualizer<TScrollElement, Element>,
): void {
  const el = instance.scrollElement
  if (!el) return
  const adjusted = offset + (options.adjustments ?? 0)
  if (options.behavior === undefined && el.scrollTop === adjusted) return
  elementScroll(offset, options, instance)
}

/**
 * Windows a long list over `getScrollElement()`. To have a row measured, give
 * its element `data-index` and `ref=${measureElement}`; a row drawn without them
 * keeps `estimateSize`.
 */
export function useVirtualList<TScrollElement extends Element = HTMLDivElement>(
  opts: UseVirtualListOptions<TScrollElement>,
): UseVirtualListResult {
  const [, setTick] = useState(0)
  const virtualizerRef = useRef<Virtualizer<TScrollElement, Element> | null>(null)
  const lastWindowRef = useRef<WindowSnapshot | null>(null)

  // Stable callback: skips re-renders triggered solely by `isScrolling` state
  // flips when neither the visible item window nor row geometry changed.
  const handleChange = useCallback((instance: Virtualizer<TScrollElement, Element>) => {
    const nextTotalSize = instance.getTotalSize()
    const nextItems = instance.getVirtualItems()
    if (sameWindowSnapshot(lastWindowRef.current, nextTotalSize, nextItems)) {
      return
    }
    lastWindowRef.current = captureWindowSnapshot(nextTotalSize, nextItems)
    setTick((n) => (n + 1) % 1_000_000)
  }, [])

  const resolvedOptions = {
    count: opts.count,
    getScrollElement: opts.getScrollElement,
    estimateSize: opts.estimateSize,
    overscan: opts.overscan ?? 6,
    initialRect: { width: 0, height: opts.initialHeight ?? 480 },
    rangeExtractor: opts.rangeExtractor ?? defaultRangeExtractor,
    scrollMargin: opts.scrollMargin ?? 0,
    scrollToFn: safeElementScroll,
    measureElement: measureRow,
    observeElementRect: observeViewportRect,
    observeElementOffset,
    useAnimationFrameWithResizeObserver: true,
    ...(opts.getItemKey ? { getItemKey: opts.getItemKey } : {}),
    onChange: handleChange,
  }

  if (!virtualizerRef.current) {
    virtualizerRef.current = new Virtualizer<TScrollElement, Element>(resolvedOptions)
  } else {
    virtualizerRef.current.setOptions(resolvedOptions)
  }

  const virtualizer = virtualizerRef.current

  useLayoutEffect(() => virtualizer._didMount(), [virtualizer])

  // The scroll element is in the document only once a render has committed, so
  // the virtualizer attaches to it here. Attached while rendering, it finds no
  // element on the first render, and a list that is drawn once never hears its
  // own scrolling.
  useLayoutEffect(() => {
    virtualizer._willUpdate()
  })

  const scrollToIndex = useCallback(
    (index: number, options?: ScrollToOptions) => {
      virtualizerRef.current?.scrollToIndex(index, options)
    },
    [],
  )
  const scrollToOffset = useCallback(
    (offset: number, options?: ScrollToOptions) => {
      virtualizerRef.current?.scrollToOffset(offset, options)
    },
    [],
  )

  const getScrollOffset = useCallback(() => virtualizerRef.current?.scrollOffset ?? 0, [])

  const virtualItems = virtualizer.getVirtualItems()
  const totalSize = virtualizer.getTotalSize()
  lastWindowRef.current = captureWindowSnapshot(totalSize, virtualItems)

  return {
    virtualItems,
    totalSize,
    scrollToIndex,
    scrollToOffset,
    getScrollOffset,
    // One function for the life of the list: a ref that changes identity is
    // called again for every drawn row on every render.
    measureElement: virtualizer.measureElement,
  }
}

export interface VirtualListHandle {
  /** Mounts `index` via `rangeExtractor` if offscreen, scrolls it into view, and focuses its row button. */
  readonly focusIndex: (index: number) => void
  /** Scrolls `index` into view via the underlying virtualizer without stealing focus. */
  readonly scrollToIndex: (index: number, options?: ScrollToOptions) => void
}

export interface VirtualListProps<T> {
  readonly items: readonly T[]
  readonly estimateSize: number | ((index: number) => number)
  readonly height?: number | string
  readonly overscan?: number
  readonly getItemKey?: (item: T, index: number) => string | number
  readonly renderItem: (item: T, index: number) => ReactNode
  readonly empty?: ReactNode
  readonly className?: string
  readonly ariaLabel?: string
  /** Items render one enabled button directly inside each row. */
  readonly keyboardNavigation?: boolean
  /** Imperative handle for moving keyboard focus (`focusMove`) or scrolling an index into view (`scrollToIndex`) via the TanStack virtualizer. */
  readonly navRef?: RefObject<VirtualListHandle | null>
  /** External selection key; mounts the selected row via `rangeExtractor` and scrolls it into view when this key changes. */
  readonly selectedKey?: string | number | null
  /**
   * Scrolls in its parent instead of on its own: what sits above the list in
   * the parent scrolls away with it, and there is one scroller, not one inside
   * another. The parent must be a scroll container. `height` is not used.
   */
  readonly scrollParent?: boolean
  /**
   * Optional custom scroll ancestor resolver when `scrollParent` is true and
   * the scroll container is higher than `parentElement` (e.g. `.ap-main`).
   */
  readonly getScrollParent?: (list: HTMLDivElement) => HTMLElement | null
}

/** Where a list starts in its scroll ancestor's scrolled content. */
function offsetInParent(list: HTMLElement, parent: HTMLElement): number {
  return Math.max(0, Math.round(list.getBoundingClientRect().top - parent.getBoundingClientRect().top - parent.clientTop + parent.scrollTop))
}

/**
 * `offsetInParent`, kept current as what sits above the list changes size
 * or comes and goes.
 */
function useOffsetInParent(
  listRef: { readonly current: HTMLDivElement | null },
  enabled: boolean,
  getScrollParent?: (list: HTMLDivElement) => HTMLElement | null,
): number {
  const [offset, setOffset] = useState(0)
  const resolverRef = useRef(getScrollParent)
  resolverRef.current = getScrollParent
  useLayoutEffect(() => {
    const list = listRef.current
    const parent = list ? (resolverRef.current ? resolverRef.current(list) : list.parentElement) : null
    if (!enabled || !list || !parent) return
    const measure = () => setOffset(offsetInParent(list, parent))
    measure()
    if (typeof ResizeObserver === 'undefined' || typeof MutationObserver === 'undefined') return
    const sizes = new ResizeObserver(measure)
    const watchAncestors = () => {
      sizes.disconnect()
      sizes.observe(parent)
      // Observe every sibling branch between `list` and `parent` so header/filter
      // panels resizing above a nested list update `scrollMargin`.
      let node: HTMLElement | null = list
      while (node && node !== parent) {
        const container: HTMLElement | null = node.parentElement
        if (!container) break
        for (const child of container.children) if (child !== node) sizes.observe(child)
        node = container
      }
    }
    // A sibling that comes or goes moves the list without resizing a watched one.
    const siblings = new MutationObserver(() => {
      watchAncestors()
      measure()
    })
    watchAncestors()
    let ancestor: HTMLElement | null = list.parentElement
    while (ancestor) {
      siblings.observe(ancestor, { childList: true })
      if (ancestor === parent) break
      ancestor = ancestor.parentElement
    }
    return () => {
      siblings.disconnect()
      sizes.disconnect()
    }
  }, [enabled, listRef])
  return enabled ? offset : 0
}

interface RowLocation {
  readonly index: number
  readonly key: string | number
}

interface RowFocusMove extends RowLocation {
  readonly from: HTMLButtonElement | null
}

function virtualListNavIndex(event: ReactKeyboardEvent, index: number, count: number): number | null {
  const base = keyboardNavigationIndex(event, 'vertical', index, count)
  if (base !== null) return base
  if (index < 0 || index >= count || !isUnmodifiedKeyDown(event) || isEditableTarget(event.target)) return null
  if (event.code === 'KeyJ') return Math.min(count - 1, index + 1)
  if (event.code === 'KeyK') return Math.max(0, index - 1)
  return null
}

function listRowButton(button: EventTarget | null, list: HTMLDivElement | null): HTMLButtonElement | null {
  if (!(button instanceof HTMLButtonElement) || button.disabled) return null
  const row = button.parentElement
  if (!row?.classList.contains('vlist-row') || row.parentElement?.parentElement !== list) return null
  return button
}

function listRowElement(target: EventTarget | null, list: HTMLDivElement | null): HTMLElement | null {
  if (!(target instanceof Element) || !list) return null
  const row = target.closest<HTMLElement>('.vlist-row')
  if (!row || row.parentElement?.parentElement !== list) return null
  return row
}

export function VirtualList<T>(props: VirtualListProps<T>) {
  const scrollRef = useRef<HTMLDivElement>(null)
  const [focusedRow, setFocusedRow] = useState<RowLocation | null>(null)
  const [focusMove, setFocusMove] = useState<RowFocusMove | null>(null)
  const estimateRef = useRef(props.estimateSize)
  estimateRef.current = props.estimateSize
  const getItemKeyRef = useRef(props.getItemKey)
  getItemKeyRef.current = props.getItemKey
  const getScrollParentRef = useRef(props.getScrollParent)
  getScrollParentRef.current = props.getScrollParent

  const scrollParent = props.scrollParent === true || props.getScrollParent !== undefined
  const getScrollElement = useCallback(
    () => {
      const list = scrollRef.current
      if (!list) return null
      if (!scrollParent) return list
      return getScrollParentRef.current ? getScrollParentRef.current(list) : list.parentElement
    },
    [scrollParent],
  )
  const scrollMargin = useOffsetInParent(scrollRef, scrollParent, props.getScrollParent)
  const estimateSize = useCallback(
    (index: number) => {
      const est = estimateRef.current
      return typeof est === 'function' ? est(index) : est
    },
    [],
  )
  // A new item array can change which key belongs at an index without changing
  // the count. Refresh the virtualizer's measurements and DOM keys in that case.
  const getItemKey = useCallback(
    (index: number) => getItemKeyRef.current?.(props.items[index]!, index) ?? index,
    [props.items],
  )

  const indexOfRow = (row: RowLocation | null): number => {
    if (row === null) return -1
    if (row.index < props.items.length && getItemKey(row.index) === row.key) return row.index
    return props.items.findIndex((_, index) => getItemKey(index) === row.key)
  }
  const focusedIndex = indexOfRow(focusedRow)
  const moveIndex = props.keyboardNavigation ? indexOfRow(focusMove) : -1
  const selectedIndex = props.selectedKey !== undefined && props.selectedKey !== null && props.items.length > 0
    ? props.items.findIndex((_, index) => getItemKey(index) === props.selectedKey)
    : -1
  // Keep any focused row mounted while the viewport scrolls, and mount an
  // offscreen keyboard destination or external selected item before scrolling to it.
  const rangeExtractor = useCallback((range: Range) => {
    const indices = defaultRangeExtractor(range)
    const extra = [focusedIndex, moveIndex, selectedIndex].filter(index => index >= 0 && index < range.count && !indices.includes(index))
    return extra.length === 0 ? indices : [...new Set([...indices, ...extra])].sort((a, b) => a - b)
  }, [focusedIndex, moveIndex, selectedIndex])

  const { virtualItems, totalSize, scrollToIndex, getScrollOffset, measureElement: measureRowElement } = useVirtualList({
    count: props.items.length,
    getScrollElement,
    estimateSize,
    overscan: props.overscan,
    initialHeight: typeof props.height === 'number' ? props.height : 480,
    getItemKey: props.getItemKey ? getItemKey : undefined,
    rangeExtractor: (props.keyboardNavigation || props.selectedKey !== undefined || focusedRow !== null) ? rangeExtractor : undefined,
    scrollMargin,
  })

  useImperativeHandle(props.navRef, () => ({
    focusIndex(index: number) {
      if (!props.keyboardNavigation || props.items.length === 0) return
      const clamped = Math.max(0, Math.min(props.items.length - 1, Math.trunc(index)))
      setFocusMove({ from: null, index: clamped, key: getItemKey(clamped) })
    },
    scrollToIndex(index: number, options?: ScrollToOptions) {
      if (props.items.length === 0) return
      const clamped = Math.max(0, Math.min(props.items.length - 1, Math.trunc(index)))
      scrollToIndex(clamped, options ?? { align: 'auto' })
    },
  }), [props.keyboardNavigation, props.items.length, getItemKey, scrollToIndex])

  // Turning scrollParent on or off (a phone turned on its side) moves the
  // scroll to the other element. The virtualizer carries its last offset over
  // as it is; the head's height is added or taken back here, so the same rows
  // stay in view. Its offset is still the old element's: the new one has sent
  // no scroll yet.
  const lastModeRef = useRef({ scrollParent, margin: scrollMargin })
  useLayoutEffect(() => {
    const last = lastModeRef.current
    lastModeRef.current = { scrollParent, margin: scrollMargin }
    const list = scrollRef.current
    const parent = list ? (getScrollParentRef.current ? getScrollParentRef.current(list) : list.parentElement) : null
    if (last.scrollParent === scrollParent || !list || !parent) return
    const carried = getScrollOffset()
    if (scrollParent) {
      const margin = offsetInParent(list, parent)
      lastModeRef.current = { scrollParent, margin }
      parent.scrollTop = carried + margin
    } else {
      list.scrollTop = Math.max(0, carried - last.margin)
    }
  })

  const prevSelectedKeyRef = useRef<string | number | null | undefined>(props.selectedKey)
  useLayoutEffect(() => {
    const prev = prevSelectedKeyRef.current
    if (props.selectedKey !== prev) {
      prevSelectedKeyRef.current = props.selectedKey
      if (props.selectedKey !== undefined && props.selectedKey !== null && selectedIndex >= 0) {
        if (scrollParent && prev == null && selectedIndex === 0 && getScrollOffset() === 0) return
        scrollToIndex(selectedIndex, { align: 'auto' })
      }
    }
  }, [props.selectedKey, selectedIndex, scrollParent, getScrollOffset, scrollToIndex])

  const list = scrollRef.current
  const ownerDocument = list?.ownerDocument
  const previousButton = props.keyboardNavigation
    ? listRowButton(ownerDocument?.activeElement ?? null, list)
    : null

  useLayoutEffect(() => {
    // Moving a keyed row in the DOM can blur its button. Restore focus only
    // when it was on this same button immediately before this render.
    if (previousButton?.isConnected && ownerDocument?.hasFocus()
      && ownerDocument.activeElement === ownerDocument.body && listRowButton(previousButton, scrollRef.current)) {
      previousButton.focus({ preventScroll: true })
    }
    if (focusMove === null) return
    const canMove = focusMove.from === null
      ? Boolean(ownerDocument?.hasFocus())
      : Boolean(ownerDocument?.hasFocus() && ownerDocument.activeElement === focusMove.from)
    if (canMove && moveIndex >= 0) {
      const rows = scrollRef.current?.firstElementChild?.children
      const row = Array.from(rows ?? []).find(element => element.getAttribute('data-index') === String(moveIndex))
      const button = row?.firstElementChild
      if (button instanceof HTMLButtonElement && !button.disabled) {
        scrollToIndex(moveIndex, { align: 'auto' })
        button.focus()
      }
    }
    setFocusMove(null)
  })

  const onRowKeyDown = (event: ReactKeyboardEvent) => {
    const from = listRowButton(event.target, scrollRef.current)
    if (from === null) return
    const index = Number(from.parentElement?.dataset.index)
    const next = virtualListNavIndex(event, index, props.items.length)
    if (next === null) return
    event.preventDefault()
    if (next !== index) setFocusMove({ from, index: next, key: getItemKey(next) })
  }

  const onRowFocusIn = (event: ReactFocusEvent) => {
    const row = listRowElement(event.target, scrollRef.current)
    if (row === null) return
    const index = Number(row.dataset.index)
    if (!Number.isInteger(index) || index < 0 || index >= props.items.length) return
    setFocusedRow({ index, key: getItemKey(index) })
  }

  const onRowFocusOut = (event: ReactFocusEvent) => {
    const next = event.relatedTarget instanceof Node ? event.relatedTarget : null
    if (next && scrollRef.current?.contains(next)) return
    setFocusedRow(null)
  }

  const containerStyle = scrollParent
    ? undefined
    : props.height === '100%'
    ? HEIGHT_100_STYLE
    : props.height !== undefined
      ? { height: typeof props.height === 'number' ? `${props.height}px` : props.height }
      : undefined

  // Keep the `.vlist` scroll container mounted across transient empty states so
  // the virtualizer does not tear down ResizeObserver and remount from scratch
  // when filters clear or data arrives.
  const showEmpty = props.items.length === 0 && props.empty !== undefined

  return html`
    <div
      ref=${scrollRef}
      className=${`vlist ${props.className ?? ''}`.trim()}
      role=${showEmpty ? undefined : 'list'}
      aria-label=${showEmpty ? undefined : props.ariaLabel}
      aria-keyshortcuts=${props.keyboardNavigation && props.items.length > 0 ? 'ArrowUp ArrowDown Home End j k' : undefined}
      data-scroll-parent=${scrollParent ? 'true' : undefined}
      data-empty=${showEmpty ? 'true' : undefined}
      style=${containerStyle}
      onKeyDown=${props.keyboardNavigation ? onRowKeyDown : undefined}
      onFocus=${onRowFocusIn}
      onBlur=${onRowFocusOut}
    >
      ${showEmpty
        ? props.empty
        : html`
            <div className="vlist-inner" role="presentation" style=${{ height: `${totalSize}px` }}>
              ${virtualItems.map((vItem) => {
                const item = props.items[vItem.index]
                if (item === undefined) return null
                return html`
                  <div
                    key=${String(vItem.key)}
                    ref=${measureRowElement}
                    role="listitem"
                    aria-setsize=${props.items.length}
                    aria-posinset=${vItem.index + 1}
                    className="vlist-row"
                    data-index=${vItem.index}
                    style=${{ transform: `translateY(${vItem.start - scrollMargin}px)` }}
                  >
                    ${props.renderItem(item, vItem.index)}
                  </div>
                `
              })}
            </div>
          `}
    </div>
  `
}
