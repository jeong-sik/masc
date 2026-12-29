/** The pointer on the page of a draft. The box under it stands out, a press takes hold of it, and what is drawn away from
 *  there comes along. A place is pointed at, or a move proposed, only when the pointer lets go. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { useEffect, useEffectEvent, useMemo, type MouseEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import type { MeasuredElement, Shot } from './design-answers'
import { InTheAir, pullFor, shiftOf } from './design-arrange'
import type { Pointer, Pull } from './design-edge'
import { holds, smallestAt, type Point } from './design-elements'
import { boxOn, SelectionBox } from './design-inspect'
import { placeOn, pointOn } from './design-pin-handle'
import type { Pinning } from './design-pinning'

/** A press that goes no further than this, in pixels of the screen, is a click. */
const STILL = 4

export type Tap = Pointer & { readonly timeStamp: number }

// A double tap on the picture can land on a button that just appeared
// under the finger. A tap elsewhere, or a keyboard press, is deliberate.
const SECOND_TAP_MS = 200
export function guardSecondTap(first: Tap | undefined) {
  if (!first) return
  return (event: MouseEvent<HTMLElement>) => {
    if (!event.detail || event.timeStamp - first.timeStamp >= SECOND_TAP_MS) return
    const button = event.target instanceof Element && event.target.closest('button')
    if (!button || !event.currentTarget.contains(button)) return
    if (Math.hypot(event.clientX - first.clientX, event.clientY - first.clientY) >= STILL) return
    event.preventDefault()
    event.stopPropagation()
  }
}

interface Press {
  readonly pointer: number
  readonly page: HTMLElement
  readonly start: Pointer
  readonly from: Point
  readonly place: NonNullable<ReturnType<typeof placeOn>>
  /** Where the pointer is now. */
  at: Pointer
}

type OnPage = Pointer & { readonly currentTarget: HTMLElement }

type Hand =
  | { readonly kind: 'empty' }
  | { readonly kind: 'waiting'; at: OnPage }
  | { readonly kind: 'over'; readonly item: MeasuredElement }
  | { readonly kind: 'holds'; readonly item: MeasuredElement | undefined; readonly press: Press }
  | {
    readonly kind: 'carries'; readonly item: MeasuredElement; readonly press: Press
    readonly by: Signal<Point>; readonly pull: Pull | null
  }
  /** It put down what it carried, or gave that up. The click that ends this press is none. */
  | { readonly kind: 'done' }

const EMPTY: Hand = { kind: 'empty' }
const DONE: Hand = { kind: 'done' }

const isDrag = ({ at, start }: Press) => Math.hypot(at.clientX - start.clientX, at.clientY - start.clientY) >= STILL

/** A box that fills the page has nowhere to go. */
function isLoose(item: MeasuredElement, shot: Shot): boolean {
  return [1, -1].some((way) => {
    const { x, y } = shiftOf(item, shot, { x: way * shot.width, y: way * shot.height })
    return x !== 0 || y !== 0
  })
}

