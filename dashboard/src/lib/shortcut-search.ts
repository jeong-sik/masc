/** Shared `/` search focus shortcut bound to a view root container. */

import { useEffect, type RefObject } from 'react'
import { isEditableTarget, isImeComposing, isUnmodifiedKeyDown } from './keyboard'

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

export interface ShortcutSearchOptions {
  /** Ignore `/` when the event target lies inside a matching ancestor (e.g. ARIA composite widgets). */
  readonly ignoreTargetSelector?: string
  /** Allow `Shift` alongside `/` (for keyboard layouts where `/` requires Shift). Defaults to false. */
  readonly allowShift?: boolean
  /** CSS selector identifying blocking modal dialogs. Defaults to `[role="dialog"], [aria-modal="true"], dialog[open]`. */
  readonly dialogSelector?: string
}

function isSlashModifierAllowed(event: KeyboardEvent, allowShift: boolean): boolean {
  if (!allowShift) return isUnmodifiedKeyDown(event)
  return !event.defaultPrevented && !isImeComposing(event)
    && !event.altKey && !event.ctrlKey && !event.metaKey
}

/** Listens on `window` for unmodified `/` outside inputs/IME/dialogs and focuses the view's search input. */
export function useShortcutSearchTarget(
  rootRef: RefObject<HTMLElement | null>,
  enabled = true,
  options?: ShortcutSearchOptions,
): void {
  const ignoreTargetSelector = options?.ignoreTargetSelector
  const allowShift = options?.allowShift === true
  const dialogSelector = options?.dialogSelector ?? OPEN_DIALOG_SELECTOR
  useEffect(() => {
    if (!enabled || typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== '/') return
      if (!isSlashModifierAllowed(event, allowShift)) return
      if (isEditableTarget(event.target)) return
      if (
        ignoreTargetSelector !== undefined
        && event.target instanceof Element
        && event.target.closest(ignoreTargetSelector) !== null
      ) {
        return
      }
      if (typeof document !== 'undefined' && document.querySelector(dialogSelector) !== null) return
      const root = rootRef.current
      if (!root) return
      const target = findShortcutSearchInput(root)
      if (!target) return
      event.preventDefault()
      focusAndSelect(target)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [rootRef, enabled, ignoreTargetSelector, allowShift, dialogSelector])
}

/** Listens on `window` for unmodified `/` outside inputs/IME/dialogs and focuses a direct input ref. */
export function useShortcutSearchInput(
  inputRef: RefObject<HTMLInputElement | null>,
  enabled = true,
  options?: ShortcutSearchOptions,
): void {
  const ignoreTargetSelector = options?.ignoreTargetSelector
  const allowShift = options?.allowShift === true
  const dialogSelector = options?.dialogSelector ?? OPEN_DIALOG_SELECTOR
  useEffect(() => {
    if (!enabled || typeof window === 'undefined') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== '/') return
      if (!isSlashModifierAllowed(event, allowShift)) return
      if (isEditableTarget(event.target)) return
      if (
        ignoreTargetSelector !== undefined
        && event.target instanceof Element
        && event.target.closest(ignoreTargetSelector) !== null
      ) {
        return
      }
      if (typeof document !== 'undefined' && document.querySelector(dialogSelector) !== null) return
      const target = inputRef.current
      if (!target || isDisabledOrHiddenSearchTarget(target)) return
      event.preventDefault()
      focusAndSelect(target)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [inputRef, enabled, ignoreTargetSelector, allowShift, dialogSelector])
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
