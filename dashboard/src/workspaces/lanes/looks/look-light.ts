/** The pointer's light: it falls on what the pointer rests on, and not on what it passes on its way. */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import type { Thing } from '../../../flow-views/look'

const REST_MS = 90
/** Long enough for a hand to cross from one thing to the next: the room does not turn dark and bright on the way. */
const LEAVE_MS = 400
/** A pointer that nobody has moved for so long was left lying there. */
const LEFT_MS = 12_000
/** A pointer that goes no further than this within `REST_MS` rests. */
const REST_WITHIN_PX = 16

export const sameThing = (a: Thing | null, b: Thing | null) => a?.kind === b?.kind && a?.id === b?.id

export interface PointerLight {
  readonly on: ReadonlySignal<Thing | null>
  /** What lies under the pointer now. */
  readonly point: (thing: Thing | null) => void
  readonly move: (x: number, y: number) => void
  /** From a press until its release nothing waits. */
  readonly press: () => void
  readonly release: () => void
  readonly end: () => void
}

export function createPointerLight(): PointerLight {
  const on = signal<Thing | null>(null)
  let under: Thing | null = null
  let pressed = false
  let at = { x: 0, y: 0 }
  let restsFrom = at
  let timer: ReturnType<typeof setTimeout> | undefined
  let left: ReturnType<typeof setTimeout> | undefined

  const light = () => {
    clearTimeout(timer)
    timer = undefined
    if (!sameThing(on.peek(), under)) on.value = under
  }
  const lightAfter = (ms: number) => {
    clearTimeout(timer)
    restsFrom = at
    timer = setTimeout(light, ms)
  }
  const goOutLater = () => {
    clearTimeout(left)
    left = setTimeout(() => { if (!pressed) on.value = null }, LEFT_MS)
  }
  return {
    on,
    point: (thing) => {
      if (sameThing(under, thing)) return
      under = thing
      goOutLater()
      if (thing === null) lightAfter(LEAVE_MS)
      else if (pressed || on.peek() !== null) light()
      else lightAfter(REST_MS)
    },
    move: (x, y) => {
      at = { x, y }
      goOutLater()
      if (timer === undefined && under !== null && on.peek() === null) lightAfter(REST_MS)
      const waits = timer !== undefined && under !== null
      if (waits && Math.hypot(x - restsFrom.x, y - restsFrom.y) > REST_WITHIN_PX) lightAfter(REST_MS)
    },
    press: () => { pressed = true; if (under !== null) light() },
    release: () => { pressed = false },
    end: () => { clearTimeout(timer); clearTimeout(left) },
  }
}
