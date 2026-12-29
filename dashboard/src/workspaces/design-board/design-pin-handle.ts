/** Map the point at the tip of a held pin to the pixels of the original drawing. */
import { useEffect, useRef, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted } from '../../lib/keyboard'
import type { Shot } from './design-answers'
import type { Point } from './design-elements'

const within = (at: number, size: number) => Math.round(Math.max(0, Math.min(size - 1, at)))

/** A point of the window in the pixels of the page that is drawn in this box, also beside the page. A page that has no size
 *  on the screen yet has no places. */
export function pointOn({ width, height }: Shot, box: DOMRect, left: number, top: number): Point | null {
  if (box.width === 0 || box.height === 0) return null
  return { x: ((left - box.left) / box.width) * width, y: ((top - box.top) / box.height) * height }
}

/** The same as a place on the page, where a pin can go in. */
export function placeOn(shot: Shot, box: DOMRect, left: number, top: number) {
  const point = pointOn(shot, box, left, top)
  const { frame, picture, width, height } = shot
  return point && { frame, picture, x: within(point.x, width), y: within(point.y, height) }
}

const MOVES: Readonly<Record<string, readonly [number, number]>> = {
  ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1],
}

/** Where the pointer can travel before any part of the pin leaves the stage. */
function travel({ currentTarget, clientX, clientY }: PointerEvent<HTMLButtonElement>) {
  const stage = currentTarget.closest<HTMLElement>('.db-stage')
  if (!stage) return null
  const bounds = stage.getBoundingClientRect()
  const handle = currentTarget.getBoundingClientRect()
  const area = new DOMRect(bounds.left + stage.clientLeft, bounds.top + stage.clientTop,
    stage.clientWidth, stage.clientHeight)
  if (!area.width || !area.height) return null
  const view = new DOMRect(area.left + clientX - handle.left, area.top + clientY - handle.top,
    Math.max(0, area.width - handle.width), Math.max(0, area.height - handle.height))
  return { stage, area, view }
}

const between = (point: number, start: number, end: number) => Math.max(start, Math.min(point, end))
function pastEdge(at: number, start: number, end: number, pixel: number, extent: number) {
  const outside = at - between(at, start, end)
  if ((outside < 0 && pixel === 0) || (outside > 0 && pixel === extent - 1)) return 0
  return outside
}

interface Grip {
  readonly id: number
  readonly left: number
  readonly top: number
  readonly travel: ReturnType<typeof travel>
  clientX: number
  clientY: number
  shown: Point
  frame: number | null
}

