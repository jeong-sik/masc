/**
 * Local keyboard and quick-filter helpers for `1 Lanes` (`목록` and `Add-ons`).
 *
 * Keeps `/` focus, IME-safe `KeyJ`/`KeyK` + `Enter` navigation, and text
 * matching self-contained inside `workspaces/lanes/`.
 */

import { useEffect, type RefObject } from 'react'
import { isEditableTarget, isImeComposing } from '../../lib/keyboard'

export const KBD_INTERACTIVE_ENTER_SELECTOR =
  'button, a, input, select, textarea, summary, [role="button"], [role="tab"], [role="radio"], [role="menuitem"], [role="option"]'

export const KBD_NAV_CONTAINER_SELECTOR =
  '[role="tablist"], [role="menu"], [role="listbox"], [role="radiogroup"], [role="dialog"], dialog[open], [aria-modal="true"]'

export function hasOpenModalDialog(): boolean {
  return typeof document !== 'undefined'
    && document.querySelector('[role="dialog"][aria-modal="true"], dialog[open]') !== null
}

function isShortcutElementVisible(el: HTMLElement): boolean {
  if ((el as HTMLInputElement).disabled) return false
  if (el.closest('[hidden], [aria-hidden="true"]')) return false
  const style = window.getComputedStyle(el)
  return style.display !== 'none' && style.visibility !== 'hidden'
}

/**
 * Focuses the first visible `[data-shortcut-search="true"]` inside `scopeRef`
 * on an unmodified `/` keydown, ignoring editable controls, IME composition,
 * already-handled events, and open modal dialogs.
 */
export function useLanesSlashSearchFocus(
  scopeRef: RefObject<HTMLElement | null>,
  enabled = true,
): void {
  useEffect(() => {
    if (!enabled) return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.key !== '/' || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      if (isEditableTarget(event.target)) return
      if (hasOpenModalDialog()) return
      const scope = scopeRef.current
      if (scope === null) return
      const candidates = scope.querySelectorAll<HTMLElement>('[data-shortcut-search="true"]')
      for (const candidate of candidates) {
        if (!isShortcutElementVisible(candidate)) continue
        event.preventDefault()
        candidate.focus()
        if (candidate instanceof HTMLInputElement) candidate.select()
        return
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [scopeRef, enabled])
}

/**
 * Translates an unmodified, IME-safe `KeyJ` / `KeyK` / `Enter` keydown into a
 * navigation action, returning `null` inside editable targets, modals, or
 * ARIA composite widgets (and returning `null` for `Enter` on interactive controls).
 */
export function lanesListNavAction(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  if (event.defaultPrevented || isImeComposing(event)) return null
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return null
  if (isEditableTarget(event.target)) return null
  if (hasOpenModalDialog()) return null
  if (event.target instanceof Element && event.target.closest(KBD_NAV_CONTAINER_SELECTOR)) return null
  if (event.code === 'KeyJ') return 1
  if (event.code === 'KeyK') return -1
  if (event.key === 'Enter') {
    if (event.repeat) return null
    if (event.target instanceof Element && event.target.closest(KBD_INTERACTIVE_ENTER_SELECTOR)) return null
    return 'enter'
  }
  return null
}

/** Case-insensitive substring matcher; an empty/whitespace query matches everything. */
export function matchesSearchQuery(
  query: string,
  fields: ReadonlyArray<string | null | undefined>,
): boolean {
  const needle = query.trim().toLowerCase()
  if (needle === '') return true
  return fields.some((field) => typeof field === 'string' && field.toLowerCase().includes(needle))
}

/** Computes the next index when stepping with `KeyJ` (+1) or `KeyK` (-1). */
export function nextNavIndex(currentIndex: number, count: number, delta: -1 | 1): number {
  if (count <= 0) return -1
  if (currentIndex < 0) return delta === 1 ? 0 : count - 1
  return Math.max(0, Math.min(count - 1, currentIndex + delta))
}
