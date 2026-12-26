/**
 * The hand on a look: it points, presses, and leads a line to a Keeper.
 *
 * The look says what lies where. This makes the calls of `LookHand` out of what the pointer does, and keeps the line
 * in the hand for the look to draw.
 */

import type { LineGrip as Grip, LookHand, Thing } from '../look'

const DRAG_AFTER_PX = 4

/** What a hand takes hold of: a flow or a sender, to lead a new line out of it, or a line's end, to lead it elsewhere. */
export type { Grip }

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
  const hover = (over: Ground, x: number, y: number) => {
    const thing = over.thingAt(x, y)
    layer.classList.toggle('can', thing !== null)
    layer.classList.toggle('holds', !!hand.edits && over.gripAt(x, y) !== null)
    point(thing)
  }
  const pullTo = (over: Ground, grip: Grip, x: number, y: number, before: Pull | null): Pull | null => {
    const { edits } = hand
    if (!edits) return null
    const keeper = over.keeperAt(x, y), known = before !== null && before.over === keeper
    return {
      grip, x, y, over: keeper,
      takes: before?.takes ?? new Set(over.keepers.filter((name) => edits.refusal(grip, name) === null)),
      refusal: known ? before.refusal : keeper === null ? null : edits.refusal(grip, keeper),
    }
  }
  const drop = () => {
    const held = press
    press = null
    pull = null
    if (held !== null && layer.hasPointerCapture(held.id)) layer.releasePointerCapture(held.id)
    layer.classList.remove('pulling')
    wake()
  }
  const editingWithdrawn = () => press !== null && (press.grip !== null || press.toggle !== null) && !hand.edits

  const move = (event: PointerEvent) => {
    if (ground === null || (press !== null && press.id !== event.pointerId)) return
    const now = placeOf(event)
    at = now
    // A release outside the layer or a host that withdrew editing ends the gesture.
    if (press !== null && (event.buttons === 0 || editingWithdrawn())) drop()
    if (press === null) {
      hover(ground, now.x, now.y)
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

  const clearPoint = () => {
    at = null
    layer.classList.remove('can', 'holds')
    point(null)
    wake()
  }
  const cancel = (event: PointerEvent) => {
    if (press?.id !== event.pointerId) return
    drop()
    clearPoint()
  }
  layer.addEventListener('pointermove', move, { signal })
  layer.addEventListener('pointerleave', (event) => {
    if (pull !== null || (press !== null && press.id !== event.pointerId)) return
    if (press !== null) drop()
    clearPoint()
  }, { signal })
  layer.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || ground === null || press !== null) return
    const { x, y } = placeOf(event)
    const { edits } = hand
    const toggle = edits ? ground.switchAt?.(x, y) ?? null : null
    press = { id: event.pointerId, x, y, thing: ground.thingAt(x, y), grip: !edits || toggle ? null : ground.gripAt(x, y), toggle }
    if (press.grip !== null) event.preventDefault()
  }, { signal })
  layer.addEventListener('pointerup', (event) => {
    if (press === null || press.id !== event.pointerId) return
    if (editingWithdrawn()) { cancel(event); return }
    const { thing, toggle } = press, pulled = pull
    const { x, y } = placeOf(event)
    drop()
    if (ground === null) return
    if (pulled === null) {
      if (at !== null) {
        at = { x, y }
        hover(ground, x, y)
      }
      const { edits } = hand
      const now = edits ? ground.switchAt?.(x, y) ?? null : null
      if (toggle !== null) {
        if (toggle.id === now?.id && toggle.on === now.on) edits?.switchFlow(toggle.id, toggle.on)
      } else if (now === null && thing !== null && same(thing, ground.thingAt(x, y))) hand.open(thing)
      return
    }
    // A scroll, a redraw, or pointer motion after the last pointermove may
    // have put a different Keeper under the pointer. The move planner checks
    // current permissions and reports any refusal through the usual card.
    const { grip } = pulled, over = ground.keeperAt(x, y)
    const { edits } = hand
    if (edits && over !== null) {
      if (grip.kind === 'end') edits.move(grip.flow, grip.end, over)
      else edits.connect(grip, over)
    }
    move(event)
  }, { signal })
  layer.addEventListener('pointercancel', cancel, { signal })
  layer.addEventListener('lostpointercapture', (event) => {
    // Touch can transfer capture from a child to the layer when a drag starts.
    if (event.target === layer) cancel(event)
  }, { signal })
  layer.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || pull === null) return
    event.stopPropagation()
    drop()
    if (ground !== null && at !== null) hover(ground, at.x, at.y)
  }, { signal })

  return {
    state: () => ({ at, pull }),
    ground(next) {
      ground = next
      if (editingWithdrawn()) drop()
      if (pull !== null) pull = pullTo(next, pull.grip, pull.x, pull.y, null)
      // A scroll can replace the item under a stationary pointer. Keep a
      // pending press on its original item until the release is checked.
      else if (press === null && at !== null) hover(next, at.x, at.y)
    },
  }
}
