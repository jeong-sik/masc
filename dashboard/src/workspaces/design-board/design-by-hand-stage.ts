/** What lies over the page of a draft while a person changes it by hand. */

import { useSignal, type ReadonlySignal } from '@preact/signals-react'
import { useEffect, useMemo, useRef, type KeyboardEvent, type PointerEvent } from 'react'
import { html } from '../../lib/html'
import { isAtMostShifted, isDismissEscape } from '../../lib/keyboard'
import type { MeasuredElement, Shot } from './design-answers'
import { LARGE_STEP, MoveSign, pieceOf, STEP } from './design-arrange'
import type { Grasp } from './design-by-hand'
import { farOf, landingOf, slotAt, sum, type Placed } from './design-by-hand-changes'
import type { Point } from './design-elements'
import { boxOn, distancesIn } from './design-inspect'
import { pointOn, type Reveal } from './design-pin-handle'
import type { Pinning } from './design-pinning'
import type { Shelf } from './design-pictures'
import './design-by-hand.css'

/** Has a page drawn with all that was changed in it, while the person looks at that. */
export function useBench({ tool, pointed, bench }: Pinning, draft: number) {
  const here = tool === 'change' ? bench(draft) : undefined
  const isAt = pointed?.kind === 'place' && pointed.place.draft === draft
  const own = here?.own, hand = isAt || here?.hand.isChanged.value ? here?.hand : undefined
  useEffect(() => own && hand?.work(own), [own, hand])
}

/** What was moved lies in its new place at once. The studio's picture of that comes after it. */
export function Aside({ shelf, all, carried, shot, scale }: {
  shelf: Shelf; all: readonly Placed[]; carried: Placed | undefined; shot: Shot; scale: number
}) {
  const moved = all.filter(one => one !== carried && (one.by.x !== 0 || one.by.y !== 0))
  return moved.length > 0 && html`
    <span className="db-asides" aria-hidden="true">
      ${moved.map(({ item, along }) => html`
        <span key=${item.mark} className="db-move-hole" style=${boxOn(shot, { ...item, ...sum(item, along) })}></span>`)}
      ${moved.map(one => html`
        <span key=${one.item.mark} className="db-aside" style=${pieceOf(shelf, shot, scale, one.item, farOf(one))}></span>`)}
    </span>`
}

/** Where an element would take its turn among its neighbours, if it were let go now. */
export function Landing({ all, carried: { item, along }, by, isFree, shot }: {
  all: readonly Placed[]; carried: Placed
  /** How far it is from its place in the picture. */
  by: ReadonlySignal<Point>
  isFree: ReadonlySignal<boolean>
  shot: Shot
}) {
  const elements = useMemo(() => all.map(one => one.item), [all])
  const { x, y } = by.value
  const slot = isFree.value ? null : slotAt(elements, item, { x: x - along.x, y: y - along.y })
  const at = slot && landingOf(elements, item, slot)
  return at && html`
    <span className="db-landing" data-axis=${at.axis} aria-hidden="true" style=${boxOn(shot, { ...at, ...sum(at, along) })}></span>`
}

/** The box around an element, and how far it is from each of its sides. */
export function DistanceLines({ outer, item, shot }: { outer: MeasuredElement; item: MeasuredElement; shot: Shot }) {
  const { top, right, bottom, left } = distancesIn(outer, item)
  const across = item.y + item.height / 2, down = item.x + item.width / 2
  const lines = [
    { side: 'top', px: top, x: down, y: outer.y, width: 0, height: top },
    { side: 'right', px: right, x: item.x + item.width, y: across, width: right, height: 0 },
    { side: 'bottom', px: bottom, x: down, y: item.y + item.height, width: 0, height: bottom },
    { side: 'left', px: left, x: outer.x, y: across, width: left, height: 0 },
  ].filter(({ px }) => px >= 1)
  return html`
    <span className="db-outer-box" aria-hidden="true" style=${boxOn(shot, outer)}></span>
    ${lines.map(({ side, px, ...line }) => html`
      <span key=${side} className="db-distance" data-side=${side} aria-hidden="true" style=${boxOn(shot, line)}><b>${px}</b></span>`)}`
}

type Edge = 'right' | 'bottom' | 'corner'
const EDGES: readonly Edge[] = ['right', 'bottom', 'corner']
interface Size { readonly width: number; readonly height: number }

interface Stretch {
  readonly id: number
  readonly edge: Edge
  readonly from: Point
  readonly sheet: Element
}

