/** Which drafts stand before the person, and what brings another one there. */

import { useSignal, type ReadonlySignal } from '@preact/signals-react'
import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import {
  asDrawn, groundFor, lyingWhile, paneFor, scaleFor, seatsFor, swapped, zoomBy, zoomIn, zoomOut,
  type Held, type Lying, type ZoomMode,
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
  | { readonly kind: 'zoom-in' }
  | { readonly kind: 'zoom-out' }
  | { readonly kind: 'toggle-help' }
  | { readonly kind: 'close-help' }

const DEFAULT_WIPE = 50
const DEFAULT_OPACITY = 100
const PAN_EPSILON = 0.5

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
  /** How many drafts stand beside each other. With one, the others follow it to the right and to the left. */
  readonly seats: number
  /** Whether more than one could stand here. */
  readonly roomy: boolean
  /** Whether two drafts can be stacked in overlay comparison mode. */
  readonly canOverlay: boolean
  readonly view: ViewMode
  readonly pane: number
  /** Width of one pane slot on the stage, expanding when zoomed beyond `pane`. */
  readonly slot: number
  /** Where the middle of the drafts is that stand. */
  readonly middle: number
  /** Whether the panel about an element stands at their right, and not below the stage. */
  readonly hasSide: boolean
  readonly scale: number
  readonly zoom: ZoomMode
  /** True when the zoomed drawing exceeds the available pane width and 2D scroll panning is active. */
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
  /** The drafts that stand, from the left. */
  readonly standing: Lying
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
 * The browser's own scrolling holds the place: down is the place on the page, the same for every draft. For a draft that
 * stands alone, across is which draft that is. So a finger, a wheel and a key all move the same thing.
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
  const [{ outer, width, height }, setSize] = useState({ outer: 0, width: 0, height: 0 })
  const [viewChoice, setViewChoice] = useState<ViewMode>('beside')
  const [zoom, setZoom] = useState<ZoomMode>('fit')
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
  const seats = view === 'beside' ? room : 1
  const pane = paneFor(width, page, seats)
  const fitScale = scaleFor(pane, page, 'fit')
  const scale = scaleFor(pane, page, zoom)
  const drawnWidth = page * scale
  const panning = zoom !== 'fit'
    && (seats === 1 ? width > 0 && drawnWidth > width + PAN_EPSILON : pane > 0 && drawnWidth > pane + PAN_EPSILON)
  const slot = panning ? Math.max(pane, drawnWidth) : pane
  const { middle, hasSide } = groundFor(width, view === 'beside' ? seats * slot : drawnWidth, hasPanel)
  const row = view === 'alone' ? asDrawn(count) : lying
  const now = lyingWhile(row, held)
  const overlayPair: readonly [number, number] | null = view === 'overlay' && now.length >= 2 ? [now[0]!, now[1]!] : null
  const activeSlots = view === 'overlay' ? 2 : seats
  const stands = (draft: number) => (view === 'alone' ? draft === at : lying.indexOf(draft) < activeSlots)
  /** The place that another draft takes: the last one whose draft is not the chosen one. */
  const giving = activeSlots > 1 && lying[activeSlots - 1] === chosen ? activeSlots - 2 : activeSlots - 1

  const scrollTo = (draft: number) => {
    stage.current?.scrollTo?.({ left: panning ? 0 : draft * width, behavior: 'instant' })
  }
  const goTo = (draft: number) => {
    if (draft !== at) setFront({ at: draft, before: at })
    scrollTo(draft)
  }

  useLayoutEffect(() => {
    const node = stage.current
    if (node === null) return
    const measure = () => {
      const outer = node.offsetWidth, width = node.clientWidth, height = node.clientHeight
      setSize(was => was.outer === outer && was.width === width && was.height === height ? was : { outer, width, height })
    }
    measure()
    const watcher = new ResizeObserver(measure)
    watcher.observe(node)
    // The keys that scroll a page scroll this one from the start.
    node.dataset.fresh = ''
    node.addEventListener('blur', () => { delete node.dataset.fresh }, { once: true })
    node.focus({ preventScroll: true })
    return () => watcher.disconnect()
  }, [stage])

  // Whoever stood goes on standing when there is room for more of them, or for fewer, or when zoom panning toggles.
  const had = useRef<{ readonly view: ViewMode; readonly seats: number; readonly panning: boolean }>({ view, seats, panning })
  useLayoutEffect(() => {
    const previous = had.current
    had.current = { view, seats, panning }
    // Only the width is another one, as by the scroll bar that comes with zooming in. Across is a place of the page now.
    if (panning && previous.panning && previous.view === view && previous.seats === seats) return
    const previousVisible = previous.view === 'overlay' ? 2 : previous.seats
    const main = previous.view === 'alone'
      ? at
      : chosen !== null && lying.indexOf(chosen) < previousVisible ? chosen : lying[0] ?? 0
    if (view === 'alone') {
      goTo(main)
    } else {
      const visible = view === 'overlay' ? 2 : seats
      setLying(was => (was.indexOf(main) < visible ? was : swapped(was, was.indexOf(main), 0)))
      stage.current?.scrollTo?.({ left: 0, behavior: 'instant' })
    }
  }, [view, seats, width, panning])

  // Another frame, or the same one at another size, begins where the person was on the page.
  const top = useRef(0)
  const drawn = useRef(tall * scale)
  useLayoutEffect(() => {
    const node = stage.current
    const was = drawn.current
    drawn.current = tall * scale
    if (node === null || was <= 0 || was === drawn.current || top.current === 0) return
    const head = node.querySelector<HTMLElement>('.db-lying')?.offsetTop
    if (head === undefined || top.current <= head) return
    node.scrollTop = head + (top.current - head) * (drawn.current / was)
  }, [tall, scale])

  const bring = (draft: number) => {
    if (view === 'alone') goTo(draft)
    else if (!stands(draft)) setLying(was => swapped(was, was.indexOf(draft), giving))
  }
  const look = (draft: number) => {
    setHeld(stands(draft) ? null : { kind: 'draft', draft, place: view === 'alone' ? at : giving })
  }
  const trade = (seam = Math.max(0, giving - 1)) => {
    if (view === 'alone') look(before)
    else if (view === 'overlay') setHeld({ kind: 'seam', place: 0 })
    else setHeld({ kind: 'seam', place: seam })
  }
  const letGo = () => setHeld(null)
  const step = (by: 1 | -1) => {
    if (view === 'alone') { goTo(Math.max(0, Math.min(count - 1, at + by))); return }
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
  const stepZoomIn = () => setZoom(current => zoomIn(current, fitScale))
  const stepZoomOut = () => setZoom(current => zoomOut(current, fitScale))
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
    stage, width, height, seats, roomy: room > 1, canOverlay, view, pane, slot, middle, hasSide, scale, zoom, panning,
    overlayPair, wipe, opacity, pinsHidden, helpOpen, lying: now,
    standing: overlayPair !== null ? overlayPair : seats === 1 ? [now[at]!] : now.slice(0, seats),
    held: held !== null,
    alone: isAlone => setViewChoice(isAlone ? 'alone' : 'beside'),
    setView: setViewChoice,
    cycleView,
    setZoom,
    zoomIn: stepZoomIn,
    zoomOut: stepZoomOut,
    zoomBy: by => setZoom(current => zoomBy(current, by, fitScale)),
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
      if (view !== 'alone' || panning || width === 0) return
      const next = Math.max(0, Math.min(count - 1, Math.round(node.scrollLeft / width)))
      if (next !== at) setFront({ at: next, before: at })
    },
  }
}
