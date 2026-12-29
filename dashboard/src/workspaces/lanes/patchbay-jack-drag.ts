/**
 * Dragging a cable out of a 내보냄 jack.
 *
 * A press that is released without leaving the jack is left alone, so the
 * click that arms the jack still works however much the hand shook on it.
 * Once the pointer has left the jack the press is a drag: the rack is told
 * where it started, where the pointer is, and which 받음 jack it was released
 * over.
 *
 * The drag lasts only while the rack holds its cable. When the rack puts the
 * cable down some other way (Escape, a click elsewhere), the rest of the
 * gesture is ignored.
 *
 * The listeners sit on the window for as long as the button is down, so a
 * release outside the rack still ends the drag.
 */

import { useEffect, useRef, type PointerEvent as ReactPointerEvent } from 'react'

/** The least the pointer travels before a press can be a drag. A press on the
 *  rim of a jack does not turn into a drag on a one-pixel slip. */
export const JACK_DRAG_START_DISTANCE_PX = 4

const IN_JACK_SELECTOR = '[data-pb-jack][data-pb-dir="in"]'

export interface JackDragCallbacks {
  /** The pointer left the jack. False when no cable may start there; the
   *  press is then dropped. The rack holds the cable from here on. */
  readonly onStart: (fromJack: string, clientX: number, clientY: number) => boolean
  readonly onMove: (clientX: number, clientY: number) => void
  /** Released. `toJack` is the 받음 jack under the pointer, or null. */
  readonly onDrop: (fromJack: string, toJack: string | null) => void
  /** The browser took the pointer away (a scroll gesture, a lost touch). */
  readonly onCancel: (fromJack: string) => void
}

export interface JackDrag {
  /** Call from the 내보냄 jack's `onPointerDown`. */
  readonly press: (jack: string, event: ReactPointerEvent<HTMLElement>) => void
  /** True for the click the browser sends right after a drag is released.
   *  That click belongs to the drag and must not reach the rack. */
  readonly isClickAfterDrag: () => boolean
}

interface Press {
  readonly jack: string
  readonly pointerId: number
  readonly startX: number
  readonly startY: number
  dragging: boolean
  /** The rack put the cable down before the button came up. */
  abandoned: boolean
}

function inJackUnder(target: EventTarget | null): string | null {
  if (!(target instanceof Element)) return null
  return target.closest(IN_JACK_SELECTOR)?.getAttribute('data-pb-jack') ?? null
}

/** `heldJack` is the 내보냄 jack whose cable the rack holds, or null. */
export function useJackDrag(heldJack: string | null, callbacks: JackDragCallbacks): JackDrag {
  // The window listeners outlive the render that added them. They read the
  // callbacks of the latest render, which see the draft the drag itself made.
  const latest = useRef(callbacks)
  latest.current = callbacks
  const stopListening = useRef<(() => void) | null>(null)
  const pressed = useRef<Press | null>(null)
  const clickAfterDrag = useRef(false)
  const clickAfterDragTimer = useRef<number | null>(null)

  const clearClickAfterDragTimer = () => {
    if (clickAfterDragTimer.current !== null) {
      window.clearTimeout(clickAfterDragTimer.current)
      clickAfterDragTimer.current = null
    }
  }

  useEffect(() => () => {
    stopListening.current?.()
    clearClickAfterDragTimer()
  }, [])

  useEffect(() => {
    const current = pressed.current
    if (current !== null && current.dragging && heldJack !== current.jack) current.abandoned = true
  }, [heldJack])

  const press = (jack: string, event: ReactPointerEvent<HTMLElement>) => {
    if (!event.isPrimary || event.button !== 0 || event.shiftKey) return
    stopListening.current?.()
    clearClickAfterDragTimer()
    clickAfterDrag.current = false
    // A touch pointer is captured by the element it went down on. Let it go,
    // so the jack under the finger is the one that hears the release.
    const jackEl = event.currentTarget
    if (jackEl.hasPointerCapture(event.pointerId)) jackEl.releasePointerCapture(event.pointerId)

    const current: Press = {
      jack,
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      dragging: false,
      abandoned: false,
    }
    pressed.current = current
    const stop = () => {
      window.removeEventListener('pointermove', onMove)
      window.removeEventListener('pointerup', onUp)
      window.removeEventListener('pointercancel', onCancel)
      stopListening.current = null
      if (pressed.current === current) pressed.current = null
    }
    const onMove = (e: PointerEvent) => {
      if (e.pointerId !== current.pointerId) return
      if (current.dragging) {
        if (!current.abandoned) latest.current.onMove(e.clientX, e.clientY)
        return
      }
      if (e.target instanceof Node && jackEl.contains(e.target)) return
      const travelled = Math.hypot(e.clientX - current.startX, e.clientY - current.startY)
      if (travelled < JACK_DRAG_START_DISTANCE_PX) return
      if (latest.current.onStart(current.jack, e.clientX, e.clientY)) {
        current.dragging = true
      } else {
        stop()
      }
    }
    const onUp = (e: PointerEvent) => {
      if (e.pointerId !== current.pointerId) return
      stop()
      if (!current.dragging) return
      clickAfterDrag.current = true
      clearClickAfterDragTimer()
      // The click that follows a release is dispatched in the same task.
      clickAfterDragTimer.current = window.setTimeout(() => {
        clickAfterDragTimer.current = null
        clickAfterDrag.current = false
      }, 0)
      if (!current.abandoned) latest.current.onDrop(current.jack, inJackUnder(e.target))
    }
    const onCancel = (e: PointerEvent) => {
      if (e.pointerId !== current.pointerId) return
      stop()
      if (current.dragging && !current.abandoned) latest.current.onCancel(current.jack)
    }
    window.addEventListener('pointermove', onMove)
    window.addEventListener('pointerup', onUp)
    window.addEventListener('pointercancel', onCancel)
    stopListening.current = stop
  }

  return { press, isClickAfterDrag: () => clickAfterDrag.current }
}
