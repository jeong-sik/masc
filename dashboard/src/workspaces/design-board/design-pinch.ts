/** Fingers that come apart or together on a trackpad, or ⌘ or Ctrl with a wheel: the drafts grow and shrink around the place
 *  under the pointer. */

import { useEffect, useRef } from 'react'
import { flushSync } from 'react-dom'
import type { Stand } from './design-stand'

/** A browser tells of a pinch as of a wheel with Ctrl held, and a turn of this much means e times as large. */
const TURN = 100
/** A wheel with notches turns further than that at once, and one that counts lines says only how many. */
const NOTCH = 25

interface Point { readonly x: number; readonly y: number }
interface Box { readonly left: number; readonly top: number; readonly width: number; readonly height: number }

/** Where a point of the screen lies on a page, in shares of its width and of its height. */
function placeIn(page: Box, { x, y }: Point): Point {
  return { x: (x - page.left) / page.width, y: (y - page.top) / page.height }
}

/** How much further the stage has to be scrolled for a place of the page to lie under a point of the screen. */
function wayTo(page: Box, place: Point, { x, y }: Point): Point {
  return { x: page.left + place.x * page.width - x, y: page.top + place.y * page.height - y }
}

/** The place of the draft that a point lies in, or lies nearest to. */
function paneAt(stage: Element, { x }: Point): Element | undefined {
  const away = (pane: Element) => {
    const { left, right } = pane.getBoundingClientRect()
    return Math.max(left - x, x - right, 0)
  }
  return [...stage.querySelectorAll('.db-pane')].sort((one, other) => away(one) - away(other))[0]
}

interface Held {
  readonly pane: Element
  readonly sheet: Element
  readonly place: Point
}

export function usePinch({ stage, zoomBy }: Pick<Stand, 'stage' | 'zoomBy'>): void {
  const latest = useRef(zoomBy)
  latest.current = zoomBy
  useEffect(() => {
    const node = stage.current
    if (node === null) return
    let turned = 0
    let point: Point = { x: 0, y: 0 }
    let frame = 0

    // What was under the pointer at the first turn goes back there with each one. For a while that can be out of reach:
    // nothing scrolls beyond the mat, and above the drafts there is none. Found anew at each turn, the place would be lost
    // by then. It is another one as soon as the person points elsewhere, scrolls, or presses anything.
    let held: Held | null = null
    const letGo = () => { held = null }

    const follow = () => {
      if (held === null) return
      if (!held.sheet.isConnected) {
        letGo()
        return
      }
      const { left, width, height } = held.sheet.getBoundingClientRect()
      // A page that is shorter than the others sticks to its end while they go on. It lies where its pane begins.
      const way = wayTo({ left, top: held.pane.getBoundingClientRect().top, width, height }, held.place, point)
      node.scrollTop += way.y
      // For a draft that stands alone, across can be which one it is.
      if (node.dataset.free !== undefined) node.scrollLeft += way.x
    }
    // The stage is scrolled when the browser has laid out the page at its new size, and before anything is drawn. Scrolled
    // right after the change, it lost a step across in Chrome, and the reason was not found.
    const grown = new ResizeObserver(follow)

    const hold = (): Held | null => {
      const pane = paneAt(node, point)
      const sheet = pane?.querySelector('.db-sheet')
      const box = sheet?.getBoundingClientRect()
      if (pane === undefined || !sheet || box === undefined || box.width === 0) return null
      grown.disconnect()
      grown.observe(sheet)
      return { pane, sheet, place: placeIn(box, point) }
    }
    const zoom = () => {
      frame = 0
      const by = Math.exp(-turned / TURN)
      turned = 0
      held ??= hold()
      if (held !== null) flushSync(() => latest.current(by))
    }
    const onWheel = (event: WheelEvent) => {
      if (!event.ctrlKey && !event.metaKey) {
        letGo()
        return
      }
      // Or the browser makes the whole dashboard larger.
      event.preventDefault()
      const { clientX: x, clientY: y } = event
      if (Math.hypot(x - point.x, y - point.y) > 1) letGo()
      point = { x, y }
      const turn = event.deltaMode === WheelEvent.DOM_DELTA_PIXEL ? event.deltaY : Math.sign(event.deltaY) * NOTCH
      turned += Math.max(-NOTCH, Math.min(NOTCH, turn))
      if (frame === 0) frame = requestAnimationFrame(zoom)
    }
    // A key that is held down to turn the wheel can be told again and again.
    const onKey = ({ key }: KeyboardEvent) => { if (key !== 'Control' && key !== 'Meta') letGo() }

    // React hears of a wheel only when the browser no longer asks.
    node.addEventListener('wheel', onWheel, { passive: false })
    window.addEventListener('pointerdown', letGo, true)
    window.addEventListener('keydown', onKey, true)
    return () => {
      node.removeEventListener('wheel', onWheel)
      window.removeEventListener('pointerdown', letGo, true)
      window.removeEventListener('keydown', onKey, true)
      grown.disconnect()
      cancelAnimationFrame(frame)
    }
  }, [stage])
}
