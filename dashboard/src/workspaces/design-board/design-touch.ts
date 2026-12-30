/** The pointer on the page of a draft. The box under it stands out, a press takes hold of it, and what is drawn away from
 *  there comes along. A place is pointed at, or an element moved, only when the pointer lets go. */

import { computed, signal, type Signal } from '@preact/signals-react'
import { useEffect, useEffectEvent, useLayoutEffect, useMemo, type MouseEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isDismissEscape } from '../../lib/keyboard'
import type { MeasuredElement, Shot } from './design-answers'
import { InTheAir, pullFor, shiftOf } from './design-arrange'
import { farOf, NOTHING, placedOn, sum, type Placed } from './design-by-hand-changes'
import { Aside, DistanceLines, Landing } from './design-by-hand-stage'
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
  | { readonly kind: 'over'; readonly placed: Placed }
  | { readonly kind: 'holds'; readonly placed: Placed | undefined; readonly press: Press }
  | {
    readonly kind: 'carries'; readonly placed: Placed; readonly press: Press
    /** How far the element is from its place in the picture. */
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
export function useTouch(pinning: Pinning, draft: number, shot: Shot) {
  const { board: { elements }, design, details, put } = pinning
  const { frame, picture } = shot
  const bench = pinning.bench(draft), sight = pinning.sight(draft)
  const byHand = bench?.hand, screen = bench?.own.width ?? shot.width
  // On a picture of the draft as it is, everything lies where it was measured.
  const changes = sight && byHand?.changes, drawn = sight?.changes ?? NOTHING
  const { hand, isFree } = useMemo(() => ({ hand: signal<Hand>(EMPTY), isFree: signal(false) }), [design, draft, frame])
  const { fields, measurements } = useMemo(() => {
    const fields = { design, draft, frame, picture }
    return { fields, measurements: elements.of(fields) }
  }, [design, draft, frame, picture, elements])
  const standing = useMemo(() => computed(() => {
    const measured = measurements.value
    const all = measured.kind === 'here' ? placedOn(measured.elements, changes?.value ?? NOTHING, drawn, screen) : []
    return { all, boxes: all.map(({ box }) => box) }
  }), [measurements, changes, drawn, screen])

  // A press on one picture ends when another one comes in its place. A click that is still to come from it is none.
  useLayoutEffect(() => () => { if (hand.peek().kind !== 'done') hand.value = EMPTY }, [hand, picture])
  useEffect(() => {
    if (byHand === undefined) return
    const stop = hand.subscribe(({ kind }) => byHand.hold(kind === 'holds' || kind === 'carries'))
    return () => {
      stop()
      byHand.hold(false)
    }
  }, [hand, byHand])

  useEffect(() => {
    const giveUp = (event: globalThis.KeyboardEvent) => {
      const now = hand.peek()
      if ((now.kind !== 'carries' && now.kind !== 'holds') || !isDismissEscape(event)) return
      event.preventDefault()
      hand.value = DONE
    }
    // Where it would go is shown again as soon as the key is let go, also under a pointer that rests.
    const turn = ({ altKey }: globalThis.KeyboardEvent) => { isFree.value = altKey }
    // Before the board hears it: there the same key takes the pin out.
    window.addEventListener('keydown', giveUp, true)
    window.addEventListener('keydown', turn)
    window.addEventListener('keyup', turn)
    return () => {
      window.removeEventListener('keydown', giveUp, true)
      window.removeEventListener('keydown', turn)
      window.removeEventListener('keyup', turn)
    }
  }, [hand, isFree])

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

  /** The place under the pointer. A press that the page has captured can end beside it, where there is none. */
  const under = ({ currentTarget, clientX, clientY }: OnPage) => {
    const box = currentTarget.getBoundingClientRect()
    const isBeside = clientX < box.left || clientX > box.right || clientY < box.top || clientY > box.bottom
    return isBeside ? null : placeOn(shot, box, clientX, clientY)
  }
  const hitAt = (at: Point): Placed | undefined => {
    const { all, boxes } = standing.peek()
    const box = smallestAt(boxes, at)
    return box && all[boxes.indexOf(box)]
  }
  const chosenNow = () => {
    const { inspection } = details.peek()
    return inspection?.kind === 'found' ? standing.peek().all.find(({ item }) => item === inspection.item) : undefined
  }
  /** What a press takes hold of. A box around others that was chosen by its name is taken from anywhere in it. */
  const takenAt = (at: Point) => {
    const { inspection } = details.peek()
    const chosen = inspection?.kind === 'found' && inspection.item !== inspection.path.at(-1) ? chosenNow() : undefined
    return chosen !== undefined && holds(chosen.box, at) && isLoose(chosen.item, shot) ? chosen : hitAt(at)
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
    const placed = at === null ? undefined : hitAt(at)
    if (placed === undefined) hand.value = EMPTY
    else if (now.kind !== 'over' || now.placed !== placed) hand.value = { kind: 'over', placed }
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
    const placed = now.placed ?? takenAt(press.place)
    if (!placed) return
    const shift = distance(press)
    if (!shift) return
    const { item } = placed, before = farOf(placed)
    const by = shiftOf(item, shot, sum(before, shift))
    if (now.kind === 'carries') {
      const was = now.by.peek()
      if (by.x !== was.x || by.y !== was.y) now.by.value = by
      return
    }
    if (by.x === before.x && by.y === before.y) return
    const pull = pullFor(page, item, shot, {
      from: start, pointer: () => press.at, by: () => carried()?.by.peek() ?? null,
      follow() {
        const held = carried()
        if (held !== null) carry(held)
      },
    })
    hand.value = { kind: 'carries', placed, press, by: signal(by), pull }
  }

  /** Takes hold of an element, or of a place where there can be one. */
  const press = (
    { currentTarget, clientX, clientY, pointerId: pointer }: PointerEvent<HTMLElement>, page: HTMLElement,
    place: ReturnType<typeof placeOn>, chosen?: Placed,
  ) => {
    const from = pointOn(shot, page.getBoundingClientRect(), clientX, clientY)
    const placed = chosen ?? (place === null ? undefined : takenAt(place))
    if (place === null || from === null || (!placed && measurements.peek().kind === 'here')) {
      hand.value = EMPTY
      return
    }
    if (!placed) elements.read(fields)
    currentTarget.setPointerCapture(pointer)
    const start = { clientX, clientY }
    hand.value = { kind: 'holds', placed, press: { pointer, page, start, from, place, at: start } }
  }
  const move = ({ pointerId, clientX, clientY, altKey }: PointerEvent<HTMLElement>) => {
    const now = hand.peek()
    if ((now.kind !== 'holds' && now.kind !== 'carries') || now.press.pointer !== pointerId) return
    now.press.at = { clientX, clientY }
    isFree.value = altKey
    carry(now)
    carried()?.pull?.moved()
  }
  const letGo = ({ pointerId, clientX, clientY, altKey }: PointerEvent<HTMLElement>) => {
    const held = hand.peek()
    if ((held.kind !== 'carries' && held.kind !== 'holds') || held.press.pointer !== pointerId) return
    held.press.at = { clientX, clientY }
    if (held.kind === 'holds') {
      if (under({ currentTarget: held.press.page, clientX, clientY }) === null) {
        hand.value = EMPTY
        return
      }
      if (!isDrag(held.press)) return
      if (!held.placed) {
        const by = distance(held.press)
        if (by) put({ draft, ...held.press.place }, { by, isFree: altKey })
        hand.value = DONE
        return
      }
    }
    carry(held)
    const now = carried()
    if (now === null) return
    const { placed: { item }, press: { place }, by } = now
    // How far it went counts from the picture under the pointer. Another one can take its place as soon as the hand is empty.
    put({ draft, ...place, picked: item.mark }, { by: by.peek(), isFree: altKey })
    hand.value = DONE
  }
  // A press that has gone nowhere ends with its click.
  const lose = (event: PointerEvent<HTMLElement>) => {
    const now = hand.peek()
    if (now.kind === 'carries' || (now.kind === 'holds' && event.buttons !== 0)) hand.value = DONE
  }

  // The first read may finish after the pointer has stopped. A hover is
  // about its last position, a press about the box where it started.
  const resume = useEffectEvent((now: Hand) => {
    if (now !== hand.peek()) return
    if (now.kind === 'waiting') hover(now.at)
    if (now.kind !== 'holds' || now.placed) return
    const placed = takenAt(now.press.place)
    if (!placed) return
    const held = { ...now, placed }
    hand.value = held
    carry(held)
    carried()?.pull?.moved()
  })
  useEffect(() => measurements.subscribe(result => {
    if (result.kind === 'here' || result.kind === 'failed') resume(hand.peek())
  }), [measurements, hand])

  return {
    hand, isFree, standing,
    page: {
      onPointerEnter: () => elements.read(fields),
      onPointerDown(event: PointerEvent<HTMLElement>) {
        if (event.button !== 0 || !event.isPrimary) return
        // A finger only points. What a mouse did before that is over, also when no click came after it.
        if (event.pointerType === 'touch') hand.value = EMPTY
        else press(event, event.currentTarget, under(event))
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
            if (isDown) move(event)
            else hover(event)
            return
          case 'done': if (!isDown) hover(event); return
          case 'empty':
          case 'waiting':
          case 'over': hover(event)
        }
      },
      onPointerUp: letGo,
      onLostPointerCapture: lose,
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
        // What was moved is pressed where the person sees it, and not where the picture still has it.
        const picked = pinning.tool === 'change' ? hitAt(place)?.item.mark : undefined
        put({ draft, ...place, picked }, { tap })
      },
    },
    /** The handle in the chosen element, with which a finger moves that. */
    grip: {
      onPointerDown(event: PointerEvent<HTMLElement>) {
        const { currentTarget, clientX, clientY } = event
        const page = currentTarget.closest('.db-sheet')?.querySelector<HTMLElement>('.db-page')
        const chosen = chosenNow()
        if (event.button !== 0 || !event.isPrimary || !page || !chosen) return
        press(event, page, placeOn(shot, page.getBoundingClientRect(), clientX, clientY), chosen)
      },
      onPointerMove: move,
      onPointerUp(event: PointerEvent<HTMLElement>) {
        letGo(event)
        // Its click is not one on the page.
        if (hand.peek().kind === 'holds') hand.value = EMPTY
      },
      onLostPointerCapture: lose,
      onPointerCancel() { hand.value = EMPTY },
    },
  }
}

