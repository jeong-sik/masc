/** Shared `/` search focus shortcut bound to a view root container. */

import { useEffect, type RefObject } from 'react'
import { isEditableTarget, isUnmodifiedKeyDown } from './keyboard'

const SHORTCUT_SEARCH_SELECTOR = '[data-shortcut-search="true"]'
const OPEN_DIALOG_SELECTOR = '[role="dialog"], [aria-modal="true"], dialog[open]'

function isHiddenByStyle(el: HTMLElement): boolean {
  if (typeof window === 'undefined' || typeof window.getComputedStyle !== 'function') return false
  const selfStyle = window.getComputedStyle(el)
  if (selfStyle.visibility === 'hidden') return true
  let current: HTMLElement | null = el
  while (current !== null) {
    if (window.getComputedStyle(current).display === 'none') return true
    current = current.parentElement
  }
  return false
}

export function isDisabledOrHiddenSearchTarget(el: HTMLElement): boolean {
  if ((el as HTMLInputElement).disabled || el.hasAttribute('disabled') || el.getAttribute('aria-disabled') === 'true') {
    return true
  }
  if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true
  if (el.closest('[hidden], [aria-hidden="true"]') !== null) return true
  return isHiddenByStyle(el)
}

function findShortcutSearchInput(root: ParentNode): HTMLElement | null {
  const candidates = root.querySelectorAll<HTMLElement>(SHORTCUT_SEARCH_SELECTOR)
  for (const el of candidates) {
    if (!isDisabledOrHiddenSearchTarget(el)) return el
  }
  return null
}

function focusAndSelect(target: HTMLElement): void {
  target.focus()
  if (target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement) {
    target.select()
  }
}

/** Focuses and selects the first enabled, visible `[data-shortcut-search="true"]` inside `root`. */
export function focusShortcutSearchInput(root?: ParentNode | null): boolean {
  const scope = root === undefined
    ? (typeof document !== 'undefined' ? document : null)
    : root
  if (!scope) return false
  const target = findShortcutSearchInput(scope)
  if (!target) return false
  focusAndSelect(target)
  return true
}

/** Listens on `window` for unmodified `/` outside inputs/IME/dialogs and focuses the view's search input. */
export function useShortcutSearchTarget(rootRef: RefObject<HTMLElement | null>): void {
  useEffect(() => {
    if (typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== '/') return
      if (!isUnmodifiedKeyDown(event)) return
      if (isEditableTarget(event.target)) return
      if (typeof document !== 'undefined' && document.querySelector(OPEN_DIALOG_SELECTOR) !== null) return
      const root = rootRef.current
      if (!root) return
      const target = findShortcutSearchInput(root)
      if (!target) return
      event.preventDefault()
      focusAndSelect(target)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [rootRef])
}