/** What a pointer does to the page of one draft. A finger only points: it scrolls the page, and moves things by their handles. */
export function useTouch({ board: { elements }, design, details, put }: Pinning, draft: number, shot: Shot) {
  const { frame, picture } = shot
  // A press on one picture ends when another one comes in its place.
  const { fields, hand, measurements } = useMemo(() => {
    const fields = { design, draft, frame, picture }
    return { fields, hand: signal<Hand>(EMPTY), measurements: elements.of(fields) }
  }, [design, draft, frame, picture, elements])

  useEffect(() => {
    const giveUp = (event: globalThis.KeyboardEvent) => {
      const now = hand.peek()
      if ((now.kind !== 'carries' && now.kind !== 'holds') || !isDismissEscape(event)) return
      event.preventDefault()
      hand.value = DONE
    }
    // Before the board hears it: there the same key takes the pin out.
    window.addEventListener('keydown', giveUp, true)
    return () => window.removeEventListener('keydown', giveUp, true)
  }, [hand])

  useEffect(() => {
    // However a move ends, nothing scrolls on after it.
    let pull: Pull | null = null
    const stop = hand.subscribe((now) => {
      const next = now.kind === 'carries' ? now.pull : null
      if (next !== pull) pull?.end()
      pull = next
    })
    return () => {
      stop()
      pull?.end()
    }
  }, [hand])

  const boxes = () => {
    const measured = measurements.peek()
    return measured.kind === 'here' ? measured.elements : []
  }
  /** The place under the pointer. A press that the page has captured can end beside it, where there is none. */
  const under = ({ currentTarget, clientX, clientY }: OnPage) => {
    const box = currentTarget.getBoundingClientRect()
    const isBeside = clientX < box.left || clientX > box.right || clientY < box.top || clientY > box.bottom
    return isBeside ? null : placeOn(shot, box, clientX, clientY)
  }
  /** What a press takes hold of. A box around others that was chosen by its name is taken from anywhere in it. */
  const takenAt = (at: Point) => {
    const { inspection } = details.peek()
    const chosen = inspection?.kind === 'found' && inspection.item !== inspection.path.at(-1) ? inspection.item : undefined
    return chosen !== undefined && holds(chosen, at) && isLoose(chosen, shot) && boxes().includes(chosen)
      ? chosen : smallestAt(boxes(), at)
  }

  const hover = (event: OnPage) => {
    const now = hand.peek()
    if (measurements.peek().kind === 'reading') {
      const { currentTarget, clientX, clientY } = event
      const at = { currentTarget, clientX, clientY }
      if (now.kind === 'waiting') now.at = at
      else hand.value = { kind: 'waiting', at }
      return
    }
    const at = under(event)
    const item = at === null ? undefined : smallestAt(boxes(), at)
    if (item === undefined) hand.value = EMPTY
    else if (now.kind !== 'over' || now.item !== item) hand.value = { kind: 'over', item }
  }
  const carried = () => {
    const now = hand.peek()
    return now.kind === 'carries' ? now : null
  }
  const distance = ({ page, at, from }: Press) => {
    const to = pointOn(shot, page.getBoundingClientRect(), at.clientX, at.clientY)
    return to && { x: to.x - from.x, y: to.y - from.y }
  }
  const carry = (now: Extract<Hand, { readonly press: Press }>) => {
    const { press } = now
    const { page, start } = press
    if (now.kind === 'holds' && !isDrag(press)) return
    // The measurements can arrive during the first press. Hit test its
    // starting point, never the element now underneath the pointer.
    const item = now.item ?? takenAt(press.place)
    if (!item) return
    const shift = distance(press)
    if (!shift) return
    const by = shiftOf(item, shot, shift)
    if (now.kind === 'carries') {
      const was = now.by.peek()
      if (by.x !== was.x || by.y !== was.y) now.by.value = by
      return
    }
    if (by.x === 0 && by.y === 0) return
    const pull = pullFor(page, item, shot, {
      from: start, pointer: () => press.at, by: () => carried()?.by.peek() ?? null,
      follow() {
        const held = carried()
        if (held !== null) carry(held)
      },
    })
    hand.value = { kind: 'carries', item, press, by: signal(by), pull }
  }

  // The first read may finish after the pointer has stopped. A hover is
  // about its last position, a press about the box where it started.
  const resume = useEffectEvent((now: Hand) => {
    if (now !== hand.peek()) return
    if (now.kind === 'waiting') hover(now.at)
    if (now.kind !== 'holds' || now.item) return
    const item = takenAt(now.press.place)
    if (!item) return
    const held = { ...now, item }
    hand.value = held
    carry(held)
    carried()?.pull?.moved()
  })
  useEffect(() => measurements.subscribe(result => {
    if (result.kind === 'here' || result.kind === 'failed') resume(hand.peek())
  }), [measurements, hand])

  return {
    hand,
    page: {
      onPointerEnter: () => elements.read(fields),
      onPointerDown(event: PointerEvent<HTMLElement>) {
        if (event.button !== 0 || !event.isPrimary) return
        // A finger only points. What a mouse did before that is over, also when no click came after it.
        if (event.pointerType === 'touch') {
          hand.value = EMPTY
          return
        }
        const { currentTarget, clientX, clientY, pointerId: pointer } = event
        const place = under(event)
        const from = pointOn(shot, currentTarget.getBoundingClientRect(), clientX, clientY)
        const item = place === null ? undefined : takenAt(place)
        if (place === null || from === null || (!item && measurements.peek().kind === 'here')) {
          hand.value = EMPTY
          return
        }
        if (!item) elements.read(fields)
        currentTarget.setPointerCapture(pointer)
        const start = { clientX, clientY }
        hand.value = { kind: 'holds', item, press: { pointer, page: currentTarget, start, from, place, at: start } }
      },
      onPointerMove(event: PointerEvent<HTMLElement>) {
        if (event.pointerType === 'touch') return
        const now = hand.peek()
        const isDown = event.buttons !== 0
        switch (now.kind) {
          case 'holds':
          case 'carries':
            if (event.pointerId !== now.press.pointer) return
            // A menu of the browser can keep the end of a press to itself.
            if (!isDown) {
              hover(event)
              return
            }
            now.press.at = { clientX: event.clientX, clientY: event.clientY }
            carry(now)
            carried()?.pull?.moved()
            return
          case 'done': if (!isDown) hover(event); return
          case 'empty':
          case 'waiting':
          case 'over': hover(event)
        }
      },
      onPointerUp(event: PointerEvent<HTMLElement>) {
        const held = hand.peek()
        if ((held.kind !== 'carries' && held.kind !== 'holds') || held.press.pointer !== event.pointerId) return
        held.press.at = { clientX: event.clientX, clientY: event.clientY }
        if (held.kind === 'holds') {
          if (under(event) === null) {
            hand.value = EMPTY
            return
          }
          if (!isDrag(held.press)) return
          if (!held.item) {
            const by = distance(held.press)
            hand.value = DONE
            if (by) put({ draft, ...held.press.place }, { by })
            return
          }
        }
        carry(held)
        const now = carried()
        if (now === null) return
        const { item, press: { place }, by } = now
        hand.value = DONE
        put({ draft, ...place, picked: item.mark }, { by: by.peek() })
      },
      // A press that has gone nowhere ends with its click.
      onLostPointerCapture(event: PointerEvent<HTMLElement>) {
        const now = hand.peek()
        if (now.kind === 'carries' || (now.kind === 'holds' && event.buttons !== 0)) hand.value = DONE
      },
      onPointerCancel() { hand.value = EMPTY },
      onPointerLeave() {
        const { kind } = hand.peek()
        if (kind === 'over' || kind === 'waiting') hand.value = EMPTY
      },
      onClick(event: MouseEvent<HTMLElement>) {
        const { kind } = hand.peek()
        hand.value = EMPTY
        if (kind === 'done') return
        const place = under(event)
        if (place === null) return
        const { clientX, clientY, timeStamp } = event
        const tap = event.detail ? { clientX, clientY, timeStamp } : undefined
        put({ draft, ...place }, { tap })
      },
    },
  }
}

