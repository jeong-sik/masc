/**
 * IME-safe list keyboard navigation: which focused widgets keep their own keys, and what
 * `j`/`k`/Arrow/`Home`/`End`/`Enter` ask of a list.
 */

import { isEditableTarget, isImeComposing } from './keyboard'

export const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'

/** A form keeps every key: moving on to another row would close it with what was set in it. */
export const KBD_NAV_CONTAINER_SELECTOR =
  'form, [role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

export const MODAL_DIALOG_SELECTOR = '[role="dialog"][aria-modal="true"], dialog[open]'

export function openModalDialogs(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
): readonly Element[] {
  return doc === undefined ? [] : Array.from(doc.querySelectorAll(MODAL_DIALOG_SELECTOR))
}

export function hasOpenModalDialog(
  doc: Document | undefined = typeof document !== 'undefined' ? document : undefined,
  options?: { readonly excluding?: Element | null },
): boolean {
  if (doc === undefined) return false
  const excluded = options?.excluding
  if (excluded == null) return doc.querySelector(MODAL_DIALOG_SELECTOR) !== null
  return openModalDialogs(doc).some((el) => el !== excluded)
}

export interface ListShortcutGuardOptions {
  /** Additional container selector (e.g. `[role="toolbar"]`) whose descendants own navigation keys. */
  readonly extraContainerSelector?: string
}

export function shouldIgnoreListShortcut(
  event: KeyboardEvent,
  options?: ListShortcutGuardOptions,
): boolean {
  if (event.defaultPrevented || isImeComposing(event)) return true
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return true
  if (isEditableTarget(event.target)) return true
  if (hasOpenModalDialog()) return true
  if (event.target instanceof Element) {
    if (event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return true
    if (options?.extraContainerSelector && event.target.closest(options.extraContainerSelector)) {
      return true
    }
  }
  return false
}

export type ListNavAction = -1 | 1 | 'home' | 'end' | 'enter'

export interface ListNavDeltaOptions extends ListShortcutGuardOptions {
  readonly arrows?: 'always' | 'outside-vlist' | 'never'
  readonly homeEnd?: 'always' | 'outside-vlist' | 'never'
  readonly acceptLowercaseJK?: boolean
  readonly ignoreEnterRepeat?: boolean
}

export function listNavDelta(
  event: KeyboardEvent,
  options?: ListNavDeltaOptions,
): ListNavAction | null {
  if (shouldIgnoreListShortcut(event, options)) return null
  const arrows = options?.arrows ?? 'always'
  const homeEnd = options?.homeEnd ?? 'never'
  const acceptLowercaseJK = options?.acceptLowercaseJK ?? true
  const ignoreEnterRepeat = options?.ignoreEnterRepeat ?? false
  const inVlist = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
  const allowArrows = arrows === 'always' || (arrows === 'outside-vlist' && !inVlist)
  const allowHomeEnd = homeEnd === 'always' || (homeEnd === 'outside-vlist' && !inVlist)

  if (event.code === 'KeyJ' || (acceptLowercaseJK && event.key === 'j') || (allowArrows && event.key === 'ArrowDown')) {
    return 1
  }
  if (event.code === 'KeyK' || (acceptLowercaseJK && event.key === 'k') || (allowArrows && event.key === 'ArrowUp')) {
    return -1
  }
  if (allowHomeEnd && event.key === 'Home') return 'home'
  if (allowHomeEnd && event.key === 'End') return 'end'
  if (event.key === 'Enter') {
    if (ignoreEnterRepeat && event.repeat) return null
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}

/** Computes the next index when stepping with `KeyJ` (+1) or `KeyK` (-1). */
export function nextNavIndex(currentIndex: number, count: number, delta: -1 | 1): number {
  if (count <= 0) return -1
  if (currentIndex < 0) return delta === 1 ? 0 : count - 1
  return Math.max(0, Math.min(count - 1, currentIndex + delta))
}

/** Move through results with physical J/K, or open one on the first Enter. */
export function listStepOrOpen(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  const action = listNavDelta(event, {
    arrows: 'never',
    homeEnd: 'never',
    acceptLowercaseJK: false,
    ignoreEnterRepeat: true,
  })
  return action === 'home' || action === 'end' ? null : action
}
