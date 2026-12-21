/**
 * Local keyboard shortcut, text filter, and priority-sorting helpers for Infra > Sandboxes.
 */

import type { RefObject } from 'react'
import { useShortcutSearchInput } from '../../lib/shortcut-search'
import type { Tone } from './sandboxes-words'

const SANDBOX_MODAL_SELECTOR = '[aria-modal="true"], dialog[open]'

/** Focuses `inputRef` on `/` while enabled and no editable control or modal owns the key. */
export function useSlashSearchFocus(inputRef: RefObject<HTMLInputElement | null>, enabled: boolean): void {
  useShortcutSearchInput(inputRef, enabled, {
    allowShift: true,
    dialogSelector: SANDBOX_MODAL_SELECTOR,
  })
}

export function normalizeFilterQuery(raw: string): string {
  return raw.trim().toLowerCase()
}

export function matchesFilter(query: string, terms: readonly (string | null | undefined)[]): boolean {
  const normalized = normalizeFilterQuery(query)
  if (normalized === '') return true
  const haystack = terms
    .filter((term): term is string => term !== null && term !== undefined && term !== '')
    .join(' ')
    .toLowerCase()
  return normalized.split(/\s+/).every((token) => haystack.includes(token))
}

/** Lower rank sorts earlier: bad (0) -> warn (1) -> healthy/neutral (2). */
export function toneRank(tone: Tone): number {
  if (tone === 'bad') return 0
  if (tone === 'warn') return 1
  return 2
}

/** Stably sorts rows by ascending priority rank while keeping original order within a rank. */
export function sortByPriority<T>(rows: readonly T[], rankOf: (row: T) => number): readonly T[] {
  return rows
    .map((row, index) => ({ row, index, rank: rankOf(row) }))
    .sort((a, b) => a.rank - b.rank || a.index - b.index)
    .map((entry) => entry.row)
}