/** What of the page stands out: the box under the pointer, the one that is held or chosen, and the hole of one that was taken
 *  from its place. */
export function Outlines({ hand, pinning, draft, shot, scale }: {
  hand: ReadonlySignal<Hand>; pinning: Pinning; draft: number; shot: Shot; scale: number
}) {
  const now = hand.value
  const { inspection, arrangement } = pinning.details.value
  const chosen = pinning.isOn(draft, shot) && inspection?.kind === 'found' ? inspection.item : undefined
  const isOut = chosen !== undefined && arrangement?.open.value === true
  // The handle can be ready before the crop paints. Keep the original
  // visible until the piece actually leaves its place.
  const out = now.kind === 'carries' ? now.item : isOut && ((globalThis as any).placeMode==='prior' || arrangement.displaced.value) ? chosen : undefined
  const over = now.kind === 'over' && now.item !== chosen ? now.item : undefined
  // Held first and chosen after that, it is the same box, and closes around the element once.
  const held = now.kind === 'holds' ? now.item : now.kind === 'carries' || isOut ? undefined : chosen
  return html`
    <span className="db-selection-layer">
      ${out !== undefined && html`<span className="db-move-hole" aria-hidden="true" style=${boxOn(shot, out)}></span>`}
      ${over !== undefined && html`<${SelectionBox} item=${over} shot=${shot} over=${true} />`}
      ${held !== undefined && html`<${SelectionBox} key=${held.mark} item=${held} shot=${shot} />`}
    </span>
    ${now.kind === 'carries' && html`
      <${InTheAir} shelf=${pinning.board.shelf} item=${now.item} shot=${shot} by=${now.by} scale=${scale}
        preview=${now.item === chosen ? arrangement?.preview : undefined} />`}`
}
