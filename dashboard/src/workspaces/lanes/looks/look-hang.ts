/** Hangs a card beside the hand that opened it, or beside its thing: never over what was pressed, and then it stays. */

import { useLayoutEffect, useRef, type RefObject } from 'react'
import type { Box } from '../../../flow-views/look'

export interface Point {
  readonly x: number
  readonly y: number
}

interface Size {
  readonly width: number
  readonly height: number
}

/** The corner of a card that is next to its thing. What the card grows by goes the other way. */
export interface Corner extends Point {
  readonly toLeft: boolean
  readonly up: boolean
}

const GAP = 16
const EDGE = 12
/** So much of a card stands above the hand. */
const HEAD = 40
/** Free room beyond a card for the words of a move, which come while it is open. */
const WORDS = 72
const WORDS_GAP = 10
/** What a hand covers around the point it presses. */
const HAND = 24
/** A card under its thing hides more of the picture than one beside it, so it has to be this much nearer. */
const BESIDE_IS_BETTER_BY = 200
/** A look that scrolls to a thing has it in its place by then. */
const ARRIVES_WITHIN_MS = 1000

const within = (at: number, size: number, room: number) => Math.max(EDGE, Math.min(at, room - size - EDGE))

export function placeOf(corner: Corner, size: Size, room: Size): Point {
  return {
    x: within(corner.toLeft ? corner.x - size.width : corner.x, size.width, room.width),
    y: within(corner.up ? corner.y - size.height : corner.y, size.height, room.height),
  }
}

/** A percentage in translate is relative to the card's current border box.
 * A chooser can grow between two frames. Keep its far edge pinned even
 * before the next layout measurement, including at the room boundary. */
function translation(corner: Corner | null, room: Size): string {
  const axis = (anchor: number, far: boolean, span: number) =>
    `clamp(${EDGE}px, ${Math.round(anchor)}px${far ? ' - 100%' : ''}, ${span - EDGE}px - 100%)`
  if (corner === null) return `translate(calc(${room.width / 2}px - 50%), calc(${room.height / 2}px - 50%))`
  return `translate(${axis(corner.x, corner.toLeft, room.width)}, ${axis(corner.y, corner.up, room.height)})`
}

function overlap(at: Point, size: Size, box: Box): number {
  const wide = Math.min(at.x + size.width, box.x + box.width) - Math.max(at.x, box.x)
  const high = Math.min(at.y + size.height, box.y + box.height) - Math.max(at.y, box.y)
  return Math.max(0, wide) * Math.max(0, high)
}

const distance = (from: Point, at: Point, size: Size) => Math.hypot(
  Math.max(at.x - from.x, 0, from.x - at.x - size.width), Math.max(at.y - from.y, 0, from.y - at.y - size.height),
)

function around(box: Box, hand: Point | null, size: Size, room: Size): { readonly corner: Corner; readonly hides: number } {
  const grown = { width: size.width, height: Math.min(size.height + WORDS, room.height - 2 * EDGE) }
  const top = hand === null ? box.y : hand.y - HEAD
  const level = top + grown.height <= room.height - EDGE ? { y: Math.max(EDGE, top), up: false } : { y: room.height - EDGE, up: true }
  const x = within(hand === null ? box.x : hand.x - HEAD, size.width, room.width)
  const corners: readonly (Corner & { readonly behind: number })[] = [
    { x: box.x + box.width + GAP, toLeft: false, ...level, behind: 0 },
    { x: box.x - GAP, toLeft: true, ...level, behind: 0 },
    { x, toLeft: false, y: box.y + box.height + GAP, up: false, behind: BESIDE_IS_BETTER_BY },
    { x, toLeft: false, y: box.y - GAP, up: true, behind: BESIDE_IS_BETTER_BY },
  ]
  const rated = corners.map(({ behind, ...corner }) => {
    const at = placeOf(corner, grown, room)
    return { corner, hides: overlap(at, grown, box), far: hand === null ? 0 : distance(hand, at, grown) + behind }
  })
  return rated.reduce((best, next) => (next.hides < best.hides || (next.hides === best.hides && next.far < best.far) ? next : best))
}

/**
 * `hand` is where the thing was pressed, null when a key opened the card. A look can show one thing in many places and
 * tell the box of one, so a press outside the box counts for itself.
 */
export function cornerFor(box: Box | null, hand: Point | null, size: Size, room: Size): Corner | null {
  const pressed = hand === null ? null : { x: hand.x - HAND, y: hand.y - HAND, width: 2 * HAND, height: 2 * HAND }
  const inBox = box !== null && hand !== null && overlap(hand, { width: 1, height: 1 }, box) > 0
  if (box !== null && (hand === null || inBox)) {
    const beside = around(box, hand, size, room)
    // A thing that fills the stage leaves no free side.
    if (beside.hides === 0 || pressed === null) return beside.corner
  }
  return pressed === null ? null : around(pressed, hand, size, room).corner
}

/** Where the words of a move stand while a card is open: beyond the end it grows by, else at its side. The card stays. */
export function placeByCard(card: Box, up: boolean, size: Size, room: Size): Point {
  const over = { x: card.x, y: card.y - WORDS_GAP - size.height }
  const under = { x: card.x, y: card.y + card.height + WORDS_GAP }
  const right = { x: card.x + card.width + WORDS_GAP, y: card.y }
  const left = { x: card.x - WORDS_GAP - size.width, y: card.y }
  const [free, far] = up ? [over, under] : [under, over]
  const fits = (at: Point) => at.x === within(at.x, size.width, room.width) && at.y === within(at.y, size.height, room.height)
  const at = [free, right, left, far].find(fits) ?? free
  return { x: within(at.x, size.width, room.width), y: within(at.y, size.height, room.height) }
}

/** Calls `follow` before the first painting and with every frame after it, for what has to stay on a moving picture. */
export function useEachFrame(follow: () => void): void {
  const latest = useRef(follow)
  latest.current = follow
  useLayoutEffect(() => {
    let asked = 0
    const step = () => {
      latest.current()
      asked = requestAnimationFrame(step)
    }
    step()
    return () => cancelAnimationFrame(asked)
  }, [])
}

/** `held` is the corner it hangs by. Whoever empties it lets the card find its place anew. */
export function useHang(card: RefObject<HTMLElement | null>, stage: RefObject<HTMLElement | null>, boxOf: () => Box | null, hand: Point | null, held: RefObject<Corner | null>): void {
  const since = useRef(0)
  const seen = useRef<Box | null>(null)
  const placed = useRef<{ node: HTMLElement; transform: string } | null>(null)
  useEachFrame(() => {
    if (card.current === null || stage.current === null) return
    const room = { width: stage.current.clientWidth, height: stage.current.clientHeight }
    const now = performance.now()
    if (since.current === 0) since.current = now
    if (held.current === null || (hand === null && seen.current !== null && now - since.current < ARRIVES_WITHIN_MS)) {
      const box = boxOf()
      const moved = box !== null && (seen.current === null || box.x !== seen.current.x || box.y !== seen.current.y)
      if (held.current === null || moved) {
        const size = { width: card.current.offsetWidth, height: card.current.offsetHeight }
        held.current = cornerFor(box, hand, size, room)
      }
      seen.current = box
    }
    const transform = translation(held.current, room)
    if (placed.current?.node === card.current && placed.current.transform === transform) return
    card.current.style.transform = transform
    placed.current = { node: card.current, transform }
  })
}
