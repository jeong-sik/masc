/**
 * Keyboard and quick-filter helpers for `1 Lanes` (`목록` and `Add-ons`).
 *
 * Delegates shared `/` focus, modal/composite guards, and `KeyJ`/`KeyK`/`Enter`
 * decoding to `lib/shortcut-search.ts` and `lib/list-keyboard-shortcuts.ts`.
 */

import type { RefObject } from 'react'
import {
  KBD_NAV_CONTAINER_SELECTOR,
  hasOpenModalDialog,
  listNavDelta,
  nextNavIndex,
} from '../../lib/list-keyboard-shortcuts'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'

export { KBD_NAV_CONTAINER_SELECTOR, hasOpenModalDialog, nextNavIndex }

export function useLanesSlashSearchFocus(
  scopeRef: RefObject<HTMLElement | null>,
  enabled = true,
): void {
  useShortcutSearchTarget(scopeRef, enabled)
}

export function lanesListNavAction(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  const action = listNavDelta(event, {
    arrows: 'never',
    homeEnd: 'never',
    acceptLowercaseJK: false,
    ignoreEnterRepeat: true,
  })
  return action === 'home' || action === 'end' ? null : action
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
