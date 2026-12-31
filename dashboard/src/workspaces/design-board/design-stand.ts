/** Which drafts stand before the person, and what brings another one there. */

import { useSignal, type ReadonlySignal } from '@preact/signals-react'
import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import {
  asDrawn, groundFor, isWide, lyingWhile, paneFor, placeAt, placesIn, rowOf, scaleFor, seatsFor, slotFor, spotIn, swapped, UNDER_THE_END,
  wholeFor, zoomBy, zoomIn, zoomOut, type Held, type Lying, type Row, type Scales, type Size, type ZoomMode,
} from './design-lie'

export type ViewMode = 'beside' | 'alone' | 'overlay'

export type StageHotkey =
  | { readonly kind: 'step'; readonly by: 1 | -1 }
  | { readonly kind: 'bring'; readonly index: number }
  | { readonly kind: 'noop' }
  | { readonly kind: 'trade' }
  | { readonly kind: 'cycle-view' }
  | { readonly kind: 'toggle-pins' }
  | { readonly kind: 'zoom-fit' }
  | { readonly kind: 'zoom-whole' }
  | { readonly kind: 'zoom-in' }
  | { readonly kind: 'zoom-out' }
  | { readonly kind: 'toggle-help' }
  | { readonly kind: 'close-help' }

const DEFAULT_WIPE = 50
const DEFAULT_OPACITY = 100
const PAN_EPSILON = 0.5
/** A browser rounds where it scrolls to. */
const ROUNDED = 1

const clampPercent = (value: number) => Math.max(0, Math.min(100, Math.round(value)))

function isInsideContentEditable(target: EventTarget | null): boolean {
  return target instanceof Element && target.closest('[contenteditable]:not([contenteditable="false"])') !== null
}

/** Classifies a keyboard event on the design stage, returning `null` when it belongs to typing or another widget. */
export function stageHotkeyOf(event: KeyboardEvent, count: number, helpOpen = false): StageHotkey | null {
  const { target } = event
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey) return null
  if (isEditableTarget(target) || isInsideContentEditable(target) || hasOpenModalDialog()) return null

  if (helpOpen && event.key === 'Escape') return { kind: 'close-help' }
  if (event.key === '?') return { kind: 'toggle-help' }
  if (event.key === '+' || event.key === '=' || event.code === 'NumpadAdd') return { kind: 'zoom-in' }
  if ((!event.shiftKey && event.key === '-') || event.code === 'NumpadSubtract') return { kind: 'zoom-out' }
  if (!event.shiftKey && event.key === '0') return { kind: 'zoom-fit' }
  if (event.shiftKey && event.code === 'Digit1') return { kind: 'zoom-whole' }
  if (event.key === 'v' || event.key === 'V' || (!event.shiftKey && event.code === 'KeyV')) return { kind: 'cycle-view' }
  if (event.key === 'h' || event.key === 'H' || (!event.shiftKey && event.code === 'KeyH')) return { kind: 'toggle-pins' }

  if (event.shiftKey) return null
  // They move the pin in the person's hand.
  if (event.key.startsWith('Arrow') && target instanceof Element && target.closest('[data-in-hand]') !== null) return null
  const digit = /^[1-9]$/.test(event.key) ? Number(event.key) : 0
  // On a button or link the space bar activates it.
  const pressing = target instanceof Element && target.closest('button, a') !== null
  if (event.key === 'ArrowRight') return { kind: 'step', by: 1 }
  if (event.key === 'ArrowLeft') return { kind: 'step', by: -1 }
  if (digit > count) return { kind: 'noop' }
  if (digit > 0) return { kind: 'bring', index: digit - 1 }
  if (event.code === 'Space' && !pressing) return { kind: 'trade' }
  return null
}

