/** The boxes that the engine measured in each picture. All those of a picture come in one answer and stay, so whoever
 *  presses on one finds it in this browser, without a way to the studio and back. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import type { MeasuredElement, Results, Shot } from './design-answers'
import type { Line, Readings } from './design-line'

/** A place of a page, in the page's own pixels. */
export interface Point { readonly x: number; readonly y: number }

/** The boxes of a picture, and the colours and sizes that the foundation of the draft has names for. */
export type Measurements = Results['elements']

export type Measured =
  | { readonly kind: 'unread' | 'reading' }
  | { readonly kind: 'here' } & Measurements
  | { readonly kind: 'failed'; readonly say: string }

export interface Elements {
  of(picture: Readings['elements']): ReadonlySignal<Measured>
  /** Asks for them, unless they are here or on their way. */
  read(picture: Readings['elements']): void
  /** They came with the picture. */
  keep(picture: Readings['elements'], measurements: Measurements): void
}

export function openElements(line: Line): Elements {
  const pictures = new Map<string, Signal<Measured>>()
  function of({ design, draft, frame, picture }: Readings['elements']): Signal<Measured> {
    const key = JSON.stringify([design, draft, frame, picture])
    const had = pictures.get(key)
    if (had !== undefined) return had
    const measured = signal<Measured>({ kind: 'unread' })
    pictures.set(key, measured)
    return measured
  }
  return {
    of,
    read(picture) {
      const measured = of(picture)
      const { kind } = measured.peek()
      if (kind === 'here' || kind === 'reading') return
      measured.value = { kind: 'reading' }
      void line.read('elements', picture).then((reply) => {
        measured.value = reply.ok ? { kind: 'here', ...reply.value } : { kind: 'failed', say: reply.error }
      })
    },
    keep(picture, measurements) { of(picture).value = { kind: 'here', ...measurements } },
  }
}

export const holds = (box: MeasuredElement, { x, y }: Point) =>
  x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height

/** The smallest box there, as the engine names it for a pin (`smallest` in tools/design/src/serve/place.ts). Of two that are
 *  as large as each other, the inner one comes later. */
export function smallestAt(elements: readonly MeasuredElement[], at: Point): MeasuredElement | undefined {
  let least: MeasuredElement | undefined
  for (const box of elements) {
    if (!holds(box, at)) continue
    if (least === undefined || box.width * box.height <= least.width * least.height) least = box
  }
  return least
}

function middle(start: number, size: number, extent: number) {
  if (start + size <= 0 || start >= extent) return undefined
  const first = Math.ceil(Math.max(0, start))
  const last = Math.floor(Math.min(extent - 1, start + size))
  return size > 0 && first <= last ? Math.round((first + last) / 2) : undefined
}

/** A whole pixel in the middle of what the page shows of an element. The middle of a box that is cut off can lie beside the page. */
export function middleOn(page: Pick<Shot, 'width' | 'height'>, item: MeasuredElement): Point | undefined {
  const x = middle(item.x, item.width, page.width), y = middle(item.y, item.height, page.height)
  return x === undefined || y === undefined ? undefined : { x, y }
}

/** The box that this one lies in. */
export const outerOf = (elements: readonly MeasuredElement[], { around }: MeasuredElement): MeasuredElement | undefined =>
  around === undefined ? undefined : elements[around]

/** From the outermost box around this one to itself. */
export function pathTo(elements: readonly MeasuredElement[], item: MeasuredElement): readonly MeasuredElement[] {
  const outer = outerOf(elements, item)
  return outer === undefined ? [item] : [...pathTo(elements, outer), item]
}
