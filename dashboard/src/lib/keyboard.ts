/** Shared keyboard ownership rules for composition, submission and dismissal. */

import type { KeyboardEvent as ReactKeyboardEvent } from 'react'

/** A key event as a DOM listener hears it, or as React hands it to an `on*` handler. */
export type KeyEvent = KeyboardEvent | ReactKeyboardEvent

/** The two marks a DOM key event carries while text is being composed. */
type CompositionMarks = Partial<Pick<KeyboardEvent, 'isComposing' | 'keyCode'>>

/** Safari can report composition keydowns with only the legacy code set. */
export function isImeComposing(event: CompositionMarks | ReactKeyboardEvent): boolean {
  // React's event does not say whether text is being composed. The DOM event it carries does.
  const heard: CompositionMarks = 'nativeEvent' in event ? event.nativeEvent : event
  return heard.isComposing || heard.keyCode === 229
}

/** True when this keydown is a committed Enter that should trigger submit.
 *
 *  Returns false while an IME composition is active: Korean/Japanese/Chinese
 *  input commits the trailing syllable with an Enter keydown that carries
 *  `isComposing: true` (legacy engines report `keyCode: 229` instead).
 *  Treating that keydown as submit sends the message while the last
 *  character is still being composed; the IME then flushes the committed
 *  character back into the cleared input, and a queued send fires it as a
 *  stray one-character message after the reply arrives.
 *
 *  Shift/modifier semantics stay at the call site (textareas treat
 *  Shift+Enter as newline; single-line inputs do not care). */
export function isSubmitEnter(event: KeyEvent): boolean {
  if (event.key !== 'Enter') return false
  if (isImeComposing(event)) return false
  return true
}

// Held Enter can activate a newly focused button or submit a form as a menu closes.
export function preventRepeatedEnter(event: KeyEvent): void {
  if (event.repeat && isSubmitEnter(event)) event.preventDefault()
}

/** True when Escape is available to dismiss the current overlay or menu.
 * Input-owned and IME composition keydowns remain with their owner. */
export function isDismissEscape(event: KeyEvent): boolean {
  return event.key === 'Escape' && !event.defaultPrevented && !isImeComposing(event)
}

/** True when a keyboard event originated inside a text-editable form control. */
export function isEditableTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false
  const tag = target.tagName
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable
}

/** True for a key that is pressed with nothing but Shift, or without it. */
export const isAtMostShifted = (event: KeyEvent): boolean =>
  !event.defaultPrevented && !isImeComposing(event) && !event.altKey && !event.ctrlKey && !event.metaKey

export function isUnmodifiedKeyDown(event: KeyEvent): boolean {
  return isAtMostShifted(event) && !event.shiftKey
}

/** True when physical `event.code` matches (e.g. `'KeyJ'`, `'BracketLeft'`)
 *  on a non-editable target with no modifiers and no active IME composition.
 *  Allows single-key navigators to work even when macOS Korean 2-beolsik IME is active. */
export function isNonEditableKeyCode(event: KeyEvent, code: string): boolean {
  return isUnmodifiedKeyDown(event) && !isEditableTarget(event.target) && event.code === code
}

/** The same with Shift held down. */
export function isShiftedNonEditableKeyCode(event: KeyEvent, code: string): boolean {
  return isAtMostShifted(event) && Boolean(event.shiftKey) && !isEditableTarget(event.target) && event.code === code
}

type NavigationAxis = 'vertical' | 'horizontal'

export function keyboardNavigationIndex(
  event: KeyEvent,
  axis: NavigationAxis,
  index: number,
  count: number,
  wrap = false,
): number | null {
  if (index < 0 || index >= count || !isUnmodifiedKeyDown(event)) return null
  if (event.key === 'Home') return 0
  if (event.key === 'End') return count - 1
  if (event.key === (axis === 'vertical' ? 'ArrowUp' : 'ArrowLeft')) {
    return wrap && index === 0 ? count - 1 : Math.max(0, index - 1)
  }
  if (event.key === (axis === 'vertical' ? 'ArrowDown' : 'ArrowRight')) {
    return wrap && index === count - 1 ? 0 : Math.min(count - 1, index + 1)
  }
  return null
}

/** Move focus among a navigation group's native controls without activating them. */
export function focusNavigationControl(event: KeyEvent, selector: string, axis: NavigationAxis, wrap = false): void {
  if (!(event.currentTarget instanceof HTMLElement) || !(event.target instanceof HTMLElement)) return
  if (!event.target.matches(selector)) return
  const controls = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(selector))
  const index = controls.indexOf(event.target)
  const next = keyboardNavigationIndex(event, axis, index, controls.length, wrap)
  if (next === null) return
  event.preventDefault()
  if (next !== index) controls[next]?.focus()
}
