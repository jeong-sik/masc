/**
 * The hand on a look: it points, presses, and leads a line to a Keeper.
 *
 * The look says what lies where. This makes the calls of `LookHand` out of what the pointer does, and keeps the line
 * in the hand for the look to draw.
 */

import type { LineStart, LookHand, Thing } from '../look'

const DRAG_AFTER_PX = 4

/** What a hand takes hold of: a flow or a sender, to lead a new line out of it, or a line's end, to lead it elsewhere. */
export type Grip = LineStart | { readonly kind: 'end'; readonly flow: string; readonly end: string }

/** A line in the hand. */
export interface Pull {
  readonly grip: Grip
  /** The Keepers it can lead to. */
  readonly takes: ReadonlySet<string>
  readonly over: string | null
  /** Why it cannot lead to the Keeper under the hand. */
  readonly refusal: string | null
  readonly x: number
  readonly y: number
}

export interface HandState {
  /** Where the hand is on the layer. Null when it is not on it. */
  readonly at: { readonly x: number; readonly y: number } | null
  readonly pull: Pull | null
}

interface Toggle {
  readonly id: string
  readonly on: boolean
}

/** What lies at a point of the layer, in the layer's own pixels. */
export interface Ground {
  readonly thingAt: (x: number, y: number) => Thing | null
  readonly gripAt: (x: number, y: number) => Grip | null
  /** The Keeper that a line let go here would lead to. */
  readonly keeperAt: (x: number, y: number) => string | null
  /** A switch identifies both the flow and the change the reader saw. */
  readonly switchAt?: (x: number, y: number) => Toggle | null
  /** Every Keeper a line could lead to. */
  readonly keepers: readonly string[]
}

export interface HandOn {
  readonly state: () => HandState
  /** Tells the hand that things stand differently now. */
  readonly ground: (next: Ground) => void
}

/** The flow a line in the hand belongs to. Null while it comes from a sender. */
export function flowOf(grip: Grip): string | null {
  return grip.kind === 'flow' ? grip.id : grip.kind === 'end' ? grip.flow : null
}

const startOf = (grip: Grip): LineStart => grip.kind === 'end' ? { kind: 'flow', id: grip.flow } : grip
const same = (a: Thing | null, b: Thing | null) => a === b || (a !== null && b !== null && a.kind === b.kind && a.id === b.id)

/**
 * `layer` lies over the whole look and hears everything. It has the class `can` over something to press, `holds` over
 * something to take hold of, and `pulling` while a line is in the hand, so that the look can choose its cursors.
 */
export function handOn(layer: HTMLElement, hand: LookHand, wake: () => void, signal: AbortSignal): HandOn {
  let ground: Ground | null = null
  let at: HandState['at'] = null
  let pointed: Thing | null = null
  let press: { readonly id: number; readonly x: number; readonly y: number; readonly thing: Thing | null; readonly grip: Grip | null; readonly toggle: Toggle | null } | null = null
  let pull: Pull | null = null

  const point = (thing: Thing | null) => {
    if (same(thing, pointed)) return
    pointed = thing
    hand.point(thing)
  }
  const placeOf = (event: PointerEvent) => {
    const box = layer.getBoundingClientRect()
    return { x: event.clientX - box.x, y: event.clientY - box.y }
  }
  const pullTo = (over: Ground, grip: Grip, x: number, y: number, before: Pull | null): Pull => {
    const keeper = over.keeperAt(x, y), known = before !== null && before.over === keeper
    return {
      grip, x, y, over: keeper,
      takes: before?.takes ?? new Set(over.keepers.filter((name) => hand.refusal(startOf(grip), name) === null)),
      refusal: known ? before.refusal : keeper === null ? null : hand.refusal(startOf(grip), keeper),
    }
  }
  const drop = () => {
    if (press !== null && layer.hasPointerCapture(press.id)) layer.releasePointerCapture(press.id)
    press = null
    pull = null
    layer.classList.remove('pulling')
    wake()
  }

  const move = (event: PointerEvent) => {
    if (ground === null) return
    const now = placeOf(event)
    at = now
    // The button was let go outside the layer.
    if (press !== null && press.id === event.pointerId && event.buttons === 0) drop()
    if (press === null || press.id !== event.pointerId) {
      const thing = ground.thingAt(now.x, now.y)
      layer.classList.toggle('can', thing !== null)
      layer.classList.toggle('holds', ground.gripAt(now.x, now.y) !== null)
      point(thing)
    } else if (pull !== null) {
      pull = pullTo(ground, pull.grip, now.x, now.y, pull)
    } else if (press.grip !== null && Math.hypot(now.x - press.x, now.y - press.y) >= DRAG_AFTER_PX) {
      layer.setPointerCapture(event.pointerId)
      // Escape is heard only where the focus is.
      layer.focus({ preventScroll: true })
      layer.classList.add('pulling')
      const flow = flowOf(press.grip)
      if (flow !== null) point({ kind: 'flow', id: flow })
      pull = pullTo(ground, press.grip, now.x, now.y, null)
    }
    wake()
  }

  layer.addEventListener('pointermove', move, { signal })
  layer.addEventListener('pointerleave', () => {
    if (pull !== null) return
    at = null
    point(null)
    wake()
  }, { signal })
  layer.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || ground === null || press !== null) return
    const { x, y } = placeOf(event)
    const toggle = ground.switchAt?.(x, y) ?? null
    press = { id: event.pointerId, x, y, thing: ground.thingAt(x, y), grip: toggle ? null : ground.gripAt(x, y), toggle }
    if (press.grip !== null) event.preventDefault()
  }, { signal })
  layer.addEventListener('pointerup', (event) => {
    if (press === null || press.id !== event.pointerId) return
    const { thing, toggle } = press, pulled = pull
    const { x, y } = placeOf(event)
    drop()
    if (ground === null) return
    if (pulled === null) {
      const now = ground.switchAt?.(x, y) ?? null
      if (toggle !== null) {
        if (toggle.id === now?.id && toggle.on === now.on) hand.switchFlow(toggle.id, toggle.on)
      } else if (now === null && thing !== null && same(thing, ground.thingAt(x, y))) hand.open(thing)
      return
    }
    // A scroll, a redraw, or pointer motion after the last pointermove may
    // have put a different Keeper under the pointer. Authorize the drop now.
    const { grip } = pulled, over = ground.keeperAt(x, y)
    if (over !== null && hand.refusal(startOf(grip), over) === null) {
      if (grip.kind === 'end') hand.move(grip.flow, grip.end, over)
      else hand.connect(grip, over)
    }
    move(event)
  }, { signal })
  layer.addEventListener('pointercancel', drop, { signal })
  layer.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || pull === null) return
    event.stopPropagation()
    drop()
  }, { signal })

  return {
    state: () => ({ at, pull }),
    ground(next) {
      ground = next
      if (pull !== null) pull = pullTo(next, pull.grip, pull.x, pull.y, null)
    },
  }
}