export interface Stand {
  readonly stage: RefObject<HTMLDivElement | null>
  /** The size of the stage. */
  readonly width: number
  readonly height: number
  /** How many drafts lie beside each other, without a gap: as many as fit, and all of them at any other size. With one, the
   *  others follow it to the right and to the left. */
  readonly seats: number
  /** Whether the stage goes every way, over the mat around the drafts. Otherwise across is which draft it is. */
  readonly isFree: boolean
  /** Whether the drafts that fit are where they were put, with nothing moved across. */
  readonly isSettled: boolean
  readonly row: Row
  /** Whether more than one could stand here. */
  readonly roomy: boolean
  /** Whether two drafts can be stacked in overlay comparison mode. */
  readonly canOverlay: boolean
  readonly view: ViewMode
  readonly pane: number
  /** Where the middle of the drafts is that stand. */
  readonly middle: number
  /** Whether the panel about an element stands at their right, and not below the stage. */
  readonly hasSide: boolean
  readonly scale: number
  readonly zoom: ZoomMode
  /** How large `zoom` makes the pages. */
  readonly size: Size
  /** Whether a page is wider than its pane, so that a part of it can be out of sight. */
  readonly panning: boolean
  /** `[compareIndex, primaryIndex]` while overlay mode is active, otherwise `null`. */
  readonly overlayPair: readonly [number, number] | null
  /** Curtain-wipe split percentage (`0` to `100`). */
  readonly wipe: ReadonlySignal<number>
  /** Onion-skin opacity percentage (`0` to `100`). */
  readonly opacity: ReadonlySignal<number>
  readonly pinsHidden: boolean
  readonly helpOpen: boolean
  /** The draft in each place, as the screen shows it now. */
  readonly lying: Lying
  /** The drafts that stand, from the left. Whoever moves across can come to any of them. */
  readonly standing: Lying
  /** Those of them that are in front of the person. */
  readonly shown: Lying
  readonly held: boolean
  /** One draft at a time, or as many as there is room for. */
  alone(alone: boolean): void
  setView(view: ViewMode): void
  cycleView(): void
  setZoom(zoom: ZoomMode): void
  zoomIn(): void
  zoomOut(): void
  /** So many times as large as they are, without a step. */
  zoomBy(by: number): void
  /** Goes on by so many pixels: down the page, and across where the stage goes every way. */
  moveBy(way: { readonly x: number; readonly y: number }): void
  setWipe(percent: number): void
  setOpacity(percent: number): void
  swapOverlay(): void
  togglePins(): void
  toggleHelp(): void
  closeHelp(): void
  bring(draft: number): void
  /** Shows a draft in the place of a standing one, until `letGo`. */
  look(draft: number): void
  /** Shows the drafts at both sides of a seam each in the other's place, until `letGo`. */
  trade(seam?: number): void
  letGo(): void
  onScroll(): void
}

/**
 * The browser's own scrolling holds the place: down is the place on the page, the same for every draft. Beside each other
 * the drafts lie on a mat that is half a stage wider at both sides, so across is the place of the row that is in the middle
 * of the stage. For a draft that stands alone, across is which draft that is. So a finger, a wheel and a key all move the
 * same thing.
 */
