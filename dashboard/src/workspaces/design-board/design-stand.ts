/** Which drafts stand before the person, and what brings another one there. */

import { useEffect, useLayoutEffect, useRef, useState, type RefObject } from 'react'
import { isEditableTarget, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { hasOpenModalDialog } from '../../lib/list-keyboard-shortcuts'
import { asDrawn, lyingWhile, paneFor, scaleFor, seatsFor, swapped, type Held, type Lying } from './design-lie'

export interface Stand {
  readonly stage: RefObject<HTMLDivElement | null>
  /** The size of the stage. */
  readonly width: number
  readonly height: number
  /** How many drafts stand beside each other. With one, the others follow it to the right and to the left. */
  readonly seats: number
  /** Whether more than one could stand here. */
  readonly roomy: boolean
  readonly pane: number
  readonly scale: number
  /** The draft in each place, as the screen shows it now. */
  readonly lying: Lying
  /** The drafts that stand, from the left. */
  readonly standing: Lying
  readonly held: boolean
  /** One draft at a time, or as many as there is room for. */
  alone(alone: boolean): void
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
export function useStand({ count, page, tall, chosen }: {
  readonly count: number
  /** The width of the pages, and the height of the longest, in CSS pixels. */
  readonly page: number
  readonly tall: number
  /** The draft that is marked as the one. It keeps its place when another comes. */
  readonly chosen: number | null
}): Stand {
  const stage = useRef<HTMLDivElement>(null)
  const [{ outer, width, height }, setSize] = useState({ outer: 0, width: 0, height: 0 })
  const [single, setSingle] = useState(false)
  const [lying, setLying] = useState<Lying>(() => asDrawn(count))
  // A question that opens again has the marked draft in front: that is the one that would be handed in.
  const [{ at, before }, setFront] = useState(() => {
    const first = chosen ?? 0
    return { at: first, before: first === 0 ? Math.min(1, count - 1) : 0 }
  })
  const [held, setHeld] = useState<Held | null>(null)

  // By the width with the scroll bar, which only comes with the second draft.
  const room = outer === 0 ? 1 : seatsFor(outer, page, count)
  const seats = single ? 1 : room
  const pane = paneFor(width, page, seats)
  const scale = scaleFor(pane, page)
  const row = seats === 1 ? asDrawn(count) : lying
  const now = lyingWhile(row, held)
  const stands = (draft: number) => (seats === 1 ? draft === at : lying.indexOf(draft) < seats)
  /** The place that another draft takes: the last one whose draft is not the chosen one. */
  const giving = seats > 1 && lying[seats - 1] === chosen ? seats - 2 : seats - 1

  const scrollTo = (draft: number) => { stage.current?.scrollTo({ left: draft * width, behavior: 'instant' }) }
  const goTo = (draft: number) => {
    if (draft !== at) setFront({ at: draft, before: at })
    scrollTo(draft)
  }

  useLayoutEffect(() => {
    const node = stage.current
    if (node === null) return
    const measure = () => setSize({ outer: node.offsetWidth, width: node.clientWidth, height: node.clientHeight })
    measure()
    const watcher = new ResizeObserver(measure)
    watcher.observe(node)
    // The keys that scroll a page scroll this one from the start.
    node.dataset.fresh = ''
    node.addEventListener('blur', () => { delete node.dataset.fresh }, { once: true })
    node.focus({ preventScroll: true })
    return () => watcher.disconnect()
  }, [])

  // Whoever stood goes on standing when there is room for more of them, or for fewer.
  const had = useRef(seats)
  useLayoutEffect(() => {
    const before = had.current
    had.current = seats
    const main = before === 1 ? at : chosen !== null && lying.indexOf(chosen) < before ? chosen : lying[0]!
    if (seats === 1) goTo(main)
    else setLying(was => (was.indexOf(main) < seats ? was : swapped(was, was.indexOf(main), 0)))
  }, [seats, width])

  // Another frame, or the same one at another size, begins where the person was on the page.
  const top = useRef(0)
  const drawn = useRef(tall * scale)
  useLayoutEffect(() => {
    const node = stage.current
    const was = drawn.current
    drawn.current = tall * scale
    const head = node?.querySelector<HTMLElement>('.db-lying')?.offsetTop
    if (node === null || head === undefined || was === drawn.current || top.current <= head) return
    node.scrollTop = head + (top.current - head) * (drawn.current / was)
  }, [tall, scale])

  const bring = (draft: number) => {
    if (seats === 1) goTo(draft)
    else if (!stands(draft)) setLying(was => swapped(was, was.indexOf(draft), giving))
  }
  const look = (draft: number) => {
    setHeld(stands(draft) ? null : { kind: 'draft', draft, place: seats === 1 ? at : giving })
  }
  const trade = (seam = Math.max(0, giving - 1)) => {
    if (seats === 1) look(before)
    else setHeld({ kind: 'seam', place: seam })
  }
  const letGo = () => setHeld(null)
  const step = (by: 1 | -1) => {
    if (seats === 1) { goTo(Math.max(0, Math.min(count - 1, at + by))); return }
    for (let next = 1; next < count; next++) {
      const draft = (((lying[giving]! + by * next) % count) + count) % count
      if (!stands(draft)) { bring(draft); return }
    }
  }

  const keys = useRef({ step, bring, trade, letGo })
  keys.current = { step, bring, trade, letGo }
  useEffect(() => {
    const down = (event: KeyboardEvent) => {
      const { target } = event
      const here = target === document.body || (target instanceof Element && stage.current?.closest('.db-room')?.contains(target))
      if (!here || !isUnmodifiedKeyDown(event) || isEditableTarget(target) || hasOpenModalDialog()) return
      // They move the pin in the person's hand.
      if (event.key.startsWith('Arrow') && target instanceof Element && target.closest('[data-in-hand]') !== null) return
      const digit = /^[1-9]$/.test(event.key) ? Number(event.key) : 0
      // On a button the space bar presses it.
      const pressing = target instanceof Element && target.closest('button, a') !== null
      if (event.key === 'ArrowRight') keys.current.step(1)
      else if (event.key === 'ArrowLeft') keys.current.step(-1)
      else if (digit > count) { /* There is no such draft. */ }
      else if (digit > 0) keys.current.bring(digit - 1)
      else if (event.code === 'Space' && !pressing) { if (!event.repeat) keys.current.trade() }
      else return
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
    stage, width, height, seats, roomy: room > 1, pane, scale, lying: now,
    standing: seats === 1 ? [now[at]!] : now.slice(0, seats),
    held: held !== null,
    alone: setSingle, bring, look, trade, letGo,
    onScroll() {
      const node = stage.current
      if (node === null) return
      top.current = node.scrollTop
      if (seats !== 1 || width === 0) return
      const next = Math.max(0, Math.min(count - 1, Math.round(node.scrollLeft / width)))
      if (next !== at) setFront({ at: next, before: at })
    },
  }
}
