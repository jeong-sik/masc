/** Map the point at the sharp corner of a held pin to the pixels of the original drawing. */
import { useEffect, useRef, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted } from '../../lib/keyboard'
import type { Shot } from './design-answers'
import { openPull, sightOf, type Edges, type Pull } from './design-edge'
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

/** The pointer can travel until a part of the pin would leave the stage. */
function travel({ currentTarget, clientX, clientY }: PointerEvent<HTMLButtonElement>): Edges | null {
  const sight = sightOf(currentTarget)
  if (sight === null) return null
  const { area } = sight
  const handle = currentTarget.getBoundingClientRect()
  return { ...sight, calm: new DOMRect(area.left + clientX - handle.left, area.top + clientY - handle.top,
    Math.max(0, area.width - handle.width), Math.max(0, area.height - handle.height)) }
}

const between = (point: number, start: number, end: number) => Math.max(start, Math.min(point, end))

/** The pin reaches this far to the right of its place. Where the page ends sooner, it leans to the left. */
const PIN_ROOM = 26

interface Grip {
  readonly id: number
  readonly left: number
  readonly top: number
  readonly area: DOMRect | undefined
  readonly pull: Pull | null
  clientX: number
  clientY: number
  shown: Point
}

export type Reveal = (target: HTMLElement | null) => (() => void) | undefined

/** Opening the editor resizes the stage. Keep keyboard focus immediate, and
 *  let the browser finish that layout before bringing the target into view.
 *  `stood` is where the stage was left. From there only the person scrolls. */
export function revealAfterLayout(target: HTMLElement | null, stood: { current: Point | undefined } = { current: undefined }) {
  if (!target) return
  const focused = target.ownerDocument.activeElement
  const stage = target.closest('.db-stage')
  const here = (): Point => ({ x: stage?.scrollLeft ?? 0, y: stage?.scrollTop ?? 0 })
  // The last edge-scroll event may arrive after the drop. Only the
  // difference from where the stage was at release is a new scroll.
  const from = stood.current ??= here()
  const observer = new ResizeObserver(() => {
    stop()
    const now = here()
    if (target.isConnected && target.ownerDocument.activeElement === focused && now.x === from.x && now.y === from.y) {
      target.scrollIntoView({ block: 'nearest', inline: 'nearest' })
      stood.current = here()
    }
  })
  // A new drag or scroll takes precedence even if the pin still has focus.
  function stop() {
    observer.disconnect()
    stage?.removeEventListener('pointerdown', stop, true)
  }
  stage?.addEventListener('pointerdown', stop, true)
  observer.observe(target)
  return stop
}

/** The pin in the person's hand. It can be drawn to another place, or moved with the arrow keys. */
export function PinInHand({ shot, scale, at, onMove, measured, reveal }: {
  shot: Shot; scale: number; at: Point; onMove: (to: Point) => void; measured: boolean
  reveal: Reveal
}) {
  const pin = useRef<HTMLButtonElement>(null)
  /** How far from the place the finger took it. */
  const grip = useRef<Grip | null>(null)
  useEffect(() => () => grip.current?.pull?.end(), [])
  useEffect(() => {
    pin.current?.focus({ preventScroll: true })
  }, [at.x, at.y])
  useEffect(() => reveal(pin.current), [at.x, at.y, measured, reveal])
  // Only the drop changes the inspected point. At a zoomed edge the
  // stage may have scrolled since the last move, so read the current box.
  const target = (held: Grip, { clientX, clientY }: Pick<Grip, 'clientX' | 'clientY'> = held) => {
    const box = pin.current?.parentElement?.getBoundingClientRect()
    if (!box) return null
    // Pointer capture can continue far outside the stage. Keep the corner
    // on the visible sheet while the pointer controls scrolling speed.
    const { area } = held
    const x = clientX - held.left, y = clientY - held.top
    return placeOn(shot, box, area ? between(x, area.left, area.right - 1) : x,
      area ? between(y, area.top, area.bottom - 1) : y)
  }
  const leans = (x: number) => (shot.width - x) * scale < PIN_ROOM
  const preview = (held: Grip) => {
    const to = target(held)
    if (!to || !pin.current || (to.x === held.shown.x && to.y === held.shown.y)) return
    held.shown = to
    pin.current.style.transform = `translate(${(to.x - at.x) * scale}px, ${(to.y - at.y) * scale}px)`
    pin.current.toggleAttribute('data-turned', leans(to.x))
  }
  const release = (event: PointerEvent<HTMLButtonElement>) => {
    if (grip.current?.id !== event.pointerId) return
    grip.current.pull?.end()
    event.currentTarget.style.transform = ''
    event.currentTarget.toggleAttribute('data-turned', leans(at.x))
    grip.current = null
  }
  return html`
    <button
      ref=${pin} type="button" className="db-pin" data-in-hand="true" data-turned=${leans(at.x) || undefined}
      aria-label="핀. 화살표 키로 옮기고 엔터로 말을 고릅니다"
      style=${{ left: at.x * scale, top: at.y * scale }}
      onPointerDown=${(event: PointerEvent<HTMLButtonElement>) => {
        if (event.button !== 0 || grip.current) return
        const box = event.currentTarget.parentElement?.getBoundingClientRect()
        if (!box?.width || !box.height) return
        event.currentTarget.setPointerCapture(event.pointerId)
        const edges = travel(event)
        const held: Grip = {
          id: event.pointerId, area: edges?.area,
          clientX: event.clientX, clientY: event.clientY, shown: at,
          left: event.clientX - box.left - at.x * box.width / shot.width,
          top: event.clientY - box.top - at.y * box.height / shot.height,
          pull: edges && openPull(edges, {
            pointer: () => held,
            isAtEnd: (axis, way) => held.shown[axis] === (way < 0 ? 0 : (axis === 'x' ? shot.width : shot.height) - 1),
            follow: () => preview(held),
          }),
        }
        grip.current = held
      }}
      onPointerMove=${(event: PointerEvent<HTMLButtonElement>) => {
        const held = grip.current
        if (held?.id !== event.pointerId) return
        held.clientX = event.clientX
        held.clientY = event.clientY
        preview(held)
        held.pull?.moved()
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