export function useStand({ stage, count, page, tall, chosen, hasPanel }: {
  readonly stage: Stand['stage']
  readonly count: number
  /** The width of the pages, and the height of the longest, in CSS pixels. */
  readonly page: number
  readonly tall: number
  /** The draft that is marked as the one. It keeps its place when another comes. */
  readonly chosen: number | null
  /** Whether the drafts make room at their right for the panel about an element. */
  readonly hasPanel: boolean
}): Stand {
  const [{ outer, width, height, head }, setBox] = useState({ outer: 0, width: 0, height: 0, head: 0 })
  const [viewChoice, setViewChoice] = useState<ViewMode>('beside')
  const [zoom, setZoomMode] = useState<ZoomMode>('fit')
  const [{ isHome, first, last }, setSight] = useState({ isHome: true, first: 0, last: 0 })
  // Only the curtain and its controls follow continuous slider input.
  const wipe = useSignal(DEFAULT_WIPE)
  const opacity = useSignal(DEFAULT_OPACITY)
  const [pinsHidden, setPinsHidden] = useState(false)
  const [helpOpen, setHelpOpen] = useState(false)
  const [lying, setLying] = useState<Lying>(() => asDrawn(count))
  // A question that opens again has the marked draft in front: that is the one that would be handed in.
  const [{ at, before }, setFront] = useState(() => {
    const first = chosen ?? 0
    return { at: first, before: first === 0 ? Math.min(1, count - 1) : 0 }
  })
  const [held, setHeld] = useState<Held | null>(null)

  // By the width with the scroll bar, which only comes with the second draft.
  const room = outer === 0 ? 1 : seatsFor(outer, page, count)
  const canOverlay = count >= 2
  const view: ViewMode = viewChoice === 'overlay' && canOverlay ? 'overlay'
    : viewChoice === 'alone' || room === 1 ? 'alone' : 'beside'
  const isBeside = view === 'beside'
  const pane = paneFor(width, page, isBeside ? room : 1)
  const fit = scaleFor(pane, page)
  const scales: Scales = { fit, whole: wholeFor({ width, height, head, page, tall, count: isBeside ? count : 1, fitScale: fit }) }
  const size: Size = zoom === 'whole' ? scales.whole : zoom
  const scale = scaleFor(pane, page, size)
  const drawnWidth = page * scale
  const panning = zoom !== 'fit' && pane > 0 && drawnWidth > pane + PAN_EPSILON
  // At any size but the one that fits, all of them lie in one row that the person moves about.
  const isLoose = zoom !== 'fit'
  const seats = !isBeside ? 1 : isLoose ? count : room
  const isFree = view !== 'alone' || panning || (count === 1 && isWide(outer))
  const slot = isBeside && isLoose ? slotFor(drawnWidth, width, count) : pane
  const { middle, hasSide } = groundFor(width, isBeside ? seats * slot : drawnWidth, hasPanel)
  const table: Row = isBeside ? rowOf({ stage: width, middle, slot, seats, count })
    : { lefts: [middle - drawnWidth / 2], slot: drawnWidth, width: Math.max(width, drawnWidth) }
  /** Across, where nothing was moved. */
  const home = isBeside && isLoose ? table.width / 2 : width / 2
  const isSettled = isBeside && !isLoose && isHome
  const row = view === 'alone' ? asDrawn(count) : lying
  const now = lyingWhile(row, held)
  const overlayPair: readonly [number, number] | null = view === 'overlay' && now.length >= 2 ? [now[0]!, now[1]!] : null
  const activeSlots = view === 'overlay' ? 2 : seats
  const stands = (draft: number) => (view === 'alone' ? draft === at : lying.indexOf(draft) < activeSlots)
  /** The place that another draft takes: the last one whose draft is not the chosen one. */
  const giving = activeSlots > 1 && lying[activeSlots - 1] === chosen ? activeSlots - 2 : activeSlots - 1

  /** What of the row was in the middle of the stage when it was last heard of. */
  const across = useRef(0)
  /** Whether the person brought that there. */
  const isMoved = useRef(false)
  const hear = (left: number) => {
    if (Math.abs(left - across.current) > ROUNDED) isMoved.current = true
    across.current = left
  }
  const see = (left: number) => {
    const isHome = Math.abs(left - width / 2) <= ROUNDED, places = placesIn(table, left, width)
    const first = places[0] ?? 0, last = places.at(-1) ?? first
    setSight(was => (was.isHome === isHome && was.first === first && was.last === last ? was : { isHome, first, last }))
  }
  const moveTo = (left: number) => {
    stage.current?.scrollTo?.({ left, behavior: 'instant' })
    across.current = left
    see(left)
  }
  const goHome = () => {
    if (!isFree) return
    moveTo(home)
    isMoved.current = false
  }
  const goTo = (draft: number) => {
    if (draft !== at) setFront({ at: draft, before: at })
    moveTo(isFree ? home : draft * width)
  }
  const middlePlace = () => placeAt(table, stage.current?.scrollLeft ?? across.current)
  const showPlace = (index: number) => {
    const left = table.lefts[Math.max(0, Math.min(count - 1, index))]
    if (left === undefined) return
    moveTo(left + slot / 2)
    isMoved.current = true
  }

  useLayoutEffect(() => {
    const node = stage.current
    if (node === null) return
    const measure = () => {
      const outer = node.offsetWidth, width = node.clientWidth, height = node.clientHeight
      const head = lies?.offsetTop ?? 0
      setBox(was => was.outer === outer && was.width === width && was.height === height && was.head === head
        ? was : { outer, width, height, head })
    }
    const lies = node.querySelector<HTMLElement>('.db-lying'), asked = node.querySelector('.db-asked')
    measure()
    const watcher = new ResizeObserver(measure)
    watcher.observe(node)
    if (asked !== null) watcher.observe(asked)
    // The keys that scroll a page scroll this one from the start.
    node.dataset.fresh = ''
    node.addEventListener('blur', () => { delete node.dataset.fresh }, { once: true })
    node.focus({ preventScroll: true })
    return () => watcher.disconnect()
  }, [stage])

  // Whoever stood goes on standing when there is room for more of them, or for fewer, and so does the one in the middle of
  // the stage for a person who moved them about.
  const laid = { view, room, isFree, isLoose, table, home: width / 2 }
  const had = useRef(laid)
  // In the row of all of them, the one that the person went to has no place of its own. It comes to one when they fit again.
  const goal = useRef<number | null>(null)
  useLayoutEffect(() => {
    const was = had.current
    had.current = laid
    // Only their size is another one, or that of the stage. What is in the middle stays there.
    if (typeof zoom === 'number' && isFree && was.isFree && was.view === view) {
      moveTo(spotIn(was.table, table, across.current))
      return
    }
    const wasVisible = was.view === 'overlay' ? 2 : was.room
    const wasMoved = was.view === 'beside' && (was.isLoose ? isMoved.current : Math.abs(across.current - was.home) > ROUNDED)
    const wanted = was.view === 'alone' ? at : wasMoved ? lying[placeAt(was.table, across.current)] ?? 0 : goal.current
    goal.current = isBeside && isLoose ? wanted : null
    const main = wanted ?? (chosen !== null && lying.indexOf(chosen) < wasVisible ? chosen : lying[0] ?? 0)
    if (view === 'alone') {
      goTo(main)
    } else {
      const visible = view === 'overlay' ? 2 : seats
      setLying(was => (was.indexOf(main) < visible ? was : swapped(was, was.indexOf(main), 0)))
      goHome()
    }
  }, [view, seats, width, isFree, zoom, slot, drawnWidth])

  // Another frame, or the same one at another size, begins where the person was on the page.
  const top = useRef(0)
  const drawn = useRef(tall * scale)
  // All of them, down to the clips at their ends. What is asked stays in sight above them where there is room for it.
  const wholeTop = Math.max(0, head + tall * scale + UNDER_THE_END - height)
  useLayoutEffect(() => {
    const node = stage.current
    const was = drawn.current
    drawn.current = tall * scale
    if (node === null) return
    if (zoom === 'whole') {
      node.scrollTop = wholeTop
      return
    }
    if (was <= 0 || was === drawn.current || top.current === 0) return
    const start = node.querySelector<HTMLElement>('.db-lying')?.offsetTop
    if (start === undefined || top.current <= start) return
    node.scrollTop = start + (top.current - start) * (drawn.current / was)
  }, [tall, scale, zoom, head, height])

  const bring = (draft: number) => {
    if (view === 'alone') { goTo(draft); return }
    if (isBeside && isLoose) { showPlace(lying.indexOf(draft)); return }
    if (!stands(draft)) setLying(was => swapped(was, was.indexOf(draft), giving))
    if (isBeside) goHome()
  }
  const look = (draft: number) => {
    const seat = view === 'alone' ? at : isBeside && isLoose ? middlePlace() : giving
    const isThere = isBeside && isLoose ? lying[seat] === draft : stands(draft)
    setHeld(isThere ? null : { kind: 'draft', draft, place: seat })
  }
  const trade = (seam?: number) => {
    if (view === 'alone') look(before)
    else if (view === 'overlay') setHeld({ kind: 'seam', place: 0 })
    else setHeld({ kind: 'seam', place: seam ?? (isLoose ? Math.min(count - 2, middlePlace()) : Math.max(0, giving - 1)) })
  }
  const letGo = () => setHeld(null)
  const step = (by: 1 | -1) => {
    if (view === 'alone') { goTo(Math.max(0, Math.min(count - 1, at + by))); return }
    if (isBeside && isLoose) { showPlace(middlePlace() + by); return }
    for (let next = 1; next < count; next++) {
      const draft = (((lying[giving]! + by * next) % count) + count) % count
      if (!stands(draft)) { bring(draft); return }
    }
  }
  const cycleView = () => {
    if (room > 1) {
      setViewChoice(view === 'beside' ? 'alone' : view === 'alone' ? 'overlay' : 'beside')
    } else if (canOverlay) {
      setViewChoice(view === 'overlay' ? 'alone' : 'overlay')
    }
  }
  const resize = (next: (current: ZoomMode) => ZoomMode) => {
    // The person may have moved them since the browser last told of it.
    if (stage.current !== null) hear(stage.current.scrollLeft)
    setZoomMode(next)
  }
  const setZoom = (next: ZoomMode) => {
    if (next !== zoom) {
      resize(() => next)
      return
    }
    // Asked for once more, it brings back what was moved away.
    goHome()
    if (zoom === 'whole' && stage.current !== null) stage.current.scrollTop = wholeTop
  }
  const stepZoomIn = () => resize(current => zoomIn(current, scales))
  const stepZoomOut = () => resize(current => zoomOut(current, scales))
  const setWipe = (percent: number) => { wipe.value = clampPercent(percent) }
  const setOpacity = (percent: number) => { opacity.value = clampPercent(percent) }
  const swapOverlay = () => { if (count >= 2) setLying(was => swapped(was, 0, 1)) }
  const togglePins = () => setPinsHidden(hidden => !hidden)
  const toggleHelp = () => setHelpOpen(open => !open)
  const closeHelp = () => setHelpOpen(false)

  const keys = useRef({
    step, bring, trade, letGo, cycleView, togglePins, setZoom, stepZoomIn, stepZoomOut, toggleHelp, closeHelp, helpOpen,
  })
  keys.current = {
    step, bring, trade, letGo, cycleView, togglePins, setZoom, stepZoomIn, stepZoomOut, toggleHelp, closeHelp, helpOpen,
  }
  useEffect(() => {
    const down = (event: KeyboardEvent) => {
      const { target } = event
      const here = target === document.body || (target instanceof Element && stage.current?.closest('.db-room')?.contains(target))
      if (!here) return
      const action = stageHotkeyOf(event, count, keys.current.helpOpen)
      if (action === null) return
      switch (action.kind) {
        case 'step': keys.current.step(action.by); break
        case 'bring': keys.current.bring(action.index); break
        case 'noop': break
        case 'trade': if (!event.repeat) keys.current.trade(); break
        case 'cycle-view': keys.current.cycleView(); break
        case 'toggle-pins': keys.current.togglePins(); break
        case 'zoom-fit': keys.current.setZoom('fit'); break
        case 'zoom-whole': keys.current.setZoom('whole'); break
        case 'zoom-in': keys.current.stepZoomIn(); break
        case 'zoom-out': keys.current.stepZoomOut(); break
        case 'toggle-help': keys.current.toggleHelp(); break
        case 'close-help': keys.current.closeHelp(); break
      }
      event.preventDefault()
    }
    const up = (event: KeyboardEvent) => { if (event.code === 'Space') keys.current.letGo() }
    // A key that goes up in another window is never heard here.
    const away = () => keys.current.letGo()
    // Before the shell hears it: there a digit leads to another workspace, and here it is the number of a draft.
    window.addEventListener('keydown', down, true)
    window.addEventListener('keyup', up)
    window.addEventListener('blur', away)
    return () => {
      window.removeEventListener('keydown', down, true)
      window.removeEventListener('keyup', up)
      window.removeEventListener('blur', away)
    }
  }, [count])

  return {
    stage, width, height, seats, roomy: room > 1, canOverlay, view, pane, middle, hasSide, scale, zoom, size, panning,
    isFree, isSettled, row: table,
    overlayPair, wipe, opacity, pinsHidden, helpOpen, lying: now,
    standing: overlayPair !== null ? overlayPair : !isBeside ? [now[at]!] : isSettled ? now.slice(0, seats) : now,
    shown: overlayPair !== null ? overlayPair : !isBeside ? [now[at]!] : isSettled ? now.slice(0, seats) : now.slice(first, last + 1),
    held: held !== null,
    alone: isAlone => setViewChoice(isAlone ? 'alone' : 'beside'),
    setView: setViewChoice,
    cycleView,
    setZoom,
    zoomIn: stepZoomIn,
    zoomOut: stepZoomOut,
    zoomBy: by => resize(current => zoomBy(current, by, scales)),
    moveBy({ x, y }) {
      const node = stage.current
      if (node === null) return
      node.scrollTop += y
      if (isFree) node.scrollLeft += x
      // The browser tells of it with the next frame, and before that the stage can have another width.
      top.current = node.scrollTop
      hear(node.scrollLeft)
    },
    setWipe,
    setOpacity,
    swapOverlay,
    togglePins,
    toggleHelp,
    closeHelp,
    bring, look, trade, letGo,
    onScroll() {
      const node = stage.current
      if (node === null) return
      top.current = node.scrollTop
      hear(node.scrollLeft)
      if (isFree) {
        see(node.scrollLeft)
        return
      }
      if (width === 0) return
      const next = Math.max(0, Math.min(count - 1, Math.round(node.scrollLeft / width)))
      if (next !== at) setFront({ at: next, before: at })
    },
  }
}