/** The pin in the person's hand. It can be drawn to another place, or moved with the arrow keys. */
export function PinInHand({ shot, scale, at, onMove, measured }: {
  shot: Shot; scale: number; at: Point; onMove: (to: Point) => void; measured: boolean
}) {
  const pin = useRef<HTMLButtonElement>(null)
  /** How far from the place the finger took it. */
  const grip = useRef<Grip | null>(null)
  useEffect(() => () => {
    if (grip.current?.frame != null) cancelAnimationFrame(grip.current.frame)
  }, [])
  useEffect(() => {
    pin.current?.focus({ preventScroll: true })
  }, [at.x, at.y])
  useEffect(() => {
    // The beam has grown for the words, and may cover the place.
    pin.current?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [at.x, at.y, measured])
  // Only the drop changes the inspected point. At a zoomed edge the
  // stage may have scrolled since the last move, so read the current box.
  const target = (held: Grip, { clientX, clientY }: Pick<Grip, 'clientX' | 'clientY'> = held) => {
    const box = pin.current?.parentElement?.getBoundingClientRect()
    if (!box) return null
    // Pointer capture can continue far outside the stage. Keep the tip
    // on the visible sheet while the pointer controls scrolling speed.
    const area = held.travel?.area
    const x = clientX - held.left, y = clientY - held.top
    return placeOn(shot, box, area ? between(x, area.left, area.right - 1) : x,
      area ? between(y, area.top, area.bottom - 1) : y)
  }
  const preview = (held: Grip) => {
    const to = target(held)
    if (!to || !pin.current || (to.x === held.shown.x && to.y === held.shown.y)) return
    held.shown = to
    pin.current.style.transform = `translate(${(to.x - at.x) * scale}px, ${(to.y - at.y) * scale}px)`
  }
  const follow = (held: Grip) => {
    if (!held.travel || held.frame !== null) return
    const { stage, view, area } = held.travel
    const { clientX, clientY } = held
    if (clientX >= view.left && clientX <= view.right && clientY >= view.top && clientY <= view.bottom) return
    let last: number | undefined, x = 0, y = 0
    const step = (now: number) => {
      held.frame = null
      if (grip.current !== held || !pin.current) return
      // Leave horizontal swiping between drafts to the person. A zoomed
      // stage can pan both ways, without scrolling the surrounding page.
      let vx = stage.hasAttribute('data-zoomed')
        ? pastEdge(held.clientX, view.left, view.right, held.shown.x, shot.width) : 0
      let vy = pastEdge(held.clientY, view.top, view.bottom, held.shown.y, shot.height)
      // Sizes are whole CSS pixels but scroll offsets can be fractional.
      // A blocked axis must not stop slow movement along the other one.
      const beforeX = stage.scrollLeft, beforeY = stage.scrollTop
      if (vx < 0 ? beforeX < 1 : vx > 0 && stage.scrollWidth - area.width - beforeX < 1) vx = 0
      if (vy < 0 ? beforeY < 1 : vy > 0 && stage.scrollHeight - area.height - beforeY < 1) vy = 0
      if (!vx && !vy) return
      // Reach 720 CSS px/s about half a pin's width past the edge,
      // even when scrolling diagonally.
      const rate = 720 / Math.max(24, Math.hypot(vx, vy))
      // Carry fractions on high refresh displays. Don't make up lost time
      // in a single jump after a long frame or a suspended tab.
      const seconds = Math.min(50, now - (last ?? now)) / 1000
      last = now
      x = vx ? x + vx * rate * seconds : 0
      y = vy ? y + vy * rate * seconds : 0
      const left = Math.trunc(x), top = Math.trunc(y)
      if (left || top) {
        x -= left
        y -= top
        stage.scrollBy({ left, top, behavior: 'instant' })
        if (stage.scrollLeft === beforeX && stage.scrollTop === beforeY) return
        preview(held)
      }
      held.frame = requestAnimationFrame(step)
    }
    held.frame = requestAnimationFrame(step)
  }
  const release = (event: PointerEvent<HTMLButtonElement>) => {
    if (grip.current?.id !== event.pointerId) return
    if (grip.current.frame !== null) cancelAnimationFrame(grip.current.frame)
    event.currentTarget.style.transform = ''
    grip.current = null
  }
  return html`
    <button
      ref=${pin} type="button" className="db-pin" data-in-hand="true" aria-label="핀. 화살표 키로 옮기고 엔터로 말을 고릅니다"
      style=${{ left: at.x * scale, top: at.y * scale }}
      onPointerDown=${(event: PointerEvent<HTMLButtonElement>) => {
        if (event.button !== 0 || grip.current) return
        const box = event.currentTarget.parentElement?.getBoundingClientRect()
        if (!box?.width || !box.height) return
        grip.current = {
          id: event.pointerId, travel: travel(event), frame: null,
          clientX: event.clientX, clientY: event.clientY, shown: at,
          left: event.clientX - box.left - at.x * box.width / shot.width,
          top: event.clientY - box.top - at.y * box.height / shot.height,
        }
        event.currentTarget.setPointerCapture(event.pointerId)
      }}
      onPointerMove=${(event: PointerEvent<HTMLButtonElement>) => {
        const held = grip.current
        if (held?.id !== event.pointerId) return
        held.clientX = event.clientX
        held.clientY = event.clientY
        preview(held)
        follow(held)
      }}
      onPointerUp=${(event: PointerEvent<HTMLButtonElement>) => {
        if (grip.current?.id !== event.pointerId) return
        const to = target(grip.current, event)
        release(event)
        if (to && (to.x !== at.x || to.y !== at.y)) onMove(to)
      }}
      onPointerCancel=${release}
      onLostPointerCapture=${release}
      onKeyDown=${(event: KeyboardEvent<HTMLButtonElement>) => {
        if (!isAtMostShifted(event)) return
        const move = MOVES[event.key]
        if (move === undefined && event.key !== 'Enter') return
        event.preventDefault()
        if (move === undefined) { document.querySelector<HTMLElement>('.db-ready > button')?.focus(); return }
        const by = event.shiftKey ? 40 : 8
        onMove({ x: within(at.x + move[0] * by, shot.width), y: within(at.y + move[1] * by, shot.height) })
      }}
    ><i aria-hidden="true" /></button>`
}
