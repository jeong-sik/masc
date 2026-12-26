/**
 * What is being dragged on the Models screen or in the list of Keepers. A drop
 * target asks before it lights up, and a browser hides what a drag carries until
 * it is dropped.
 */

import { signal } from '@preact/signals-react'
import type { DragEvent, KeyboardEvent } from 'react'
import type { ChainRef } from './model-types'

export type Dragged =
  /** `key` is the step's own (`stepKeys`): its number can change while it is held. */
  | { readonly kind: 'step'; readonly chain: ChainRef; readonly key: string }
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'account'; readonly service: string; readonly name: string }

export const dragged = signal<Dragged | null>(null)

/** The service of the step under the pointer. Its card on the other side lights up. */
export const pointed = signal<string | null>(null)

/** The Keeper that was moved last. The card it landed in shows it first and gives it the focus. */
export const landed = signal<{ readonly keeper: string; readonly focus: boolean } | null>(null)

/** Ends a drag where it is dropped. What was held can be drawn anew in its new place, and then nothing hears that the drag is over. */
export function letGo(): void {
  dragged.value = null
}

/**
 * The props of an element that can be dragged. `text` is what lands when it is dropped outside the screen. One that
 * cannot be taken now still hears the end of a drag that began before.
 */
export function dragProps(what: Dragged, text: string, canDrag: boolean) {
  return {
    draggable: canDrag,
    onDragStart: (event: DragEvent) => {
      event.dataTransfer.effectAllowed = 'move'
      event.dataTransfer.setData('text/plain', text)
      dragged.value = what
    },
    onDragEnd: letGo,
  }
}

/** Moves what has the focus along its list of `count` with Alt and an arrow key. In a text field those keys are the text's. */
export function moveByKeys(event: KeyboardEvent, runs: 'across' | 'down', from: number, count: number, onMove: (from: number, to: number) => void): void {
  if (event.target instanceof HTMLInputElement || !event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
  const [back, on] = runs === 'across' ? ['ArrowLeft', 'ArrowRight'] : ['ArrowUp', 'ArrowDown']
  const to = event.key === back ? from - 1 : event.key === on ? from + 1 : from
  if (to === from) return
  event.preventDefault()
  if (to >= 0 && to < count) onMove(from, to)
}

/** Whether the pointer is past the middle of the element, along the way its list runs. */
export function isPastMiddle(event: DragEvent<HTMLElement>, runs: 'across' | 'down'): boolean {
  const box = event.currentTarget.getBoundingClientRect()
  return runs === 'down' ? event.clientY > box.top + box.height / 2 : event.clientX > box.left + box.width / 2
}

/** Where a thing taken from `from` ends up when it is dropped before or after the one at `over`. */
export function landing(from: number, over: number, after: boolean): number {
  const gap = after ? over + 1 : over
  return gap > from ? gap - 1 : gap
}
