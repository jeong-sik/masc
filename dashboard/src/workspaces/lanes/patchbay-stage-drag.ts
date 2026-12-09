/**
 * Carrying by drag on the Lanes stages.
 *
 * A press on 「잇기」, 「옮기기」 or a module in the drawer that moves is a drag.
 * The thing is picked up the way a click picks it up, and where the pointer
 * is let go decides where it is dropped: the place nearest the pointer, within
 * reach, pulls the drop to itself. A drag let go away from every place leaves
 * the thing held, and a place can still be pressed.
 *
 * Which places take the thing is the server's answer, as for a click. This
 * file only measures where the places are on the screen.
 */

import { useEffect, useRef, useState, type PointerEvent as ReactPointerEvent } from 'react'
import type { Carried } from './patchbay-stage-docking'
import type { StagePoint } from './patchbay-stage-model'

/** How far a press has to move before it is a drag and not a click. */
export const STAGE_DRAG_START_PX = 6
/** How near the pointer has to be to a place for the place to pull the drop to itself. */
export const STAGE_SNAP_REACH_PX = 40

/** A place on the screen, by the key the docking gives it. */
export interface PlaceBox {
  readonly key: string
  readonly left: number
  readonly top: number
  readonly right: number
  readonly bottom: number
}

/** How far a point is from a box: nothing when it is inside. */
function distanceToBox(point: StagePoint, box: PlaceBox): number {
  const dx = Math.max(box.left - point.x, 0, point.x - box.right)
  const dy = Math.max(box.top - point.y, 0, point.y - box.bottom)
  return Math.hypot(dx, dy)
}

/** The part of a place that shows inside `clip`, or null when none does. */
export function visiblePart(box: PlaceBox, clip: Omit<PlaceBox, 'key'>): PlaceBox | null {
  const left = Math.max(box.left, clip.left)
  const top = Math.max(box.top, clip.top)
  const right = Math.min(box.right, clip.right)
  const bottom = Math.min(box.bottom, clip.bottom)
  return left < right && top < bottom ? { key: box.key, left, top, right, bottom } : null
}

/** The place that pulls a drop at `point` to itself: the nearest within
 *  `reach`, the first listed when two are as near. Null when none is. */
export function snapPlace(point: StagePoint, boxes: readonly PlaceBox[], reach: number): string | null {
  let nearest: { readonly key: string; readonly distance: number } | null = null
  for (const box of boxes) {
    const distance = distanceToBox(point, box)
    if (distance > reach) continue
    if (nearest === null || distance < nearest.distance) nearest = { key: box.key, distance }
  }
  return nearest?.key ?? null
}

/** A drag that is on. */
export interface StageDragging {
  readonly carried: Carried
  /** Where the pointer is, measured against the stages' content as the cables are. */
  readonly at: StagePoint
  /** The key of the place the drop goes to if the pointer is let go now. */
  readonly snapKey: string | null
}

export interface StageDrag {
  readonly dragging: StageDragging | null
  /** The pointer-down handler of an element a drag of `carried` starts from. */
  readonly press: (carried: Carried) => (event: ReactPointerEvent<HTMLElement>) => void
}

export interface StageDragArgs {
  /** The stages' content. Places are the elements inside it that carry
   *  `data-pb-stage-place`. */
  readonly content: HTMLElement | null
  /** What the content scrolls inside. A place it hides pulls no drop. */
  readonly scroller: HTMLElement | null
  /** Picks the thing up, as a click on the same element does. */
  readonly onStart: (carried: Carried) => void
  /** Whether the place with this key takes what is held now. */
  readonly takes: (placeKey: string) => boolean
  /** Drops what is held at the place with this key. */
  readonly onDrop: (placeKey: string) => void
}

export function useStageDrag(args: StageDragArgs): StageDrag {
  const [dragging, setDragging] = useState<StageDragging | null>(null)
  // The listeners outlive the element the press began on: picking the thing
  // up takes that element off the screen. They read the newest arguments.
  const argsRef = useRef(args)
  argsRef.current = args
  const stopRef = useRef<(() => void) | null>(null)
  useEffect(() => () => stopRef.current?.(), [])

  const snapAt = (clientX: number, clientY: number): string | null => {
    const { content, scroller, takes } = argsRef.current
    if (content === null || scroller === null) return null
    const clip = scroller.getBoundingClientRect()
    const boxes = [...content.querySelectorAll<HTMLElement>('[data-pb-stage-place]')].flatMap((el): PlaceBox[] => {
      const key = el.dataset.pbStagePlace
      if (key === undefined || !takes(key)) return []
      const r = el.getBoundingClientRect()
      const shown = visiblePart({ key, left: r.left, top: r.top, right: r.right, bottom: r.bottom }, clip)
      return shown === null ? [] : [shown]
    })
    return snapPlace({ x: clientX, y: clientY }, boxes, STAGE_SNAP_REACH_PX)
  }
  const onContent = (clientX: number, clientY: number): StagePoint => {
    const origin = argsRef.current.content?.getBoundingClientRect()
    return origin === undefined ? { x: clientX, y: clientY } : { x: clientX - origin.left, y: clientY - origin.top }
  }

  const press = (carried: Carried) => (event: ReactPointerEvent<HTMLElement>) => {
    if (!event.isPrimary || event.button !== 0) return
    stopRef.current?.()
    const pointerId = event.pointerId
    const down = { x: event.clientX, y: event.clientY }
    let moved = false

    const stop = () => {
      window.removeEventListener('pointermove', move)
      window.removeEventListener('pointerup', up)
      window.removeEventListener('pointercancel', cancel)
      stopRef.current = null
      setDragging(null)
    }
    const move = (e: PointerEvent) => {
      if (e.pointerId !== pointerId) return
      // No button is down: the press ended where the page did not hear of it.
      if (e.buttons === 0) {
        stop()
        return
      }
      if (!moved) {
        if (Math.hypot(e.clientX - down.x, e.clientY - down.y) < STAGE_DRAG_START_PX) return
        moved = true
        argsRef.current.onStart(carried)
      }
      setDragging({
        carried,
        at: onContent(e.clientX, e.clientY),
        snapKey: snapAt(e.clientX, e.clientY),
      })
    }
    const up = (e: PointerEvent) => {
      if (e.pointerId !== pointerId) return
      const placeKey = moved ? snapAt(e.clientX, e.clientY) : null
      stop()
      if (placeKey !== null) argsRef.current.onDrop(placeKey)
    }
    const cancel = (e: PointerEvent) => {
      if (e.pointerId === pointerId) stop()
    }
    stopRef.current = stop
    window.addEventListener('pointermove', move)
    window.addEventListener('pointerup', up)
    window.addEventListener('pointercancel', cancel)
  }

  return { dragging, press }
}