/** What of the page stands out: the box under the pointer, the one that is held or chosen, and the hole of one that was taken
 *  from its place. */
export function Outlines({ touch: { hand, isFree, standing }, pinning, draft, shot, scale }: {
  touch: ReturnType<typeof useTouch>; pinning: Pinning; draft: number; shot: Shot; scale: number
}) {
  const now = hand.value, { all } = standing.value
  const { inspection, arrangement } = pinning.details.value
  const { board: { shelf, hands } } = pinning
  const chosen = pinning.isOn(draft, shot) && inspection?.kind === 'found' ? inspection.item : undefined
  const isOut = chosen !== undefined && arrangement?.open.value === true
  const carried = now.kind === 'carries' ? now.placed : undefined
  // The handle can be ready before the crop paints. Keep the original
  // visible until the piece actually leaves its place.
  const hole = carried ? { ...carried.item, ...sum(carried.item, carried.along) } : isOut && arrangement?.displaced.value ? chosen : undefined
  const over = now.kind === 'over' && now.placed.item !== chosen ? now.placed.box : undefined
  const still = chosen === undefined || isOut || carried || now.kind === 'holds' ? undefined : all.find(({ item }) => item === chosen)
  // Held first and chosen after that, it is the same box, and closes around the element once.
  const held = now.kind === 'holds' ? now.placed?.box : still?.box
  const isAround = hands.origin.value === 'around'
  return html`
    <${Aside} shelf=${shelf} all=${all} carried=${carried} shot=${shot} scale=${scale} />
    <span className="db-selection-layer">
      ${hole !== undefined && html`<span className="db-move-hole" aria-hidden="true" style=${boxOn(shot, hole)}></span>`}
      ${over !== undefined && html`<${SelectionBox} item=${over} shot=${shot} over=${true} />`}
      ${held !== undefined && html`<${SelectionBox} key=${held.mark} item=${held} shot=${shot} />`}
      ${isAround && still?.outer && html`<${DistanceLines} outer=${still.outer} item=${still.box} shot=${shot} />`}
      ${now.kind === 'carries' && pinning.tool !== null && html`
        <${Landing} all=${all} carried=${now.placed} by=${now.by} isFree=${isFree} shot=${shot} />`}
    </span>
    ${now.kind === 'carries' && html`
      <${InTheAir} shelf=${shelf} item=${now.placed.item} around=${isAround ? now.placed.outer : undefined} shot=${shot} by=${now.by}
        scale=${scale} preview=${now.placed.item === chosen ? arrangement?.preview : undefined} />`}`
}