/** The handles of the element that a person changes. Its frame lets the pointer through to the page, and has the arrow keys. */
export function Handles({ grasp, grip, shot, at, scale, reveal }: {
  grasp: Grasp
  /** What a finger does with the handle in the element. */
  grip: Readonly<Record<string, (event: PointerEvent<HTMLElement>) => void>>
  shot: Shot
  /** Where the person pressed. */
  at: Point
  scale: number
  reveal: Reveal
}) {
  const { measured, box, give, nudge, hold } = grasp
  const frame = useRef<HTMLButtonElement>(null)
  const handle = useRef<HTMLSpanElement>(null)
  const stretch = useRef<Stretch | null>(null)
  const size = useSignal<Size | null>(null)
  // The handle is where the element was pressed, and stays there on it wherever that goes.
  const part = useMemo(() => {
    const share = (to: number, start: number, extent: number) =>
      to >= start && to <= start + extent && extent > 0 ? `${(to - start) / extent * 100}%` : '50%'
    return { left: share(at.x, measured.x, measured.width), top: share(at.y, measured.y, measured.height) }
  }, [measured.mark])
  useEffect(() => {
    frame.current?.focus({ preventScroll: true })
    return reveal(handle.current)
  }, [reveal])

  const end = () => {
    if (stretch.current === null) return
    stretch.current = null
    size.value = null
    hold(false)
  }
  useEffect(() => {
    const giveUp = (event: globalThis.KeyboardEvent) => {
      if (stretch.current === null || !isDismissEscape(event)) return
      event.preventDefault()
      end()
    }
    // Before the board hears it: there the same key closes the panel.
    window.addEventListener('keydown', giveUp, true)
    return () => {
      window.removeEventListener('keydown', giveUp, true)
      end()
    }
  }, [])

  const sizeAt = ({ edge, from, sheet }: Stretch, { clientX, clientY }: PointerEvent<HTMLElement>): Size => {
    const to = pointOn(shot, sheet.getBoundingClientRect(), clientX, clientY) ?? from
    return {
      width: edge === 'bottom' ? box.width : Math.max(1, Math.round(box.width + to.x - from.x)),
      height: edge === 'right' ? box.height : Math.max(1, Math.round(box.height + to.y - from.y)),
    }
  }
  const pull = (edge: Edge) => ({
    onPointerDown(event: PointerEvent<HTMLElement>) {
      if (!event.isPrimary || event.button !== 0) return
      const sheet = event.currentTarget.closest('.db-sheet')
      const from = sheet && pointOn(shot, sheet.getBoundingClientRect(), event.clientX, event.clientY)
      if (sheet === null || from === null) return
      // The frame keeps the focus, and with it the arrow keys.
      event.preventDefault()
      event.currentTarget.setPointerCapture(event.pointerId)
      hold(true)
      stretch.current = { id: event.pointerId, edge, from, sheet }
    },
    onPointerMove(event: PointerEvent<HTMLElement>) {
      const held = stretch.current
      if (held?.id === event.pointerId) size.value = sizeAt(held, event)
    },
    onPointerUp(event: PointerEvent<HTMLElement>) {
      const held = stretch.current
      if (held?.id !== event.pointerId) return
      const { width, height } = sizeAt(held, event)
      end()
      const given = { ...(width === box.width ? {} : { width }), ...(height === box.height ? {} : { height }) }
      if (Object.keys(given).length > 0) give(given)
    },
    onPointerCancel: end,
    onLostPointerCapture: end,
  })
  const key = (event: KeyboardEvent<HTMLElement>) => {
    const step = STEP[event.key]
    if (step === undefined || stretch.current !== null || !isAtMostShifted(event)) return
    event.preventDefault()
    const pace = event.shiftKey ? LARGE_STEP : 1
    nudge({ x: step.x * pace, y: step.y * pace })
  }
  const now = size.value, { width, height } = now ?? box
  // In a line of words an element has the size of its letters.
  const isSized = measured.room?.width !== undefined
  return html`
    <span className="db-move-preview">
      <button type="button" ref=${frame} className="db-by-hand-frame" data-in-hand="true" data-stretched=${now !== null || undefined}
        aria-label="선택한 요소 이동" title="방향키 1px · Shift와 방향키 10px" style=${boxOn(shot, { ...box, width, height })} onKeyDown=${key}>
        <span ref=${handle} className="db-move-grip" style=${part} ...${grip}><${MoveSign} /></span>
      </button>
      ${isSized && EDGES.map(edge => html`
        <span key=${edge} className="db-stretch" data-edge=${edge} aria-hidden="true"
          style=${{
            left: (box.x + (edge === 'bottom' ? width / 2 : width)) * scale,
            top: (box.y + (edge === 'right' ? height / 2 : height)) * scale,
          }} ...${pull(edge)}></span>`)}
      ${now !== null && html`
        <span className="db-drag-at db-stretch-at" aria-hidden="true" style=${{ left: (box.x + width) * scale, top: (box.y + height) * scale }}>
          ${width} × ${height}</span>`}
    </span>`
}
